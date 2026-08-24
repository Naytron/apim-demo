#Requires -Version 5.1
<#
.SYNOPSIS
    Deletes the APIM Demo resources that Deploy-Demo.ps1 recorded.

.DESCRIPTION
    This script is destructive. It only deletes the exact resource identifiers that are
    recorded in .demo-state\deployment.json. It never searches for resources by pattern,
    never deletes a resource group that was not recorded, and refuses to run when no
    deployment state is present.

    An explicit typed confirmation phrase is required. Supply -ConfirmPhrase to run without
    a prompt in an automated context.

.PARAMETER ConfirmPhrase
    Must be the exact phrase DELETE APIM DEMO. Without it the script prompts.

.PARAMETER IncludeResourceGroup
    Also delete the recorded resource group after the recorded resources are removed.

.PARAMETER IncludeEntra
    Also delete the Microsoft Entra ID registrations that Initialize-Entra.ps1 recorded. Both
    the API registration and the public client registration are deleted by their recorded
    object ids. Deleting an application removes its service principal with it.

.PARAMETER PurgeSoftDeleted
    Purge soft deleted API Management, Cognitive Services, and Log Analytics resources so
    that the names can be reused immediately.

.PARAMETER KeepState
    Keep the .demo-state files after teardown. State is removed by default.

.PARAMETER NonInteractive
    Never prompt. Requires -ConfirmPhrase.

.EXAMPLE
    .\Remove-Demo.ps1

.EXAMPLE
    .\Remove-Demo.ps1 -ConfirmPhrase 'DELETE APIM DEMO' -IncludeResourceGroup -PurgeSoftDeleted -NonInteractive
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param(
    [string]$ConfirmPhrase,
    [switch]$IncludeResourceGroup,
    [switch]$IncludeEntra,
    [switch]$PurgeSoftDeleted,
    [switch]$KeepState,
    [switch]$NonInteractive
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path -Path $PSScriptRoot -ChildPath 'lib\ApimDemo.Common.psm1') -Force

$expectedPhrase = 'DELETE APIM DEMO'

Write-DemoBanner -Title 'APIM Demo teardown' -Subtitle 'Destructive. Deletes only the recorded resource identifiers.'

