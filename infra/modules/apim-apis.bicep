/*
  Azure API Management demonstration - APIs, versions, revisions, and policies module.

  Creates three APIs from the OpenAPI contracts in apis\, each in its own version set with path
  based versioning, then attaches the API scope and operation scope policies from policies\.

    products-api          products/v1    Mocked at the gateway. No backend call is made.
    document-search-api   documents/v1   Real backend, Azure AI Search.
    ai-assistant-api      assistant/v1   Real backend, Microsoft Foundry.

  Versioning
    Each API belongs to an apiVersionSet with versioningScheme Segment and carries apiVersion
    v1, so the caller facing path is products/v1 and matches apis\README.md exactly. The version
    set names match the versionSetName field of x-demo-api-versioning in each contract.

  Revisions
    The Products API is created with revision 1 as the current revision and a second, non current
    revision so that the staging and promotion story can be shown without a maintenance window.
    The non current revision is created from sourceApiId so it inherits the current definition
    rather than duplicating the contract.

  Subscription requirement
    The APIs are created with subscriptionRequired set to false and the requirement is restored
    in policy by the demo-subscription-check fragment for every operation that is not a health
    probe. The API Management subscription requirement is an API level setting, and the
    published contracts declare health operations as anonymous, so the check has to move into
    policy for both statements to remain true. Products still require a subscription, and an
    invalid key is still rejected by the gateway before any policy runs.
*/

@description('Name of the existing API Management service.')
param apimServiceName string

@description('Resource id of the Application Insights logger used for per API diagnostics.')
param loggerId string

@description('Base URL of the canonical product catalog backend.')
param productBackendUrl string

@description('Data plane endpoint of the Azure AI Search service.')
param searchEndpoint string

@description('Data plane endpoint of the Microsoft Foundry account.')
param foundryEndpoint string

@description('Sampling percentage for the per API Application Insights diagnostic.')
@minValue(0)
@maxValue(100)
param samplingPercentage int = 100

var productOperationPolicies = [
  {
    operationId: 'listProducts'
    value: loadTextContent('../../policies/products-api/list-products.xml')
  }
  {
    operationId: 'getProductById'
    value: loadTextContent('../../policies/products-api/get-product-by-id.xml')
  }
  {
    operationId: 'listProductDocuments'
    value: loadTextContent('../../policies/products-api/list-product-documents.xml')
  }
  {
    operationId: 'getProductsApiHealth'
    value: loadTextContent('../../policies/products-api/health.xml')
  }
]

var documentSearchOperationPolicies = [
  {
    operationId: 'searchDocuments'
    value: loadTextContent('../../policies/document-search/search-documents.xml')
  }
  {
    operationId: 'getDocumentById'
    value: loadTextContent('../../policies/document-search/get-document-by-id.xml')
  }
  {
    operationId: 'getDocumentSearchApiHealth'
    value: loadTextContent('../../policies/document-search/health.xml')
  }
]

var assistantOperationPolicies = [
  {
    operationId: 'createProductSummary'
    value: loadTextContent('../../policies/ai-assistant/create-product-summary.xml')
  }
  {
    operationId: 'createGroundedResearch'
    value: loadTextContent('../../policies/ai-assistant/create-grounded-research.xml')
  }
  {
    operationId: 'createSafetyReview'
    value: loadTextContent('../../policies/ai-assistant/create-safety-review.xml')
  }
  {
    operationId: 'getAssistantHealth'
    value: loadTextContent('../../policies/ai-assistant/health.xml')
  }
]

