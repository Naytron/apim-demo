#Requires -Version 5.1
<#
.SYNOPSIS
    Static checks for every PowerShell file in the demonstration package.

.DESCRIPTION
    Parses each script and module with the PowerShell language parser, then applies content
    rules that keep the package presentable and safe: no non ASCII characters, no unfinished
    work markers, no silently swallowed errors, no dynamic code execution, and no committed
    secrets.

.PARAMETER Path
    Root to scan. Defaults to the repository root.

.PARAMETER Scope
    Package scans only the folders that this package owns.
    All scans the whole repository, including folders owned by other scopes.

.EXAMPLE
    .\Test-ScriptSyntax.ps1

.NOTES
    Returns a result object and sets the exit code when run directly.
#>
[CmdletBinding()]
param(
    [string]$Path,
    [ValidateSet('Package', 'All')][string]$Scope = 'Package'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = if ($Path) { $Path } else { Split-Path -Path $PSScriptRoot -Parent }
$ownedFolders = @('apis', 'data', 'scripts', 'client', 'fallback', 'tests')

$results = New-Object System.Collections.Generic.List[object]

function Add-Result {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][ValidateSet('PASS', 'FAIL', 'WARN', 'SKIP')][string]$Status,
        [string]$Detail = ''
    )

    $results.Add([pscustomobject]@{ Name = $Name; Status = $Status; Detail = $Detail })

    $color = switch ($Status) {
        'PASS' { 'Green' }
        'WARN' { 'Yellow' }
        'SKIP' { 'DarkGray' }
        default { 'Red' }
    }
    Write-Host ("   {0,-6} {1}" -f $Status, $Name) -ForegroundColor $color
    if ($Detail -and $Status -ne 'PASS') { Write-Host ("          {0}" -f $Detail) -ForegroundColor Yellow }
}

function Get-ScanFiles {
    param([Parameter(Mandatory)][string[]]$Extensions)

    $files = New-Object System.Collections.Generic.List[object]
    $roots = if ($Scope -eq 'All') { @($repoRoot) } else { $ownedFolders | ForEach-Object { Join-Path -Path $repoRoot -ChildPath $_ } }

    foreach ($root in $roots) {
        if (-not (Test-Path -LiteralPath $root)) { continue }
        foreach ($file in (Get-ChildItem -LiteralPath $root -Recurse -File -ErrorAction SilentlyContinue)) {
            if ($file.FullName -match '\\\.git\\' -or $file.FullName -match '\\\.demo-state\\') { continue }
            if ($Extensions -contains $file.Extension.ToLowerInvariant()) { $files.Add($file) }
        }
    }
    return , $files
}

Write-Host ''
Write-Host '-- POWERSHELL AND CONTENT CHECKS ------------------------------------------' -ForegroundColor Cyan
Write-Host ("   root  {0}" -f $repoRoot)
Write-Host ("   scope {0}" -f $Scope)
Write-Host ''

# ------------------------------------------------------------------------------------
# Parse every script
# ------------------------------------------------------------------------------------

$scriptFiles = Get-ScanFiles -Extensions @('.ps1', '.psm1', '.psd1')

if ($scriptFiles.Count -eq 0) {
    Add-Result -Name 'PowerShell files found' -Status 'FAIL' -Detail 'No PowerShell files were found to check.'
}

