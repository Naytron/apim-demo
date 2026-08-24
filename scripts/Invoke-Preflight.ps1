#Requires -Version 5.1
<#
.SYNOPSIS
    Preflight validation for the APIM Demo deployment.

.DESCRIPTION
    Validates everything that commonly breaks a live demonstration before any resource is
    created: local tooling, Azure sign in state, subscription selection, resource provider
    registration, region support, resource name availability, model availability and
    version, deployment SKU support, quota, and the caller role assignments.

    Model availability is discovered at run time with az cognitiveservices model list. The
    package never claims that a specific model is available in a specific region.

    This script only reads. It creates and changes nothing.

.PARAMETER ConfigPath
    Path to a configuration file. Defaults to scripts\demo-config.local.json and falls back
    to scripts\demo-config.example.json.

.PARAMETER SubscriptionId
    Overrides the subscription in the configuration file.

.PARAMETER Location
    Overrides the location in the configuration file.

.PARAMETER DeploymentProfile
    balanced uses public endpoints with identity and role based access control.
    secure adds the optional private network profile checks.

.PARAMETER SkipModelDiscovery
    Skip model discovery and quota checks. Use only when the model deployment is already in
    place and unchanged.

.PARAMETER WarnOnly
    Report blocking findings without throwing. Intended for a dry read of a new subscription.

.EXAMPLE
    .\Invoke-Preflight.ps1 -SubscriptionId <id> -Location eastus2

.EXAMPLE
    .\Invoke-Preflight.ps1 -WarnOnly

.NOTES
    Deploy-Demo.ps1 runs this script automatically unless -SkipPreflight is supplied.
#>
[CmdletBinding()]
param(
    [string]$ConfigPath,
    [string]$SubscriptionId,
    [string]$Location,
    [ValidateSet('balanced', 'secure')][string]$DeploymentProfile,
    [switch]$SkipModelDiscovery,
    [switch]$WarnOnly
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path -Path $PSScriptRoot -ChildPath 'lib\ApimDemo.Common.psm1') -Force

$script:Findings = New-Object System.Collections.Generic.List[object]

function Add-Finding {
    param(
        [Parameter(Mandatory)][string]$Check,
        [Parameter(Mandatory)][ValidateSet('PASS', 'WARN', 'FAIL')][string]$Status,
        [Parameter(Mandatory)][string]$Detail,
        [string]$Guidance = ''
    )

    $script:Findings.Add([pscustomobject]@{
            Check    = $Check
            Status   = $Status
            Detail   = $Detail
            Guidance = $Guidance
        })

    switch ($Status) {
        'PASS' { Write-DemoOk ("{0}: {1}" -f $Check, $Detail) }
        'WARN' { Write-DemoWarn ("{0}: {1}" -f $Check, $Detail) }
        'FAIL' { Write-DemoFail ("{0}: {1}" -f $Check, $Detail) }
    }
    if ($Guidance -and $Status -ne 'PASS') { Write-DemoInfo ("       fix: {0}" -f $Guidance) }
}

Write-DemoBanner -Title 'APIM Demo preflight' -Subtitle 'Read only validation. No resource is created or changed.'

$config = Get-DemoConfig -Path $ConfigPath
Write-DemoItem -Label 'Configuration file' -Value $config.configPath

if (-not $SubscriptionId) { $SubscriptionId = [string]$config.azure.subscriptionId }
if (-not $Location) { $Location = [string]$config.azure.location }
if (-not $DeploymentProfile) { $DeploymentProfile = [string]$config.demo.profile }

$unsetSubscriptionSentinel = '00000000-0000-0000-0000-000000000000'
$totalSteps = 8

# ------------------------------------------------------------------------------------
Write-DemoStep -Number 1 -Total $totalSteps -Text 'Local tooling'
# ------------------------------------------------------------------------------------

Assert-DemoTool -Name 'az' -InstallGuidance 'Install the Azure CLI from https://learn.microsoft.com/cli/azure/install-azure-cli'

