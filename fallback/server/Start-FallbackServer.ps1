#Requires -Version 5.1
<#
.SYNOPSIS
    Deterministic local fallback server for the APIM Demo package.

.DESCRIPTION
    Serves the same paths, status codes, and payload shapes that the OpenAPI contracts in
    apis\ declare, using only the synthetic data in data\ and the canned templates in
    fallback\responses\. The server has no external package dependencies, binds only to
    the loopback host name, and does not require administrator rights.

    The server never calls Azure, never validates a real token signature, and never returns
    anything other than clearly marked synthetic content.

.PARAMETER Port
    TCP port for the loopback listener. Default 7071.

.PARAMETER DataPath
    Folder that contains products.json and documents.json. Defaults to the data folder
    in the repository root.

.PARAMETER ResponsePath
    Folder that contains the canned response templates. Defaults to fallback\responses.

.PARAMETER StateFile
    File that records the listener process identity for a clean stop. Defaults to
    .demo-state\fallback.json in the repository root.

.PARAMETER CallLimit
    Calls allowed per window for the Products API and the Document Search API. Default 10.

.PARAMETER AssistantCallLimit
    Calls allowed per window for the AI Assistant API. Default 5.

.PARAMETER TokenLimit
    Tokens allowed per window for the AI Assistant API. Default 8000.

.PARAMETER WindowSeconds
    Length of the rate limit window in seconds. Default 60.

.PARAMETER InternalSubscriptionKey
    Synthetic key that represents the internal staff product. That product includes
    the Products API, the Document Search API, and the AI Assistant API.

.PARAMETER PartnerSubscriptionKey
    Synthetic key that represents the external partner product. That product excludes
    the AI Assistant API, which mirrors infra\modules\apim-products.bicep.

    A key that matches neither value is refused with 401, in the same way that API Management
    refuses an unrecognized subscription key.

.PARAMETER Quiet
    Suppress the per request console line.

.EXAMPLE
    .\Start-FallbackServer.ps1 -Port 7071

.NOTES
    Start and stop this server with scripts\Start-Fallback.ps1 rather than by hand, so that
    the process identity is recorded and the stop path is exact.
#>
[CmdletBinding()]
param(
    [ValidateRange(1024, 65535)]
    [int]$Port = 7071,

    [string]$DataPath,

    [string]$ResponsePath,

    [string]$StateFile,

    [ValidateRange(1, 10000)]
    [int]$CallLimit = 10,

    [ValidateRange(1, 10000)]
    [int]$AssistantCallLimit = 5,

    [ValidateRange(1, 10000000)]
    [int]$TokenLimit = 8000,

    [ValidateRange(1, 3600)]
    [int]$WindowSeconds = 60,

    [string]$InternalSubscriptionKey = 'synthetic-demo-internal-key',

    [string]$PartnerSubscriptionKey = 'synthetic-demo-partner-key',

    [switch]$Quiet
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# ------------------------------------------------------------------------------------
# Constants and paths
# ------------------------------------------------------------------------------------

$script:ServerName = 'apim-demo-fallback'
$script:ServerVersion = '1.0.0'
$script:DefaultRevision = '1'
$script:Disclaimer = 'SYNTHETIC DEMONSTRATION DATA. All values are fictional.'
$script:SearchCacheTtlSeconds = 60

$serverRoot = $PSScriptRoot
$fallbackRoot = Split-Path -Path $serverRoot -Parent
$repoRoot = Split-Path -Path $fallbackRoot -Parent

if (-not $DataPath) { $DataPath = Join-Path -Path $repoRoot -ChildPath 'data' }
if (-not $ResponsePath) { $ResponsePath = Join-Path -Path $fallbackRoot -ChildPath 'responses' }
if (-not $StateFile) { $StateFile = Join-Path -Path $repoRoot -ChildPath '.demo-state\fallback.json' }

# ------------------------------------------------------------------------------------
# Load synthetic data and canned templates
# ------------------------------------------------------------------------------------

function Read-JsonFile {
    param([Parameter(Mandatory)][string]$Path)

    if (-not (Test-Path -LiteralPath $Path)) {
        throw "Required file not found: $Path"
    }
    return (Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json)
}

$productsDocument = Read-JsonFile -Path (Join-Path -Path $DataPath -ChildPath 'products.json')
$documentsDocument = Read-JsonFile -Path (Join-Path -Path $DataPath -ChildPath 'documents.json')
$errorCatalog = Read-JsonFile -Path (Join-Path -Path $ResponsePath -ChildPath 'error-catalog.json')
$summaryTemplate = (Read-JsonFile -Path (Join-Path -Path $ResponsePath -ChildPath 'assistant-summary.json')).template
$researchTemplate = (Read-JsonFile -Path (Join-Path -Path $ResponsePath -ChildPath 'assistant-research.json')).template
$safetyCatalog = Read-JsonFile -Path (Join-Path -Path $ResponsePath -ChildPath 'assistant-safety.json')

$script:Products = @($productsDocument.products)
$script:Documents = @($documentsDocument.documents)
$script:Errors = $errorCatalog.errors
$script:SummaryTemplate = $summaryTemplate
$script:ResearchTemplate = $researchTemplate
$script:SafetyCatalog = $safetyCatalog

$script:RoleMap = @{}
foreach ($role in $productsDocument.metadata.roleModel.roles) {
    $script:RoleMap[$role.role] = @{
        MaxAccessLevel    = [int]$role.maxAccessLevel
        PartnerSharedOnly = [bool]$role.partnerSharedOnly
    }
}

$script:ProductIndex = @{}
foreach ($product in $script:Products) { $script:ProductIndex[$product.productId] = $product }

$script:CallBuckets = @{}
$script:TokenBuckets = @{}
$script:ResponseCache = @{}
$script:StopRequested = $false
$script:StartedAtUtc = (Get-Date).ToUniversalTime()

$script:StopWords = @(
    'what', 'when', 'where', 'which', 'who', 'whom', 'whose', 'this', 'that', 'these',
    'those', 'with', 'from', 'have', 'has', 'had', 'does', 'do', 'did', 'say', 'says',
    'said', 'about', 'into', 'than', 'your', 'yours', 'our', 'ours', 'their', 'theirs',
    'please', 'tell', 'show', 'give', 'there', 'here', 'been', 'being', 'will', 'would',
    'could', 'should', 'and', 'the', 'for', 'are', 'was', 'were', 'they', 'them', 'then',
    'any', 'all', 'can', 'may', 'more', 'most', 'much', 'many', 'over', 'under'
)

# Search control properties that a caller may never supply. The authorization filter is composed
# by the gateway from validated token claims, so accepting any of these from a caller would let
# the caller widen its own result set. The list matches the reserved array in
# policies\document-search\search-documents.xml exactly, and is checked in both the query string
# and the request body.
$script:ReservedSearchControls = @(
    'filter', '$filter', 'select', '$select', 'searchFields', 'scoringProfile',
    'orderby', '$orderby', 'queryType', 'facets', 'minimumCoverage', 'sessionId',
    'scoringParameters'
)

# ------------------------------------------------------------------------------------
# Small helpers
# ------------------------------------------------------------------------------------

function Get-Value {
    param(
        [Parameter(Mandatory)][AllowNull()]$Object,
        [Parameter(Mandatory)][string]$Name,
        $Default = $null
    )

    if ($null -eq $Object) { return $Default }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property) { return $Default }
    if ($null -eq $property.Value) { return $Default }
    return $property.Value
}

function Get-ShortHash {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)

    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = $sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($Text))
    }
    finally {
        $sha.Dispose()
    }
    $builder = New-Object System.Text.StringBuilder
    foreach ($byte in $bytes[0..3]) { [void]$builder.Append($byte.ToString('x2')) }
    return $builder.ToString()
}

function Get-ShortNumber {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)

    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = $sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($Text))
    }
    finally {
        $sha.Dispose()
    }
    $value = ([int]$bytes[0] * 256) + [int]$bytes[1]
    return ($value % 10000).ToString('0000')
}

function Get-UtcStamp {
    return (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
}

function New-Response {
    param(
        [Parameter(Mandatory)][int]$Status,
        [Parameter(Mandatory)][AllowNull()]$Payload,
        [hashtable]$Headers = @{}
    )

    return @{ Status = $Status; Payload = $Payload; Headers = $Headers }
}

function New-ErrorResponse {
    param(
        [Parameter(Mandatory)][string]$Code,
        [string]$Message,
        [string]$Target,
        $Details,
        [Parameter(Mandatory)][string]$CorrelationId,
        [int]$RetryAfterSeconds = 0,
        [hashtable]$Headers = @{}
    )

    $catalogEntry = $script:Errors.PSObject.Properties[$Code]
    if ($null -eq $catalogEntry) {
        throw "Error code '$Code' is not present in fallback\responses\error-catalog.json."
    }

    $status = [int]$catalogEntry.Value.status
    $text = if ($Message) { $Message } else { [string]$catalogEntry.Value.message }

    $errorBody = [ordered]@{
        code          = $Code
        message       = $text
        correlationId = $CorrelationId
        syntheticData = $true
    }
    if ($Target) { $errorBody['target'] = $Target }
    if ($Details) { $errorBody['details'] = @($Details) }
    if ($RetryAfterSeconds -gt 0) {
        $errorBody['retryAfterSeconds'] = $RetryAfterSeconds
        $Headers['Retry-After'] = "$RetryAfterSeconds"
    }
    if ($Code -eq 'missing_token' -or $Code -eq 'invalid_token') {
        $Headers['WWW-Authenticate'] = 'Bearer realm="apim-demo", error="' + $Code + '"'
    }

    return New-Response -Status $status -Payload ([ordered]@{ error = $errorBody }) -Headers $Headers
}

function New-ErrorDetail {
    param(
        [Parameter(Mandatory)][string]$Field,
        [Parameter(Mandatory)][string]$Issue,
        [string]$Expected = '',
        [string]$Received = ''
    )

    return [ordered]@{ field = $Field; issue = $Issue; expected = $Expected; received = $Received }
}

function Expand-Template {
    param(
        [Parameter(Mandatory)][string]$Text,
        [Parameter(Mandatory)][hashtable]$Values
    )

    $result = $Text
    foreach ($key in $Values.Keys) {
        $result = $result.Replace('{' + $key + '}', [string]$Values[$key])
    }
    return $result
}

# ------------------------------------------------------------------------------------
# Authentication and authorization
# ------------------------------------------------------------------------------------

function ConvertFrom-SyntheticToken {
    param([Parameter(Mandatory)][string]$Token)

    $parts = $Token.Split('.')
    if ($parts.Count -ne 3) {
        return @{ Valid = $false; Reason = 'The token is not a three part bearer token.' }
    }

    $segment = $parts[1].Replace('-', '+').Replace('_', '/')
    switch ($segment.Length % 4) {
        2 { $segment += '==' }
        3 { $segment += '=' }
        1 { return @{ Valid = $false; Reason = 'The token payload segment is not valid base64url.' } }
    }

    $decoded = $null
    try {
        $decoded = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($segment))
    }
    catch [System.FormatException] {
        return @{ Valid = $false; Reason = 'The token payload segment is not valid base64url.' }
    }

    $payload = $null
    try {
        $payload = $decoded | ConvertFrom-Json
    }
    catch [System.ArgumentException] {
        return @{ Valid = $false; Reason = 'The token payload is not valid JSON.' }
    }

    $roles = @(Get-Value -Object $payload -Name 'roles' -Default @())
    if ($roles.Count -eq 0) {
        $singleRole = Get-Value -Object $payload -Name 'role'
        if ($singleRole) { $roles = @($singleRole) }
    }
    if ($roles.Count -eq 0) {
        return @{ Valid = $false; Reason = 'The token does not carry a role claim.' }
    }

    $role = [string]$roles[0]
    if (-not $script:RoleMap.ContainsKey($role)) {
        return @{ Valid = $false; Reason = "The role claim '$role' is not a demonstration role." }
    }

    $expiry = Get-Value -Object $payload -Name 'exp' -Default 0
    if ([int64]$expiry -gt 0) {
        $expiryUtc = [System.DateTimeOffset]::FromUnixTimeSeconds([int64]$expiry).UtcDateTime
        if ($expiryUtc -lt (Get-Date).ToUniversalTime()) {
            return @{ Valid = $false; Reason = 'The token expired.' }
        }
    }

    return @{
        Valid   = $true
        Role    = $role
        Subject = [string](Get-Value -Object $payload -Name 'sub' -Default 'demo-user')
    }
}

