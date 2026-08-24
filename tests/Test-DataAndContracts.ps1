#Requires -Version 5.1
<#
.SYNOPSIS
    Validates the synthetic data, the OpenAPI contracts, and every cross reference between them.

.DESCRIPTION
    Parses every JSON asset, checks the structure of the three OpenAPI contracts, resolves
    every internal reference, and confirms that the data files, the fallback server routes,
    and the REST Client collection all agree with the contracts.

    Assets that belong to another scope of the package, such as infra, policies, monitoring,
    architecture, and presenter, are reported by name as pending rather than ignored, so an
    incomplete package is visible instead of silent.

.PARAMETER Path
    Repository root. Defaults to the parent of the tests folder.

.EXAMPLE
    .\Test-DataAndContracts.ps1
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

function Read-JsonAsset {
    param([Parameter(Mandatory)][string]$FullPath)
    return (Get-Content -LiteralPath $FullPath -Raw -Encoding UTF8 | ConvertFrom-Json)
}

Write-Host ''
Write-Host '-- DATA AND CONTRACT CHECKS -----------------------------------------------' -ForegroundColor Cyan
Write-Host ("   root  {0}" -f $repoRoot)
Write-Host ''

# ------------------------------------------------------------------------------------
# JSON assets parse
# ------------------------------------------------------------------------------------

$jsonRoots = @('apis', 'data', 'fallback', 'scripts', 'client')
$jsonFiles = New-Object System.Collections.Generic.List[object]

foreach ($folder in $jsonRoots) {
    $full = Join-Path -Path $repoRoot -ChildPath $folder
    if (-not (Test-Path -LiteralPath $full)) { continue }
    foreach ($file in (Get-ChildItem -LiteralPath $full -Recurse -File -Filter '*.json' -ErrorAction SilentlyContinue)) {
        $jsonFiles.Add($file)
    }
}

foreach ($file in $jsonFiles) {
    $relative = $file.FullName.Substring($repoRoot.Length + 1)
    $parsed = $null
    try {
        $parsed = Read-JsonAsset -FullPath $file.FullName
    }
    catch [System.ArgumentException] {
        Add-Result -Name ("json {0}" -f $relative) -Status 'FAIL' -Detail $_.Exception.Message
        continue
    }

    if ($null -eq $parsed) {
        Add-Result -Name ("json {0}" -f $relative) -Status 'FAIL' -Detail 'The file parsed to nothing.'
    }
    else {
        Add-Result -Name ("json {0}" -f $relative) -Status 'PASS'
    }
}

# ------------------------------------------------------------------------------------
# Load the core assets
# ------------------------------------------------------------------------------------

$casesPath = Join-Path -Path $repoRoot -ChildPath 'data\products.json'
$documentsPath = Join-Path -Path $repoRoot -ChildPath 'data\documents.json'
$indexPath = Join-Path -Path $repoRoot -ChildPath 'data\search-index.json'

foreach ($required in @($casesPath, $documentsPath, $indexPath)) {
    if (-not (Test-Path -LiteralPath $required)) {
        Add-Result -Name ("required asset {0}" -f $required) -Status 'FAIL' -Detail 'The file is missing.'
    }
}

$productsDocument = Read-JsonAsset -FullPath $casesPath
$documentsDocument = Read-JsonAsset -FullPath $documentsPath
$searchIndex = Read-JsonAsset -FullPath $indexPath

$products = @($productsDocument.products)
$documents = @($documentsDocument.documents)
$roleModel = $productsDocument.metadata.roleModel

# ------------------------------------------------------------------------------------
# Data integrity
# ------------------------------------------------------------------------------------

$classificationLevels = @{}
foreach ($entry in $roleModel.classifications) { $classificationLevels[[string]$entry.classification] = [int]$entry.accessLevel }

$roleLevels = @{}
$partnerOnlyRoles = @{}
foreach ($entry in $roleModel.roles) {
    $roleLevels[[string]$entry.role] = [int]$entry.maxAccessLevel
    $partnerOnlyRoles[[string]$entry.role] = [bool]$entry.partnerSharedOnly
}