$azVersion = Invoke-AzCommand -Arguments @('version', '-o', 'json') -Quiet
if ($azVersion.Ok -and $null -ne $azVersion.Value) {
    Add-Finding -Check 'Azure CLI' -Status 'PASS' -Detail ("version {0}" -f $azVersion.Value.'azure-cli')
}
else {
    Add-Finding -Check 'Azure CLI' -Status 'FAIL' -Detail 'The Azure CLI version could not be read.' -Guidance 'Reinstall or repair the Azure CLI.'
}

$bicep = Invoke-AzCommand -Arguments @('bicep', 'version') -AllowFailure -Raw -Quiet
if ($bicep.Ok) {
    Add-Finding -Check 'Bicep' -Status 'PASS' -Detail ($bicep.Output -replace '\s+', ' ').Trim()
}
else {
    Add-Finding -Check 'Bicep' -Status 'FAIL' -Detail 'The Bicep CLI is not installed.' -Guidance 'Run: az bicep install'
}

Add-Finding -Check 'PowerShell' -Status 'PASS' -Detail ("version {0}" -f $PSVersionTable.PSVersion)

$infraRoot = Join-Path -Path (Get-DemoRoot) -ChildPath 'infra'
$templateFile = Join-Path -Path $infraRoot -ChildPath 'main.bicep'
if (Test-Path -LiteralPath $templateFile) {
    Add-Finding -Check 'Infrastructure template' -Status 'PASS' -Detail $templateFile
}
else {
    Add-Finding -Check 'Infrastructure template' -Status 'WARN' `
        -Detail 'infra\main.bicep is not present yet.' `
        -Guidance 'The infrastructure templates are produced by the infrastructure scope of this package. Preflight of the environment is still valid without them.'
}

# ------------------------------------------------------------------------------------
Write-DemoStep -Number 2 -Total $totalSteps -Text 'Azure sign in and subscription'
# ------------------------------------------------------------------------------------

if ($SubscriptionId -eq $unsetSubscriptionSentinel -or -not $SubscriptionId) {
    Add-Finding -Check 'Subscription' -Status 'FAIL' `
        -Detail 'No target subscription was supplied.' `
        -Guidance 'Pass -SubscriptionId <id> or set azure.subscriptionId in scripts\demo-config.local.json.'
    $SubscriptionId = ''
}

