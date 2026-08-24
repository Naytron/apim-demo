#Requires -Version 5.1
<#
.SYNOPSIS
    Switches the REST Client collection between the local fallback server and the live gateway.

.DESCRIPTION
    Writes client\.env, which the REST Client collection reads with the dotenv variable
    syntax. One command switches every request in client\apim-demo.http between modes.

    Fallback mode writes synthetic tokens that only the local fallback server accepts.
    Live mode copies the tokens that Get-DemoToken.ps1 stored in .demo-state.

    client\.env is ignored by git through client\.gitignore. No token is ever written into a
    tracked file.

.PARAMETER Mode
    Fallback points the collection at the local server. Live points it at the API Management
    gateway.

.PARAMETER GatewayUrl
    Gateway base URL for live mode. Defaults to the value recorded by Deploy-Demo.ps1.

.PARAMETER SubscriptionKey
    Overrides the internal product key for live mode. Both product keys default to the values
    recorded in .demo-state\apim-subscription.json.

.PARAMETER PartnerSubscriptionKey
    Overrides the partner product key for live mode.

.PARAMETER Port
    Fallback server port. Defaults to fallback.port in the configuration file.

.EXAMPLE
    .\Set-DemoMode.ps1 -Mode Fallback

.EXAMPLE
    .\Set-DemoMode.ps1 -Mode Live -GatewayUrl https://apim-demo.azure-api.net
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('Fallback', 'Live')]
    [string]$Mode,

    [string]$GatewayUrl,
    [string]$SubscriptionKey,
    [string]$PartnerSubscriptionKey,

    [ValidateRange(1024, 65535)]
    [int]$Port
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path -Path $PSScriptRoot -ChildPath 'lib\ApimDemo.Common.psm1') -Force

Write-DemoBanner -Title "APIM Demo client mode: $Mode"

$root = Get-DemoRoot
$clientDirectory = Join-Path -Path $root -ChildPath 'client'
if (-not (Test-Path -LiteralPath $clientDirectory)) {
    Stop-DemoWithError -Message 'The client folder was not found.' -Guidance 'Restore the client folder before switching modes.'
}

$envPath = Join-Path -Path $clientDirectory -ChildPath '.env'
$values = [ordered]@{}

