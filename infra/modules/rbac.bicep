/*
  Azure API Management demonstration - role assignment module.

  Every backend call in this package is authorized by an Azure RBAC role assignment against the
  API Management system assigned managed identity. There is no shared key, no connection string,
  and no client secret anywhere in the gateway, the clients, or the repository. Backend access
  can be revoked centrally by removing one assignment, with no credential redistribution.

  Least privilege choices, and why
    Search Index Data Reader          Read documents from the product document index.
                                      Deliberately not Search Index Data Contributor, because the
                                      gateway never writes to the index.
    Cognitive Services OpenAI User    Call chat completions on the Foundry account. Deliberately
                                      not Cognitive Services OpenAI Contributor, because the
                                      gateway never creates or changes deployments.
    Cognitive Services User           Call the Azure AI Content Safety analysis endpoints used by
                                      the llm-content-safety policy.
    Monitoring Metrics Publisher      Send custom token metrics to Application Insights with the
                                      gateway identity rather than an instrumentation key.

  Seeding identity
    The presenter identity is granted Search Index Data Contributor so that the synthetic index
    can be seeded with a user identity rather than an admin key, and Search Service Contributor
    so that the index definition itself can be created. Both are optional and are skipped when
    no principal id is supplied.

  Built in role definition identifiers used here
    Search Index Data Reader        1407120a-92aa-4202-b7e9-c0e197c71c8f
    Search Index Data Contributor   8ebe5a00-799e-43f5-93ac-243d3dce84a7
    Search Service Contributor      7ca78c08-252a-4471-8644-bb5ff32d4ba0
    Cognitive Services OpenAI User  5e0bd9bd-7b93-4f28-af87-19fc36ad61bd
    Cognitive Services User         a97b65f3-24c7-4388-baec-2e87135dc908
    Monitoring Metrics Publisher    3913510d-42f4-4e42-8a64-420c390055eb
*/

@description('Principal id of the API Management system assigned managed identity.')
param apimPrincipalId string

@description('Name of the Azure AI Search service.')
param searchServiceName string

@description('Name of the Microsoft Foundry account.')
param foundryAccountName string

@description('Name of the Azure AI Content Safety account. Empty when a dedicated account was not deployed.')
param contentSafetyAccountName string = ''

@description('Name of the Application Insights component.')
param applicationInsightsName string

@description('Object id of the presenter identity that seeds the synthetic index. Empty skips the seeding assignments.')
param seedPrincipalId string = ''

@description('Principal type of the seeding identity.')
@allowed([
  'User'
  'Group'
  'ServicePrincipal'
])
param seedPrincipalType string = 'User'

@description('Also grant the seeding identity permission to create and manage the index definition.')
param grantSeedPrincipalIndexManagement bool = true

var searchIndexDataReaderRoleId = '1407120a-92aa-4202-b7e9-c0e197c71c8f'
var searchIndexDataContributorRoleId = '8ebe5a00-799e-43f5-93ac-243d3dce84a7'
var searchServiceContributorRoleId = '7ca78c08-252a-4471-8644-bb5ff32d4ba0'
var cognitiveServicesOpenAiUserRoleId = '5e0bd9bd-7b93-4f28-af87-19fc36ad61bd'
var cognitiveServicesUserRoleId = 'a97b65f3-24c7-4388-baec-2e87135dc908'
var monitoringMetricsPublisherRoleId = '3913510d-42f4-4e42-8a64-420c390055eb'

resource searchService 'Microsoft.Search/searchServices@2025-05-01' existing = {
  name: searchServiceName
}

resource foundryAccount 'Microsoft.CognitiveServices/accounts@2025-06-01' existing = {
  name: foundryAccountName
}

resource contentSafetyAccount 'Microsoft.CognitiveServices/accounts@2025-06-01' existing = if (!empty(contentSafetyAccountName)) {
  name: empty(contentSafetyAccountName) ? foundryAccountName : contentSafetyAccountName
}

resource applicationInsights 'Microsoft.Insights/components@2020-02-02' existing = {
  name: applicationInsightsName
}

resource apimSearchReader 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: searchService
  name: guid(searchService.id, apimPrincipalId, searchIndexDataReaderRoleId)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', searchIndexDataReaderRoleId)
    principalId: apimPrincipalId
    principalType: 'ServicePrincipal'
    description: 'API Management reads synthetic product documents. Read only by design.'
  }
}

