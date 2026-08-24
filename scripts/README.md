# Operator scripts

PowerShell wrappers around Azure CLI and Bicep for the APIM Demo package.
Every script prints wide, plain output that reads well on a projector, fails loudly with a
specific next step, and writes runtime values only to the ignored `.demo-state` directory in
the repository root.

## Order of operations

| Step | Command | What it does |
|---|---|---|
| 1 | `.\Invoke-Preflight.ps1` | Read only validation of tooling, sign in, providers, region, names, model availability, quota, and permissions. |
| 2 | `.\Initialize-Entra.ps1 -AssignRoleToSignedInUser` | Creates the API registration and the public client registration, exposes the delegated scope, declares the four roles, and assigns exactly one role to you. No client secret. |
| 3 | `.\Deploy-Demo.ps1` | Subscription scope deployment. The template creates the resource group, the services, the APIs, and the policies. |
| 4 | `.\Seed-Search.ps1` | Creates the synthetic document index and uploads the documents with an Entra token. |
| 5 | `.\Get-DemoToken.ps1 -Role ProductAdmin` | Device code sign in for the persona that you assigned in step 2. |
| 6 | `.\Set-DemoMode.ps1 -Mode Live` | Points the REST Client collection at the gateway. Step 3 already does this. |
| 7 | `.\Test-Demo.ps1` | Runs every demonstration scenario and asserts the status codes. |
| 8 | `.\Remove-Demo.ps1` | Deletes only the recorded resource identifiers after a typed confirmation. |

Deployment scope and ownership matter here. `infra\main.bicep` is a subscription scope
template that owns the resource group, so `Deploy-Demo.ps1` runs
`az deployment sub create --location <deployment-location>` and never creates the resource
group itself. The template also deploys the OpenAPI definitions, version sets, revisions,
policy fragments, and API and operation policies, so the script does not import APIs or
policies afterwards. Importing them again would overwrite the version set configuration.

## Identity model

Microsoft guidance for testing a protected web API uses two registrations, and
`Initialize-Entra.ps1` creates both. One registration that both owns the API and requests a
token for its own identifier URI can fail with self token and consent errors, so the two are
kept separate.

| Registration | Purpose | Contents |
|---|---|---|
| API, default name `APIM Demo API` | The protected resource that API Management validates against. | Identifier URI `api://<api-application-id>`, delegated scope `access_as_user`, the four demonstration app roles, and a service principal that holds the role assignments. |
| Public client, default name `APIM Demo Public Client` | Runs the device code flow for the presenter. | Public client redirect URI, delegated permission to the API scope, and a service principal. No secret and no certificate. |

The public client is pre authorized on the API registration, so the device code sign in shows
no consent prompt. Use `-SkipPreAuthorization` to leave the consent prompt in place.

The API registration requests access token version 2, so the audience claim of a caller token
is the API application id rather than the identifier URI. That value is recorded as
`apiAudience` and is what the gateway validates. `Get-DemoToken.ps1` decodes every issued token
and stops the run unless the requested role is present, the audience matches the API
application id, and the authorized party matches the public client application id.

| Consumer | Value it uses |
|---|---|
| `Get-DemoToken.ps1` | `clientApplicationId` and `scope`, which is `api://<api-application-id>/access_as_user`. |
| `Deploy-Demo.ps1` and the gateway policies | `apiAudience` (the API application id), `entraClientApplicationId`, and `entraTenantId`. |
| `Remove-Demo.ps1 -IncludeEntra` | `createdObjectIds`, so teardown deletes exactly the two registrations that were created. |

## Preparing more than one persona

API Management selects the highest role present in the token, so one identity holds exactly
one demonstration role at a time. Role changes affect newly issued tokens only, and a token
that was issued earlier keeps its claims until it expires. That is what allows a presenter to
collect one token per persona in sequence before the demonstration:

```powershell
.\Initialize-Entra.ps1 -AssignRoleToSignedInUser -SignedInUserRole ProductAdmin
.\Get-DemoToken.ps1 -Role ProductAdmin

.\Initialize-Entra.ps1 -AssignRoleToSignedInUser -SignedInUserRole ProductEditor
.\Get-DemoToken.ps1 -Role ProductEditor

.\Initialize-Entra.ps1 -AssignRoleToSignedInUser -SignedInUserRole Partner.Read
.\Get-DemoToken.ps1 -Role Partner.Read

.\Initialize-Entra.ps1 -AssignRoleToSignedInUser -SignedInUserRole ReadOnly
.\Get-DemoToken.ps1 -Role ReadOnly

.\Set-DemoMode.ps1 -Mode Live
```

Each `Initialize-Entra.ps1` run removes the previous demonstration role from the signed in
user before it assigns the new one, and fails clearly when the removal is not permitted.

