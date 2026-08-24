#Requires -Version 5.1
<#
.SYNOPSIS
    Obtains a demonstration access token for one persona.

.DESCRIPTION
    Live mode runs the Microsoft Entra ID device code flow with the public client registration
    that Initialize-Entra.ps1 created, and requests the delegated scope that the separate API
    registration exposes. No client secret is used, requested, or stored.

    Fallback mode mints a clearly marked synthetic token that only the local fallback server
    accepts. Fallback tokens are not signed and carry no privilege anywhere.

    Tokens are written to the ignored .demo-state directory. The token value is never printed
    unless -ShowToken is supplied, and it is never written into the repository.

.PARAMETER Role
    Persona to request. One of ProductAdmin, ProductEditor, Partner.Read, ReadOnly.

.PARAMETER Mode
    Live runs the device code flow. Fallback mints a local synthetic token.
    Auto selects Live when .demo-state\entra.json exists, otherwise Fallback.

.PARAMETER ShowToken
    Print the token value to the console. Off by default so a projector never shows a token.

.PARAMETER TimeoutSeconds
    How long to wait for the device code sign in to complete. Default 300.

.EXAMPLE
    .\Get-DemoToken.ps1 -Role ProductAdmin

.EXAMPLE
    .\Get-DemoToken.ps1 -Role Partner.Read -Mode Fallback

.NOTES
    Run .\Set-DemoMode.ps1 afterwards to refresh client\.env for the REST Client collection.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('ProductAdmin', 'ProductEditor', 'Partner.Read', 'ReadOnly')]
    [string]$Role,

    [ValidateSet('Auto', 'Live', 'Fallback')]
    [string]$Mode = 'Auto',

    [switch]$ShowToken,

    [ValidateRange(30, 900)]
    [int]$TimeoutSeconds = 300,

    [switch]$Expired
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path -Path $PSScriptRoot -ChildPath 'lib\ApimDemo.Common.psm1') -Force

Write-DemoBanner -Title "APIM Demo token for $Role" -Subtitle 'Device code flow only. No client secret is used.'

$entraState = Read-DemoState -Name 'entra'

if ($Mode -eq 'Auto') {
    $Mode = if ($null -ne $entraState) { 'Live' } else { 'Fallback' }
    Write-DemoInfo ("Mode resolved to {0}." -f $Mode)
}

$stateName = 'token-' + $Role.Replace('.', '-').ToLowerInvariant()

function Show-TokenClaims {
    param([Parameter(Mandatory)][string]$Token)

    $claims = ConvertFrom-TokenPayload -Token $Token
    if ($null -eq $claims) {
        Write-DemoWarn 'The token payload could not be decoded, so no claims were displayed.'
        return
    }

    $roleClaim = '(none)'
    if ($claims.PSObject.Properties['roles']) { $roleClaim = (@($claims.roles) -join ', ') }
    $audience = ''
    if ($claims.PSObject.Properties['aud']) { $audience = [string]$claims.aud }
    $authorizedParty = ''
    if ($claims.PSObject.Properties['azp']) { $authorizedParty = [string]$claims.azp }
    elseif ($claims.PSObject.Properties['appid']) { $authorizedParty = [string]$claims.appid }
    $expiry = ''
    if ($claims.PSObject.Properties['exp']) {
        $expiry = [System.DateTimeOffset]::FromUnixTimeSeconds([int64]$claims.exp).UtcDateTime.ToString('yyyy-MM-dd HH:mm:ss') + ' UTC'
    }

    Write-DemoItem -Label 'Role claim' -Value $roleClaim
    Write-DemoItem -Label 'Audience' -Value $audience
    Write-DemoItem -Label 'Authorized party' -Value $authorizedParty
    Write-DemoItem -Label 'Expires' -Value $expiry
}

function ConvertFrom-TokenPayload {
    param([Parameter(Mandatory)][string]$Token)

    $parts = $Token.Split('.')
    if ($parts.Count -ne 3) { return $null }

    $segment = $parts[1].Replace('-', '+').Replace('_', '/')
    switch ($segment.Length % 4) {
        2 { $segment += '==' }
        3 { $segment += '=' }
    }

    try {
        return ([System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($segment)) | ConvertFrom-Json)
    }
    catch [System.FormatException] {
        return $null
    }
    catch [System.ArgumentException] {
        return $null
    }
}

