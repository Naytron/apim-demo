#Requires -Version 5.1
<#
.SYNOPSIS
    Creates the synthetic document index and uploads the demonstration documents.

.DESCRIPTION
    Uses a Microsoft Entra ID access token for the Azure AI Search data plane and the two
    least privilege roles that infra\modules\rbac.bicep grants to the seeding identity:

      Search Service Contributor        create and update the index definition
      Search Index Data Contributor     upload and merge the synthetic documents

    Admin keys and query keys are never requested, read, printed, or stored.

    The script joins product metadata onto each document, normalizes date only values to the
    form that Edm.DateTimeOffset fields require, and uploads with mergeOrUpload so that
    repeated runs are idempotent.

.PARAMETER ConfigPath
    Path to a configuration file. Defaults to scripts\demo-config.local.json.

.PARAMETER SearchServiceName
    Overrides the search service name from deployment state or configuration.

.PARAMETER IndexName
    Overrides the index name from configuration.

.PARAMETER SearchApiVersion
    Azure AI Search REST API version. Default 2024-07-01.

.PARAMETER RecreateIndex
    Delete and recreate the index before uploading. Use when the index schema changed.

.EXAMPLE
    .\Seed-Search.ps1

.EXAMPLE
    .\Seed-Search.ps1 -RecreateIndex -WhatIf

.NOTES
    Grant the seeding identity Search Service Contributor for index management and Search
    Index Data Contributor for document upload on the search service before running this
    script. infra\modules\rbac.bicep creates both when seedPrincipalId is supplied. Role
    assignments can take a few minutes to take effect.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$ConfigPath,
    [string]$SearchServiceName,
    [string]$IndexName,
    [string]$SearchApiVersion = '2024-07-01',
    [switch]$RecreateIndex
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path -Path $PSScriptRoot -ChildPath 'lib\ApimDemo.Common.psm1') -Force

Write-DemoBanner -Title 'APIM Demo search seeding' -Subtitle 'Entra token and data plane role. No admin key is used.'

$config = Get-DemoConfig -Path $ConfigPath
$root = Get-DemoRoot
$deploymentState = Read-DemoState -Name 'deployment'

if (-not $SearchServiceName) {
    $SearchServiceName = if ($null -ne $deploymentState -and $deploymentState.PSObject.Properties['searchName']) {
        [string]$deploymentState.searchName
    }
    else {
        [string]$config.search.serviceName
    }
}
if (-not $IndexName) { $IndexName = [string]$config.search.indexName }

$subscriptionId = [string]$config.azure.subscriptionId
if ($null -ne $deploymentState -and $deploymentState.PSObject.Properties['subscriptionId']) {
    $subscriptionId = [string]$deploymentState.subscriptionId
}
$resourceGroupName = [string]$config.azure.resourceGroupName
if ($null -ne $deploymentState -and $deploymentState.PSObject.Properties['resourceGroupName']) {
    $resourceGroupName = [string]$deploymentState.resourceGroupName
}

$endpoint = "https://$SearchServiceName.search.windows.net"
$totalSteps = 6

Write-DemoItem -Label 'Search service' -Value $SearchServiceName
Write-DemoItem -Label 'Endpoint' -Value $endpoint
Write-DemoItem -Label 'Index' -Value $IndexName
Write-DemoItem -Label 'API version' -Value $SearchApiVersion
Write-DemoItem -Label 'Authentication' -Value 'Microsoft Entra ID access token'

Assert-DemoTool -Name 'az' -InstallGuidance 'Install the Azure CLI from https://learn.microsoft.com/cli/azure/install-azure-cli'

# ------------------------------------------------------------------------------------
Write-DemoStep -Number 1 -Total $totalSteps -Text 'Confirm data plane authorization'
# ------------------------------------------------------------------------------------

$searchScope = "/subscriptions/$subscriptionId/resourceGroups/$resourceGroupName/providers/Microsoft.Search/searchServices/$SearchServiceName"

$authOptions = Invoke-AzCommand -Arguments @(
    'search', 'service', 'show', '--name', $SearchServiceName,
    '--resource-group', $resourceGroupName, '--subscription', $subscriptionId, '-o', 'json'
) -AllowFailure -Quiet

