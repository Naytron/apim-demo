# Package validation

Local checks that prove the demonstration package is ready. Nothing here calls Azure and
nothing changes a resource.

```powershell
.\tests\Validate-Package.ps1
```

Exit code 0 means every check passed. Exit code 1 means at least one check failed, and the
failing checks are listed again at the end of the run.

## Suites

| Suite | Script | What it proves |
|---|---|---|
| Script and content | `Test-ScriptSyntax.ps1` | Every PowerShell file parses, declares help and strict mode, contains only ASCII text, has no unfinished work markers, has no empty catch block, and contains no secret or admin key usage. |
| Data and contracts | `Test-DataAndContracts.ps1` | Every JSON asset parses, the three OpenAPI contracts are structurally valid, every internal reference resolves, and the data, the contracts, the fallback routes, and the REST Client collection all agree. |
| Deployment and identity | `Test-IntegrationContracts.ps1` | Static analysis of the faults that only appear during a real deployment. See the table below. |
| Fallback scenarios | `Test-FallbackScenarios.ps1` | The fallback server starts, serves the documented 200, 400, 401, 403, 404, and 429 outcomes, filters by role, reports cache transitions, enforces real counters, and stops cleanly. |

Each suite can also be run on its own and returns a summary object.

```powershell
.\tests\Test-ScriptSyntax.ps1
.\tests\Test-DataAndContracts.ps1
.\tests\Test-IntegrationContracts.ps1
.\tests\Test-FallbackScenarios.ps1 -Port 7079
```

## Deployment and identity regressions

`infra\main.bicep` and the operator scripts have to agree on details that a local run cannot
exercise. These checks compare the scripts against the template and fail when they drift.

| Check | Fault it prevents |
|---|---|
| Subscription scope deployment | Deploying a `targetScope = 'subscription'` template with `az deployment group create`, which fails at submit time. |
| No separate resource group creation | Creating the resource group twice, when the template already owns it. |
| Non mutating what if path | A `-WhatIf` run that reaches a create call. |
| Parameter map matches the template | Passing `apimPublisherEmail` when the template declares `publisherEmail`, or omitting `modelSkuName`. |
| Every template parameter without a default is supplied | A deployment that stops on a missing required parameter such as `publisherEmail`. |
| Network profile translation | Sending `balanced` or `secure` where the template expects `public` or `secure-network`. |
| Identity values are read from state | Deploying with a placeholder application id, which makes the gateway reject every caller token. |
| Parameter file validation | Accepting a parameter file that still carries placeholder identity values. |
| Seeding principal | Losing the Search seeding role assignment because no object id was passed. |
| No API or policy import after deployment | Overwriting the version set, revision, and policy configuration that the template created. |
| Output unwrapping | Recording an output envelope object instead of its `value`. |
| Subscription key handling | Losing the gateway key, or printing it to the console. |
| Single role assignment | Assigning all four roles to one identity, which makes the ProductEditor, Partner.Read, and ReadOnly personas unreachable because API Management selects the highest role in the token. |
| Token version and claim checks | Requesting a version 1 token, or skipping the role, audience, and authorized party checks that the gateway performs. |
| Two registration model | Collapsing the API registration and the public client into one application, which breaks the delegated scope and the audience claim. |
| Distinct product keys | Reusing one subscription key for both products, which hides the entitlement boundary. |
| Unknown key behavior | Defaulting an unrecognized subscription key to a product instead of refusing it. |
| Success header parity | Advertising a success header in a contract that no policy actually emits, or marking a header fallback only when the gateway does emit it. |
| Teardown safety | Deleting anything other than the exact identifiers recorded in `.demo-state\deployment.json`, or running teardown without the typed phrase. |

## Cross scope naming contract