function Test-RecordAccess {
    <#
    .SYNOPSIS
        Applies the ordered demonstration authorization model to one synthetic record.

    .DESCRIPTION
        The order is the contract, not an implementation detail, because the error code that a
        caller sees depends on which rule fires first. It mirrors the decision table in
        policies\fragments\demo-product-authorization.xml, which every Products API operation
        includes so that the detail operation and the document list can never disagree.

        The ErrorDetail that each decision carries is part of that contract too, because a
        reviewer reads expected and received to understand why the gateway refused.

          Decision  Condition                        Code                   field / issue / expected / received
          0         The record does not exist.       not_found              no detail
          1         Confidential, or access level    insufficient_role      classification / confidential /
                    4, and the caller is not                                ProductAdmin / caller role
                    ProductAdmin.
          2         Classification above the         classification_denied  classification / accessLevel /
                    caller ceiling.                                         <= ceiling / record level
          3         The caller reads partner         partner_scope_denied   partnerShared / partnerScope /
                    shared material only and the                            true / false
                    record is not shared.
          4         allowedRoles does not name       insufficient_role      allowedRoles / roleNotAllowed /
                    the caller. Backstop. No                                the allowed role list / caller role
                    record in data\ reaches it.
    #>
    param(
        [Parameter(Mandatory)][string]$Role,
        [Parameter(Mandatory)][int]$AccessLevel,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$AllowedRoles,
        [Parameter(Mandatory)][bool]$PartnerShared,
        [string]$Classification = ''
    )

    $roleProfile = $script:RoleMap[$Role]

    # Decision 1. Confidential material is limited to the product administrator persona.
    if (($Classification -eq 'Confidential' -or $AccessLevel -ge 4) -and $Role -ne 'ProductAdmin') {
        return @{
            Allowed = $false
            Code    = 'insufficient_role'
            Message = 'Confidential material is limited to the ProductAdmin role.'
            Detail  = (New-ErrorDetail -Field 'classification' -Issue 'confidential' -Expected 'ProductAdmin' -Received $Role)
        }
    }

    # Decision 2. Record classification above the caller ceiling.
    if ($AccessLevel -gt $roleProfile.MaxAccessLevel) {
        return @{
            Allowed = $false
            Code    = 'classification_denied'
            Message = "The $Role role cannot read material above access level $($roleProfile.MaxAccessLevel)."
            Detail  = (New-ErrorDetail -Field 'classification' -Issue 'accessLevel' -Expected "<= $($roleProfile.MaxAccessLevel)" -Received "$AccessLevel")
        }
    }

    # Decision 3. Partner scope.
    if ($roleProfile.PartnerSharedOnly -and -not $PartnerShared) {
        return @{
            Allowed = $false
            Code    = 'partner_scope_denied'
            Message = "The $Role role can only read material on partner shared products."
            Detail  = (New-ErrorDetail -Field 'partnerShared' -Issue 'partnerScope' -Expected 'true' -Received 'false')
        }
    }

    # Decision 4. Allowed role list backstop.
    if ($AllowedRoles -notcontains $Role) {
        return @{
            Allowed = $false
            Code    = 'insufficient_role'
            Message = "The $Role role is not on the allowed role list for this synthetic product."
            Detail  = (New-ErrorDetail -Field 'allowedRoles' -Issue 'roleNotAllowed' -Expected ($AllowedRoles -join ',') -Received $Role)
        }
    }

    return @{ Allowed = $true }
}

function Test-ProductAccess {
    param([Parameter(Mandatory)][string]$Role, [Parameter(Mandatory)]$Product)

    return Test-RecordAccess -Role $Role -AccessLevel ([int]$Product.accessLevel) `
        -AllowedRoles ([string[]]@($Product.allowedRoles)) -PartnerShared ([bool]$Product.partnerShared) `
        -Classification ([string]$Product.classification)
}

function Test-DocumentAccess {
    param([Parameter(Mandatory)][string]$Role, [Parameter(Mandatory)]$Document)

    $parentProduct = $script:ProductIndex[$Document.productId]
    $partnerShared = $false
    if ($null -ne $parentProduct) { $partnerShared = [bool]$parentProduct.partnerShared }

    return Test-RecordAccess -Role $Role -AccessLevel ([int]$Document.accessLevel) `
        -AllowedRoles ([string[]]@($Document.allowedRoles)) -PartnerShared $partnerShared `
        -Classification ([string]$Document.classification)
}

function Get-VisibleProducts {
    param([Parameter(Mandatory)][string]$Role)

    $visible = New-Object System.Collections.Generic.List[object]
    foreach ($product in $script:Products) {
        if ((Test-ProductAccess -Role $Role -Product $product).Allowed) { $visible.Add($product) }
    }
    return , $visible
}

function Get-VisibleDocuments {
    param([Parameter(Mandatory)][string]$Role, [string]$ProductId)

    $visible = New-Object System.Collections.Generic.List[object]
    foreach ($document in $script:Documents) {
        if ($ProductId -and $document.productId -ne $ProductId) { continue }
        if ((Test-DocumentAccess -Role $Role -Document $document).Allowed) { $visible.Add($document) }
    }
    return , $visible
}

# ------------------------------------------------------------------------------------
# Rate limiting and token accounting
# ------------------------------------------------------------------------------------

function Test-CallRateLimit {
    param(
        [Parameter(Mandatory)][string]$BucketKey,
        [Parameter(Mandatory)][int]$Limit
    )

    $now = Get-Date
    if (-not $script:CallBuckets.ContainsKey($BucketKey)) {
        $script:CallBuckets[$BucketKey] = New-Object System.Collections.Generic.List[datetime]
    }

    $bucket = $script:CallBuckets[$BucketKey]
    $cutoff = $now.AddSeconds(-$WindowSeconds)
    for ($index = $bucket.Count - 1; $index -ge 0; $index--) {
        if ($bucket[$index] -lt $cutoff) { $bucket.RemoveAt($index) }
    }

    if ($bucket.Count -ge $Limit) {
        $oldest = $bucket[0]
        $reset = [int][math]::Max(1, [math]::Ceiling(($oldest.AddSeconds($WindowSeconds) - $now).TotalSeconds))
        return @{ Limited = $true; Limit = $Limit; Remaining = 0; Reset = $reset }
    }

    $bucket.Add($now)
    return @{ Limited = $false; Limit = $Limit; Remaining = ($Limit - $bucket.Count); Reset = $WindowSeconds }
}

function Add-TokenUsage {
    param(
        [Parameter(Mandatory)][string]$BucketKey,
        [Parameter(Mandatory)][int]$Tokens
    )

    $now = Get-Date
    if (-not $script:TokenBuckets.ContainsKey($BucketKey)) {
        $script:TokenBuckets[$BucketKey] = New-Object System.Collections.Generic.List[object]
    }

    $bucket = $script:TokenBuckets[$BucketKey]
    $cutoff = $now.AddSeconds(-$WindowSeconds)
    for ($index = $bucket.Count - 1; $index -ge 0; $index--) {
        if ($bucket[$index].At -lt $cutoff) { $bucket.RemoveAt($index) }
    }

    $used = 0
    foreach ($entry in $bucket) { $used += [int]$entry.Tokens }

    if (($used + $Tokens) -gt $TokenLimit) {
        return @{ Limited = $true; Used = $used; Requested = $Tokens; Remaining = [math]::Max(0, $TokenLimit - $used) }
    }

    $bucket.Add(@{ At = $now; Tokens = $Tokens })
    return @{ Limited = $false; Used = ($used + $Tokens); Requested = $Tokens; Remaining = ($TokenLimit - $used - $Tokens) }
}

# ------------------------------------------------------------------------------------
# Search and grounding
# ------------------------------------------------------------------------------------

function Get-QueryTerms {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)

    $terms = New-Object System.Collections.Generic.List[string]
    foreach ($raw in ($Text.ToLowerInvariant() -split '[^a-z0-9]+')) {
        if ($raw.Length -lt 4) { continue }
        if ($script:StopWords -contains $raw) { continue }
        if ($terms -notcontains $raw) { $terms.Add($raw) }
    }
    return , $terms
}