function Assert-TokenMatchesDemo {
    <#
    .SYNOPSIS
        Fails the run unless the issued token can actually drive the requested persona.
    #>
    param(
        [Parameter(Mandatory)][string]$Token,
        [Parameter(Mandatory)][string]$ExpectedRole,
        [Parameter(Mandatory)][string]$ExpectedAudience,
        [Parameter(Mandatory)][string]$ExpectedClientId
    )

    $claims = ConvertFrom-TokenPayload -Token $Token
    if ($null -eq $claims) {
        Stop-DemoWithError -Message 'The issued token could not be decoded.' `
            -Guidance 'Request the token again. A token that cannot be decoded cannot be validated by the gateway either.'
    }

    $roles = @()
    if ($claims.PSObject.Properties['roles']) { $roles = @($claims.roles | ForEach-Object { [string]$_ }) }
    if ($roles -notcontains $ExpectedRole) {
        $rolesText = if ($roles.Count -gt 0) { $roles -join ', ' } else { 'none' }
        Stop-DemoWithError -Message ("The issued token does not carry the {0} role." -f $ExpectedRole) `
            -Guidance ("Roles in the token: {0}. Run: .\Initialize-Entra.ps1 -AssignRoleToSignedInUser -SignedInUserRole {1}, then request the token again. Role changes only affect newly issued tokens." -f $rolesText, $ExpectedRole)
    }

    $audience = ''
    if ($claims.PSObject.Properties['aud']) { $audience = [string]$claims.aud }
    if ($audience -ne $ExpectedAudience) {
        Stop-DemoWithError -Message ("The token audience {0} does not match the API application id {1}." -f $audience, $ExpectedAudience) `
            -Guidance 'The API registration must request access token version 2 so that the audience claim is the API application id. Run .\Initialize-Entra.ps1 again.'
    }

    $authorizedParty = ''
    if ($claims.PSObject.Properties['azp']) { $authorizedParty = [string]$claims.azp }
    elseif ($claims.PSObject.Properties['appid']) { $authorizedParty = [string]$claims.appid }

    if ($authorizedParty -ne $ExpectedClientId) {
        Stop-DemoWithError -Message ("The token was issued to client {0} rather than the demonstration public client {1}." -f $authorizedParty, $ExpectedClientId) `
            -Guidance 'Request the token with this package so that the public client registration is used.'
    }

    Write-DemoOk ("Token validated: role {0}, audience {1}, client {2}." -f $ExpectedRole, $ExpectedAudience, $ExpectedClientId)
}

if ($Mode -eq 'Fallback') {
    Write-DemoSection -Text 'Synthetic token'

    $token = New-SyntheticDemoToken -Role $Role -Expired:$Expired
    $record = [ordered]@{
        generatedAtUtc = (Get-Date).ToUniversalTime().ToString('o')
        role           = $Role
        mode           = 'fallback'
        syntheticToken = $true
        signed         = $false
        accessToken    = $token
        note           = 'SYNTHETIC DEMONSTRATION TOKEN. Accepted only by the local fallback server. Not valid anywhere else.'
    }
    Save-DemoState -Name $stateName -Data $record | Out-Null

    Show-TokenClaims -Token $token
    if ($ShowToken) {
        Write-Host ''
        Write-Host $token
    }
    else {
        Write-DemoInfo 'Token value hidden. Pass -ShowToken to display it.'
    }

    Write-Host ''
    Write-DemoOk 'Synthetic token created.'
    Write-DemoInfo 'Next: .\Set-DemoMode.ps1 -Mode Fallback'
    Write-Host ''
    return
}

# ------------------------------------------------------------------------------------
# Live device code flow
# ------------------------------------------------------------------------------------

if ($null -eq $entraState) {
    Stop-DemoWithError -Message 'No identity state was found for live mode.' `
        -Guidance 'Run .\Initialize-Entra.ps1 first, or request a local token with -Mode Fallback.'
}

if (-not $entraState.PSObject.Properties['clientApplicationId']) {
    Stop-DemoWithError -Message 'The identity state was written by an earlier version of this package.' `
        -Guidance 'Run .\Initialize-Entra.ps1 again. The demonstration now uses a separate API registration and public client registration, and the token request needs the public client application id and the delegated scope.'
}

if (-not $entraState.PSObject.Properties['apiAudience'] -or -not [string]$entraState.apiAudience) {
    Stop-DemoWithError -Message 'The identity state records no API audience, so the issued token cannot be checked.' `
        -Guidance 'Run .\Initialize-Entra.ps1 again so that the API registration requests access token version 2 and records apiAudience.'
}

$tenantId = [string]$entraState.tenantId
$clientId = [string]$entraState.clientApplicationId
$scope = [string]$entraState.scope

if (-not $clientId) {
    Stop-DemoWithError -Message 'The recorded public client application id is empty.' -Guidance 'Run .\Initialize-Entra.ps1 again.'
}
if (-not $scope) {
    Stop-DemoWithError -Message 'The recorded delegated scope is empty.' -Guidance 'Run .\Initialize-Entra.ps1 again so that the API registration exposes access_as_user.'
}

Write-DemoItem -Label 'Tenant' -Value $tenantId
Write-DemoItem -Label 'Public client id' -Value $clientId
Write-DemoItem -Label 'API application id' -Value ([string]$entraState.apiApplicationId)
Write-DemoItem -Label 'Expected audience' -Value ([string]$entraState.apiAudience)
Write-DemoItem -Label 'Delegated scope' -Value $scope
Write-DemoItem -Label 'Client secret' -Value 'none'

Write-DemoSection -Text 'Device code sign in'

$deviceCodeUri = "https://login.microsoftonline.com/$tenantId/oauth2/v2.0/devicecode"
$tokenUri = "https://login.microsoftonline.com/$tenantId/oauth2/v2.0/token"
$form = "client_id=$clientId&scope=" + [System.Uri]::EscapeDataString("$scope offline_access")

$deviceResponse = Invoke-DemoRequest -Method POST -Uri $deviceCodeUri -Body $form -ContentType 'application/x-www-form-urlencoded'

if ($deviceResponse.StatusCode -ne 200 -or $null -eq $deviceResponse.Json) {
    Stop-DemoWithError -Message ("The device code request failed with status {0}." -f $deviceResponse.StatusCode) `
        -Guidance ("Response: " + $deviceResponse.Content)
}

