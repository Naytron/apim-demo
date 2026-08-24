/*
  Azure API Management demonstration - API Management service module.

  Creates the gateway itself and everything that is scoped to the service rather than to a
  single API: the system assigned managed identity, named values, backends, policy fragments,
  the Application Insights logger, the service diagnostic, and the Azure Monitor diagnostic
  setting that feeds the Log Analytics queries and the workbook.

  Identity and credential handling
    The gateway uses a system assigned managed identity. It holds no backend key, no connection
    string, and no client secret. Backend authorization is granted with Azure RBAC role
    assignments created by the rbac module.

    One named value is marked secret: the Application Insights connection string used by the
    logger. Application Insights requires a connection string even when ingestion is
    authenticated with a managed identity, so it is stored as a secret named value and is never
    emitted as a module or template output.

  Logging boundary
    The service diagnostic captures zero bytes of request and response body in both the frontend
    and the backend direction, and captures only an allow list of non sensitive headers.
    Authorization, Ocp-Apim-Subscription-Key, and Cookie are never captured.

  Network
    Standard v2 supports outbound virtual network integration. When an integration subnet is
    supplied, virtualNetworkType is set to External and virtualNetworkConfiguration points at
    the delegated subnet. Public network access stays enabled because a v2 instance must be
    created with public access on. Disabling it is a deliberate second step once an inbound
    private endpoint exists.
*/

@description('Azure region for the API Management service.')
param location string

@description('Globally unique name of the API Management service. The gateway host becomes <name>.azure-api.net.')
@minLength(1)
@maxLength(50)
param apimServiceName string

@description('API Management SKU.')
@allowed([
  'StandardV2'
  'PremiumV2'
  'BasicV2'
])
param skuName string = 'StandardV2'

@description('Number of scale units.')
@minValue(1)
@maxValue(10)
param skuCapacity int = 1

@description('Publisher email shown in the developer portal and used for service notifications.')
param publisherEmail string

@description('Publisher name shown in the developer portal.')
param publisherName string

@description('Resource id of the delegated subnet used for outbound virtual network integration. Empty disables integration.')
param apimSubnetId string = ''

@description('Public network access. A v2 instance must be created with this enabled. Disable it only after an inbound private endpoint exists.')
@allowed([
  'Enabled'
  'Disabled'
])
param publicNetworkAccess string = 'Enabled'

@description('Name of the Application Insights component used by the gateway logger.')
param applicationInsightsName string

@description('Resource id of the Log Analytics workspace that receives gateway resource logs.')
param logAnalyticsWorkspaceId string

@description('Non secret named values created on the service. Each entry is { name, value }.')
param namedValues array

@description('Base URL of the canonical product catalog backend. The Products API is mocked at the gateway, so this value documents the decoupling rather than pointing at a running service.')
param productBackendUrl string

@description('Data plane endpoint of the Azure AI Search service.')
param searchEndpoint string

@description('Data plane endpoint of the Microsoft Foundry account.')
param foundryEndpoint string

@description('Data plane endpoint of the Azure AI Content Safety account used by the llm-content-safety policy.')
param contentSafetyEndpoint string

@description('Resource tags.')
param tags object = {}