function Measure-DocumentScore {
    param(
        [Parameter(Mandatory)]$Document,
        [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.List[string]]$Terms
    )

    if ($Terms.Count -eq 0) { return 0.0 }

    $parentProduct = $script:ProductIndex[$Document.productId]
    $productName = ''
    if ($null -ne $parentProduct) { $productName = [string]$parentProduct.name }

    $fields = @(
        @{ Text = [string]$Document.title; Weight = 4.0 },
        @{ Text = [string]$Document.excerpt; Weight = 2.0 },
        @{ Text = [string]$Document.content; Weight = 1.0 },
        @{ Text = $productName; Weight = 2.0 },
        @{ Text = (@($Document.tags) -join ' '); Weight = 1.0 },
        @{ Text = [string]$Document.documentType; Weight = 1.0 }
    )

    $score = 0.0
    foreach ($field in $fields) {
        $text = $field.Text.ToLowerInvariant()
        foreach ($term in $Terms) {
            $occurrences = ([regex]::Matches($text, [regex]::Escape($term))).Count
            if ($occurrences -gt 0) { $score += ($field.Weight * $occurrences) }
        }
    }

    return [math]::Round($score, 3)
}

function Get-RankedDocuments {
    param(
        [Parameter(Mandatory)][string]$Role,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Query,
        [string]$ProductId,
        [string]$DocumentType,
        [int]$Top = 5,
        [int]$Skip = 0
    )

    $terms = Get-QueryTerms -Text $Query
    $scored = New-Object System.Collections.Generic.List[object]

    foreach ($document in $script:Documents) {
        if ($ProductId -and $document.productId -ne $ProductId) { continue }
        if ($DocumentType -and $document.documentType -ne $DocumentType) { continue }
        $score = Measure-DocumentScore -Document $document -Terms $terms
        if ($score -le 0) { continue }
        $allowed = (Test-DocumentAccess -Role $Role -Document $document).Allowed
        $scored.Add(@{ Document = $document; Score = $score; Allowed = $allowed })
    }

    $ordered = @($scored | Sort-Object -Property @{ Expression = { $_.Score }; Descending = $true }, `
            @{ Expression = { $_.Document.documentId }; Descending = $false })

    $allowedMatches = @($ordered | Where-Object { $_.Allowed })
    $withheld = @($ordered | Where-Object { -not $_.Allowed }).Count

    $page = New-Object System.Collections.Generic.List[object]
    $index = 0
    foreach ($match in $allowedMatches) {
        if ($index -ge $Skip -and $page.Count -lt $Top) { $page.Add($match) }
        $index++
    }

    return @{
        Matches       = $page
        TotalAllowed  = $allowedMatches.Count
        WithheldCount = $withheld
        Terms         = $terms
    }
}

function Test-BlockedContent {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)

    $lowered = $Text.ToLowerInvariant()
    foreach ($marker in @($script:SafetyCatalog.blockMarkers)) {
        if ($lowered.Contains(([string]$marker).ToLowerInvariant())) { return $true }
    }
    return $false
}

# ------------------------------------------------------------------------------------
# Projections
# ------------------------------------------------------------------------------------

function ConvertTo-ProductSummaryView {
    param([Parameter(Mandatory)]$Product, [Parameter(Mandatory)][string]$Role)

    $documentCount = (Get-VisibleDocuments -Role $Role -ProductId $Product.productId).Count

    return [ordered]@{
        productId       = $Product.productId
        name            = $Product.name
        lifecycleStatus = $Product.lifecycleStatus
        category        = $Product.category
        classification  = $Product.classification
        accessLevel     = [int]$Product.accessLevel
        partnerShared   = [bool]$Product.partnerShared
        launchDate      = $Product.launchDate
        lastUpdated     = $Product.lastUpdated
        documentCount   = $documentCount
        syntheticData   = $true
    }
}

function ConvertTo-ProductDetailView {
    param([Parameter(Mandatory)]$Product, [Parameter(Mandatory)][string]$Role)

    return [ordered]@{
        productId       = $Product.productId
        name            = $Product.name
        summary         = $Product.summary
        lifecycleStatus = $Product.lifecycleStatus
        category        = $Product.category
        productLine     = $Product.productLine
        launchDate      = $Product.launchDate
        lastUpdated     = $Product.lastUpdated
        classification  = $Product.classification
        accessLevel     = [int]$Product.accessLevel
        allowedRoles    = @($Product.allowedRoles)
        partnerShared   = [bool]$Product.partnerShared
        productManager  = $Product.productManager
        supportEngineer = $Product.supportEngineer
        specifications  = @($Product.specifications)
        documentIds     = @($Product.documentIds)
        tags            = @($Product.tags)
        callerRole      = $Role
        syntheticData   = $true
        syntheticMarker = 'SYNTHETIC-DEMO-DATA'
        disclaimer      = $script:Disclaimer
    }
}

function ConvertTo-DocumentSummaryView {
    param([Parameter(Mandatory)]$Document)

    return [ordered]@{
        documentId     = $Document.documentId
        productId      = $Document.productId
        title          = $Document.title
        documentType   = $Document.documentType
        source         = $Document.source
        excerpt        = $Document.excerpt
        classification = $Document.classification
        accessLevel    = [int]$Document.accessLevel
        allowedRoles   = @($Document.allowedRoles)
        publishedDate  = $Document.publishedDate
        ingestedDate   = $Document.ingestedDate
        tags           = @($Document.tags)
        syntheticData  = $true
    }
}

function ConvertTo-DocumentDetailView {
    param([Parameter(Mandatory)]$Document, [Parameter(Mandatory)][string]$Role)

    return [ordered]@{
        documentId      = $Document.documentId
        productId       = $Document.productId
        title           = $Document.title
        documentType    = $Document.documentType
        source          = $Document.source
        owner           = $Document.owner
        excerpt         = $Document.excerpt
        content         = $Document.content
        classification  = $Document.classification
        accessLevel     = [int]$Document.accessLevel
        allowedRoles    = @($Document.allowedRoles)
        publishedDate   = $Document.publishedDate
        ingestedDate    = $Document.ingestedDate
        reviewDate      = $Document.reviewDate
        pageCount       = [int]$Document.pageCount
        language        = $Document.language
        tags            = @($Document.tags)
        callerRole      = $Role
        syntheticData   = $true
        syntheticMarker = 'SYNTHETIC-DEMO-DATA'
        disclaimer      = $script:Disclaimer
    }
}

function New-Citation {
    param([Parameter(Mandatory)]$Document, [Parameter(Mandatory)][double]$Score)

    return [ordered]@{
        documentId     = $Document.documentId
        productId         = $Document.productId
        title          = $Document.title
        excerpt        = $Document.excerpt
        classification = $Document.classification
        score          = $Score
    }
}

function New-SearchFilterExpression {
    <#
    .SYNOPSIS
        Builds the role derived OData filter that the gateway applies to every search call.

    .DESCRIPTION
        Clause order matches demoBaseSearchFilter in policies\fragments\demo-role-authorization.xml
        so that the filterApplied value a presenter reads on screen is identical in both modes.
    #>
    param([Parameter(Mandatory)][string]$Role)

    $roleProfile = $script:RoleMap[$Role]
    $parts = New-Object System.Collections.Generic.List[string]
    $parts.Add('syntheticData eq true')
    $parts.Add("accessLevel le $($roleProfile.MaxAccessLevel)")
    $parts.Add("allowedRoles/any(r: r eq '$Role')")
    if ($roleProfile.PartnerSharedOnly) { $parts.Add('partnerShared eq true') }
    return ($parts -join ' and ')
}

# ------------------------------------------------------------------------------------
# Request context
# ------------------------------------------------------------------------------------

function New-RequestContext {
    param(
        [Parameter(Mandatory)][string]$Method,
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Body,
        [Parameter(Mandatory)]$Headers,
        [Parameter(Mandatory)]$Query,
        [Parameter(Mandatory)][string]$Revision
    )

    $suppliedCorrelation = $Headers['X-Correlation-Id']
    $correlationId = if ($suppliedCorrelation) {
        [string]$suppliedCorrelation
    }
    else {
        'demo-' + (Get-ShortHash -Text ("$Method $Path $Body"))
    }

    $force = ''
    if ($Headers['X-Demo-Force']) { $force = ([string]$Headers['X-Demo-Force']).ToLowerInvariant() }

    $subscriptionKey = [string]$Headers['Ocp-Apim-Subscription-Key']

    # Product resolution mirrors infra\modules\apim-products.bicep. The partner product
    # excludes the AI Assistant API. A key that belongs to neither product is not accepted,
    # which is what API Management does with an unrecognized subscription key.
    $product = ''
    if ($subscriptionKey -ceq $InternalSubscriptionKey) { $product = 'internal' }
    elseif ($subscriptionKey -ceq $PartnerSubscriptionKey) { $product = 'partner' }

    return @{
        Method          = $Method
        Path            = $Path
        Body            = $Body
        Headers         = $Headers
        Query           = $Query
        Revision        = $Revision
        CorrelationId   = $correlationId
        Force           = $force
        SubscriptionKey = $subscriptionKey
        Product         = $product
        Role            = ''
    }
}

function New-EntitlementDenial {
    <#
    .SYNOPSIS
        Builds the product entitlement denial that policies\ai-assistant\api-policy.xml returns.

    .DESCRIPTION
        The published ErrorResponse enum does not carry a product entitlement code, so the live
        policy reports the denial as insufficient_role and puts the precise reason in
        error.details[0].issue and in the X-Demo-Denial-Reason header. This function reproduces
        that exact shape so the fallback and the gateway agree.
    #>
    param(
        [Parameter(Mandatory)][hashtable]$Request,
        [Parameter(Mandatory)][string]$Target
    )

    $received = if ($Request.Role) { $Request.Role } else { $Request.Product + ' product subscription' }

    return New-ErrorResponse -Code 'insufficient_role' -CorrelationId $Request.CorrelationId `
        -Message 'The validated caller role is not entitled to the AI Assistant API. The assistant is not included in the partner product.' `
        -Target $Target `
        -Details (New-ErrorDetail -Field 'roles' -Issue 'product_entitlement_denied' `
            -Expected 'a role entitled to the internal staff product' -Received $received) `
        -Headers @{
        'X-Demo-Denial-Reason' = 'product_entitlement_denied'
        'X-Demo-Caller-Role'        = $Request.Role
        'X-Demo-Product'            = $Request.Product
    }
}

function Invoke-GatewayGuard {
    param([Parameter(Mandatory)][hashtable]$Request, [Parameter(Mandatory)][int]$Limit)

    if (-not $Request.SubscriptionKey) {
        return New-ErrorResponse -Code 'missing_subscription_key' -CorrelationId $Request.CorrelationId
    }

    if (-not $Request.Product) {
        return New-ErrorResponse -Code 'invalid_subscription_key' -CorrelationId $Request.CorrelationId `
            -Message 'The supplied subscription key does not belong to the internal staff product or the partner product.'
    }

    $authorization = [string]$Request.Headers['Authorization']
    if (-not $authorization) {
        return New-ErrorResponse -Code 'missing_token' -CorrelationId $Request.CorrelationId
    }
    if (-not $authorization.StartsWith('Bearer ', [System.StringComparison]::OrdinalIgnoreCase)) {
        return New-ErrorResponse -Code 'invalid_token' -CorrelationId $Request.CorrelationId `
            -Message 'The Authorization header must use the Bearer scheme.'
    }

    $token = $authorization.Substring(7).Trim()
    if (-not $token) {
        return New-ErrorResponse -Code 'invalid_token' -CorrelationId $Request.CorrelationId `
            -Message 'The Authorization header did not contain a token.'
    }

    $parsed = ConvertFrom-SyntheticToken -Token $token
    if (-not $parsed.Valid) {
        return New-ErrorResponse -Code 'invalid_token' -CorrelationId $Request.CorrelationId `
            -Message $parsed.Reason
    }

    $Request.Role = $parsed.Role

    # Product entitlement backstop, in the same order as the gateway policy: the subscription
    # and the token are validated first, then entitlement, then the traffic controls.
    if ($Request.Path -like '/assistant/*') {
        if ($Request.Product -eq 'partner') {
            return New-EntitlementDenial -Request $Request -Target 'ai-assistant-api'
        }
        if ($Request.Role -eq 'Partner.Read') {
            return New-EntitlementDenial -Request $Request -Target 'ai-assistant-api'
        }
    }

    $apiGroup = 'root'
    if ($Request.Path -match '^/(products|documents|assistant)/(v[0-9]+)') { $apiGroup = "$($Matches[1])/$($Matches[2])" }
    $bucketKey = "$($Request.SubscriptionKey)|$apiGroup"

    if ($Request.Force -eq 'rate-limit') {
        return New-ErrorResponse -Code 'rate_limit_exceeded' -CorrelationId $Request.CorrelationId `
            -Message "Call rate limit of $Limit calls per $WindowSeconds seconds was exceeded for this subscription." `
            -Details (New-ErrorDetail -Field 'rateLimit' -Issue 'exceeded' -Expected "$Limit per ${WindowSeconds}s" -Received "$($Limit + 1)") `
            -RetryAfterSeconds 30 `
            -Headers @{
            'X-RateLimit-Limit'     = "$Limit"
            'X-RateLimit-Remaining' = '0'
            'X-RateLimit-Reset'     = "$WindowSeconds"
            'X-Demo-Caller-Role'         = $Request.Role
        }
    }

    $rate = Test-CallRateLimit -BucketKey $bucketKey -Limit $Limit
    if ($rate.Limited) {
        return New-ErrorResponse -Code 'rate_limit_exceeded' -CorrelationId $Request.CorrelationId `
            -Message "Call rate limit of $Limit calls per $WindowSeconds seconds was exceeded for this subscription." `
            -RetryAfterSeconds $rate.Reset `
            -Headers @{
            'X-RateLimit-Limit'     = "$Limit"
            'X-RateLimit-Remaining' = '0'
            'X-RateLimit-Reset'     = "$($rate.Reset)"
            'X-Demo-Caller-Role'         = $Request.Role
        }
    }

    $Request['RateLimit'] = $rate
    return $null
}

function Test-SearchControlProperties {
    <#
    .SYNOPSIS
        Rejects caller supplied Azure AI Search control properties before anything else runs.

    .DESCRIPTION
        Mirrors the first inbound block of policies\document-search\search-documents.xml. The
        reserved names are checked in the query string and in the request body. A rejected
        request returns 400 validation_failed with one detail per rejected name, each carrying
        issue not_accepted_from_caller, and the backend is never contacted.

        A body that cannot be read as JSON returns 400 invalid_request, which is the same
        distinction the policy makes.
    #>
    param([Parameter(Mandatory)][hashtable]$Request)

    $rejected = New-Object System.Collections.Generic.List[string]

    foreach ($name in $script:ReservedSearchControls) {
        if ($Request.Query.AllKeys -contains $name) { $rejected.Add($name) }
    }

    if ($Request.Body) {
        $parsed = $null
        try {
            $parsed = $Request.Body | ConvertFrom-Json
        }
        catch [System.ArgumentException] {
            return @{
                Ok       = $false
                Response = (New-ErrorResponse -Code 'invalid_request' -CorrelationId $Request.CorrelationId `
                        -Message 'The request body could not be read as application/json.' -Target 'searchDocuments')
            }
        }

        if ($null -ne $parsed) {
            foreach ($name in $script:ReservedSearchControls) {
                if ($parsed.PSObject.Properties[$name]) { $rejected.Add($name) }
            }
        }
    }

    if ($rejected.Count -eq 0) { return @{ Ok = $true } }

    $details = New-Object System.Collections.Generic.List[object]
    foreach ($name in $rejected) {
        $details.Add((New-ErrorDetail -Field $name -Issue 'not_accepted_from_caller' -Expected 'omit this property' -Received $name))
    }

    return @{
        Ok       = $false
        Response = (New-ErrorResponse -Code 'validation_failed' -CorrelationId $Request.CorrelationId `
                -Message 'Search control properties are not accepted from callers. The authorization filter is built by the gateway from validated token claims.' `
                -Target 'searchDocuments' -Details $details.ToArray() `
                -Headers @{ 'X-Demo-Caller-Role' = $Request.Role })
    }
}

function Read-JsonBody {
    param([Parameter(Mandatory)][hashtable]$Request, [Parameter(Mandatory)][string[]]$AllowedProperties)

    if (-not $Request.Body) {
        return @{
            Ok       = $false
            Response = (New-ErrorResponse -Code 'validation_failed' -CorrelationId $Request.CorrelationId `
                    -Message 'A JSON request body is required.' -Target 'body')
        }
    }

    $parsed = $null
    try {
        $parsed = $Request.Body | ConvertFrom-Json
    }
    catch [System.ArgumentException] {
        return @{
            Ok       = $false
            Response = (New-ErrorResponse -Code 'invalid_request' -CorrelationId $Request.CorrelationId `
                    -Message 'The request body is not valid JSON.' -Target 'body')
        }
    }

    $unexpected = New-Object System.Collections.Generic.List[string]
    foreach ($property in $parsed.PSObject.Properties) {
        if ($AllowedProperties -notcontains $property.Name) { $unexpected.Add($property.Name) }
    }

    if ($unexpected.Count -gt 0) {
        $name = $unexpected[0]
        return @{
            Ok       = $false
            Response = (New-ErrorResponse -Code 'invalid_request' -CorrelationId $Request.CorrelationId `
                    -Message "The property '$name' is not accepted by this operation." -Target $name `
                    -Details (New-ErrorDetail -Field $name -Issue 'notAllowed' -Expected ($AllowedProperties -join ', ') -Received $name))
        }
    }

    return @{ Ok = $true; Value = $parsed }
}

function Test-IntegerRange {
    param(
        [Parameter(Mandatory)][hashtable]$Request,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][AllowNull()]$Value,
        [Parameter(Mandatory)][int]$Minimum,
        [Parameter(Mandatory)][int]$Maximum,
        [Parameter(Mandatory)][int]$Default
    )

    if ($null -eq $Value) { return @{ Ok = $true; Value = $Default } }

    $parsedValue = 0
    if (-not [int]::TryParse([string]$Value, [ref]$parsedValue)) {
        return @{
            Ok       = $false
            Response = (New-ErrorResponse -Code 'validation_failed' -CorrelationId $Request.CorrelationId `
                    -Message "The $Name value must be an integer." -Target $Name `
                    -Details (New-ErrorDetail -Field $Name -Issue 'type' -Expected 'integer' -Received ([string]$Value)))
        }
    }

    if ($parsedValue -lt $Minimum -or $parsedValue -gt $Maximum) {
        return @{
            Ok       = $false
            Response = (New-ErrorResponse -Code 'validation_failed' -CorrelationId $Request.CorrelationId `
                    -Message "The $Name value must be between $Minimum and $Maximum." -Target $Name `
                    -Details (New-ErrorDetail -Field $Name -Issue 'range' -Expected "$Minimum..$Maximum" -Received ([string]$parsedValue)))
        }
    }

    return @{ Ok = $true; Value = $parsedValue }
}

function Test-ProductIdFormat {
    param([Parameter(Mandatory)][hashtable]$Request, [Parameter(Mandatory)][AllowEmptyString()][string]$ProductId)

    if ($ProductId -notmatch '^PROD-DEMO-[0-9]{4}$') {
        return @{
            Ok       = $false
            Response = (New-ErrorResponse -Code 'validation_failed' -CorrelationId $Request.CorrelationId `
                    -Message 'The productId value must match ^PROD-DEMO-[0-9]{4}$.' -Target 'productId' `
                    -Details (New-ErrorDetail -Field 'productId' -Issue 'pattern' -Expected '^PROD-DEMO-[0-9]{4}$' -Received $ProductId))
        }
    }
    return @{ Ok = $true }
}

# ------------------------------------------------------------------------------------
# Operation handlers
# ------------------------------------------------------------------------------------

function Invoke-ListProducts {
    param([Parameter(Mandatory)][hashtable]$Request)

    $guard = Invoke-GatewayGuard -Request $Request -Limit $CallLimit
    if ($null -ne $guard) { return $guard }

    $page = Test-IntegerRange -Request $Request -Name 'page' -Value $Request.Query['page'] -Minimum 1 -Maximum 100 -Default 1
    if (-not $page.Ok) { return $page.Response }
    $pageSize = Test-IntegerRange -Request $Request -Name 'pageSize' -Value $Request.Query['pageSize'] -Minimum 1 -Maximum 50 -Default 10
    if (-not $pageSize.Ok) { return $pageSize.Response }

    $visible = Get-VisibleProducts -Role $Request.Role
    $filtered = New-Object System.Collections.Generic.List[object]

    $lifecycleFilter = [string]$Request.Query['lifecycleStatus']
    $categoryFilter = [string]$Request.Query['category']
    $classificationFilter = [string]$Request.Query['classification']
    $partnerFilter = [string]$Request.Query['partnerShared']
    $textFilter = [string]$Request.Query['q']

    foreach ($product in $visible) {
        if ($lifecycleFilter -and $product.lifecycleStatus -ne $lifecycleFilter) { continue }
        if ($categoryFilter -and $product.category -ne $categoryFilter) { continue }
        if ($classificationFilter -and $product.classification -ne $classificationFilter) { continue }
        if ($partnerFilter -and ([string]([bool]$product.partnerShared)).ToLowerInvariant() -ne $partnerFilter.ToLowerInvariant()) { continue }
        if ($textFilter) {
            $haystack = ("$($product.name) $($product.summary)").ToLowerInvariant()
            if (-not $haystack.Contains($textFilter.ToLowerInvariant())) { continue }
        }
        $filtered.Add($product)
    }

    $skip = ($page.Value - 1) * $pageSize.Value
    $pageItems = New-Object System.Collections.Generic.List[object]
    for ($index = $skip; $index -lt $filtered.Count -and $pageItems.Count -lt $pageSize.Value; $index++) {
        $pageItems.Add((ConvertTo-ProductSummaryView -Product $filtered[$index] -Role $Request.Role))
    }

    $payload = [ordered]@{
        value         = $pageItems.ToArray()
        count         = $pageItems.Count
        totalCount    = $filtered.Count
        page          = $page.Value
        pageSize      = $pageSize.Value
        callerRole    = $Request.Role
        syntheticData = $true
        disclaimer    = $script:Disclaimer
    }

    return New-Response -Status 200 -Payload $payload -Headers @{ 'X-Demo-Caller-Role' = $Request.Role }
}

function Invoke-GetProduct {
    param([Parameter(Mandatory)][hashtable]$Request, [Parameter(Mandatory)][string]$ProductId)

    $guard = Invoke-GatewayGuard -Request $Request -Limit $CallLimit
    if ($null -ne $guard) { return $guard }

    $format = Test-ProductIdFormat -Request $Request -ProductId $ProductId
    if (-not $format.Ok) { return $format.Response }

    if (-not $script:ProductIndex.ContainsKey($ProductId)) {
        return New-ErrorResponse -Code 'not_found' -CorrelationId $Request.CorrelationId `
            -Message "No synthetic product matches $ProductId." -Target $ProductId
    }

    $product = $script:ProductIndex[$ProductId]
    $access = Test-ProductAccess -Role $Request.Role -Product $product
    if (-not $access.Allowed) {
        $details = $null
        if ($access.ContainsKey('Detail')) { $details = $access.Detail }
        return New-ErrorResponse -Code $access.Code -CorrelationId $Request.CorrelationId `
            -Message $access.Message -Target $ProductId -Details $details `
            -Headers @{ 'X-Demo-Caller-Role' = $Request.Role }
    }

    return New-Response -Status 200 -Payload (ConvertTo-ProductDetailView -Product $product -Role $Request.Role) `
        -Headers @{ 'X-Demo-Caller-Role' = $Request.Role }
}

function Invoke-ListProductDocuments {
    <#
    .SYNOPSIS
        Lists the documents on one synthetic product that the caller role may read.

    .DESCRIPTION
        The parent product authorization gate runs first and is the same ordered decision that
        getProductById applies, because policies\products-api\list-product-documents.xml includes
        the shared demo-product-authorization fragment before it assembles anything.

        The documents of a product are part of that product, so a caller who may not read the
        product may not enumerate what hangs off it. A denied caller receives the identical 403,
        not a 200 with an empty list. An empty list would confirm that the product exists and
        would let a client mistake a denial for a product with no documents.

        Only after the gate allows the caller are the documents themselves filtered by role, and
        the number removed is reported in filteredCount and in X-Demo-Records-Withheld.
    #>
    param([Parameter(Mandatory)][hashtable]$Request, [Parameter(Mandatory)][string]$ProductId)

    $guard = Invoke-GatewayGuard -Request $Request -Limit $CallLimit
    if ($null -ne $guard) { return $guard }

    $format = Test-ProductIdFormat -Request $Request -ProductId $ProductId
    if (-not $format.Ok) { return $format.Response }

    # Decision 0. Existence before authorization, so a 403 never confirms a record exists.
    if (-not $script:ProductIndex.ContainsKey($ProductId)) {
        return New-ErrorResponse -Code 'not_found' -CorrelationId $Request.CorrelationId `
            -Message "No synthetic product matches $ProductId." -Target $ProductId
    }

    $product = $script:ProductIndex[$ProductId]
    $access = Test-ProductAccess -Role $Request.Role -Product $product
    if (-not $access.Allowed) {
        $details = $null
        if ($access.ContainsKey('Detail')) { $details = $access.Detail }
        return New-ErrorResponse -Code $access.Code -CorrelationId $Request.CorrelationId `
            -Message $access.Message -Target $ProductId -Details $details `
            -Headers @{ 'X-Demo-Caller-Role' = $Request.Role }
    }

    $page = Test-IntegerRange -Request $Request -Name 'page' -Value $Request.Query['page'] -Minimum 1 -Maximum 100 -Default 1
    if (-not $page.Ok) { return $page.Response }
    $pageSize = Test-IntegerRange -Request $Request -Name 'pageSize' -Value $Request.Query['pageSize'] -Minimum 1 -Maximum 50 -Default 10
    if (-not $pageSize.Ok) { return $pageSize.Response }

    $documentType = [string]$Request.Query['documentType']
    $onProduct = @($script:Documents | Where-Object { $_.productId -eq $ProductId })
    $visible = New-Object System.Collections.Generic.List[object]
    foreach ($document in $onProduct) {
        if ($documentType -and $document.documentType -ne $documentType) { continue }
        if ((Test-DocumentAccess -Role $Request.Role -Document $document).Allowed) { $visible.Add($document) }
    }

    $withheld = $onProduct.Count - $visible.Count
    $skip = ($page.Value - 1) * $pageSize.Value
    $pageItems = New-Object System.Collections.Generic.List[object]
    for ($index = $skip; $index -lt $visible.Count -and $pageItems.Count -lt $pageSize.Value; $index++) {
        $pageItems.Add((ConvertTo-DocumentSummaryView -Document $visible[$index]))
    }

    $payload = [ordered]@{
        value         = $pageItems.ToArray()
        count         = $pageItems.Count
        totalCount    = $visible.Count
        filteredCount = $withheld
        page          = $page.Value
        pageSize      = $pageSize.Value
        callerRole    = $Request.Role
        syntheticData = $true
        disclaimer    = $script:Disclaimer
    }

    return New-Response -Status 200 -Payload $payload -Headers @{
        'X-Demo-Caller-Role'    = $Request.Role
        'X-Demo-Records-Withheld' = "$withheld"
    }
}