$device = $deviceResponse.Json
Write-Host ''
Write-Host '  ------------------------------------------------------------------' -ForegroundColor Yellow
Write-Host ("  1. Open {0}" -f $device.verification_uri) -ForegroundColor Yellow
Write-Host ("  2. Enter the code {0}" -f $device.user_code) -ForegroundColor Yellow
Write-Host ("  3. Sign in as the persona that holds the {0} role" -f $Role) -ForegroundColor Yellow
Write-Host '  ------------------------------------------------------------------' -ForegroundColor Yellow
Write-Host ''

$interval = 5
if ($device.PSObject.Properties['interval']) { $interval = [int]$device.interval }

$deadline = (Get-Date).AddSeconds($TimeoutSeconds)
$accessToken = $null
$expiresIn = 0

while ((Get-Date) -lt $deadline) {
    Start-Sleep -Seconds $interval

    $pollBody = 'grant_type=urn:ietf:params:oauth:grant-type:device_code' +
    "&client_id=$clientId" +
    ('&device_code=' + [System.Uri]::EscapeDataString([string]$device.device_code))

    $pollResponse = Invoke-DemoRequest -Method POST -Uri $tokenUri -Body $pollBody -ContentType 'application/x-www-form-urlencoded'

    if ($pollResponse.StatusCode -eq 200 -and $null -ne $pollResponse.Json) {
        $accessToken = [string]$pollResponse.Json.access_token
        if ($pollResponse.Json.PSObject.Properties['expires_in']) { $expiresIn = [int]$pollResponse.Json.expires_in }
        break
    }

    $errorCode = ''
    if ($null -ne $pollResponse.Json -and $pollResponse.Json.PSObject.Properties['error']) {
        $errorCode = [string]$pollResponse.Json.error
    }

    switch ($errorCode) {
        'authorization_pending' { Write-DemoInfo 'Waiting for sign in to complete.' }
        'slow_down' { $interval += 5; Write-DemoInfo 'Slowing the poll interval as instructed by the identity provider.' }
        'expired_token' {
            Stop-DemoWithError -Message 'The device code expired before sign in completed.' -Guidance 'Run the script again and complete sign in more quickly.'
        }
        'authorization_declined' {
            Stop-DemoWithError -Message 'Sign in was declined.' -Guidance 'Run the script again and approve the sign in request.'
        }
        default {
            Stop-DemoWithError -Message ("The token request failed with status {0}." -f $pollResponse.StatusCode) `
                -Guidance ("Response: " + $pollResponse.Content)
        }
    }
}

if (-not $accessToken) {
    Stop-DemoWithError -Message 'No access token was received before the timeout.' `
        -Guidance 'Run the script again, or use -Mode Fallback to rehearse without Azure.'
}

# A token that does not carry the requested role, or that is scoped to another audience or
# client, would fail at the gateway during the demonstration. Fail here instead.
Assert-TokenMatchesDemo -Token $accessToken -ExpectedRole $Role `
    -ExpectedAudience ([string]$entraState.apiAudience) -ExpectedClientId $clientId

$record = [ordered]@{
    generatedAtUtc      = (Get-Date).ToUniversalTime().ToString('o')
    role                = $Role
    mode                = 'live'
    tenantId            = $tenantId
    clientApplicationId = $clientId
    apiApplicationId    = [string]$entraState.apiApplicationId
    scope               = $scope
    expiresInSeconds    = $expiresIn
    expiresAtUtc        = (Get-Date).ToUniversalTime().AddSeconds($expiresIn).ToString('o')
    accessToken         = $accessToken
    note                = 'Real access token. Stored only in the ignored .demo-state directory. Do not share or commit this file.'
}
Save-DemoState -Name $stateName -Data $record | Out-Null

Write-Host ''
Show-TokenClaims -Token $accessToken

if ($ShowToken) {
    Write-Host ''
    Write-Host $accessToken
}
else {
    Write-DemoInfo 'Token value hidden. Pass -ShowToken to display it.'
}

Write-Host ''
Write-DemoOk 'Access token acquired.'
Write-DemoInfo 'Next: .\Set-DemoMode.ps1 -Mode Live -GatewayUrl https://<apim-name>.azure-api.net'
Write-Host ''
