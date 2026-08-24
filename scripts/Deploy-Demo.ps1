#Requires -Version 5.1
<#
.SYNOPSIS
    Deploys the APIM Demo environment.

.DESCRIPTION
    Wraps Azure CLI and Bicep. infra\main.bicep is a subscription scope template that owns the
    resource group, so this script runs a subscription scope deployment and never creates the
    resource group separately.

    The template also deploys the OpenAPI definitions, the version sets and revisions, the
    policy fragments, and the API and operation policies. This script therefore does not
    import APIs or policies afterwards. Importing them again would overwrite the version set
    configuration that the template created.

    After a successful deployment the script records the real deployment outputs, reads the
    internal demonstration subscription key into the ignored .demo-state directory, and points
    the REST Client collection at the gateway.

    Supplying -WhatIf runs an Azure Resource Manager what if analysis, which changes nothing.

.PARAMETER ConfigPath
    Path to a configuration file. Defaults to scripts\demo-config.local.json.

.PARAMETER SubscriptionId
    Overrides the subscription in the configuration file.

.PARAMETER Location
    Workload region. Overrides the location in the configuration file.

.PARAMETER DeploymentLocation
    Region that stores the subscription scope deployment metadata. Defaults to -Location.

.PARAMETER ResourceGroupName
    Resource group that the template creates. Overrides the configuration file.

.PARAMETER DeploymentProfile
    balanced maps to the template network profile public.
    secure maps to the template network profile secure-network.

.PARAMETER TemplateFile
    Path to the subscription scope template. Defaults to infra\main.bicep.

.PARAMETER ParameterFile
    A .bicepparam or ARM parameters file. When supplied it is the only parameter source,
    because Azure CLI does not allow a parameter file and inline parameters together. The
    file must supply valid identity values.

.PARAMETER SeedPrincipalId
    Object id that receives the Search seeding role assignments. Defaults to the signed in user.

.PARAMETER ApimApiVersion
    Azure Resource Manager API version used to read the demonstration subscription key.

.PARAMETER SkipPreflight
    Skip preflight validation. Only use this on a subscription that already passed preflight.

.PARAMETER SkipClientConfig
    Do not update client\.env after the deployment.

.EXAMPLE
    .\Deploy-Demo.ps1 -SubscriptionId <id> -Location eastus2

.EXAMPLE
    .\Deploy-Demo.ps1 -WhatIf

.NOTES
    Run .\Initialize-Entra.ps1 before this script. The gateway validates caller tokens against
    the tenant, application, and audience values that this script passes to the template.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$ConfigPath,
    [string]$SubscriptionId,
    [string]$Location,
    [string]$DeploymentLocation,
    [string]$ResourceGroupName,
    [ValidateSet('balanced', 'secure')][string]$DeploymentProfile,
    [string]$TemplateFile,
    [string]$ParameterFile,
    [string]$SeedPrincipalId,
    [string]$ApimApiVersion = '2024-05-01',
    [switch]$SkipPreflight,
    [switch]$SkipClientConfig
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path -Path $PSScriptRoot -ChildPath 'lib\ApimDemo.Common.psm1') -Force

Write-DemoBanner -Title 'APIM Demo deployment' -Subtitle 'Subscription scope Bicep through Azure CLI. Synthetic data only.'

$config = Get-DemoConfig -Path $ConfigPath
$root = Get-DemoRoot

if (-not $SubscriptionId) { $SubscriptionId = [string]$config.azure.subscriptionId }
if (-not $Location) { $Location = [string]$config.azure.location }
if (-not $DeploymentLocation) { $DeploymentLocation = $Location }
if (-not $ResourceGroupName) { $ResourceGroupName = [string]$config.azure.resourceGroupName }
if (-not $DeploymentProfile) { $DeploymentProfile = [string]$config.demo.profile }
if (-not $TemplateFile) { $TemplateFile = Join-Path -Path $root -ChildPath 'infra\main.bicep' }

$networkProfile = if ($DeploymentProfile -eq 'secure') { 'secure-network' } else { 'public' }
$totalSteps = 7
$deploymentName = 'apim-demo-' + (Get-Date).ToUniversalTime().ToString('yyyyMMddHHmmss')