$account = $null
if ($SubscriptionId) {
    $accountResult = Invoke-AzCommand -Arguments @('account', 'show', '--subscription', $SubscriptionId, '-o', 'json') -AllowFailure -Quiet
    if ($accountResult.Ok) {
        $account = $accountResult.Value
        Add-Finding -Check 'Sign in' -Status 'PASS' -Detail ("{0} in tenant {1}" -f $account.user.name, $account.tenantId)
        Add-Finding -Check 'Subscription' -Status 'PASS' -Detail ("{0} ({1})" -f $account.name, $account.id)
        if ($account.state -ne 'Enabled') {
            Add-Finding -Check 'Subscription state' -Status 'FAIL' -Detail ("state is {0}" -f $account.state) `
                -Guidance 'Select a subscription in the Enabled state.'
        }
    }
    else {
        Add-Finding -Check 'Sign in' -Status 'FAIL' `
            -Detail 'The Azure CLI is not signed in, or the subscription is not visible to this account.' `
            -Guidance 'Run: az login --tenant <tenant-id>'
    }
}

# ------------------------------------------------------------------------------------
Write-DemoStep -Number 3 -Total $totalSteps -Text 'Resource provider registration'
# ------------------------------------------------------------------------------------

$providers = @(
    'Microsoft.ApiManagement',
    'Microsoft.Search',
    'Microsoft.CognitiveServices',
    'Microsoft.OperationalInsights',
    'Microsoft.Insights'
)
if ($DeploymentProfile -eq 'secure') { $providers += 'Microsoft.Network' }

if ($account) {
    foreach ($provider in $providers) {
        $state = Invoke-AzCommand -Arguments @(
            'provider', 'show', '--namespace', $provider, '--subscription', $SubscriptionId,
            '--query', 'registrationState', '-o', 'tsv'
        ) -AllowFailure -Raw -Quiet

        if (-not $state.Ok) {
            Add-Finding -Check "Provider $provider" -Status 'FAIL' -Detail 'The registration state could not be read.' `
                -Guidance ("Run: az provider register --namespace {0} --subscription {1}" -f $provider, $SubscriptionId)
            continue
        }

        $value = $state.Output.Trim()
        if ($value -eq 'Registered') {
            Add-Finding -Check "Provider $provider" -Status 'PASS' -Detail 'Registered'
        }
        else {
            Add-Finding -Check "Provider $provider" -Status 'FAIL' -Detail $value `
                -Guidance ("Run: az provider register --namespace {0} --subscription {1}" -f $provider, $SubscriptionId)
        }
    }
}
else {
    Add-Finding -Check 'Provider registration' -Status 'FAIL' -Detail 'Skipped because no Azure context is available.' `
        -Guidance 'Sign in and rerun preflight.'
}

# ------------------------------------------------------------------------------------
Write-DemoStep -Number 4 -Total $totalSteps -Text 'Region validation'
# ------------------------------------------------------------------------------------

if ($account) {
    $locations = Invoke-AzCommand -Arguments @(
        'account', 'list-locations', '--subscription', $SubscriptionId, '--query', '[].name', '-o', 'json'
    ) -AllowFailure -Quiet

    if ($locations.Ok -and $null -ne $locations.Value) {
        $names = @($locations.Value)
        if ($names -contains $Location) {
            Add-Finding -Check 'Region' -Status 'PASS' -Detail ("{0} is available to this subscription" -f $Location)
        }
        else {
            Add-Finding -Check 'Region' -Status 'FAIL' -Detail ("{0} is not in the list of available regions" -f $Location) `
                -Guidance 'Run: az account list-locations --query "[].name" -o table and choose a listed region.'
        }
    }
    else {
        Add-Finding -Check 'Region' -Status 'WARN' -Detail 'The region list could not be read.' `
            -Guidance 'Check network access to management.azure.com and rerun preflight.'
    }
}

# ------------------------------------------------------------------------------------
Write-DemoStep -Number 5 -Total $totalSteps -Text 'Resource name availability'
# ------------------------------------------------------------------------------------

function Test-PublicNameInUse {
    param([Parameter(Mandatory)][string]$HostName)

    try {
        [System.Net.Dns]::GetHostEntry($HostName) | Out-Null
        return $true
    }
    catch [System.Net.Sockets.SocketException] {
        return $false
    }
}

$nameChecks = @(
    @{ Label = 'API Management'; Name = [string]$config.apiManagement.serviceName; HostSuffix = '.azure-api.net' },
    @{ Label = 'AI Search'; Name = [string]$config.search.serviceName; HostSuffix = '.search.windows.net' },
    @{ Label = 'Foundry account'; Name = [string]$config.foundry.accountName; HostSuffix = '.cognitiveservices.azure.com' },
    @{ Label = 'Content Safety'; Name = [string]$config.contentSafety.accountName; HostSuffix = '.cognitiveservices.azure.com' }
)

foreach ($check in $nameChecks) {
    $name = $check.Name
    if ($name -notmatch '^[a-z0-9][a-z0-9-]{1,48}[a-z0-9]$') {
        Add-Finding -Check ("Name {0}" -f $check.Label) -Status 'FAIL' -Detail ("'{0}' is not a valid global resource name" -f $name) `
            -Guidance 'Use lowercase letters, digits, and hyphens only, and do not start or end with a hyphen.'
        continue
    }

    $hostName = $name + $check.HostSuffix
    if (Test-PublicNameInUse -HostName $hostName) {
        Add-Finding -Check ("Name {0}" -f $check.Label) -Status 'FAIL' -Detail ("{0} already resolves, so the name is taken" -f $hostName) `
            -Guidance 'Change demo.namePrefix or the specific service name in the configuration file.'
    }
    else {
        Add-Finding -Check ("Name {0}" -f $check.Label) -Status 'PASS' -Detail ("{0} does not resolve today" -f $hostName)
    }
}

if ($account) {
    $existingGroup = Invoke-AzCommand -Arguments @(
        'group', 'exists', '--name', [string]$config.azure.resourceGroupName, '--subscription', $SubscriptionId, '-o', 'tsv'
    ) -AllowFailure -Raw -Quiet

    if ($existingGroup.Ok -and $existingGroup.Output.Trim() -eq 'true') {
        Add-Finding -Check 'Resource group' -Status 'WARN' -Detail ("{0} already exists and will be reused" -f $config.azure.resourceGroupName) `
            -Guidance 'Remove-Demo.ps1 only deletes resources that Deploy-Demo.ps1 recorded, so an existing group is never deleted blindly.'
    }
    else {
        Add-Finding -Check 'Resource group' -Status 'PASS' -Detail ("{0} will be created" -f $config.azure.resourceGroupName)
    }
}

# ------------------------------------------------------------------------------------
Write-DemoStep -Number 6 -Total $totalSteps -Text 'Model discovery, version, and deployment SKU'
# ------------------------------------------------------------------------------------

$selectedModel = $null

if ($SkipModelDiscovery) {
    Add-Finding -Check 'Model discovery' -Status 'WARN' -Detail 'Skipped by request.' -Guidance 'Rerun without -SkipModelDiscovery before a first deployment.'
}
elseif ($account) {
    $models = Invoke-AzCommand -Arguments @(
        'cognitiveservices', 'model', 'list', '--location', $Location, '--subscription', $SubscriptionId, '-o', 'json'
    ) -AllowFailure -Quiet

    if (-not $models.Ok -or $null -eq $models.Value) {
        Add-Finding -Check 'Model discovery' -Status 'FAIL' -Detail ("No model catalog could be read for {0}" -f $Location) `
            -Guidance 'Confirm that the subscription can create Microsoft.CognitiveServices accounts in this region.'
    }
    else {
        $catalog = @($models.Value)
        $candidates = @($config.foundry.modelCandidates)
        $skuCandidates = @($config.foundry.deploymentSkuCandidates)

        foreach ($candidate in $candidates) {
            $matching = @($catalog | Where-Object { $_.model.name -eq $candidate })
            if ($matching.Count -eq 0) { continue }

            $newest = $matching |
                Sort-Object -Property @{ Expression = { [string]$_.model.version }; Descending = $true } |
                Select-Object -First 1

            $availableSkus = @($newest.model.skus | ForEach-Object { [string]$_.name })
            $chosenSku = $null
            foreach ($sku in $skuCandidates) {
                if ($availableSkus -contains $sku) { $chosenSku = $sku; break }
            }
            if (-not $chosenSku -and $availableSkus.Count -gt 0) { $chosenSku = $availableSkus[0] }

            $selectedModel = [pscustomobject]@{
                Name          = [string]$newest.model.name
                Version       = [string]$newest.model.version
                Format        = [string]$newest.model.format
                Kind          = [string]$newest.kind
                DeploymentSku = $chosenSku
                AvailableSkus = $availableSkus
            }
            break
        }

        if ($null -eq $selectedModel) {
            $available = @($catalog | ForEach-Object { [string]$_.model.name } | Sort-Object -Unique | Select-Object -First 15)
            Add-Finding -Check 'Model discovery' -Status 'FAIL' `
                -Detail ("None of the configured candidates are offered in {0}" -f $Location) `
                -Guidance ("Region offers: " + ($available -join ', ') + ". Update foundry.modelCandidates in the configuration file.")
        }
        else {
            Add-Finding -Check 'Model discovery' -Status 'PASS' `
                -Detail ("{0} version {1}, format {2}" -f $selectedModel.Name, $selectedModel.Version, $selectedModel.Format)
            if ($selectedModel.DeploymentSku) {
                Add-Finding -Check 'Deployment SKU' -Status 'PASS' -Detail $selectedModel.DeploymentSku
            }
            else {
                Add-Finding -Check 'Deployment SKU' -Status 'FAIL' -Detail 'The selected model reports no deployment SKU.' `
                    -Guidance 'Choose another model candidate or another region.'
            }
        }
    }

    $accountSkus = Invoke-AzCommand -Arguments @(
        'cognitiveservices', 'account', 'list-skus', '--location', $Location, '--subscription', $SubscriptionId, '-o', 'json'
    ) -AllowFailure -Quiet

    if ($accountSkus.Ok -and $null -ne $accountSkus.Value) {
        $aiServices = @($accountSkus.Value | Where-Object { $_.kind -eq 'AIServices' })
        if ($aiServices.Count -gt 0) {
            Add-Finding -Check 'AIServices account SKU' -Status 'PASS' -Detail ("{0} SKU options in {1}" -f $aiServices.Count, $Location)
        }
        else {
            Add-Finding -Check 'AIServices account SKU' -Status 'FAIL' -Detail ("No AIServices account SKU is offered in {0}" -f $Location) `
                -Guidance 'Choose a region that offers Microsoft Foundry AIServices accounts.'
        }
    }
    else {
        Add-Finding -Check 'AIServices account SKU' -Status 'WARN' -Detail 'The account SKU list could not be read.' `
            -Guidance 'Rerun preflight, or confirm permissions on Microsoft.CognitiveServices.'
    }
}

# ------------------------------------------------------------------------------------
Write-DemoStep -Number 7 -Total $totalSteps -Text 'Quota'
# ------------------------------------------------------------------------------------

if ($SkipModelDiscovery) {
    Add-Finding -Check 'Quota' -Status 'WARN' -Detail 'Skipped by request.'
}
elseif ($account -and $null -ne $selectedModel) {
    $usage = Invoke-AzCommand -Arguments @(
        'cognitiveservices', 'usage', 'list', '--location', $Location, '--subscription', $SubscriptionId, '-o', 'json'
    ) -AllowFailure -Quiet

    if (-not $usage.Ok -or $null -eq $usage.Value) {
        Add-Finding -Check 'Quota' -Status 'WARN' -Detail 'The usage list could not be read.' `
            -Guidance 'Check quota manually in the Azure portal before the demonstration.'
    }
    else {
        $needed = [int]$config.foundry.deploymentCapacity
        $usageMatches = @($usage.Value | Where-Object {
                $null -ne $_.name -and
                ([string]$_.name.value) -like ("*" + $selectedModel.Name + "*")
            })

        if ($usageMatches.Count -eq 0) {
            Add-Finding -Check 'Quota' -Status 'WARN' `
                -Detail ("No usage counter was reported for {0} in {1}" -f $selectedModel.Name, $Location) `
                -Guidance 'A missing counter usually means no deployment exists yet. Confirm quota in the portal if the deployment fails.'
        }
        else {
            foreach ($entry in $usageMatches) {
                $limit = [double]$entry.limit
                $current = [double]$entry.currentValue
                $remaining = $limit - $current
                if ($remaining -ge $needed) {
                    Add-Finding -Check 'Quota' -Status 'PASS' `
                        -Detail ("{0}: {1} of {2} remaining, {3} required" -f $entry.name.value, $remaining, $limit, $needed)
                }
                else {
                    Add-Finding -Check 'Quota' -Status 'FAIL' `
                        -Detail ("{0}: {1} remaining, {2} required" -f $entry.name.value, $remaining, $needed) `
                        -Guidance 'Lower foundry.deploymentCapacity, choose another region, or request a quota increase.'
                }
            }
        }
    }
}

