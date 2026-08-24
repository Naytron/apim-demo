/*
  Azure API Management demonstration - deployment entry point.

  Scope
    Subscription. The template creates the resource group and then deploys the workload into it,
    so a presenter can run one command and does not have to create anything by hand first. An
    operator who already has a governed resource group can deploy modules\workload.bicep
    directly at resource group scope instead.

  Profiles
    infra\balanced.bicepparam        Public endpoints with identity and Azure RBAC. This is the
                                     default demonstration profile.
    infra\secure-network.bicepparam  Adds virtual network integration, private endpoints, and
                                     private DNS where they are supported, without changing the
                                     application contract, the policies, or the identity model.

  What this template does not do
    It does not create Microsoft Entra application registrations. Those are created outside the
    template by the identity script, and the tenant id, client id, and audience arrive here as
    non secret named value placeholders.

    It does not create the Azure AI Search index or load documents. Seeding runs after
    deployment with the presenter identity and a role assignment, not with an admin key.

    It emits no key, no connection string, and no API Management subscription key.

  Deployment
    az deployment sub create ^
      --name apim-demo ^
      --location <region> ^
      --template-file infra\main.bicep ^
      --parameters infra\balanced.bicepparam
*/

targetScope = 'subscription'

metadata description = 'Azure API Management and AI gateway demonstration. Synthetic product catalog data only.'

// ------------------------------------------------------------------------------------------
// Placement
// ------------------------------------------------------------------------------------------

@description('Azure region for every resource except the Foundry account, which has its own parameter.')
param location string

@description('Name of the resource group that holds the demonstration.')
param resourceGroupName string = 'rg-apim-demo'

@description('Short name prefix used to build every resource name.')
@minLength(3)
@maxLength(16)
param namePrefix string = 'apim-demo'

@description('Resource tags applied to every resource.')
param tags object = {
  workload: 'apim-demo'
  dataClassification: 'synthetic-demonstration-data'
  environment: 'demo'
}

// ------------------------------------------------------------------------------------------
// Profile
// ------------------------------------------------------------------------------------------

@description('Network profile. public uses public endpoints with identity and Azure RBAC. secure-network adds virtual network integration, private endpoints, and private DNS where they are supported.')
@allowed([
  'public'
  'secure-network'
])
param networkProfile string = 'public'

// ------------------------------------------------------------------------------------------
// API Management
// ------------------------------------------------------------------------------------------

@description('Globally unique API Management service name. The gateway host becomes <name>.azure-api.net.')
param apimServiceName string = namePrefix

@description('API Management SKU. Standard v2 is the default for this demonstration.')
@allowed([
  'StandardV2'
  'PremiumV2'
  'BasicV2'
])
param apimSkuName string = 'StandardV2'

@description('API Management scale units.')
@minValue(1)
@maxValue(10)
param apimSkuCapacity int = 1

@description('Publisher email used by the developer portal and service notifications.')
param publisherEmail string

@description('Publisher name shown in the developer portal.')
param publisherName string = 'Azure API Management demonstration'

// ------------------------------------------------------------------------------------------
// Monitoring
// ------------------------------------------------------------------------------------------

@description('Log Analytics retention in days.')
@minValue(30)
@maxValue(730)
param logAnalyticsRetentionInDays int = 30

@description('Daily Log Analytics ingestion cap in GB. Use -1 for no cap.')
param logAnalyticsDailyQuotaGb int = 1

@description('Public ingestion and query access for Log Analytics and Application Insights.')
@allowed([
  'Enabled'
  'Disabled'
])
param monitoringPublicNetworkAccess string = 'Enabled'

// ------------------------------------------------------------------------------------------
// Azure AI Search
// ------------------------------------------------------------------------------------------

@description('Azure AI Search SKU.')
@allowed([
  'free'
  'basic'
  'standard'
  'standard2'
  'standard3'
])
param searchSkuName string = 'basic'

@description('Azure AI Search replica count.')
@minValue(1)
@maxValue(12)
param searchReplicaCount int = 1

@description('Azure AI Search partition count.')
@allowed([
  1
  2
  3
  4
  6
  12
])
param searchPartitionCount int = 1

@description('Semantic ranker plan. Set to disabled to remove the semantic ranking dependency from the search policy.')
@allowed([
  'disabled'
  'free'
  'standard'
])
param searchSemanticSearch string = 'free'

@description('Public data plane access for Azure AI Search. Seeding runs from an operator workstation, so the secure profile keeps this enabled and an operator disables it after seeding.')
@allowed([
  'enabled'
  'disabled'
])
param searchPublicNetworkAccess string = 'enabled'