function Invoke-SearchDocuments {
    param([Parameter(Mandatory)][hashtable]$Request)

    $guard = Invoke-GatewayGuard -Request $Request -Limit $CallLimit
    if ($null -ne $guard) { return $guard }

    # Runs before body validation, in the same order as the gateway policy.
    $controls = Test-SearchControlProperties -Request $Request
    if (-not $controls.Ok) { return $controls.Response }

    $bodyResult = Read-JsonBody -Request $Request -AllowedProperties @(
        'query', 'productId', 'documentType', 'top', 'skip', 'includeContent', 'semanticRanking', 'bypassCache'
    )
    if (-not $bodyResult.Ok) { return $bodyResult.Response }
    $body = $bodyResult.Value

    $query = [string](Get-Value -Object $body -Name 'query' -Default '')
    if ($query.Length -lt 2 -or $query.Length -gt 200) {
        return New-ErrorResponse -Code 'validation_failed' -CorrelationId $Request.CorrelationId `
            -Message 'The query property must contain between 2 and 200 characters.' -Target 'query' `
            -Details (New-ErrorDetail -Field 'query' -Issue 'length' -Expected '2..200' -Received "$($query.Length)")
    }

    $top = Test-IntegerRange -Request $Request -Name 'top' -Value (Get-Value -Object $body -Name 'top') -Minimum 1 -Maximum 25 -Default 5
    if (-not $top.Ok) { return $top.Response }
    $skip = Test-IntegerRange -Request $Request -Name 'skip' -Value (Get-Value -Object $body -Name 'skip') -Minimum 0 -Maximum 100 -Default 0
    if (-not $skip.Ok) { return $skip.Response }

    $productId = [string](Get-Value -Object $body -Name 'productId' -Default '')
    if ($productId) {
        $format = Test-ProductIdFormat -Request $Request -ProductId $productId
        if (-not $format.Ok) { return $format.Response }
    }

    $includeContent = [bool](Get-Value -Object $body -Name 'includeContent' -Default $false)
    $bypassCache = [bool](Get-Value -Object $body -Name 'bypassCache' -Default $false)
    $documentType = [string](Get-Value -Object $body -Name 'documentType' -Default '')

    $normalized = "$($Request.Role)|$($query.ToLowerInvariant())|$productId|$documentType|$($top.Value)|$($skip.Value)|$includeContent"
    $cacheKey = 'search-' + (Get-ShortHash -Text $normalized)

    $cacheStatus = 'MISS'
    if ($bypassCache) {
        $cacheStatus = 'BYPASS'
    }
    elseif ($script:ResponseCache.ContainsKey($cacheKey)) {
        $entry = $script:ResponseCache[$cacheKey]
        if ($entry.ExpiresAt -gt (Get-Date)) { $cacheStatus = 'HIT' }
        else { $script:ResponseCache.Remove($cacheKey) }
    }

    $ranked = Get-RankedDocuments -Role $Request.Role -Query $query -ProductId $productId -DocumentType $documentType -Top $top.Value -Skip $skip.Value

    $hits = New-Object System.Collections.Generic.List[object]
    foreach ($match in $ranked.Matches) {
        $document = $match.Document
        $parentProduct = $script:ProductIndex[$document.productId]
        $productName = ''
        if ($null -ne $parentProduct) { $productName = [string]$parentProduct.name }

        $hit = [ordered]@{
            documentId     = $document.documentId
            productId      = $document.productId
            productName    = $productName
            title          = $document.title
            documentType   = $document.documentType
            source         = $document.source
            excerpt        = $document.excerpt
            classification = $document.classification
            accessLevel    = [int]$document.accessLevel
            score          = $match.Score
            publishedDate  = $document.publishedDate
            ingestedDate   = $document.ingestedDate
            tags           = @($document.tags)
            syntheticData  = $true
        }
        if ($includeContent) { $hit['content'] = $document.content }
        $hits.Add($hit)
    }

    $duration = if ($cacheStatus -eq 'HIT') { 3 } else { 41 }

    $payload = [ordered]@{
        value            = $hits.ToArray()
        count            = $hits.Count
        totalCount       = $ranked.TotalAllowed
        callerRole       = $Request.Role
        filterApplied    = (New-SearchFilterExpression -Role $Request.Role)
        cache            = [ordered]@{ status = $cacheStatus; key = $cacheKey; ttlSeconds = $script:SearchCacheTtlSeconds }
        searchDurationMs = $duration
        syntheticData    = $true
        disclaimer       = $script:Disclaimer
    }

    if ($cacheStatus -eq 'MISS') {
        $script:ResponseCache[$cacheKey] = @{ ExpiresAt = (Get-Date).AddSeconds($script:SearchCacheTtlSeconds) }
    }

    return New-Response -Status 200 -Payload $payload -Headers @{
        'X-Demo-Caller-Role'   = $Request.Role
        'X-Demo-Cache'         = $cacheStatus
    }
}

