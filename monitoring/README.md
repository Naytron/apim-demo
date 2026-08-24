# Monitoring assets

Telemetry assets for the Azure API Management demonstration. All records in the demo
environment are synthetic sample content.

| File | Purpose |
|---|---|
| [`queries.kql`](queries.kql) | Twenty-five numbered Log Analytics query blocks used during the monitoring beats and the operational discussion |
| [`workbook.json`](workbook.json) | Azure Monitor workbook template that packages the same queries with bindable parameters |
| [`workbook-deploy.json`](workbook-deploy.json) | ARM template that publishes `workbook.json` as a shared workbook resource |

## Demo identifiers these assets expect

| Dimension | Values |
|---|---|
| API id | `products-api`, `document-search-api`, `ai-assistant-api` |
| Operation id | `listProducts`, `getProductById`, `listProductDocuments`, `getProductsApiHealth`, `searchDocuments`, `getDocumentById`, `getDocumentSearchApiHealth`, `createProductSummary`, `createGroundedResearch`, `createSafetyReview`, `getAssistantHealth` |
| Product id | `apim-demo-internal`, `apim-demo-partner` |
| Subscription resource | `apim-demo-internal-sub`, `apim-demo-partner-sub` |
| Validated role claim | `ProductAdmin`, `ProductEditor`, `Partner.Read`, `ReadOnly` |
| Classification | `Public`, `Internal`, `Restricted`, `Confidential` |

The product id is what lands in the `ProductId` column and in the `Product ID` metric dimension.
The portal display names, Internal Catalog Staff and External Reseller Partner, do not appear in
telemetry.

`apim-demo-partner` should never appear on an `ai-assistant-api` token metric, because the partner
product excludes that API. A 403 on `ai-assistant-api` is the expected shape of the partner
identity backstop shown in Demo 4.

### Reading a 403, in evaluation order

The gateway returns the first code that matches, so the code identifies which control fired.

| Order | Condition | Code |
|---:|---|---|
| 1 | The record is `Confidential`, access level 4, and the caller is not `ProductAdmin` | `insufficient_role` |
| 2 | The record access level is above the caller maximum access level | `classification_denied` |
| 3 | The caller is partner scoped and the product is not partner shared | `partner_scope_denied` |
| 4 | The role is excluded from the record, the product, or the API | `insufficient_role` |

Two exceptions are worth knowing before reading a result set. A caller-supplied search control
property is refused with 400 `validation_failed` and `error.details[].issue`
`not_accepted_from_caller`, so it appears in block 04 rather than block 08. `getDocumentById` never
produces a 403 at all: the requested identifier is folded into the claim-derived filter instead of
a lookup by key, so an unauthorized document returns 404 `not_found`, because a 403 would confirm
that the identifier exists.

## Data sources

Every query in this folder reads a table this package actually populates. The emitter column
names the component that produces the rows, so a query can be traced back to the configuration
it depends on.

