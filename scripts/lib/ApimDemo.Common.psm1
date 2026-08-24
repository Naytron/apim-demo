#Requires -Version 5.1
<#
.SYNOPSIS
    Shared helpers for the APIM Demo package scripts.

.DESCRIPTION
    Console output, local state handling, Azure CLI wrapping, HTTP helpers, and synthetic
    token minting. Every script in scripts\ imports this module so that behavior, output
    formatting, and failure handling stay identical across the package.

    This module never writes secrets to the repository. All runtime values are written to
    the ignored .demo-state directory in the repository root.
#>

Set-StrictMode -Version Latest

$script:ModuleRoot = $PSScriptRoot
$script:RepoRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
$script:StateDirectoryName = '.demo-state'
$script:HttpClient = $null

$script:DemoRoles = @('ProductAdmin', 'ProductEditor', 'Partner.Read', 'ReadOnly')

# ------------------------------------------------------------------------------------
# Console output. Wide, plain, and readable from the back of a room.
# ------------------------------------------------------------------------------------

function Write-DemoBanner {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Title,
        [string]$Subtitle
    )

    $line = '=' * 74
    Write-Host ''
    Write-Host $line -ForegroundColor Cyan
    Write-Host ('  ' + $Title.ToUpperInvariant()) -ForegroundColor Cyan
    if ($Subtitle) { Write-Host ('  ' + $Subtitle) -ForegroundColor Gray }
    Write-Host $line -ForegroundColor Cyan
    Write-Host ''
}

function Write-DemoSection {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Text)

    Write-Host ''
    Write-Host ('-- ' + $Text.ToUpperInvariant() + ' ' + ('-' * [Math]::Max(3, 70 - $Text.Length))) -ForegroundColor Cyan
}

function Write-DemoStep {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][int]$Number,
        [Parameter(Mandatory)][int]$Total,
        [Parameter(Mandatory)][string]$Text
    )

    Write-Host ''
    Write-Host ("STEP {0} OF {1}   {2}" -f $Number, $Total, $Text) -ForegroundColor White
}

function Write-DemoItem {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Label,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Value
    )

    Write-Host ("   {0,-26} {1}" -f $Label, $Value)
}

function Write-DemoInfo {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Text)
    Write-Host ("   {0}" -f $Text) -ForegroundColor Gray
}

function Write-DemoOk {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Text)
    Write-Host ("   PASS   {0}" -f $Text) -ForegroundColor Green
}

function Write-DemoWarn {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Text)
    Write-Host ("   WARN   {0}" -f $Text) -ForegroundColor Yellow
}

function Write-DemoFail {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Text)
    Write-Host ("   FAIL   {0}" -f $Text) -ForegroundColor Red
}

function Write-DemoCommand {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Text)
    Write-Host ("   > {0}" -f $Text) -ForegroundColor DarkGray
}

function Stop-DemoWithError {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Message,
        [string]$Guidance
    )

    Write-Host ''
    Write-Host ('=' * 74) -ForegroundColor Red
    Write-Host '  DEMO SCRIPT STOPPED' -ForegroundColor Red
    Write-Host ('=' * 74) -ForegroundColor Red
    Write-Host ("  {0}" -f $Message) -ForegroundColor Red
    if ($Guidance) {
        Write-Host ''
        Write-Host ("  Next step: {0}" -f $Guidance) -ForegroundColor Yellow
    }
    Write-Host ''
    throw $Message
}

# ------------------------------------------------------------------------------------
# Paths and local state
# ------------------------------------------------------------------------------------

function Get-DemoRoot {
    [CmdletBinding()]
    param()
    return $script:RepoRoot
}

function Get-DemoStateDirectory {
    [CmdletBinding()]
    param([switch]$Create)

    $path = Join-Path -Path $script:RepoRoot -ChildPath $script:StateDirectoryName
    if ($Create -and -not (Test-Path -LiteralPath $path)) {
        New-Item -ItemType Directory -Path $path -Force | Out-Null
    }
    return $path
}