var policyFragments = [
  {
    name: 'demo-correlation-id'
    description: 'Establishes and propagates one correlation identifier per request.'
    value: loadTextContent('../../policies/fragments/demo-correlation-id.xml')
  }
  {
    name: 'demo-secure-headers'
    description: 'Adds response security headers and removes headers that disclose backend detail.'
    value: loadTextContent('../../policies/fragments/demo-secure-headers.xml')
  }
  {
    name: 'demo-error-envelope'
    description: 'Standardized safe error envelope used by every on-error section.'
    value: loadTextContent('../../policies/fragments/demo-error-envelope.xml')
  }
  {
    name: 'demo-subscription-check'
    description: 'Requires an API Management subscription for every non health operation.'
    value: loadTextContent('../../policies/fragments/demo-subscription-check.xml')
  }
  {
    name: 'demo-entra-validation'
    description: 'Microsoft Entra access token validation with validate-azure-ad-token.'
    value: loadTextContent('../../policies/fragments/demo-entra-validation.xml')
  }
  {
    name: 'demo-jwt-generic-example'
    description: 'Reference only. Provider neutral validate-jwt equivalent. Not included by any API policy.'
    value: loadTextContent('../../policies/fragments/demo-jwt-generic-example.xml')
  }
  {
    name: 'demo-role-authorization'
    description: 'Turns validated role claims into authorization facts and the mandatory search filter.'
    value: loadTextContent('../../policies/fragments/demo-role-authorization.xml')
  }
  {
    name: 'demo-ip-allowlist'
    description: 'Optional partner product address range check. Disabled until an operator supplies a range.'
    value: loadTextContent('../../policies/fragments/demo-ip-allowlist.xml')
  }
  {
    name: 'demo-rate-limit-quota'
    description: 'Per subscription call rate limit and quota.'
    value: loadTextContent('../../policies/fragments/demo-rate-limit-quota.xml')
  }
  {
    name: 'demo-request-validation'
    description: 'Header, parameter, and content validation against the imported OpenAPI contract.'
    value: loadTextContent('../../policies/fragments/demo-request-validation.xml')
  }
  {
    name: 'demo-telemetry-redaction'
    description: 'Emits metadata only telemetry and states the logging boundary in policy.'
    value: loadTextContent('../../policies/fragments/demo-telemetry-redaction.xml')
  }
  {
    name: 'demo-product-catalog'
    description: 'Deterministic synthetic product and document records used by the mocked Products API.'
    value: loadTextContent('../../policies/fragments/demo-product-catalog.xml')
  }
  {
    name: 'demo-product-authorization'
    description: 'One ordered product authorization decision shared by the product detail read and the product document listing.'
    value: loadTextContent('../../policies/fragments/demo-product-authorization.xml')
  }
  {
    name: 'demo-grounding-retrieval'
    description: 'Retrieves grounding documents from Azure AI Search with the gateway managed identity and the mandatory claim derived filter.'
    value: loadTextContent('../../policies/fragments/demo-grounding-retrieval.xml')
  }
]

var backends = [
  {
    name: 'demo-product-records'
    title: 'Synthetic product catalog records'
    description: 'Canonical product catalog backend. The Products API is answered by gateway mocks, so no call is made to this address.'
    url: productBackendUrl
    managedIdentityResource: ''
  }
  {
    name: 'demo-search'
    title: 'Azure AI Search synthetic product document index'
    description: 'Document Search backend. Authorized by the gateway managed identity with Search Index Data Reader.'
    url: searchEndpoint
    managedIdentityResource: 'https://search.azure.com'
  }
  {
    name: 'demo-foundry'
    title: 'Microsoft Foundry chat completions'
    description: 'AI Assistant backend. Authorized by the gateway managed identity with Cognitive Services OpenAI User.'
    url: foundryEndpoint
    managedIdentityResource: 'https://cognitiveservices.azure.com'
  }
  {
    name: 'demo-content-safety'
    title: 'Azure AI Content Safety'
    description: 'Backend referenced by the llm-content-safety policy. Authorized by the gateway managed identity with Cognitive Services User.'
    url: contentSafetyEndpoint
    managedIdentityResource: 'https://cognitiveservices.azure.com'
  }
]

resource applicationInsights 'Microsoft.Insights/components@2020-02-02' existing = {
  name: applicationInsightsName
}

resource apimService 'Microsoft.ApiManagement/service@2024-05-01' = {
  name: apimServiceName
  location: location
  tags: tags
  sku: {
    name: skuName
    capacity: skuCapacity
  }
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    publisherEmail: publisherEmail
    publisherName: publisherName
    publicNetworkAccess: publicNetworkAccess
    virtualNetworkType: empty(apimSubnetId) ? 'None' : 'External'
    virtualNetworkConfiguration: empty(apimSubnetId)
      ? null
      : {
          subnetResourceId: apimSubnetId
        }
  }
}

resource applicationInsightsConnectionString 'Microsoft.ApiManagement/service/namedValues@2024-05-01' = {
  parent: apimService
  name: 'demo-appinsights-connection-string'
  properties: {
    displayName: 'demo-appinsights-connection-string'
    secret: true
    value: applicationInsights.properties.ConnectionString
    tags: [
      'apim-demo'
      'telemetry'
    ]
  }
}

resource nonSecretNamedValues 'Microsoft.ApiManagement/service/namedValues@2024-05-01' = [
  for item in namedValues: {
    parent: apimService
    name: item.name
    properties: {
      displayName: item.name
      secret: false
      value: string(item.value)
      tags: [
        'apim-demo'
      ]
    }
  }
]

