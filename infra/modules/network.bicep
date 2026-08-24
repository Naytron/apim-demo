/*
  Azure API Management demonstration - optional network module.

  Deployed only by the secure network profile. The application contract, the policies, and the
  identity model do not change when this module is deployed. Only network reachability changes.

  What is created
    1. A virtual network with two subnets.
       snet-apim              Delegated to Microsoft.Web/serverFarms and associated with a
                              network security group. This is the subnet used for API Management
                              Standard v2 outbound virtual network integration. The minimum
                              supported size is /27 and /24 is recommended so the instance can
                              scale.
       snet-private-endpoints Holds the private endpoints for Azure AI Search, Microsoft
                              Foundry, and Azure AI Content Safety.
    2. A network security group on the API Management subnet with the outbound rules that the
       service requires for its Azure Storage and Azure Key Vault dependencies.
    3. Private DNS zones and virtual network links for the services that support private
       endpoints in this package.

  Deliberate omissions, stated rather than implied
    Inbound network security group rules are not enforced for a v2 tier instance that uses
    virtual network integration rather than virtual network injection. Injection is a Premium v2
    capability and is out of scope for this demonstration.

    An Azure Monitor Private Link Scope is not created. Making Log Analytics and Application
    Insights private requires a scoped configuration and DNS for five zones, and it changes how
    an operator reaches query results during a live demonstration. The monitoring module exposes
    public network access parameters so that an operator can make that decision separately.
*/

@description('Azure region for the network resources.')
param location string

@description('Name of the virtual network.')
param virtualNetworkName string

@description('Address space of the virtual network.')
param vnetAddressPrefix string = '10.60.0.0/16'

@description('Address prefix of the API Management integration subnet. Minimum supported size is /27 and /24 is recommended.')
param apimSubnetPrefix string = '10.60.0.0/24'

@description('Address prefix of the private endpoint subnet.')
param privateEndpointSubnetPrefix string = '10.60.1.0/24'

@description('Create private DNS zones and virtual network links.')
param deployPrivateDnsZones bool = true

@description('Create the private DNS zone used by an API Management inbound private endpoint.')
param deployApimPrivateDnsZone bool = false

@description('Resource tags.')
param tags object = {}

var apimSubnetName = 'snet-apim'
var privateEndpointSubnetName = 'snet-private-endpoints'

var privateDnsZoneNames = deployPrivateDnsZones
  ? concat(
      [
        'privatelink.search.windows.net'
        'privatelink.cognitiveservices.azure.com'
        'privatelink.openai.azure.com'
        'privatelink.services.ai.azure.com'
      ],
      deployApimPrivateDnsZone ? [ 'privatelink.azure-api.net' ] : []
    )
  : []

resource apimNsg 'Microsoft.Network/networkSecurityGroups@2024-07-01' = {
  name: '${virtualNetworkName}-apim-nsg'
  location: location
  tags: tags
  properties: {
    securityRules: [
      {
        name: 'AllowOutboundStorage'
        properties: {
          description: 'API Management dependency on Azure Storage.'
          direction: 'Outbound'
          access: 'Allow'
          priority: 100
          protocol: 'Tcp'
          sourceAddressPrefix: 'VirtualNetwork'
          sourcePortRange: '*'
          destinationAddressPrefix: 'Storage'
          destinationPortRange: '443'
        }
      }
      {
        name: 'AllowOutboundKeyVault'
        properties: {
          description: 'API Management dependency on Azure Key Vault.'
          direction: 'Outbound'
          access: 'Allow'
          priority: 110
          protocol: 'Tcp'
          sourceAddressPrefix: 'VirtualNetwork'
          sourcePortRange: '*'
          destinationAddressPrefix: 'AzureKeyVault'
          destinationPortRange: '443'
        }
      }
      {
        name: 'AllowOutboundCognitiveServices'
        properties: {
          description: 'Gateway calls to Microsoft Foundry and Azure AI Content Safety.'
          direction: 'Outbound'
          access: 'Allow'
          priority: 120
          protocol: 'Tcp'
          sourceAddressPrefix: 'VirtualNetwork'
          sourcePortRange: '*'
          destinationAddressPrefix: 'CognitiveServicesManagement'
          destinationPortRange: '443'
        }
      }
      {
        name: 'AllowOutboundVirtualNetwork'
        properties: {
          description: 'Gateway calls to private endpoints inside the virtual network.'
          direction: 'Outbound'
          access: 'Allow'
          priority: 130
          protocol: 'Tcp'
          sourceAddressPrefix: 'VirtualNetwork'
          sourcePortRange: '*'
          destinationAddressPrefix: 'VirtualNetwork'
          destinationPortRange: '443'
        }
      }
    ]
  }
}

resource virtualNetwork 'Microsoft.Network/virtualNetworks@2024-07-01' = {
  name: virtualNetworkName
  location: location
  tags: tags
  properties: {
    addressSpace: {
      addressPrefixes: [
        vnetAddressPrefix
      ]
    }
    subnets: [
      {
        name: apimSubnetName
        properties: {
          addressPrefix: apimSubnetPrefix
          networkSecurityGroup: {
            id: apimNsg.id
          }
          delegations: [
            {
              name: 'apim-serverfarms-delegation'
              properties: {
                serviceName: 'Microsoft.Web/serverFarms'
              }
            }
          ]
          privateEndpointNetworkPolicies: 'Enabled'
          privateLinkServiceNetworkPolicies: 'Enabled'
        }
      }
      {
        name: privateEndpointSubnetName
        properties: {
          addressPrefix: privateEndpointSubnetPrefix
          privateEndpointNetworkPolicies: 'Disabled'
          privateLinkServiceNetworkPolicies: 'Enabled'
        }
      }
    ]
  }
}

resource privateDnsZones 'Microsoft.Network/privateDnsZones@2024-06-01' = [
  for zoneName in privateDnsZoneNames: {
    name: zoneName
    location: 'global'
    tags: tags
  }
]

resource privateDnsZoneLinks 'Microsoft.Network/privateDnsZones/virtualNetworkLinks@2024-06-01' = [
  for (zoneName, index) in privateDnsZoneNames: {
    parent: privateDnsZones[index]
    name: '${virtualNetworkName}-link'
    location: 'global'
    tags: tags
    properties: {
      registrationEnabled: false
      virtualNetwork: {
        id: virtualNetwork.id
      }
    }
  }
]

@description('Resource id of the virtual network.')
output virtualNetworkId string = virtualNetwork.id

@description('Resource id of the API Management integration subnet.')
output apimSubnetId string = '${virtualNetwork.id}/subnets/${apimSubnetName}'

@description('Resource id of the private endpoint subnet.')
output privateEndpointSubnetId string = '${virtualNetwork.id}/subnets/${privateEndpointSubnetName}'

@description('Private DNS zone names that were created.')
output privateDnsZoneNames array = privateDnsZoneNames

@description('Private DNS zone resource ids, in the same order as privateDnsZoneNames.')
output privateDnsZoneIds array = [for (zoneName, index) in privateDnsZoneNames: privateDnsZones[index].id]