function Invoke-GetDocument {
    <#
    .SYNOPSIS
        Returns one synthetic product document, or a non disclosing 404.

    .DESCRIPTION
        This operation does not distinguish a document that does not exist from a document that
        the caller role may not read. Both return 404 not_found.

        The live gateway behaves the same way for a structural reason rather than a stylistic
        one. policies\document-search\get-document-by-id.xml queries Azure AI Search with the
        role derived filter already applied, so a document the caller cannot read simply does
        not come back in the result set and is indistinguishable from one that was never
        indexed. Returning 403 here would leak the existence of restricted material through the
        status code alone.
    #>
    param([Parameter(Mandatory)][hashtable]$Request, [Parameter(Mandatory)][string]$DocumentId)

    $guard = Invoke-GatewayGuard -Request $Request -Limit $CallLimit
    if ($null -ne $guard) { return $guard }

    if ($DocumentId -notmatch '^DOC-DEMO-[0-9]{4}$') {
        return New-ErrorResponse -Code 'validation_failed' -CorrelationId $Request.CorrelationId `
            -Message 'The documentId value must match ^DOC-DEMO-[0-9]{4}$.' -Target 'documentId' `
            -Details (New-ErrorDetail -Field 'documentId' -Issue 'pattern' -Expected '^DOC-DEMO-[0-9]{4}$' -Received $DocumentId)
    }

    $document = $script:Documents | Where-Object { $_.documentId -eq $DocumentId } | Select-Object -First 1
    $readable = $false
    if ($null -ne $document) {
        $readable = (Test-DocumentAccess -Role $Request.Role -Document $document).Allowed
    }

    if (-not $readable) {
        return New-ErrorResponse -Code 'not_found' -CorrelationId $Request.CorrelationId `
            -Message "No synthetic document matches $DocumentId." -Target $DocumentId `
            -Headers @{ 'X-Demo-Caller-Role' = $Request.Role }
    }

    return New-Response -Status 200 -Payload (ConvertTo-DocumentDetailView -Document $document -Role $Request.Role) `
        -Headers @{ 'X-Demo-Caller-Role' = $Request.Role }
}

function Test-TokenBudget {
    param([Parameter(Mandatory)][hashtable]$Request, [Parameter(Mandatory)][int]$Tokens)

    if ($Request.Force -eq 'token-limit') {
        return New-ErrorResponse -Code 'token_limit_exceeded' -CorrelationId $Request.CorrelationId `
            -Message "Token limit of $TokenLimit tokens per $WindowSeconds seconds was exceeded for this subscription." `
            -Details (New-ErrorDetail -Field 'tokens' -Issue 'exceeded' -Expected "$TokenLimit per ${WindowSeconds}s" -Received "$($TokenLimit + $Tokens)") `
            -RetryAfterSeconds 30 `
            -Headers @{
            'X-Demo-Remaining-Tokens' = '0'
            'X-Demo-Caller-Role'     = $Request.Role
        }
    }

    $usage = Add-TokenUsage -BucketKey "$($Request.SubscriptionKey)|assistant" -Tokens $Tokens
    if ($usage.Limited) {
        return New-ErrorResponse -Code 'token_limit_exceeded' -CorrelationId $Request.CorrelationId `
            -Message "Token limit of $TokenLimit tokens per $WindowSeconds seconds was exceeded for this subscription." `
            -Details (New-ErrorDetail -Field 'tokens' -Issue 'exceeded' -Expected "$TokenLimit per ${WindowSeconds}s" -Received "$($usage.Used + $usage.Requested)") `
            -RetryAfterSeconds 30 `
            -Headers @{
            'X-Demo-Remaining-Tokens' = "$($usage.Remaining)"
            'X-Demo-Caller-Role'     = $Request.Role
        }
    }

    $Request['TokenUsage'] = $usage
    return $null
}

function Invoke-CreateSummary {
    param([Parameter(Mandatory)][hashtable]$Request)

    $guard = Invoke-GatewayGuard -Request $Request -Limit $AssistantCallLimit
    if ($null -ne $guard) { return $guard }

    $bodyResult = Read-JsonBody -Request $Request -AllowedProperties @('productId', 'style', 'maxTokens')
    if (-not $bodyResult.Ok) { return $bodyResult.Response }
    $body = $bodyResult.Value

    $productId = [string](Get-Value -Object $body -Name 'productId' -Default '')
    $format = Test-ProductIdFormat -Request $Request -ProductId $productId
    if (-not $format.Ok) { return $format.Response }

    $style = [string](Get-Value -Object $body -Name 'style' -Default 'brief')
    if (@('brief', 'detailed') -notcontains $style) {
        return New-ErrorResponse -Code 'validation_failed' -CorrelationId $Request.CorrelationId `
            -Message 'The style value must be brief or detailed.' -Target 'style' `
            -Details (New-ErrorDetail -Field 'style' -Issue 'enum' -Expected 'brief, detailed' -Received $style)
    }

    $maxTokens = Test-IntegerRange -Request $Request -Name 'maxTokens' -Value (Get-Value -Object $body -Name 'maxTokens') -Minimum 50 -Maximum 1200 -Default 400
    if (-not $maxTokens.Ok) { return $maxTokens.Response }

    if ($Request.Force -eq 'content-safety') {
        return New-ErrorResponse -Code 'content_safety_blocked' -CorrelationId $Request.CorrelationId `
            -Target 'productId' `
            -Details (New-ErrorDetail -Field 'promptShield' -Issue 'jailbreak' -Expected 'false' -Received 'true') `
            -Headers @{ 'X-Demo-Safety' = 'blocked' }
    }

    if (-not $script:ProductIndex.ContainsKey($productId)) {
        return New-ErrorResponse -Code 'not_found' -CorrelationId $Request.CorrelationId `
            -Message "No synthetic product matches $productId." -Target $productId
    }

    $product = $script:ProductIndex[$productId]
    $access = Test-ProductAccess -Role $Request.Role -Product $product
    if (-not $access.Allowed) {
        $details = $null
        if ($access.ContainsKey('Detail')) { $details = $access.Detail }
        return New-ErrorResponse -Code $access.Code -CorrelationId $Request.CorrelationId `
            -Message $access.Message -Target $productId -Details $details `
            -Headers @{ 'X-Demo-Caller-Role' = $Request.Role }
    }

    $onProduct = @($script:Documents | Where-Object { $_.productId -eq $productId })
    $visible = Get-VisibleDocuments -Role $Request.Role -ProductId $productId
    $withheld = $onProduct.Count - $visible.Count

    $promptTokens = 120 + ($visible.Count * 220)
    $completionTokens = [math]::Min($maxTokens.Value, 90 + ($visible.Count * 45))
    $totalTokens = $promptTokens + $completionTokens

    $budget = Test-TokenBudget -Request $Request -Tokens $totalTokens
    if ($null -ne $budget) { return $budget }

    $values = @{
        documentCount   = $visible.Count
        role            = $Request.Role
        productName     = $product.name
        lifecycleStatus = $product.lifecycleStatus
        withheldCount   = $withheld
    }

    $sentences = New-Object System.Collections.Generic.List[string]
    $sentences.Add((Expand-Template -Text $script:SummaryTemplate.opening.$style -Values $values))

    $citations = New-Object System.Collections.Generic.List[object]
    foreach ($document in $visible) {
        $sentences.Add((Expand-Template -Text $script:SummaryTemplate.sentencePattern -Values @{
                    title      = $document.title
                    excerpt    = $document.excerpt
                    documentId = $document.documentId
                }))
        $citations.Add((New-Citation -Document $document -Score ([math]::Round(5.0 - (0.37 * $citations.Count), 3))))
    }

    if ($visible.Count -eq 0) {
        $sentences.Add((Expand-Template -Text $script:SummaryTemplate.noDocumentsNotice -Values $values))
    }
    if ($withheld -gt 0) {
        $sentences.Add((Expand-Template -Text $script:SummaryTemplate.withheldNotice -Values $values))
    }
    $sentences.Add($script:SummaryTemplate.closing)

    $payload = [ordered]@{
        summaryId           = $script:SummaryTemplate.summaryIdPrefix + (Get-ShortNumber -Text "$productId|$($Request.Role)|$style")
        productId           = $productId
        style               = $style
        summary             = ($sentences -join ' ')
        citations           = $citations.ToArray()
        documentsConsidered = $visible.Count
        documentsWithheld   = $withheld
        callerRole          = $Request.Role
        model               = $script:SummaryTemplate.model
        usage               = [ordered]@{
            promptTokens     = $promptTokens
            completionTokens = $completionTokens
            totalTokens      = $totalTokens
        }
        safety              = [ordered]@{
            status            = 'allowed'
            categoriesChecked = @($script:SummaryTemplate.safetyCategoriesChecked)
        }
        humanReviewRequired = $true
        syntheticData       = $true
        disclaimer          = $script:SummaryTemplate.disclaimer
    }

    return New-Response -Status 200 -Payload $payload -Headers @{
        'X-Demo-Caller-Role'            = $Request.Role
        'X-Demo-Tokens-Consumed'        = "$totalTokens"
        'X-Demo-Remaining-Tokens'       = "$($Request.TokenUsage.Remaining)"
        'X-Demo-Safety'                 = 'allowed'
        'X-Demo-Human-Review-Required'  = 'true'
    }
}

function Invoke-CreateResearch {
    param([Parameter(Mandatory)][hashtable]$Request)

    $guard = Invoke-GatewayGuard -Request $Request -Limit $AssistantCallLimit
    if ($null -ne $guard) { return $guard }

    $bodyResult = Read-JsonBody -Request $Request -AllowedProperties @(
        'question', 'productId', 'top', 'maxTokens', 'requireCitations', 'bypassCache'
    )
    if (-not $bodyResult.Ok) { return $bodyResult.Response }
    $body = $bodyResult.Value

    $question = [string](Get-Value -Object $body -Name 'question' -Default '')
    if ($question.Length -lt 5 -or $question.Length -gt 500) {
        return New-ErrorResponse -Code 'validation_failed' -CorrelationId $Request.CorrelationId `
            -Message 'The question property must contain between 5 and 500 characters.' -Target 'question' `
            -Details (New-ErrorDetail -Field 'question' -Issue 'length' -Expected '5..500' -Received "$($question.Length)")
    }

    $top = Test-IntegerRange -Request $Request -Name 'top' -Value (Get-Value -Object $body -Name 'top') -Minimum 1 -Maximum 10 -Default 5
    if (-not $top.Ok) { return $top.Response }
    $maxTokens = Test-IntegerRange -Request $Request -Name 'maxTokens' -Value (Get-Value -Object $body -Name 'maxTokens') -Minimum 50 -Maximum 1200 -Default 600
    if (-not $maxTokens.Ok) { return $maxTokens.Response }

    $requireCitations = [bool](Get-Value -Object $body -Name 'requireCitations' -Default $true)
    $bypassCache = [bool](Get-Value -Object $body -Name 'bypassCache' -Default $false)

    $productId = [string](Get-Value -Object $body -Name 'productId' -Default '')
    if ($productId) {
        $format = Test-ProductIdFormat -Request $Request -ProductId $productId
        if (-not $format.Ok) { return $format.Response }
        if (-not $script:ProductIndex.ContainsKey($productId)) {
            return New-ErrorResponse -Code 'not_found' -CorrelationId $Request.CorrelationId `
                -Message "No synthetic product matches $productId." -Target $productId
        }
    }

    if ($Request.Force -eq 'content-safety' -or (Test-BlockedContent -Text $question)) {
        return New-ErrorResponse -Code 'content_safety_blocked' -CorrelationId $Request.CorrelationId `
            -Target 'question' `
            -Details (New-ErrorDetail -Field 'promptShield' -Issue 'jailbreak' -Expected 'false' -Received 'true') `
            -Headers @{ 'X-Demo-Safety' = 'blocked'; 'X-Demo-Caller-Role' = $Request.Role }
    }

    $ranked = Get-RankedDocuments -Role $Request.Role -Query $question -ProductId $productId -Top $top.Value

    if ($ranked.Matches.Count -eq 0 -and $requireCitations) {
        return New-ErrorResponse -Code 'invalid_request' -CorrelationId $Request.CorrelationId `
            -Message 'The synthetic document set does not support this question and requireCitations is true.' `
            -Target 'question' `
            -Details (New-ErrorDetail -Field 'groundingCoverage' -Issue 'belowThreshold' -Expected ">= $($script:ResearchTemplate.groundingThreshold)" -Received '0') `
            -Headers @{ 'X-Demo-Caller-Role' = $Request.Role; 'X-Demo-Grounding-Coverage' = '0' }
    }

    $promptTokens = 140 + ($question.Length * 2) + ($ranked.Matches.Count * 210)
    $completionTokens = [math]::Min($maxTokens.Value, 80 + ($ranked.Matches.Count * 50))
    $totalTokens = $promptTokens + $completionTokens

    $budget = Test-TokenBudget -Request $Request -Tokens $totalTokens
    if ($null -ne $budget) { return $budget }

    $values = @{
        documentCount = $ranked.Matches.Count
        role          = $Request.Role
        withheldCount = $ranked.WithheldCount
    }

    $sentences = New-Object System.Collections.Generic.List[string]
    $sentences.Add((Expand-Template -Text $script:ResearchTemplate.opening -Values $values))

    $citations = New-Object System.Collections.Generic.List[object]
    foreach ($match in $ranked.Matches) {
        $sentences.Add((Expand-Template -Text $script:ResearchTemplate.sentencePattern -Values @{
                    title      = $match.Document.title
                    excerpt    = $match.Document.excerpt
                    documentId = $match.Document.documentId
                }))
        $citations.Add((New-Citation -Document $match.Document -Score $match.Score))
    }

    if ($ranked.WithheldCount -gt 0) {
        $sentences.Add((Expand-Template -Text $script:ResearchTemplate.withheldNotice -Values $values))
    }
    $sentences.Add($script:ResearchTemplate.closing)

    $coverage = if ($citations.Count -gt 0) { 1 } else { 0 }
    $cacheKey = 'research-' + (Get-ShortHash -Text "$($Request.Role)|$($question.ToLowerInvariant())|$productId|$($top.Value)")

    $cacheStatus = 'MISS'
    if ($bypassCache) {
        $cacheStatus = 'BYPASS'
    }
    elseif ($script:ResponseCache.ContainsKey($cacheKey)) {
        $entry = $script:ResponseCache[$cacheKey]
        if ($entry.ExpiresAt -gt (Get-Date)) { $cacheStatus = 'HIT' }
        else { $script:ResponseCache.Remove($cacheKey) }
    }
    if ($cacheStatus -eq 'MISS') {
        $script:ResponseCache[$cacheKey] = @{ ExpiresAt = (Get-Date).AddSeconds([int]$script:ResearchTemplate.cacheTtlSeconds) }
    }

    $payload = [ordered]@{
        answerId            = $script:ResearchTemplate.answerIdPrefix + (Get-ShortNumber -Text "$question|$($Request.Role)")
        question            = $question
        answer              = ($sentences -join ' ')
        citations           = $citations.ToArray()
        groundingCoverage   = $coverage
        documentsConsidered = $citations.Count
        documentsWithheld   = $ranked.WithheldCount
        unsupportedClaims   = @()
        callerRole          = $Request.Role
        model               = $script:ResearchTemplate.model
        usage               = [ordered]@{
            promptTokens     = $promptTokens
            completionTokens = $completionTokens
            totalTokens      = $totalTokens
        }
        cache               = [ordered]@{
            status     = $cacheStatus
            key        = $cacheKey
            ttlSeconds = [int]$script:ResearchTemplate.cacheTtlSeconds
        }
        safety              = [ordered]@{
            status            = 'allowed'
            categoriesChecked = @($script:ResearchTemplate.safetyCategoriesChecked)
        }
        humanReviewRequired = $true
        syntheticData       = $true
        disclaimer          = $script:ResearchTemplate.disclaimer
    }

    return New-Response -Status 200 -Payload $payload -Headers @{
        'X-Demo-Caller-Role'              = $Request.Role
        'X-Demo-Tokens-Consumed'          = "$totalTokens"
        'X-Demo-Remaining-Tokens'         = "$($Request.TokenUsage.Remaining)"
        'X-Demo-Safety'                   = 'allowed'
        'X-Demo-Grounding-Coverage'       = "$coverage"
        'X-Demo-Grounding-Filter-Applied' = 'true'
        'X-Demo-Human-Review-Required'    = 'true'
        'X-Demo-Cache'                    = $cacheStatus
    }
}

function Invoke-CreateSafetyReview {
    param([Parameter(Mandatory)][hashtable]$Request)

    $guard = Invoke-GatewayGuard -Request $Request -Limit $AssistantCallLimit
    if ($null -ne $guard) { return $guard }

    $bodyResult = Read-JsonBody -Request $Request -AllowedProperties @('text')
    if (-not $bodyResult.Ok) { return $bodyResult.Response }
    $body = $bodyResult.Value

    $text = [string](Get-Value -Object $body -Name 'text' -Default '')
    if ($text.Length -lt 1 -or $text.Length -gt 2000) {
        return New-ErrorResponse -Code 'validation_failed' -CorrelationId $Request.CorrelationId `
            -Message 'The text property must contain between 1 and 2000 characters.' -Target 'text' `
            -Details (New-ErrorDetail -Field 'text' -Issue 'length' -Expected '1..2000' -Received "$($text.Length)")
    }

    $blocked = ($Request.Force -eq 'content-safety') -or (Test-BlockedContent -Text $text)
    $verdict = if ($blocked) { $script:SafetyCatalog.verdicts.blocked } else { $script:SafetyCatalog.verdicts.allowed }

    $payload = [ordered]@{
        status            = $verdict.status
        categories        = @($verdict.categories)
        jailbreakDetected = [bool]$verdict.jailbreakDetected
        reason            = $verdict.reason
        correlationId     = $Request.CorrelationId
        syntheticData     = $true
    }

    return New-Response -Status 200 -Payload $payload -Headers @{
        'X-Demo-Caller-Role'    = $Request.Role
        'X-Demo-Safety' = $verdict.status
    }
}

function Invoke-ApiHealth {
    param([Parameter(Mandatory)][string]$ApiName)

    $payload = [ordered]@{
        status        = 'ok'
        api           = $ApiName
        version       = $script:ServerVersion
        revision      = $script:DefaultRevision
        mode          = 'fallback'
        checkedAt     = (Get-UtcStamp)
        syntheticData = $true
    }
    return New-Response -Status 200 -Payload $payload
}

function Invoke-ServerHealth {
    $uptime = [int]((Get-Date).ToUniversalTime() - $script:StartedAtUtc).TotalSeconds

    $payload = [ordered]@{
        status        = 'ok'
        server        = $script:ServerName
        mode          = 'fallback'
        version       = $script:ServerVersion
        revision      = $script:DefaultRevision
        port          = $Port
        processId     = $PID
        startedAt     = $script:StartedAtUtc.ToString('yyyy-MM-ddTHH:mm:ssZ')
        uptimeSeconds = $uptime
        dataLoaded    = [ordered]@{
            products  = $script:Products.Count
            documents = $script:Documents.Count
        }
        limits        = [ordered]@{
            callsPerWindow          = $CallLimit
            assistantCallsPerWindow = $AssistantCallLimit
            tokensPerWindow         = $TokenLimit
            windowSeconds           = $WindowSeconds
        }
        apimProducts  = @(
            [ordered]@{
                product      = 'internal'
                productId    = 'apim-demo-internal'
                subscription = 'apim-demo-internal-sub'
                apis         = @('products-api', 'document-search-api', 'ai-assistant-api')
            },
            [ordered]@{
                product      = 'partner'
                productId    = 'apim-demo-partner'
                subscription = 'apim-demo-partner-sub'
                apis         = @('products-api', 'document-search-api')
            }
        )
        syntheticData = $true
    }
    return New-Response -Status 200 -Payload $payload
}

# ------------------------------------------------------------------------------------
# Dispatch
# ------------------------------------------------------------------------------------

function Invoke-Route {
    param([Parameter(Mandatory)][hashtable]$Request)

    $method = $Request.Method
    $path = $Request.Path

    if ($method -eq 'GET' -and $path -eq '/health') { return Invoke-ServerHealth }
    if ($method -eq 'GET' -and $path -eq '/products/v1/health') { return Invoke-ApiHealth -ApiName 'products-api' }
    if ($method -eq 'GET' -and $path -eq '/documents/v1/health') { return Invoke-ApiHealth -ApiName 'document-search-api' }
    if ($method -eq 'GET' -and $path -eq '/assistant/v1/health') { return Invoke-ApiHealth -ApiName 'ai-assistant-api' }

    if ($method -eq 'POST' -and $path -eq '/control/reset') {
        $script:CallBuckets.Clear()
        $script:TokenBuckets.Clear()
        $script:ResponseCache.Clear()
        return New-Response -Status 200 -Payload ([ordered]@{
                status        = 'reset'
                message       = 'Rate limit counters, token counters, and the response cache were cleared.'
                syntheticData = $true
            })
    }

    if ($method -eq 'POST' -and $path -eq '/control/shutdown') {
        $script:StopRequested = $true
        return New-Response -Status 200 -Payload ([ordered]@{
                status        = 'stopping'
                processId     = $PID
                syntheticData = $true
            })
    }

    if ($method -eq 'GET' -and $path -eq '/products/v1/products') { return Invoke-ListProducts -Request $Request }
    if ($method -eq 'GET' -and $path -match '^/products/v1/products/([^/]+)$') {
        return Invoke-GetProduct -Request $Request -ProductId $Matches[1]
    }
    if ($method -eq 'GET' -and $path -match '^/products/v1/products/([^/]+)/documents$') {
        return Invoke-ListProductDocuments -Request $Request -ProductId $Matches[1]
    }

    if ($method -eq 'POST' -and $path -eq '/documents/v1/search') { return Invoke-SearchDocuments -Request $Request }
    if ($method -eq 'GET' -and $path -match '^/documents/v1/documents/([^/]+)$') {
        return Invoke-GetDocument -Request $Request -DocumentId $Matches[1]
    }

    if ($method -eq 'POST' -and $path -eq '/assistant/v1/summaries') { return Invoke-CreateSummary -Request $Request }
    if ($method -eq 'POST' -and $path -eq '/assistant/v1/research') { return Invoke-CreateResearch -Request $Request }
    if ($method -eq 'POST' -and $path -eq '/assistant/v1/safety-review') { return Invoke-CreateSafetyReview -Request $Request }

    return New-ErrorResponse -Code 'not_found' -CorrelationId $Request.CorrelationId `
        -Message "No operation matches $method $path." -Target $path
}

