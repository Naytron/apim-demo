#Requires -Version 5.1
<#
.SYNOPSIS
    Static regression checks for the live deployment and identity contracts.

.DESCRIPTION
    These checks catch the integration faults that only appear during a real deployment, long
    after a local run looks healthy:

      1. Deploying a subscription scope template with a resource group scope command.
      2. Passing parameter names that the template does not declare, or omitting required ones.
      3. Deploying without the Microsoft Entra values that the gateway policies validate.
      4. Importing APIs or policies again after the template already deployed them.
      5. Losing the gateway subscription key, or printing it.
      6. Assigning every demonstration role to one identity, which makes the lower privilege
         personas unreachable because API Management selects the highest role in the token.

    Everything here is static analysis of the scripts and the template. Nothing is deployed and
    no Azure or Microsoft Entra call is made.

.PARAMETER Path
    Repository root. Defaults to the parent of the tests folder.

.EXAMPLE
    .\Test-IntegrationContracts.ps1
#>
[CmdletBinding()]
param(
    [string]$Path
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = if ($Path) { $Path } else { Split-Path -Path $PSScriptRoot -Parent }
$results = New-Object System.Collections.Generic.List[object]

function Add-Result {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][ValidateSet('PASS', 'FAIL', 'WARN', 'PENDING')][string]$Status,
        [string]$Detail = ''
    )

    $results.Add([pscustomobject]@{ Name = $Name; Status = $Status; Detail = $Detail })

    $color = switch ($Status) {
        'PASS' { 'Green' }
        'WARN' { 'Yellow' }
        'PENDING' { 'DarkCyan' }
        default { 'Red' }
    }
    Write-Host ("   {0,-8} {1}" -f $Status, $Name) -ForegroundColor $color
    if ($Detail -and $Status -ne 'PASS') { Write-Host ("            {0}" -f $Detail) -ForegroundColor Yellow }
}

function Assert-Contains {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Content,
        [Parameter(Mandatory)][string]$Pattern,
        [string]$Detail = ''
    )

    $found = [bool]([regex]::IsMatch($Content, $Pattern))
    Add-Result -Name $Name -Status $(if ($found) { 'PASS' } else { 'FAIL' }) -Detail $(if ($found) { '' } else { $Detail })
    return $found
}

function Assert-NotContains {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Content,
        [Parameter(Mandatory)][string]$Pattern,
        [string]$Detail = ''
    )

    $found = [bool]([regex]::IsMatch($Content, $Pattern))
    Add-Result -Name $Name -Status $(if ($found) { 'FAIL' } else { 'PASS' }) -Detail $(if ($found) { $Detail } else { '' })
    return (-not $found)
}

Write-Host ''
Write-Host '-- DEPLOYMENT AND IDENTITY CONTRACT CHECKS --------------------------------' -ForegroundColor Cyan
Write-Host ("   root  {0}" -f $repoRoot)
Write-Host ''

$deployPath = Join-Path -Path $repoRoot -ChildPath 'scripts\Deploy-Demo.ps1'
$entraPath = Join-Path -Path $repoRoot -ChildPath 'scripts\Initialize-Entra.ps1'
$modePath = Join-Path -Path $repoRoot -ChildPath 'scripts\Set-DemoMode.ps1'
$removePath = Join-Path -Path $repoRoot -ChildPath 'scripts\Remove-Demo.ps1'
$templatePath = Join-Path -Path $repoRoot -ChildPath 'infra\main.bicep'

foreach ($required in @($deployPath, $entraPath, $modePath, $removePath)) {
    if (-not (Test-Path -LiteralPath $required)) {
        Add-Result -Name ("required script {0}" -f (Split-Path -Path $required -Leaf)) -Status 'FAIL' -Detail 'The script is missing.'
    }
}

$deploy = Get-Content -LiteralPath $deployPath -Raw -Encoding UTF8
$entra = Get-Content -LiteralPath $entraPath -Raw -Encoding UTF8
$mode = Get-Content -LiteralPath $modePath -Raw -Encoding UTF8
$remove = Get-Content -LiteralPath $removePath -Raw -Encoding UTF8

# ------------------------------------------------------------------------------------
# 1. Deployment scope
# ------------------------------------------------------------------------------------

Assert-Contains -Name 'deployment uses the subscription scope create command' -Content $deploy `
    -Pattern "'deployment',\s*'sub',\s*'create'" `
    -Detail 'infra\main.bicep is targetScope subscription, so the script must run az deployment sub create.' | Out-Null

Assert-NotContains -Name 'deployment does not use the resource group scope command' -Content $deploy `
    -Pattern "'deployment',\s*'group',\s*'create'" `
    -Detail 'az deployment group create cannot deploy a subscription scope template.' | Out-Null

Assert-Contains -Name 'subscription deployment passes a metadata location' -Content $deploy `
    -Pattern "'--location',\s*\`$DeploymentLocation" `
    -Detail 'az deployment sub create requires --location for the deployment metadata.' | Out-Null

Assert-NotContains -Name 'script does not create the resource group itself' -Content $deploy `
    -Pattern "'group',\s*'create'" `
    -Detail 'The template owns the resource group, so the script must not create it separately.' | Out-Null

Assert-Contains -Name 'script verifies the compiled template scope' -Content $deploy `
    -Pattern 'subscriptionDeploymentTemplate' `
    -Detail 'The script should confirm the built template is subscription scope before deploying.' | Out-Null

Assert-Contains -Name 'what if analysis uses the non mutating command' -Content $deploy `
    -Pattern "'deployment',\s*'sub',\s*'what-if'" `
    -Detail '-WhatIf must run az deployment sub what-if rather than a create.' | Out-Null

$whatIfIndex = $deploy.IndexOf("'deployment', 'sub', 'what-if'")
$createIndex = $deploy.IndexOf("'deployment', 'sub', 'create'")
Add-Result -Name 'what if path returns before the create path' `
    -Status $(if ($whatIfIndex -gt 0 -and $createIndex -gt $whatIfIndex) { 'PASS' } else { 'FAIL' }) `
    -Detail ("what-if at {0}, create at {1}" -f $whatIfIndex, $createIndex)

# ------------------------------------------------------------------------------------
# 2. Template parameter map
# ------------------------------------------------------------------------------------

$deployLines = Get-Content -LiteralPath $deployPath -Encoding UTF8
$startLine = ($deployLines | Select-String -Pattern 'BEGIN TEMPLATE PARAMETER MAP' | Select-Object -First 1)
$endLine = ($deployLines | Select-String -Pattern 'END TEMPLATE PARAMETER MAP' | Select-Object -First 1)

$mappedParameters = New-Object System.Collections.Generic.List[string]