if ($authOptions.Ok -and $null -ne $authOptions.Value) {
    $localAuthDisabled = $false
    if ($authOptions.Value.PSObject.Properties['disableLocalAuth']) {
        $localAuthDisabled = [bool]$authOptions.Value.disableLocalAuth
    }
    if ($localAuthDisabled) {
        Write-DemoOk 'Local authentication is disabled on the search service, so only Entra tokens are accepted.'
    }
    else {
        Write-DemoWarn 'Local authentication is still enabled on the search service.'
        Write-DemoInfo 'This script does not use keys either way. Disable local authentication for the strongest posture.'
    }
}
else {
    Write-DemoWarn 'The search service could not be read from the management plane. Continuing with the data plane check only.'
}

$signedInObjectId = Invoke-AzCommand -Arguments @('ad', 'signed-in-user', 'show', '--query', 'id', '-o', 'tsv') -AllowFailure -Raw -Quiet
if ($signedInObjectId.Ok -and $signedInObjectId.Output.Trim()) {
    $assignments = Invoke-AzCommand -Arguments @(
        'role', 'assignment', 'list', '--assignee', $signedInObjectId.Output.Trim(),
        '--scope', $searchScope, '--include-inherited',
        '--query', '[].roleDefinitionName', '-o', 'json'
    ) -AllowFailure -Quiet

    $roleNames = @()
    if ($assignments.Ok -and $null -ne $assignments.Value) { $roleNames = @($assignments.Value) }

    # Index management and document upload are two different data plane rights.
    $requiredRoles = @(
        @{ Name = 'Search Service Contributor'; Purpose = 'create and update the index definition' },
        @{ Name = 'Search Index Data Contributor'; Purpose = 'upload and merge the synthetic documents' }
    )

    if ($roleNames -contains 'Owner') {
        Write-DemoOk 'Owner is present, which covers index management and document upload.'
    }
    else {
        foreach ($required in $requiredRoles) {
            if ($roleNames -contains $required.Name) {
                Write-DemoOk ("{0} is present, which allows the script to {1}." -f $required.Name, $required.Purpose)
            }
            else {
                Write-DemoWarn ("{0} was not found. It is needed to {1}." -f $required.Name, $required.Purpose)
                Write-DemoInfo ("Grant it with: az role assignment create --role ""{0}"" --assignee {1} --scope {2}" -f `
                        $required.Name, $signedInObjectId.Output.Trim(), $searchScope)
            }
        }
        if ($roleNames.Count -gt 0) {
            Write-DemoInfo ('Roles seen at this scope: ' + ($roleNames -join ', '))
        }
    }
}
else {
    Write-DemoWarn 'The signed in object id could not be read, so the role check was skipped.'
}

# ------------------------------------------------------------------------------------
Write-DemoStep -Number 2 -Total $totalSteps -Text 'Acquire a data plane token'
# ------------------------------------------------------------------------------------

$tokenResult = Invoke-AzCommand -Arguments @(
    'account', 'get-access-token', '--resource', 'https://search.azure.com',
    '--query', 'accessToken', '-o', 'tsv'
) -AllowFailure -Raw -Quiet

if (-not $tokenResult.Ok -or -not $tokenResult.Output.Trim()) {
    Stop-DemoWithError -Message 'A search data plane token could not be acquired.' `
        -Guidance 'Run: az login --tenant <tenant-id>'
}

$searchToken = $tokenResult.Output.Trim()
Write-DemoOk 'Access token acquired. The token value is not displayed or stored.'

# ------------------------------------------------------------------------------------
Write-DemoStep -Number 3 -Total $totalSteps -Text 'Load synthetic data'
# ------------------------------------------------------------------------------------

$indexDefinitionPath = Join-Path -Path $root -ChildPath 'data\search-index.json'
$productsPath = Join-Path -Path $root -ChildPath 'data\products.json'
$documentsPath = Join-Path -Path $root -ChildPath 'data\documents.json'

foreach ($path in @($indexDefinitionPath, $productsPath, $documentsPath)) {
    if (-not (Test-Path -LiteralPath $path)) {
        Stop-DemoWithError -Message ("Required data file not found: {0}" -f $path) -Guidance 'Restore the data folder before seeding.'
    }
}

$indexDefinition = Get-Content -LiteralPath $indexDefinitionPath -Raw -Encoding UTF8 | ConvertFrom-Json
$indexDefinition.name = $IndexName

$products = @((Get-Content -LiteralPath $productsPath -Raw -Encoding UTF8 | ConvertFrom-Json).products)
$documents = @((Get-Content -LiteralPath $documentsPath -Raw -Encoding UTF8 | ConvertFrom-Json).documents)

$productIndex = @{}
foreach ($product in $products) { $productIndex[[string]$product.productId] = $product }

Write-DemoItem -Label 'Products loaded' -Value "$($products.Count)"
Write-DemoItem -Label 'Documents loaded' -Value "$($documents.Count)"

$uploadDocuments = New-Object System.Collections.Generic.List[object]
foreach ($document in $documents) {
    $parentProduct = $null
    if ($productIndex.ContainsKey([string]$document.productId)) { $parentProduct = $productIndex[[string]$document.productId] }

    $uploadDocuments.Add([ordered]@{
            '@search.action' = 'mergeOrUpload'
            documentId       = [string]$document.documentId
            productId        = [string]$document.productId
            productName      = if ($null -ne $parentProduct) { [string]$parentProduct.name } else { '' }
            lifecycleStatus  = if ($null -ne $parentProduct) { [string]$parentProduct.lifecycleStatus } else { '' }
            title            = [string]$document.title
            excerpt          = [string]$document.excerpt
            content          = [string]$document.content
            documentType     = [string]$document.documentType
            source           = [string]$document.source
            owner            = [string]$document.owner
            classification   = [string]$document.classification
            accessLevel      = [int]$document.accessLevel
            allowedRoles     = @($document.allowedRoles)
            partnerShared    = if ($null -ne $parentProduct) { [bool]$parentProduct.partnerShared } else { $false }
            publishedDate    = (ConvertTo-SearchDateTime -Value ([string]$document.publishedDate))
            ingestedDate     = (ConvertTo-SearchDateTime -Value ([string]$document.ingestedDate))
            reviewDate       = (ConvertTo-SearchDateTime -Value ([string]$document.reviewDate))
            pageCount        = [int]$document.pageCount
            language         = [string]$document.language
            tags             = @($document.tags)
            syntheticData    = $true
            syntheticMarker  = 'SYNTHETIC-DEMO-DATA'
        })
}

Write-DemoOk ("Prepared {0} synthetic documents for upload." -f $uploadDocuments.Count)

# ------------------------------------------------------------------------------------
Write-DemoStep -Number 4 -Total $totalSteps -Text 'Create or update the index'
# ------------------------------------------------------------------------------------

$indexUri = "$endpoint/indexes/$IndexName" + "?api-version=$SearchApiVersion"

if ($RecreateIndex) {
    if ($PSCmdlet.ShouldProcess($IndexName, 'Delete the existing index')) {
        $deleted = Invoke-DemoRequest -Method DELETE -Uri $indexUri -Token $searchToken
        if ($deleted.StatusCode -eq 204 -or $deleted.StatusCode -eq 404) {
            Write-DemoOk 'Existing index removed or absent.'
        }
        else {
            Stop-DemoWithError -Message ("The index could not be deleted. Status {0}." -f $deleted.StatusCode) -Guidance $deleted.Content
        }
    }
}

if ($PSCmdlet.ShouldProcess($IndexName, 'Create or update the index definition')) {
    $indexBody = $indexDefinition | ConvertTo-Json -Depth 20
    $created = Invoke-DemoRequest -Method PUT -Uri $indexUri -Token $searchToken -Body $indexBody `
        -Headers @{ 'Prefer' = 'return=representation' }

    if ($created.StatusCode -eq 200 -or $created.StatusCode -eq 201) {
        Write-DemoOk ("Index {0} is present with the expected schema." -f $IndexName)
    }
    elseif ($created.StatusCode -eq 403) {
        Stop-DemoWithError -Message 'The search service refused the request with 403.' `
            -Guidance 'Assign Search Service Contributor for index management and Search Index Data Contributor for document upload to the signed in identity on the search service, then wait a few minutes for the assignments to take effect.'
    }
    else {
        Stop-DemoWithError -Message ("The index could not be created. Status {0}." -f $created.StatusCode) -Guidance $created.Content
    }
}

# ------------------------------------------------------------------------------------
Write-DemoStep -Number 5 -Total $totalSteps -Text 'Upload synthetic documents'
# ------------------------------------------------------------------------------------

$uploadedCount = 0

if ($PSCmdlet.ShouldProcess($IndexName, ("Upload {0} synthetic documents" -f $uploadDocuments.Count))) {
    $batchSize = 50
    for ($offset = 0; $offset -lt $uploadDocuments.Count; $offset += $batchSize) {
        $batch = New-Object System.Collections.Generic.List[object]
        for ($index = $offset; $index -lt [Math]::Min($offset + $batchSize, $uploadDocuments.Count); $index++) {
            $batch.Add($uploadDocuments[$index])
        }

        $payload = [ordered]@{ value = $batch.ToArray() } | ConvertTo-Json -Depth 20
        $uploadUri = "$endpoint/indexes/$IndexName/docs/index" + "?api-version=$SearchApiVersion"
        $uploaded = Invoke-DemoRequest -Method POST -Uri $uploadUri -Token $searchToken -Body $payload

        if ($uploaded.StatusCode -eq 200 -or $uploaded.StatusCode -eq 207) {
            $failures = @()
            if ($null -ne $uploaded.Json -and $uploaded.Json.PSObject.Properties['value']) {
                $failures = @($uploaded.Json.value | Where-Object { -not $_.status })
            }
            if ($failures.Count -gt 0) {
                Stop-DemoWithError -Message ("{0} documents were rejected by the index." -f $failures.Count) `
                    -Guidance ($failures | ConvertTo-Json -Depth 5)
            }
            $uploadedCount += $batch.Count
            Write-DemoOk ("Uploaded {0} of {1} documents." -f $uploadedCount, $uploadDocuments.Count)
        }
        else {
            Stop-DemoWithError -Message ("The upload failed with status {0}." -f $uploaded.StatusCode) -Guidance $uploaded.Content
        }
    }
}

# ------------------------------------------------------------------------------------
Write-DemoStep -Number 6 -Total $totalSteps -Text 'Verify'
# ------------------------------------------------------------------------------------

$indexedCount = -1
if (-not $WhatIfPreference) {
    Start-Sleep -Seconds 3
    $countUri = "$endpoint/indexes/$IndexName/docs/" + '$count' + "?api-version=$SearchApiVersion"
    $countResponse = Invoke-DemoRequest -Method GET -Uri $countUri -Token $searchToken

    if ($countResponse.StatusCode -eq 200) {
        $indexedCount = [int]($countResponse.Content.Trim().Trim([char]0xFEFF))
        Write-DemoItem -Label 'Documents in index' -Value "$indexedCount"
        if ($indexedCount -ge $uploadDocuments.Count) {
            Write-DemoOk 'Every synthetic document is queryable.'
        }
        else {
            Write-DemoWarn 'The index count is lower than the upload count. Indexing may still be in progress.'
        }
    }
    else {
        Write-DemoWarn ("The document count could not be read. Status {0}." -f $countResponse.StatusCode)
    }
}

$state = [ordered]@{
    generatedAtUtc    = (Get-Date).ToUniversalTime().ToString('o')
    searchServiceName = $SearchServiceName
    endpoint          = $endpoint
    indexName         = $IndexName
    apiVersion        = $SearchApiVersion
    documentsUploaded = $uploadedCount
    documentsInIndex  = $indexedCount
    authentication    = 'Microsoft Entra ID access token with Search Service Contributor for the index and Search Index Data Contributor for the documents'
    adminKeyUsed      = $false
    syntheticDataOnly = $true
}
Save-DemoState -Name 'search' -Data $state | Out-Null

Write-Host ''
Write-DemoOk 'Search seeding complete.'
Write-DemoInfo 'Next: .\Test-Demo.ps1'
Write-Host ''
