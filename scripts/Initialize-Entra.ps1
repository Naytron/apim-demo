#Requires -Version 5.1
<#
.SYNOPSIS
    Creates the two Microsoft Entra ID registrations that the APIM Demo needs.

.DESCRIPTION
    Microsoft guidance for testing a protected web API uses two registrations, and this script
    follows that pattern:

      1. An API registration. It owns the identifier URI, exposes the delegated scope
         access_as_user, declares the four demonstration app roles, and has a service
         principal that receives the role assignment.
      2. A public client registration. It runs the device code flow, holds the delegated
         permission to the API scope, and has a service principal.

    A single registration that requests a token for its own identifier URI can fail with self
    token and consent errors, which is why the API and the client are separated here.

    No client secret and no certificate is created, requested, or stored. The script stops if
    either registration carries a credential.

    The script is idempotent. Identifiers for the app roles and for the exposed scope are
    derived from fixed seeds, so repeated runs produce the same objects and never duplicate a
    registration.

.PARAMETER ConfigPath
    Path to a configuration file. Defaults to scripts\demo-config.local.json.

.PARAMETER TenantId
    Overrides the tenant in the configuration file.

.PARAMETER AssignRoleToSignedInUser
    Assign exactly one demonstration role to the signed in user on the API service principal.
    Any other demonstration role that the same user already holds is removed first, because
    API Management selects the highest role in the token and a user who holds every role can
    never act as a lower privilege persona.

    The earlier name -AssignRolesToSignedInUser is kept as an alias, and it now assigns exactly
    one role rather than all four.

.PARAMETER SignedInUserRole
    Role to assign when -AssignRoleToSignedInUser is supplied. Default ProductAdmin.

.PARAMETER SkipPreAuthorization
    Do not pre authorize the public client on the API registration. Pre authorization removes
    the consent prompt during the device code flow.

.EXAMPLE
    .\Initialize-Entra.ps1 -AssignRoleToSignedInUser

.EXAMPLE
    .\Initialize-Entra.ps1 -AssignRoleToSignedInUser -SignedInUserRole ProductEditor

.NOTES
    Requires permission to create application registrations in the tenant. Ask a tenant
    administrator if a create call is refused.

    Role assignment changes affect newly issued tokens only. A token that was issued earlier
    keeps its claims until it expires, which is what allows a presenter to prepare one token
    per persona in sequence before the demonstration.

    The API registration requests access token version 2, so the audience claim of a caller
    token is the API application id rather than the identifier URI. API Management validates
    that value, and the recorded apiAudience field carries it.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$ConfigPath,
    [string]$TenantId,

    [Alias('AssignRolesToSignedInUser')]
    [switch]$AssignRoleToSignedInUser,

    [ValidateSet('ProductAdmin', 'ProductEditor', 'Partner.Read', 'ReadOnly')]
    [string]$SignedInUserRole = 'ProductAdmin',

    [switch]$SkipPreAuthorization
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path -Path $PSScriptRoot -ChildPath 'lib\ApimDemo.Common.psm1') -Force

Write-DemoBanner -Title 'APIM Demo identity setup' -Subtitle 'Separate API and public client registrations. No client secret is ever created.'

$config = Get-DemoConfig -Path $ConfigPath
if (-not $TenantId) { $TenantId = [string]$config.azure.tenantId }

function Get-ConfigValue {
    param(
        [Parameter(Mandatory)]$Object,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$Default
    )

    if ($Object.PSObject.Properties[$Name] -and [string]$Object.$Name) { return [string]$Object.$Name }
    return $Default
}

$apiDisplayName = Get-ConfigValue -Object $config.entra -Name 'apiAppDisplayName' -Default 'APIM Demo API'
$clientDisplayName = Get-ConfigValue -Object $config.entra -Name 'clientAppDisplayName' -Default 'APIM Demo Public Client'
$scopeName = Get-ConfigValue -Object $config.entra -Name 'scopeName' -Default 'access_as_user'
$signInAudience = Get-ConfigValue -Object $config.entra -Name 'signInAudience' -Default 'AzureADMyOrg'
$redirectUri = Get-ConfigValue -Object $config.entra -Name 'redirectUri' -Default 'http://localhost'
$roles = @($config.entra.roles)