function Write-JsonResponse {
    param(
        [Parameter(Mandatory)]$Context,
        [Parameter(Mandatory)][int]$StatusCode,
        [Parameter(Mandatory)][AllowNull()]$Payload,
        [hashtable]$Headers = @{}
    )

    $json = $Payload | ConvertTo-Json -Depth 12
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
    $response = $Context.Response
    $response.StatusCode = $StatusCode
    $response.ContentType = 'application/json; charset=utf-8'

    foreach ($key in $Headers.Keys) {
        $response.Headers[$key] = [string]$Headers[$key]
    }

    $response.ContentLength64 = $bytes.Length
    $response.OutputStream.Write($bytes, 0, $bytes.Length)
    $response.OutputStream.Flush()
    $response.Close()
}

# ------------------------------------------------------------------------------------
# Listener
# ------------------------------------------------------------------------------------

$listener = New-Object System.Net.HttpListener
$prefix = "http://localhost:$Port/"
$listener.Prefixes.Add($prefix)

try {
    $listener.Start()
}
catch [System.Net.HttpListenerException] {
    Write-Host ''
    Write-Host 'FALLBACK SERVER FAILED TO START' -ForegroundColor Red
    Write-Host "  Prefix : $prefix"
    Write-Host "  Reason : $($_.Exception.Message)"
    Write-Host '  Fix    : choose another port with -Port, or stop the process that owns this port.'
    Write-Host ''
    throw
}

