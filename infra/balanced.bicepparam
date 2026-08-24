/*
  Azure API Management demonstration - balanced profile parameters.

  This is the default profile described in .azure\deployment-plan.md. It uses public service
  endpoints and relies on identity, Azure RBAC, and gateway policy for control. It is the
  profile to use for a 45 minute demonstration.

  Every value below can be overridden with an environment variable so that the deployment
  scripts can supply presenter specific values without editing this file and without ever
  writing a subscription id, tenant id, or object id into the repository.

    DEMO_LOCATION               Azure region for the workload.
    DEMO_RESOURCE_GROUP         Resource group name.
    DEMO_NAME_PREFIX            Short prefix used to build resource names.
    DEMO_APIM_NAME              Globally unique API Management service name.
    DEMO_PUBLISHER_EMAIL        Publisher email for the developer portal.
    DEMO_PUBLISHER_NAME         Publisher name for the developer portal.
    DEMO_FOUNDRY_LOCATION       Region for the Foundry account when it differs from the workload.
    DEMO_MODEL_NAME             Model to deploy.
    DEMO_MODEL_VERSION          Model version to deploy.
    DEMO_MODEL_SKU              Model deployment SKU.
    DEMO_MODEL_CAPACITY         Model deployment capacity in thousands of tokens per minute.
    DEMO_ENTRA_CLIENT_APP_ID    Application id of the public client used by the device code flow.
    DEMO_API_AUDIENCE           Expected audience claim of the caller access token. With Entra
                                v2 tokens this is the API app registration's application
                                (client) ID GUID, not an api:// identifier URI.
    DEMO_AI_DENIED_ROLES        Roles denied on the AI Assistant API. Use none to disable.
    DEMO_SEED_PRINCIPAL_ID      Object id of the presenter identity that seeds the index.

  Values not set here keep the defaults declared in main.bicep. The Microsoft Entra tenant id
  defaults to the tenant of the deployment context, so it does not need to be supplied.

  Model selection is a preflight decision, not an authoring decision. Model availability, SKU
  availability, and quota vary by subscription and region. Run the preflight script before
  deploying and adjust DEMO_MODEL_NAME, DEMO_MODEL_VERSION, DEMO_MODEL_SKU, and
  DEMO_MODEL_CAPACITY to match what the target subscription can actually provide.
*/

using 'main.bicep'

var namePrefixValue = readEnvironmentVariable('DEMO_NAME_PREFIX', 'apim-demo')
var deniedRolesRaw = readEnvironmentVariable('DEMO_AI_DENIED_ROLES', 'Partner.Read')

// ------------------------------------------------------------------------------------------
// Placement
// ------------------------------------------------------------------------------------------

param location = readEnvironmentVariable('DEMO_LOCATION', 'eastus2')
param resourceGroupName = readEnvironmentVariable('DEMO_RESOURCE_GROUP', 'rg-apim-demo')
param namePrefix = namePrefixValue

param tags = {
  workload: 'apim-demo'
  dataClassification: 'synthetic-demonstration-data'
  environment: 'demo'
  profile: 'balanced'
}

// ------------------------------------------------------------------------------------------
// Profile
// ------------------------------------------------------------------------------------------

param networkProfile = 'public'

// ------------------------------------------------------------------------------------------
// API Management
// ------------------------------------------------------------------------------------------

param apimServiceName = readEnvironmentVariable('DEMO_APIM_NAME', namePrefixValue)
param apimSkuName = 'StandardV2'
param apimSkuCapacity = 1
param publisherEmail = readEnvironmentVariable('DEMO_PUBLISHER_EMAIL', 'apim-demo-presenter@example.com')
param publisherName = readEnvironmentVariable('DEMO_PUBLISHER_NAME', 'Azure API Management demonstration')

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
param foundryPublicNetworkAccess = 'Enabled'

// ------------------------------------------------------------------------------------------
// Azure AI Content Safety
// ------------------------------------------------------------------------------------------

param deployDedicatedContentSafety = true
param contentSafetySkuName = 'S0'
param contentSafetyPublicNetworkAccess = 'Enabled'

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
// Gateway behavior
// ------------------------------------------------------------------------------------------

// Thirty calls a minute is low enough that a rate limit demonstration produces a 429 on stage
// within a few seconds, and high enough that normal demonstration traffic is never affected.
param rateLimitCalls = 30
param rateLimitRenewalPeriod = 60
param quotaCalls = 2000
param quotaRenewalPeriod = 3600
param cacheDurationSeconds = 60

// The address range check is off until an operator supplies a real partner range. A guessed
// range would lock a presenter out of their own demonstration.
param ipAllowlistEnabled = false
param partnerIpAllowFrom = '0.0.0.0'
param partnerIpAllowTo = '255.255.255.255'

param llmTokensPerMinute = 5000
param llmTokenQuota = 100000
param llmMaxOutputTokens = 1200
param contentSafetyThreshold = 4

param groundingMaxCharacters = 6000
param groundingCoverageThresholdPercent = 34

// Entitlement backstop for the AI Assistant. The partner API Management product does not include
// the assistant, and this denies the partner role at the API as well, so a partner persona token
// cannot reach the model even if an internal subscription key is supplied by mistake. The denial
// is intentional, not a temporary restriction.
//
// An API Management named value cannot be empty, so the sentinel none, in any casing, is what
// disables the check. Any other value is a comma separated list of roles to deny. An env var
// that is set but blank is coerced to the sentinel here, so DEMO_AI_DENIED_ROLES= behaves as
// "deny nothing" rather than failing the deployment on the minLength constraint.
param aiAssistantDeniedRoles = empty(trim(deniedRolesRaw)) ? 'none' : trim(deniedRolesRaw)

// ------------------------------------------------------------------------------------------
// Network parameters. Unused by this profile, kept aligned with secure-network.bicepparam.
// ------------------------------------------------------------------------------------------

param vnetAddressPrefix = '10.60.0.0/16'
param apimSubnetPrefix = '10.60.0.0/24'
param privateEndpointSubnetPrefix = '10.60.1.0/24'
param deployApimPrivateEndpoint = false
