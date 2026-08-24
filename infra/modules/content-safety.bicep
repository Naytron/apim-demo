/*
  Azure API Management demonstration - Azure AI Content Safety module.

  The llm-content-safety policy requires an API Management backend whose URL has the form
  https://<content-safety-service-name>.cognitiveservices.azure.com and whose credentials are a
  managed identity for the https://cognitiveservices.azure.com resource. A dedicated
  ContentSafety account keeps that dependency explicit and keeps the safety screening quota
  separate from the chat model quota, which matters when a token limit demonstration is running.

  Security posture
    Local key authentication is disabled. API Management authenticates with its system assigned
    managed identity and is authorized by a Cognitive Services User role assignment.
*/

@description('Azure region for the Content Safety account.')
param location string

@description('Globally unique name of the Content Safety account. Also used as the custom subdomain.')
@minLength(2)
@maxLength(64)
param contentSafetyAccountName string

@description('Content Safety SKU. F0 is the free tier where it is available, S0 is the standard tier.')
@allowed([
  'F0'
  'S0'
])
param skuName string = 'S0'

@description('Disable local key authentication.')
param disableLocalAuth bool = true

@description('Public network access for the data plane.')
@allowed([
  'Enabled'
  'Disabled'
])
param publicNetworkAccess string = 'Enabled'

@description('Resource tags.')
param tags object = {}

resource contentSafety 'Microsoft.CognitiveServices/accounts@2025-06-01' = {
  name: contentSafetyAccountName
  location: location
  tags: tags
  kind: 'ContentSafety'
  sku: {
    name: skuName
  }
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    customSubDomainName: contentSafetyAccountName
    disableLocalAuth: disableLocalAuth
    publicNetworkAccess: publicNetworkAccess
    networkAcls: {
      defaultAction: publicNetworkAccess == 'Enabled' ? 'Allow' : 'Deny'
      ipRules: []
      virtualNetworkRules: []
    }
  }
}

@description('Resource id of the Content Safety account.')
output contentSafetyAccountId string = contentSafety.id

@description('Name of the Content Safety account.')
output contentSafetyAccountName string = contentSafety.name

@description('Endpoint used by the llm-content-safety backend entity.')
output contentSafetyEndpoint string = 'https://${contentSafety.name}.cognitiveservices.azure.com'