@description('Name of the synthetic product document index. Must match data\\search-index.json.')
param searchIndexName string = 'demo-product-documents'

@description('Azure AI Search data plane api-version used by the gateway policies.')
param searchDataPlaneApiVersion string = '2024-07-01'

// ------------------------------------------------------------------------------------------
// Microsoft Foundry
// ------------------------------------------------------------------------------------------

@description('Azure region for the Foundry account. Empty uses the workload location. Model availability varies by region.')
param foundryLocation string = ''

@description('Chat model deployment name referenced by the AI Assistant policies.')
param modelDeploymentName string = 'apim-demo-chat'

@description('Model to deploy. Validate availability and quota in the target region during preflight.')
param modelName string = 'gpt-4o-mini'

@description('Model version to deploy.')
param modelVersion string = '2024-07-18'

@description('Model deployment SKU.')
@allowed([
  'Standard'
  'GlobalStandard'
  'DataZoneStandard'
  'ProvisionedManaged'
])
param modelSkuName string = 'GlobalStandard'

@description('Model deployment capacity in thousands of tokens per minute.')
@minValue(1)
param modelCapacity int = 20

@description('Azure OpenAI compatible data plane api-version used by the AI Assistant policies.')
param openAiApiVersion string = '2024-10-21'

@description('Public data plane access for the Foundry account.')
@allowed([
  'Enabled'
  'Disabled'
])
param foundryPublicNetworkAccess string = 'Enabled'

// ------------------------------------------------------------------------------------------
// Azure AI Content Safety
// ------------------------------------------------------------------------------------------

@description('Deploy a dedicated Azure AI Content Safety account for the llm-content-safety policy.')
param deployDedicatedContentSafety bool = true

@description('Azure AI Content Safety SKU.')
@allowed([
  'F0'
  'S0'
])
param contentSafetySkuName string = 'S0'

@description('Public data plane access for the Content Safety account.')
@allowed([
  'Enabled'
  'Disabled'
])
param contentSafetyPublicNetworkAccess string = 'Enabled'

// ------------------------------------------------------------------------------------------
// Network, secure profile only
// ------------------------------------------------------------------------------------------

@description('Virtual network address space used by the secure profile.')
param vnetAddressPrefix string = '10.60.0.0/16'

@description('Address prefix of the API Management integration subnet. Minimum supported size is /27.')
param apimSubnetPrefix string = '10.60.0.0/24'

@description('Address prefix of the private endpoint subnet.')
param privateEndpointSubnetPrefix string = '10.60.1.0/24'

@description('Create an inbound private endpoint for API Management. Public network access must be turned off separately after the endpoint exists.')
param deployApimPrivateEndpoint bool = false

// ------------------------------------------------------------------------------------------
// Identity, non secret placeholders supplied at deployment time
// ------------------------------------------------------------------------------------------

@description('Microsoft Entra tenant id used by validate-azure-ad-token. Non secret.')
param entraTenantId string = tenant().tenantId

@description('Application (client) id of the public client used by the device code flow. Non secret placeholder until the app registration exists.')
param entraClientApplicationId string = '00000000-0000-0000-0000-000000000000'

@description('Expected audience claim of the caller access token. With requestedAccessTokenVersion set to 2 on the API app registration, the aud claim is the application (client) ID GUID of that registration, not the api:// identifier URI. Non secret.')
param apiAudience string = '00000000-0000-0000-0000-000000000000'

@description('Object id of the presenter identity that seeds the synthetic index. Empty skips the seeding role assignments.')
param seedPrincipalId string = ''

@description('Principal type of the seeding identity.')
@allowed([
  'User'
  'Group'
  'ServicePrincipal'
])
param seedPrincipalType string = 'User'

// ------------------------------------------------------------------------------------------
// Gateway behavior
// ------------------------------------------------------------------------------------------

@description('Calls allowed per renewal period at API scope.')
@minValue(1)
param rateLimitCalls int = 30

@description('Rate limit renewal period in seconds at API scope.')
@minValue(1)
param rateLimitRenewalPeriod int = 60

@description('Calls allowed per quota period at API scope.')
@minValue(1)
param quotaCalls int = 2000

@description('Quota renewal period in seconds at API scope.')
@minValue(60)
param quotaRenewalPeriod int = 3600

@description('Gateway response cache duration in seconds.')
@minValue(0)
@maxValue(3600)
param cacheDurationSeconds int = 60

@description('Enable the partner product address range check.')
param ipAllowlistEnabled bool = false