`infra\` and `policies\` are owned by other scopes. `Test-IntegrationContracts.ps1` does not
rewrite them, but it does state the names the runtime and tooling assets rely on and fails
when a folder exists and still carries the earlier vocabulary.

| Check | What it requires |
|---|---|
| Policy folders | `policies\products-api`, `policies\document-search`, and `policies\ai-assistant`, with no folder from the earlier domain left behind. |
| Policy fragments | Every fragment file uses the `demo-` prefix, and every fragment the policies include is present. |
| Infrastructure names | `infra\` declares `rg-apim-demo`, `apim-demo`, `demo-product-documents`, `apim-demo-chat`, `apim-demo-internal`, and `apim-demo-partner` as quoted values, taken from `scripts\demo-config.example.json`. The comparison is anchored on the quotes, so a longer name that merely contains the value cannot satisfy it. |
| Infrastructure API identifiers | `infra\` declares `products-api`, `document-search-api`, and `ai-assistant-api`. |
| Infrastructure API paths | `infra\` declares `products/v1`, `documents/v1`, and `assistant/v1`. |
| Product and subscription names | The four Bicep parameter defaults in `infra\modules\apim-products.bicep` are read with an anchored expression and compared for exact case sensitive equality with the configuration values that `Deploy-Demo.ps1` validates the deployment output against. |
| Subscription output | `infra\modules\apim-products.bicep` exposes `output subscriptionNames` with exactly two entries, and `infra\main.bicep` surfaces it, because the deployment script reads it and stops when it is absent. |

A missing folder is reported as `PENDING`. A folder that is present but disagrees is a
failure, because the package would otherwise contradict itself.

## Behavior parity with the live policies

The fallback server stands in for the gateway during a rehearsal, so a difference in what a caller
observes would be invisible on stage and wrong in a review. These checks compare the fallback
implementation against the policy source directly.

| Check | Fault it prevents |
|---|---|
| Ordered product denial model | A reordering that turns a confidential denial into `classification_denied`, or a partner scope denial into `insufficient_role`. Both the fragment decision order and the code each decision resolves to are compared by position. |
| One shared authorization gate | `getProductById` and `listProductDocuments` drifting apart, so the same caller is denied by one and allowed by the other. |
| Parent gate before assembly | A denied document list returning 200 with an empty page, which confirms the product exists. |
| Document non disclosure | `getDocumentById` returning 403 for a withheld document, which leaks the existence of restricted material through the status code. |
| Reserved search control list | The fallback accepting a control property that the gateway rejects, or the two lists drifting apart. The names are extracted from both sources and compared as sets. |
| Search filter clause order | A `filterApplied` value that reads differently on screen in the two modes. |
| Subscription key retrieval | Hardcoded subscription resource names, a collapsed array output, a partial key read that continues with a sentinel, or a product association derived from array position. |

## Cross reference checks

The data and contract suite compares assets against each other rather than checking each one
in isolation:

| Check | Detail |
|---|---|
| Role visibility | The visible product and document counts for all four roles are recomputed from `data\products.json` and `data\documents.json`, and compared with the documented expectations of 8, 7, 3, 2 products and 16, 15, 5, 3 documents. |
| Identifier integrity | Every product references documents that exist, every document references a product that exists, and every classification matches its access level. |
| Contract examples | Every product and document identifier used in a contract example exists in the data, apart from the reserved identifiers that must never exist. |
| Fallback coverage | Every path and method in the contracts is implemented as a route in the fallback server. |
| Collection coverage | Every request in `client\apim-demo.http` maps to a contract route, and every contract operation appears at least once in the collection. |
| Environment template | Every `$dotenv` variable used by the collection is declared in `client\demo.env.example`. |
| Secret hygiene | No literal bearer token appears in the collection, and a generated `client\.env` is ignored by git. |
| Search index | Every field that `Seed-Search.ps1` uploads exists in the index definition, the index declares exactly one key, and the role filter fields are filterable. |

## Assets owned by other scopes

`infra`, `policies`, `monitoring`, `architecture`, `presenter`, and the root readme belong to
other scopes of the package. The validation reports them by name:

| Reported status | Meaning |
|---|---|
| `PASS` | The folder exists and contains files. |
| `PENDING` | The folder or file is not present yet. Reported clearly, and does not fail the run. |
| `WARN` | A policy XML file exists but is not well formed yet. Reported, and does not fail the run. |

That behavior allows this package to be validated while another scope is still writing.

## Fallback suite isolation

The fallback suite starts its own server on port 7079 with its own state file at
`.demo-state\fallback-test.json`. A fallback server that a presenter is already running on
port 7071 is never touched. The suite stops only the process identifier that it started, and
verifies afterwards that the port was released.

Use `-Port` if 7079 is busy, and `-SkipFallback` on a machine that cannot open a loopback
port.

## Document

Every run writes `.demo-state\validation.json` with the suite totals, the timestamp, and
every individual result, so the outcome can be attached to a readiness review.