| Table | Emitted by | Enabled by |
|---|---|---|
| `ApiManagementGatewayLogs` | API Management gateway | Diagnostic setting on the APIM resource, category `GatewayLogs` |
| `ApiManagementGatewayLlmLog` | API Management AI gateway | Same diagnostic setting, category `GatewayLlmLogs` |
| `AppMetrics` | `llm-emit-token-metric` on the AI Assistant API | Application Insights logger and the API diagnostic |
| `AppTraces` | The `trace` statement in the telemetry redaction fragment under `policies\fragments\` | Service and API diagnostics at verbosity `information` |
| `AppRequests` | API Management request telemetry | Application Insights logger and the API diagnostic |

`AppEvents` is not used. No policy in this package writes an Application Insights custom event,
so a query against that table would return nothing regardless of configuration.

### Response header to telemetry mapping

The `X-Demo-` headers the audience sees on screen are returned to the caller, not written to a
log column. This table is how a value on screen is traced to a telemetry field.

| Response header | Telemetry equivalent |
|---|---|
| `X-Correlation-Id` | `ApiManagementGatewayLogs.CorrelationId` and the `correlationId` trace property |
| `X-Demo-Caller-Role` | `AppTraces` property `callerRole`, with `maxAccessLevel` alongside it |
| `X-Demo-Cache` | `ApiManagementGatewayLogs.Cache`, for `getDocumentById` only |
| `X-Demo-Safety` | `LastErrorSource` and `LastErrorSection` on a blocked request |
| `X-Demo-Denial-Reason` | 403 rows on `ai-assistant-api` with `LastErrorSection` and `LastErrorReason` |
| `X-Demo-Tokens-Consumed`, `X-Demo-Remaining-Tokens` | `AppMetrics` token metrics and `ApiManagementGatewayLlmLog` |
| `X-Api-Revision` | `ApiManagementGatewayLogs.ApiRevision` |
| `X-Demo-Records-Withheld`, `X-Demo-Grounding-Coverage`, `X-Demo-Transform`, `X-Demo-Redacted-Fields`, `X-Demo-Backend-Path` | Not in telemetry. Response-shaping detail shown on screen only. |

### How caching is observed

Two caching primitives appear in this package, and only one of them reaches the gateway log.

- `getDocumentById` uses `cache-lookup` and `cache-store`, the HTTP response cache. Its outcome
  lands in the gateway `Cache` column, so blocks 14, 15, and 16 and the cache tiles in the
  workbook report it.
- `listProducts` and `searchDocuments` use `cache-lookup-value` and `cache-store-value`, the
  internal value cache, because their cache key is built from the request body, the caller
  identity, the validated role, and the policy-built filter rather than from the URL. The value
  cache does not populate the gateway `Cache` column, so those two operations report their
  outcome only in the `X-Demo-Cache` response header.

An empty cache tile therefore means no response-cached operation was called in the window, not
that caching is broken. Show the `X-Demo-Cache` header on screen for the search comparison, and
use the cache tiles for `getDocumentById`.

### How safety decisions are observed

Content safety is enforced by `llm-content-safety`, declared at API scope in
`policies\ai-assistant\api-policy.xml` with `shield-prompt` and `enforce-on-completions` enabled.
There are two observable outcomes, and block 20 of `queries.kql` reads both.

- **Blocked requests** appear in `ApiManagementGatewayLogs`. The policy name lands in
  `LastErrorSource`, which is the same signal the error envelope fragment uses to return the
  `content_safety_blocked` reason code and the `X-Demo-Safety` header. `LastErrorSection`
  distinguishes the prompt screen from the completion screen. Block 20 groups by `ResponseCode`
  rather than filtering on a hard-coded status, so the result shows what the gateway actually
  returned.
- **Screened and accepted requests** appear in `AppTraces`. The telemetry redaction fragment
  emits one `information` severity trace per accepted request with `correlationId`, `apiId`,
  `apiRevision`, `operationId`, `productId`, `callerRole`, `maxAccessLevel`, and `syntheticData`
  in `Properties`.

Two consequences follow from where the fragment sits in the pipeline, and block 20 states both
rather than hiding them:

1. The fragment is included after the content safety statement, so a blocked request emits no
   trace. Caller role is therefore available for accepted requests only, and blocked rows report
   the role as not recorded.
2. The `createSafetyReview` operation is deliberately excluded from the blocking policy and
   returns a structured verdict in the response body. Response bodies are not captured by the
   diagnostic, so that verdict does not appear in telemetry by design.

If diagnostic verbosity is lowered from `information` to `error`, the `AppTraces` rows stop
arriving, and the screened branch of block 20 and the role activity view in block 23 go empty.
The gateway log branch is unaffected, so blocked requests remain visible.

## Privacy position

These assets read request metadata, policy decisions, validated role claims, latency, cache
outcomes, and token counts. They do not read prompt text, model completion text, sample document
bodies, request headers, or credential material.

The gateway tables can carry payload columns when payload logging is enabled, for example
`RequestBody`, `ResponseBody`, `BackendRequestBody`, `BackendResponseBody`, `RequestMessages`, and
`ResponseMessages`. No query here selects them. Block 22 of `queries.kql` and the payload capture
tile in the workbook check for their presence and expect a count of zero.

Enabling content-level logging is a separate decision that carries its own retention schedule,
access control, and records determination. It is not part of this demonstration package. See
[../presenter/governance-talking-points.md](../presenter/governance-talking-points.md) for the
prompt logging discussion.

## Running the queries

1. Open the Log Analytics workspace that receives APIM diagnostic settings and Application
   Insights telemetry.
2. Open `queries.kql` and copy one numbered block at a time. Each block is self-contained.
3. Set the `let` values at the top of the block. Leave a placeholder empty to disable that filter.
4. Run the block. Block 25 is the fastest way to confirm the telemetry pipeline is flowing before
   a session.

Telemetry ingestion is not instantaneous. Allow a few minutes between a demo call and the
corresponding record appearing in the workspace, and send warm-up calls before the session so the
monitoring beats have data to show.

## Query block index

| Block | Title | Used in |
|---:|---|---|
| 01 | Traffic overview by API, operation, and product | Demo 1 |
| 02 | Request volume timeline by API | Demo 1 |
| 03 | Status class distribution by API | Demo 1 |
| 04 | Error breakdown with the gateway policy failure reason | Demo 1, Demo 2 |
| 05 | Backend failures separated from gateway rejections | Operational discussion |
| 06 | Latency percentiles, gateway overhead versus backend time | Demo 1 |
| 07 | Latency trend for a single operation | Operational discussion |
| 08 | Authentication and authorization denials, 401 and 403 | Demo 2 |
| 09 | Recent gateway decisions for the security block, metadata only | Demo 2 |
| 10 | Throttling and quota enforcement, 429 | Demo 2, Demo 4 |
| 11 | Allowed versus throttled requests over time | Demo 2, Demo 4 |
| 12 | End to end correlation lookup for one request | Demo 2 |
| 13 | Correlate gateway logs with Application Insights request telemetry | Operational discussion |
| 14 | Cache effectiveness by API and operation | Demo 3 |
| 15 | Cache hit ratio | Demo 3 |
| 16 | Latency for cached versus uncached responses | Demo 3 |
| 17 | Token metrics emitted by the `llm-emit-token-metric` policy | Demo 4 |
| 18 | Total token consumption trend for cost and capacity discussion | Demo 4 |
| 19 | AI gateway token accounting by deployment | Demo 4 |
| 20 | Content safety and prompt shield decisions | Demo 4 |
| 21 | Audit metadata trail, who called what and what the gateway decided | Governance discussion |
| 22 | Audit integrity, telemetry continuity and payload capture confirmation | Governance discussion |
| 23 | Role activity from gateway trace metadata | Demo 2, Demo 3 |
| 24 | API version and revision adoption | Demo 1 |
| 25 | Telemetry readiness check before a session | Rehearsal Phase 2 and Phase 4 |

## Loading the workbook interactively

1. In the Azure portal, open Azure Monitor, then Workbooks, then New.
2. Open the advanced editor, which uses the gallery template format.
3. Replace the contents with `workbook.json` and apply.
4. Select the workspace in the **Log Analytics workspace** parameter. Optionally set **API id
   filter** and **Correlation id**.
5. Save the workbook into the demo resource group so it can be removed with the rest of the demo
   footprint.

The template ships with `fallbackResourceIds` set to a placeholder string rather than a real
resource id, so the workspace parameter must be selected on first load. That is intentional,
because no environment-specific identifier is stored in this repository.

## Deploying the workbook as a resource

Run this after the demo resources exist and while signed in to the target subscription.

```powershell
$serialized = Get-Content -Raw -Path .\monitoring\workbook.json

az deployment group create `
  --resource-group "<demo-resource-group>" `
  --template-file .\monitoring\workbook-deploy.json `
  --parameters workbookSourceId="<log-analytics-workspace-resource-id>" `
               workbookSerializedData="$serialized"
```

Reuse the same `workbookId` value to update an existing workbook instead of creating a second copy.

## Parameters used by the workbook

| Parameter | Type | Notes |
|---|---|---|
| `TimeRange` | Time range picker | Bound to every query through `timeContextFromParameter` |
| `Workspace` | Resource picker | Populated from Azure Resource Graph, no identifier is stored in the template |
| `ApiIdFilter` | Text | Optional API scope, `products-api`, `document-search-api`, or `ai-assistant-api`. Empty means all APIs |
| `CorrelationId` | Text | Optional single-request trace for the audit section |

## Related material

| Topic | Location |
|---|---|
| Package overview and setup commands | [../README.md](../README.md) |
| Telemetry and privacy model | [../architecture/architecture.md](../architecture/architecture.md) |
| Where each view appears in the session | [../presenter/presenter-guide.md](../presenter/presenter-guide.md) |
| Recovery when a tile is empty | [../presenter/troubleshooting.md](../presenter/troubleshooting.md) |