@description('First address of the approved partner range.')
param partnerIpAllowFrom string = '0.0.0.0'

@description('Last address of the approved partner range.')
param partnerIpAllowTo string = '255.255.255.255'

@description('Language model tokens allowed per minute per subscription.')
@minValue(100)
param llmTokensPerMinute int = 5000

@description('Language model token quota per subscription per day.')
@minValue(100)
param llmTokenQuota int = 100000

@description('Maximum completion tokens the gateway will request from the model.')
@minValue(50)
@maxValue(4000)
param llmMaxOutputTokens int = 1200

@description('Content safety severity threshold. Lower is more restrictive. Valid range is 0 through 7.')
@minValue(0)
@maxValue(7)
param contentSafetyThreshold int = 4

@description('Maximum characters of retrieved product documentation that may be assembled into a prompt.')
@minValue(500)
@maxValue(40000)
param groundingMaxCharacters int = 6000

@description('Minimum share of considered documents that must be cited before an answer is returned, as an integer percentage.')
@minValue(0)
@maxValue(100)
param groundingCoverageThresholdPercent int = 34

@description('Comma separated demonstration roles denied on the AI Assistant API, enforced in policy after the role claim is validated. Backstop for the product entitlement, because the partner API Management product deliberately does not include the assistant. An API Management named value cannot be empty, so use the sentinel none to disable the check.')
@minLength(1)
param aiAssistantDeniedRoles string = 'Partner.Read'

// ------------------------------------------------------------------------------------------
// Derived values
// ------------------------------------------------------------------------------------------

var resourceToken = take(uniqueString(subscription().subscriptionId, resourceGroupName, namePrefix), 6)
var effectiveFoundryLocation = empty(foundryLocation) ? location : foundryLocation

// ------------------------------------------------------------------------------------------
// Deployment
// ------------------------------------------------------------------------------------------

module resourceGroupModule 'modules/resource-group.bicep' = {
  name: 'demo-resource-group'
  params: {
    resourceGroupName: resourceGroupName
    location: location
    tags: tags
  }
}

module workload 'modules/workload.bicep' = {
  scope: resourceGroup(resourceGroupName)
  name: 'demo-workload'
  params: {
    location: location
    namePrefix: namePrefix
    resourceToken: resourceToken
    tags: tags
    networkProfile: networkProfile
    apimServiceName: apimServiceName
    apimSkuName: apimSkuName
    apimSkuCapacity: apimSkuCapacity
    publisherEmail: publisherEmail
    publisherName: publisherName
    logAnalyticsRetentionInDays: logAnalyticsRetentionInDays
    logAnalyticsDailyQuotaGb: logAnalyticsDailyQuotaGb
    monitoringPublicNetworkAccess: monitoringPublicNetworkAccess
    searchSkuName: searchSkuName
    searchReplicaCount: searchReplicaCount
    searchPartitionCount: searchPartitionCount
    searchSemanticSearch: searchSemanticSearch
    searchPublicNetworkAccess: searchPublicNetworkAccess
    searchIndexName: searchIndexName
    searchDataPlaneApiVersion: searchDataPlaneApiVersion
    foundryLocation: effectiveFoundryLocation
    modelDeploymentName: modelDeploymentName
    modelName: modelName
    modelVersion: modelVersion
    modelSkuName: modelSkuName
    modelCapacity: modelCapacity
    openAiApiVersion: openAiApiVersion
    foundryPublicNetworkAccess: foundryPublicNetworkAccess
    deployDedicatedContentSafety: deployDedicatedContentSafety
    contentSafetySkuName: contentSafetySkuName
    contentSafetyPublicNetworkAccess: contentSafetyPublicNetworkAccess
    vnetAddressPrefix: vnetAddressPrefix
    apimSubnetPrefix: apimSubnetPrefix
    privateEndpointSubnetPrefix: privateEndpointSubnetPrefix
    deployApimPrivateEndpoint: deployApimPrivateEndpoint
    entraTenantId: entraTenantId
    entraClientApplicationId: entraClientApplicationId
    apiAudience: apiAudience
    seedPrincipalId: seedPrincipalId
    seedPrincipalType: seedPrincipalType
    rateLimitCalls: rateLimitCalls
    rateLimitRenewalPeriod: rateLimitRenewalPeriod
    quotaCalls: quotaCalls
    quotaRenewalPeriod: quotaRenewalPeriod
    cacheDurationSeconds: cacheDurationSeconds
    ipAllowlistEnabled: ipAllowlistEnabled
    partnerIpAllowFrom: partnerIpAllowFrom
    partnerIpAllowTo: partnerIpAllowTo
    llmTokensPerMinute: llmTokensPerMinute
    llmTokenQuota: llmTokenQuota
    llmMaxOutputTokens: llmMaxOutputTokens
    contentSafetyThreshold: contentSafetyThreshold
    groundingMaxCharacters: groundingMaxCharacters
    groundingCoverageThresholdPercent: groundingCoverageThresholdPercent
    aiAssistantDeniedRoles: aiAssistantDeniedRoles
  }
  dependsOn: [
    resourceGroupModule
  ]
}