# ------------------------------------------------------------------------------------
Write-DemoStep -Number 8 -Total $totalSteps -Text 'Caller permissions'
# ------------------------------------------------------------------------------------

if ($account) {
    $signedInObjectId = Invoke-AzCommand -Arguments @('ad', 'signed-in-user', 'show', '--query', 'id', '-o', 'tsv') -AllowFailure -Raw -Quiet

    if (-not $signedInObjectId.Ok -or -not $signedInObjectId.Output.Trim()) {
        Add-Finding -Check 'Caller identity' -Status 'WARN' -Detail 'The signed in object id could not be read.' `
            -Guidance 'A service principal context cannot read az ad signed-in-user. Confirm role assignments manually.'
    }
    else {
        $objectId = $signedInObjectId.Output.Trim()
        $scope = "/subscriptions/$SubscriptionId"
        $assignments = Invoke-AzCommand -Arguments @(
            'role', 'assignment', 'list', '--assignee', $objectId, '--scope', $scope,
            '--include-inherited', '--query', '[].roleDefinitionName', '-o', 'json'
        ) -AllowFailure -Quiet

        if (-not $assignments.Ok -or $null -eq $assignments.Value) {
            Add-Finding -Check 'Role assignments' -Status 'WARN' -Detail 'Role assignments could not be listed.' `
                -Guidance 'Confirm that the account can create resources and assign roles in this subscription.'
        }
        else {
            $roleNames = @($assignments.Value)
            $canDeploy = ($roleNames -contains 'Owner') -or ($roleNames -contains 'Contributor')
            $canAssign = ($roleNames -contains 'Owner') -or ($roleNames -contains 'User Access Administrator') -or ($roleNames -contains 'Role Based Access Control Administrator')

            if ($canDeploy) {
                Add-Finding -Check 'Deployment permission' -Status 'PASS' -Detail ($roleNames -join ', ')
            }
            else {
                Add-Finding -Check 'Deployment permission' -Status 'FAIL' -Detail ("roles found: " + ($roleNames -join ', ')) `
                    -Guidance 'Contributor or Owner on the subscription is required to create the demo resources.'
            }

            if ($canAssign) {
                Add-Finding -Check 'Role assignment permission' -Status 'PASS' -Detail 'The caller can create role assignments.'
            }
            else {
                Add-Finding -Check 'Role assignment permission' -Status 'FAIL' `
                    -Detail 'The caller cannot create role assignments.' `
                    -Guidance 'User Access Administrator or Owner is required, because the demo assigns Search and Foundry data plane roles to the API Management managed identity.'
            }
        }
    }
}

# ------------------------------------------------------------------------------------
Write-DemoSection -Text 'Preflight summary'
# ------------------------------------------------------------------------------------

$passCount = @($script:Findings | Where-Object { $_.Status -eq 'PASS' }).Count
$warnCount = @($script:Findings | Where-Object { $_.Status -eq 'WARN' }).Count
$failCount = @($script:Findings | Where-Object { $_.Status -eq 'FAIL' }).Count

Write-Host ''
Write-DemoItem -Label 'Checks passed' -Value "$passCount"
Write-DemoItem -Label 'Warnings' -Value "$warnCount"
Write-DemoItem -Label 'Blocking failures' -Value "$failCount"

$stateRecord = [ordered]@{
    generatedAtUtc  = (Get-Date).ToUniversalTime().ToString('o')
    subscriptionId  = $SubscriptionId
    location        = $Location
    profile         = $DeploymentProfile
    selectedModel   = $selectedModel
    passCount       = $passCount
    warnCount       = $warnCount
    failCount       = $failCount
    findings        = $script:Findings
}
Save-DemoState -Name 'preflight' -Data $stateRecord | Out-Null

if ($failCount -gt 0 -and -not $WarnOnly) {
    Stop-DemoWithError -Message ("Preflight found {0} blocking issues." -f $failCount) `
        -Guidance 'Resolve each FAIL line above, then run Invoke-Preflight.ps1 again.'
}

Write-Host ''
if ($failCount -eq 0) {
    Write-DemoOk 'Preflight completed with no blocking issues.'
}
else {
    Write-DemoWarn 'Preflight completed with blocking issues and -WarnOnly was supplied.'
}
Write-Host ''

return [pscustomobject]@{
    PassCount     = $passCount
    WarnCount     = $warnCount
    FailCount     = $failCount
    SelectedModel = $selectedModel
    Findings      = $script:Findings
}