$knownRoles = @($roleLevels.Keys)
Add-Result -Name 'role model defines four roles' -Status $(if ($knownRoles.Count -eq 4) { 'PASS' } else { 'FAIL' }) `
    -Detail ("roles: " + ($knownRoles -join ', '))

$productIds = @($products | ForEach-Object { [string]$_.productId })
$documentIds = @($documents | ForEach-Object { [string]$_.documentId })

$duplicateCases = @($productIds | Group-Object | Where-Object { $_.Count -gt 1 })
Add-Result -Name 'product identifiers are unique' -Status $(if ($duplicateCases.Count -eq 0) { 'PASS' } else { 'FAIL' }) `
    -Detail (($duplicateCases | ForEach-Object { $_.Name }) -join ', ')

$duplicateDocuments = @($documentIds | Group-Object | Where-Object { $_.Count -gt 1 })
Add-Result -Name 'document identifiers are unique' -Status $(if ($duplicateDocuments.Count -eq 0) { 'PASS' } else { 'FAIL' }) `
    -Detail (($duplicateDocuments | ForEach-Object { $_.Name }) -join ', ')

$dataProblems = New-Object System.Collections.Generic.List[string]

foreach ($product in $products) {
    $productId = [string]$product.productId
    if ($productId -notmatch '^PROD-DEMO-[0-9]{4}$') { $dataProblems.Add("product $productId does not match the identifier pattern") }
    if (-not [bool]$product.syntheticData) { $dataProblems.Add("product $productId is not marked synthetic") }
    if ([string]$product.syntheticMarker -ne 'SYNTHETIC-DEMO-DATA') { $dataProblems.Add("product $productId has no synthetic marker") }

    $expectedLevel = $classificationLevels[[string]$product.classification]
    if ([int]$product.accessLevel -ne $expectedLevel) {
        $dataProblems.Add("product $productId access level $($product.accessLevel) does not match classification $($product.classification)")
    }

    foreach ($role in @($product.allowedRoles)) {
        if ($knownRoles -notcontains [string]$role) { $dataProblems.Add("product $productId references unknown role $role") }
    }

    foreach ($documentId in @($product.documentIds)) {
        if ($documentIds -notcontains [string]$documentId) { $dataProblems.Add("product $productId references missing document $documentId") }
    }
}

foreach ($document in $documents) {
    $documentId = [string]$document.documentId
    if ($documentId -notmatch '^DOC-DEMO-[0-9]{4}$') { $dataProblems.Add("document $documentId does not match the identifier pattern") }
    if (-not [bool]$document.syntheticData) { $dataProblems.Add("document $documentId is not marked synthetic") }
    if ([string]$document.syntheticMarker -ne 'SYNTHETIC-DEMO-DATA') { $dataProblems.Add("document $documentId has no synthetic marker") }
    if ($productIds -notcontains [string]$document.productId) { $dataProblems.Add("document $documentId references missing product $($document.productId)") }

    $expectedLevel = $classificationLevels[[string]$document.classification]
    if ([int]$document.accessLevel -ne $expectedLevel) {
        $dataProblems.Add("document $documentId access level does not match classification $($document.classification)")
    }

    foreach ($role in @($document.allowedRoles)) {
        if ($knownRoles -notcontains [string]$role) { $dataProblems.Add("document $documentId references unknown role $role") }
    }

    $parentProduct = $products | Where-Object { [string]$_.productId -eq [string]$document.productId } | Select-Object -First 1
    if ($null -ne $parentProduct -and (@($parentProduct.documentIds) -notcontains $documentId)) {
        $dataProblems.Add("document $documentId is not listed on product $($parentProduct.productId)")
    }
}

Add-Result -Name 'data integrity' -Status $(if ($dataProblems.Count -eq 0) { 'PASS' } else { 'FAIL' }) `
    -Detail (($dataProblems | Select-Object -First 5) -join '; ')

# ------------------------------------------------------------------------------------
# Role visibility counts
# ------------------------------------------------------------------------------------

function Test-Visible {
    param(
        [Parameter(Mandatory)][string]$Role,
        [Parameter(Mandatory)][int]$AccessLevel,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$AllowedRoles,
        [Parameter(Mandatory)][bool]$PartnerShared
    )

    if ($AccessLevel -gt $roleLevels[$Role]) { return $false }
    if ($partnerOnlyRoles[$Role] -and -not $PartnerShared) { return $false }
    if ($AllowedRoles -notcontains $Role) { return $false }
    return $true
}