if ($Mode -eq 'Fallback') {
    if (-not $Port) {
        $config = Get-DemoConfig
        $Port = [int]$config.fallback.port
    }

    $values['DEMO_MODE'] = 'fallback'
    $values['DEMO_BASE_URL'] = "http://localhost:$Port"
    $values['DEMO_SUBSCRIPTION_KEY_INTERNAL'] = 'synthetic-demo-internal-key'
    $values['DEMO_SUBSCRIPTION_KEY_PARTNER'] = 'synthetic-demo-partner-key'
    $values['DEMO_TOKEN_PRODUCT_ADMIN'] = (New-SyntheticDemoToken -Role 'ProductAdmin' -ValidMinutes 480)
    $values['DEMO_TOKEN_PRODUCT_EDITOR'] = (New-SyntheticDemoToken -Role 'ProductEditor' -ValidMinutes 480)
    $values['DEMO_TOKEN_PARTNER_READ'] = (New-SyntheticDemoToken -Role 'Partner.Read' -ValidMinutes 480)
    $values['DEMO_TOKEN_READONLY'] = (New-SyntheticDemoToken -Role 'ReadOnly' -ValidMinutes 480)
    $values['DEMO_TOKEN_EXPIRED'] = (New-SyntheticDemoToken -Role 'ProductEditor' -Expired)

    Write-DemoItem -Label 'Base URL' -Value $values['DEMO_BASE_URL']
    Write-DemoItem -Label 'Product keys' -Value 'deterministic synthetic values for the internal and partner products'
    Write-DemoItem -Label 'Tokens' -Value 'synthetic, accepted only by the local fallback server'
}
else {
    $deployment = Read-DemoState -Name 'deployment'

    if (-not $GatewayUrl) {
        if ($null -ne $deployment -and $deployment.PSObject.Properties['gatewayUrl']) {
            $GatewayUrl = [string]$deployment.gatewayUrl
        }
    }
    if (-not $GatewayUrl) {
        Stop-DemoWithError -Message 'No gateway URL is available for live mode.' `
            -Guidance 'Pass -GatewayUrl https://<apim-name>.azure-api.net, or run Deploy-Demo.ps1 first.'
    }

    $apimSubscription = Read-DemoState -Name 'apim-subscription'

    if (-not $SubscriptionKey -and $null -ne $apimSubscription) {
        if ($apimSubscription.PSObject.Properties['internal'] -and $apimSubscription.internal.PSObject.Properties['primaryKey']) {
            $SubscriptionKey = [string]$apimSubscription.internal.primaryKey
        }
        elseif ($apimSubscription.PSObject.Properties['primaryKey']) {
            $SubscriptionKey = [string]$apimSubscription.primaryKey
        }
    }
    if (-not $PartnerSubscriptionKey -and $null -ne $apimSubscription) {
        if ($apimSubscription.PSObject.Properties['partner'] -and $apimSubscription.partner.PSObject.Properties['primaryKey']) {
            $PartnerSubscriptionKey = [string]$apimSubscription.partner.primaryKey
        }
    }

    if (-not $SubscriptionKey) {
        $SubscriptionKey = 'set-this-value-run-Deploy-Demo-or-copy-from-the-portal'
        Write-DemoWarn 'No internal product key was supplied or recorded. A non-secret demo sentinel was written.'
    }
    else {
        Write-DemoOk 'Internal staff product key found.'
    }

    if (-not $PartnerSubscriptionKey) {
        $PartnerSubscriptionKey = 'set-this-value-run-Deploy-Demo-or-copy-from-the-portal'
        Write-DemoWarn 'No partner product key was supplied or recorded. A non-secret demo sentinel was written.'
    }
    else {
        Write-DemoOk 'External reseller partner product key found.'
    }

    $values['DEMO_MODE'] = 'live'
    $values['DEMO_BASE_URL'] = $GatewayUrl.TrimEnd('/')
    $values['DEMO_SUBSCRIPTION_KEY_INTERNAL'] = $SubscriptionKey
    $values['DEMO_SUBSCRIPTION_KEY_PARTNER'] = $PartnerSubscriptionKey

    $roleVariables = @{
        'ProductAdmin'  = 'DEMO_TOKEN_PRODUCT_ADMIN'
        'ProductEditor' = 'DEMO_TOKEN_PRODUCT_EDITOR'
        'Partner.Read'  = 'DEMO_TOKEN_PARTNER_READ'
        'ReadOnly'      = 'DEMO_TOKEN_READONLY'
    }

    foreach ($role in @('ProductAdmin', 'ProductEditor', 'Partner.Read', 'ReadOnly')) {
        $stateName = 'token-' + $role.Replace('.', '-').ToLowerInvariant()
        $tokenState = Read-DemoState -Name $stateName
        if ($null -ne $tokenState -and $tokenState.PSObject.Properties['accessToken']) {
            $values[$roleVariables[$role]] = [string]$tokenState.accessToken
            Write-DemoOk ("Token found for {0}." -f $role)
        }
        else {
            $values[$roleVariables[$role]] = 'unset-run-Get-DemoToken'
            Write-DemoWarn ("No token is stored for {0}. Run: .\Get-DemoToken.ps1 -Role {0}" -f $role)
        }
    }

    $values['DEMO_TOKEN_EXPIRED'] = 'expired.token.demo-sentinel'

    Write-DemoItem -Label 'Base URL' -Value $values['DEMO_BASE_URL']
}

$lines = New-Object System.Collections.Generic.List[string]
$lines.Add('# Generated by scripts\Set-DemoMode.ps1. Do not commit this file.')
$lines.Add('# This file is ignored by client\.gitignore.')
$lines.Add(('# Generated at {0}' -f (Get-Date).ToUniversalTime().ToString('o')))
$lines.Add('')
foreach ($key in $values.Keys) {
    $lines.Add(('{0}={1}' -f $key, $values[$key]))
}
$lines.Add('')

Set-Content -LiteralPath $envPath -Value ($lines -join [Environment]::NewLine) -Encoding UTF8

Write-Host ''
Write-DemoOk ("client\.env written for {0} mode." -f $Mode.ToLowerInvariant())
Write-DemoItem -Label 'File' -Value $envPath

if ($Mode -eq 'Live') {
    Write-DemoWarn 'This file now holds real access tokens and two product keys. It is ignored by client\.gitignore. Do not commit it and do not display it on a projector.'
}

Write-DemoInfo 'Open client\apim-demo.http in Visual Studio Code with the REST Client extension.'
Write-Host ''