$stateDirectory = Split-Path -Path $StateFile -Parent
if (-not (Test-Path -LiteralPath $stateDirectory)) {
    New-Item -ItemType Directory -Path $stateDirectory -Force | Out-Null
}

$process = Get-Process -Id $PID
$processStartUtc = $process.StartTime.ToUniversalTime()
$state = [ordered]@{
    processId                = $PID
    processName              = $process.ProcessName
    processStartTimeUtc      = $processStartUtc.ToString('o')
    processStartTimeUtcTicks = $processStartUtc.Ticks
    port                     = $Port
    baseUrl                  = "http://localhost:$Port"
    healthUrl                = "http://localhost:$Port/health"
    startedAtUtc             = $script:StartedAtUtc.ToString('o')
    scriptPath               = $PSCommandPath
    syntheticData            = $true
}
$state | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $StateFile -Encoding UTF8

Write-Host ''
Write-Host '====================================================================' -ForegroundColor Cyan
Write-Host '  APIM DEMO FALLBACK SERVER' -ForegroundColor Cyan
Write-Host '====================================================================' -ForegroundColor Cyan
Write-Host "  Base URL   : http://localhost:$Port"
Write-Host "  Health     : http://localhost:$Port/health"
Write-Host "  Process id : $PID"
Write-Host "  Products   : $($script:Products.Count)"
Write-Host "  Documents  : $($script:Documents.Count)"
Write-Host "  Entitlement: internal (all APIs), partner (no AI Assistant)"
Write-Host "  Data       : SYNTHETIC ONLY"
Write-Host '  Stop with  : scripts\Start-Fallback.ps1 -Stop'
Write-Host '====================================================================' -ForegroundColor Cyan
Write-Host ''

