/*
  Azure API Management demonstration - workload module.

  Resource group scoped orchestrator. It composes the focused modules, builds the named value
  set that every policy depends on, and wires the least privilege role assignments.

  Deployment order is expressed through module outputs and explicit dependencies:

    monitoring -> search, foundry, content safety -> api management service ->
    apis, versions, revisions, policies -> products and subscriptions -> role assignments

  The API Management service module creates the policy fragments, the named values, and the
  backend entities, so it has to complete before any API scope policy that references them is
  applied. That ordering is enforced by the loggerId output dependency rather than by a comment.
*/

targetScope = 'resourceGroup'

// ------------------------------------------------------------------------------------------
// Naming and placement
// ------------------------------------------------------------------------------------------

@description('Azure region for every resource except the Foundry account, which has its own parameter.')
param location string

@description('Short name prefix used to build every resource name.')
@minLength(3)
@maxLength(16)
param namePrefix string = 'apim-demo'

@description('Deterministic suffix that keeps globally unique names unique inside one subscription.')
param resourceToken string

@description('Resource tags applied to every resource.')
param tags object = {}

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

@description('API Management SKU.')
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

@description('Globally unique Azure AI Search service name.')
param searchServiceName string = '${namePrefix}-search-${resourceToken}'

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

@description('Public data plane access for Azure AI Search. The seeding script runs from an operator workstation, so the secure profile keeps this enabled and an operator disables it after seeding.')
@allowed([
  'enabled'
  'disabled'
])
param searchPublicNetworkAccess string = 'enabled'

@description('Name of the synthetic product document index. Must match data\\search-index.json.')
param searchIndexName string = 'demo-product-documents'

@description('Scoring profile name defined in data\\search-index.json.')
param searchScoringProfile string = 'demo-product-relevance'

@description('Semantic configuration name defined in data\\search-index.json.')
param searchSemanticConfiguration string = 'demo-product-semantic'

@description('Azure AI Search data plane api-version used by the gateway policies.')
param searchDataPlaneApiVersion string = '2024-07-01'

// ------------------------------------------------------------------------------------------
// Microsoft Foundry
// ------------------------------------------------------------------------------------------

@description('Azure region for the Foundry account. Model availability varies by region, so this is separate from the workload location.')
param foundryLocation string = location

@description('Globally unique Microsoft Foundry account name.')
param foundryAccountName string = '${namePrefix}-foundry-${resourceToken}'

@description('Foundry project name.')
param foundryProjectName string = 'apim-demo-project'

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

@description('Public data plane access for the Foundry account. The gateway reaches it through virtual network integration in the secure profile.')
@allowed([
  'Enabled'
  'Disabled'
])
param foundryPublicNetworkAccess string = 'Enabled'

// ------------------------------------------------------------------------------------------
// Azure AI Content Safety
// ------------------------------------------------------------------------------------------

@description('Deploy a dedicated Azure AI Content Safety account. When false the llm-content-safety backend points at the Foundry account, which also serves the Content Safety analysis routes.')
param deployDedicatedContentSafety bool = true

@description('Globally unique Azure AI Content Safety account name.')
param contentSafetyAccountName string = '${namePrefix}-safety-${resourceToken}'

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

@description('Virtual network name used by the secure profile.')
param virtualNetworkName string = '${namePrefix}-vnet'

@description('Virtual network address space.')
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

@description('OpenID Connect discovery document URL. The v2.0 endpoint is used deliberately, because the package standardizes on Entra v2 access tokens. Only the reference validate-jwt fragment consumes this. Non secret.')
param oidcMetadataUrl string = '${environment().authentication.loginEndpoint}${entraTenantId}/v2.0/.well-known/openid-configuration'

@description('Expected iss claim. For an Entra v2 access token the issuer is the v2.0 tenant endpoint. Only the reference validate-jwt fragment consumes this. Non secret.')
param tokenIssuer string = '${environment().authentication.loginEndpoint}${entraTenantId}/v2.0'

@description('Object id of the presenter identity that seeds the synthetic index. Empty skips the seeding role assignments.')
param seedPrincipalId string = ''