Write-DemoItem -Label 'Configuration file' -Value $config.configPath
Write-DemoItem -Label 'Subscription' -Value $SubscriptionId
Write-DemoItem -Label 'Workload location' -Value $Location
Write-DemoItem -Label 'Deployment metadata location' -Value $DeploymentLocation
Write-DemoItem -Label 'Resource group' -Value ("{0} (created by the template)" -f $ResourceGroupName)
Write-DemoItem -Label 'Network profile' -Value ("{0} maps to {1}" -f $DeploymentProfile, $networkProfile)
Write-DemoItem -Label 'Deployment name' -Value $deploymentName

Assert-DemoTool -Name 'az' -InstallGuidance 'Install the Azure CLI from https://learn.microsoft.com/cli/azure/install-azure-cli'

# ------------------------------------------------------------------------------------
Write-DemoStep -Number 1 -Total $totalSteps -Text 'Preflight'
# ------------------------------------------------------------------------------------

if ($SkipPreflight) {
    Write-DemoWarn 'Preflight skipped by request.'
}
else {
    $preflightScript = Join-Path -Path $PSScriptRoot -ChildPath 'Invoke-Preflight.ps1'
    & $preflightScript -ConfigPath $config.configPath -SubscriptionId $SubscriptionId -Location $Location -DeploymentProfile $DeploymentProfile | Out-Null
    Write-DemoOk 'Preflight completed with no blocking issues.'
}

$preflightState = Read-DemoState -Name 'preflight'
$selectedModel = $null
if ($null -ne $preflightState -and $preflightState.PSObject.Properties['selectedModel']) {
    $selectedModel = $preflightState.selectedModel
}

if ($null -eq $selectedModel) {
    Write-DemoWarn 'No model selection is recorded, so model values come from the configuration file.'
}
else {
    Write-DemoItem -Label 'Model' -Value ("{0} version {1} on {2}" -f $selectedModel.Name, $selectedModel.Version, $selectedModel.DeploymentSku)
}

# ------------------------------------------------------------------------------------
Write-DemoStep -Number 2 -Total $totalSteps -Text 'Identity values for the gateway policies'
# ------------------------------------------------------------------------------------

$entraState = Read-DemoState -Name 'entra'
$entraTenantId = ''
$entraClientApplicationId = ''
$apiAudience = ''

if ($null -ne $entraState) {
    if (-not $entraState.PSObject.Properties['clientApplicationId']) {
        Stop-DemoWithError -Message 'The identity state was written by an earlier version of this package.' `
            -Guidance 'Run .\Initialize-Entra.ps1 again. The demonstration now uses a separate API registration and public client registration, and the gateway needs the public client application id and the version 2 audience claim value.'
    }
    if (-not $entraState.PSObject.Properties['apiAudience']) {
        Stop-DemoWithError -Message 'The identity state records no API audience.' `
            -Guidance 'Run .\Initialize-Entra.ps1 again so that the API registration requests access token version 2 and records apiAudience.'
    }

    $entraTenantId = [string]$entraState.tenantId
    $entraClientApplicationId = [string]$entraState.clientApplicationId
    # Version 2 tokens carry the API application id in the audience claim, so the recorded
    # apiAudience field is the value the gateway must validate, not the identifier URI.
    $apiAudience = [string]$entraState.apiAudience

    Write-DemoOk 'Identity values were read from .demo-state\entra.json.'
    Write-DemoItem -Label 'Tenant id' -Value $entraTenantId
    Write-DemoItem -Label 'API application id' -Value ([string]$entraState.apiApplicationId)
    Write-DemoItem -Label 'Public client application id' -Value $entraClientApplicationId
    Write-DemoItem -Label 'Expected audience' -Value $apiAudience
    Write-DemoInfo 'The gateway validates the audience of the API registration and the application id of the public client.'
}
elseif ($ParameterFile) {
    Write-DemoWarn 'No identity state was found. The supplied parameter file must provide the identity values.'
}
else {
    Stop-DemoWithError -Message 'No identity state was found at .demo-state\entra.json.' `
        -Guidance 'Run .\Initialize-Entra.ps1 first, or pass -ParameterFile with a file that sets entraTenantId, entraClientApplicationId, and apiAudience. Without them the gateway would validate caller tokens against an unset application and every call would fail.'
}

if (-not $ParameterFile) {
    $unsetGuidSentinel = '00000000-0000-0000-0000-000000000000'
    if (-not $entraTenantId -or $entraTenantId -eq $unsetGuidSentinel) {
        Stop-DemoWithError -Message 'The recorded tenant id is missing or still set to the all-zero sentinel.' -Guidance 'Run .\Initialize-Entra.ps1 again.'
    }
    if (-not $entraClientApplicationId -or $entraClientApplicationId -eq $unsetGuidSentinel) {
        Stop-DemoWithError -Message 'The recorded public client application id is missing or still set to the all-zero sentinel.' -Guidance 'Run .\Initialize-Entra.ps1 again.'
    }
    if (-not $apiAudience) {
        Stop-DemoWithError -Message 'The recorded API audience is missing.' `
            -Guidance 'Run .\Initialize-Entra.ps1 again so that the API registration requests access token version 2 and records the audience claim value.'
    }
}