function Get-DemoStatePath {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Name, [switch]$Create)

    $directory = Get-DemoStateDirectory -Create:$Create
    return (Join-Path -Path $directory -ChildPath ("{0}.json" -f $Name))
}

function Save-DemoState {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)]$Data
    )

    $path = Get-DemoStatePath -Name $Name -Create
    $Data | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $path -Encoding UTF8
    Write-DemoInfo ("state written: {0}" -f $path)
    return $path
}

function Read-DemoState {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Name)

    $path = Get-DemoStatePath -Name $Name
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    return (Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json)
}

function Remove-DemoStateItem {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Name)

    $path = Get-DemoStatePath -Name $Name
    if (Test-Path -LiteralPath $path) {
        Remove-Item -LiteralPath $path -Force
        Write-DemoInfo ("state removed: {0}" -f $path)
    }
}

function Get-DemoConfig {
    [CmdletBinding()]
    param([string]$Path)

    $scriptsRoot = Split-Path -Path $script:ModuleRoot -Parent
    $candidates = New-Object System.Collections.Generic.List[string]
    if ($Path) { $candidates.Add($Path) }
    $candidates.Add((Join-Path -Path $scriptsRoot -ChildPath 'demo-config.local.json'))
    $candidates.Add((Join-Path -Path $scriptsRoot -ChildPath 'demo-config.example.json'))

    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate) {
            $config = Get-Content -LiteralPath $candidate -Raw -Encoding UTF8 | ConvertFrom-Json
            Add-Member -InputObject $config -NotePropertyName 'configPath' -NotePropertyValue $candidate -Force
            return $config
        }
    }

    Stop-DemoWithError -Message 'No demo configuration file was found.' `
        -Guidance 'Copy scripts\demo-config.example.json to scripts\demo-config.local.json and edit the values.'
}

# ------------------------------------------------------------------------------------
# Tooling checks
# ------------------------------------------------------------------------------------

function Test-DemoTool {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Name)

    return [bool](Get-Command -Name $Name -ErrorAction SilentlyContinue)
}

function Assert-DemoTool {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$InstallGuidance
    )

    if (-not (Test-DemoTool -Name $Name)) {
        Stop-DemoWithError -Message ("Required tool '{0}' was not found on PATH." -f $Name) -Guidance $InstallGuidance
    }
}

# ------------------------------------------------------------------------------------
# Azure CLI wrapper
# ------------------------------------------------------------------------------------

function Invoke-AzCommand {
    <#
    .SYNOPSIS
        Runs an Azure CLI command and returns parsed JSON.

    .DESCRIPTION
        Prints the command before running it so the audience can follow along, fails loudly
        with the CLI error text, and never hides a non zero exit code unless the caller asks
        for it with -AllowFailure.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string[]]$Arguments,
        [switch]$AllowFailure,
        [switch]$Raw,
        [switch]$Quiet
    )

    if (-not $Quiet) { Write-DemoCommand ('az ' + ($Arguments -join ' ')) }

    $output = & az @Arguments 2>&1
    $exitCode = $LASTEXITCODE
    $text = ($output | ForEach-Object { [string]$_ }) -join [Environment]::NewLine

    if ($exitCode -ne 0) {
        if ($AllowFailure) {
            return [pscustomobject]@{ Ok = $false; ExitCode = $exitCode; Output = $text; Value = $null }
        }
        Stop-DemoWithError -Message ("Azure CLI command failed with exit code {0}: az {1}" -f $exitCode, ($Arguments -join ' ')) `
            -Guidance ("Azure CLI reported: " + $text)
    }

    $value = $null
    if (-not $Raw -and $text.Trim()) {
        $trimmed = $text.Trim()
        if ($trimmed.StartsWith('{') -or $trimmed.StartsWith('[') -or $trimmed.StartsWith('"')) {
            try {
                $value = $trimmed | ConvertFrom-Json
            }
            catch [System.ArgumentException] {
                $value = $null
            }
        }
    }

    return [pscustomobject]@{ Ok = $true; ExitCode = 0; Output = $text; Value = $value }
}

