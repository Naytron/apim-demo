/*
  Azure API Management demonstration - Microsoft Foundry module.

  Creates:
    1. A Microsoft.CognitiveServices/accounts resource with kind AIServices. This is the
       Microsoft Foundry resource. Project management is enabled on it.
    2. A Microsoft.CognitiveServices/accounts/projects child resource, the Foundry project.
    3. A Microsoft.CognitiveServices/accounts/deployments child resource, the chat model.

  API version note, stated plainly because it matters for review
    All three resource types above are created with the STABLE api-version 2025-06-01.
    Microsoft.CognitiveServices/accounts/projects first appeared in the preview api-version
    2025-04-01-preview and reached general availability in 2025-06-01, so no preview contract is
    required for anything in this module. properties.allowProjectManagement on the parent
    account is likewise available in 2025-06-01. Newer stable versions exist in the REST
    specification, but 2025-06-01 is the newest version with local Bicep type definitions, so it
    is used here to keep compile time validation of every property.

  Security posture
    Local key authentication is disabled by default. API Management calls the model with its
    own system assigned managed identity and is authorized by a Cognitive Services OpenAI User
    role assignment. No key is created, read, stored, or emitted.

  Model selection
    Model name, model version, deployment name, deployment SKU, capacity, and region are all
    parameters. Model and quota availability vary by subscription and region, so the preflight
    script validates them rather than this template assuming them.
*/

@description('Azure region for the Foundry account. Model availability varies by region.')
param location string

@description('Globally unique name of the Foundry (AI Services) account. Also used as the custom subdomain.')
@minLength(2)
@maxLength(64)
param foundryAccountName string

@description('Name of the Foundry project.')
@minLength(2)
@maxLength(64)
param foundryProjectName string = 'apim-demo-project'

@description('Display name of the Foundry project.')
param foundryProjectDisplayName string = 'API Management demonstration project'

@description('Account SKU. S0 is the standard tier for AIServices accounts.')
param skuName string = 'S0'

@description('Name of the chat model deployment. Referenced by the AI Assistant policies through the demo-model-deployment-name named value.')
@minLength(2)
@maxLength(64)
param modelDeploymentName string = 'apim-demo-chat'

@description('Model name to deploy, for example gpt-4o-mini.')
param modelName string

@description('Model version to deploy. Validate availability in the target region during preflight.')
param modelVersion string

@description('Model format. OpenAI is the format used by the chat completions route.')
param modelFormat string = 'OpenAI'

@description('Deployment SKU. GlobalStandard, DataZoneStandard, and Standard have different regional and quota behavior.')
@allowed([
  'Standard'
  'GlobalStandard'
  'DataZoneStandard'
  'ProvisionedManaged'
])
param modelSkuName string = 'GlobalStandard'

@description('Deployment capacity in thousands of tokens per minute. Validate available quota during preflight.')
@minValue(1)
param modelCapacity int = 20

@description('Responsible AI policy applied to the deployment.')
param raiPolicyName string = 'Microsoft.DefaultV2'

@description('Version upgrade behavior for the deployment.')
@allowed([
  'NoAutoUpgrade'
  'OnceCurrentVersionExpired'
  'OnceNewDefaultVersionAvailable'
])
param versionUpgradeOption string = 'OnceCurrentVersionExpired'

@description('Disable local key authentication. Keep this true so that only Microsoft Entra ID and managed identity can call the account.')
param disableLocalAuth bool = true

@description('Public network access for the data plane.')
@allowed([
  'Enabled'
  'Disabled'
])
param publicNetworkAccess string = 'Enabled'

@description('Resource tags.')
param tags object = {}

resource foundryAccount 'Microsoft.CognitiveServices/accounts@2025-06-01' = {
  name: foundryAccountName
  location: location
  tags: tags
  kind: 'AIServices'
  sku: {
    name: skuName
  }
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    customSubDomainName: foundryAccountName
    allowProjectManagement: true
    disableLocalAuth: disableLocalAuth
    publicNetworkAccess: publicNetworkAccess
    networkAcls: {
      defaultAction: publicNetworkAccess == 'Enabled' ? 'Allow' : 'Deny'
      ipRules: []
      virtualNetworkRules: []
    }
  }
}

resource foundryProject 'Microsoft.CognitiveServices/accounts/projects@2025-06-01' = {
  parent: foundryAccount
  name: foundryProjectName
  location: location
  tags: tags
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    displayName: foundryProjectDisplayName
    description: 'Microsoft Foundry project for the Azure API Management demonstration. Synthetic data only.'
  }
}

// Deployments on a Cognitive Services account are serialized by the resource provider.
// The explicit dependency on the project keeps a single deployment pass from racing project
// creation on the same parent account.
resource chatDeployment 'Microsoft.CognitiveServices/accounts/deployments@2025-06-01' = {
  parent: foundryAccount
  name: modelDeploymentName
  sku: {
    name: modelSkuName
    capacity: modelCapacity
  }
  properties: {
    model: {
      format: modelFormat
      name: modelName
      version: modelVersion
    }
    versionUpgradeOption: versionUpgradeOption
    raiPolicyName: raiPolicyName
  }
  dependsOn: [
    foundryProject
  ]
}

@description('Resource id of the Foundry account.')
output foundryAccountId string = foundryAccount.id

@description('Name of the Foundry account.')
output foundryAccountName string = foundryAccount.name

@description('Data plane endpoint of the Foundry account. The Azure OpenAI compatible chat completions route is served from this host.')
output foundryEndpoint string = 'https://${foundryAccount.name}.cognitiveservices.azure.com'

@description('Name of the Foundry project.')
output foundryProjectName string = foundryProject.name

@description('Resource id of the Foundry project.')
output foundryProjectId string = foundryProject.id

@description('Name of the chat model deployment.')
output modelDeploymentName string = chatDeployment.name

@description('Model name and version that were requested for the deployment.')
output modelDescriptor string = '${modelName}:${modelVersion}'