if (-not $SeedPrincipalId) {
    $signedIn = Invoke-AzCommand -Arguments @('ad', 'signed-in-user', 'show', '--query', 'id', '-o', 'tsv') -AllowFailure -Raw -Quiet
    if ($signedIn.Ok -and $signedIn.Output.Trim()) {
        $SeedPrincipalId = $signedIn.Output.Trim()
        Write-DemoOk ("Seeding principal resolved to the signed in user {0}." -f $SeedPrincipalId)
    }
    else {
        Write-DemoWarn 'The signed in object id could not be read, so no Search seeding role assignment will be created.'
        Write-DemoInfo 'Pass -SeedPrincipalId <object-id> to create it, or assign Search Index Data Contributor by hand before seeding.'
    }
}
else {
    Write-DemoItem -Label 'Seeding principal' -Value $SeedPrincipalId
}

# ------------------------------------------------------------------------------------
Write-DemoStep -Number 3 -Total $totalSteps -Text 'Template and parameters'
# ------------------------------------------------------------------------------------

if (-not (Test-Path -LiteralPath $TemplateFile)) {
    Stop-DemoWithError -Message ("The infrastructure template was not found at {0}." -f $TemplateFile) `
        -Guidance 'Supply -TemplateFile to point at another template, or restore the infra folder.'
}

Write-DemoItem -Label 'Template' -Value $TemplateFile

$built = Invoke-AzCommand -Arguments @('bicep', 'build', '--file', $TemplateFile, '--stdout') -AllowFailure
if (-not $built.Ok -or $null -eq $built.Value) {
    Stop-DemoWithError -Message 'The infrastructure template could not be built.' -Guidance ('Bicep reported: ' + $built.Output)
}

$templateScope = 'resourceGroup'
if ($built.Value.PSObject.Properties['$schema'] -and [string]$built.Value.'$schema' -match 'subscriptionDeploymentTemplate') {
    $templateScope = 'subscription'
}
Write-DemoItem -Label 'Template scope' -Value $templateScope

if ($templateScope -ne 'subscription') {
    Stop-DemoWithError -Message 'The template is not a subscription scope template.' `
        -Guidance 'This script runs az deployment sub create because infra\main.bicep owns the resource group. Use a subscription scope template, or deploy the resource group scope template by hand.'
}

$declaredParameters = @()
if ($built.Value.PSObject.Properties['parameters']) {
    $declaredParameters = @($built.Value.parameters.PSObject.Properties.Name)
}
Write-DemoInfo ("The template declares {0} parameters." -f $declaredParameters.Count)

$modelName = if ($null -ne $selectedModel) { [string]$selectedModel.Name } else { [string]@($config.foundry.modelCandidates)[0] }
$modelVersion = if ($null -ne $selectedModel) { [string]$selectedModel.Version } else { '' }
$modelSkuName = if ($null -ne $selectedModel) { [string]$selectedModel.DeploymentSku } else { [string]@($config.foundry.deploymentSkuCandidates)[0] }

$foundryLocation = ''
if ($config.foundry.PSObject.Properties['location']) { $foundryLocation = [string]$config.foundry.location }