function Get-AzAccountContext {
    [CmdletBinding()]
    param([string]$SubscriptionId)

    $arguments = @('account', 'show', '-o', 'json')
    if ($SubscriptionId) { $arguments = @('account', 'show', '--subscription', $SubscriptionId, '-o', 'json') }

    $result = Invoke-AzCommand -Arguments $arguments -AllowFailure -Quiet
    if (-not $result.Ok) {
        Stop-DemoWithError -Message 'No signed in Azure CLI context was found.' `
            -Guidance 'Run: az login --tenant <tenant-id>'
    }
    return $result.Value
}

# ------------------------------------------------------------------------------------
# HTTP helper
# ------------------------------------------------------------------------------------

function Get-DemoHttpClient {
    [CmdletBinding()]
    param([int]$TimeoutSeconds = 60)

    if ($null -eq $script:HttpClient) {
        $handler = New-Object System.Net.Http.HttpClientHandler
        $handler.AllowAutoRedirect = $false
        $script:HttpClient = New-Object System.Net.Http.HttpClient($handler)
        $script:HttpClient.Timeout = [TimeSpan]::FromSeconds($TimeoutSeconds)
    }
    return $script:HttpClient
}

function Invoke-DemoRequest {
    <#
    .SYNOPSIS
        Sends an HTTP request and returns the status code without throwing on 4xx or 5xx.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Uri,
        [ValidateSet('GET', 'POST', 'PUT', 'DELETE')][string]$Method = 'GET',
        [string]$Token,
        [string]$SubscriptionKey,
        [string]$Body,
        [hashtable]$Headers,
        [string]$ContentType = 'application/json'
    )

    $client = Get-DemoHttpClient
    $request = New-Object System.Net.Http.HttpRequestMessage([System.Net.Http.HttpMethod]::new($Method), $Uri)

    if ($Token) { $request.Headers.TryAddWithoutValidation('Authorization', "Bearer $Token") | Out-Null }
    if ($SubscriptionKey) { $request.Headers.TryAddWithoutValidation('Ocp-Apim-Subscription-Key', $SubscriptionKey) | Out-Null }
    if ($Headers) {
        foreach ($key in $Headers.Keys) {
            $request.Headers.TryAddWithoutValidation([string]$key, [string]$Headers[$key]) | Out-Null
        }
    }
    if ($Body) {
        $request.Content = New-Object System.Net.Http.StringContent($Body, [System.Text.Encoding]::UTF8, $ContentType)
    }

    $response = $null
    try {
        $response = $client.SendAsync($request).GetAwaiter().GetResult()
    }
    catch [System.Net.Http.HttpRequestException] {
        return [pscustomobject]@{
            StatusCode = 0
            Success    = $false
            Content    = $_.Exception.Message
            Json       = $null
            Headers    = @{}
            Error      = $_.Exception.Message
        }
    }
    catch [System.Threading.Tasks.TaskCanceledException] {
        return [pscustomobject]@{
            StatusCode = 0
            Success    = $false
            Content    = 'The request timed out.'
            Json       = $null
            Headers    = @{}
            Error      = 'timeout'
        }
    }

    $content = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult()

    $headerMap = @{}
    foreach ($header in $response.Headers) { $headerMap[$header.Key] = ($header.Value -join ', ') }
    foreach ($header in $response.Content.Headers) { $headerMap[$header.Key] = ($header.Value -join ', ') }

    $json = $null
    if ($content -and ($content.TrimStart().StartsWith('{') -or $content.TrimStart().StartsWith('['))) {
        try {
            $json = $content | ConvertFrom-Json
        }
        catch [System.ArgumentException] {
            $json = $null
        }
    }

    return [pscustomobject]@{
        StatusCode = [int]$response.StatusCode
        Success    = $response.IsSuccessStatusCode
        Content    = $content
        Json       = $json
        Headers    = $headerMap
        Error      = $null
    }
}

# ------------------------------------------------------------------------------------
# Synthetic tokens for the local fallback server
# ------------------------------------------------------------------------------------

function ConvertTo-Base64Url {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Text)

    $bytes = [System.Text.Encoding]::UTF8.GetBytes($Text)
    return [System.Convert]::ToBase64String($bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')
}

function New-SyntheticDemoToken {
    <#
    .SYNOPSIS
        Creates a clearly marked synthetic bearer token for the local fallback server.

    .DESCRIPTION
        The token is shaped like a JWT so that the demonstration can show a bearer header,
        but the signature segment is a fixed literal and no signature is ever produced or
        validated. This token is meaningless outside the local fallback server.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('ProductAdmin', 'ProductEditor', 'Partner.Read', 'ReadOnly')][string]$Role,
        [ValidateRange(1, 1440)][int]$ValidMinutes = 60,
        [switch]$Expired
    )

    $issuedAt = [System.DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $expiry = if ($Expired) {
        [System.DateTimeOffset]::UtcNow.AddMinutes(-5).ToUnixTimeSeconds()
    }
    else {
        [System.DateTimeOffset]::UtcNow.AddMinutes($ValidMinutes).ToUnixTimeSeconds()
    }

    $header = ConvertTo-Base64Url -Text '{"alg":"none","typ":"JWT","kid":"synthetic-demo-key"}'
    $payloadObject = [ordered]@{
        iss            = 'https://fallback.localhost/apim-demo'
        aud            = 'api://apim-demo'
        sub            = ('demo-user-' + $Role.Replace('.', '-').ToLowerInvariant())
        name           = ('Demo Persona ' + $Role)
        roles          = @($Role)
        iat            = $issuedAt
        exp            = $expiry
        syntheticToken = $true
        disclaimer     = 'SYNTHETIC DEMONSTRATION TOKEN. Not signed. Accepted only by the local fallback server.'
    }
    $payload = ConvertTo-Base64Url -Text ($payloadObject | ConvertTo-Json -Compress -Depth 5)

    return ('{0}.{1}.synthetic-demo-signature-not-verified' -f $header, $payload)
}

function Get-DemoRoleList {
    [CmdletBinding()]
    param()
    return , $script:DemoRoles
}

# ------------------------------------------------------------------------------------
# Misc helpers
# ------------------------------------------------------------------------------------

function ConvertTo-SearchDateTime {
    <#
    .SYNOPSIS
        Normalizes a date only value to the Edm.DateTimeOffset form that Azure AI Search requires.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Value)

    if (-not $Value) { return $null }
    if ($Value -match '^[0-9]{4}-[0-9]{2}-[0-9]{2}$') { return ($Value + 'T00:00:00Z') }
    return $Value
}

function Test-DemoConfirmation {
    <#
    .SYNOPSIS
        Requires an exact typed confirmation phrase before a destructive action.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ExpectedPhrase,
        [string]$SuppliedPhrase,
        [switch]$NonInteractive
    )

    if ($SuppliedPhrase -ceq $ExpectedPhrase) { return $true }

    if ($NonInteractive) { return $false }

    Write-Host ''
    Write-Host ("  Type the phrase {0} to continue, or anything else to cancel." -f $ExpectedPhrase) -ForegroundColor Yellow
    $answer = Read-Host -Prompt '  Confirmation'
    return ($answer -ceq $ExpectedPhrase)
}

Export-ModuleMember -Function @(
    'Write-DemoBanner',
    'Write-DemoSection',
    'Write-DemoStep',
    'Write-DemoItem',
    'Write-DemoInfo',
    'Write-DemoOk',
    'Write-DemoWarn',
    'Write-DemoFail',
    'Write-DemoCommand',
    'Stop-DemoWithError',
    'Get-DemoRoot',
    'Get-DemoStateDirectory',
    'Get-DemoStatePath',
    'Save-DemoState',
    'Read-DemoState',
    'Remove-DemoStateItem',
    'Get-DemoConfig',
    'Test-DemoTool',
    'Assert-DemoTool',
    'Invoke-AzCommand',
    'Get-AzAccountContext',
    'Get-DemoHttpClient',
    'Invoke-DemoRequest',
    'ConvertTo-Base64Url',
    'New-SyntheticDemoToken',
    'Get-DemoRoleList',
    'ConvertTo-SearchDateTime',
    'Test-DemoConfirmation'
)
