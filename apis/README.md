# API contracts

Three OpenAPI 3.0.3 contracts describe the demonstration surface. All three are written in
JSON so that every tool in this package, including `tests\Validate-Package.ps1`, can parse
them without an external YAML library. The package is a general purpose public API
Management demonstration and is not tied to any customer or industry.

| File | API Management API | Suffix | Operations |
|---|---|---|---|
| `products-api.openapi.json` | Products API | `products/v1` | `listProducts`, `getProductById`, `listProductDocuments`, `getProductsApiHealth` |
| `document-search-api.openapi.json` | Document Search API | `documents/v1` | `searchDocuments`, `getDocumentById`, `getDocumentSearchApiHealth` |
| `ai-assistant-api.openapi.json` | AI Assistant API | `assistant/v1` | `createProductSummary`, `createGroundedResearch`, `createSafetyReview`, `getAssistantHealth` |

Every contract serves synthetic content only. Identifiers, personas, suppliers, product
lines, and document text are fictional. Each contract carries `x-demo-synthetic-data` and a
disclaimer in `info.description`, and every success payload carries `syntheticData: true`.

## Path contract

The fallback server, the REST Client collection, and the tests use the same absolute paths.

| Method | Path | Operation |
|---|---|---|
| GET | `/products/v1/products` | `listProducts` |
| GET | `/products/v1/products/{productId}` | `getProductById` |
| GET | `/products/v1/products/{productId}/documents` | `listProductDocuments` |
| GET | `/products/v1/health` | `getProductsApiHealth` |
| POST | `/documents/v1/search` | `searchDocuments` |
| GET | `/documents/v1/documents/{documentId}` | `getDocumentById` |
| GET | `/documents/v1/health` | `getDocumentSearchApiHealth` |
| POST | `/assistant/v1/summaries` | `createProductSummary` |
| POST | `/assistant/v1/research` | `createGroundedResearch` |
| POST | `/assistant/v1/safety-review` | `createSafetyReview` |
| GET | `/assistant/v1/health` | `getAssistantHealth` |

## Status codes

| Code | Meaning | Error codes used |
|---|---|---|
| 200 | Success. | not applicable |
| 400 | Validation failure, blocked content, unmet grounding requirement, or an assistant boundary violation. | `validation_failed`, `invalid_request`, `content_safety_blocked` |
| 401 | Missing or invalid credentials. | `missing_token`, `invalid_token`, `missing_subscription_key` |
| 403 | Authenticated but not authorized for the record or the API. | `insufficient_role`, `classification_denied`, `partner_scope_denied` |
| 404 | Well formed identifier with no matching synthetic record. | `not_found` |
| 429 | Call rate limit or token rate limit exceeded. | `rate_limit_exceeded`, `token_limit_exceeded` |
| 503 | Health probe reports a dependency problem. | not applicable |

Health operations are anonymous on purpose, so a failed probe is unambiguous and is never
confused with a credential problem.

## Demo response headers

All demonstration specific response headers use the `X-Demo-` prefix.

| Header | Where | Meaning |
|---|---|---|
| `X-Demo-Synthetic-Data` | all APIs | Always true. Confirms generated sample content. |
| `X-Demo-Caller-Role` | all APIs | Validated role claim used for filtering. |
| `X-Demo-Records-Withheld` | Products API | Records removed by the role filter. |
| `X-Demo-Cache` | Document Search API | `HIT`, `MISS`, or `BYPASS`. |
| `X-Demo-Safety` | AI Assistant API | Content safety verdict. |
| `X-Demo-Tokens-Consumed`, `X-Demo-Remaining-Tokens` | AI Assistant API | Token limit accounting. |
| `X-Demo-Grounding-Filter-Applied`, `X-Demo-Grounding-Coverage` | AI Assistant API | Grounding provenance. |
| `X-Demo-Human-Review-Required` | AI Assistant API | Always true. Generated content needs human review. |
| `X-Demo-Denial-Reason` | AI Assistant API | `product_entitlement_denied`, `classification_denied`, or `partner_scope_denied`. |

## Versions and revisions

Each contract declares `x-demo-api-versioning` with the version set name, the current
version segment, the current revision, and a draft revision that the demo gateway does not
expose. Versions are path based, for example `products/v1`. Revisions are reported in the
`X-Api-Revision` response header and can be addressed directly with the API Management
revision syntax, for example `products/v1;rev=2`.

## Security

Both schemes are required on every non health operation:

| Scheme | Type | Header |
|---|---|---|
| `bearerAuth` | HTTP bearer, JWT | `Authorization` |
| `apimSubscriptionKey` | API key | `Ocp-Apim-Subscription-Key` |

The gateway terminates caller credentials and calls backends with its managed identity.
No contract accepts a caller supplied search filter, backend key, or connection string. The
Document Search contract rejects a `filter` property with 400 by design, because the filter
is built by the gateway from the validated role claim.

## AI Assistant boundaries and entitlement

The assistant is deliberately bounded and declares those bounds in
`x-demo-assistant-boundaries`. It summarizes synthetic product documents and cites every
factual statement. It does not approve purchases, make contractual commitments, set prices,
or make business decisions. Every summary and research response carries
`humanReviewRequired: true` and a disclaimer stating that a person must review the output.

`Partner.Read` is not entitled to the AI Assistant API. The partner API Management product
excludes the API, and the API policy denies the role as a second control. The published
error code enum has no product entitlement value, so a denial is reported as HTTP 403 with
`error.code` `insufficient_role`, `error.details[0].issue` `product_entitlement_denied`, and
the `X-Demo-Denial-Reason` response header set to `product_entitlement_denied`. Partner
filtering itself is demonstrated by the Products API and the Document Search API.

## Importing into API Management

The Bicep deployment imports these files, attaches version sets and revisions, and applies the
API and operation policies. Do not re-import them after deployment because a direct import can
replace version-set metadata. To import one contract into a separate review-only APIM instance:

```powershell
az apim api import `
  --resource-group <resource-group> `
  --service-name <apim-name> `
  --path products/v1 `
  --api-id products-api `
  --specification-format OpenApiJson `
  --specification-path .\apis\products-api.openapi.json
```

## Local verification

```powershell
.\scripts\Start-Fallback.ps1
.\tests\Validate-Package.ps1
.\scripts\Start-Fallback.ps1 -Stop
```

The validation script checks that every path and operation identifier in these contracts is
served by the fallback server, and that the examples reference identifiers that exist in
`data\products.json` and `data\documents.json`.
