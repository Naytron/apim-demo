/*
  Azure API Management demonstration - optional private endpoint module.

  Deployed only by the secure network profile. Private endpoints are created only for the
  services in this package that support them and where the demonstration still works afterwards.

  Supported here
    Azure AI Search             groupId searchService, zone privatelink.search.windows.net
    Microsoft Foundry           groupId account, zones privatelink.cognitiveservices.azure.com,
                                privatelink.openai.azure.com, privatelink.services.ai.azure.com
    Azure AI Content Safety     groupId account, same Cognitive Services zones
    API Management inbound      groupId Gateway, zone privatelink.azure-api.net. Off by default.

  API Management inbound private endpoint, stated honestly
    API Management Standard v2 supports an inbound private endpoint, but public network access
    must remain enabled while the instance is created and can only be disabled after the private
    endpoint exists. That is two passes, not one. This module can create the endpoint when
    deployApimPrivateEndpoint is true, and the API Management module keeps public network access
    enabled. Turning public access off is a deliberate second step for an operator, not a hidden
    side effect of a single deployment.
*/

@description('Azure region for the private endpoints.')
param location string

@description('Resource id of the subnet that holds the private endpoints.')
param privateEndpointSubnetId string

@description('Name prefix used for the private endpoint resources.')
param namePrefix string

@description('Resource id of the Azure AI Search service.')
param searchServiceId string

@description('Resource id of the Microsoft Foundry account.')
param foundryAccountId string

@description('Resource id of the Azure AI Content Safety account. Empty when a dedicated account was not deployed.')
param contentSafetyAccountId string = ''

@description('Resource id of the API Management service. Only used when deployApimPrivateEndpoint is true.')
param apimServiceId string = ''

@description('Create an inbound private endpoint for API Management.')
param deployApimPrivateEndpoint bool = false

@description('Resource tags.')
param tags object = {}

var searchZoneName = 'privatelink.search.windows.net'
var cognitiveZoneNames = [
  'privatelink.cognitiveservices.azure.com'
  'privatelink.openai.azure.com'
  'privatelink.services.ai.azure.com'
]
var apimZoneName = 'privatelink.azure-api.net'

resource searchZone 'Microsoft.Network/privateDnsZones@2024-06-01' existing = {
  name: searchZoneName
}

resource cognitiveZones 'Microsoft.Network/privateDnsZones@2024-06-01' existing = [
  for zoneName in cognitiveZoneNames: {
    name: zoneName
  }
]

resource apimZone 'Microsoft.Network/privateDnsZones@2024-06-01' existing = if (deployApimPrivateEndpoint) {
  name: apimZoneName
}

resource searchPrivateEndpoint 'Microsoft.Network/privateEndpoints@2024-07-01' = {
  name: '${namePrefix}-search-pe'
  location: location
  tags: tags
  properties: {
    subnet: {
      id: privateEndpointSubnetId
    }
    customNetworkInterfaceName: '${namePrefix}-search-pe-nic'
    privateLinkServiceConnections: [
      {
        name: 'search'
        properties: {
          privateLinkServiceId: searchServiceId
          groupIds: [
            'searchService'
          ]
        }
      }
    ]
  }
}

resource searchPrivateDnsZoneGroup 'Microsoft.Network/privateEndpoints/privateDnsZoneGroups@2024-07-01' = {
  parent: searchPrivateEndpoint
  name: 'default'
  properties: {
    privateDnsZoneConfigs: [
      {
        name: 'search'
        properties: {
          privateDnsZoneId: searchZone.id
        }
      }
    ]
  }
}

resource foundryPrivateEndpoint 'Microsoft.Network/privateEndpoints@2024-07-01' = {
  name: '${namePrefix}-foundry-pe'
  location: location
  tags: tags
  properties: {
    subnet: {
      id: privateEndpointSubnetId
    }
    customNetworkInterfaceName: '${namePrefix}-foundry-pe-nic'
    privateLinkServiceConnections: [
      {
        name: 'foundry'
        properties: {
          privateLinkServiceId: foundryAccountId
          groupIds: [
            'account'
          ]
        }
      }
    ]
  }
}

resource foundryPrivateDnsZoneGroup 'Microsoft.Network/privateEndpoints/privateDnsZoneGroups@2024-07-01' = {
  parent: foundryPrivateEndpoint
  name: 'default'
  properties: {
    privateDnsZoneConfigs: [
      for (zoneName, index) in cognitiveZoneNames: {
        name: replace(zoneName, '.', '-')
        properties: {
          privateDnsZoneId: cognitiveZones[index].id
        }
      }
    ]
  }
}

resource contentSafetyPrivateEndpoint 'Microsoft.Network/privateEndpoints@2024-07-01' = if (!empty(contentSafetyAccountId)) {
  name: '${namePrefix}-safety-pe'
  location: location
  tags: tags
  properties: {
    subnet: {
      id: privateEndpointSubnetId
    }
    customNetworkInterfaceName: '${namePrefix}-safety-pe-nic'
    privateLinkServiceConnections: [
      {
        name: 'contentsafety'
        properties: {
          privateLinkServiceId: contentSafetyAccountId
          groupIds: [
            'account'
          ]
        }
      }
    ]
  }
}

resource contentSafetyPrivateDnsZoneGroup 'Microsoft.Network/privateEndpoints/privateDnsZoneGroups@2024-07-01' = if (!empty(contentSafetyAccountId)) {
  parent: contentSafetyPrivateEndpoint
  name: 'default'
  properties: {
    privateDnsZoneConfigs: [
      for (zoneName, index) in cognitiveZoneNames: {
        name: replace(zoneName, '.', '-')
        properties: {
          privateDnsZoneId: cognitiveZones[index].id
        }
      }
    ]
  }
}

resource apimPrivateEndpoint 'Microsoft.Network/privateEndpoints@2024-07-01' = if (deployApimPrivateEndpoint && !empty(apimServiceId)) {
  name: '${namePrefix}-apim-pe'
  location: location
  tags: tags
  properties: {
    subnet: {
      id: privateEndpointSubnetId
    }
    customNetworkInterfaceName: '${namePrefix}-apim-pe-nic'
    privateLinkServiceConnections: [
      {
        name: 'gateway'
        properties: {
          privateLinkServiceId: apimServiceId
          groupIds: [
            'Gateway'
          ]
        }
      }
    ]
  }
}

resource apimPrivateDnsZoneGroup 'Microsoft.Network/privateEndpoints/privateDnsZoneGroups@2024-07-01' = if (deployApimPrivateEndpoint && !empty(apimServiceId)) {
  parent: apimPrivateEndpoint
  name: 'default'
  properties: {
    privateDnsZoneConfigs: [
      {
        name: 'gateway'
        properties: {
          privateDnsZoneId: apimZone.id
        }
      }
    ]
  }
}

@description('Names of the private endpoints that were created.')
output privateEndpointNames array = union(
  [
    searchPrivateEndpoint.name
    foundryPrivateEndpoint.name
  ],
  empty(contentSafetyAccountId) ? [] : [ '${namePrefix}-safety-pe' ],
  (deployApimPrivateEndpoint && !empty(apimServiceId)) ? [ '${namePrefix}-apim-pe' ] : []
)
