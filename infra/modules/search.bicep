/*
  Azure API Management demonstration - Azure AI Search module.

  Holds the synthetic product document index described by data\search-index.json.

  Security posture
    Local API keys are disabled. Every caller, including API Management and the presenter
    seeding script, authenticates with Microsoft Entra ID and is authorized by an Azure RBAC
    role assignment. There is no admin key or query key anywhere in this package.

  Contract note
    properties.authOptions must not be set when properties.disableLocalAuth is true.
*/

@description('Azure region for the search service.')
param location string

@description('Globally unique name of the search service. Lower case letters, digits, and dashes.')
@minLength(2)
@maxLength(60)
param searchServiceName string

@description('Search service SKU. basic is sufficient for the synthetic demonstration index.')
@allowed([
  'free'
  'basic'
  'standard'
  'standard2'
  'standard3'
])
param skuName string = 'basic'

@description('Replica count. One replica is sufficient for a demonstration.')
@minValue(1)
@maxValue(12)
param replicaCount int = 1

@description('Partition count.')
@allowed([
  1
  2
  3
  4
  6
  12
])
param partitionCount int = 1

@description('Semantic ranker plan. Set to disabled to remove the semantic ranking dependency.')
@allowed([
  'disabled'
  'free'
  'standard'
])
param semanticSearch string = 'free'

@description('Public network access for the data plane. The secure network profile keeps this enabled while the index is seeded from an operator workstation, then it can be disabled.')
@allowed([
  'enabled'
  'disabled'
])
param publicNetworkAccess string = 'enabled'

@description('Resource tags.')
param tags object = {}

resource searchService 'Microsoft.Search/searchServices@2025-05-01' = {
  name: searchServiceName
  location: location
  tags: tags
  sku: {
    name: skuName
  }
  properties: {
    replicaCount: replicaCount
    partitionCount: partitionCount
    hostingMode: 'Default'
    semanticSearch: semanticSearch
    publicNetworkAccess: publicNetworkAccess
    disableLocalAuth: true
    networkRuleSet: {
      bypass: 'AzureServices'
      ipRules: []
    }
  }
}

@description('Resource id of the search service.')
output searchServiceId string = searchService.id

@description('Name of the search service.')
output searchServiceName string = searchService.name

@description('Data plane endpoint of the search service.')
output searchEndpoint string = 'https://${searchService.name}.search.windows.net'