# BEGIN TEMPLATE PARAMETER MAP
# Every name below must exist as a parameter in infra\main.bicep. tests\Test-IntegrationContracts.ps1
# compares this block against the template and fails when the two drift apart.
$candidateParameters = [ordered]@{
    location                   = $Location
    resourceGroupName          = $ResourceGroupName
    namePrefix                 = [string]$config.demo.namePrefix
    networkProfile             = $networkProfile
    apimServiceName            = [string]$config.apiManagement.serviceName
    apimSkuName                = [string]$config.apiManagement.sku
    apimSkuCapacity            = [int]$config.apiManagement.capacity
    publisherEmail             = [string]$config.apiManagement.publisherEmail
    publisherName              = [string]$config.apiManagement.publisherName
    logAnalyticsRetentionInDays = [int]$config.observability.retentionDays
    searchSkuName              = [string]$config.search.sku
    searchIndexName            = [string]$config.search.indexName
    foundryLocation            = $foundryLocation
    modelDeploymentName        = [string]$config.foundry.deploymentName
    modelName                  = $modelName
    modelVersion               = $modelVersion
    modelSkuName               = $modelSkuName
    modelCapacity              = [int]$config.foundry.deploymentCapacity
    contentSafetySkuName       = [string]$config.contentSafety.sku
    entraTenantId              = $entraTenantId
    entraClientApplicationId   = $entraClientApplicationId
    apiAudience                = $apiAudience
    seedPrincipalId            = $SeedPrincipalId
    seedPrincipalType          = 'User'
    rateLimitCalls             = [int]$config.limits.callsPerMinute
    llmTokensPerMinute         = [int]$config.limits.tokensPerMinute
    cacheDurationSeconds       = [int]$config.limits.searchCacheSeconds
}
# END TEMPLATE PARAMETER MAP

# Values that must reach the template for the demonstration to work at all.
$requiredParameters = @(
    'location',
    'resourceGroupName',
    'networkProfile',
    'publisherEmail',
    'modelName',
    'modelVersion',
    'modelSkuName',
    'entraTenantId',
    'entraClientApplicationId',
    'apiAudience'
)

$parameterArguments = New-Object System.Collections.Generic.List[string]
$suppliedNames = New-Object System.Collections.Generic.List[string]
$undeclared = New-Object System.Collections.Generic.List[string]
$emptyOptional = New-Object System.Collections.Generic.List[string]