if ($null -eq $startLine -or $null -eq $endLine) {
    Add-Result -Name 'template parameter map is delimited for review' -Status 'FAIL' `
        -Detail 'The BEGIN and END TEMPLATE PARAMETER MAP markers were not found in Deploy-Demo.ps1.'
}
else {
    Add-Result -Name 'template parameter map is delimited for review' -Status 'PASS'
    for ($index = $startLine.LineNumber; $index -lt ($endLine.LineNumber - 1); $index++) {
        if ($deployLines[$index] -match '^\s{4}([A-Za-z][A-Za-z0-9]*)\s*=') { $mappedParameters.Add($Matches[1]) }
    }
}

$expectedParameters = @(
    'location', 'resourceGroupName', 'namePrefix', 'networkProfile',
    'apimServiceName', 'apimSkuName', 'apimSkuCapacity', 'publisherEmail', 'publisherName',
    'logAnalyticsRetentionInDays', 'searchSkuName', 'searchIndexName',
    'foundryLocation', 'modelDeploymentName', 'modelName', 'modelVersion', 'modelSkuName', 'modelCapacity',
    'contentSafetySkuName', 'rateLimitCalls', 'llmTokensPerMinute', 'cacheDurationSeconds',
    'entraTenantId', 'entraClientApplicationId', 'apiAudience', 'seedPrincipalId'
)

$missingExpected = @($expectedParameters | Where-Object { $mappedParameters -notcontains $_ })
Add-Result -Name 'parameter map covers every required template parameter' `
    -Status $(if ($missingExpected.Count -eq 0) { 'PASS' } else { 'FAIL' }) -Detail ('missing: ' + ($missingExpected -join ', '))

$staleParameters = @(
    'apimPublisherEmail', 'apimPublisherName', 'apimCapacity', 'apimSku',
    'searchName', 'foundryAccountName', 'foundryProjectName', 'modelDeploymentSkuName',
    'contentSafetyName', 'logAnalyticsName', 'appInsightsName', 'retentionInDays',
    'deployPrivateNetworking', 'environmentName', 'assistantCallsPerMinute',
    'callsPerMinute', 'tokensPerMinute', 'searchCacheSeconds'
)
$foundStale = @($staleParameters | Where-Object { $mappedParameters -contains $_ })
Add-Result -Name 'parameter map carries no names from the earlier template' `
    -Status $(if ($foundStale.Count -eq 0) { 'PASS' } else { 'FAIL' }) -Detail ('stale: ' + ($foundStale -join ', '))

Assert-Contains -Name 'balanced profile maps to the public network profile' -Content $deploy `
    -Pattern "'secure-network'\s*\}\s*else\s*\{\s*'public'" `
    -Detail 'The script must translate the demo profile into the template networkProfile values public and secure-network.' | Out-Null

if (-not (Test-Path -LiteralPath $templatePath)) {
    Add-Result -Name 'parameter map matches infra\main.bicep' -Status 'PENDING' `
        -Detail 'infra\main.bicep is not present. Owned by the infrastructure scope of this package.'
}
else {
    $templateText = Get-Content -LiteralPath $templatePath -Raw -Encoding UTF8
    $declared = @([regex]::Matches($templateText, '(?m)^param\s+([A-Za-z][A-Za-z0-9]*)') | ForEach-Object { $_.Groups[1].Value })

    $notDeclared = @($mappedParameters | Where-Object { $declared -notcontains $_ })
    Add-Result -Name 'parameter map matches infra\main.bicep' `
        -Status $(if ($notDeclared.Count -eq 0) { 'PASS' } else { 'FAIL' }) `
        -Detail ('names the template does not declare: ' + ($notDeclared -join ', '))

    $templateRequired = @([regex]::Matches($templateText, '(?m)^param\s+([A-Za-z][A-Za-z0-9]*)\s+\w+\s*$') | ForEach-Object { $_.Groups[1].Value })
    $requiredNotMapped = @($templateRequired | Where-Object { $mappedParameters -notcontains $_ })
    Add-Result -Name 'every template parameter without a default is supplied' `
        -Status $(if ($requiredNotMapped.Count -eq 0) { 'PASS' } else { 'FAIL' }) `
        -Detail ('required but not mapped: ' + ($requiredNotMapped -join ', '))

    $profileValues = @([regex]::Matches($templateText, "(?m)^\s*'(public|secure-network)'") | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
    Add-Result -Name 'template network profile values are the ones the script sends' `
        -Status $(if ($profileValues.Count -eq 2) { 'PASS' } else { 'WARN' }) -Detail ($profileValues -join ', ')
}

# ------------------------------------------------------------------------------------
# 3. Microsoft Entra values
# ------------------------------------------------------------------------------------

Assert-Contains -Name 'deployment reads the recorded identity state' -Content $deploy `
    -Pattern "Read-DemoState\s+-Name\s+'entra'" `
    -Detail 'The script must read .demo-state\entra.json so the gateway validates real tokens.' | Out-Null

Assert-Contains -Name 'tenant id is taken from the identity state' -Content $deploy `
    -Pattern '\$entraTenantId\s*=\s*\[string\]\$entraState\.tenantId' -Detail 'entraTenantId must come from the recorded tenantId.' | Out-Null

Assert-Contains -Name 'client application id is taken from the identity state' -Content $deploy `
    -Pattern '\$entraClientApplicationId\s*=\s*\[string\]\$entraState\.clientApplicationId' `
    -Detail 'entraClientApplicationId must be the public client registration, not the API registration.' | Out-Null

Assert-Contains -Name 'deployment rejects identity state from the earlier single application model' -Content $deploy `
    -Pattern "PSObject\.Properties\['clientApplicationId'\]" `
    -Detail 'State written before the two registration refactor must be rejected with clear guidance.' | Out-Null

Assert-Contains -Name 'api audience is taken from the identity state' -Content $deploy `
    -Pattern '\$apiAudience\s*=\s*\[string\]\$entraState\.apiAudience' -Detail 'apiAudience must come from the recorded version 2 audience value.' | Out-Null

Assert-Contains -Name 'deployment stops when identity state is missing and no parameter file is supplied' -Content $deploy `
    -Pattern 'No identity state was found at' -Detail 'The script must fail clearly rather than deploy a gateway that rejects every call.' | Out-Null

Assert-Contains -Name 'a supplied parameter file is validated for identity values' -Content $deploy `
    -Pattern 'does not provide valid identity values' -Detail 'A parameter file must be checked for placeholder identity values.' | Out-Null

Assert-Contains -Name 'seed principal id defaults to the signed in user' -Content $deploy `
    -Pattern "'ad',\s*'signed-in-user',\s*'show'" -Detail 'seedPrincipalId should default to the signed in object id so Search seeding role assignments are created.' | Out-Null

# ------------------------------------------------------------------------------------
# 4. No redundant post deployment imports
# ------------------------------------------------------------------------------------

Assert-NotContains -Name 'no API import after deployment' -Content $deploy `
    -Pattern "'apim',\s*'api',\s*'import'" `
    -Detail 'The template deploys the OpenAPI definitions, version sets, and revisions. Importing again overwrites the version set configuration.' | Out-Null

Assert-NotContains -Name 'no policy import loop after deployment' -Content $deploy `
    -Pattern 'policies/policy\?api-version|policies\\\\\{0\}\.xml|apis/\{1\}/policies' `
    -Detail 'The template deploys the API and operation policies.' | Out-Null

Assert-NotContains -Name 'no lookup of a policy file per API id' -Content $deploy `
    -Pattern '\{0\}\.xml' -Detail 'policies\<api-id>.xml does not exist. The policy files are organized per API folder.' | Out-Null

Assert-NotContains -Name 'no skip switches for removed import steps' -Content $deploy `
    -Pattern 'SkipApiImport|SkipPolicyImport' -Detail 'Those switches described steps that no longer exist.' | Out-Null

# ------------------------------------------------------------------------------------
# 5. Deployment outputs and the gateway subscription key
# ------------------------------------------------------------------------------------

Assert-Contains -Name 'deployment outputs are unwrapped from their value envelope' -Content $deploy `
    -Pattern "PSObject\.Properties\['value'\]" -Detail 'Each Azure Resource Manager output is an object with a value property.' | Out-Null

Assert-Contains -Name 'state is populated from deployment outputs' -Content $deploy `
    -Pattern "Get-Output\s+-Name\s+'apimGatewayUrl'" -Detail 'The gateway URL must come from the deployment output, not from a configuration guess.' | Out-Null

Assert-Contains -Name 'subscription resource names come from the deployment output' -Content $deploy `
    -Pattern "Get-OutputArray\s+-Name\s+'subscriptionNames'" `
    -Detail 'The subscription resource names must be read from the subscriptionNames deployment output, not hardcoded in the script.' | Out-Null

Assert-Contains -Name 'array outputs are read without collapsing to a string' -Content $deploy `
    -Pattern '(?s)function Get-OutputArray.{0,1600}ForEach-Object \{ \[string\]\$_ \}' `
    -Detail 'Get-Output casts to string, which would turn subscriptionNames into one space joined value.' | Out-Null

Assert-NotContains -Name 'subscription resource names are not literals in the key step' -Content $deploy `
    -Pattern "ResourceName\s*=\s*'apim-demo-(internal|partner)-sub'" `
    -Detail 'Read the names from the deployment output and the configuration file instead of writing them into the retrieval step.' | Out-Null

Assert-Contains -Name 'a missing subscriptionNames output stops the deployment script' -Content $deploy `
    -Pattern '(?s)\$subscriptionNames\.Count -eq 0.{0,200}Stop-DemoWithError' `
    -Detail 'A successful deployment that returns no subscription names must fail loudly.' | Out-Null

Assert-Contains -Name 'a subscriptionNames output of the wrong size stops the deployment script' -Content $deploy `
    -Pattern '(?s)\$subscriptionNames\.Count -ne \$expectedSubscriptionNames\.Count.{0,320}Stop-DemoWithError' `
    -Detail 'Exactly one subscription per product is required, so any other count is a failure.' | Out-Null

Assert-Contains -Name 'unexpected subscription names stop the deployment script' -Content $deploy `
    -Pattern '(?s)\$unexpectedNames\.Count -gt 0.{0,240}Stop-DemoWithError' `
    -Detail 'A name the configuration does not declare means the template and the tooling disagree.' | Out-Null

Assert-Contains -Name 'a failed listSecrets call stops the deployment script' -Content $deploy `
    -Pattern '(?s)\$keyFailures\.Count -gt 0.{0,320}Stop-DemoWithError' `
    -Detail 'A key that cannot be read after a successful deployment must fail, not warn.' | Out-Null

Assert-NotContains -Name 'no partial key result is written after a successful deployment' -Content $deploy `
    -Pattern '\$readCount -gt 0|No subscription key could be read' `
    -Detail 'The earlier best effort path let the script continue with a sentinel key.' | Out-Null

Assert-Contains -Name 'each recorded key names the product it belongs to' -Content $deploy `
    -Pattern '(?m)^\s*productId\s*=\s*\$target\.ProductId' `
    -Detail 'Product association must be explicit, so the order of the output array cannot mislabel a key.' | Out-Null

Assert-Contains -Name 'a sentinel key is only written when nothing was ever recorded' -Content $mode `
    -Pattern '(?s)if \(-not \$SubscriptionKey\) \{.{0,200}Write-DemoWarn' `
    -Detail 'The sentinel path must warn and must only apply before a deployment has recorded a key.' | Out-Null

Assert-Contains -Name 'the deployment records both keys before the client is prepared' -Content $deploy `
    -Pattern "(?s)Save-DemoState -Name 'apim-subscription'.{0,2400}Write-DemoStep -Number 7" `
    -Detail 'The key step must complete, or stop the script, before Set-DemoMode is invoked.' | Out-Null

Assert-NotContains -Name 'no dead key recording flag survives the fail closed rewrite' -Content $deploy `
    -Pattern 'subscriptionKeyRecorded' `
    -Detail 'The flag existed only to warn after a partial key read, which is now a hard stop.' | Out-Null

Assert-Contains -Name 'subscription key is read with the list secrets operation' -Content $deploy `
    -Pattern 'listSecrets\?api-version=' -Detail 'Azure CLI has no apim subscription command, so the management API is called directly.' | Out-Null

Assert-Contains -Name 'subscription key is saved to its own state file' -Content $deploy `
    -Pattern "Save-DemoState\s+-Name\s+'apim-subscription'" -Detail 'The key belongs only in .demo-state\apim-subscription.json.' | Out-Null

Assert-NotContains -Name 'subscription key is never printed' -Content $deploy `
    -Pattern 'Write-Host[^\r\n]*primaryKey|Write-DemoItem[^\r\n]*primaryKey|Write-DemoInfo[^\r\n]*primaryKey' `
    -Detail 'The key value must never reach the console.' | Out-Null

Assert-Contains -Name 'client mode is set to live after deployment' -Content $deploy `
    -Pattern "-Mode\s+Live\s+-GatewayUrl" -Detail 'Deployment should leave the REST Client collection pointing at the gateway.' | Out-Null

Assert-Contains -Name 'client mode reads the recorded subscription key' -Content $mode `
    -Pattern "Read-DemoState\s+-Name\s+'apim-subscription'" -Detail 'Set-DemoMode must read the key that Deploy-Demo recorded.' | Out-Null

$stateKeys = @('apimName', 'foundryAccount', 'resourceGroupName', 'subscriptionId', 'location', 'resources')
$missingStateKeys = @($stateKeys | Where-Object { $deploy -notmatch ('(?m)^\s*' + $_ + '\s*=') })
Add-Result -Name 'deployment state carries every key that teardown reads' `
    -Status $(if ($missingStateKeys.Count -eq 0) { 'PASS' } else { 'FAIL' }) -Detail ('missing: ' + ($missingStateKeys -join ', '))

Assert-Contains -Name 'teardown still reads the recorded deployment state' -Content $remove `
    -Pattern "Read-DemoState\s+-Name\s+'deployment'" -Detail 'Teardown must refuse to guess.' | Out-Null

# ------------------------------------------------------------------------------------
# 6. Single role persona semantics
# ------------------------------------------------------------------------------------

Assert-Contains -Name 'identity script validates the persona role values' -Content $entra `
    -Pattern 'ValidateSet\(''ProductAdmin'',\s*''ProductEditor'',\s*''Partner\.Read'',\s*''ReadOnly''\)' `
    -Detail 'Add a ValidateSet with the four demonstration roles.' | Out-Null

Assert-Contains -Name 'identity script declares the persona role parameter' -Content $entra `
    -Pattern '\[string\]\$SignedInUserRole' `
    -Detail 'Add -SignedInUserRole so exactly one persona is selected.' | Out-Null

Assert-Contains -Name 'persona role defaults to ProductAdmin' -Content $entra `
    -Pattern '\$SignedInUserRole\s*=\s*''ProductAdmin''' -Detail 'The default persona is ProductAdmin.' | Out-Null

Assert-Contains -Name 'exactly one role is selected for assignment' -Content $entra `
    -Pattern '\$_\.value -eq \$SignedInUserRole' -Detail 'The script must select one role rather than iterate over all of them.' | Out-Null

Assert-NotContains -Name 'no loop assigns every demonstration role' -Content $entra `
    -Pattern 'foreach\s*\(\$definition in \$roleDefinitions\)' `
    -Detail 'API Management selects the highest role in the token, so a user holding all four roles can never act as a lower privilege persona.' | Out-Null

Assert-Contains -Name 'previous demonstration roles are removed first' -Content $entra `
    -Pattern "'--method',\s*'delete'[\s\S]{0,200}appRoleAssignments/" `
    -Detail 'Switching personas must remove the earlier role assignment for this application.' | Out-Null

Assert-Contains -Name 'a failed removal stops the script' -Content $entra `
    -Pattern 'A previous demonstration role could not be removed' -Detail 'Leaving two roles in place would silently break the persona demonstration.' | Out-Null

Assert-Contains -Name 'assigned persona role is recorded in state' -Content $entra `
    -Pattern 'signedInUserRole\s*=' -Detail 'The assigned role belongs in .demo-state\entra.json.' | Out-Null

Assert-Contains -Name 'token claim behavior is explained to the presenter' -Content $entra `
    -Pattern 'keep their claims until they expire' -Detail 'The script should explain that earlier tokens keep their claims, which is how several personas are prepared.' | Out-Null

Assert-Contains -Name 'public client device code flow is preserved' -Content $entra `
    -Pattern "'--is-fallback-public-client',\s*'true'" -Detail 'The application must stay a public client.' | Out-Null

$secretResetPattern = 'credential' + ' reset'
Assert-NotContains -Name 'no client secret is created' -Content $entra -Pattern $secretResetPattern `
    -Detail 'The demonstration must never create a client secret.' | Out-Null

# ------------------------------------------------------------------------------------
# 7. Two registration identity model
# ------------------------------------------------------------------------------------

$createCalls = @([regex]::Matches($entra, "'ad',\s*'app',\s*'create'")).Count
Add-Result -Name 'identity script creates two application registrations' `
    -Status $(if ($createCalls -ge 2) { 'PASS' } else { 'FAIL' }) `
    -Detail ("found {0} application create calls. The documented pattern for testing a protected web API uses a separate API registration and public client registration." -f $createCalls)

Assert-Contains -Name 'API registration is created with its own display name' -Content $entra `
    -Pattern "'--display-name',\s*\`$apiDisplayName" -Detail 'The API registration needs its own display name.' | Out-Null

Assert-Contains -Name 'public client registration is created with its own display name' -Content $entra `
    -Pattern "'--display-name',\s*\`$clientDisplayName" -Detail 'The public client registration needs its own display name.' | Out-Null

Assert-Contains -Name 'API and client display names are distinct by default' -Content $entra `
    -Pattern "Default\s+'APIM Demo API'[\s\S]{0,400}Default\s+'APIM Demo Public Client'" `
    -Detail 'The two registrations must not share a display name.' | Out-Null

Assert-Contains -Name 'identifier URI belongs to the API registration' -Content $entra `
    -Pattern '\$identifierUri\s*=\s*"api://\$apiApplicationId"' `
    -Detail 'The identifier URI must be built from the API application id, not the client application id.' | Out-Null

Assert-Contains -Name 'API registration exposes a delegated scope' -Content $entra `
    -Pattern 'oauth2PermissionScopes' -Detail 'The API registration must expose a delegated scope such as access_as_user.' | Out-Null

Assert-Contains -Name 'delegated scope defaults to access_as_user' -Content $entra `
    -Pattern "Default\s+'access_as_user'" -Detail 'Use the documented default scope name.' | Out-Null

Assert-Contains -Name 'delegated scope allows user consent' -Content $entra `
    -Pattern "type\s*=\s*'User'" -Detail 'A delegated scope of type User avoids an admin consent requirement.' | Out-Null

Assert-Contains -Name 'public client requests the delegated permission to the API scope' -Content $entra `
    -Pattern 'requiredResourceAccess[\s\S]{0,300}resourceAppId\s*=\s*\$apiApplicationId[\s\S]{0,200}type\s*=\s*''Scope''' `
    -Detail 'The client registration must hold a delegated permission to the API scope.' | Out-Null

Assert-Contains -Name 'public client settings are applied to the client registration' -Content $entra `
    -Pattern "'ad',\s*'app',\s*'update',\s*'--id',\s*\`$clientApplicationId[\s\S]{0,300}--is-fallback-public-client" `
    -Detail 'The client registration must be a public client.' | Out-Null

Assert-Contains -Name 'API registration is checked for credentials' -Content $entra `
    -Pattern "Assert-NoCredential -ApplicationId \`$apiApplicationId -Label 'API'" `
    -Detail 'The API registration may not carry a secret or certificate.' | Out-Null

Assert-Contains -Name 'public client registration is checked for credentials' -Content $entra `
    -Pattern "Assert-NoCredential -ApplicationId \`$clientApplicationId -Label 'public client'" `
    -Detail 'The public client registration may not carry a secret or certificate.' | Out-Null

Assert-Contains -Name 'role assignments target the API service principal' -Content $entra `
    -Pattern 'resourceId\s*=\s*\$apiServicePrincipalId' `
    -Detail 'App roles are exposed by the API registration, so assignments belong on the API service principal.' | Out-Null

Assert-Contains -Name 'existing assignments are filtered by the API service principal' -Content $entra `
    -Pattern '\$_\.resourceId -eq \$apiServicePrincipalId' `
    -Detail 'Persona switching must only consider assignments on the API service principal.' | Out-Null

$requiredStateFields = @(
    'apiApplicationId', 'apiApplicationObjectId', 'apiServicePrincipalId',
    'identifierUri', 'scope', 'clientApplicationId', 'clientApplicationObjectId',
    'clientServicePrincipalId', 'tenantId', 'createdObjectIds'
)
$missingStateFields = @($requiredStateFields | Where-Object { $entra -notmatch ('(?m)^\s*' + $_ + '\s*=') })
Add-Result -Name 'identity state records every field the package consumes' `
    -Status $(if ($missingStateFields.Count -eq 0) { 'PASS' } else { 'FAIL' }) -Detail ('missing: ' + ($missingStateFields -join ', '))

Assert-Contains -Name 'created applications are recorded for exact teardown' -Content $entra `
    -Pattern "createdObjects\.Add\([\s\S]{0,120}type\s*=\s*'application'" `
    -Detail 'Teardown needs the object id of every created application.' | Out-Null

Assert-Contains -Name 'created service principals are recorded for exact teardown' -Content $entra `
    -Pattern "createdObjects\.Add\([\s\S]{0,120}type\s*=\s*'servicePrincipal'" `
    -Detail 'Teardown document needs the object id of every created service principal.' | Out-Null

$tokenPath = Join-Path -Path $repoRoot -ChildPath 'scripts\Get-DemoToken.ps1'
$token = Get-Content -LiteralPath $tokenPath -Raw -Encoding UTF8

Assert-Contains -Name 'token request uses the public client application id' -Content $token `
    -Pattern '\$clientId\s*=\s*\[string\]\$entraState\.clientApplicationId' `
    -Detail 'The device code flow must run as the public client registration.' | Out-Null

Assert-Contains -Name 'token request uses the exposed delegated scope' -Content $token `
    -Pattern '\$scope\s*=\s*\[string\]\$entraState\.scope' `
    -Detail 'The token request must ask for the delegated scope that the API registration exposes.' | Out-Null

Assert-NotContains -Name 'token request does not ask for the default scope of its own application' -Content $token `
    -Pattern '\.default' `
    -Detail 'Requesting api://<same-app-id>/.default from the client that owns the API is the pattern that produces self token and consent errors.' | Out-Null

Assert-NotContains -Name 'token request does not read the retired single application field' -Content $token `
    -Pattern '\$entraState\.applicationId' -Detail 'The single application model was replaced by two registrations.' | Out-Null

Assert-Contains -Name 'token request rejects identity state from the earlier model' -Content $token `
    -Pattern "PSObject\.Properties\['clientApplicationId'\]" -Detail 'Old state must fail clearly rather than request the wrong token.' | Out-Null

Assert-Contains -Name 'teardown deletes every recorded registration' -Content $remove `
    -Pattern 'createdObjectIds' -Detail 'Teardown must delete both registrations by their recorded object ids.' | Out-Null

Assert-Contains -Name 'teardown filters recorded objects to applications' -Content $remove `
    -Pattern '\[string\]\$item\.type -ne ''application''' `
    -Detail 'Deleting an application removes its service principal, so only applications are deleted.' | Out-Null

# ------------------------------------------------------------------------------------
# 8. Product entitlement and key separation
# ------------------------------------------------------------------------------------

Assert-Contains -Name 'deployment reads the internal product subscription' -Content $deploy `
    -Pattern "(?s)Product\s+=\s+'internal'.{0,240}ResourceName\s+=\s+\[string\]\`$config\.apiManagement\.internalSubscriptionName" `
    -Detail 'The internal product subscription name must come from the configuration, not a literal.' | Out-Null

Assert-Contains -Name 'deployment reads the partner product subscription' -Content $deploy `
    -Pattern "(?s)Product\s+=\s+'partner'.{0,240}ResourceName\s+=\s+\[string\]\`$config\.apiManagement\.partnerSubscriptionName" `
    -Detail 'The partner product subscription name must come from the configuration as well.' | Out-Null

Assert-Contains -Name 'both product keys are stored under their own product' -Content $deploy `
    -Pattern '\$keyRecord\[\$target\.Product\]' -Detail 'The state file must keep the two product keys apart.' | Out-Null

Assert-NotContains -Name 'neither product key is printed' -Content $deploy `
    -Pattern 'Write-Host[^\r\n]*(primaryKey|secondaryKey)|Write-DemoItem[^\r\n]*(primaryKey|secondaryKey)' `
    -Detail 'Key values must never reach the console.' | Out-Null

Assert-Contains -Name 'client mode writes the internal product key variable' -Content $mode `
    -Pattern 'DEMO_SUBSCRIPTION_KEY_INTERNAL' -Detail 'The collection needs a distinct internal key variable.' | Out-Null

Assert-Contains -Name 'client mode writes the partner product key variable' -Content $mode `
    -Pattern 'DEMO_SUBSCRIPTION_KEY_PARTNER' -Detail 'The collection needs a distinct partner key variable.' | Out-Null

Assert-Contains -Name 'client mode reads the internal key from state' -Content $mode `
    -Pattern '\$apimSubscription\.internal\.primaryKey' -Detail 'Live mode must read the recorded internal product key.' | Out-Null

Assert-Contains -Name 'client mode reads the partner key from state' -Content $mode `
    -Pattern '\$apimSubscription\.partner\.primaryKey' -Detail 'Live mode must read the recorded partner product key.' | Out-Null

Assert-Contains -Name 'fallback mode uses two distinct synthetic keys' -Content $mode `
    -Pattern "synthetic-demo-internal-key[\s\S]{0,200}synthetic-demo-partner-key" `
    -Detail 'The two products need two deterministic synthetic keys.' | Out-Null

$testDemoPath = Join-Path -Path $repoRoot -ChildPath 'scripts\Test-Demo.ps1'
$testDemo = Get-Content -LiteralPath $testDemoPath -Raw -Encoding UTF8

Assert-Contains -Name 'scenario runner accepts a partner product key' -Content $testDemo `
    -Pattern '\[string\]\$PartnerSubscriptionKey' -Detail 'Test-Demo must be able to send the partner key.' | Out-Null

Assert-Contains -Name 'scenario runner selects the partner key for Partner.Read' -Content $testDemo `
    -Pattern "if \(\`$role -eq 'Partner\.Read'\) \{ \`$PartnerSubscriptionKey \} else \{ \`$SubscriptionKey \}" `
    -Detail 'Partner.Read scenarios must use the partner product key, and every other role the internal key.' | Out-Null

Assert-Contains -Name 'partner AI summary scenario expects a denial' -Content $testDemo `
    -Pattern "Id = 'summary-partner-backstop'[\s\S]{0,400}Expect = 403" `
    -Detail 'A Partner.Read token must be denied on the AI Assistant API, so the summary scenario must expect 403.' | Out-Null

Assert-Contains -Name 'partner AI denial asserts the entitlement reason' -Content $testDemo `
    -Pattern "product_entitlement_denied" -Detail 'The scenario must assert the machine readable denial reason.' | Out-Null

Assert-Contains -Name 'partner product still exercises the product api' -Content $testDemo `
    -Pattern "Id = 'partner-product-access'" -Detail 'Partner filtering is demonstrated on the APIs the partner product includes.' | Out-Null

Assert-Contains -Name 'partner product still exercises document search' -Content $testDemo `
    -Pattern "Id = 'partner-search-access'" -Detail 'Partner filtering is demonstrated on the APIs the partner product includes.' | Out-Null

Assert-Contains -Name 'internal product still reaches the AI Assistant' -Content $testDemo `
    -Pattern "Id = 'summary-internal'" -Detail 'The internal product must still be shown to reach the assistant.' | Out-Null

$serverPath = Join-Path -Path $repoRoot -ChildPath 'fallback\server\Start-FallbackServer.ps1'
$server = Get-Content -LiteralPath $serverPath -Raw -Encoding UTF8

Assert-Contains -Name 'fallback server accepts an internal product key' -Content $server `
    -Pattern "\`$InternalSubscriptionKey = 'synthetic-demo-internal-key'" -Detail 'The internal key must be a deterministic parameter.' | Out-Null

Assert-Contains -Name 'fallback server accepts a partner product key' -Content $server `
    -Pattern "\`$PartnerSubscriptionKey = 'synthetic-demo-partner-key'" -Detail 'The partner key must be a deterministic parameter.' | Out-Null

Assert-Contains -Name 'fallback server resolves the product from the key' -Content $server `
    -Pattern "\`$product = 'partner'" -Detail 'The server must know which product a key belongs to.' | Out-Null

Assert-Contains -Name 'fallback server blocks the partner product on the assistant' -Content $server `
    -Pattern "Path -like '/assistant/\*'[\s\S]{0,400}Product -eq 'partner'[\s\S]{0,200}New-EntitlementDenial" `
    -Detail 'A partner key must not reach the AI Assistant API.' | Out-Null

Assert-Contains -Name 'fallback server reproduces the policy denial shape' -Content $server `
    -Pattern "Issue 'product_entitlement_denied'[\s\S]{0,400}'X-Demo-Denial-Reason' = 'product_entitlement_denied'" `
    -Detail 'The denial must match policies\ai-assistant\api-policy.xml, which reports insufficient_role with a product_entitlement_denied detail.' | Out-Null

Assert-Contains -Name 'entitlement denial is evaluated after token validation' -Content $server `
    -Pattern '\$Request\.Role = \$parsed\.Role[\s\S]{0,400}New-EntitlementDenial' `
    -Detail 'The gateway validates the subscription and the token before entitlement, and the fallback must do the same.' | Out-Null

$httpPath = Join-Path -Path $repoRoot -ChildPath 'client\apim-demo.http'
$http = Get-Content -LiteralPath $httpPath -Raw -Encoding UTF8

Assert-Contains -Name 'collection defines two distinct product keys' -Content $http `
    -Pattern '@internalKey = \{\{\$dotenv DEMO_SUBSCRIPTION_KEY_INTERNAL\}\}[\s\S]{0,200}@partnerKey = \{\{\$dotenv DEMO_SUBSCRIPTION_KEY_PARTNER\}\}' `
    -Detail 'The collection must carry both keys.' | Out-Null

Assert-NotContains -Name 'collection has no generic subscription key variable left' -Content $http `
    -Pattern '\{\{subscriptionKey\}\}' -Detail 'Every request must state which product key it uses.' | Out-Null

$partnerWithPartnerKey = @([regex]::Matches($http, 'Authorization: Bearer \{\{partnerToken\}\}\r?\nOcp-Apim-Subscription-Key: \{\{partnerKey\}\}')).Count
$partnerWithInternalKey = @([regex]::Matches($http, 'Authorization: Bearer \{\{partnerToken\}\}\r?\nOcp-Apim-Subscription-Key: \{\{internalKey\}\}')).Count
$partnerTokenTotal = @([regex]::Matches($http, 'Authorization: Bearer \{\{partnerToken\}\}')).Count

Add-Result -Name 'every Partner.Read request states a product key explicitly' `
    -Status $(if (($partnerWithPartnerKey + $partnerWithInternalKey) -eq $partnerTokenTotal -and $partnerTokenTotal -gt 0) { 'PASS' } else { 'FAIL' }) `
    -Detail ("{0} partner key, {1} internal key, {2} total" -f $partnerWithPartnerKey, $partnerWithInternalKey, $partnerTokenTotal)

Add-Result -Name 'the identity backstop is demonstrated with the internal key' `
    -Status $(if ($partnerWithInternalKey -ge 2) { 'PASS' } else { 'FAIL' }) `
    -Detail ("{0} Partner.Read requests carry the internal key. Two are expected, on summaries and research." -f $partnerWithInternalKey)

Add-Result -Name 'partner product and search requests keep the partner key' `
    -Status $(if ($partnerWithPartnerKey -ge 4) { 'PASS' } else { 'FAIL' }) `
    -Detail ("{0} Partner.Read requests carry the partner key" -f $partnerWithPartnerKey)

$assistantSpecPath = Join-Path -Path $repoRoot -ChildPath 'apis\ai-assistant-api.openapi.json'
$assistantSpec = Get-Content -LiteralPath $assistantSpecPath -Raw -Encoding UTF8

Assert-NotContains -Name 'assistant contract no longer publishes partner success examples' -Content $assistantSpec `
    -Pattern 'partnerReadSummary|partnerReadAnswer' `
    -Detail 'The partner product cannot reach this API, so a 200 example for Partner.Read would contradict the deployment.' | Out-Null

Assert-Contains -Name 'assistant contract documents the entitlement denial' -Content $assistantSpec `
    -Pattern 'productEntitlementDenied' -Detail 'Publish the 403 example that the gateway actually returns.' | Out-Null

Assert-Contains -Name 'assistant contract records the product boundary' -Content $assistantSpec `
    -Pattern 'x-demo-product-entitlement' -Detail 'The contract should state which product includes this API.' | Out-Null

# ------------------------------------------------------------------------------------
# 9. Header vocabulary, token version, backstop identity, unknown keys, roles, limits
# ------------------------------------------------------------------------------------

$liveHeaderVocabulary = @(
    'X-Demo-Cache', 'X-Demo-Caller-Role', 'X-Demo-Safety', 'X-Demo-Synthetic-Data',
    'X-Demo-Tokens-Consumed', 'X-Demo-Remaining-Tokens', 'X-Demo-Records-Withheld',
    'X-Demo-Denial-Reason', 'X-Demo-Grounding-Filter-Applied'
)
$missingVocabulary = @($liveHeaderVocabulary | Where-Object { $server -notmatch [regex]::Escape($_) })
Add-Result -Name 'fallback server uses the live header vocabulary' `
    -Status $(if ($missingVocabulary.Count -eq 0) { 'PASS' } else { 'FAIL' }) -Detail ('missing: ' + ($missingVocabulary -join ', '))

$retiredHeaders = @(
    "'X-Cache'", "'X-Cache-Key'", "'X-Caller-Role'", "'X-Synthetic-Data'", "'X-Content-Safety'",
    "'X-Tokens-Consumed'", "'X-Token-Remaining'", "'X-Token-Limit'", "'X-Filtered-Count'",
    "'X-Product'", "'X-Search-Filter'", "'X-Grounding-Coverage'"
)
$retiredFound = @($retiredHeaders | Where-Object { $server -match [regex]::Escape($_) })
Add-Result -Name 'fallback server emits no retired short header names' `
    -Status $(if ($retiredFound.Count -eq 0) { 'PASS' } else { 'FAIL' }) -Detail ('found: ' + ($retiredFound -join ', '))

foreach ($specName in @('products-api', 'document-search-api', 'ai-assistant-api')) {
    $specText = Get-Content -LiteralPath (Join-Path -Path $repoRoot -ChildPath ("apis\{0}.openapi.json" -f $specName)) -Raw -Encoding UTF8
    $specRetired = @(@('"X-Cache"', '"X-Caller-Role"', '"X-Synthetic-Data"', '"X-Content-Safety"', '"X-Search-Filter"', '"X-Token-Limit"', '"X-Filtered-Count"') |
            Where-Object { $specText -match [regex]::Escape($_) })
    Add-Result -Name ("contract {0} uses the live header vocabulary" -f $specName) `
        -Status $(if ($specRetired.Count -eq 0) { 'PASS' } else { 'FAIL' }) -Detail ('retired names found: ' + ($specRetired -join ', '))
}

Assert-Contains -Name 'scenario tests assert the header vocabulary' -Content $testDemo `
    -Pattern "the retired header \`$retired is still emitted" `
    -Detail 'A scenario must fail when a retired short header name reappears.' | Out-Null

Assert-Contains -Name 'scenario tests assert the cache header' -Content $testDemo `
    -Pattern "Headers\['X-Demo-Cache'\]" -Detail 'Cache transitions must be asserted on the header, not only the body.' | Out-Null

Assert-Contains -Name 'scenario tests assert the token headers' -Content $testDemo `
    -Pattern "X-Demo-Tokens-Consumed', 'X-Demo-Remaining-Tokens'" -Detail 'Token control headers must be asserted.' | Out-Null

Assert-Contains -Name 'identity script requests access token version 2' -Content $entra `
    -Pattern 'requestedAccessTokenVersion = \$accessTokenVersion' -Detail 'Version 2 tokens carry the API application id in the audience claim.' | Out-Null

Assert-Contains -Name 'access token version is recorded as 2' -Content $entra `
    -Pattern '\$accessTokenVersion = 2' -Detail 'The package standardizes on version 2 tokens.' | Out-Null

Assert-Contains -Name 'token version patch preserves the exposed scope' -Content $entra `
    -Pattern 'requestedAccessTokenVersion = \$accessTokenVersion[\s\S]{0,200}oauth2PermissionScopes\s*=\s*@\(\$scopeDefinition\)' `
    -Detail 'The Graph patch must send the scope alongside the token version so neither is lost.' | Out-Null

Assert-Contains -Name 'pre authorization patch preserves the scope and version' -Content $entra `
    -Pattern 'preAuthorizedApplications[\s\S]{0,200}delegatedPermissionIds' -Detail 'Pre authorization must not drop the scope definition.' | Out-Null

Assert-Contains -Name 'identity state records the audience as the API application id' -Content $entra `
    -Pattern 'apiAudience               = \$apiApplicationId' -Detail 'With version 2 tokens the audience is the API application id.' | Out-Null

Assert-Contains -Name 'deployment passes the recorded audience' -Content $deploy `
    -Pattern '\$apiAudience = \[string\]\$entraState\.apiAudience' -Detail 'The gateway must validate the version 2 audience value.' | Out-Null

Assert-NotContains -Name 'deployment no longer sends the identifier URI as the audience' -Content $deploy `
    -Pattern '\$apiAudience = \[string\]\$entraState\.identifierUri' -Detail 'That value is not the audience claim of a version 2 token.' | Out-Null

Assert-Contains -Name 'token request validates the role claim' -Content $token `
    -Pattern '\$roles -notcontains \$ExpectedRole' -Detail 'A token without the requested role must fail before the demonstration.' | Out-Null

Assert-Contains -Name 'token request validates the audience claim' -Content $token `
    -Pattern '\$audience -ne \$ExpectedAudience' -Detail 'The audience must match the API application id.' | Out-Null

Assert-Contains -Name 'token request validates the authorized party' -Content $token `
    -Pattern '\$authorizedParty -ne \$ExpectedClientId' -Detail 'The token must have been issued to the demonstration public client.' | Out-Null

Assert-Contains -Name 'token validation runs on every live token' -Content $token `
    -Pattern 'Assert-TokenMatchesDemo -Token \$accessToken -ExpectedRole \$Role' -Detail 'Validation must be wired into the live path.' | Out-Null

Assert-Contains -Name 'assistant backstop scenario uses the internal key' -Content $testDemo `
    -Pattern "Id = 'summary-partner-backstop'[\s\S]{0,200}Product = 'internal'" `
    -Detail 'The identity backstop must be proven with an internal entitlement supplied by mistake.' | Out-Null

Assert-Contains -Name 'research backstop scenario uses the internal key' -Content $testDemo `
    -Pattern "Id = 'research-partner-backstop'[\s\S]{0,200}Product = 'internal'" `
    -Detail 'The identity backstop must also be proven on the research operation.' | Out-Null

Assert-Contains -Name 'partner key assistant call is modelled in fallback mode only' -Content $testDemo `
    -Pattern "Id = 'summary-partner-key'[\s\S]{0,240}Modes = 'fallback'" `
    -Detail 'A live gateway can refuse the partner key with 401 at subscription resolution, so the status cannot be asserted against the gateway.' | Out-Null

Assert-Contains -Name 'unknown subscription keys are refused by the fallback server' -Content $server `
    -Pattern "New-ErrorResponse -Code 'invalid_subscription_key'" -Detail 'An unrecognized key must not be treated as the internal product.' | Out-Null

Assert-NotContains -Name 'unknown keys are not defaulted to a product' -Content $server `
    -Pattern "\`$product = 'internal'\s*\r?\n\s*if \(\`$subscriptionKey" `
    -Detail 'Product resolution must start empty and stay empty for an unknown key.' | Out-Null

Assert-Contains -Name 'unknown key scenario is asserted' -Content $testDemo `
    -Pattern "Id = 'auth-unknown-key'[\s\S]{0,200}Expect = 401" -Detail 'The 401 for an unknown key must be covered.' | Out-Null

$catalog = Get-Content -LiteralPath (Join-Path -Path $repoRoot -ChildPath 'fallback\responses\error-catalog.json') -Raw -Encoding UTF8
Assert-Contains -Name 'error catalog declares the invalid subscription key code' -Content $catalog `
    -Pattern 'invalid_subscription_key' -Detail 'Every code the server returns must exist in the catalog.' | Out-Null

$seedText = Get-Content -LiteralPath (Join-Path -Path $repoRoot -ChildPath 'scripts\Seed-Search.ps1') -Raw -Encoding UTF8
Assert-Contains -Name 'seeding guidance names the index management role' -Content $seedText `
    -Pattern 'Search Service Contributor' -Detail 'Index creation needs Search Service Contributor.' | Out-Null
Assert-Contains -Name 'seeding guidance names the document upload role' -Content $seedText `
    -Pattern 'Search Index Data Contributor' -Detail 'Document upload needs Search Index Data Contributor.' | Out-Null
Assert-Contains -Name 'seeding checks both required roles' -Content $seedText `
    -Pattern '\$requiredRoles = @\([\s\S]{0,300}Search Service Contributor[\s\S]{0,300}Search Index Data Contributor' `
    -Detail 'The role check must cover both rights rather than only the data plane role.' | Out-Null

$configPath = Join-Path -Path $repoRoot -ChildPath 'scripts\demo-config.example.json'
$configText = Get-Content -LiteralPath $configPath -Raw -Encoding UTF8
$config = $configText | ConvertFrom-Json

Add-Result -Name 'configured call rate matches the template default' `
    -Status $(if ([int]$config.limits.callsPerMinute -eq 30) { 'PASS' } else { 'FAIL' }) `
    -Detail ("callsPerMinute is {0}, infra\main.bicep rateLimitCalls defaults to 30" -f $config.limits.callsPerMinute)

Add-Result -Name 'configured token rate matches the template default' `
    -Status $(if ([int]$config.limits.tokensPerMinute -eq 5000) { 'PASS' } else { 'FAIL' }) `
    -Detail ("tokensPerMinute is {0}, infra\main.bicep llmTokensPerMinute defaults to 5000" -f $config.limits.tokensPerMinute)

Add-Result -Name 'configuration carries no misleading assistant call limit' `
    -Status $(if (-not $config.limits.PSObject.Properties['assistantCallsPerMinute']) { 'PASS' } else { 'FAIL' }) `
    -Detail 'The assistant call limit is a fallback server parameter, not a template value.'

if (Test-Path -LiteralPath $templatePath) {
    $templateForLimits = Get-Content -LiteralPath $templatePath -Raw -Encoding UTF8
    $rateDefault = if ($templateForLimits -match '(?m)^param rateLimitCalls int = (\d+)') { [int]$Matches[1] } else { -1 }
    $tokenDefault = if ($templateForLimits -match '(?m)^param llmTokensPerMinute int = (\d+)') { [int]$Matches[1] } else { -1 }

    Add-Result -Name 'configured limits equal the values declared in infra\main.bicep' `
        -Status $(if ($rateDefault -eq [int]$config.limits.callsPerMinute -and $tokenDefault -eq [int]$config.limits.tokensPerMinute) { 'PASS' } else { 'FAIL' }) `
        -Detail ("template rateLimitCalls {0}, llmTokensPerMinute {1}" -f $rateDefault, $tokenDefault)
}
else {
    Add-Result -Name 'configured limits equal the values declared in infra\main.bicep' -Status 'PENDING' `
        -Detail 'infra\main.bicep is not present. Owned by the infrastructure scope of this package.'
}

# ------------------------------------------------------------------------------------
# 10. Promised success headers must exist in the live policy files
# ------------------------------------------------------------------------------------

# A header that a success response advertises has to be produced by the gateway, either with
# set-header or with a policy attribute such as tokens-consumed-header-name. Anything that only
# the fallback server produces has to say so in its description, using the phrase
# "Fallback server only." That keeps the contract honest in both directions.
$policyRoot = Join-Path -Path $repoRoot -ChildPath 'policies'
$fallbackOnlyMarker = 'Fallback server only.'

$specPolicyMap = @(
    @{ Spec = 'apis\products-api.openapi.json'; Folder = 'products-api' },
    @{ Spec = 'apis\document-search-api.openapi.json'; Folder = 'document-search' },
    @{ Spec = 'apis\ai-assistant-api.openapi.json'; Folder = 'ai-assistant' }
)

if (-not (Test-Path -LiteralPath $policyRoot)) {
    Add-Result -Name 'promised success headers exist in the policy files' -Status 'PENDING' `
        -Detail 'The policies folder is not present. Owned by the policy scope of this package.'
}
else {
    $fragmentText = ''
    $fragmentFolder = Join-Path -Path $policyRoot -ChildPath 'fragments'
    if (Test-Path -LiteralPath $fragmentFolder) {
        foreach ($fragment in (Get-ChildItem -LiteralPath $fragmentFolder -File -Filter '*.xml' -ErrorAction SilentlyContinue)) {
            $fragmentText += (Get-Content -LiteralPath $fragment.FullName -Raw -Encoding UTF8)
        }
    }

    foreach ($pair in $specPolicyMap) {
        $specPath = Join-Path -Path $repoRoot -ChildPath $pair.Spec
        $apiPolicyFolder = Join-Path -Path $policyRoot -ChildPath $pair.Folder

        if (-not (Test-Path -LiteralPath $specPath)) { continue }
        if (-not (Test-Path -LiteralPath $apiPolicyFolder)) {
            Add-Result -Name ("policy folder for {0}" -f $pair.Folder) -Status 'PENDING' `
                -Detail 'Not present yet. Owned by the policy scope of this package.'
            continue
        }

        $policyText = $fragmentText
        foreach ($policyFile in (Get-ChildItem -LiteralPath $apiPolicyFolder -File -Filter '*.xml' -ErrorAction SilentlyContinue)) {
            $policyText += (Get-Content -LiteralPath $policyFile.FullName -Raw -Encoding UTF8)
        }

        $document = Get-Content -LiteralPath $specPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $missingHeaders = New-Object System.Collections.Generic.List[string]
        $unmarkedFallbackHeaders = New-Object System.Collections.Generic.List[string]

        foreach ($pathProperty in $document.paths.PSObject.Properties) {
            foreach ($methodProperty in $pathProperty.Value.PSObject.Properties) {
                if (@('get', 'post', 'put', 'delete', 'patch') -notcontains $methodProperty.Name) { continue }

                $operation = $methodProperty.Value
                $operationId = [string]$operation.operationId
                $success = $operation.responses.PSObject.Properties['200']
                if ($null -eq $success) { continue }
                if (-not $success.Value.PSObject.Properties['headers']) { continue }

                foreach ($headerProperty in $success.Value.headers.PSObject.Properties) {
                    $headerName = $headerProperty.Name

                    $description = ''
                    $definition = $headerProperty.Value
                    if ($definition.PSObject.Properties['description']) {
                        $description = [string]$definition.description
                    }
                    elseif ($definition.PSObject.Properties['$ref']) {
                        $componentName = ([string]$definition.'$ref') -replace '.*/', ''
                        if ($document.components.headers.PSObject.Properties[$componentName]) {
                            $description = [string]$document.components.headers.$componentName.description
                        }
                    }

                    $emittedLive = ($policyText -match ('name="' + [regex]::Escape($headerName) + '"')) -or
                                   ($policyText -match ('-header-name="' + [regex]::Escape($headerName) + '"'))
                    $markedFallbackOnly = $description.Contains($fallbackOnlyMarker)

                    if (-not $emittedLive -and -not $markedFallbackOnly) {
                        $missingHeaders.Add(("{0}: {1}" -f $operationId, $headerName))
                    }
                    if ($emittedLive -and $markedFallbackOnly) {
                        $unmarkedFallbackHeaders.Add(("{0}: {1}" -f $operationId, $headerName))
                    }
                }
            }
        }

        Add-Result -Name ("promised success headers exist in the {0} policies" -f $pair.Folder) `
            -Status $(if ($missingHeaders.Count -eq 0) { 'PASS' } else { 'FAIL' }) `
            -Detail ('not emitted by any policy and not marked fallback only: ' + (($missingHeaders | Select-Object -First 6) -join '; '))

        Add-Result -Name ("fallback only markers in {0} are accurate" -f $pair.Folder) `
            -Status $(if ($unmarkedFallbackHeaders.Count -eq 0) { 'PASS' } else { 'FAIL' }) `
            -Detail ('marked fallback only but the gateway does emit it: ' + ($unmarkedFallbackHeaders -join '; '))
    }
}

Assert-Contains -Name 'scenario runner supports fallback only assertions' -Content $testDemo `
    -Pattern "ContainsKey\('FallbackValidate'\)" `
    -Detail 'Assertions that only hold locally must not run against the gateway.' | Out-Null

Assert-Contains -Name 'the product header assertion is fallback only' -Content $testDemo `
    -Pattern "Id = 'partner-product-access'[\s\S]{0,260}FallbackValidate" `
    -Detail 'X-Demo-Product is not emitted by the gateway, so the assertion cannot run in live mode.' | Out-Null

Assert-NotContains -Name 'the product header is not asserted in both modes' -Content $testDemo `
    -Pattern "Id = 'partner-product-access'[\s\S]{0,120}Validate = \{ param\(\`$r\)\s*\r?\n\s*if \(-not \`$r\.Headers\.ContainsKey\('X-Demo-Product'\)\)" `
    -Detail 'The header assertion must sit in a fallback only block.' | Out-Null

Assert-Contains -Name 'unknown key scenario is fallback only' -Content $testDemo `
    -Pattern "Id = 'auth-unknown-key'[\s\S]{0,260}Modes = 'fallback'" `
    -Detail 'API Management refuses an unrecognized key before policy and does not promise the fallback error envelope.' | Out-Null

Assert-Contains -Name 'error envelope validators guard against a missing body' -Content $testDemo `
    -Pattern "if \(\`$null -eq \`$r\.Json\) \{ return 'expected a JSON error envelope' \}" `
    -Detail 'A validator must not dereference a null body under strict mode.' | Out-Null

Assert-Contains -Name 'summary success asserts the safety verdict' -Content $testDemo `
    -Pattern "Id = 'summary-internal'[\s\S]{0,700}X-Demo-Safety'\] -ne 'allowed'" `
    -Detail 'A successful summary must report an allowed content safety verdict.' | Out-Null

Assert-Contains -Name 'research success asserts the safety verdict and the grounding filter' -Content $testDemo `
    -Pattern "Id = 'research-grounded'[\s\S]{0,1400}X-Demo-Grounding-Filter-Applied'\] -ne 'true'" `
    -Detail 'A successful research answer must report the safety verdict and that the retrieval filter was applied.' | Out-Null

Assert-Contains -Name 'research grounding coverage header is asserted' -Content $testDemo `
    -Pattern "Id = 'research-grounded'[\s\S]{0,1200}X-Demo-Grounding-Coverage'\] -lt 1" `
    -Detail 'The gateway emits the coverage header, so it is asserted in both modes.' | Out-Null

$readmePath = Join-Path -Path $repoRoot -ChildPath 'scripts\README.md'
if (Test-Path -LiteralPath $readmePath) {
    $readme = Get-Content -LiteralPath $readmePath -Raw -Encoding UTF8
    Assert-Contains -Name 'operator readme documents the persona role parameter' -Content $readme `
        -Pattern 'SignedInUserRole' -Detail 'Document the single role behavior for the presenter.' | Out-Null
    Assert-Contains -Name 'operator readme documents the subscription scope deployment' -Content $readme `
        -Pattern 'az deployment sub create' -Detail 'Document that the template owns the resource group.' | Out-Null
    Assert-Contains -Name 'operator readme documents the two registration model' -Content $readme `
        -Pattern 'access_as_user' -Detail 'Document the API registration, the public client, and the delegated scope.' | Out-Null
}
else {
    Add-Result -Name 'operator readme present' -Status 'FAIL' -Detail 'scripts\README.md is missing.'
}

# ------------------------------------------------------------------------------------
# 11. Cross scope naming contract
#
# infra\ and policies\ are owned by other scopes of this package. These checks do not
# rewrite them, but they do state the exact names the runtime and tooling assets rely on.
# A missing folder is reported as pending. A folder that exists but still carries the old
# vocabulary is a failure, because the package would then contradict itself.
# ------------------------------------------------------------------------------------

$expectedPolicyFolders = @('ai-assistant', 'document-search', 'fragments', 'products-api')
$actualPolicyFolders = @(Get-ChildItem -LiteralPath $policyRoot -Directory | ForEach-Object { $_.Name } | Sort-Object)
$unexpectedPolicyFolders = @($actualPolicyFolders | Where-Object { $expectedPolicyFolders -notcontains $_ })
$missingPolicyFolders = @($expectedPolicyFolders | Where-Object { $actualPolicyFolders -notcontains $_ })
Add-Result -Name 'policy folders match the neutral API contract exactly' `
    -Status $(if ($unexpectedPolicyFolders.Count -eq 0 -and $missingPolicyFolders.Count -eq 0) { 'PASS' } else { 'FAIL' }) `
    -Detail ('unexpected: ' + ($unexpectedPolicyFolders -join ', ') + '; missing: ' + ($missingPolicyFolders -join ', '))

$fragmentFolderPath = Join-Path -Path $policyRoot -ChildPath 'fragments'
if (Test-Path -LiteralPath $fragmentFolderPath) {
    $legacyFragments = @(Get-ChildItem -LiteralPath $fragmentFolderPath -File -Filter '*.xml' |
            Where-Object { $_.Name -notlike 'demo-*' } | ForEach-Object { $_.Name })
    Add-Result -Name 'every policy fragment uses the demo prefix' `
        -Status $(if ($legacyFragments.Count -eq 0) { 'PASS' } else { 'FAIL' }) `
        -Detail ('unexpected fragment files: ' + ($legacyFragments -join ', '))

    $requiredFragments = @(
        'demo-correlation-id', 'demo-entra-validation', 'demo-error-envelope',
        'demo-grounding-retrieval', 'demo-ip-allowlist', 'demo-jwt-generic-example',
        'demo-product-catalog', 'demo-rate-limit-quota', 'demo-request-validation',
        'demo-role-authorization', 'demo-secure-headers', 'demo-subscription-check',
        'demo-telemetry-redaction'
    )
    $presentFragments = @(Get-ChildItem -LiteralPath $fragmentFolderPath -File -Filter 'demo-*.xml' | ForEach-Object { $_.BaseName })
    $missingFragments = @($requiredFragments | Where-Object { $presentFragments -notcontains $_ })
    Add-Result -Name 'every fragment the policies include is present' `
        -Status $(if ($missingFragments.Count -eq 0) { 'PASS' } else { 'FAIL' }) `
        -Detail ('missing: ' + ($missingFragments -join ', '))
}
else {
    Add-Result -Name 'policy fragments are present' -Status 'PENDING' `
        -Detail 'policies\fragments is not present. Owned by the policy scope of this package.'
}

$configuredNames = Get-Content -LiteralPath $configPath -Raw -Encoding UTF8 | ConvertFrom-Json
$expectedInfraNames = @(
    @{ Name = 'resource group'; Value = [string]$configuredNames.azure.resourceGroupName }
    @{ Name = 'name prefix'; Value = [string]$configuredNames.demo.namePrefix }
    @{ Name = 'search index'; Value = [string]$configuredNames.search.indexName }
    @{ Name = 'model deployment'; Value = [string]$configuredNames.foundry.deploymentName }
    @{ Name = 'internal product'; Value = [string]$configuredNames.apiManagement.internalProductId }
    @{ Name = 'partner product'; Value = [string]$configuredNames.apiManagement.partnerProductId }
)

if (-not (Test-Path -LiteralPath $templatePath)) {
    Add-Result -Name 'infrastructure uses the configured demonstration names' -Status 'PENDING' `
        -Detail 'infra\main.bicep is not present. Owned by the infrastructure scope of this package.'
}
else {
    $infraText = ''
    foreach ($infraFile in (Get-ChildItem -LiteralPath (Join-Path -Path $repoRoot -ChildPath 'infra') -Recurse -File)) {
        $infraText += (Get-Content -LiteralPath $infraFile.FullName -Raw -Encoding UTF8)
    }

    # Anchored, not substring. A quoted whole value cannot be satisfied by a longer name that
    # happens to contain it, so demo-internal can never stand in for apim-demo-internal.
    function Test-InfraQuotedValue {
        param([Parameter(Mandatory)][string]$Value)
        return ($infraText -match ("'" + [regex]::Escape($Value) + "'"))
    }

    $namesNotFound = @($expectedInfraNames | Where-Object { -not (Test-InfraQuotedValue -Value $_.Value) } |
            ForEach-Object { "$($_.Name) '$($_.Value)'" })
    Add-Result -Name 'infrastructure uses the configured demonstration names' `
        -Status $(if ($namesNotFound.Count -eq 0) { 'PASS' } else { 'FAIL' }) `
        -Detail ('not declared as a quoted value in infra\: ' + ($namesNotFound -join ', '))

    $apiIdsNotFound = @(@($configuredNames.apiManagement.apiIds) | Where-Object { -not (Test-InfraQuotedValue -Value $_) })
    Add-Result -Name 'infrastructure declares the three demonstration API identifiers' `
        -Status $(if ($apiIdsNotFound.Count -eq 0) { 'PASS' } else { 'FAIL' }) `
        -Detail ('not declared as a quoted value in infra\: ' + ($apiIdsNotFound -join ', '))

    $pathsNotFound = New-Object System.Collections.Generic.List[string]
    foreach ($apiId in @($configuredNames.apiManagement.apiIds)) {
        $suffix = [string]$configuredNames.apiManagement.apiPaths.$apiId
        if (-not (Test-InfraQuotedValue -Value $suffix)) { $pathsNotFound.Add("$apiId -> $suffix") }
    }
    Add-Result -Name 'infrastructure declares the caller facing API paths' `
        -Status $(if ($pathsNotFound.Count -eq 0) { 'PASS' } else { 'FAIL' }) `
        -Detail ('not declared as a quoted value in infra\: ' + ($pathsNotFound -join ', '))

    # ------------------------------------------------------------------------------------
    # Subscription and product names: template default, configuration, script behavior.
    #
    # Each name is read out of the Bicep parameter default with an anchored expression and
    # compared for exact equality with the configuration value that Deploy-Demo.ps1 uses to
    # validate the subscriptionNames deployment output. A substring cannot satisfy this.
    # ------------------------------------------------------------------------------------

    $productsModulePath = Join-Path -Path $repoRoot -ChildPath 'infra\modules\apim-products.bicep'
    if (-not (Test-Path -LiteralPath $productsModulePath)) {
        Add-Result -Name 'product and subscription names agree across the package' -Status 'PENDING' `
            -Detail 'infra\modules\apim-products.bicep is not present. Owned by the infrastructure scope of this package.'
    }
    else {
        $productsModule = Get-Content -LiteralPath $productsModulePath -Raw -Encoding UTF8

        function Get-BicepParameterDefault {
            param([Parameter(Mandatory)][string]$ParameterName)
            $pattern = "(?m)^param\s+" + [regex]::Escape($ParameterName) + "\s+string\s*=\s*'([^']+)'\s*$"
            $match = [regex]::Match($productsModule, $pattern)
            if ($match.Success) { return $match.Groups[1].Value }
            return ''
        }

        $nameContract = @(
            @{ Parameter = 'internalProductId'; Configured = [string]$configuredNames.apiManagement.internalProductId }
            @{ Parameter = 'partnerProductId'; Configured = [string]$configuredNames.apiManagement.partnerProductId }
            @{ Parameter = 'internalSubscriptionName'; Configured = [string]$configuredNames.apiManagement.internalSubscriptionName }
            @{ Parameter = 'partnerSubscriptionName'; Configured = [string]$configuredNames.apiManagement.partnerSubscriptionName }
        )

        $nameMismatches = New-Object System.Collections.Generic.List[string]
        foreach ($entry in $nameContract) {
            $declared = Get-BicepParameterDefault -ParameterName $entry.Parameter
            if ($declared -cne $entry.Configured) {
                $nameMismatches.Add(("{0}: template '{1}', configuration '{2}'" -f $entry.Parameter, $declared, $entry.Configured))
            }
        }
        Add-Result -Name 'product and subscription names agree across the package' `
            -Status $(if ($nameMismatches.Count -eq 0) { 'PASS' } else { 'FAIL' }) `
            -Detail ($nameMismatches -join '; ')

        # The output the deployment script consumes has to exist and has to carry exactly the two
        # subscription resource names, in the module that creates them.
        $outputMatch = [regex]::Match($productsModule, "(?s)output\s+subscriptionNames\s+array\s*=\s*\[(.*?)\]")
        if (-not $outputMatch.Success) {
            Add-Result -Name 'the products module exposes the subscriptionNames output' -Status 'FAIL' `
                -Detail 'Deploy-Demo.ps1 reads output subscriptionNames and stops when it is absent.'
        }
        else {
            $outputEntries = @($outputMatch.Groups[1].Value -split "`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ })
            Add-Result -Name 'the products module exposes the subscriptionNames output' `
                -Status $(if ($outputEntries.Count -eq 2) { 'PASS' } else { 'FAIL' }) `
                -Detail ("the output returns {0} entries: {1}" -f $outputEntries.Count, ($outputEntries -join ', '))
        }

        $mainOutputDeclared = $templateText -match "(?m)^output\s+subscriptionNames\s+array\s*="
        Add-Result -Name 'the entry point template surfaces subscriptionNames' `
            -Status $(if ($mainOutputDeclared) { 'PASS' } else { 'FAIL' }) `
            -Detail 'infra\main.bicep must declare output subscriptionNames, or Deploy-Demo.ps1 cannot read it.'

        # The script must validate against the configuration, not against a literal, so a rename
        # in the template surfaces as a loud failure rather than a silently wrong key.
        Assert-Contains -Name 'the deployment script validates the output against the configuration' -Content $deploy `
            -Pattern '(?s)\$expectedSubscriptionNames = @\(.{0,240}\$config\.apiManagement\.internalSubscriptionName.{0,240}\$config\.apiManagement\.partnerSubscriptionName' `
            -Detail 'The expected names must come from scripts\demo-config.example.json.' | Out-Null
    }
}

# ------------------------------------------------------------------------------------
# 12. Behavior parity with the live policies
#
# The fallback server exists to stand in for the gateway. These checks compare the fallback
# implementation against the policy source for the three behaviors where a difference would
# be invisible in a demonstration but wrong in a review: the ordered product denial codes,
# document non disclosure, and the caller supplied search control rejection.
# ------------------------------------------------------------------------------------

Assert-Contains -Name 'fallback applies the ordered product denial model' -Content $server `
    -Pattern "(?s)\`$Classification -eq 'Confidential' -or \`$AccessLevel -ge 4\) -and \`$Role -ne 'ProductAdmin'.{0,240}'insufficient_role'.{0,500}\`$AccessLevel -gt \`$roleProfile\.MaxAccessLevel.{0,240}'classification_denied'.{0,500}PartnerSharedOnly -and -not \`$PartnerShared.{0,240}'partner_scope_denied'.{0,500}\`$AllowedRoles -notcontains \`$Role.{0,240}'insufficient_role'" `
    -Detail 'The four decisions must appear in the order the shared policy fragment evaluates them.' | Out-Null

Assert-Contains -Name 'fallback does not disclose a withheld document' -Content $server `
    -Pattern "(?s)function Invoke-GetDocument.{0,2000}-not \`$readable.{0,200}-Code 'not_found'" `
    -Detail 'An unreadable document and a missing document must return the same outcome.' | Out-Null

Assert-NotContains -Name 'fallback returns no 403 from the document lookup' -Content $server `
    -Pattern "(?s)function Invoke-GetDocument.{0,2000}Code \`$access\.Code" `
    -Detail 'Returning the authorization code here would leak the existence of restricted material.' | Out-Null

Assert-Contains -Name 'fallback rejects caller supplied search controls with the live code' -Content $server `
    -Pattern "(?s)function Test-SearchControlProperties.{0,2400}-Code 'validation_failed'" `
    -Detail 'The live policy reports validation_failed, not invalid_request.' | Out-Null

Assert-Contains -Name 'fallback uses the live rejection detail issue' -Content $server `
    -Pattern "Issue 'not_accepted_from_caller'" `
    -Detail 'policies\document-search\search-documents.xml sets issue to not_accepted_from_caller.' | Out-Null

Assert-Contains -Name 'fallback checks search controls in the query string and the body' -Content $server `
    -Pattern "(?s)function Test-SearchControlProperties.{0,1200}\`$Request\.Query\.AllKeys -contains \`$name.{0,900}\`$parsed\.PSObject\.Properties\[\`$name\]" `
    -Detail 'The live policy inspects both, so a control on the query string cannot slip through.' | Out-Null

$searchPolicyPath = Join-Path -Path $policyRoot -ChildPath 'document-search\search-documents.xml'
if (-not (Test-Path -LiteralPath $searchPolicyPath)) {
    Add-Result -Name 'the reserved search control list matches the live policy' -Status 'PENDING' `
        -Detail 'policies\document-search\search-documents.xml is not present. Owned by the policy scope of this package.'
}
else {
    $searchPolicy = Get-Content -LiteralPath $searchPolicyPath -Raw -Encoding UTF8
    $policyReservedMatch = [regex]::Match($searchPolicy, '(?s)var reserved = new \[\] \{(.*?)\};')
    $policyReserved = @()
    if ($policyReservedMatch.Success) {
        $policyReserved = @([regex]::Matches($policyReservedMatch.Groups[1].Value, '"([^"]+)"') | ForEach-Object { $_.Groups[1].Value })
    }

    $serverReservedMatch = [regex]::Match($server, '(?s)\$script:ReservedSearchControls = @\((.*?)\)')
    $serverReserved = @()
    if ($serverReservedMatch.Success) {
        $serverReserved = @([regex]::Matches($serverReservedMatch.Groups[1].Value, "'([^']+)'") | ForEach-Object { $_.Groups[1].Value })
    }

    $onlyInPolicy = @($policyReserved | Where-Object { $serverReserved -notcontains $_ })
    $onlyInServer = @($serverReserved | Where-Object { $policyReserved -notcontains $_ })
    Add-Result -Name 'the reserved search control list matches the live policy' `
        -Status $(if ($policyReserved.Count -gt 0 -and $onlyInPolicy.Count -eq 0 -and $onlyInServer.Count -eq 0) { 'PASS' } else { 'FAIL' }) `
        -Detail ("policy {0} names, fallback {1} names; only in policy: {2}; only in fallback: {3}" -f `
                $policyReserved.Count, $serverReserved.Count, ($onlyInPolicy -join ','), ($onlyInServer -join ','))
}

$documentPolicyPath = Join-Path -Path $policyRoot -ChildPath 'document-search\get-document-by-id.xml'
if (-not (Test-Path -LiteralPath $documentPolicyPath)) {
    Add-Result -Name 'the live document lookup also answers 404 for a withheld document' -Status 'PENDING' `
        -Detail 'policies\document-search\get-document-by-id.xml is not present. Owned by the policy scope of this package.'
}
else {
    $documentPolicy = Get-Content -LiteralPath $documentPolicyPath -Raw -Encoding UTF8
    $emitsNotFound = $documentPolicy -match '(?s)level\s*&gt;\s*maxLevel.{0,200}outcome\["status"\] = 404'
    $emitsForbidden = $documentPolicy -match 'classification_denied|partner_scope_denied'
    Add-Result -Name 'the live document lookup also answers 404 for a withheld document' `
        -Status $(if ($emitsNotFound -and -not $emitsForbidden) { 'PASS' } else { 'FAIL' }) `
        -Detail ("returns 404 above the caller level: {0}; emits an authorization code: {1}" -f $emitsNotFound, $emitsForbidden)
}

$authorizationFragmentPath = Join-Path -Path $policyRoot -ChildPath 'fragments\demo-product-authorization.xml'
if (-not (Test-Path -LiteralPath $authorizationFragmentPath)) {
    Add-Result -Name 'the live product authorization gate is a shared ordered fragment' -Status 'PENDING' `
        -Detail 'policies\fragments\demo-product-authorization.xml is not present. Owned by the policy scope of this package.'
    Add-Result -Name 'the ordered decisions resolve to the codes the fallback returns' -Status 'PENDING' `
        -Detail 'policies\fragments\demo-product-authorization.xml is not present. Owned by the policy scope of this package.'
    Add-Result -Name 'every denial detail field and issue matches the live fragment' -Status 'PENDING' `
        -Detail 'policies\fragments\demo-product-authorization.xml is not present. Owned by the policy scope of this package.'
    Add-Result -Name 'the live role_not_allowed detail expects the allowed role list' -Status 'PENDING' `
        -Detail 'policies\fragments\demo-product-authorization.xml is not present. Owned by the policy scope of this package.'
}
else {
    $authorizationFragment = Get-Content -LiteralPath $authorizationFragmentPath -Raw -Encoding UTF8

    # The decision names and the published error code they resolve to, in the order the fragment
    # evaluates them. Position is compared, not just presence, so a reordering fails here. The
    # allow decision closes the table and carries no error code.
    $expectedDecisions = @(
        @{ Decision = 'not_found'; Code = 'not_found' },
        @{ Decision = 'confidential_admin_only'; Code = 'insufficient_role' },
        @{ Decision = 'classification_above_role'; Code = 'classification_denied' },
        @{ Decision = 'partner_scope'; Code = 'partner_scope_denied' },
        @{ Decision = 'role_not_allowed'; Code = 'insufficient_role' },
        @{ Decision = 'allow'; Code = '' }
    )

    $actualDecisions = @([regex]::Matches($authorizationFragment, 'gate\["decision"\] = "([^"]+)"') |
            ForEach-Object { $_.Groups[1].Value })
    $expectedOrder = @($expectedDecisions | ForEach-Object { $_.Decision })
    $orderMatches = ($actualDecisions.Count -eq $expectedOrder.Count)
    if ($orderMatches) {
        for ($index = 0; $index -lt $expectedOrder.Count; $index++) {
            if ($actualDecisions[$index] -cne $expectedOrder[$index]) { $orderMatches = $false; break }
        }
    }
    Add-Result -Name 'the live product authorization gate is a shared ordered fragment' `
        -Status $(if ($orderMatches) { 'PASS' } else { 'FAIL' }) `
        -Detail ("expected {0}; found {1}" -f ($expectedOrder -join ' > '), ($actualDecisions -join ' > '))

    $codeMismatches = New-Object System.Collections.Generic.List[string]
    foreach ($entry in ($expectedDecisions | Where-Object { $_.Code })) {
        $pattern = 'gate\["decision"\] = "' + [regex]::Escape($entry.Decision) + '";\s*\r?\n\s*gate\["code"\] = "([^"]+)"'
        $match = [regex]::Match($authorizationFragment, $pattern)
        if (-not $match.Success) {
            $codeMismatches.Add(("{0}: no code found" -f $entry.Decision))
        }
        elseif ($match.Groups[1].Value -cne $entry.Code) {
            $codeMismatches.Add(("{0}: expected {1}, found {2}" -f $entry.Decision, $entry.Code, $match.Groups[1].Value))
        }
    }
    $allowCarriesNoCode = $authorizationFragment -match 'gate\["decision"\] = "allow";\s*\r?\n\s*gate\["code"\] = string\.Empty'
    if (-not $allowCarriesNoCode) { $codeMismatches.Add('allow: expected an empty code') }
    Add-Result -Name 'the ordered decisions resolve to the codes the fallback returns' `
        -Status $(if ($codeMismatches.Count -eq 0) { 'PASS' } else { 'FAIL' }) `
        -Detail ($codeMismatches -join '; ')

    # ------------------------------------------------------------------------------------
    # ErrorDetail parity.
    #
    # The detail a denial carries is part of the contract, because a reviewer reads expected and
    # received to understand why the gateway refused. Field and issue are compared per decision,
    # and the orientation of expected against received is pinned separately, because swapping
    # them still produces a well formed detail that means the opposite thing.
    # ------------------------------------------------------------------------------------

    $expectedDetails = @(
        @{ Decision = 'confidential_admin_only'; Field = 'classification'; Issue = 'confidential' },
        @{ Decision = 'classification_above_role'; Field = 'classification'; Issue = 'accessLevel' },
        @{ Decision = 'partner_scope'; Field = 'partnerShared'; Issue = 'partnerScope' },
        @{ Decision = 'role_not_allowed'; Field = 'allowedRoles'; Issue = 'roleNotAllowed' }
    )

    $detailMismatches = New-Object System.Collections.Generic.List[string]
    foreach ($entry in $expectedDetails) {
        $block = '(?s)gate\["decision"\] = "' + [regex]::Escape($entry.Decision) + '";(.{0,600}?)return gate'
        $blockMatch = [regex]::Match($authorizationFragment, $block)
        if (-not $blockMatch.Success) {
            $detailMismatches.Add(("{0}: decision block not found in the fragment" -f $entry.Decision))
            continue
        }
        $body = $blockMatch.Groups[1].Value

        $fieldMatch = [regex]::Match($body, 'gate\["detailField"\] = "([^"]*)"')
        $issueMatch = [regex]::Match($body, 'gate\["detailIssue"\] = "([^"]*)"')
        if (-not $fieldMatch.Success -or $fieldMatch.Groups[1].Value -cne $entry.Field) {
            $detailMismatches.Add(("{0}: field expected {1}, found {2}" -f $entry.Decision, $entry.Field, $fieldMatch.Groups[1].Value))
        }
        if (-not $issueMatch.Success -or $issueMatch.Groups[1].Value -cne $entry.Issue) {
            $detailMismatches.Add(("{0}: issue expected {1}, found {2}" -f $entry.Decision, $entry.Issue, $issueMatch.Groups[1].Value))
        }

        # The fallback must carry the same field and issue for the same decision.
        $serverDetail = "New-ErrorDetail -Field '" + $entry.Field + "' -Issue '" + $entry.Issue + "'"
        if (-not $server.Contains($serverDetail)) {
            $detailMismatches.Add(("{0}: the fallback does not emit {1}" -f $entry.Decision, $serverDetail))
        }
    }
    Add-Result -Name 'every denial detail field and issue matches the live fragment' `
        -Status $(if ($detailMismatches.Count -eq 0) { 'PASS' } else { 'FAIL' }) `
        -Detail ($detailMismatches -join '; ')

    # Decision 4 orientation, in the fragment and in the fallback.
    $liveRoleNotAllowed = [regex]::Match($authorizationFragment,
        '(?s)gate\["decision"\] = "role_not_allowed";(.{0,600}?)return gate')
    $liveExpectedIsList = $false
    $liveReceivedIsRole = $false
    if ($liveRoleNotAllowed.Success) {
        $liveExpectedIsList = $liveRoleNotAllowed.Groups[1].Value -match 'gate\["detailExpected"\] = string\.Join\(",", allowedRoles\)'
        $liveReceivedIsRole = $liveRoleNotAllowed.Groups[1].Value -match 'gate\["detailReceived"\] = role;'
    }
    Add-Result -Name 'the live role_not_allowed detail expects the allowed role list' `
        -Status $(if ($liveExpectedIsList -and $liveReceivedIsRole) { 'PASS' } else { 'FAIL' }) `
        -Detail ("expected is the allowed role list: {0}; received is the caller role: {1}" -f $liveExpectedIsList, $liveReceivedIsRole)
}

Assert-Contains -Name 'the fallback role_not_allowed detail uses the live issue name' -Content $server `
    -Pattern "New-ErrorDetail -Field 'allowedRoles' -Issue 'roleNotAllowed'" `
    -Detail 'demo-product-authorization sets detailIssue to roleNotAllowed.' | Out-Null

Assert-Contains -Name 'the fallback role_not_allowed detail is oriented like the live fragment' -Content $server `
    -Pattern "New-ErrorDetail -Field 'allowedRoles' -Issue 'roleNotAllowed' -Expected \(\`$AllowedRoles -join ','\) -Received \`$Role" `
    -Detail 'Expected must be the record allowed role list and Received must be the caller role. Swapping them still yields a well formed detail that states the opposite.' | Out-Null

Assert-NotContains -Name 'the fallback carries no retired denial issue name' -Content $server `
    -Pattern "roleNotListed" `
    -Detail 'The earlier issue name is not in the live fragment and would not match a gateway response.' | Out-Null

Assert-NotContains -Name 'no denial detail reverses expected and received' -Content $server `
    -Pattern "-Issue 'roleNotAllowed' -Expected \`$Role" `
    -Detail 'Expected is what would have been accepted, never what the caller presented.' | Out-Null

$listDocumentsPolicyPath = Join-Path -Path $policyRoot -ChildPath 'products-api\list-product-documents.xml'
$detailPolicyPath = Join-Path -Path $policyRoot -ChildPath 'products-api\get-product-by-id.xml'
if (-not (Test-Path -LiteralPath $listDocumentsPolicyPath) -or -not (Test-Path -LiteralPath $detailPolicyPath)) {
    Add-Result -Name 'the document list and the product detail share one authorization gate' -Status 'PENDING' `
        -Detail 'The Products API operation policies are not present. Owned by the policy scope of this package.'
}
else {
    $listDocumentsPolicy = Get-Content -LiteralPath $listDocumentsPolicyPath -Raw -Encoding UTF8
    $detailPolicy = Get-Content -LiteralPath $detailPolicyPath -Raw -Encoding UTF8
    $gateFragment = 'fragment-id="demo-product-authorization"'
    $listIncludes = $listDocumentsPolicy.Contains($gateFragment)
    $detailIncludes = $detailPolicy.Contains($gateFragment)
    Add-Result -Name 'the document list and the product detail share one authorization gate' `
        -Status $(if ($listIncludes -and $detailIncludes) { 'PASS' } else { 'FAIL' }) `
        -Detail ("listProductDocuments includes it: {0}; getProductById includes it: {1}" -f $listIncludes, $detailIncludes)
}

Assert-Contains -Name 'fallback applies the parent gate before it assembles a document page' -Content $server `
    -Pattern "(?s)function Invoke-ListProductDocuments.{0,3200}Test-ProductAccess -Role \`$Request\.Role -Product \`$product.{0,400}-Code \`$access\.Code" `
    -Detail 'A denied caller must receive the same 403 as getProductById, not an empty page.' | Out-Null

Assert-Contains -Name 'fallback composes the search filter in the live clause order' -Content $server `
    -Pattern "(?s)function New-SearchFilterExpression.{0,1400}'syntheticData eq true'.{0,200}accessLevel le.{0,200}allowedRoles/any.{0,300}partnerShared eq true" `
    -Detail 'demoBaseSearchFilter puts the partner clause last, so filterApplied must match.' | Out-Null

# ------------------------------------------------------------------------------------
# Summary
# ------------------------------------------------------------------------------------

$passed = @($results | Where-Object { $_.Status -eq 'PASS' }).Count
$failed = @($results | Where-Object { $_.Status -eq 'FAIL' }).Count
$warned = @($results | Where-Object { $_.Status -eq 'WARN' }).Count
$pending = @($results | Where-Object { $_.Status -eq 'PENDING' }).Count

Write-Host ''
Write-Host ("   checks {0}, passed {1}, failed {2}, warnings {3}, pending {4}" -f $results.Count, $passed, $failed, $warned, $pending)

$summary = [pscustomobject]@{
    Suite   = 'IntegrationContracts'
    Total   = $results.Count
    Passed  = $passed
    Failed  = $failed
    Warned  = $warned
    Pending = $pending
    Results = $results
}

if ($MyInvocation.InvocationName -ne '.') {
    if ($failed -gt 0) { $global:LASTEXITCODE = 1 } else { $global:LASTEXITCODE = 0 }
}

return $summary