foreach ($file in $scriptFiles) {
    $relative = $file.FullName.Substring($repoRoot.Length + 1)
    $parseErrors = $null
    $tokens = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$parseErrors)

    if ($parseErrors.Count -eq 0) {
        Add-Result -Name ("parse {0}" -f $relative) -Status 'PASS'
    }
    else {
        $first = $parseErrors[0]
        Add-Result -Name ("parse {0}" -f $relative) -Status 'FAIL' `
            -Detail ("line {0}: {1}" -f $first.Extent.StartLineNumber, $first.Message)
    }
}

# ------------------------------------------------------------------------------------
# Required script metadata
# ------------------------------------------------------------------------------------

foreach ($file in ($scriptFiles | Where-Object { $_.Extension -eq '.ps1' })) {
    $relative = $file.FullName.Substring($repoRoot.Length + 1)
    $content = Get-Content -LiteralPath $file.FullName -Raw -Encoding UTF8

    $missing = New-Object System.Collections.Generic.List[string]
    if ($content -notmatch '(?m)^\s*\.SYNOPSIS') { $missing.Add('comment based help synopsis') }
    if ($content -notmatch '\[CmdletBinding') { $missing.Add('CmdletBinding attribute') }
    if ($content -notmatch 'Set-StrictMode') { $missing.Add('Set-StrictMode') }

    if ($missing.Count -eq 0) {
        Add-Result -Name ("metadata {0}" -f $relative) -Status 'PASS'
    }
    else {
        Add-Result -Name ("metadata {0}" -f $relative) -Status 'FAIL' -Detail ('missing ' + ($missing -join ', '))
    }
}

# ------------------------------------------------------------------------------------
# Content rules across every text asset
# ------------------------------------------------------------------------------------

$textFiles = Get-ScanFiles -Extensions @('.ps1', '.psm1', '.psd1', '.json', '.md', '.http', '.example', '.xml', '.yaml', '.yml', '.gitignore')

# Detection patterns are assembled from fragments so that this file does not match itself.
$markerWords = @(('TO' + 'DO'), ('FIX' + 'ME'), ('T' + 'BD'), ('X' + 'XX'))
$markerPattern = '(?i)\b(' + ($markerWords -join '|') + ')\b'
$secretPattern = '(?i)(client' + '_secret\s*[=:]|pass' + 'word\s*[=:]\s*["'']?[a-z0-9]|admin-?' + 'key\s*[=:]\s*["'']?[a-z0-9]{10}|api[_-]?' + 'key\s*[=:]\s*["'']?[a-z0-9]{16})'
$tokenPattern = 'ey' + 'J[A-Za-z0-9_-]{20,}'

foreach ($file in $textFiles) {
    $relative = $file.FullName.Substring($repoRoot.Length + 1)
    $content = Get-Content -LiteralPath $file.FullName -Raw -Encoding UTF8
    if ($null -eq $content) { $content = '' }

    $problems = New-Object System.Collections.Generic.List[string]

    $nonAscii = [regex]::Matches($content, '[^\x09\x0A\x0D\x20-\x7E]')
    if ($nonAscii.Count -gt 0) {
        $sample = ($nonAscii | Select-Object -First 3 | ForEach-Object { 'U+{0:X4}' -f [int][char]$_.Value }) -join ', '
        $problems.Add(("{0} non ASCII characters, first: {1}" -f $nonAscii.Count, $sample))
    }

    if ($content -match $markerPattern) { $problems.Add('unfinished work marker') }
    if ($content -match $secretPattern) { $problems.Add('possible secret assignment') }

    if ($content -match $tokenPattern -and $relative -notlike 'tests\*') {
        $problems.Add('possible committed bearer token')
    }

    if ($problems.Count -eq 0) {
        Add-Result -Name ("content {0}" -f $relative) -Status 'PASS'
    }
    else {
        Add-Result -Name ("content {0}" -f $relative) -Status 'FAIL' -Detail ($problems -join '; ')
    }
}

# ------------------------------------------------------------------------------------
# Error handling and dynamic execution rules
# ------------------------------------------------------------------------------------

foreach ($file in $scriptFiles) {
    $relative = $file.FullName.Substring($repoRoot.Length + 1)
    $content = Get-Content -LiteralPath $file.FullName -Raw -Encoding UTF8

    $problems = New-Object System.Collections.Generic.List[string]

    # Patterns are assembled from fragments so that this file does not match itself.
    $dynamicPattern = ('Invoke' + '-Expression') + '|\bie' + 'x\s'
    $secretUsagePattern = ('credential' + ' reset') + '|--admin' + '-key|list' + 'AdminKeys'

    if ($content -match 'catch\s*\{\s*\}') { $problems.Add('empty catch block') }
    if ($content -match $dynamicPattern) { $problems.Add('dynamic code execution') }
    if ($content -match $secretUsagePattern) { $problems.Add('secret or admin key usage') }
    if ($content -match '(?m)^\s*Stop-Process\s+(?!-Id)') { $problems.Add('Stop-Process without an explicit process identifier') }

    if ($problems.Count -eq 0) {
        Add-Result -Name ("rules {0}" -f $relative) -Status 'PASS'
    }
    else {
        Add-Result -Name ("rules {0}" -f $relative) -Status 'FAIL' -Detail ($problems -join '; ')
    }
}

# ------------------------------------------------------------------------------------
# Summary
# ------------------------------------------------------------------------------------

$passed = @($results | Where-Object { $_.Status -eq 'PASS' }).Count
$failed = @($results | Where-Object { $_.Status -eq 'FAIL' }).Count
$warned = @($results | Where-Object { $_.Status -eq 'WARN' }).Count

Write-Host ''
Write-Host ("   checks {0}, passed {1}, failed {2}, warnings {3}" -f $results.Count, $passed, $failed, $warned)

$summary = [pscustomobject]@{
    Suite   = 'ScriptSyntax'
    Total   = $results.Count
    Passed  = $passed
    Failed  = $failed
    Warned  = $warned
    Results = $results
}

if ($MyInvocation.InvocationName -ne '.') {
    if ($failed -gt 0) { $global:LASTEXITCODE = 1 } else { $global:LASTEXITCODE = 0 }
}

return $summary