$expectedProductCounts = @{ 'ProductAdmin' = 8; 'ProductEditor' = 7; 'Partner.Read' = 3; 'ReadOnly' = 2 }
$expectedDocumentCounts = @{ 'ProductAdmin' = 16; 'ProductEditor' = 15; 'Partner.Read' = 5; 'ReadOnly' = 3 }

foreach ($role in $knownRoles) {
    $visibleProducts = @($products | Where-Object {
            Test-Visible -Role $role -AccessLevel ([int]$_.accessLevel) -AllowedRoles ([string[]]@($_.allowedRoles)) -PartnerShared ([bool]$_.partnerShared)
        }).Count

    $visibleDocuments = 0
    foreach ($document in $documents) {
        $parent = $null
        foreach ($product in $products) {
            if ([string]$product.productId -eq [string]$document.productId) { $parent = $product; break }
        }
        $shared = $false
        if ($null -ne $parent) { $shared = [bool]$parent.partnerShared }

        if (Test-Visible -Role $role -AccessLevel ([int]$document.accessLevel) -AllowedRoles ([string[]]@($document.allowedRoles)) -PartnerShared $shared) {
            $visibleDocuments++
        }
    }

    $lifecycleStatus = if ($visibleProducts -eq $expectedProductCounts[$role]) { 'PASS' } else { 'FAIL' }
    Add-Result -Name ("visible products for {0}" -f $role) -Status $lifecycleStatus `
        -Detail ("expected {0}, calculated {1}" -f $expectedProductCounts[$role], $visibleProducts)

    $documentStatus = if ($visibleDocuments -eq $expectedDocumentCounts[$role]) { 'PASS' } else { 'FAIL' }
    Add-Result -Name ("visible documents for {0}" -f $role) -Status $documentStatus `
        -Detail ("expected {0}, calculated {1}" -f $expectedDocumentCounts[$role], $visibleDocuments)
}

$declaredCounts = $documentsDocument.metadata.expectedVisibleDocumentCounts
$declaredMismatch = New-Object System.Collections.Generic.List[string]
foreach ($role in $knownRoles) {
    if ([int]$declaredCounts.$role -ne $expectedDocumentCounts[$role]) {
        $declaredMismatch.Add("$role declares $($declaredCounts.$role)")
    }
}
Add-Result -Name 'declared document counts match the test expectations' `
    -Status $(if ($declaredMismatch.Count -eq 0) { 'PASS' } else { 'FAIL' }) -Detail ($declaredMismatch -join ', ')

# ------------------------------------------------------------------------------------
# Search index coverage
# ------------------------------------------------------------------------------------

$indexFields = @($searchIndex.fields | ForEach-Object { [string]$_.name })
$requiredIndexFields = @(
    'documentId', 'productId', 'productName', 'lifecycleStatus', 'title', 'excerpt', 'content',
    'documentType', 'source', 'owner', 'classification', 'accessLevel', 'allowedRoles',
    'partnerShared', 'publishedDate', 'ingestedDate', 'reviewDate', 'pageCount',
    'language', 'tags', 'syntheticData', 'syntheticMarker'
)

$missingFields = @($requiredIndexFields | Where-Object { $indexFields -notcontains $_ })
Add-Result -Name 'search index covers every seeded field' `
    -Status $(if ($missingFields.Count -eq 0) { 'PASS' } else { 'FAIL' }) -Detail ($missingFields -join ', ')

$keyFields = @($searchIndex.fields | Where-Object { $_.PSObject.Properties['key'] -and [bool]$_.key })
Add-Result -Name 'search index declares exactly one key field' `
    -Status $(if ($keyFields.Count -eq 1) { 'PASS' } else { 'FAIL' }) `
    -Detail (($keyFields | ForEach-Object { $_.name }) -join ', ')