resource fragments 'Microsoft.ApiManagement/service/policyFragments@2024-05-01' = [
  for fragment in policyFragments: {
    parent: apimService
    name: fragment.name
    properties: {
      description: fragment.description
      format: 'rawxml'
      value: fragment.value
    }
    dependsOn: [
      applicationInsightsConnectionString
      nonSecretNamedValues
    ]
  }
]

resource apimBackends 'Microsoft.ApiManagement/service/backends@2024-05-01' = [
  for backend in backends: {
    parent: apimService
    name: backend.name
    properties: {
      title: backend.title
      description: backend.description
      url: backend.url
      protocol: 'http'
      tls: {
        validateCertificateChain: true
        validateCertificateName: true
      }
      // A backend that is called through a policy which does not set the Authorization header
      // itself, such as llm-content-safety, must carry its own managed identity credential.
      // Omitting clientId selects the system assigned identity of this API Management service.
      //
      // BCP037 is suppressed on purpose. credentials.managedIdentity is a supported runtime
      // property of an API Management backend and is documented as the required configuration
      // for the llm-content-safety backend, but it is not yet present in the 2024-05-01 Bicep
      // type definition for BackendCredentialsContract. The property is passed through to the
      // resource provider unchanged.
      #disable-next-line BCP037
      credentials: empty(backend.managedIdentityResource)
        ? null
        : {
            managedIdentity: {
              resource: backend.managedIdentityResource
            }
          }
    }
  }
]

resource apimLogger 'Microsoft.ApiManagement/service/loggers@2024-05-01' = {
  parent: apimService
  name: 'demo-appinsights'
  properties: {
    loggerType: 'applicationInsights'
    description: 'Application Insights logger for the API Management demonstration. Ingestion is authenticated with the gateway system assigned managed identity.'
    resourceId: applicationInsights.id
    isBuffered: true
    credentials: {
      connectionString: '{{demo-appinsights-connection-string}}'
      identityClientId: 'SystemAssigned'
    }
  }
  dependsOn: [
    applicationInsightsConnectionString
  ]
}

resource serviceDiagnostic 'Microsoft.ApiManagement/service/diagnostics@2024-05-01' = {
  parent: apimService
  name: 'applicationinsights'
  properties: {
    loggerId: apimLogger.id
    alwaysLog: 'allErrors'
    httpCorrelationProtocol: 'W3C'
    verbosity: 'information'
    logClientIp: true
    operationNameFormat: 'Name'
    metrics: true
    sampling: {
      samplingType: 'fixed'
      percentage: 100
    }
    frontend: {
      request: {
        headers: [
          'X-Correlation-Id'
          'Content-Type'
          'Accept'
        ]
        body: {
          bytes: 0
        }
      }
      response: {
        headers: [
          'X-Correlation-Id'
          'X-Api-Version'
          'X-Api-Revision'
          'X-Demo-Caller-Role'
          'X-Demo-Cache'
          'X-Demo-Records-Withheld'
          'X-Demo-Redacted-Fields'
          'X-Demo-Authorization-Decision'
          'Retry-After'
        ]
        body: {
          bytes: 0
        }
      }
    }
    backend: {
      request: {
        headers: [
          'Content-Type'
        ]
        body: {
          bytes: 0
        }
      }
      response: {
        headers: [
          'Content-Type'
        ]
        body: {
          bytes: 0
        }
      }
    }
  }
}

resource apimDiagnosticSettings 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  scope: apimService
  name: 'demo-gateway-logs'
  properties: {
    workspaceId: logAnalyticsWorkspaceId
    logs: [
      {
        category: 'GatewayLogs'
        enabled: true
      }
      {
        category: 'GatewayLlmLogs'
        enabled: true
      }
    ]
    metrics: [
      {
        category: 'AllMetrics'
        enabled: true
      }
    ]
  }
}

@description('Resource id of the API Management service.')
output apimServiceId string = apimService.id

@description('Name of the API Management service.')
output apimServiceName string = apimService.name

@description('Principal id of the API Management system assigned managed identity.')
output apimPrincipalId string = apimService.identity.principalId

@description('Public gateway URL.')
output gatewayUrl string = apimService.properties.gatewayUrl

@description('Developer portal URL.')
output developerPortalUrl string = apimService.properties.developerPortalUrl

@description('Resource id of the Application Insights logger used by API diagnostics.')
output loggerId string = apimLogger.id

@description('Names of the policy fragments that were created.')
output policyFragmentNames array = [for fragment in policyFragments: fragment.name]

@description('Names of the backend entities that were created.')
output backendNames array = [for backend in backends: backend.name]