if ($ParameterFile) {
    Write-DemoWarn 'A parameter file was supplied, so no inline parameter is passed. Azure CLI does not accept both.'
    Write-DemoItem -Label 'Parameter file' -Value $ParameterFile

    if (-not (Test-Path -LiteralPath $ParameterFile)) {
        Stop-DemoWithError -Message ("The parameter file was not found at {0}." -f $ParameterFile) -Guidance 'Correct the path and run again.'
    }

    $resolved = $null
    if ($ParameterFile.ToLowerInvariant().EndsWith('.bicepparam')) {
        $compiled = Invoke-AzCommand -Arguments @('bicep', 'build-params', '--file', $ParameterFile, '--stdout') -AllowFailure
        if ($compiled.Ok -and $null -ne $compiled.Value) {
            if ($compiled.Value.PSObject.Properties['parametersJson']) {
                $resolved = ([string]$compiled.Value.parametersJson | ConvertFrom-Json).parameters
            }
            elseif ($compiled.Value.PSObject.Properties['parameters']) {
                $resolved = $compiled.Value.parameters
            }
        }
    }
    else {
        $resolved = (Get-Content -LiteralPath $ParameterFile -Raw -Encoding UTF8 | ConvertFrom-Json).parameters
    }

    if ($null -eq $resolved) {
        Stop-DemoWithError -Message 'The parameter file could not be resolved into parameter values.' `
            -Guidance 'Build it by hand with az bicep build-params and confirm that it compiles.'
    }

    $unsetGuidSentinel = '00000000-0000-0000-0000-000000000000'
    $fileProblems = New-Object System.Collections.Generic.List[string]

    foreach ($name in @('publisherEmail', 'entraClientApplicationId', 'apiAudience')) {
        if (-not $resolved.PSObject.Properties[$name]) {
            $fileProblems.Add("$name is not set")
            continue
        }
        $value = [string]$resolved.$name.value
        if (-not $value) { $fileProblems.Add("$name is empty") }
        elseif ($value -eq $unsetGuidSentinel) { $fileProblems.Add("$name is still set to the all-zero sentinel") }
        elseif ($name -eq 'apiAudience' -and $value -eq 'api://apim-demo') {
            $fileProblems.Add('apiAudience is still set to the sample value api://apim-demo')
        }
    }

    if ($fileProblems.Count -gt 0) {
        Stop-DemoWithError -Message ('The parameter file does not provide valid identity values: ' + ($fileProblems -join '; ')) `
            -Guidance 'Run .\Initialize-Entra.ps1 and set the environment variables that the parameter file reads, or deploy without -ParameterFile so this script supplies the recorded values.'
    }

    Write-DemoOk 'The parameter file supplies valid publisher and identity values.'
}
else {
    foreach ($key in $candidateParameters.Keys) {
        if ($declaredParameters -notcontains $key) { $undeclared.Add($key); continue }

        $value = $candidateParameters[$key]
        if ($value -is [bool]) { $value = if ($value) { 'true' } else { 'false' } }
        $text = [string]$value

        if (-not $text) {
            if ($requiredParameters -contains $key) {
                Stop-DemoWithError -Message ("The required template parameter {0} has no value." -f $key) `
                    -Guidance 'Set the value in scripts\demo-config.local.json, run .\Invoke-Preflight.ps1 for the model values, or run .\Initialize-Entra.ps1 for the identity values.'
            }
            $emptyOptional.Add($key)
            continue
        }

        $parameterArguments.Add(("{0}={1}" -f $key, $text))
        $suppliedNames.Add($key)
    }

    if ($undeclared.Count -gt 0) {
        Stop-DemoWithError -Message ('This script maps parameters that the template does not declare: ' + ($undeclared -join ', ')) `
            -Guidance 'The script and the template have drifted apart. Update the template parameter map in Deploy-Demo.ps1.'
    }

    $missingRequired = @($requiredParameters | Where-Object { $suppliedNames -notcontains $_ })
    if ($missingRequired.Count -gt 0) {
        Stop-DemoWithError -Message ('Required parameters were not passed: ' + ($missingRequired -join ', ')) `
            -Guidance 'Complete scripts\demo-config.local.json, then run .\Invoke-Preflight.ps1 and .\Initialize-Entra.ps1.'
    }

    $templateRequired = New-Object System.Collections.Generic.List[string]
    foreach ($name in $declaredParameters) {
        $declared = $built.Value.parameters.$name
        if (-not $declared.PSObject.Properties['defaultValue'] -and $suppliedNames -notcontains $name) {
            $templateRequired.Add($name)
        }
    }
    if ($templateRequired.Count -gt 0) {
        Stop-DemoWithError -Message ('The template requires parameters that this script does not supply: ' + ($templateRequired -join ', ')) `
            -Guidance 'Add the values to the template parameter map in Deploy-Demo.ps1, or pass -ParameterFile.'
    }

    Write-DemoOk ("{0} parameters will be passed to the template." -f $suppliedNames.Count)
    if ($emptyOptional.Count -gt 0) {
        Write-DemoInfo ('Optional parameters left at the template default: ' + ($emptyOptional -join ', '))
    }
}

# ------------------------------------------------------------------------------------
Write-DemoStep -Number 4 -Total $totalSteps -Text 'Subscription scope deployment'
# ------------------------------------------------------------------------------------

$commonArguments = New-Object System.Collections.Generic.List[string]
$commonArguments.AddRange([string[]]@(
        '--name', $deploymentName,
        '--location', $DeploymentLocation,
        '--subscription', $SubscriptionId,
        '--template-file', $TemplateFile
    ))

if ($ParameterFile) {
    # A .bicepparam file is passed by path. An ARM parameters file is passed with the @ prefix.
    $parameterFileArgument = if ($ParameterFile.ToLowerInvariant().EndsWith('.bicepparam')) {
        $ParameterFile
    }
    else {
        "@$ParameterFile"
    }
    $commonArguments.AddRange([string[]]@('--parameters', $parameterFileArgument))
}
elseif ($parameterArguments.Count -gt 0) {
    $commonArguments.Add('--parameters')
    foreach ($pair in $parameterArguments) { $commonArguments.Add($pair) }
}

if ($WhatIfPreference) {
    Write-DemoWarn 'Running an Azure Resource Manager what if analysis. Nothing is created or changed.'

    $whatIfArguments = New-Object System.Collections.Generic.List[string]
    $whatIfArguments.AddRange([string[]]@('deployment', 'sub', 'what-if'))
    $whatIfArguments.AddRange($commonArguments)

    $analysis = Invoke-AzCommand -Arguments $whatIfArguments.ToArray() -Raw
    Write-Host $analysis.Output
    Write-Host ''
    Write-DemoOk 'What if analysis complete. Run again without -WhatIf to deploy.'
    Write-Host ''
    return
}

if (-not $PSCmdlet.ShouldProcess($SubscriptionId, ("Create subscription scope deployment {0}" -f $deploymentName))) {
    Write-DemoWarn 'Deployment skipped.'
    return
}

$deployArguments = New-Object System.Collections.Generic.List[string]
$deployArguments.AddRange([string[]]@('deployment', 'sub', 'create'))
$deployArguments.AddRange($commonArguments)
$deployArguments.AddRange([string[]]@('-o', 'json'))

Write-DemoInfo 'Deployment can take 30 to 45 minutes when API Management is created for the first time.'
$deployment = Invoke-AzCommand -Arguments $deployArguments.ToArray()
Write-DemoOk 'Subscription scope deployment succeeded.'

# ------------------------------------------------------------------------------------
Write-DemoStep -Number 5 -Total $totalSteps -Text 'Record deployment outputs'
# ------------------------------------------------------------------------------------

$outputs = @{}
if ($null -ne $deployment.Value -and $deployment.Value.PSObject.Properties['properties']) {
    if ($deployment.Value.properties.PSObject.Properties['outputs'] -and $null -ne $deployment.Value.properties.outputs) {
        foreach ($property in $deployment.Value.properties.outputs.PSObject.Properties) {
            $entry = $property.Value
            if ($null -ne $entry -and $entry.PSObject.Properties['value']) {
                $outputs[$property.Name] = $entry.value
            }
            else {
                $outputs[$property.Name] = $entry
            }
        }
    }
}

if ($outputs.Count -eq 0) {
    Stop-DemoWithError -Message 'The deployment returned no outputs.' `
        -Guidance ("Inspect it with: az deployment sub show --name {0} --subscription {1}" -f $deploymentName, $SubscriptionId)
}

function Get-Output {
    param([Parameter(Mandatory)][string]$Name, [string]$Default = '')

    if ($outputs.ContainsKey($Name) -and $null -ne $outputs[$Name]) { return [string]$outputs[$Name] }
    return $Default
}

function Get-OutputArray {
    <#
    .SYNOPSIS
        Reads an array valued deployment output without collapsing it to a string.

    .DESCRIPTION
        Get-Output casts to string, which turns an array output such as subscriptionNames into
        a single space joined value. Anything that has to enumerate an array output must use
        this helper instead, so a name is never derived from a formatted string.
    #>
    param([Parameter(Mandatory)][string]$Name)

    if (-not $outputs.ContainsKey($Name)) { return @() }
    $value = $outputs[$Name]
    if ($null -eq $value) { return @() }
    return @($value | ForEach-Object { [string]$_ } | Where-Object { $_ })
}

$deployedResourceGroup = Get-Output -Name 'resourceGroupName' -Default $ResourceGroupName
$apimName = Get-Output -Name 'apimServiceName'
$gatewayUrl = Get-Output -Name 'apimGatewayUrl'
$searchServiceName = Get-Output -Name 'searchServiceName'
$searchIndexName = Get-Output -Name 'searchIndexName' -Default ([string]$config.search.indexName)
$foundryAccountName = Get-Output -Name 'foundryAccountName'
$apimResourceId = "/subscriptions/$SubscriptionId/resourceGroups/$deployedResourceGroup/providers/Microsoft.ApiManagement/service/$apimName"

Write-DemoItem -Label 'Resource group' -Value $deployedResourceGroup
Write-DemoItem -Label 'API Management' -Value $apimName
Write-DemoItem -Label 'Gateway URL' -Value $gatewayUrl
Write-DemoItem -Label 'Search service' -Value $searchServiceName
Write-DemoItem -Label 'Foundry account' -Value $foundryAccountName

$resources = Invoke-AzCommand -Arguments @(
    'resource', 'list', '--resource-group', $deployedResourceGroup, '--subscription', $SubscriptionId,
    '--query', '[].{id:id,name:name,type:type}', '-o', 'json'
) -AllowFailure

$recordedResources = @()
if ($resources.Ok -and $null -ne $resources.Value) { $recordedResources = @($resources.Value) }

$state = [ordered]@{
    generatedAtUtc     = (Get-Date).ToUniversalTime().ToString('o')
    subscriptionId     = $SubscriptionId
    resourceGroupName  = $deployedResourceGroup
    location           = $Location
    deploymentLocation = $DeploymentLocation
    profile            = $DeploymentProfile
    networkProfile     = Get-Output -Name 'networkProfile' -Default $networkProfile
    deploymentName     = $deploymentName
    deploymentScope    = 'subscription'
    templateFile       = $TemplateFile
    apimName           = $apimName
    apimResourceId     = $apimResourceId
    gatewayUrl         = $gatewayUrl
    gatewayHost        = Get-Output -Name 'apimGatewayHost'
    developerPortalUrl = Get-Output -Name 'apimDeveloperPortalUrl'
    apimPrincipalId    = Get-Output -Name 'apimPrincipalId'
    searchName         = $searchServiceName
    searchEndpoint     = Get-Output -Name 'searchEndpoint'
    searchIndexName    = $searchIndexName
    foundryAccount     = $foundryAccountName
    foundryEndpoint    = Get-Output -Name 'foundryEndpoint'
    modelDeployment    = Get-Output -Name 'modelDeploymentName'
    modelDescriptor    = Get-Output -Name 'modelDescriptor'
    modelName          = $modelName
    modelVersion       = $modelVersion
    entraTenantId      = $entraTenantId
    entraApiApplicationId = $(if ($null -ne $entraState -and $entraState.PSObject.Properties['apiApplicationId']) { [string]$entraState.apiApplicationId } else { '' })
    entraClientApplicationId = $entraClientApplicationId
    apiAudience        = $apiAudience
    seedPrincipalId    = $SeedPrincipalId
    resources          = $recordedResources
    outputs            = $outputs
    syntheticDataOnly  = $true
}
Save-DemoState -Name 'deployment' -Data $state | Out-Null
Write-DemoOk ("Recorded {0} resource identifiers for teardown." -f $recordedResources.Count)

# ------------------------------------------------------------------------------------
Write-DemoStep -Number 6 -Total $totalSteps -Text 'Read the demonstration subscription keys'
# ------------------------------------------------------------------------------------

# infra\modules\apim-products.bicep creates one subscription per product and returns both
# resource names in the subscriptionNames output. The names are read from that output rather
# than hardcoded here, so renaming a subscription in the template can never leave this script
# reading a resource that no longer exists.
#
# The external reseller partner product excludes the AI Assistant API, so the two keys are not
# interchangeable. This step is fail closed: a deployment that succeeded but did not surface
# both keys stops the script. Continuing would leave client\.env pointing at the gateway with a
# key that does not open it, and every live request in the collection would fail with a
# misleading 401 that looks like an identity problem.

$expectedSubscriptionNames = @(
    [string]$config.apiManagement.internalSubscriptionName,
    [string]$config.apiManagement.partnerSubscriptionName
)
$subscriptionNames = Get-OutputArray -Name 'subscriptionNames'

if ($subscriptionNames.Count -eq 0) {
    Stop-DemoWithError -Message 'The deployment did not return the subscriptionNames output.' `
        -Guidance 'infra\main.bicep must expose output subscriptionNames from modules\apim-products.bicep. Redeploy after the template exposes it.'
}

if ($subscriptionNames.Count -ne $expectedSubscriptionNames.Count) {
    Stop-DemoWithError -Message ("The subscriptionNames output returned {0} names. Exactly {1} are required, one per API Management product." -f `
            $subscriptionNames.Count, $expectedSubscriptionNames.Count) `
        -Guidance ("Returned: " + ($subscriptionNames -join ', ') + ". Expected: " + ($expectedSubscriptionNames -join ', ') + ".")
}

$unexpectedNames = @($subscriptionNames | Where-Object { $expectedSubscriptionNames -notcontains $_ })
if ($unexpectedNames.Count -gt 0) {
    Stop-DemoWithError -Message ("The subscriptionNames output does not match the configured subscription resources: " + ($unexpectedNames -join ', ')) `
        -Guidance ("scripts\demo-config.example.json declares " + ($expectedSubscriptionNames -join ' and ') + ". Update the configuration or the template so both agree.")
}

# Product association is derived from the configuration, never from the position of a name in
# the output array, so a template that returns the two names in a different order still records
# each key under the correct product.
$subscriptionTargets = @(
    [ordered]@{
        Product      = 'internal'
        ProductId    = [string]$config.apiManagement.internalProductId
        ResourceName = [string]$config.apiManagement.internalSubscriptionName
        DisplayName  = 'Internal catalog staff demonstration subscription'
    },
    [ordered]@{
        Product      = 'partner'
        ProductId    = [string]$config.apiManagement.partnerProductId
        ResourceName = [string]$config.apiManagement.partnerSubscriptionName
        DisplayName  = 'External reseller partner demonstration subscription'
    }
)

if (-not $apimName) {
    Stop-DemoWithError -Message 'The deployment did not return apimServiceName, so no subscription key could be read.' `
        -Guidance ("Inspect it with: az deployment sub show --name {0} --subscription {1}" -f $deploymentName, $SubscriptionId)
}

$keyRecord = [ordered]@{
    generatedAtUtc    = (Get-Date).ToUniversalTime().ToString('o')
    apimName          = $apimName
    resourceGroupName = $deployedResourceGroup
    subscriptionNames = $subscriptionNames
    note              = 'Gateway subscription keys. Stored only in the ignored .demo-state directory. Do not share, print, or commit this file.'
}

$keyFailures = New-Object System.Collections.Generic.List[string]

foreach ($target in $subscriptionTargets) {
    $listSecretsUrl = "https://management.azure.com{0}/subscriptions/{1}/listSecrets?api-version={2}" -f `
        $apimResourceId, $target.ResourceName, $ApimApiVersion

    $secrets = Invoke-AzCommand -Arguments @(
        'rest', '--method', 'post', '--url', $listSecretsUrl, '-o', 'json'
    ) -AllowFailure -Quiet

    if (-not $secrets.Ok) {
        $keyFailures.Add(("{0}: the listSecrets call failed. {1}" -f $target.ResourceName, $secrets.Output))
        continue
    }
    if ($null -eq $secrets.Value -or -not $secrets.Value.PSObject.Properties['primaryKey'] -or -not [string]$secrets.Value.primaryKey) {
        $keyFailures.Add(("{0}: the listSecrets response carried no primaryKey." -f $target.ResourceName))
        continue
    }

    $keyRecord[$target.Product] = [ordered]@{
        productId                = $target.ProductId
        subscriptionResourceName = $target.ResourceName
        displayName              = $target.DisplayName
        primaryKey               = [string]$secrets.Value.primaryKey
        secondaryKey             = [string]$secrets.Value.secondaryKey
    }
    Write-DemoOk ("Subscription key for {0} was recorded." -f $target.ResourceName)
}

if ($keyFailures.Count -gt 0) {
    Stop-DemoWithError -Message ("{0} of {1} subscription keys could not be read after a successful deployment." -f `
            $keyFailures.Count, $subscriptionTargets.Count) `
        -Guidance ("Failures: " + ($keyFailures -join ' | ') + ". Confirm the signed in identity can call listSecrets on the API Management service, then rerun this script.")
}

Save-DemoState -Name 'apim-subscription' -Data $keyRecord | Out-Null
Write-DemoInfo ("{0} of {1} keys written to .demo-state\apim-subscription.json. No key value is printed by this package." -f `
        $subscriptionTargets.Count, $subscriptionTargets.Count)

# ------------------------------------------------------------------------------------
Write-DemoStep -Number 7 -Total $totalSteps -Text 'Prepare the client'
# ------------------------------------------------------------------------------------

if ($SkipClientConfig) {
    Write-DemoWarn 'Client preparation skipped by request.'
}
elseif (-not $gatewayUrl) {
    Write-DemoWarn 'No gateway URL was returned, so client\.env was not updated.'
}
else {
    $setMode = Join-Path -Path $PSScriptRoot -ChildPath 'Set-DemoMode.ps1'
    if (Test-Path -LiteralPath $setMode) {
        & $setMode -Mode Live -GatewayUrl $gatewayUrl | Out-Null
        Write-DemoOk 'client\.env now points at the gateway.'
    }
}

Write-DemoSection -Text 'Deployment summary'
Write-DemoItem -Label 'Gateway URL' -Value $gatewayUrl
Write-DemoItem -Label 'Products API' -Value ("{0}/products/v1" -f $gatewayUrl)
Write-DemoItem -Label 'Document Search API' -Value ("{0}/documents/v1" -f $gatewayUrl)
Write-DemoItem -Label 'AI Assistant API' -Value ("{0}/assistant/v1" -f $gatewayUrl)
Write-DemoItem -Label 'Deployment state' -Value (Get-DemoStatePath -Name 'deployment')
Write-DemoItem -Label 'APIs and policies' -Value 'deployed by the template, not imported by this script'

Write-Host ''
Write-DemoOk 'Deployment complete.'
Write-DemoInfo 'Next: .\Seed-Search.ps1'
Write-DemoInfo 'Then:  .\Get-DemoToken.ps1 -Role ProductAdmin'
Write-DemoInfo 'Then:  .\Test-Demo.ps1'
Write-Host ''
