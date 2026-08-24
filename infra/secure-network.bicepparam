/*
  Azure API Management demonstration - secure network profile parameters.

  This profile is the production oriented variation used for an architecture discussion. The
  application contract, the API Management policies, and the identity model are identical to the
  balanced profile. Only network reachability changes.

  What this profile adds
    1. A virtual network with a delegated subnet for API Management Standard v2 outbound virtual
       network integration, and a separate subnet for private endpoints.
    2. Private endpoints and private DNS for Azure AI Search, Microsoft Foundry, and Azure AI
       Content Safety.
    3. Public data plane access turned off for Microsoft Foundry and Azure AI Content Safety,
       because the gateway reaches both through the integrated virtual network.

  What this profile deliberately does not do, and why it is stated rather than implied
    1. Azure AI Search keeps public data plane access enabled. The index is created and seeded
       from an operator workstation with the presenter identity, not from inside the virtual
       network. Turning public access off before seeding would break the demonstration. Turn it
       off after seeding with a single command:

         az search service update --name <search-name> --resource-group <rg> --public-access disabled

    2. API Management keeps public network access enabled. A v2 instance must be created with
       public access on, and it can only be turned off after an inbound private endpoint exists.
       Set deployApimPrivateEndpoint to true to create the endpoint, then disable public access
       as a deliberate second step. Doing both in one pass would fail.

    3. Log Analytics and Application Insights keep public ingestion and query enabled. Making
       Azure Monitor private requires an Azure Monitor Private Link Scope with five DNS zones
       and it changes how an operator reaches query results during a live session. That is a
       separate decision, so the parameters are exposed rather than forced.

  Environment variable overrides are the same as the balanced profile.
*/

using 'main.bicep'

var namePrefixValue = readEnvironmentVariable('DEMO_NAME_PREFIX', 'apim-demo')
var deniedRolesRaw = readEnvironmentVariable('DEMO_AI_DENIED_ROLES', 'Partner.Read')

// ------------------------------------------------------------------------------------------
// Placement
// ------------------------------------------------------------------------------------------

param location = readEnvironmentVariable('DEMO_LOCATION', 'eastus2')
param resourceGroupName = readEnvironmentVariable('DEMO_RESOURCE_GROUP', 'rg-apim-demo-secure')
param namePrefix = namePrefixValue

param tags = {
  workload: 'apim-demo'
  dataClassification: 'synthetic-demonstration-data'
  environment: 'demo'
  profile: 'secure-network'
}

// ------------------------------------------------------------------------------------------
// Profile
// ------------------------------------------------------------------------------------------

param networkProfile = 'secure-network'

// ------------------------------------------------------------------------------------------
// API Management
// ------------------------------------------------------------------------------------------

param apimServiceName = readEnvironmentVariable('DEMO_APIM_NAME', namePrefixValue)
param apimSkuName = 'StandardV2'
param apimSkuCapacity = 1
param publisherEmail = readEnvironmentVariable('DEMO_PUBLISHER_EMAIL', 'apim-demo-presenter@example.com')
param publisherName = readEnvironmentVariable('DEMO_PUBLISHER_NAME', 'Azure API Management demonstration')

// ------------------------------------------------------------------------------------------
// Network
// ------------------------------------------------------------------------------------------

// The API Management subnet must be at least a /27 and is delegated to Microsoft.Web/serverFarms.
// A /24 is used here so the instance can scale without a subnet change.
param vnetAddressPrefix = '10.60.0.0/16'
param apimSubnetPrefix = '10.60.0.0/24'
param privateEndpointSubnetPrefix = '10.60.1.0/24'

// Off by default. Creating the endpoint is supported, but disabling public gateway access is a
// deliberate second step after the endpoint exists.
param deployApimPrivateEndpoint = false

// ------------------------------------------------------------------------------------------
// Monitoring
// ------------------------------------------------------------------------------------------

param logAnalyticsRetentionInDays = 30
param logAnalyticsDailyQuotaGb = 1
param monitoringPublicNetworkAccess = 'Enabled'