Write-DemoItem -Label 'Configuration file' -Value $config.configPath
Write-DemoItem -Label 'API registration' -Value $apiDisplayName
Write-DemoItem -Label 'Public client registration' -Value $clientDisplayName
Write-DemoItem -Label 'Delegated scope' -Value $scopeName
Write-DemoItem -Label 'Sign in audience' -Value $signInAudience
Write-DemoItem -Label 'Redirect URI' -Value $redirectUri
Write-DemoItem -Label 'Roles' -Value ($roles -join ', ')

Assert-DemoTool -Name 'az' -InstallGuidance 'Install the Azure CLI from https://learn.microsoft.com/cli/azure/install-azure-cli'

$totalSteps = 8
$stateDirectory = Get-DemoStateDirectory -Create
$createdObjects = New-Object System.Collections.Generic.List[object]

function New-DeterministicGuid {
    param([Parameter(Mandatory)][string]$Seed)

    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = $sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($Seed))
    }
    finally {
        $sha.Dispose()
    }
    return ([guid]::new($bytes[0..15])).ToString()
}

function Write-JsonRequestFile {
    param(
        [Parameter(Mandatory)][string]$FileName,
        [Parameter(Mandatory)]$Body
    )

    $path = Join-Path -Path $stateDirectory -ChildPath $FileName
    $Body | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $path -Encoding UTF8
    return $path
}

function Get-ApplicationByDisplayName {
    param([Parameter(Mandatory)][string]$DisplayName)

    $lookup = Invoke-AzCommand -Arguments @('ad', 'app', 'list', '--display-name', $DisplayName, '-o', 'json') -AllowFailure
    if (-not $lookup.Ok) {
        Stop-DemoWithError -Message ("Applications named '{0}' could not be listed." -f $DisplayName) `
            -Guidance 'Confirm that the signed in account can read applications in this tenant.'
    }

    $apps = @()
    if ($null -ne $lookup.Value) { $apps = @($lookup.Value) }

    if ($apps.Count -gt 1) {
        Stop-DemoWithError -Message ("{0} applications already use the display name '{1}'." -f $apps.Count, $DisplayName) `
            -Guidance 'Remove the duplicates, or set a unique display name in the entra section of the configuration file.'
    }

    if ($apps.Count -eq 1) { return $apps[0] }
    return $null
}

