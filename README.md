# Azure API Management and AI Gateway Demo

A public, vendor-neutral 45-minute Azure API Management demonstration package. It shows governed
access to a sample Products API, a Document Search API backed by Azure AI Search, and an AI
Assistant API backed by Microsoft Foundry, using only synthetic sample data.

> Every product, document, person, supplier, identifier, and model response in this repository is
> synthetic. This is a pattern demonstration, not a production reference implementation. It is not
> tied to any organization or industry, it implies no endorsement, and it is not a certification.
> No Azure resources were deployed while this package was authored, so nothing here is a claim of
> live Azure validation.

Licensed under the [MIT License](LICENSE). Fork it, adapt it, and present it.

## What the demo covers

- Core API Management: OpenAPI import, products, subscriptions, developer portal, policies,
  versions, revisions, caching, transformation, and analytics
- Security: Microsoft Entra tokens, JWT validation, subscription keys, partner address controls,
  request validation, managed identity, least privilege, rate limits, and audit correlation
- Azure AI Search: a managed-identity proxy, claim-derived role and classification filters, query
  shaping, projected results, and role-safe response caching
- Microsoft Foundry: secure model proxying, content safety, prompt shield, token limits, token
  metrics, and grounded responses with citations
- Governance: synthetic data handling, data minimization, human review, external sharing controls,
  cost controls, and responsible AI talking points

## Demonstration surface

| API | Path suffix | Operations |
|---|---|---|
| Products API | `products/v1` | `listProducts`, `getProductById`, `listProductDocuments`, `getProductsApiHealth` |
| Document Search API | `documents/v1` | `searchDocuments`, `getDocumentById`, `getDocumentSearchApiHealth` |
| AI Assistant API | `assistant/v1` | `createProductSummary`, `createGroundedResearch`, `createSafetyReview`, `getAssistantHealth` |

| Role claim | Max access level | Scope |
|---|---:|---|
| `ProductAdmin` | 4 | Broadest sample access, including `Confidential` material |
| `ProductEditor` | 3 | Standard and `Restricted` material |
| `Partner.Read` | 2 | Partner shared products only, no AI Assistant API |
| `ReadOnly` | 1 | `Public` sample summaries only |

Classifications are `Public`, `Internal`, `Restricted`, and `Confidential`. Two API Management
products carry the entitlements.

| Product id | Display name | Subscription resource | Audience |
|---|---|---|---|
| `apim-demo-internal` | Internal Catalog Staff | `apim-demo-internal-sub` | `ProductAdmin`, `ProductEditor`, `ReadOnly` |
| `apim-demo-partner` | External Reseller Partner | `apim-demo-partner-sub` | `Partner.Read` |

## Presentation timing

| Time | Section |
|---|---|
| 0-3 minutes | Context and agenda |
| 3-12 minutes | Demo 1, core API Management |
| 12-22 minutes | Demo 2, security benefits |
| 22-33 minutes | Demo 3, API Management and Azure AI Search |
| 33-42 minutes | Demo 4, API Management and Microsoft Foundry |
| 42-45 minutes | Wrap-up and Q&A |

The complete script, cut paths, and recovery notes are in
[presenter/presenter-guide.md](presenter/presenter-guide.md).

## Architecture

The default balanced profile uses API Management Standard v2 with public Azure service endpoints
protected by Microsoft Entra ID, managed identity, and Azure RBAC. It is the fastest profile to
stand up for a session and requires no virtual network.

The optional secure-network profile disables public network access on the data and AI services and
reaches them through private endpoints and private DNS from an API Management instance with
outbound virtual network integration. The application contract, the policies, and the identity
model are identical in both profiles, so only network reachability changes. It needs additional
networking, DNS, and approval work, so use it for architecture discussion rather than for a first
session.

See [architecture/architecture.md](architecture/architecture.md) for diagrams, request flows, trust
boundaries, the claim-derived retrieval design, and the profile comparison.

## Package map

| Path | Purpose |
|---|---|
| [.azure/deployment-plan.md](.azure/deployment-plan.md) | Implementation decisions and validation results |
| [apis](apis) | OpenAPI contracts for the Products, Document Search, and AI Assistant APIs |
| [data](data) | Synthetic product and document records, the role model, and the search index definition |
| [infra](infra) | Bicep entrypoints, modules, and balanced and secure parameter profiles |
| [policies](policies) | API Management security, search, AI gateway, and grounded research policies |
| [scripts](scripts) | Preflight, deployment, identity, token, seed, test, fallback, and teardown commands |
| [client/apim-demo.http](client/apim-demo.http) | Sequenced REST Client demonstration calls |
| [monitoring](monitoring) | KQL query blocks, the Azure Monitor workbook, and its deployment template |
| [presenter](presenter) | Presenter guide, slides, governance notes, rehearsal, and troubleshooting |
| [fallback](fallback) | Offline deterministic responses and recovery instructions |
| [tests](tests) | Local package validation and fallback smoke checks |

## Prerequisites for a live Azure run