$deployment = Read-DemoState -Name 'deployment'
if ($null -eq $deployment) {
    Stop-DemoWithError -Message 'No deployment state was found, so there is nothing that this script is allowed to delete.' `
        -Guidance 'Teardown intentionally refuses to search for resources. Delete the resource group manually if you know it is correct.'
}

$subscriptionId = [string]$deployment.subscriptionId
$resourceGroupName = [string]$deployment.resourceGroupName
$location = [string]$deployment.location

$recordedResources = @()
if ($deployment.PSObject.Properties['resources']) { $recordedResources = @($deployment.resources) }

Write-DemoItem -Label 'Subscription' -Value $subscriptionId
Write-DemoItem -Label 'Resource group' -Value $resourceGroupName
Write-DemoItem -Label 'Location' -Value $location
Write-DemoItem -Label 'Recorded resources' -Value "$($recordedResources.Count)"
Write-DemoItem -Label 'Delete resource group' -Value ($(if ($IncludeResourceGroup) { 'yes' } else { 'no' }))
Write-DemoItem -Label 'Delete Entra registrations' -Value ($(if ($IncludeEntra) { 'yes, API and public client' } else { 'no' }))

Write-DemoSection -Text 'Exact deletion list'
foreach ($resource in $recordedResources) {
    Write-Host ("   {0}" -f $resource.id) -ForegroundColor Yellow
}

if ($recordedResources.Count -eq 0) {
    Write-DemoWarn 'No individual resources are recorded.'
}

Write-Host ''
Write-Host '  This operation cannot be undone.' -ForegroundColor Red

$confirmed = Test-DemoConfirmation -ExpectedPhrase $expectedPhrase -SuppliedPhrase $ConfirmPhrase -NonInteractive:$NonInteractive
if (-not $confirmed) {
    Write-Host ''
    Write-DemoWarn 'Teardown cancelled. Nothing was deleted.'
    Write-Host ''
    return
}

Assert-DemoTool -Name 'az' -InstallGuidance 'Install the Azure CLI from https://learn.microsoft.com/cli/azure/install-azure-cli'

$deletionOrder = @(
    'Microsoft.ApiManagement/service',
    'Microsoft.CognitiveServices/accounts',
    'Microsoft.Search/searchServices',
    'Microsoft.Insights/components',
    'microsoft.insights/components',
    'Microsoft.OperationalInsights/workspaces',
    'Microsoft.Network/privateEndpoints',
    'Microsoft.Network/privateDnsZones',
    'Microsoft.Network/virtualNetworks'
)

function Get-DeletionRank {
    param([Parameter(Mandatory)][string]$ResourceType)

    for ($index = 0; $index -lt $deletionOrder.Count; $index++) {
        if ($deletionOrder[$index] -eq $ResourceType) { return $index }
    }
    return 100
}

$ordered = @($recordedResources | Sort-Object -Property @{ Expression = { Get-DeletionRank -ResourceType ([string]$_.type) } })

Write-DemoSection -Text 'Deleting recorded resources'

$deleted = 0
$missing = 0
$failed = New-Object System.Collections.Generic.List[string]

foreach ($resource in $ordered) {
    $resourceId = [string]$resource.id
    if (-not $resourceId) { continue }

    if (-not $PSCmdlet.ShouldProcess($resourceId, 'Delete resource')) { continue }

    $result = Invoke-AzCommand -Arguments @('resource', 'delete', '--ids', $resourceId, '--subscription', $subscriptionId) -AllowFailure

    if ($result.Ok) {
        Write-DemoOk ("deleted {0}" -f $resource.name)
        $deleted++
    }
    elseif ($result.Output -match 'ResourceNotFound|could not be found|does not exist') {
        Write-DemoInfo ("already absent: {0}" -f $resource.name)
        $missing++
    }
    else {
        Write-DemoFail ("could not delete {0}" -f $resource.name)
        Write-DemoInfo $result.Output
        $failed.Add($resourceId)
    }
}

if ($PurgeSoftDeleted) {
    Write-DemoSection -Text 'Purging soft deleted resources'

    $apimName = [string]$deployment.apimName
    if ($apimName -and $PSCmdlet.ShouldProcess($apimName, 'Purge soft deleted API Management service')) {
        $purge = Invoke-AzCommand -Arguments @(
            'apim', 'deletedservice', 'purge', '--service-name', $apimName, '--location', $location, '--subscription', $subscriptionId
        ) -AllowFailure
        if ($purge.Ok) { Write-DemoOk ("purged API Management {0}" -f $apimName) }
        else { Write-DemoWarn ("API Management purge reported: " + $purge.Output) }
    }

    foreach ($accountName in @([string]$deployment.foundryAccount)) {
        if (-not $accountName) { continue }
        if ($PSCmdlet.ShouldProcess($accountName, 'Purge soft deleted Cognitive Services account')) {
            $purge = Invoke-AzCommand -Arguments @(
                'cognitiveservices', 'account', 'purge', '--name', $accountName,
                '--resource-group', $resourceGroupName, '--location', $location, '--subscription', $subscriptionId
            ) -AllowFailure
            if ($purge.Ok) { Write-DemoOk ("purged Cognitive Services account {0}" -f $accountName) }
            else { Write-DemoWarn ("Cognitive Services purge reported: " + $purge.Output) }
        }
    }

    $workspaces = @($recordedResources | Where-Object { [string]$_.type -eq 'Microsoft.OperationalInsights/workspaces' })
    foreach ($workspace in $workspaces) {
        if ($PSCmdlet.ShouldProcess([string]$workspace.name, 'Force delete Log Analytics workspace')) {
            $purge = Invoke-AzCommand -Arguments @(
                'monitor', 'log-analytics', 'workspace', 'delete', '--name', [string]$workspace.name,
                '--resource-group', $resourceGroupName, '--subscription', $subscriptionId, '--force', 'true', '--yes'
            ) -AllowFailure
            if ($purge.Ok) { Write-DemoOk ("purged workspace {0}" -f $workspace.name) }
            else { Write-DemoWarn ("Workspace purge reported: " + $purge.Output) }
        }
    }
}

if ($IncludeResourceGroup) {
    Write-DemoSection -Text 'Deleting the recorded resource group'

    if ($PSCmdlet.ShouldProcess($resourceGroupName, 'Delete resource group')) {
        $result = Invoke-AzCommand -Arguments @(
            'group', 'delete', '--name', $resourceGroupName, '--subscription', $subscriptionId, '--yes', '--no-wait'
        ) -AllowFailure

        if ($result.Ok) {
            Write-DemoOk ("Deletion of resource group {0} started." -f $resourceGroupName)
        }
        else {
            Write-DemoFail ("The resource group could not be deleted: " + $result.Output)
            $failed.Add($resourceGroupName)
        }
    }
}

if ($IncludeEntra) {
    Write-DemoSection -Text 'Deleting the recorded application registrations'

    $entra = Read-DemoState -Name 'entra'
    if ($null -eq $entra) {
        Write-DemoWarn 'No identity state was recorded, so no application was deleted.'
    }
    else {
        $applicationTargets = New-Object System.Collections.Generic.List[object]

        if ($entra.PSObject.Properties['createdObjectIds']) {
            foreach ($item in @($entra.createdObjectIds)) {
                if ([string]$item.type -ne 'application') { continue }
                $applicationTargets.Add([pscustomobject]@{
                        Label    = [string]$item.displayName
                        ObjectId = [string]$item.objectId
                        AppId    = [string]$item.applicationId
                    })
            }
        }

        if ($applicationTargets.Count -eq 0) {
            foreach ($pair in @(
                    @{ Name = 'apiApplicationId'; Label = 'API registration' },
                    @{ Name = 'clientApplicationId'; Label = 'public client registration' },
                    @{ Name = 'applicationId'; Label = 'application registration' }
                )) {
                if ($entra.PSObject.Properties[$pair.Name] -and [string]$entra.($pair.Name)) {
                    $applicationTargets.Add([pscustomobject]@{
                            Label    = [string]$pair.Label
                            ObjectId = [string]$entra.($pair.Name)
                            AppId    = [string]$entra.($pair.Name)
                        })
                }
            }
        }

        if ($applicationTargets.Count -eq 0) {
            Write-DemoWarn 'The identity state records no application identifiers, so nothing was deleted.'
        }

        foreach ($target in $applicationTargets) {
            $identifier = if ($target.ObjectId) { $target.ObjectId } else { $target.AppId }

            if ($PSCmdlet.ShouldProcess($identifier, ("Delete the {0}" -f $target.Label))) {
                $result = Invoke-AzCommand -Arguments @('ad', 'app', 'delete', '--id', $identifier) -AllowFailure

                if ($result.Ok) {
                    Write-DemoOk ("Deleted {0} ({1}). Its service principal was removed with it." -f $target.Label, $target.AppId)
                }
                elseif ($result.Output -match 'ResourceNotFound|does not exist|Request_ResourceNotFound') {
                    Write-DemoInfo ("already absent: {0}" -f $target.Label)
                }
                else {
                    Write-DemoFail ("The {0} could not be deleted: {1}" -f $target.Label, $result.Output)
                    $failed.Add($identifier)
                }
            }
        }
    }
}

Write-DemoSection -Text 'Teardown summary'
Write-DemoItem -Label 'Resources deleted' -Value "$deleted"
Write-DemoItem -Label 'Already absent' -Value "$missing"
Write-DemoItem -Label 'Failures' -Value "$($failed.Count)"

if ($failed.Count -gt 0) {
    Write-Host ''
    Write-DemoFail 'Some resources could not be deleted. State files were kept so that teardown can be retried.'
    foreach ($item in $failed) { Write-Host ("   {0}" -f $item) -ForegroundColor Yellow }
    Write-Host ''
    exit 1
}

if (-not $KeepState) {
    Write-DemoSection -Text 'Clearing local state'
    foreach ($name in @('deployment', 'search', 'preflight', 'test-results', 'apim-subscription',
            'token-productAdmin', 'token-productEditor', 'token-partner-read', 'token-readonly')) {
        Remove-DemoStateItem -Name $name
    }
    if ($IncludeEntra) { Remove-DemoStateItem -Name 'entra' }
    Write-DemoInfo 'The fallback state file is left alone because the fallback server is a local process.'
}

Write-Host ''
Write-DemoOk 'Teardown complete.'
Write-Host ''