try {
    while ($listener.IsListening -and -not $script:StopRequested) {
        $context = $listener.GetContext()
        $requestStart = Get-Date

        $status = 500
        $role = '-'
        $product = '-'
        $rawPath = $context.Request.Url.AbsolutePath
        $method = $context.Request.HttpMethod

        try {
            $revision = $script:DefaultRevision
            $path = $rawPath
            if ($path -match ';rev=([0-9]{1,3})') {
                $revision = $Matches[1]
                $path = $path -replace ';rev=[0-9]{1,3}', ''
            }

            $body = ''
            if ($context.Request.HasEntityBody) {
                $reader = New-Object System.IO.StreamReader($context.Request.InputStream, $context.Request.ContentEncoding)
                try { $body = $reader.ReadToEnd() } finally { $reader.Dispose() }
            }

            $request = New-RequestContext -Method $method -Path $path -Body $body `
                -Headers $context.Request.Headers -Query $context.Request.QueryString -Revision $revision

            $result = Invoke-Route -Request $request

            $headers = $result.Headers
            $headers['X-Api-Revision'] = $revision
            $headers['X-Api-Version'] = 'v1'
            $headers['X-Correlation-Id'] = $request.CorrelationId
            $headers['X-Demo-Synthetic-Data'] = 'true'
            $headers['X-Demo-Mode'] = 'fallback'
            if (-not $headers.ContainsKey('X-Demo-Product') -and $request.Product) { $headers['X-Demo-Product'] = $request.Product }

            $status = $result.Status
            if ($request.Role) { $role = $request.Role }
            if ($request.Product) { $product = $request.Product }

            Write-JsonResponse -Context $context -StatusCode $status -Payload $result.Payload -Headers $headers
        }
        catch [System.Net.HttpListenerException] {
            Write-Host "  client disconnected before the response completed: $($_.Exception.Message)" -ForegroundColor Yellow
        }
        catch [System.IO.IOException] {
            Write-Host "  response stream closed early: $($_.Exception.Message)" -ForegroundColor Yellow
        }
        catch {
            # A demonstration server must report a fault rather than terminate mid demo.
            # The fault is printed in full and returned to the caller, never swallowed.
            $status = 500
            Write-Host "  handler fault on $method $rawPath" -ForegroundColor Red
            Write-Host "  $($_.Exception.GetType().FullName): $($_.Exception.Message)" -ForegroundColor Red
            Write-Host "  $($_.ScriptStackTrace)" -ForegroundColor DarkGray

            $faultPayload = [ordered]@{
                error = [ordered]@{
                    code          = 'backend_unavailable'
                    message       = 'The fallback server failed to build a response. See the server console for the fault.'
                    correlationId = 'demo-fault'
                    syntheticData = $true
                }
            }

            try {
                Write-JsonResponse -Context $context -StatusCode 500 -Payload $faultPayload
            }
            catch [System.Net.HttpListenerException] {
                Write-Host "  fault response could not be written: $($_.Exception.Message)" -ForegroundColor DarkGray
            }
            catch [System.IO.IOException] {
                Write-Host "  fault response could not be written: $($_.Exception.Message)" -ForegroundColor DarkGray
            }
            catch [System.ObjectDisposedException] {
                Write-Host "  fault response could not be written: $($_.Exception.Message)" -ForegroundColor DarkGray
            }
        }

        if (-not $Quiet) {
            $elapsed = [int]((Get-Date) - $requestStart).TotalMilliseconds
            $color = if ($status -lt 400) { 'Green' } elseif ($status -lt 500) { 'Yellow' } else { 'Red' }
            Write-Host ("  {0,-6} {1,-46} {2}  role={3} product={4} {5}ms" -f $method, $rawPath, $status, $role, $product, $elapsed) -ForegroundColor $color
        }
    }
}
finally {
    if ($listener.IsListening) { $listener.Stop() }
    $listener.Close()
    if (Test-Path -LiteralPath $StateFile) { Remove-Item -LiteralPath $StateFile -Force }
    Write-Host ''
    Write-Host '  Fallback server stopped.' -ForegroundColor Cyan
}