- PowerShell 7 or later
- Azure CLI with Bicep support
- An Azure subscription where you can create resources and role assignments
- Permission to create separate Microsoft Entra API and public-client registrations, or help from
  a tenant administrator
- A region with API Management Standard v2, Azure AI Search, Microsoft Foundry model capacity, and
  Azure AI Content Safety
- A resource naming prefix and a publisher email address you are willing to use

Model names, versions, SKUs, and capacity vary by subscription and region. The setup flow checks
the current catalog and quota before deployment instead of assuming a particular model is available.

## Prepare the live environment

Run these steps before the presentation, not during the 45-minute session.

```powershell
# 1. Create a local, ignored configuration file and review its values.
Copy-Item .\scripts\demo-config.example.json .\scripts\demo-config.local.json

# 2. Sign in.
az login

# 3. Check the subscription, region, quota, and permissions before deploying.
.\scripts\Invoke-Preflight.ps1

# 4. Create the Entra API and public client, then prepare one token per persona.
foreach ($role in @('ProductAdmin', 'ProductEditor', 'Partner.Read', 'ReadOnly')) {
  .\scripts\Initialize-Entra.ps1 -AssignRoleToSignedInUser -SignedInUserRole $role
  .\scripts\Get-DemoToken.ps1 -Role $role
}

# 5. Deploy the balanced profile after preflight succeeds.
.\scripts\Deploy-Demo.ps1 `
  -SubscriptionId "<subscription-id>" `
  -Location "<supported-region>"

# 6. Seed the synthetic search index.
.\scripts\Seed-Search.ps1

# 7. Run deployed smoke tests.
.\scripts\Test-Demo.ps1 -Mode Live
```

Each persona is assigned one role at a time, because API Management selects the highest role
present in the token. Use `infra\secure-network.bicepparam` only after reviewing the additional
network, DNS, permission, and cost requirements documented in the architecture guide.

Runtime identifiers, tokens, and API Management subscription keys are written only to
`.demo-state`, which is ignored by source control. Do not copy that directory into presentation
materials or commits.

## Run the offline fallback

The fallback is intended for rehearsals and live network failures. It serves the same routes from
synthetic fixtures on `http://localhost:7071`, so the demonstration narrative survives a bad
network. It does not prove live Azure behavior.

```powershell
.\scripts\Start-Fallback.ps1
.\scripts\Test-Demo.ps1 -Mode Fallback
```

Use the exact stop switch after rehearsal:

```powershell
.\scripts\Start-Fallback.ps1 -Stop
```

See [fallback/README.md](fallback/README.md) for route behavior and presenter recovery steps, and
[client/README.md](client/README.md) for how the REST Client collection switches between live and
fallback hosts.

## Local validation

No Azure resources were deployed while this package was created. Local validation is driven by:

```powershell
.\tests\Validate-Package.ps1
```

This compiles Bicep where the installed CLI supports the selected contracts, parses the
PowerShell, XML, JSON, OpenAPI, and workbook assets, checks cross-references between documents and
files, and exercises the local fallback routes. Deployed-only behavior such as API Management
policy acceptance, model quota, Entra consent, portal publication, private DNS, and live telemetry
still requires your own subscription.

## Public repository safety

This repository is intended to be public, so it is built to hold no secrets.

- All data is synthetic. There is no real record, no personal data, and no commercial material.
- No key, connection string, client secret, token, or subscription key is committed. The gateway
  reaches every backend with its managed identity.
- Generated runtime state lives in `.demo-state`, and local configuration lives in
  `scripts\demo-config.local.json`. Both are ignored by [.gitignore](.gitignore).
- No tenant id, subscription id, resource id, or gateway hostname is stored in the repository. The
  monitoring workbook ships with a placeholder resource binding for the same reason.
- Before sharing a fork, re-run `.\tests\Validate-Package.ps1` and confirm `git status` shows no
  ignored artifact staged for commit.

## Presenter materials

- [Presenter guide](presenter/presenter-guide.md)
- [Slide outline](presenter/slide-outline.md)
- [Rehearsal checklist](presenter/rehearsal-checklist.md)
- [Troubleshooting guide](presenter/troubleshooting.md)
- [Governance talking points](presenter/governance-talking-points.md)
- [Monitoring queries](monitoring/queries.kql) and the
  [monitoring workbook](monitoring/workbook.json)

## Teardown

Review the recorded resource ids before removing anything. The teardown script requires an explicit
confirmation phrase and targets only the resource group and Entra objects recorded for this demo.

```powershell
.\scripts\Remove-Demo.ps1 -ConfirmPhrase 'DELETE APIM DEMO'
```

Do not use the teardown command against a shared resource group.

## Production considerations

This is a demonstration package, not a production reference implementation. Before adopting any
pattern, complete your own architecture, security, privacy, records management, accessibility,
model risk, and legal reviews. The secure-network profile, immutable audit export, security
monitoring integration, disaster recovery, CI/CD, formal model evaluation, and organization-specific
retention controls all require separate design and validation.