resource apimFoundryUser 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: foundryAccount
  name: guid(foundryAccount.id, apimPrincipalId, cognitiveServicesOpenAiUserRoleId)
  properties: {
    roleDefinitionId: subscriptionResourceId(
      'Microsoft.Authorization/roleDefinitions',
      cognitiveServicesOpenAiUserRoleId
    )
    principalId: apimPrincipalId
    principalType: 'ServicePrincipal'
    description: 'API Management calls the chat model deployment. It cannot create or change deployments.'
  }
}

resource apimContentSafetyUser 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (!empty(contentSafetyAccountName)) {
  scope: contentSafetyAccount
  name: guid(
    resourceId('Microsoft.CognitiveServices/accounts', empty(contentSafetyAccountName) ? foundryAccountName : contentSafetyAccountName),
    apimPrincipalId,
    cognitiveServicesUserRoleId
  )
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', cognitiveServicesUserRoleId)
    principalId: apimPrincipalId
    principalType: 'ServicePrincipal'
    description: 'API Management submits requests to Azure AI Content Safety for the llm-content-safety policy.'
  }
}

// When no dedicated Content Safety account is deployed, the llm-content-safety backend points at
// the Foundry account, which also serves the Content Safety analysis routes. Cognitive Services
// OpenAI User covers the chat completions route only, so without this assignment the content
// safety call would be rejected with 403 at run time. This closes that path.
resource apimFoundryContentSafetyUser 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (empty(contentSafetyAccountName)) {
  scope: foundryAccount
  name: guid(foundryAccount.id, apimPrincipalId, cognitiveServicesUserRoleId)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', cognitiveServicesUserRoleId)
    principalId: apimPrincipalId
    principalType: 'ServicePrincipal'
    description: 'API Management submits content safety requests to the Foundry account when no dedicated Azure AI Content Safety account is deployed.'
  }
}

resource apimMetricsPublisher 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: applicationInsights
  name: guid(applicationInsights.id, apimPrincipalId, monitoringMetricsPublisherRoleId)
  properties: {
    roleDefinitionId: subscriptionResourceId(
      'Microsoft.Authorization/roleDefinitions',
      monitoringMetricsPublisherRoleId
    )
    principalId: apimPrincipalId
    principalType: 'ServicePrincipal'
    description: 'API Management publishes gateway and token metrics with its managed identity instead of an instrumentation key.'
  }
}

resource seedSearchDataContributor 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (!empty(seedPrincipalId)) {
  scope: searchService
  name: guid(searchService.id, seedPrincipalId, searchIndexDataContributorRoleId)
  properties: {
    roleDefinitionId: subscriptionResourceId(
      'Microsoft.Authorization/roleDefinitions',
      searchIndexDataContributorRoleId
    )
    principalId: seedPrincipalId
    principalType: seedPrincipalType
    description: 'Presenter identity seeds the synthetic product documents with a user identity rather than an admin key.'
  }
}

resource seedSearchServiceContributor 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (!empty(seedPrincipalId) && grantSeedPrincipalIndexManagement) {
  scope: searchService
  name: guid(searchService.id, seedPrincipalId, searchServiceContributorRoleId)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', searchServiceContributorRoleId)
    principalId: seedPrincipalId
    principalType: seedPrincipalType
    description: 'Presenter identity creates the synthetic index definition. Required because index creation is a control plane operation.'
  }
}

@description('Summary of the role assignments that were created.')
output roleAssignmentSummary array = union(
  [
    'Search Index Data Reader on ${searchServiceName} for the API Management identity'
    'Cognitive Services OpenAI User on ${foundryAccountName} for the API Management identity'
    'Monitoring Metrics Publisher on ${applicationInsightsName} for the API Management identity'
  ],
  empty(contentSafetyAccountName)
    ? [ 'Cognitive Services User on ${foundryAccountName} for the API Management identity, covering content safety calls because no dedicated account was deployed' ]
    : [ 'Cognitive Services User on ${contentSafetyAccountName} for the API Management identity' ],
  empty(seedPrincipalId) ? [] : [ 'Search Index Data Contributor on ${searchServiceName} for the seeding identity' ],
  (!empty(seedPrincipalId) && grantSeedPrincipalIndexManagement)
    ? [ 'Search Service Contributor on ${searchServiceName} for the seeding identity' ]
    : []
)