var diagnosticSettingsShape = {
  loggerId: loggerId
  alwaysLog: 'allErrors'
  httpCorrelationProtocol: 'W3C'
  verbosity: 'information'
  logClientIp: true
  operationNameFormat: 'Name'
  metrics: true
  sampling: {
    samplingType: 'fixed'
    percentage: samplingPercentage
  }
  frontend: {
    request: {
      headers: [
        'X-Correlation-Id'
        'Content-Type'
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

resource apimService 'Microsoft.ApiManagement/service@2024-05-01' existing = {
  name: apimServiceName
}

// ---------------------------------------------------------------------------------------------
// Version sets
// ---------------------------------------------------------------------------------------------

resource productsVersionSet 'Microsoft.ApiManagement/service/apiVersionSets@2024-05-01' = {
  parent: apimService
  name: 'products-api-versions'
  properties: {
    displayName: 'Products API versions'
    description: 'Path based version set for the synthetic product catalog contract.'
    versioningScheme: 'Segment'
  }
}

resource documentSearchVersionSet 'Microsoft.ApiManagement/service/apiVersionSets@2024-05-01' = {
  parent: apimService
  name: 'document-search-api-versions'
  properties: {
    displayName: 'Document Search API versions'
    description: 'Path based version set for the synthetic product document retrieval contract.'
    versioningScheme: 'Segment'
  }
}

resource assistantVersionSet 'Microsoft.ApiManagement/service/apiVersionSets@2024-05-01' = {
  parent: apimService
  name: 'ai-assistant-api-versions'
  properties: {
    displayName: 'AI Assistant API versions'
    description: 'Path based version set for the grounded assistant contract.'
    versioningScheme: 'Segment'
  }
}

// ---------------------------------------------------------------------------------------------
// Products API. Mocked at the gateway.
// ---------------------------------------------------------------------------------------------

resource productsApi 'Microsoft.ApiManagement/service/apis@2024-05-01' = {
  parent: apimService
  name: 'products-api'
  properties: {
    displayName: 'Products API'
    description: 'Synthetic product catalog records. Every product, person, supplier, and specification reference is fictional.'
    path: 'products'
    protocols: [
      'https'
    ]
    apiType: 'http'
    format: 'openapi+json'
    value: loadTextContent('../../apis/products-api.openapi.json')
    serviceUrl: productBackendUrl
    subscriptionRequired: false
    apiRevision: '1'
    apiRevisionDescription: 'Current revision served by the demonstration gateway.'
    apiVersion: 'v1'
    apiVersionSetId: productsVersionSet.id
    subscriptionKeyParameterNames: {
      header: 'Ocp-Apim-Subscription-Key'
      query: 'subscription-key'
    }
  }
}

resource productsApiPolicy 'Microsoft.ApiManagement/service/apis/policies@2024-05-01' = {
  parent: productsApi
  name: 'policy'
  properties: {
    format: 'rawxml'
    value: loadTextContent('../../policies/products-api/api-policy.xml')
  }
}

resource productsApiOperations 'Microsoft.ApiManagement/service/apis/operations@2024-05-01' existing = [
  for policy in productOperationPolicies: {
    parent: productsApi
    name: policy.operationId
  }
]

resource productsApiOperationPolicies 'Microsoft.ApiManagement/service/apis/operations/policies@2024-05-01' = [
  for (policy, index) in productOperationPolicies: {
    parent: productsApiOperations[index]
    name: 'policy'
    properties: {
      format: 'rawxml'
      value: policy.value
    }
    dependsOn: [
      productsApiPolicy
    ]
  }
]

resource productsApiDiagnostic 'Microsoft.ApiManagement/service/apis/diagnostics@2024-05-01' = {
  parent: productsApi
  name: 'applicationinsights'
  properties: diagnosticSettingsShape
}

// ---------------------------------------------------------------------------------------------
// Document Search API. Real backend, Azure AI Search.
// ---------------------------------------------------------------------------------------------

resource documentSearchApi 'Microsoft.ApiManagement/service/apis@2024-05-01' = {
  parent: apimService
  name: 'document-search-api'
  properties: {
    displayName: 'Document Search API'
    description: 'Synthetic product document retrieval over Azure AI Search. The authorization filter is built by the gateway from validated token claims and is never accepted from a caller.'
    path: 'documents'
    protocols: [
      'https'
    ]
    apiType: 'http'
    format: 'openapi+json'
    value: loadTextContent('../../apis/document-search-api.openapi.json')
    serviceUrl: searchEndpoint
    subscriptionRequired: false
    apiRevision: '1'
    apiRevisionDescription: 'Current revision served by the demonstration gateway.'
    apiVersion: 'v1'
    apiVersionSetId: documentSearchVersionSet.id
    subscriptionKeyParameterNames: {
      header: 'Ocp-Apim-Subscription-Key'
      query: 'subscription-key'
    }
  }
  dependsOn: [
    productsApiDiagnostic
  ]
}

resource documentSearchApiPolicy 'Microsoft.ApiManagement/service/apis/policies@2024-05-01' = {
  parent: documentSearchApi
  name: 'policy'
  properties: {
    format: 'rawxml'
    value: loadTextContent('../../policies/document-search/api-policy.xml')
  }
}

resource documentSearchApiOperations 'Microsoft.ApiManagement/service/apis/operations@2024-05-01' existing = [
  for policy in documentSearchOperationPolicies: {
    parent: documentSearchApi
    name: policy.operationId
  }
]

resource documentSearchApiOperationPolicies 'Microsoft.ApiManagement/service/apis/operations/policies@2024-05-01' = [
  for (policy, index) in documentSearchOperationPolicies: {
    parent: documentSearchApiOperations[index]
    name: 'policy'
    properties: {
      format: 'rawxml'
      value: policy.value
    }
    dependsOn: [
      documentSearchApiPolicy
    ]
  }
]

resource documentSearchApiDiagnostic 'Microsoft.ApiManagement/service/apis/diagnostics@2024-05-01' = {
  parent: documentSearchApi
  name: 'applicationinsights'
  properties: diagnosticSettingsShape
}

// ---------------------------------------------------------------------------------------------
// AI Assistant API. Real backend, Microsoft Foundry.
// ---------------------------------------------------------------------------------------------

resource assistantApi 'Microsoft.ApiManagement/service/apis@2024-05-01' = {
  parent: apimService
  name: 'ai-assistant-api'
  properties: {
    displayName: 'AI Assistant API'
    description: 'Grounded drafting over synthetic product documents. The assistant summarizes and cites. It does not approve purchases, make contractual commitments, set prices, or make business decisions.'
    path: 'assistant'
    protocols: [
      'https'
    ]
    apiType: 'http'
    format: 'openapi+json'
    value: loadTextContent('../../apis/ai-assistant-api.openapi.json')
    serviceUrl: foundryEndpoint
    subscriptionRequired: false
    apiRevision: '1'
    apiRevisionDescription: 'Current revision served by the demonstration gateway.'
    apiVersion: 'v1'
    apiVersionSetId: assistantVersionSet.id
    subscriptionKeyParameterNames: {
      header: 'Ocp-Apim-Subscription-Key'
      query: 'subscription-key'
    }
  }
  dependsOn: [
    documentSearchApiDiagnostic
  ]
}

resource assistantApiPolicy 'Microsoft.ApiManagement/service/apis/policies@2024-05-01' = {
  parent: assistantApi
  name: 'policy'
  properties: {
    format: 'rawxml'
    value: loadTextContent('../../policies/ai-assistant/api-policy.xml')
  }
}

resource assistantApiOperations 'Microsoft.ApiManagement/service/apis/operations@2024-05-01' existing = [
  for policy in assistantOperationPolicies: {
    parent: assistantApi
    name: policy.operationId
  }
]

resource assistantApiOperationPolicies 'Microsoft.ApiManagement/service/apis/operations/policies@2024-05-01' = [
  for (policy, index) in assistantOperationPolicies: {
    parent: assistantApiOperations[index]
    name: 'policy'
    properties: {
      format: 'rawxml'
      value: policy.value
    }
    dependsOn: [
      assistantApiPolicy
    ]
  }
]

resource assistantApiDiagnostic 'Microsoft.ApiManagement/service/apis/diagnostics@2024-05-01' = {
  parent: assistantApi
  name: 'applicationinsights'
  properties: diagnosticSettingsShape
}

// ---------------------------------------------------------------------------------------------
// Non current revision of the Products API, used for the staging and promotion story.
// ---------------------------------------------------------------------------------------------

resource productsApiRevision2 'Microsoft.ApiManagement/service/apis@2024-05-01' = {
  parent: apimService
  name: 'products-api;rev=2'
  properties: {
    displayName: 'Products API'
    description: 'Staged revision of the synthetic product catalog contract. Not the current revision, so it is only reachable with the explicit revision suffix.'
    path: 'products'
    protocols: [
      'https'
    ]
    apiType: 'http'
    sourceApiId: productsApi.id
    serviceUrl: productBackendUrl
    subscriptionRequired: false
    apiRevision: '2'
    apiRevisionDescription: 'Staged revision. Address it directly with the revision suffix, for example products/v1;rev=2.'
    apiVersion: 'v1'
    apiVersionSetId: productsVersionSet.id
  }
  dependsOn: [
    assistantApiDiagnostic
    productsApiOperationPolicies
  ]
}

@description('API identifiers created by this module.')
output apiNames array = [
  productsApi.name
  documentSearchApi.name
  assistantApi.name
]

@description('Caller facing path of each API, including the version segment.')
output apiPaths object = {
  productsApi: 'products/v1'
  documentSearch: 'documents/v1'
  aiAssistant: 'assistant/v1'
}

@description('Version set identifiers created by this module.')
output versionSetNames array = [
  productsVersionSet.name
  documentSearchVersionSet.name
  assistantVersionSet.name
]

@description('Non current revision created for the Products API.')
output productsApiStagedRevision string = '2'