// ------------------------------------------------------------------------------------------
// Azure AI Search
// ------------------------------------------------------------------------------------------

param searchSkuName = 'basic'
param searchReplicaCount = 1
param searchPartitionCount = 1
param searchSemanticSearch = 'free'

// Kept enabled so the index can be created and seeded from an operator workstation. A private
// endpoint is still created, so gateway traffic uses the private path. Disable public access
// after seeding.
param searchPublicNetworkAccess = 'enabled'
param searchIndexName = 'demo-product-documents'
param searchDataPlaneApiVersion = '2024-07-01'

// ------------------------------------------------------------------------------------------
// Microsoft Foundry
// ------------------------------------------------------------------------------------------

param foundryLocation = readEnvironmentVariable('DEMO_FOUNDRY_LOCATION', '')
param modelDeploymentName = 'apim-demo-chat'
param modelName = readEnvironmentVariable('DEMO_MODEL_NAME', 'gpt-4o-mini')
param modelVersion = readEnvironmentVariable('DEMO_MODEL_VERSION', '2024-07-18')
param modelSkuName = readEnvironmentVariable('DEMO_MODEL_SKU', 'GlobalStandard')
param modelCapacity = int(readEnvironmentVariable('DEMO_MODEL_CAPACITY', '20'))
param openAiApiVersion = '2024-10-21'

// The gateway reaches the model through the integrated virtual network and the private
// endpoint, so the public data plane is closed. Model deployment itself is a control plane
// operation and is unaffected.
param foundryPublicNetworkAccess = 'Disabled'

// ------------------------------------------------------------------------------------------
// Azure AI Content Safety
// ------------------------------------------------------------------------------------------

param deployDedicatedContentSafety = true
param contentSafetySkuName = 'S0'
param contentSafetyPublicNetworkAccess = 'Disabled'

// ------------------------------------------------------------------------------------------
// Identity, non secret placeholders
// ------------------------------------------------------------------------------------------

param entraClientApplicationId = readEnvironmentVariable(
  'DEMO_ENTRA_CLIENT_APP_ID',
  '00000000-0000-0000-0000-000000000000'
)
// The API app registration sets requestedAccessTokenVersion to 2, so the aud claim carries the
// application (client) ID GUID of that registration. Do not substitute the api:// identifier
// URI here: a v2 token never presents it and validation would fail closed on every request.
param apiAudience = readEnvironmentVariable('DEMO_API_AUDIENCE', '00000000-0000-0000-0000-000000000000')
param seedPrincipalId = readEnvironmentVariable('DEMO_SEED_PRINCIPAL_ID', '')
param seedPrincipalType = 'User'

// ------------------------------------------------------------------------------------------
// Gateway behavior. Identical to the balanced profile on purpose, so that a reviewer can see
// that network isolation changed and nothing about the application contract changed.
// ------------------------------------------------------------------------------------------

param rateLimitCalls = 30
param rateLimitRenewalPeriod = 60
param quotaCalls = 2000
param quotaRenewalPeriod = 3600
param cacheDurationSeconds = 60

// A production oriented profile is the right place to show the address range check turned on.
// Replace the range with the reseller partner range before enabling it.
param ipAllowlistEnabled = false
param partnerIpAllowFrom = '0.0.0.0'
param partnerIpAllowTo = '255.255.255.255'

param llmTokensPerMinute = 5000
param llmTokenQuota = 100000
param llmMaxOutputTokens = 1200
param contentSafetyThreshold = 4

param groundingMaxCharacters = 6000
param groundingCoverageThresholdPercent = 34

// Entitlement backstop for the AI Assistant. A production oriented profile is the right place
// to keep this on: the partner API Management product does not include the assistant, and the
// role is denied at the API as well, so identity and entitlement both have to pass.
//
// An API Management named value cannot be empty, so the sentinel none, in any casing, is what
// disables the check. Any other value is a comma separated list of roles to deny. An env var
// that is set but blank is coerced to the sentinel here.
param aiAssistantDeniedRoles = empty(trim(deniedRolesRaw)) ? 'none' : trim(deniedRolesRaw)