function Assert-NoCredential {
    param([Parameter(Mandatory)][string]$ApplicationId, [Parameter(Mandatory)][string]$Label)

    $credentials = Invoke-AzCommand -Arguments @('ad', 'app', 'credential', 'list', '--id', $ApplicationId, '-o', 'json') -AllowFailure -Quiet
    if ($credentials.Ok -and $null -ne $credentials.Value -and @($credentials.Value).Count -gt 0) {
        Stop-DemoWithError -Message ("The {0} registration carries {1} credential entries." -f $Label, @($credentials.Value).Count) `
            -Guidance ("This demonstration uses the device code flow only. Remove the credentials with: az ad app credential delete --id {0} --key-id <key-id>" -f $ApplicationId)
    }
    Write-DemoOk ("No client secret or certificate is present on the {0} registration." -f $Label)
}

function Get-ServicePrincipalForApp {
    param([Parameter(Mandatory)][string]$ApplicationId, [Parameter(Mandatory)][string]$Label)

    $lookup = Invoke-AzCommand -Arguments @('ad', 'sp', 'show', '--id', $ApplicationId, '-o', 'json') -AllowFailure -Quiet
    if ($lookup.Ok -and $null -ne $lookup.Value) {
        Write-DemoOk ("Reusing the {0} service principal {1}." -f $Label, $lookup.Value.id)
        return $lookup.Value
    }

    if ($PSCmdlet.ShouldProcess($ApplicationId, ("Create the {0} service principal" -f $Label))) {
        $created = Invoke-AzCommand -Arguments @('ad', 'sp', 'create', '--id', $ApplicationId, '-o', 'json')
        Write-DemoOk ("Created the {0} service principal {1}." -f $Label, $created.Value.id)
        return $created.Value
    }

    return $null
}

# ------------------------------------------------------------------------------------
Write-DemoStep -Number 1 -Total $totalSteps -Text 'Confirm the signed in tenant'
# ------------------------------------------------------------------------------------

$account = Get-AzAccountContext
Write-DemoItem -Label 'Signed in as' -Value ([string]$account.user.name)
Write-DemoItem -Label 'Tenant' -Value ([string]$account.tenantId)

if ($TenantId -and $TenantId -ne '00000000-0000-0000-0000-000000000000' -and $TenantId -ne [string]$account.tenantId) {
    Stop-DemoWithError -Message ("The signed in tenant {0} does not match the configured tenant {1}." -f $account.tenantId, $TenantId) `
        -Guidance ("Run: az login --tenant {0}" -f $TenantId)
}

# ------------------------------------------------------------------------------------
Write-DemoStep -Number 2 -Total $totalSteps -Text 'Build deterministic role and scope definitions'
# ------------------------------------------------------------------------------------

$roleDefinitions = New-Object System.Collections.Generic.List[object]
foreach ($role in $roles) {
    $roleId = New-DeterministicGuid -Seed ("apim-demo-app-role|" + $role)
    $roleDefinitions.Add([ordered]@{
            id                 = $roleId
            allowedMemberTypes = @('User', 'Application')
            description        = ("Demonstration role {0} for the synthetic APIM Demo product and document APIs." -f $role)
            displayName        = $role
            isEnabled          = $true
            value              = $role
        })
    Write-DemoItem -Label ("role {0}" -f $role) -Value $roleId
}

$scopeId = New-DeterministicGuid -Seed ("apim-demo-api-scope|" + $scopeName)
Write-DemoItem -Label ("scope {0}" -f $scopeName) -Value $scopeId

$scopeDefinition = [ordered]@{
    id                      = $scopeId
    adminConsentDisplayName = 'Access the APIM Demo APIs'
    adminConsentDescription = 'Allows the demonstration client to call the synthetic APIM Demo product, document, and assistant APIs as the signed in user.'
    userConsentDisplayName  = 'Access the APIM Demo APIs'
    userConsentDescription  = 'Allows the demonstration client to call the synthetic APIM Demo product, document, and assistant APIs on your behalf.'
    isEnabled               = $true
    type                    = 'User'
    value                   = $scopeName
}

# Version 2 access tokens carry the API application id in the audience claim rather than the
# identifier URI. The gateway validates that value, and Get-DemoToken.ps1 checks it before a
# token is ever used in a demonstration.
$accessTokenVersion = 2

$rolesFile = Write-JsonRequestFile -FileName 'entra-app-roles.json' -Body $roleDefinitions.ToArray()
Write-DemoInfo ("role manifest written: {0}" -f $rolesFile)

# ------------------------------------------------------------------------------------
Write-DemoStep -Number 3 -Total $totalSteps -Text 'Create or reuse the API registration'
# ------------------------------------------------------------------------------------

$apiApplication = Get-ApplicationByDisplayName -DisplayName $apiDisplayName

if ($null -eq $apiApplication) {
    if (-not $PSCmdlet.ShouldProcess($apiDisplayName, 'Create the API application registration')) {
        Write-DemoWarn 'API registration creation skipped because of -WhatIf.'
        return
    }

    $created = Invoke-AzCommand -Arguments @(
        'ad', 'app', 'create',
        '--display-name', $apiDisplayName,
        '--sign-in-audience', $signInAudience,
        '-o', 'json'
    )
    $apiApplication = $created.Value
    Write-DemoOk ("Created the API registration {0}." -f $apiApplication.appId)
}
else {
    Write-DemoOk ("Reusing the API registration {0}." -f $apiApplication.appId)
}

$apiApplicationId = [string]$apiApplication.appId
$apiApplicationObjectId = [string]$apiApplication.id
$identifierUri = "api://$apiApplicationId"
$fullScope = "$identifierUri/$scopeName"

$createdObjects.Add([ordered]@{
        type          = 'application'
        role          = 'api'
        displayName   = $apiDisplayName
        applicationId = $apiApplicationId
        objectId      = $apiApplicationObjectId
    })

# ------------------------------------------------------------------------------------
Write-DemoStep -Number 4 -Total $totalSteps -Text 'Configure the API registration'
# ------------------------------------------------------------------------------------

if ($PSCmdlet.ShouldProcess($apiApplicationId, 'Apply the identifier URI and the demonstration app roles')) {
    Invoke-AzCommand -Arguments @(
        'ad', 'app', 'update', '--id', $apiApplicationId,
        '--identifier-uris', $identifierUri,
        '--app-roles', "@$rolesFile"
    ) | Out-Null
    Write-DemoOk ("Identifier URI {0} and {1} app roles applied." -f $identifierUri, $roleDefinitions.Count)
}

$currentApi = Invoke-AzCommand -Arguments @('ad', 'app', 'show', '--id', $apiApplicationId, '-o', 'json') -AllowFailure -Quiet
$existingScopes = @()
$existingTokenVersion = $null
if ($currentApi.Ok -and $null -ne $currentApi.Value -and $currentApi.Value.PSObject.Properties['api']) {
    if ($currentApi.Value.api.PSObject.Properties['oauth2PermissionScopes']) {
        $existingScopes = @($currentApi.Value.api.oauth2PermissionScopes)
    }
    if ($currentApi.Value.api.PSObject.Properties['requestedAccessTokenVersion']) {
        $existingTokenVersion = $currentApi.Value.api.requestedAccessTokenVersion
    }
}

$scopeIsCurrent = $false
foreach ($existing in $existingScopes) {
    if ([string]$existing.id -eq $scopeId -and [string]$existing.value -eq $scopeName -and [bool]$existing.isEnabled) {
        $scopeIsCurrent = $true
        break
    }
}

$tokenVersionIsCurrent = ($null -ne $existingTokenVersion -and [int]$existingTokenVersion -eq $accessTokenVersion)

if ($scopeIsCurrent -and $tokenVersionIsCurrent) {
    Write-DemoOk ("The delegated scope {0} is exposed and the access token version is already {1}." -f $scopeName, $accessTokenVersion)
}
elseif ($PSCmdlet.ShouldProcess($apiApplicationId, ("Expose the delegated scope {0} and request access token version {1}" -f $scopeName, $accessTokenVersion))) {
    $scopeBodyFile = Write-JsonRequestFile -FileName 'entra-api-scope.json' -Body ([ordered]@{
            api = [ordered]@{
                requestedAccessTokenVersion = $accessTokenVersion
                oauth2PermissionScopes      = @($scopeDefinition)
            }
        })

    $patched = Invoke-AzCommand -Arguments @(
        'rest', '--method', 'patch',
        '--url', "https://graph.microsoft.com/v1.0/applications/$apiApplicationObjectId",
        '--headers', 'Content-Type=application/json',
        '--body', "@$scopeBodyFile"
    ) -AllowFailure

    Remove-Item -LiteralPath $scopeBodyFile -Force -ErrorAction SilentlyContinue

    if ($patched.Ok) {
        Write-DemoOk ("Exposed the delegated scope {0} and requested access token version {1}." -f $fullScope, $accessTokenVersion)
    }
    else {
        Stop-DemoWithError -Message ("The delegated scope {0} could not be exposed." -f $scopeName) `
            -Guidance ('Microsoft Graph reported: ' + $patched.Output)
    }
}

Assert-NoCredential -ApplicationId $apiApplicationId -Label 'API'

# ------------------------------------------------------------------------------------
Write-DemoStep -Number 5 -Total $totalSteps -Text 'Create or reuse the public client registration'
# ------------------------------------------------------------------------------------

$clientApplication = Get-ApplicationByDisplayName -DisplayName $clientDisplayName

if ($null -eq $clientApplication) {
    if (-not $PSCmdlet.ShouldProcess($clientDisplayName, 'Create the public client application registration')) {
        Write-DemoWarn 'Public client registration creation skipped because of -WhatIf.'
        return
    }

    $created = Invoke-AzCommand -Arguments @(
        'ad', 'app', 'create',
        '--display-name', $clientDisplayName,
        '--sign-in-audience', $signInAudience,
        '--is-fallback-public-client', 'true',
        '--public-client-redirect-uris', $redirectUri,
        '-o', 'json'
    )
    $clientApplication = $created.Value
    Write-DemoOk ("Created the public client registration {0}." -f $clientApplication.appId)
}
else {
    Write-DemoOk ("Reusing the public client registration {0}." -f $clientApplication.appId)
}

$clientApplicationId = [string]$clientApplication.appId
$clientApplicationObjectId = [string]$clientApplication.id

$createdObjects.Add([ordered]@{
        type          = 'application'
        role          = 'client'
        displayName   = $clientDisplayName
        applicationId = $clientApplicationId
        objectId      = $clientApplicationObjectId
    })

# ------------------------------------------------------------------------------------
Write-DemoStep -Number 6 -Total $totalSteps -Text 'Configure the public client registration'
# ------------------------------------------------------------------------------------

$requiredResourceAccess = @(
    [ordered]@{
        resourceAppId  = $apiApplicationId
        resourceAccess = @(
            [ordered]@{ id = $scopeId; type = 'Scope' }
        )
    }
)

$requiredAccessFile = Write-JsonRequestFile -FileName 'entra-client-required-access.json' -Body $requiredResourceAccess

if ($PSCmdlet.ShouldProcess($clientApplicationId, 'Apply public client settings and the delegated permission to the API scope')) {
    Invoke-AzCommand -Arguments @(
        'ad', 'app', 'update', '--id', $clientApplicationId,
        '--is-fallback-public-client', 'true',
        '--public-client-redirect-uris', $redirectUri,
        '--required-resource-accesses', "@$requiredAccessFile"
    ) | Out-Null
    Write-DemoOk ("Public client settings applied, with delegated permission to {0}." -f $fullScope)
}

Remove-Item -LiteralPath $requiredAccessFile -Force -ErrorAction SilentlyContinue

Assert-NoCredential -ApplicationId $clientApplicationId -Label 'public client'

if ($SkipPreAuthorization) {
    Write-DemoInfo 'Pre authorization skipped. The presenter consents once during the first device code sign in.'
}
elseif ($PSCmdlet.ShouldProcess($apiApplicationId, 'Pre authorize the public client on the API registration')) {
    $preAuthFile = Write-JsonRequestFile -FileName 'entra-api-preauth.json' -Body ([ordered]@{
            api = [ordered]@{
                requestedAccessTokenVersion = $accessTokenVersion
                oauth2PermissionScopes      = @($scopeDefinition)
                preAuthorizedApplications   = @(
                    [ordered]@{
                        appId                  = $clientApplicationId
                        delegatedPermissionIds = @($scopeId)
                    }
                )
            }
        })

    $preAuthorized = Invoke-AzCommand -Arguments @(
        'rest', '--method', 'patch',
        '--url', "https://graph.microsoft.com/v1.0/applications/$apiApplicationObjectId",
        '--headers', 'Content-Type=application/json',
        '--body', "@$preAuthFile"
    ) -AllowFailure

    Remove-Item -LiteralPath $preAuthFile -Force -ErrorAction SilentlyContinue

    if ($preAuthorized.Ok) {
        Write-DemoOk 'The public client is pre authorized, so the device code flow shows no consent prompt.'
    }
    else {
        Write-DemoWarn 'The public client could not be pre authorized.'
        Write-DemoInfo 'The demonstration still works. The presenter consents once during the first device code sign in.'
    }
}

# ------------------------------------------------------------------------------------
Write-DemoStep -Number 7 -Total $totalSteps -Text 'Service principals'
# ------------------------------------------------------------------------------------

$apiServicePrincipal = Get-ServicePrincipalForApp -ApplicationId $apiApplicationId -Label 'API'
$clientServicePrincipal = Get-ServicePrincipalForApp -ApplicationId $clientApplicationId -Label 'public client'

$apiServicePrincipalId = ''
if ($null -ne $apiServicePrincipal) {
    $apiServicePrincipalId = [string]$apiServicePrincipal.id
    $createdObjects.Add([ordered]@{
            type          = 'servicePrincipal'
            role          = 'api'
            displayName   = $apiDisplayName
            applicationId = $apiApplicationId
            objectId      = $apiServicePrincipalId
        })
}

$clientServicePrincipalId = ''
if ($null -ne $clientServicePrincipal) {
    $clientServicePrincipalId = [string]$clientServicePrincipal.id
    $createdObjects.Add([ordered]@{
            type          = 'servicePrincipal'
            role          = 'client'
            displayName   = $clientDisplayName
            applicationId = $clientApplicationId
            objectId      = $clientServicePrincipalId
        })
}

# ------------------------------------------------------------------------------------
Write-DemoStep -Number 8 -Total $totalSteps -Text 'Single role assignment on the API service principal'
# ------------------------------------------------------------------------------------

$assignedRoleValue = ''

if ($AssignRoleToSignedInUser -and $apiServicePrincipalId) {
    $userIdResult = Invoke-AzCommand -Arguments @('ad', 'signed-in-user', 'show', '--query', 'id', '-o', 'tsv') -AllowFailure -Raw -Quiet

    if (-not $userIdResult.Ok -or -not $userIdResult.Output.Trim()) {
        Stop-DemoWithError -Message 'The signed in user object id could not be read, so the persona role could not be assigned.' `
            -Guidance 'Sign in with a user account rather than a service principal, or assign the role in the Azure portal.'
    }

    $userId = $userIdResult.Output.Trim()

    $target = $roleDefinitions | Where-Object { [string]$_.value -eq $SignedInUserRole } | Select-Object -First 1
    if ($null -eq $target) {
        Stop-DemoWithError -Message ("The role {0} is not defined by this application." -f $SignedInUserRole) `
            -Guidance ('Configured roles are: ' + (($roleDefinitions | ForEach-Object { $_.value }) -join ', '))
    }

    Write-DemoItem -Label 'Persona role' -Value $SignedInUserRole
    Write-DemoItem -Label 'Assigned on' -Value ("API service principal {0}" -f $apiServicePrincipalId)
    Write-DemoInfo 'API Management selects the highest role in the token, so exactly one demonstration role is held at a time.'

    $currentAssignments = Invoke-AzCommand -Arguments @(
        'rest', '--method', 'get',
        '--url', "https://graph.microsoft.com/v1.0/users/$userId/appRoleAssignments",
        '-o', 'json'
    ) -AllowFailure -Quiet

    if (-not $currentAssignments.Ok) {
        Stop-DemoWithError -Message 'The existing app role assignments could not be read.' `
            -Guidance 'Grant the signed in account permission to read its own app role assignments, or assign the role in the Azure portal.'
    }

    $existing = @()
    if ($null -ne $currentAssignments.Value -and $currentAssignments.Value.PSObject.Properties['value']) {
        $existing = @($currentAssignments.Value.value | Where-Object { [string]$_.resourceId -eq $apiServicePrincipalId })
    }

    $alreadyAssigned = $false
    $removalFailures = New-Object System.Collections.Generic.List[string]

    foreach ($assignment in $existing) {
        $assignmentRoleId = [string]$assignment.appRoleId
        $assignmentId = [string]$assignment.id

        if ($assignmentRoleId -eq [string]$target.id) {
            $alreadyAssigned = $true
            Write-DemoOk ("Role {0} is already assigned." -f $SignedInUserRole)
            continue
        }

        $staleRole = $roleDefinitions | Where-Object { [string]$_.id -eq $assignmentRoleId } | Select-Object -First 1
        $staleName = if ($null -ne $staleRole) { [string]$staleRole.value } else { $assignmentRoleId }

        if ($PSCmdlet.ShouldProcess($staleName, 'Remove the previous demonstration role from the signed in user')) {
            $removed = Invoke-AzCommand -Arguments @(
                'rest', '--method', 'delete',
                '--url', "https://graph.microsoft.com/v1.0/users/$userId/appRoleAssignments/$assignmentId"
            ) -AllowFailure

            if ($removed.Ok) {
                Write-DemoOk ("Removed the previous role {0}." -f $staleName)
            }
            else {
                $removalFailures.Add(("{0}: {1}" -f $staleName, $removed.Output))
            }
        }
    }

    if ($removalFailures.Count -gt 0) {
        Stop-DemoWithError -Message ('A previous demonstration role could not be removed: ' + ($removalFailures -join ' | ')) `
            -Guidance 'The signed in account must be able to delete its own app role assignments, or an administrator must remove them. Leaving more than one role in place would break the persona demonstration, because API Management selects the highest role in the token.'
    }

    if ($alreadyAssigned) {
        $assignedRoleValue = $SignedInUserRole
    }
    elseif ($PSCmdlet.ShouldProcess($SignedInUserRole, 'Assign the demonstration app role to the signed in user')) {
        $bodyFile = Write-JsonRequestFile -FileName ("entra-assignment-{0}.json" -f $SignedInUserRole.Replace('.', '-')) -Body ([ordered]@{
                principalId = $userId
                resourceId  = $apiServicePrincipalId
                appRoleId   = [string]$target.id
            })

        $assignment = Invoke-AzCommand -Arguments @(
            'rest', '--method', 'post',
            '--url', "https://graph.microsoft.com/v1.0/users/$userId/appRoleAssignments",
            '--headers', 'Content-Type=application/json',
            '--body', "@$bodyFile",
            '-o', 'json'
        ) -AllowFailure

        Remove-Item -LiteralPath $bodyFile -Force -ErrorAction SilentlyContinue

        if ($assignment.Ok) {
            Write-DemoOk ("Assigned role {0}." -f $SignedInUserRole)
            $assignedRoleValue = $SignedInUserRole
        }
        else {
            Stop-DemoWithError -Message ("The role {0} could not be assigned." -f $SignedInUserRole) `
                -Guidance ('Microsoft Graph reported: ' + $assignment.Output)
        }
    }

    Write-Host ''
    Write-DemoInfo 'Tokens already issued keep their claims until they expire.'
    Write-DemoInfo 'To prepare several personas, repeat this pair of commands for each role before the demonstration:'
    Write-DemoInfo '  .\Initialize-Entra.ps1 -AssignRoleToSignedInUser -SignedInUserRole ProductEditor'
    Write-DemoInfo '  .\Get-DemoToken.ps1 -Role ProductEditor'
}
elseif (-not $AssignRoleToSignedInUser) {
    Write-DemoInfo 'Skipped. Pass -AssignRoleToSignedInUser to assign one demonstration role to yourself.'
    Write-DemoInfo 'Select the persona with -SignedInUserRole. The default is ProductAdmin.'
}

