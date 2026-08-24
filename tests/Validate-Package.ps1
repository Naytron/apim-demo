#Requires -Version 5.1
<#
.SYNOPSIS
    Runs every local validation suite for the APIM Demo package.

.DESCRIPTION
    Runs three suites and prints one summary:

      1. Script and content checks. Parses every PowerShell file and applies the content
         rules for ASCII text, unfinished work markers, error handling, and secrets.
      2. Data and contract checks. Parses every JSON asset, validates the OpenAPI contracts,
         resolves references, and checks every cross reference between the data, the
         contracts, the fallback server, and the REST Client collection.
      3. Deployment and identity contract checks. Static analysis that catches subscription
         scope faults, template parameter drift, missing identity values, redundant API or
         policy imports, subscription key handling, and multi role persona faults.
      4. Fallback scenarios. Starts the fallback server on a dedicated test port, exercises
         the 200, 400, 401, 403, and 429 paths, and stops only the process it started.

    Assets owned by another scope of the package, such as infra, policies, monitoring,
    architecture, and presenter, are reported as pending rather than failing, so the package
    can be validated while it is still being assembled.

.PARAMETER SkipFallback
    Skip the fallback server suite. Use when the machine cannot open a loopback port.

.PARAMETER Port
    Port for the fallback test server. Default 7079.

.PARAMETER Scope
    Package limits the script and content scan to the folders that this package owns.
    All scans the whole repository.

.EXAMPLE
    .\Validate-Package.ps1

.EXAMPLE
    .\Validate-Package.ps1 -SkipFallback