@description('Principal type of the seeding identity.')
@allowed([
  'User'
  'Group'
  'ServicePrincipal'
])
param seedPrincipalType string = 'User'

@description('Also grant the seeding identity permission to create the index definition.')
param grantSeedPrincipalIndexManagement bool = true

// ------------------------------------------------------------------------------------------
// Gateway behavior, surfaced as named values so a presenter can retune without redeploying code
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

@description('Calls allowed per renewal period for the internal product.')
@minValue(1)
param internalProductRateLimitCalls int = 120

@description('Calls allowed per renewal period for the partner product.')
@minValue(1)
param partnerProductRateLimitCalls int = 30

@description('Maximum accepted request body size in bytes. The validate-content policy caps this at 102400.')
@minValue(1024)
@maxValue(102400)
param maxRequestBytes int = 65536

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

@description('Minimum share of considered documents that must be cited before an answer is returned, as an integer percentage. Expressed as a percentage rather than a fraction because System.Globalization is not an allowed type in API Management policy expressions, so the policy compares integers.')
@minValue(0)
@maxValue(100)
param groundingCoverageThresholdPercent int = 34

@description('Deterministic marker string used to demonstrate the refusal path repeatably.')
param unsafeDemoMarker string = 'UNSAFE-DEMO-PROMPT'

@description('Comma separated demonstration roles that are denied on the AI Assistant API, enforced in policy after the role claim is validated. This is the backstop for the product entitlement, because the partner API Management product deliberately does not include the assistant. An API Management named value cannot be empty, so use the sentinel none to disable the check.')
@minLength(1)
param aiAssistantDeniedRoles string = 'Partner.Read'

@description('Canonical product catalog backend base URL. The Products API is answered by gateway mocks, so no call is made to this address. example.com is reserved for documentation.')
param productBackendUrl string = 'https://product-catalog.example.com/api/v1'

@description('Product identifier for the internal catalog staff product.')
param internalProductId string = 'apim-demo-internal'

@description('Product identifier for the external reseller partner product.')
param partnerProductId string = 'apim-demo-partner'

@description('Subscription resource name for the internal product.')
param internalSubscriptionName string = 'apim-demo-internal-sub'

@description('Subscription resource name for the partner product.')
param partnerSubscriptionName string = 'apim-demo-partner-sub'

// ------------------------------------------------------------------------------------------
// Derived values
// ------------------------------------------------------------------------------------------

var secureNetwork = networkProfile == 'secure-network'
var logAnalyticsWorkspaceName = '${namePrefix}-law'
var applicationInsightsName = '${namePrefix}-appi'
var contentSafetyEndpoint = deployDedicatedContentSafety
  ? contentSafety!.outputs.contentSafetyEndpoint
  : foundry.outputs.foundryEndpoint

