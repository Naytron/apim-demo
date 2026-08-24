#Requires -Version 5.1
<#
.SYNOPSIS
    Starts, stops, or reports the local deterministic fallback server.

.DESCRIPTION
    The fallback server serves the same paths and status codes as the live gateway using the
    synthetic data in data\ and the canned templates in fallback\responses\. It needs no
    Azure connection, no external package, and no administrator rights.

    Process identity is recorded in .demo-state\fallback.json. The stop path verifies the
    recorded process identifier and start time before it stops anything, so a recycled
    process identifier can never be stopped by mistake.

.PARAMETER Port
    Listener port. Defaults to fallback.port in the configuration file.

.PARAMETER Stop
    Stop the recorded fallback server.

.PARAMETER Status
    Report whether the fallback server is running.

.PARAMETER Restart
    Stop the recorded server and start a new one.

.PARAMETER Foreground
    Run the server in this console instead of starting a background process.

.PARAMETER SkipClientConfig
    Do not refresh client\.env for the REST Client collection.

.EXAMPLE
    .\Start-Fallback.ps1

.EXAMPLE
    .\Start-Fallback.ps1 -Status

.EXAMPLE
    .\Start-Fallback.ps1 -Stop
#>
[CmdletBinding()]
param(
    [ValidateRange(1024, 65535)]
    [int]$Port,

    [switch]$Stop,
    [switch]$Status,
    [switch]$Restart,
    [switch]$Foreground,
    [switch]$SkipClientConfig,

    [ValidateRange(5, 120)]
    [int]$TimeoutSeconds = 30
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path -Path $PSScriptRoot -ChildPath 'lib\ApimDemo.Common.psm1') -Force

$root = Get-DemoRoot
$serverScript = Join-Path -Path $root -ChildPath 'fallback\server\Start-FallbackServer.ps1'
$statePath = Get-DemoStatePath -Name 'fallback'

if (-not (Test-Path -LiteralPath $serverScript)) {
    Stop-DemoWithError -Message ("The fallback server script was not found at {0}." -f $serverScript) `
        -Guidance 'Restore the fallback folder before running this script.'
}

if (-not $Port) {
    $config = Get-DemoConfig
    $Port = [int]$config.fallback.port
}

$baseUrl = "http://localhost:$Port"

function Get-RecordedProcess {
    param([Parameter(Mandatory)][AllowNull()]$State)

    if ($null -eq $State) { return $null }

    $process = Get-Process -Id ([int]$State.processId) -ErrorAction SilentlyContinue
    if ($null -eq $process) { return $null }

    if ($State.PSObject.Properties['processName'] -and [string]$State.processName) {
        if ($process.ProcessName -ne [string]$State.processName) {
            Write-DemoWarn ("Process {0} is now {1}, not the recorded {2}, so it was not matched." -f `
                    $State.processId, $process.ProcessName, $State.processName)
            return $null
        }
    }

    # Ticks are compared rather than formatted dates, because a JSON round trip can change
    # the kind and the precision of a date value.
    if ($State.PSObject.Properties['processStartTimeUtcTicks']) {
        $recordedTicks = [int64]$State.processStartTimeUtcTicks
        $actualTicks = $process.StartTime.ToUniversalTime().Ticks
        $deltaSeconds = [Math]::Abs(($actualTicks - $recordedTicks) / 10000000.0)
        if ($deltaSeconds -gt 5) {
            Write-DemoWarn ("Process {0} exists but started {1} seconds away from the recorded start time, so it is not the recorded fallback server." -f `
                    $State.processId, [int]$deltaSeconds)
            return $null
        }
    }
    else {
        Write-DemoWarn 'The state file records no process start time, so the match used the process name and identifier only.'
    }

    return $process
}

function Test-FallbackHealth {
    param([Parameter(Mandatory)][string]$Url)

    $response = Invoke-DemoRequest -Method GET -Uri ("{0}/health" -f $Url)
    return [pscustomobject]@{
        Ok       = ($response.StatusCode -eq 200)
        Status   = $response.StatusCode
        Payload  = $response.Json
    }
}

# ------------------------------------------------------------------------------------
# Status
# ------------------------------------------------------------------------------------

if ($Status) {
    Write-DemoBanner -Title 'APIM Demo fallback server status'

    $state = Read-DemoState -Name 'fallback'
    if ($null -eq $state) {
        Write-DemoWarn 'No fallback state file is present. The server is not running.'
        Write-DemoInfo 'Start it with: .\Start-Fallback.ps1'
        return
    }

    Write-DemoItem -Label 'Recorded process id' -Value ([string]$state.processId)
    Write-DemoItem -Label 'Recorded base URL' -Value ([string]$state.baseUrl)

    $process = Get-RecordedProcess -State $state
    if ($null -eq $process) {
        Write-DemoFail 'The recorded process is not running. The state file is stale.'
        Write-DemoInfo 'Clear it with: .\Start-Fallback.ps1 -Stop'
        return
    }

    $health = Test-FallbackHealth -Url ([string]$state.baseUrl)
    if ($health.Ok) {
        Write-DemoOk ("Healthy. Uptime {0} seconds, {1} products, {2} documents." -f `
                $health.Payload.uptimeSeconds, $health.Payload.dataLoaded.products, $health.Payload.dataLoaded.documents)
    }
    else {
        Write-DemoFail ("The process is running but the health probe returned {0}." -f $health.Status)
    }
    return
}