Rehearsal without Azure needs only two commands:

```powershell
.\Start-Fallback.ps1
.\Test-Demo.ps1
```

## Scripts

| Script | Purpose | Notable parameters |
|---|---|---|
| `Invoke-Preflight.ps1` | Environment validation before any deployment. | `-SubscriptionId`, `-Location`, `-DeploymentProfile`, `-SkipModelDiscovery`, `-WarnOnly` |
| `Initialize-Entra.ps1` | API registration, public client registration, and one persona role. | `-AssignRoleToSignedInUser`, `-SignedInUserRole`, `-SkipPreAuthorization`, `-WhatIf` |
| `Deploy-Demo.ps1` | Subscription scope deployment, state capture, client preparation. | `-Location`, `-DeploymentLocation`, `-DeploymentProfile`, `-TemplateFile`, `-ParameterFile`, `-SeedPrincipalId`, `-SkipPreflight`, `-SkipClientConfig`, `-WhatIf` |
| `Seed-Search.ps1` | Index creation and document upload. | `-RecreateIndex`, `-SearchApiVersion`, `-WhatIf` |
| `Get-DemoToken.ps1` | Device code token, or a synthetic local token. | `-Role`, `-Mode`, `-ShowToken`, `-Expired` |
| `Set-DemoMode.ps1` | One command switch between fallback and live. | `-Mode`, `-GatewayUrl`, `-SubscriptionKey`, `-PartnerSubscriptionKey`, `-Port` |
| `Start-Fallback.ps1` | Start, stop, restart, or report the local fallback server. | `-Port`, `-Stop`, `-Status`, `-Restart`, `-Foreground` |
| `Test-Demo.ps1` | Scenario tests against either mode. | `-BaseUrl`, `-Mode`, `-SubscriptionKey`, `-SkipRateLimit` |
| `Remove-Demo.ps1` | Teardown of recorded resources. | `-ConfirmPhrase`, `-IncludeResourceGroup`, `-IncludeEntra`, `-PurgeSoftDeleted`, `-NonInteractive` |
| `lib\ApimDemo.Common.psm1` | Shared output, state, Azure CLI, HTTP, and token helpers. | imported by every script |

## What Deploy-Demo passes to the template

The script builds `infra\main.bicep` locally, reads the parameters that the template actually
declares, and passes only those. It stops before deploying when a value that the demonstration
depends on is missing, rather than deploying a gateway that rejects every call.

| Source | Template parameters |
|---|---|
| Command line and configuration file | `location`, `resourceGroupName`, `namePrefix`, `apimServiceName`, `apimSkuName`, `apimSkuCapacity`, `publisherEmail`, `publisherName`, `logAnalyticsRetentionInDays`, `searchSkuName`, `searchIndexName`, `foundryLocation`, `modelDeploymentName`, `modelCapacity`, `contentSafetySkuName`, `rateLimitCalls`, `llmTokensPerMinute`, `cacheDurationSeconds` |
| Deployment profile | `networkProfile`, where `balanced` maps to `public` and `secure` maps to `secure-network` |
| `.demo-state\preflight.json` | `modelName`, `modelVersion`, `modelSkuName` |
| `.demo-state\entra.json` | `entraTenantId`, `entraClientApplicationId`, `apiAudience` |
| Signed in user | `seedPrincipalId`, `seedPrincipalType` |

`-ParameterFile` replaces all of that with a `.bicepparam` or ARM parameters file, because
Azure CLI does not accept a parameter file and inline parameters together. The script compiles
the file locally and refuses to deploy when `publisherEmail`, `entraClientApplicationId`, or
`apiAudience` is missing or still set to a sample value.

## Configuration

Copy the example and edit the copy. The local copy is ignored by `scripts\.gitignore`.

```powershell
Copy-Item .\demo-config.example.json .\demo-config.local.json
```

Every script accepts `-ConfigPath` to point at a different file. Command line parameters
always win over the configuration file.

### Names that the whole package agrees on