// ------------------------------------------------------------------------------------------
// Outputs. No key, connection string, or subscription key is emitted.
// ------------------------------------------------------------------------------------------

@description('Name of the resource group that holds the demonstration.')
output resourceGroupName string = resourceGroupName

@description('Network profile that was deployed.')
output networkProfile string = workload.outputs.networkProfile

@description('Name of the API Management service.')
output apimServiceName string = workload.outputs.apimServiceName

@description('Public gateway URL.')
output apimGatewayUrl string = workload.outputs.apimGatewayUrl

@description('Gateway host used by the OpenAPI server variables and the REST Client collection.')
output apimGatewayHost string = workload.outputs.apimGatewayHost

@description('Developer portal URL.')
output apimDeveloperPortalUrl string = workload.outputs.apimDeveloperPortalUrl

@description('Principal id of the API Management system assigned managed identity.')
output apimPrincipalId string = workload.outputs.apimPrincipalId

@description('Caller facing API paths, including the version segment.')
output apiPaths object = workload.outputs.apiPaths

@description('Product identifiers.')
output productIds array = workload.outputs.productIds

@description('Product identifier of the internal catalog staff product.')
output internalProductId string = workload.outputs.internalProductId

@description('Product identifier of the external reseller partner product.')
output partnerProductId string = workload.outputs.partnerProductId

@description('Subscription resource name scoped to the internal catalog staff product.')
output internalSubscriptionName string = workload.outputs.internalSubscriptionName

@description('Subscription resource name scoped to the external reseller partner product.')
output partnerSubscriptionName string = workload.outputs.partnerSubscriptionName

@description('Product identifier to subscription resource name map. Keys are never emitted here.')
output productSubscriptionMap object = workload.outputs.productSubscriptionMap

@description('Subscription resource names. Keys are read at run time by the deployment scripts and are never emitted here.')
output subscriptionNames array = workload.outputs.subscriptionNames

@description('Name of the Azure AI Search service.')
output searchServiceName string = workload.outputs.searchServiceName

@description('Azure AI Search data plane endpoint.')
output searchEndpoint string = workload.outputs.searchEndpoint

@description('Name of the synthetic product document index that the seeding script must create.')
output searchIndexName string = workload.outputs.searchIndexName

@description('Name of the Microsoft Foundry account.')
output foundryAccountName string = workload.outputs.foundryAccountName

@description('Microsoft Foundry data plane endpoint.')
output foundryEndpoint string = workload.outputs.foundryEndpoint

@description('Name of the Microsoft Foundry project.')
output foundryProjectName string = workload.outputs.foundryProjectName

@description('Chat model deployment name.')
output modelDeploymentName string = workload.outputs.modelDeploymentName

@description('Model name and version that were requested.')
output modelDescriptor string = workload.outputs.modelDescriptor

@description('Endpoint used by the llm-content-safety backend entity.')
output contentSafetyEndpoint string = workload.outputs.contentSafetyEndpoint

@description('Name of the Log Analytics workspace.')
output logAnalyticsWorkspaceName string = workload.outputs.logAnalyticsWorkspaceName

@description('Resource id of the Log Analytics workspace, used by the monitoring workbook.')
output logAnalyticsWorkspaceId string = workload.outputs.logAnalyticsWorkspaceId

@description('Name of the Application Insights component.')
output applicationInsightsName string = workload.outputs.applicationInsightsName

@description('Summary of the least privilege role assignments that were created.')
output roleAssignmentSummary array = workload.outputs.roleAssignmentSummary

@description('Policy fragment identifiers deployed to the gateway.')
output policyFragmentNames array = workload.outputs.policyFragmentNames

@description('Backend entity identifiers deployed to the gateway.')
output backendNames array = workload.outputs.backendNames

@description('Non current Products API revision available for the promotion story.')
output productsApiStagedRevision string = workload.outputs.productsApiStagedRevision

@description('Private endpoints created by the secure network profile.')
output privateEndpointNames array = workload.outputs.privateEndpointNames