var namedValues = [
  {
    name: 'demo-entra-tenant-id'
    value: entraTenantId
  }
  {
    name: 'demo-entra-client-app-id'
    value: entraClientApplicationId
  }
  {
    name: 'demo-api-audience'
    value: apiAudience
  }
  {
    name: 'demo-oidc-metadata-url'
    value: oidcMetadataUrl
  }
  {
    name: 'demo-token-issuer'
    value: tokenIssuer
  }
  {
    name: 'demo-ip-allowlist-enabled'
    value: string(ipAllowlistEnabled)
  }
  {
    name: 'demo-partner-ip-allow-from'
    value: partnerIpAllowFrom
  }
  {
    name: 'demo-partner-ip-allow-to'
    value: partnerIpAllowTo
  }
  {
    name: 'demo-partner-product-id'
    value: partnerProductId
  }
  {
    name: 'demo-rate-limit-calls'
    value: string(rateLimitCalls)
  }
  {
    name: 'demo-rate-limit-period'
    value: string(rateLimitRenewalPeriod)
  }
  {
    name: 'demo-quota-calls'
    value: string(quotaCalls)
  }
  {
    name: 'demo-quota-period'
    value: string(quotaRenewalPeriod)
  }
  {
    name: 'demo-max-request-bytes'
    value: string(maxRequestBytes)
  }
  {
    name: 'demo-cache-duration-seconds'
    value: string(cacheDurationSeconds)
  }
  {
    name: 'demo-product-backend-url'
    value: productBackendUrl
  }
  {
    name: 'demo-search-endpoint'
    value: search.outputs.searchEndpoint
  }
  {
    name: 'demo-search-index-name'
    value: searchIndexName
  }
  {
    name: 'demo-search-api-version'
    value: searchDataPlaneApiVersion
  }
  {
    name: 'demo-search-scoring-profile'
    value: searchScoringProfile
  }
  {
    name: 'demo-search-semantic-enabled'
    value: string(searchSemanticSearch != 'disabled')
  }
  {
    name: 'demo-search-semantic-configuration'
    value: searchSemanticConfiguration
  }
  {
    name: 'demo-foundry-endpoint'
    value: foundry.outputs.foundryEndpoint
  }
  {
    name: 'demo-model-deployment-name'
    value: foundry.outputs.modelDeploymentName
  }
  {
    name: 'demo-openai-api-version'
    value: openAiApiVersion
  }
  {
    name: 'demo-llm-tokens-per-minute'
    value: string(llmTokensPerMinute)
  }
  {
    name: 'demo-llm-token-quota'
    value: string(llmTokenQuota)
  }
  {
    name: 'demo-llm-max-output-tokens'
    value: string(llmMaxOutputTokens)
  }
  {
    name: 'demo-content-safety-threshold'
    value: string(contentSafetyThreshold)
  }
  {
    name: 'demo-grounding-max-characters'
    value: string(groundingMaxCharacters)
  }
  {
    name: 'demo-grounding-coverage-threshold-percent'
    value: string(groundingCoverageThresholdPercent)
  }
  {
    name: 'demo-unsafe-demo-marker'
    value: unsafeDemoMarker
  }
  {
    // An API Management named value cannot hold an empty string. Whitespace only input is
    // coerced to the none sentinel so the named value is always valid and the policy always
    // has something unambiguous to compare against.
    name: 'demo-ai-denied-roles'
    value: empty(trim(aiAssistantDeniedRoles)) ? 'none' : trim(aiAssistantDeniedRoles)
  }
]

// ------------------------------------------------------------------------------------------
// Modules
// ------------------------------------------------------------------------------------------

module monitoring 'monitoring.bicep' = {
  name: 'demo-monitoring'
  params: {
    location: location
    logAnalyticsWorkspaceName: logAnalyticsWorkspaceName
    applicationInsightsName: applicationInsightsName
    retentionInDays: logAnalyticsRetentionInDays
    dailyQuotaGb: logAnalyticsDailyQuotaGb
    publicNetworkAccess: monitoringPublicNetworkAccess
    tags: tags
  }
}

module network 'network.bicep' = if (secureNetwork) {
  name: 'demo-network'
  params: {
    location: location
    virtualNetworkName: virtualNetworkName
    vnetAddressPrefix: vnetAddressPrefix
    apimSubnetPrefix: apimSubnetPrefix
    privateEndpointSubnetPrefix: privateEndpointSubnetPrefix
    deployPrivateDnsZones: true
    deployApimPrivateDnsZone: deployApimPrivateEndpoint
    tags: tags
  }
}

module search 'search.bicep' = {
  name: 'demo-search'
  params: {
    location: location
    searchServiceName: searchServiceName
    skuName: searchSkuName
    replicaCount: searchReplicaCount
    partitionCount: searchPartitionCount
    semanticSearch: searchSemanticSearch
    publicNetworkAccess: searchPublicNetworkAccess
    tags: tags
  }
}

module foundry 'foundry.bicep' = {
  name: 'demo-foundry'
  params: {
    location: foundryLocation
    foundryAccountName: foundryAccountName
    foundryProjectName: foundryProjectName
    modelDeploymentName: modelDeploymentName
    modelName: modelName
    modelVersion: modelVersion
    modelSkuName: modelSkuName
    modelCapacity: modelCapacity
    publicNetworkAccess: foundryPublicNetworkAccess
    tags: tags
  }
}