# ------------------------------------------------------------------------------------
# Stop
# ------------------------------------------------------------------------------------

function Stop-FallbackServer {
    Write-DemoSection -Text 'Stopping the fallback server'

    $state = Read-DemoState -Name 'fallback'
    if ($null -eq $state) {
        Write-DemoWarn 'No fallback state file is present, so nothing was stopped.'
        return $false
    }

    $process = Get-RecordedProcess -State $state
    if ($null -eq $process) {
        Write-DemoWarn 'The recorded process is not running. Removing the stale state file.'
        Remove-DemoStateItem -Name 'fallback'
        return $false
    }

    $processId = [int]$state.processId
    Write-DemoItem -Label 'Process id' -Value "$processId"

    $shutdown = Invoke-DemoRequest -Method POST -Uri ("{0}/control/shutdown" -f [string]$state.baseUrl) -Body '{}'
    if ($shutdown.StatusCode -eq 200) {
        Write-DemoInfo 'Graceful shutdown requested.'
    }
    else {
        Write-DemoWarn ("The graceful shutdown endpoint returned {0}." -f $shutdown.StatusCode)
    }

    $deadline = (Get-Date).AddSeconds(10)
    while ((Get-Date) -lt $deadline) {
        if ($null -eq (Get-Process -Id $processId -ErrorAction SilentlyContinue)) { break }
        Start-Sleep -Milliseconds 400
    }

    if ($null -ne (Get-Process -Id $processId -ErrorAction SilentlyContinue)) {
        Write-DemoWarn 'The process did not exit gracefully. Stopping the recorded process identifier.'
        Stop-Process -Id $processId -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 1
    }

    if ($null -eq (Get-Process -Id $processId -ErrorAction SilentlyContinue)) {
        Write-DemoOk ("Fallback server {0} stopped." -f $processId)
        Remove-DemoStateItem -Name 'fallback'
        return $true
    }

    Stop-DemoWithError -Message ("Process {0} is still running." -f $processId) `
        -Guidance 'Stop it manually and then remove .demo-state\fallback.json.'
}

if ($Stop) {
    Write-DemoBanner -Title 'APIM Demo fallback server'
    Stop-FallbackServer | Out-Null
    return
}

if ($Restart) {
    Write-DemoBanner -Title 'APIM Demo fallback server restart'
    Stop-FallbackServer | Out-Null
}

# ------------------------------------------------------------------------------------
# Start
# ------------------------------------------------------------------------------------

Write-DemoBanner -Title 'APIM Demo fallback server' -Subtitle 'Deterministic local responses. Synthetic data only.'

$existingState = Read-DemoState -Name 'fallback'
if ($null -ne $existingState) {
    $existingProcess = Get-RecordedProcess -State $existingState
    if ($null -ne $existingProcess) {
        $health = Test-FallbackHealth -Url ([string]$existingState.baseUrl)
        if ($health.Ok) {
            Write-DemoOk ("The fallback server is already running on {0} as process {1}." -f $existingState.baseUrl, $existingState.processId)
            Write-DemoInfo 'Use -Restart to replace it, or -Stop to stop it.'
            return
        }
    }
    Write-DemoWarn 'A stale fallback state file was found and will be replaced.'
    Remove-DemoStateItem -Name 'fallback'
}

if ($Foreground) {
    Write-DemoInfo 'Running in the foreground. Press Ctrl+C to stop.'
    & $serverScript -Port $Port
    return
}

$hostExecutable = if (Test-DemoTool -Name 'pwsh') { 'pwsh' } else { 'powershell' }
$stateDirectory = Get-DemoStateDirectory -Create
$outputLog = Join-Path -Path $stateDirectory -ChildPath 'fallback.log'
$errorLog = Join-Path -Path $stateDirectory -ChildPath 'fallback.error.log'

Write-DemoItem -Label 'Host' -Value $hostExecutable
Write-DemoItem -Label 'Port' -Value "$Port"
Write-DemoItem -Label 'Console log' -Value $outputLog

$arguments = @(
    '-NoProfile', '-NoLogo', '-ExecutionPolicy', 'Bypass',
    '-File', $serverScript,
    '-Port', "$Port"
)

$process = Start-Process -FilePath $hostExecutable -ArgumentList $arguments `
    -WindowStyle Hidden -PassThru -RedirectStandardOutput $outputLog -RedirectStandardError $errorLog

Write-DemoInfo ("Launched process {0}. Waiting for the health probe." -f $process.Id)

$deadline = (Get-Date).AddSeconds($TimeoutSeconds)
$ready = $false
while ((Get-Date) -lt $deadline) {
    Start-Sleep -Milliseconds 500

    if ($process.HasExited) {
        $logTail = ''
        if (Test-Path -LiteralPath $errorLog) { $logTail = (Get-Content -LiteralPath $errorLog -Raw -ErrorAction SilentlyContinue) }
        Stop-DemoWithError -Message ("The fallback server exited with code {0}." -f $process.ExitCode) `
            -Guidance ("Server output: " + $logTail)
    }

    $health = Test-FallbackHealth -Url $baseUrl
    if ($health.Ok) { $ready = $true; break }
}

if (-not $ready) {
    Stop-DemoWithError -Message ("The fallback server did not become healthy within {0} seconds." -f $TimeoutSeconds) `
        -Guidance ("Check {0} for the server console output." -f $outputLog)
}

Write-DemoOk ("Fallback server is healthy on {0}." -f $baseUrl)

if (-not $SkipClientConfig) {
    $setMode = Join-Path -Path $PSScriptRoot -ChildPath 'Set-DemoMode.ps1'
    if (Test-Path -LiteralPath $setMode) {
        & $setMode -Mode Fallback -Port $Port | Out-Null
        Write-DemoOk 'client\.env refreshed for fallback mode.'
    }
}

Write-DemoSection -Text 'Ready'
Write-DemoItem -Label 'Base URL' -Value $baseUrl
Write-DemoItem -Label 'Health' -Value "$baseUrl/health"
Write-DemoItem -Label 'Products API' -Value "$baseUrl/products/v1"
Write-DemoItem -Label 'Document Search API' -Value "$baseUrl/documents/v1"
Write-DemoItem -Label 'AI Assistant API' -Value "$baseUrl/assistant/v1"
Write-Host ''
Write-DemoInfo 'Open client\apim-demo.http and send the requests in order.'
Write-DemoInfo 'Stop with: .\Start-Fallback.ps1 -Stop'
Write-Host ''
