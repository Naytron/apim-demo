# Local fallback server

A deterministic local server that answers every request in `client\apim-demo.http` with the
same paths, status codes, headers, and payload shapes as the live gateway. Use it to
rehearse, to present when the network or the subscription is not available, and to run the
package tests.

The server is written in Windows PowerShell and PowerShell 7 compatible script. It has no
external package dependency, binds only to the `localhost` host name, and does not require
administrator rights.

## One command switching

| Goal | Command |
|---|---|
| Start the fallback server and point the client at it | `.\scripts\Start-Fallback.ps1` |
| Check whether it is running | `.\scripts\Start-Fallback.ps1 -Status` |
| Stop it | `.\scripts\Start-Fallback.ps1 -Stop` |
| Restart it | `.\scripts\Start-Fallback.ps1 -Restart` |
| Point the client back at the live gateway | `.\scripts\Set-DemoMode.ps1 -Mode Live -GatewayUrl https://<apim-name>.azure-api.net` |

`Start-Fallback.ps1` writes `client\.env`, so switching modes changes every request in the
REST Client collection at once. Nothing else has to be edited.

## Files

| Path | Purpose |
|---|---|
| `server\Start-FallbackServer.ps1` | The server. Reads `data\` and `responses\` at startup. |
| `responses\error-catalog.json` | Status code and default message for every error code. |
| `responses\assistant-summary.json` | Sentence templates for the summary operation. |
| `responses\assistant-research.json` | Sentence templates and grounding threshold for research. |
| `responses\assistant-safety.json` | Content safety verdicts and the marker strings that block. |

The server reads the role model from `data\products.json`, so the fallback behavior can never
drift from the seeded search index or the tests.

## Role filtering

| Role | Max access level | Partner shared only | Visible products | Visible documents |
|---|---:|---|---:|---:|
| `ProductAdmin` | 4 | no | 8 | 16 |
| `ProductEditor` | 3 | no | 7 | 15 |
| `Partner.Read` | 2 | yes | 3 | 5 |
| `ReadOnly` | 1 | no | 2 | 3 |

Classifications map to access levels as `Public` 1, `Internal` 2, `Restricted` 3, and
`Confidential` 4. `tests\Test-FallbackScenarios.ps1` asserts every count in this table against a
running server.

## Ordered authorization decisions

Every Products API operation resolves one authorization decision before it assembles anything.
The gateway keeps that decision in the shared `demo-product-authorization` policy fragment, and
the fallback server applies the same order in `Test-RecordAccess`. Order is the contract, because
the code a caller sees depends on which decision fires first.

| Order | Decision | Condition | Status | `error.code` | `details[0]` |
|---:|---|---|---:|---|---|
| 0 | `not_found` | The identifier does not exist. Existence is resolved before authorization, so a 403 never confirms that a record exists. | 404 | `not_found` | none |
| 1 | `confidential_admin_only` | Classification `Confidential`, or access level 4, and the caller is not `ProductAdmin`. | 403 | `insufficient_role` | field `classification`, issue `confidential`, expected `ProductAdmin`, received the caller role |
| 2 | `classification_above_role` | Access level above the caller ceiling. | 403 | `classification_denied` | field `classification`, issue `accessLevel`, expected `<= ceiling`, received the record level |
| 3 | `partner_scope` | `Partner.Read` and the product is not partner shared. | 403 | `partner_scope_denied` | field `partnerShared`, issue `partnerScope`, expected `true`, received `false` |
| 4 | `role_not_allowed` | The record `allowedRoles` array does not name the caller. | 403 | `insufficient_role` | field `allowedRoles`, issue `roleNotAllowed`, expected the allowed role list, received the caller role |
| 5 | `allow` | None of the above. | 200 | none | none |

Decision 4 is a backstop. No record in `data\products.json` or `data\documents.json` reaches it,
because every record a role can read by level and partner scope also names that role.

The detail is part of the contract, not decoration. `expected` always states what would have been
accepted and `received` always states what the caller presented, so decision 4 reports the record
allowed role list as expected and the caller role as received.
`tests\Test-IntegrationContracts.ps1` compares every issue name and the expected and received
expressions against the policy fragment and fails the package when they drift apart.

`getProductById` and `listProductDocuments` share this gate. The documents of a product are part
of that product, so a caller who may not read the product may not enumerate what hangs off it. A
denied caller receives the identical 403 on both operations, never a 200 with an empty list. An
empty list would confirm that the product exists and would let a client mistake a denial for a
product with no documents.

## Non disclosure on the document lookup

`getDocumentById` is the one operation that does not report an authorization code. A document the
caller may not read and a document that does not exist both return 404 `not_found`.

That is structural rather than stylistic. The gateway queries Azure AI Search with the role
derived filter already applied, so a withheld document never comes back in the result set and is
indistinguishable from one that was never indexed. Returning 403 would leak the existence of
restricted material through the status code alone. Request 3.11 in the REST Client collection
reads the same document as an entitled role, which shows the 404 is an authorization outcome.

## Caller supplied search controls

The authorization filter is composed by the gateway from validated token claims, so a caller may
never supply one. These names are rejected in the query string and in the request body:

`filter`, `$filter`, `select`, `$select`, `searchFields`, `scoringProfile`, `orderby`,
`$orderby`, `queryType`, `facets`, `minimumCoverage`, `sessionId`, `scoringParameters`

A rejected request returns 400 with `error.code` `validation_failed`, `error.target`
`searchDocuments`, and one detail per rejected name carrying `issue` `not_accepted_from_caller`.
A body that cannot be read as JSON returns 400 `invalid_request` instead. Any other unexpected
property is a plain contract violation and returns 400 `invalid_request` with `issue` `notAllowed`.

`tests\Test-IntegrationContracts.ps1` compares the reserved name list in the fallback server
against the list in `policies\document-search\search-documents.xml` and fails when they differ.

## Products, subscriptions, and keys

The deployment creates two API Management products, one subscription each, and the fallback
server models the same boundary.

| Product | Product id | Subscription resource | APIs | Fallback key |
|---|---|---|---|---|
| Internal staff | `apim-demo-internal` | `apim-demo-internal-sub` | Products API, Document Search, AI Assistant | `synthetic-demo-internal-key` |
| Partner | `apim-demo-partner` | `apim-demo-partner-sub` | Products API, Document Search | `synthetic-demo-partner-key` |

Change the values with `-InternalSubscriptionKey` and `-PartnerSubscriptionKey`. A key that
matches neither value is refused with 401 and `invalid_subscription_key`, in the same way
that API Management refuses an unrecognized subscription key. The fallback server never
defaults an unknown key to a product.

A call to `/assistant/*` is denied when either the partner key or a `Partner.Read` token
is used. The denial reproduces the gateway policy exactly:

| Field | Value |
|---|---|
| Status | 403 |
| `error.code` | `insufficient_role` |
| `error.details[0].issue` | `product_entitlement_denied` |
| `X-Demo-Denial-Reason` header | `product_entitlement_denied` |

`error.code` is `insufficient_role` rather than a product specific code because the published
`ErrorResponse` enum has no product entitlement value. `policies\ai-assistant\api-policy.xml`
made the same choice, so the fallback and the gateway agree.

Fidelity note: the fallback denies the partner key at the entitlement check. A live gateway can
refuse the same call earlier, at subscription resolution, because the key is not associated
with a product that contains the API. The role backstop in the API policy returns the 403 shape
above in both environments.

Every response carries an `X-Demo-Product` header so the active product is visible during a
demonstration. Health operations stay anonymous and are answered before any product or
credential check.

## Response header vocabulary

The fallback server emits the same header names as the gateway policies, so a demonstration
reads identically in both modes. `tests\Test-IntegrationContracts.ps1` and the scenario tests
fail if the two drift apart.

| Header | Emitted by the gateway | Meaning |
|---|---|---|
| `X-Demo-Caller-Role` | yes | Validated role claim used for filtering. |
| `X-Demo-Cache` | yes | `HIT`, `MISS`, or `BYPASS`. |
| `X-Demo-Safety` | yes | Content safety verdict. |
| `X-Demo-Records-Withheld` | yes | Records removed by the role filter. |
| `X-Demo-Tokens-Consumed` | yes | Tokens attributed to the call. |
| `X-Demo-Remaining-Tokens` | yes | Tokens left in the window. |
| `X-Demo-Grounding-Filter-Applied` | yes | Retrieval filter was applied before grounding. |
| `X-Demo-Grounding-Coverage` | yes | Share of answer sentences that carry a citation. |
| `X-Demo-Denial-Reason` | yes | Reason for a 403, including `product_entitlement_denied`. |
| `X-Demo-Synthetic-Data` | yes | Always true. |
| `X-Api-Revision`, `X-Api-Version`, `X-Correlation-Id`, `Retry-After`, `X-RateLimit-Remaining` | yes | Standard gateway reporting. |
| `X-Demo-Product` | no, fallback only | Which product the supplied key belongs to. |
| `X-Demo-Mode` | no, fallback only | Always `fallback`. |

The filter expression is deliberately not returned as a header. The gateway reports only that
a filter was applied, and the expression itself stays in the response body field
`filterApplied`, which the Document Search contract declares.

## Health and clean stop

| Endpoint | Purpose |
|---|---|
| `GET /health` | Server health, uptime, loaded record counts, and active limits. |
| `POST /control/reset` | Clear rate limit counters, token counters, and the response cache. |
| `POST /control/shutdown` | Graceful stop. |

On startup the server writes `.demo-state\fallback.json` with its process identifier,
process name, process start time, port, and base URL. `Start-Fallback.ps1 -Stop` requests a
graceful shutdown first, waits, and only then stops the recorded process identifier, after
confirming that the running process start time matches the recorded start time. A recycled
process identifier can therefore never be stopped by mistake.

## Routes

| Method | Path | Notes |
|---|---|---|
| GET | `/health` | Anonymous. Server level. |
| GET | `/products/v1/health` | Anonymous. |
| GET | `/products/v1/products` | Query: `lifecycleStatus`, `category`, `classification`, `partnerShared`, `q`, `page`, `pageSize`. |
| GET | `/products/v1/products/{productId}` | |
| GET | `/products/v1/products/{productId}/documents` | Reports `filteredCount` and `X-Demo-Records-Withheld`. |
| GET | `/documents/v1/health` | Anonymous. |
| POST | `/documents/v1/search` | Reports `X-Demo-Cache` and the role derived filter. |
| GET | `/documents/v1/documents/{documentId}` | |
| GET | `/assistant/v1/health` | Anonymous. |
| POST | `/assistant/v1/summaries` | |
| POST | `/assistant/v1/research` | Grounded, fails closed when citations are required. |
| POST | `/assistant/v1/safety-review` | Returns the verdict with 200. |
| POST | `/control/reset` | Fallback only. |
| POST | `/control/shutdown` | Fallback only. |

A path segment of the form `v1;rev=2` is accepted and echoed in the `X-Api-Revision`
response header, which mirrors how API Management addresses a revision.

## Authentication in fallback mode

The server checks the subscription key header first and then the bearer token, which is the
order that the gateway uses.

| Condition | Result |
|---|---|
| No `Ocp-Apim-Subscription-Key` header | 401 `missing_subscription_key` |
| No `Authorization` header | 401 `missing_token` |
| Token is not three parts, not base64url, has no role claim, has an unknown role, or has expired | 401 `invalid_token` |
| Partner product key or `Partner.Read` token on `/assistant/*` | 403 with `product_entitlement_denied` as the denial reason |

Tokens are minted by `scripts\Set-DemoMode.ps1` and `scripts\Get-DemoToken.ps1 -Mode Fallback`.
They are shaped like a JWT so that the demonstration can show a bearer header, but the
signature segment is the fixed literal `synthetic-demo-signature-not-verified`. The server
never validates a signature and these tokens carry no privilege anywhere.

## Deterministic demonstration controls

Send the `X-Demo-Force` request header to produce a specific outcome on the first call.

| Header value | Effect |
|---|---|
| `rate-limit` | 429 `rate_limit_exceeded` with `Retry-After` and the rate limit headers. |
| `token-limit` | 429 `token_limit_exceeded` with `Retry-After` and `X-Demo-Remaining-Tokens`. |
| `content-safety` | 400 `content_safety_blocked` on the model paths, blocked verdict on `safety-review`. |

Without the header the server still enforces real counters: 10 calls per minute for the
Products API and the Document Search API, 5 calls per minute for the AI Assistant API, and
8000 assistant tokens per minute, each counted per subscription key. Change them with
`-CallLimit`, `-AssistantCallLimit`, `-TokenLimit`, and `-WindowSeconds`. Running the whole
REST Client collection as one burst trips those counters on purpose. Send
`POST /control/reset` to replay a section.

Content safety also blocks any text that contains a marker string from
`responses\assistant-safety.json`, including `UNSAFE-DEMO-PROMPT`.

Response caching is keyed on the caller role and the normalized request body. The first call
reports `MISS`, later identical calls report `HIT`, and `"bypassCache": true` reports
`BYPASS`. `POST /control/reset` clears the cache so a demonstration can be replayed.

## Differences from the live gateway

| Area | Fallback | Live |
|---|---|---|
| Token validation | Shape and expiry only, no signature | Full Microsoft Entra ID validation of the role, audience, and authorized party claims |
| Backend credentials | None. The server owns its own data. | The gateway terminates the caller credential and calls Azure AI Search, Microsoft Foundry, and Content Safety with its system assigned managed identity. No key or connection string is ever handled. |
| Search | In memory ranking over `data\documents.json` | Azure AI Search with a role derived filter that the gateway builds from the validated role claim |
| Model | Sentences assembled from templates, no model call | Model deployment selected at deployment time by runtime discovery |
| Content safety | Marker strings | Azure AI Content Safety |
| Telemetry | Console lines and `.demo-state\fallback.log` | Application Insights and Log Analytics |

The differences above are in how a result is produced, never in what a caller observes. For every
route in `apis\`, the status code, the `error.code`, the ordered authorization decision, the
`details[0].issue`, the role filtering result, and the `X-Demo-` header set are identical in both
modes. `tests\Test-IntegrationContracts.ps1` compares the fallback implementation against the
policy source for the ordered product gate, the document non disclosure rule, the reserved search
control list, and the filter clause order, and fails the package when any of them drift apart.

Two things exist only in fallback mode, and neither is part of any contract:

| Fallback only | Why it exists |
|---|---|
| `POST /control/reset` and `POST /control/shutdown` | Replay and clean stop for a presenter. Not routes on the gateway. |
| The `X-Demo-Force` request header and the `X-Demo-Product` response header | Make the rate limit, token limit, and content safety moments repeatable on the first call, and show which product a key resolved to. `scripts\Test-Demo.ps1` marks the `X-Demo-Product` assertion `FallbackValidate` so it never runs against the gateway. |

One published outcome is asserted in fallback mode only. A subscription key that belongs to no
product is refused by API Management before any policy runs, so the gateway does not promise the
fallback error envelope for it.

## Troubleshooting

| Symptom | Cause and fix |
|---|---|
| `Start-Fallback.ps1` reports that the port is in use | Another process owns the port. Use `-Port 7072`, and rerun `Set-DemoMode.ps1 -Mode Fallback -Port 7072`. |
| The health probe never succeeds | Read `.demo-state\fallback.log` and `.demo-state\fallback.error.log`. |
| REST Client reports an unresolved `$dotenv` variable | `client\.env` is missing. Run `.\scripts\Set-DemoMode.ps1 -Mode Fallback`. |
| Cache always reports `HIT` | A previous run populated the cache. Send `POST /control/reset`. |
| Rate limit scenarios do not return 429 | The counters were reset or the window elapsed. Use the `X-Demo-Force` header. |