# ------------------------------------------------------------------------------------
Write-DemoSection -Text 'Identity summary'
# ------------------------------------------------------------------------------------

$state = [ordered]@{
    generatedAtUtc            = (Get-Date).ToUniversalTime().ToString('o')
    tenantId                  = [string]$account.tenantId
    registrationModel         = 'separate API resource registration and public client registration'
    apiApplicationId          = $apiApplicationId
    apiApplicationObjectId    = $apiApplicationObjectId
    apiServicePrincipalId     = $apiServicePrincipalId
    apiDisplayName            = $apiDisplayName
    identifierUri             = $identifierUri
    scopeName                 = $scopeName
    scopeId                   = $scopeId
    scope                     = $fullScope
    accessTokenVersion        = $accessTokenVersion
    apiAudience               = $apiApplicationId
    clientApplicationId       = $clientApplicationId
    clientApplicationObjectId = $clientApplicationObjectId
    clientServicePrincipalId  = $clientServicePrincipalId
    clientDisplayName         = $clientDisplayName
    redirectUri               = $redirectUri
    signInAudience            = $signInAudience
    authenticationFlow        = 'device code, public client, no secret'
    roles                     = $roleDefinitions.ToArray()
    signedInUserRole          = $assignedRoleValue
    roleAssignmentModel       = 'exactly one demonstration role per identity on the API service principal, because API Management selects the highest role in the token'
    createdObjectIds          = $createdObjects.ToArray()
    clientSecretCreated       = $false
    syntheticDemoResource     = $true
}
Save-DemoState -Name 'entra' -Data $state | Out-Null

