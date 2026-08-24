/*
  Azure API Management demonstration - monitoring module.

  Creates the Log Analytics workspace and the workspace based Application Insights component
  that the API Management diagnostics, the Log Analytics queries in monitoring\queries.kql, and
  the workbook in monitoring\workbook.json all depend on.

  No key, instrumentation key, or connection string is emitted from this module. The API
  Management module reads the Application Insights connection string directly from the resource
  so that it is never carried through a module output.
*/

@description('Azure region for the monitoring resources.')
param location string

@description('Name of the Log Analytics workspace.')
param logAnalyticsWorkspaceName string

@description('Name of the Application Insights component.')
param applicationInsightsName string

@description('Log Analytics retention in days.')
@minValue(30)
@maxValue(730)
param retentionInDays int = 30

@description('Daily ingestion cap in GB. Use -1 for no cap. A small cap keeps a demonstration predictable.')
param dailyQuotaGb int = 1

@description('Allow public ingestion and query. The secure network profile can set these to Disabled once an Azure Monitor Private Link Scope is in place.')
@allowed([
  'Enabled'
  'Disabled'
])
param publicNetworkAccess string = 'Enabled'

@description('Resource tags.')
param tags object = {}

resource workspace 'Microsoft.OperationalInsights/workspaces@2025-02-01' = {
  name: logAnalyticsWorkspaceName
  location: location
  tags: tags
  properties: {
    sku: {
      name: 'PerGB2018'
    }
    retentionInDays: retentionInDays
    workspaceCapping: {
      dailyQuotaGb: dailyQuotaGb
    }
    features: {
      enableLogAccessUsingOnlyResourcePermissions: true
    }
    publicNetworkAccessForIngestion: publicNetworkAccess
    publicNetworkAccessForQuery: publicNetworkAccess
  }
}

resource applicationInsights 'Microsoft.Insights/components@2020-02-02' = {
  name: applicationInsightsName
  location: location
  tags: tags
  kind: 'web'
  properties: {
    Application_Type: 'web'
    WorkspaceResourceId: workspace.id
    IngestionMode: 'LogAnalytics'
    DisableIpMasking: false
    publicNetworkAccessForIngestion: publicNetworkAccess
    publicNetworkAccessForQuery: publicNetworkAccess
  }
}

@description('Resource id of the Log Analytics workspace.')
output logAnalyticsWorkspaceId string = workspace.id

@description('Name of the Log Analytics workspace.')
output logAnalyticsWorkspaceName string = workspace.name

@description('Workspace id, the customerId property, used by the monitoring workbook parameters.')
output logAnalyticsCustomerId string = workspace.properties.customerId

@description('Resource id of the Application Insights component.')
output applicationInsightsId string = applicationInsights.id

@description('Name of the Application Insights component.')
output applicationInsightsName string = applicationInsights.name