$filterableRequired = @('accessLevel', 'allowedRoles', 'partnerShared', 'syntheticData', 'productId')
$notFilterable = New-Object System.Collections.Generic.List[string]
foreach ($fieldName in $filterableRequired) {
    $field = $null
    foreach ($candidate in $searchIndex.fields) {
        if ([string]$candidate.name -eq $fieldName) { $field = $candidate; break }
    }
    if ($null -eq $field -or -not [bool]$field.filterable) { $notFilterable.Add($fieldName) }
}
Add-Result -Name 'role filter fields are filterable' `
    -Status $(if ($notFilterable.Count -eq 0) { 'PASS' } else { 'FAIL' }) -Detail ($notFilterable -join ', ')

# ------------------------------------------------------------------------------------
# OpenAPI contracts
# ------------------------------------------------------------------------------------

$specFiles = @(
    @{ File = 'apis\products-api.openapi.json'; Operations = @('listProducts', 'getProductById', 'listProductDocuments', 'getProductsApiHealth') },
    @{ File = 'apis\document-search-api.openapi.json'; Operations = @('searchDocuments', 'getDocumentById', 'getDocumentSearchApiHealth') },
    @{ File = 'apis\ai-assistant-api.openapi.json'; Operations = @('createProductSummary', 'createGroundedResearch', 'createSafetyReview', 'getAssistantHealth') }
)

$expectedRoutes = New-Object System.Collections.Generic.List[object]

foreach ($spec in $specFiles) {
    $specPath = Join-Path -Path $repoRoot -ChildPath $spec.File
    if (-not (Test-Path -LiteralPath $specPath)) {
        Add-Result -Name ("contract {0}" -f $spec.File) -Status 'FAIL' -Detail 'The contract is missing.'
        continue
    }

    $document = Read-JsonAsset -FullPath $specPath
    $problems = New-Object System.Collections.Generic.List[string]

    if ([string]$document.openapi -notmatch '^3\.0\.[0-9]+$') { $problems.Add("openapi version is $($document.openapi)") }
    if (-not [string]$document.info.title) { $problems.Add('info.title is missing') }
    if (-not [string]$document.info.version) { $problems.Add('info.version is missing') }
    if (-not $document.info.PSObject.Properties['x-demo-synthetic-data']) { $problems.Add('the synthetic data extension is missing') }
    if ([string]$document.info.description -notmatch 'SYNTHETIC') { $problems.Add('the description carries no synthetic data disclaimer') }
    if (-not $document.info.PSObject.Properties['x-demo-api-versioning']) { $problems.Add('the version and revision extension is missing') }

    $securitySchemes = @()
    if ($document.components.PSObject.Properties['securitySchemes']) {
        $securitySchemes = @($document.components.securitySchemes.PSObject.Properties.Name)
    }
    foreach ($scheme in @('bearerAuth', 'apimSubscriptionKey')) {
        if ($securitySchemes -notcontains $scheme) { $problems.Add("security scheme $scheme is missing") }
    }

    $basePath = ''
    $serverUrl = [string]$document.servers[0].url
    if ($document.servers[0].PSObject.Properties['variables']) {
        foreach ($variable in $document.servers[0].variables.PSObject.Properties) {
            $serverUrl = $serverUrl.Replace('{' + $variable.Name + '}', [string]$variable.Value.default)
        }
    }
    if ($serverUrl -match '^https?://[^/]+(/.*)$') { $basePath = $Matches[1] }
    if (-not $basePath) { $problems.Add("the server URL $serverUrl has no base path") }

    $operationIds = New-Object System.Collections.Generic.List[string]

    foreach ($pathProperty in $document.paths.PSObject.Properties) {
        $pathKey = $pathProperty.Name
        foreach ($methodProperty in $pathProperty.Value.PSObject.Properties) {
            $method = $methodProperty.Name
            if (@('get', 'post', 'put', 'delete', 'patch') -notcontains $method) { continue }

            $operation = $methodProperty.Value
            $operationId = [string]$operation.operationId
            if (-not $operationId) { $problems.Add("$method $pathKey has no operationId") ; continue }
            $operationIds.Add($operationId)

            $responseCodes = @($operation.responses.PSObject.Properties.Name)
            if ($responseCodes -notcontains '200') { $problems.Add("$operationId has no 200 response") }

            $isAnonymous = $operation.PSObject.Properties['security'] -and @($operation.security).Count -eq 0
            if (-not $isAnonymous) {
                foreach ($code in @('400', '401', '403', '429')) {
                    if ($responseCodes -notcontains $code) { $problems.Add("$operationId has no $code response") }
                }
            }

            $expectedRoutes.Add([pscustomobject]@{
                    Method      = $method.ToUpperInvariant()
                    Path        = ($basePath + $pathKey)
                    OperationId = $operationId
                    Spec        = $spec.File
                    Anonymous   = [bool]$isAnonymous
                })
        }
    }

    foreach ($required in @($spec.Operations)) {
        if ($operationIds -notcontains $required) { $problems.Add("operation $required is missing") }
    }

    $duplicateOperations = @($operationIds | Group-Object | Where-Object { $_.Count -gt 1 })
    foreach ($duplicate in $duplicateOperations) { $problems.Add("operationId $($duplicate.Name) is declared more than once") }

    $rawSpec = Get-Content -LiteralPath $specPath -Raw -Encoding UTF8
    foreach ($reference in ([regex]::Matches($rawSpec, '"\$ref"\s*:\s*"(#[^"]+)"'))) {
        $pointer = $reference.Groups[1].Value
        $node = $document
        $resolved = $true
        foreach ($segment in ($pointer.TrimStart('#', '/') -split '/')) {
            if (-not $segment) { continue }
            $decoded = $segment.Replace('~1', '/').Replace('~0', '~')
            if ($null -eq $node -or -not $node.PSObject.Properties[$decoded]) { $resolved = $false; break }
            $node = $node.PSObject.Properties[$decoded].Value
        }
        if (-not $resolved) { $problems.Add("unresolved reference $pointer") }
    }

    $status = if ($problems.Count -eq 0) { 'PASS' } else { 'FAIL' }
    Add-Result -Name ("contract {0}" -f $spec.File) -Status $status -Detail (($problems | Select-Object -First 6) -join '; ')
}

# ------------------------------------------------------------------------------------
# Identifiers used in contract examples must exist in the data
# ------------------------------------------------------------------------------------

$exampleProblems = New-Object System.Collections.Generic.List[string]
foreach ($spec in $specFiles) {
    $specPath = Join-Path -Path $repoRoot -ChildPath $spec.File
    if (-not (Test-Path -LiteralPath $specPath)) { continue }
    $rawSpec = Get-Content -LiteralPath $specPath -Raw -Encoding UTF8

    foreach ($match in ([regex]::Matches($rawSpec, 'PROD-DEMO-[0-9]{4}'))) {
        $value = $match.Value
        if ($value -eq 'PROD-DEMO-9999') { continue }
        if ($productIds -notcontains $value) { $exampleProblems.Add("$($spec.File) references unknown product $value") }
    }
    foreach ($match in ([regex]::Matches($rawSpec, 'DOC-DEMO-[0-9]{4}'))) {
        $value = $match.Value
        if ($value -eq 'DOC-DEMO-9999') { continue }
        if ($documentIds -notcontains $value) { $exampleProblems.Add("$($spec.File) references unknown document $value") }
    }
}

Add-Result -Name 'contract examples use real synthetic identifiers' `
    -Status $(if ($exampleProblems.Count -eq 0) { 'PASS' } else { 'FAIL' }) `
    -Detail (($exampleProblems | Select-Object -First 5 | Sort-Object -Unique) -join '; ')

# ------------------------------------------------------------------------------------
# Fallback server implements every contract route
# ------------------------------------------------------------------------------------

$serverPath = Join-Path -Path $repoRoot -ChildPath 'fallback\server\Start-FallbackServer.ps1'
if (-not (Test-Path -LiteralPath $serverPath)) {
    Add-Result -Name 'fallback server present' -Status 'FAIL' -Detail 'fallback\server\Start-FallbackServer.ps1 is missing.'
}
else {
    $serverContent = Get-Content -LiteralPath $serverPath -Raw -Encoding UTF8
    $routeProblems = New-Object System.Collections.Generic.List[string]

    foreach ($route in $expectedRoutes) {
        if ($route.Path -match '\{') {
            $pattern = "'^" + ([regex]::Replace($route.Path, '\{[^}]+\}', '([^/]+)')) + "`$'"
            if ($serverContent -notmatch [regex]::Escape($pattern)) {
                $routeProblems.Add("no fallback route for $($route.Method) $($route.Path)")
            }
        }
        else {
            if ($serverContent -notmatch [regex]::Escape("'" + $route.Path + "'")) {
                $routeProblems.Add("no fallback route for $($route.Method) $($route.Path)")
            }
        }
    }

    Add-Result -Name 'fallback server implements every contract route' `
        -Status $(if ($routeProblems.Count -eq 0) { 'PASS' } else { 'FAIL' }) -Detail ($routeProblems -join '; ')
}

# ------------------------------------------------------------------------------------
# REST Client collection
# ------------------------------------------------------------------------------------

$httpPath = Join-Path -Path $repoRoot -ChildPath 'client\apim-demo.http'
$envExamplePath = Join-Path -Path $repoRoot -ChildPath 'client\demo.env.example'

if (-not (Test-Path -LiteralPath $httpPath)) {
    Add-Result -Name 'REST Client collection present' -Status 'FAIL' -Detail 'client\apim-demo.http is missing.'
}
else {
    $httpLines = Get-Content -LiteralPath $httpPath -Encoding UTF8
    $variables = @{}
    foreach ($line in $httpLines) {
        if ($line -match '^@([A-Za-z0-9_]+)\s*=\s*(.+)$') { $variables[$Matches[1]] = $Matches[2].Trim() }
    }

    function Expand-HttpVariable {
        param([Parameter(Mandatory)][string]$Text)

        $value = $Text
        for ($pass = 0; $pass -lt 5; $pass++) {
            foreach ($key in $variables.Keys) { $value = $value.Replace('{{' + $key + '}}', $variables[$key]) }
        }
        return $value
    }

    function Get-CollectionPath {
        param([Parameter(Mandatory)][string]$Url)

        $value = $Url
        if ($value -match '^\{\{\$dotenv[^}]+\}\}(.*)$') { $value = $Matches[1] }
        $value = ($value -split '\?')[0]
        return ($value -replace ';rev=[0-9]+', '')
    }

    function Get-RoutePattern {
        param([Parameter(Mandatory)][string]$RoutePath)

        # [regex]::Escape escapes the opening brace but not the closing brace.
        return '^' + ([regex]::Escape($RoutePath) -replace '\\\{[^}]*\}', '[^/]+') + '$'
    }

    $requestUrls = New-Object System.Collections.Generic.List[string]
    foreach ($line in $httpLines) {
        if ($line -match '^(GET|POST|PUT|DELETE)\s+(\S+)') {
            $requestUrls.Add(($Matches[1] + ' ' + (Expand-HttpVariable -Text $Matches[2])))
        }
    }

    Add-Result -Name 'REST Client collection contains requests' `
        -Status $(if ($requestUrls.Count -ge 30) { 'PASS' } else { 'FAIL' }) `
        -Detail ("{0} requests found" -f $requestUrls.Count)

    $controlRoutes = @('/health', '/control/reset', '/control/shutdown')
    $unknownRequests = New-Object System.Collections.Generic.List[string]

    foreach ($request in $requestUrls) {
        $parts = $request -split ' ', 2
        $method = $parts[0]
        $urlPath = Get-CollectionPath -Url $parts[1]

        $matched = $false
        foreach ($control in $controlRoutes) {
            if ($urlPath -eq $control) { $matched = $true; break }
        }
        if (-not $matched) {
            foreach ($route in $expectedRoutes) {
                if ($route.Method -ne $method) { continue }
                if ($urlPath -match (Get-RoutePattern -RoutePath $route.Path)) { $matched = $true; break }
            }
        }
        if (-not $matched) { $unknownRequests.Add($request) }
    }

    Add-Result -Name 'every collection request maps to a contract route' `
        -Status $(if ($unknownRequests.Count -eq 0) { 'PASS' } else { 'FAIL' }) `
        -Detail (($unknownRequests | Select-Object -First 5) -join '; ')

    $coveredOperations = New-Object System.Collections.Generic.List[string]
    foreach ($route in $expectedRoutes) {
        foreach ($request in $requestUrls) {
            $parts = $request -split ' ', 2
            if ($parts[0] -ne $route.Method) { continue }
            $urlPath = Get-CollectionPath -Url $parts[1]
            if ($urlPath -match (Get-RoutePattern -RoutePath $route.Path)) { $coveredOperations.Add($route.OperationId); break }
        }
    }

    $uncovered = @($expectedRoutes | Where-Object { $coveredOperations -notcontains $_.OperationId } | ForEach-Object { $_.OperationId } | Sort-Object -Unique)
    Add-Result -Name 'every contract operation appears in the collection' `
        -Status $(if ($uncovered.Count -eq 0) { 'PASS' } else { 'FAIL' }) -Detail ($uncovered -join ', ')

    $rawHttp = Get-Content -LiteralPath $httpPath -Raw -Encoding UTF8
    $dotenvNames = @([regex]::Matches($rawHttp, '\$dotenv\s+([A-Z0-9_]+)') | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)

    if (Test-Path -LiteralPath $envExamplePath) {
        $envExample = Get-Content -LiteralPath $envExamplePath -Raw -Encoding UTF8
        $missingEnv = @($dotenvNames | Where-Object { $envExample -notmatch ('(?m)^' + [regex]::Escape($_) + '=') })
        Add-Result -Name 'environment template declares every collection variable' `
            -Status $(if ($missingEnv.Count -eq 0) { 'PASS' } else { 'FAIL' }) -Detail ($missingEnv -join ', ')
    }
    else {
        Add-Result -Name 'environment template present' -Status 'FAIL' -Detail 'client\demo.env.example is missing.'
    }

    $literalSecret = ($rawHttp -match 'ey' + 'J[A-Za-z0-9_-]{20,}')
    Add-Result -Name 'collection contains no literal token' -Status $(if ($literalSecret) { 'FAIL' } else { 'PASS' }) `
        -Detail $(if ($literalSecret) { 'A literal bearer token was found in the collection.' } else { '' })

    $envFile = Join-Path -Path $repoRoot -ChildPath 'client\.env'
    $ignoreFile = Join-Path -Path $repoRoot -ChildPath 'client\.gitignore'
    if (Test-Path -LiteralPath $envFile) {
        $ignored = (Test-Path -LiteralPath $ignoreFile) -and ((Get-Content -LiteralPath $ignoreFile -Raw -Encoding UTF8) -match '(?m)^\.env\s*$')
        Add-Result -Name 'generated client environment is ignored by git' -Status $(if ($ignored) { 'PASS' } else { 'FAIL' }) `
            -Detail $(if ($ignored) { '' } else { 'client\.env exists but client\.gitignore does not ignore it.' })
    }
}

# ------------------------------------------------------------------------------------
# Cross scope readiness
# ------------------------------------------------------------------------------------

Write-Host ''
Write-Host '-- CROSS SCOPE READINESS ---------------------------------------------------' -ForegroundColor Cyan

$crossScope = @(
    @{ Name = 'infrastructure templates'; Path = 'infra'; Pattern = '*.bicep' },
    @{ Name = 'API Management policies'; Path = 'policies'; Pattern = '*.xml' },
    @{ Name = 'monitoring queries'; Path = 'monitoring'; Pattern = '*' },
    @{ Name = 'architecture material'; Path = 'architecture'; Pattern = '*' },
    @{ Name = 'presenter material'; Path = 'presenter'; Pattern = '*' },
    @{ Name = 'root readme'; Path = 'README.md'; Pattern = '' }
)

foreach ($item in $crossScope) {
    $full = Join-Path -Path $repoRoot -ChildPath $item.Path
    if (-not (Test-Path -LiteralPath $full)) {
        Add-Result -Name ("{0} ({1})" -f $item.Name, $item.Path) -Status 'PENDING' -Detail 'Not present yet. Owned by another scope of this package.'
        continue
    }

    if ($item.Pattern) {
        $found = @(Get-ChildItem -LiteralPath $full -Recurse -File -Filter $item.Pattern -ErrorAction SilentlyContinue)
        if ($found.Count -eq 0) {
            Add-Result -Name ("{0} ({1})" -f $item.Name, $item.Path) -Status 'PENDING' -Detail 'The folder exists but is still empty.'
            continue
        }
        Add-Result -Name ("{0} ({1})" -f $item.Name, $item.Path) -Status 'PASS' -Detail ("{0} files" -f $found.Count)
    }
    else {
        Add-Result -Name ("{0} ({1})" -f $item.Name, $item.Path) -Status 'PASS'
    }
}

$policyRoot = Join-Path -Path $repoRoot -ChildPath 'policies'
if (Test-Path -LiteralPath $policyRoot) {
    foreach ($policyFile in (Get-ChildItem -LiteralPath $policyRoot -Recurse -File -Filter '*.xml' -ErrorAction SilentlyContinue)) {
        $relative = $policyFile.FullName.Substring($repoRoot.Length + 1)
        try {
            [xml](Get-Content -LiteralPath $policyFile.FullName -Raw -Encoding UTF8) | Out-Null
            Add-Result -Name ("xml {0}" -f $relative) -Status 'PASS'
        }
        catch [System.Management.Automation.RuntimeException] {
            Add-Result -Name ("xml {0}" -f $relative) -Status 'WARN' -Detail ('The file is not well formed XML yet: ' + $_.Exception.Message)
        }
    }
}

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
    Suite   = 'DataAndContracts'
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