#>
[CmdletBinding()]
param(
    [switch]$SkipFallback,
    [ValidateRange(1024, 65535)][int]$Port = 7079,
    [ValidateSet('Package', 'All')][string]$Scope = 'Package'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Path $PSScriptRoot -Parent
$startedAt = Get-Date

Write-Host ''
Write-Host ('=' * 74) -ForegroundColor Cyan
Write-Host '  APIM DEMO PACKAGE VALIDATION' -ForegroundColor Cyan
Write-Host '  Local only. No Azure call is made and no resource is changed.' -ForegroundColor Gray
Write-Host ('=' * 74) -ForegroundColor Cyan
Write-Host ("  repository  {0}" -f $repoRoot)
Write-Host ("  started     {0}" -f $startedAt.ToString('yyyy-MM-dd HH:mm:ss'))

$suites = New-Object System.Collections.Generic.List[object]

function Invoke-Suite {
    param(
        [Parameter(Mandatory)][string]$ScriptName,
        [hashtable]$Arguments = @{}
    )

    $scriptPath = Join-Path -Path $PSScriptRoot -ChildPath $ScriptName
    if (-not (Test-Path -LiteralPath $scriptPath)) {
        Write-Host ("   MISSING suite {0}" -f $ScriptName) -ForegroundColor Red
        return [pscustomobject]@{ Suite = $ScriptName; Total = 1; Passed = 0; Failed = 1; Warned = 0; Pending = 0; Results = @() }
    }

    $output = @(& $scriptPath @Arguments)
    $summary = $output | Where-Object { $null -ne $_ -and $_.PSObject.Properties['Suite'] } | Select-Object -Last 1

    if ($null -eq $summary) {
        Write-Host ("   suite {0} returned no summary" -f $ScriptName) -ForegroundColor Red
        return [pscustomobject]@{ Suite = $ScriptName; Total = 1; Passed = 0; Failed = 1; Warned = 0; Pending = 0; Results = @() }
    }

    return $summary
}

$suites.Add((Invoke-Suite -ScriptName 'Test-ScriptSyntax.ps1' -Arguments @{ Scope = $Scope }))
$suites.Add((Invoke-Suite -ScriptName 'Test-DataAndContracts.ps1'))
$suites.Add((Invoke-Suite -ScriptName 'Test-IntegrationContracts.ps1'))

if ($SkipFallback) {
    Write-Host ''
    Write-Host '-- FALLBACK SERVER SCENARIOS ----------------------------------------------' -ForegroundColor Cyan
    Write-Host '   SKIP   The fallback suite was skipped by request.' -ForegroundColor DarkGray
    $suites.Add([pscustomobject]@{ Suite = 'FallbackScenarios'; Total = 0; Passed = 0; Failed = 0; Warned = 0; Pending = 0; Results = @() })
}
else {
    $suites.Add((Invoke-Suite -ScriptName 'Test-FallbackScenarios.ps1' -Arguments @{ Port = $Port }))
}

# ------------------------------------------------------------------------------------
# Summary
# ------------------------------------------------------------------------------------

Write-Host ''
Write-Host ('=' * 74) -ForegroundColor Cyan
Write-Host '  VALIDATION SUMMARY' -ForegroundColor Cyan
Write-Host ('=' * 74) -ForegroundColor Cyan

$totalChecks = 0
$totalPassed = 0
$totalFailed = 0
$totalWarned = 0
$totalPending = 0

foreach ($suite in $suites) {
    $warned = 0
    if ($suite.PSObject.Properties['Warned']) { $warned = [int]$suite.Warned }
    $pending = 0
    if ($suite.PSObject.Properties['Pending']) { $pending = [int]$suite.Pending }

    $totalChecks += [int]$suite.Total
    $totalPassed += [int]$suite.Passed
    $totalFailed += [int]$suite.Failed
    $totalWarned += $warned
    $totalPending += $pending

    $color = if ([int]$suite.Failed -gt 0) { 'Red' } else { 'Green' }
    Write-Host ("  {0,-22} checks {1,4}   passed {2,4}   failed {3,3}   warnings {4,3}   pending {5,3}" -f `
            $suite.Suite, $suite.Total, $suite.Passed, $suite.Failed, $warned, $pending) -ForegroundColor $color
}

Write-Host ('-' * 74)
Write-Host ("  {0,-22} checks {1,4}   passed {2,4}   failed {3,3}   warnings {4,3}   pending {5,3}" -f `
        'TOTAL', $totalChecks, $totalPassed, $totalFailed, $totalWarned, $totalPending)

if ($totalFailed -gt 0) {
    Write-Host ''
    Write-Host '  FAILED CHECKS' -ForegroundColor Red
    foreach ($suite in $suites) {
        foreach ($result in @($suite.Results)) {
            if ($result.Status -eq 'FAIL') {
                Write-Host ("   {0}: {1}" -f $suite.Suite, $result.Name) -ForegroundColor Red
                if ($result.Detail) { Write-Host ("      {0}" -f $result.Detail) -ForegroundColor Yellow }
            }
        }
    }
}

if ($totalPending -gt 0) {
    Write-Host ''
    Write-Host '  PENDING ASSETS OWNED BY ANOTHER SCOPE' -ForegroundColor DarkCyan
    foreach ($suite in $suites) {
        foreach ($result in @($suite.Results)) {
            if ($result.Status -eq 'PENDING') {
                Write-Host ("   {0}" -f $result.Name) -ForegroundColor DarkCyan
            }
        }
    }
    Write-Host '   These are reported, not ignored. They do not fail this validation.' -ForegroundColor DarkCyan
}

$elapsed = [int]((Get-Date) - $startedAt).TotalSeconds
Write-Host ''
Write-Host ("  elapsed {0} seconds" -f $elapsed)

$stateDirectory = Join-Path -Path $repoRoot -ChildPath '.demo-state'
if (-not (Test-Path -LiteralPath $stateDirectory)) {
    New-Item -ItemType Directory -Path $stateDirectory -Force | Out-Null
}

$record = [ordered]@{
    generatedAtUtc = (Get-Date).ToUniversalTime().ToString('o')
    elapsedSeconds = $elapsed
    totalChecks    = $totalChecks
    passed         = $totalPassed
    failed         = $totalFailed
    warnings       = $totalWarned
    pending        = $totalPending
    suites         = $suites
}
$record | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path -Path $stateDirectory -ChildPath 'validation.json') -Encoding UTF8

Write-Host ''
if ($totalFailed -gt 0) {
    Write-Host '  RESULT: FAILED' -ForegroundColor Red
    Write-Host ''
    exit 1
}

Write-Host '  RESULT: PASSED' -ForegroundColor Green
Write-Host ''
exit 0
