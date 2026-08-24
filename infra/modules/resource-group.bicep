/*
  Azure API Management demonstration - resource group module.

  Kept as its own module so that the subscription scope entry point in main.bicep contains only
  the resource group creation and the workload deployment, and so that an operator who already
  has a governed resource group can point the workload module at it without editing main.bicep.
*/

targetScope = 'subscription'

@description('Name of the resource group that holds the demonstration.')
@minLength(1)
@maxLength(90)
param resourceGroupName string

@description('Azure region of the resource group.')
param location string

@description('Resource tags applied to the resource group.')
param tags object = {}

resource demoResourceGroup 'Microsoft.Resources/resourceGroups@2025-04-01' = {
  name: resourceGroupName
  location: location
  tags: tags
}

@description('Name of the resource group.')
output resourceGroupName string = demoResourceGroup.name

@description('Resource id of the resource group.')
output resourceGroupId string = demoResourceGroup.id

@description('Location of the resource group.')
output location string = demoResourceGroup.location