module contentSafety 'content-safety.bicep' = if (deployDedicatedContentSafety) {
  name: 'demo-content-safety'
  params: {
    location: location
    contentSafetyAccountName: contentSafetyAccountName
    skuName: contentSafetySkuName
    publicNetworkAccess: contentSafetyPublicNetworkAccess
    tags: tags
  }
}

module apimService 'apim-service.bicep' = {
  name: 'demo-apim-service'
  params: {
    location: location
    apimServiceName: apimServiceName
    skuName: apimSkuName
    skuCapacity: apimSkuCapacity
    publisherEmail: publisherEmail
    publisherName: publisherName
    apimSubnetId: secureNetwork ? network!.outputs.apimSubnetId : ''
    publicNetworkAccess: 'Enabled'
    applicationInsightsName: monitoring.outputs.applicationInsightsName
    logAnalyticsWorkspaceId: monitoring.outputs.logAnalyticsWorkspaceId
    namedValues: namedValues
    productBackendUrl: productBackendUrl
    searchEndpoint: search.outputs.searchEndpoint
    foundryEndpoint: foundry.outputs.foundryEndpoint
    contentSafetyEndpoint: contentSafetyEndpoint
    tags: tags
  }
}

module apimApis 'apim-apis.bicep' = {
  name: 'demo-apim-apis'
  params: {
    apimServiceName: apimService.outputs.apimServiceName
    loggerId: apimService.outputs.loggerId
    productBackendUrl: productBackendUrl
    searchEndpoint: search.outputs.searchEndpoint
    foundryEndpoint: foundry.outputs.foundryEndpoint
  }
}

module apimProducts 'apim-products.bicep' = {
  name: 'demo-apim-products'
  params: {
    apimServiceName: apimService.outputs.apimServiceName
    internalProductId: internalProductId
    partnerProductId: partnerProductId
    internalSubscriptionName: internalSubscriptionName
    partnerSubscriptionName: partnerSubscriptionName
    internalRateLimitCalls: internalProductRateLimitCalls
    partnerRateLimitCalls: partnerProductRateLimitCalls
    rateLimitRenewalPeriod: rateLimitRenewalPeriod
    internalProductApiNames: apimApis.outputs.apiNames
    // The partner product deliberately omits ai-assistant-api. That omission is the primary
    // entitlement control and the AI Assistant API policy denies the partner role as a second,
    // independent control.
    partnerProductApiNames: [
      'products-api'
      'document-search-api'
    ]
  }
}

module rbac 'rbac.bicep' = {
  name: 'demo-rbac'
  params: {
    apimPrincipalId: apimService.outputs.apimPrincipalId
    searchServiceName: search.outputs.searchServiceName
    foundryAccountName: foundry.outputs.foundryAccountName
    contentSafetyAccountName: deployDedicatedContentSafety ? contentSafety!.outputs.contentSafetyAccountName : ''
    applicationInsightsName: monitoring.outputs.applicationInsightsName
    seedPrincipalId: seedPrincipalId
    seedPrincipalType: seedPrincipalType
    grantSeedPrincipalIndexManagement: grantSeedPrincipalIndexManagement
  }
}

module privateEndpoints 'private-endpoints.bicep' = if (secureNetwork) {
  name: 'demo-private-endpoints'
  params: {
    location: location
    privateEndpointSubnetId: secureNetwork ? network!.outputs.privateEndpointSubnetId : ''
    namePrefix: namePrefix
    searchServiceId: search.outputs.searchServiceId
    foundryAccountId: foundry.outputs.foundryAccountId
    contentSafetyAccountId: deployDedicatedContentSafety ? contentSafety!.outputs.contentSafetyAccountId : ''
    apimServiceId: apimService.outputs.apimServiceId
    deployApimPrivateEndpoint: deployApimPrivateEndpoint
    tags: tags
  }
}