Write-Host ''
Write-DemoItem -Label 'API application id' -Value $apiApplicationId
Write-DemoItem -Label 'API service principal' -Value $apiServicePrincipalId
Write-DemoItem -Label 'Identifier URI' -Value $identifierUri
Write-DemoItem -Label 'Access token version' -Value "$accessTokenVersion"
Write-DemoItem -Label 'Expected audience claim' -Value $apiApplicationId
Write-DemoItem -Label 'Delegated scope' -Value $fullScope
Write-DemoItem -Label 'Public client application id' -Value $clientApplicationId
Write-DemoItem -Label 'Public client service principal' -Value $clientServicePrincipalId
Write-DemoItem -Label 'Client secret' -Value 'none, and none will be created'
Write-DemoItem -Label 'Assigned persona role' -Value $(if ($assignedRoleValue) { $assignedRoleValue } else { 'none assigned by this run' })
Write-DemoItem -Label 'Objects recorded for teardown' -Value ("{0}" -f $createdObjects.Count)
Write-Host ''
Write-DemoOk 'Identity setup complete.'
Write-DemoInfo ("Next: .\Get-DemoToken.ps1 -Role {0}" -f $(if ($assignedRoleValue) { $assignedRoleValue } else { 'ProductAdmin' }))
Write-DemoInfo 'Then:  .\Deploy-Demo.ps1'
Write-Host ''