`demo-config.example.json` is the single place these names are declared. The API contracts in
`apis\`, the gateway policies in `policies\`, and the templates in `infra\` use the same values,
and `tests\Test-IntegrationContracts.ps1` fails the package when they drift apart.

| Concept | Value |
|---|---|
| Resource group | `rg-apim-demo` |
| Name prefix | `apim-demo` |
| API Management service | `apim-demo`, so the gateway host is `apim-demo.azure-api.net` |
| API identifiers | `products-api`, `document-search-api`, `ai-assistant-api` |
| Caller facing paths | `products/v1`, `documents/v1`, `assistant/v1` |
| API Management products | `apim-demo-internal` (all three APIs), `apim-demo-partner` (no AI Assistant) |
| Subscription resources | `apim-demo-internal-sub`, `apim-demo-partner-sub` |
| Search index | `demo-product-documents` |
| Chat model deployment | `apim-demo-chat` |
| Entra registrations | `APIM Demo API`, `APIM Demo Public Client` |
| Demonstration roles | `ProductAdmin`, `ProductEditor`, `Partner.Read`, `ReadOnly` |
| Teardown phrase | `DELETE APIM DEMO` |

## Safety rules that the scripts enforce

| Rule | Where |
|---|---|
| No client secret is created, requested, or stored. The demo uses the device code flow. | `Initialize-Entra.ps1` stops if either registration carries a credential. |
| The API and the client are separate registrations. | `Initialize-Entra.ps1` follows the documented pattern for testing a protected web API. |
| One identity holds exactly one demonstration role. | `Initialize-Entra.ps1` removes the previous role on the API service principal before assigning the selected one, and fails when removal is refused. |
| Search seeding uses an Entra token with Search Service Contributor and Search Index Data Contributor, never an admin key. | `Seed-Search.ps1` requests a data plane token and checks both role assignments. |
| Model availability is discovered at run time, never assumed. | `Invoke-Preflight.ps1` reads the region model catalog and the quota counters. |
| The deployment scope matches the template. | `Deploy-Demo.ps1` verifies the compiled template is subscription scope and runs `az deployment sub create`. |
| Template parameters are discovered from the built template. | `Deploy-Demo.ps1` passes only declared parameters and stops when a required value is missing. |
| APIs and policies are deployed once, by the template. | `Deploy-Demo.ps1` performs no `apim api import` and no policy import. |
| The gateway subscription keys are never printed. | `Deploy-Demo.ps1` writes both product keys only to `.demo-state\apim-subscription.json`. |
| Subscription resource names are never guessed. | `Deploy-Demo.ps1` reads the `subscriptionNames` deployment output, requires exactly the two names that `demo-config.example.json` declares, and stops when the output is absent, the wrong size, or carries a name the configuration does not know. |
| A successful deployment never leaves a missing key behind. | If either `listSecrets` call fails, `Deploy-Demo.ps1` stops rather than continuing, because `Set-DemoMode.ps1` would otherwise write a non secret sentinel into `client\.env` and every live request would fail with a misleading 401. |
| Product entitlement is honored by the test tooling. | `Test-Demo.ps1` sends the partner key for every `Partner.Read` scenario and expects 403 on the AI Assistant API. |
| Teardown deletes exact recorded identifiers only. | `Remove-Demo.ps1` refuses to run when `.demo-state\deployment.json` is absent. |
| Teardown requires a typed confirmation. | The phrase is `DELETE APIM DEMO`. |
| Tokens and keys never enter the repository. | Everything runtime is written to `.demo-state`, which is ignored by git. |
| Token values are not printed by default. | `Get-DemoToken.ps1` hides the value unless `-ShowToken` is supplied. |

## Local state

`.demo-state` is created on demand in the repository root and is ignored by git.

| File | Written by | Contents |
|---|---|---|
| `preflight.json` | `Invoke-Preflight.ps1` | Findings and the selected model. |
| `entra.json` | `Initialize-Entra.ps1` | API and public client application ids and object ids, service principal ids, identifier URI, delegated scope, role identifiers, assigned persona role, and every created object id for exact teardown. |
| `deployment.json` | `Deploy-Demo.ps1` | Unwrapped deployment outputs, every created resource identifier, and the identity values that were passed. |
| `apim-subscription.json` | `Deploy-Demo.ps1` | Both gateway subscription keys, each recorded under its product id and subscription resource name, plus the `subscriptionNames` output the names came from. Treat this file as a credential. |
| `search.json` | `Seed-Search.ps1` | Index name, document counts, and the note that no admin key was used. |
| `token-<role>.json` | `Get-DemoToken.ps1` | One access token. Treat this file as a credential. |
| `test-results.json` | `Test-Demo.ps1` | Scenario outcomes. |
| `fallback.json` | the fallback server | Process identity for a clean stop. |
| `validation.json` | `tests\Validate-Package.ps1` | Package validation document. |

## Requirements

| Requirement | Notes |
|---|---|
| PowerShell 5.1 or PowerShell 7 | Scripts are written for both. |
| Azure CLI | Needed only for the Azure facing scripts. |
| Bicep | `az bicep install` if `Invoke-Preflight.ps1` reports it missing. |
| Permissions | Contributor or Owner to deploy, plus User Access Administrator or Owner to assign the data plane roles. |

The fallback server, `Set-DemoMode.ps1`, `Get-DemoToken.ps1 -Mode Fallback`, and
`Test-Demo.ps1` in fallback mode need none of the Azure requirements.