// ------------------------------------------------------------------------------------------
// Outputs. No key, connection string, or subscription key is emitted.
// ------------------------------------------------------------------------------------------

@description('Network profile that was deployed.')
output networkProfile string = networkProfile

@description('Name of the API Management service.')
output apimServiceName string = apimService.outputs.apimServiceName

@description('Public gateway URL.')
output apimGatewayUrl string = apimService.outputs.gatewayUrl

@description('Gateway host used by the OpenAPI server variables and the REST Client collection.')
output apimGatewayHost string = replace(replace(apimService.outputs.gatewayUrl, 'https://', ''), '/', '')

@description('Developer portal URL.')
output apimDeveloperPortalUrl string = apimService.outputs.developerPortalUrl

@description('Principal id of the API Management system assigned managed identity.')
output apimPrincipalId string = apimService.outputs.apimPrincipalId

@description('Caller facing API paths, including the version segment.')
output apiPaths object = apimApis.outputs.apiPaths

@description('Product identifiers.')
output productIds array = [
  apimProducts.outputs.internalProductId
  apimProducts.outputs.partnerProductId
]

@description('Product identifier of the internal catalog staff product.')
output internalProductId string = apimProducts.outputs.internalProductId

@description('Product identifier of the external reseller partner product.')
output partnerProductId string = apimProducts.outputs.partnerProductId

@description('Subscription resource name scoped to the internal catalog staff product.')
output internalSubscriptionName string = apimProducts.outputs.internalSubscriptionName

@description('Subscription resource name scoped to the external reseller partner product.')
output partnerSubscriptionName string = apimProducts.outputs.partnerSubscriptionName

@description('Product identifier to subscription resource name map. Keys are never emitted here.')
output productSubscriptionMap object = apimProducts.outputs.productSubscriptionMap

@description('Subscription resource names. Keys are read at run time by the deployment scripts and are never emitted here.')
output subscriptionNames array = apimProducts.outputs.subscriptionNames

@description('Name of the Azure AI Search service.')
output searchServiceName string = search.outputs.searchServiceName

@description('Azure AI Search data plane endpoint.')
output searchEndpoint string = search.outputs.searchEndpoint

@description('Name of the synthetic product document index that the seeding script must create.')
output searchIndexName string = searchIndexName

@description('Name of the Microsoft Foundry account.')
output foundryAccountName string = foundry.outputs.foundryAccountName

@description('Microsoft Foundry data plane endpoint.')
output foundryEndpoint string = foundry.outputs.foundryEndpoint

@description('Name of the Microsoft Foundry project.')
output foundryProjectName string = foundry.outputs.foundryProjectName

@description('Chat model deployment name.')
output modelDeploymentName string = foundry.outputs.modelDeploymentName

@description('Model name and version that were requested.')
output modelDescriptor string = foundry.outputs.modelDescriptor

@description('Endpoint used by the llm-content-safety backend entity.')
output contentSafetyEndpoint string = contentSafetyEndpoint

@description('Name of the Log Analytics workspace.')
output logAnalyticsWorkspaceName string = monitoring.outputs.logAnalyticsWorkspaceName

@description('Resource id of the Log Analytics workspace, used by the monitoring workbook.')
output logAnalyticsWorkspaceId string = monitoring.outputs.logAnalyticsWorkspaceId

@description('Name of the Application Insights component.')
output applicationInsightsName string = monitoring.outputs.applicationInsightsName

@description('Summary of the least privilege role assignments that were created.')
output roleAssignmentSummary array = rbac.outputs.roleAssignmentSummary

@description('Policy fragment identifiers deployed to the gateway.')
output policyFragmentNames array = apimService.outputs.policyFragmentNames

@description('Backend entity identifiers deployed to the gateway.')
output backendNames array = apimService.outputs.backendNames

@description('Non current Products API revision available for the promotion story.')
output productsApiStagedRevision string = apimApis.outputs.productsApiStagedRevision

@description('Private endpoints created by the secure network profile.')
output privateEndpointNames array = secureNetwork ? privateEndpoints!.outputs.privateEndpointNames : []
