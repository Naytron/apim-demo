# Demo Architecture

This document describes the architecture of a public, vendor-neutral Azure API Management and
AI gateway demonstration package. It is written for a mixed audience of technical architects,
security reviewers, and business stakeholders.

> Every product, document, person, supplier, identifier, and model response in this package is
> synthetic. This is a pattern demonstration, not a production reference implementation, and
> nothing in it is a certification or an endorsement.

## 1. Design goals

| Goal | How the design meets it |
|---|---|
| One governed front door | Every demonstrated call enters through Azure API Management, so policy, identity, throttling, and telemetry are applied in a single place. |
| No shared secrets to backends | API Management authenticates to Azure AI Search, Microsoft Foundry, and Azure AI Content Safety with its own managed identity. No keys are stored in the gateway or in the client. |
| Authorization derived from validated claims | Search filters and AI grounding scope are built from Microsoft Entra token claims the gateway has already validated, not from client-supplied filter text. |
| Grounded AI with citations | The assistant answers only from sample documents the caller is authorized to see, and every answer carries citations and a human review flag. |
| Privacy-aware observability | Correlation identifiers, decisions, status, latency, and token counts are recorded. Raw prompt and response bodies are not. |
| Reversible demonstration footprint | The balanced profile is public endpoint plus identity. An optional secure-network profile shows the isolation pattern without changing the application contract. |

## 2. Balanced live architecture

The balanced profile is the default for the 45-minute session. Azure services keep public
endpoints, and access is controlled by Microsoft Entra ID, API Management policy, managed
identity, and Azure RBAC.

```mermaid
flowchart LR
    subgraph clients["Demo clients"]
        rest["REST Client collection"]
        portal["APIM developer portal"]
    end

    subgraph entra["Microsoft Entra ID"]
        idp["Token issuance, app roles, consent"]
    end

    subgraph apim["Azure API Management, Standard v2"]
        inbound["Inbound policy pipeline"]
        productsapi["Products API"]
        searchapi["Document Search API"]
        aiapi["AI Assistant API"]
        outbound["Outbound policy pipeline"]
        cache["Internal response cache"]
        mi["System assigned managed identity"]
    end

    subgraph backends["Backend services"]
        catalog["Sample product records backend"]
        search["Azure AI Search"]
        foundry["Microsoft Foundry model endpoint"]
        safety["Azure AI Content Safety"]
    end

    subgraph obs["Observability"]
        appi["Application Insights"]
        law["Log Analytics workspace"]
        wb["Monitoring workbook"]
    end

    rest --> idp
    portal --> idp
    idp -.->|"signed token with app roles"| inbound
    rest -->|"bearer token plus subscription key"| inbound
    portal -->|"bearer token plus subscription key"| inbound

    inbound --> productsapi
    inbound --> searchapi
    inbound --> aiapi

    productsapi --> catalog
    searchapi --> mi
    aiapi --> mi
    mi -->|"Search Index Data Reader"| search
    mi -->|"Cognitive Services OpenAI User"| foundry
    mi -->|"Cognitive Services User"| safety

    searchapi <--> cache
    productsapi --> outbound
    searchapi --> outbound
    aiapi --> outbound
    outbound --> appi
    appi --> law
    law --> wb
```

### API surface

| API Management API | Path suffix | Operations used in the session |
|---|---|---|
| Products API | `products/v1` | `listProducts`, `getProductById`, `listProductDocuments`, `getProductsApiHealth` |
| Document Search API | `documents/v1` | `searchDocuments`, `getDocumentById`, `getDocumentSearchApiHealth` |
| AI Assistant API | `assistant/v1` | `createProductSummary`, `createGroundedResearch`, `createSafetyReview`, `getAssistantHealth` |

Contracts are maintained in [../apis](../apis), and the sample records they return are maintained
in [../data](../data).

### Entitlement products

| API Management product | Display name | Subscription resource | Audience | APIs included |
|---|---|---|---|---|
| `apim-demo-internal` | Internal Catalog Staff | `apim-demo-internal-sub` | `ProductAdmin`, `ProductEditor`, `ReadOnly` | Products API, Document Search API, AI Assistant API |
| `apim-demo-partner` | External Reseller Partner | `apim-demo-partner-sub` | `Partner.Read` | Products API, Document Search API |

The product id is what appears as `ProductId` in the gateway logs and as the `Product ID`
dimension on the token metrics. The display name is what a developer sees in the portal.

The AI Assistant API is deliberately excluded from the partner product. The AI Assistant API
policy also denies `Partner.Read` directly, so the boundary holds even when an internal
entitlement key is presented by mistake. That second control is the identity backstop shown in
the session.

### Component inventory

| Layer | Azure service | Default in this package | Demo role |
|---|---|---|---|
| Gateway | Azure API Management | Standard v2 | Import, products, subscriptions, policy, versions, revisions, developer portal |
| Retrieval | Azure AI Search | Basic or a supported configurable tier | Sample document index and claim-filtered queries |
| Model | Microsoft Foundry | AIServices S0 with a parameterized chat deployment | Grounded drafting of research summaries |
| Safety | Azure AI Content Safety | Configurable supported tier | Prompt and completion screening |
| Telemetry | Application Insights | Workspace based | Requests, dependencies, custom metrics, custom traces |
| Logs | Log Analytics | Pay as you go | Gateway logs, AI gateway logs, KQL analysis, workbook |
| Identity | Microsoft Entra ID and managed identity | System assigned APIM identity | Caller authentication and backend authorization |
| Optional isolation | Virtual network, private endpoints, private DNS | Secure profile only | Network isolation discussion |

## 3. Request and identity flow

This flow is what the audience sees during the core and security segments. The important idea is
that the caller credential never reaches a backend service.

```mermaid
sequenceDiagram
    autonumber
    participant user as Demo user
    participant entra as Microsoft Entra ID
    participant gw as APIM gateway
    participant mi as APIM managed identity
    participant back as Backend service
    participant tel as Application Insights

    user->>entra: Device code sign in for the demo client
    entra-->>user: Access token with audience, scope, and app role claims
    user->>gw: Request with bearer token and subscription key
    gw->>gw: Subscription and product check
    gw->>gw: validate-azure-ad-token against tenant signing keys
    gw->>gw: ip-filter for partner operations
    gw->>gw: validate-content and validate-parameters
    gw->>gw: rate-limit-by-key and quota decisions
    Note over gw: Caller credential is terminated here and is never forwarded
    gw->>mi: Request a token for the target resource
    mi-->>gw: Short lived bearer token bound to the APIM identity
    gw->>back: Backend call with the newly established credential
    back-->>gw: Backend response
    gw->>gw: Shape response and add correlation and X-Demo headers
    gw->>tel: Correlation id, operation, status, latency, decision metadata
    gw-->>user: Response with correlation id and no backend credentials
```

### Credential termination and re-establishment

1. The client presents two independent facts: a Microsoft Entra access token that proves who the
   caller is, and an API Management subscription key that proves which product entitlement is in use.
2. The gateway validates the token signature, issuer, audience, expiry, and required app role. It
   validates the subscription and product association separately.
3. The gateway stops the caller credential at the boundary. The inbound `Authorization` header is
   not passed through to Azure AI Search, Microsoft Foundry, or Azure AI Content Safety.
4. The gateway requests a new short-lived token from Microsoft Entra ID for the target resource
   using its system-assigned managed identity, then sets that token on the backend request.
5. Backends authorize the API Management identity through Azure RBAC role assignments, not through
   a shared key. There is no API key, connection string, or client secret held in policy, in the
   client, or in the repository.

This is the pattern that lets a security reviewer answer two common questions directly. First, a
stolen client token cannot be replayed against a backend, because backends do not trust caller
tokens. Second, backend access can be revoked centrally by removing one role assignment, without
redistributing credentials to clients.

## 4. Grounded research flow

The AI Assistant API is a retrieval-augmented generation flow. Retrieval happens first,
authorization is applied to retrieval, and the model receives only authorized sample passages.

```mermaid
sequenceDiagram
    autonumber
    participant user as Catalog editor
    participant gw as APIM gateway
    participant safety as Azure AI Content Safety
    participant search as Azure AI Search
    participant model as Microsoft Foundry model
    participant tel as Application Insights

    user->>gw: Research question with an optional product scope
    gw->>gw: Validate token, product entitlement, quota, and token budget
    gw->>safety: Screen the inbound request for unsafe content and injected instructions
    alt Request blocked
        safety-->>gw: Category and severity above threshold
        gw->>tel: Safety decision metadata without raw text
        gw-->>user: 400 with content_safety_blocked and X-Demo-Safety
    else Request allowed
        safety-->>gw: Allowed
        gw->>gw: Build the search filter from the validated role claim
        gw->>search: Filtered query with field projection and a top limit
        search-->>gw: Authorized sample passages with document identifiers
        gw->>gw: Assemble the grounded prompt from retrieved context only
        gw->>model: Chat completion request through the managed identity
        model-->>gw: Draft answer with source references
        gw->>safety: Screen the outbound completion
        safety-->>gw: Allowed
        gw->>gw: Enforce citation, grounding coverage, and human review requirements
        gw->>tel: Token metrics, latency, filter applied, citation count
        gw-->>user: Answer with citations, coverage, and X-Demo-Human-Review-Required
    end
```

### Why retrieval is authorized before generation

- The model never receives a document the caller was not entitled to retrieve, so there is no
  reliance on the model to hold something back.
- If a caller tries to widen scope through prompt text, the retrieval filter still restricts the
  candidate set, because the filter is built from token claims rather than from request text.
- Citations map every statement in the answer back to a sample document identifier, which is what
  makes the required human review step possible.
- The response reports `groundingCoverage`, `documentsConsidered`, and `documentsWithheld`, so a
  reviewer can see the shape of what was used without reading the underlying corpus.

## 5. Claim-derived search authorization

Client-supplied filter text is not trusted. The gateway builds the search filter from claims it
has already validated, then applies it as a system filter on the query.

```text
Validated token claims  ->  policy-built filter expression  ->  Azure AI Search query
```

`data\products.json` is the single source of truth for the role and classification model. The
gateway mirrors that model in policy.

| Classification | Access level | Meaning in the demo |
|---|---:|---|
| `Public` | 1 | Publishable sample catalog information |
| `Internal` | 2 | Internal sample working material |
| `Restricted` | 3 | Restricted sample material for assigned catalog staff personas |
| `Confidential` | 4 | Confidential sample material for the product administrator persona only |

| Validated role claim | Maximum access level | Additional constraint | Effect on the search query |
|---|---:|---|---|
| `ProductAdmin` | 4 | None | Broadest sample scope, including confidential material |
| `ProductEditor` | 3 | None | Standard and restricted material, no confidential material |
| `Partner.Read` | 2 | Partner shared products only | Public and internal material limited to products flagged as partner shared |
| `ReadOnly` | 1 | None | Public sample material only |

Access is granted only when both of the following hold, and the gateway expresses both as filter
predicates rather than as post-processing:

1. The caller role access level is greater than or equal to the record access level.
2. The record `allowedRoles` list contains the caller role.

For `Partner.Read` a third predicate applies: the parent product must be flagged as partner shared.

Design rules demonstrated in the session:

1. The client may send a query string and paging preferences. The client may not send a filter, a
   role, a classification, or a product entitlement.
2. The Document Search contract has no `filter` property, and the gateway rejects a set of reserved
   search control properties outright. A request that carries one is rejected with 400,
   `error.code` `validation_failed`, and `error.details[].issue` `not_accepted_from_caller`, naming
   the exact property that was refused, before anything reaches the backend.
3. Denials are specific enough to be actionable and generic enough to avoid disclosure. The gateway
   evaluates the record against the validated claims in a fixed order and returns the first code
   that matches.

   | Order | Condition | Code |
   |---:|---|---|
   | 1 | The record is `Confidential`, access level 4, and the caller is not `ProductAdmin` | `insufficient_role` |
   | 2 | The record access level is above the caller maximum access level | `classification_denied` |
   | 3 | The caller is partner scoped and the product is not partner shared | `partner_scope_denied` |
   | 4 | The role is excluded from the record, the product, or the API | `insufficient_role` |

   The Document Search API is the deliberate exception. `getDocumentById` folds the requested
   identifier into the claim-derived filter rather than performing a lookup by key, so an
   unauthorized record is never returned to the gateway and the caller receives 404 `not_found`
   instead of a 403. A 403 would confirm that the identifier exists, which is disclosure the design
   avoids.
4. The gateway projects only the fields the operation needs. Unused index fields are not returned
   to the caller and are not placed into the model prompt.
5. Cached search responses are keyed by the caller identity, the validated role, and the
   policy-built filter in addition to the query text, so a cached response cannot be served across
   an authorization boundary. The result is reported to the caller in `X-Demo-Cache`. `listProducts`
   and `searchDocuments` use the internal value cache because their key comes from the request body
   rather than the URL, and `getDocumentById` uses the HTTP response cache because its key is the
   URL plus the validated role header.

## 6. Trust boundaries

```mermaid
flowchart TB
    subgraph z1["Zone 1: Untrusted client"]
        c1["Demo workstation, REST Client, developer portal"]
    end

    subgraph z2["Zone 2: Identity provider"]
        c2["Microsoft Entra ID tenant"]
        c3["App registrations, app roles, consent"]
    end

    subgraph z3["Zone 3: Governed gateway"]
        c4["APIM inbound policy, token and subscription validation"]
        c5["Authorization shaping and rate control"]
        c6["APIM managed identity"]
        c7["Response shaping, caching, and header hygiene"]
    end

    subgraph z4["Zone 4: Azure data and AI services"]
        c8["Azure AI Search index"]
        c9["Microsoft Foundry deployment"]
        c10["Azure AI Content Safety"]
    end

    subgraph z5["Zone 5: Observability"]
        c11["Application Insights and Log Analytics"]
        c12["Monitoring workbook and KQL queries"]
    end

    c1 -->|"Boundary A: caller credential presented"| c4
    c2 --> c3
    c3 -.->|"Boundary B: signing keys and claim contract"| c4
    c4 --> c5
    c5 --> c6
    c6 -->|"Boundary C: new credential established"| c8
    c6 --> c9
    c6 --> c10
    c5 --> c7
    c7 -->|"Boundary D: metadata only telemetry"| c11
    c11 --> c12
```

| Boundary | What crosses it | What is enforced | What never crosses |
|---|---|---|---|
| A. Client to gateway | Bearer token, subscription key, query text | Token signature and claims, subscription and product, IP allow list, schema validation, rate limits | Backend keys, backend URLs, internal field names |
| B. Entra to gateway | Signing keys, issuer metadata, claim contract | Issuer, audience, expiry, required app role | Client secrets, because the demo client is a public client using device code |
| C. Gateway to Azure services | Managed identity token, policy-built query, grounded prompt | Azure RBAC least privilege, claim-derived filters, token budget, content safety | Caller token, caller subscription key, unauthorized document scope |
| D. Gateway to telemetry | Correlation id, operation, status, latency, decision codes, token counts | Sampling, retention, workspace RBAC | Raw prompt text, raw model completion text, full document bodies |

## 7. Telemetry and privacy model

Observability is designed so that an operator can answer "what happened and to whom" without
reading the substance of a request.

Recorded by default:

- Correlation identifier propagated end to end and returned to the caller in `X-Correlation-Id`
- API, API revision, operation, product, and subscription reference
- HTTP status, gateway latency, and backend latency
- Validated caller role and maximum access level, emitted as trace metadata
- Policy decision outcomes, for example token rejected, role not permitted, address not allowed,
  quota exceeded, or a content safety block
- Cache outcome, surfaced to the caller in `X-Demo-Cache`. The gateway `Cache` column records the
  HTTP response cache used by `getDocumentById`. `listProducts` and `searchDocuments` use the
  internal value cache, so their outcome appears in the header rather than in the gateway log.
- Token metrics emitted by `llm-emit-token-metric`, including prompt, completion, and total token
  counts with API, operation, product, and subscription dimensions

Not recorded by default:

- Raw prompt text
- Raw model completion text
- Full document bodies or field-level content
- Bearer tokens, subscription keys, or any credential material

### Demonstration response headers

All demonstration-specific response headers use the `X-Demo-` prefix so they are easy to point at
on screen and easy to strip in a downstream deployment.

| Header | APIs | Meaning |
|---|---|---|
| `X-Demo-Synthetic-Data` | All | Always true. Confirms generated sample content. |
| `X-Demo-Caller-Role` | All | The validated role claim used for filtering. |
| `X-Demo-Records-Withheld` | Products API | Records removed by the role filter. |
| `X-Demo-Cache` | Document Search API | `HIT`, `MISS`, or `BYPASS`. |
| `X-Demo-Safety` | AI Assistant API | Content safety verdict. |
| `X-Demo-Tokens-Consumed`, `X-Demo-Remaining-Tokens` | AI Assistant API | Token limit accounting. |
| `X-Demo-Grounding-Filter-Applied`, `X-Demo-Grounding-Coverage` | AI Assistant API | Grounding provenance. |
| `X-Demo-Human-Review-Required` | AI Assistant API | Always true. |
| `X-Demo-Denial-Reason` | AI Assistant API | `product_entitlement_denied`, `classification_denied`, or `partner_scope_denied`. |
| `X-Demo-Backend`, `X-Demo-Backend-Path` | All | Which logical backend and path the gateway selected, without exposing a real hostname. |
| `X-Demo-Transform` | Document Search API | Names the request transformation the gateway applied. |
| `X-Demo-Redacted-Fields` | Products API, Document Search API | Which fields the response shaping removed. |

`X-Correlation-Id`, `X-Api-Version`, and `X-Api-Revision` are returned alongside these headers and
are the join keys between what the audience sees on screen and what the monitoring queries read.

If an organization later needs content-level review, that becomes a deliberate, separately approved
capability with its own retention schedule, access control, and records determination. It is not
enabled by a demonstration package. The governance talking points cover this decision explicitly.

## 8. Synthetic data statement

- Every product, document, person, supplier, product line, identifier, date, and narrative in this
  package is invented for demonstration.
- No production data and no personal data is used, imported, indexed, or transmitted.
- The search index is seeded with the sample records in the package using the operator identity with
  a least-privilege data contributor role, not an administrative key.
- Because the data is synthetic and the package is a public sample, the demonstration environment is
  not a system of record and is not in scope for any assessment. Alignment considerations are
  discussed as design intent, never as an assertion of certification.

## 9. What the demonstrated AI can and cannot do

The assistant is a drafting and retrieval aid operating on sample material. Every response carries a
human review flag.

| Capability shown | Explicit limitation |
|---|---|
| Summarize authorized sample document passages | Cannot approve a purchase or an order |
| Draft a research note with citations | Cannot make a contractual commitment |
| Identify where sample sources agree or conflict | Cannot set, quote, or negotiate a price |
| Highlight passages for a person to review | Cannot make a business decision that a person should act on without review |

An answer without citations is treated as an unusable answer in this design, because a reviewer
cannot verify it.

## 10. Optional secure-network profile

The secure profile is a variation used for architecture discussion. The application contract, the
policies, and the identity model do not change. Only network reachability changes.

```mermaid
flowchart LR
    subgraph corp["Approved caller network"]
        client["Approved workstation or partner gateway"]
    end

    subgraph vnet["Azure virtual network"]
        subgraph snet1["Gateway subnet"]
            apimsec["API Management with outbound VNet integration"]
        end
        subgraph snet2["Private endpoint subnet"]
            pe1["Private endpoint for Azure AI Search"]
            pe2["Private endpoint for Microsoft Foundry"]
            pe3["Private endpoint for Azure AI Content Safety"]
        end
        dns["Private DNS zones"]
    end

    subgraph azservices["Azure services with public access disabled"]
        s1["Azure AI Search"]
        s2["Microsoft Foundry"]
        s3["Azure AI Content Safety"]
    end

    subgraph obs2["Observability"]
        law2["Log Analytics workspace"]
    end

    client -->|"approved ingress path"| apimsec
    apimsec --> dns
    dns -.->|"name resolution to private addresses"| pe1
    dns -.-> pe2
    dns -.-> pe3
    apimsec --> pe1
    apimsec --> pe2
    apimsec --> pe3
    pe1 --> s1
    pe2 --> s2
    pe3 --> s3
    apimsec --> law2
```

| Balanced profile | Secure profile |
|---|---|
| Public service endpoints protected by Microsoft Entra ID, managed identity, and RBAC | Public network access disabled on data and AI services |
| No virtual network dependency, fastest to stand up for a session | Virtual network, subnets, private endpoints, and private DNS zones required |
| Suitable for a demonstration with synthetic data | Suitable as a starting point for a production design review |
| Operator needs subscription-level resource creation rights | Additional networking, DNS, and policy approvals are typically required |
| Same policies, same identity model, same telemetry | Same policies, same identity model, same telemetry |

Parameter profiles live in [../infra/balanced.bicepparam](../infra/balanced.bicepparam) and
[../infra/secure-network.bicepparam](../infra/secure-network.bicepparam). Adopting the secure
profile does not by itself make an environment compliant. It removes network reachability as an
attack path, which is one control among many.

## 11. Assumptions and non-goals

Assumptions:

- The operator supplies the subscription, region, resource prefix, and publisher email at deployment time.
- Model availability, SKU availability, and quota vary by subscription and region, so the model
  deployment is parameterized and checked during preflight rather than assumed.
- The demo client is a public client using device code sign in, so no client secret is created or stored.
- Runtime identifiers, tokens, and subscription keys stay in the ignored `.demo-state` directory and
  are never committed.
- No Azure resources were deployed while this package was authored. Every claim about live behavior
  is a design statement, not a validation result.

Non-goals for this package:

- Production high availability, multi-region failover, or disaster recovery design
- Immutable audit export, long-term records retention, or legal hold implementation
- Security information and event management integration and detection engineering
- Formal model evaluation, red teaming, or bias assessment
- Any statement of certification, authorization, or approval under any framework

## 12. Related material

| Topic | Location |
|---|---|
| Package overview and setup commands | [../README.md](../README.md) |
| API contracts and path table | [../apis/README.md](../apis/README.md) |
| Sample data, role model, and deterministic counts | [../data/README.md](../data/README.md) |
| Session script, cut paths, and recovery notes | [../presenter/presenter-guide.md](../presenter/presenter-guide.md) |
| Slide sequence mapped to the timeline | [../presenter/slide-outline.md](../presenter/slide-outline.md) |
| Governance and responsible AI discussion | [../presenter/governance-talking-points.md](../presenter/governance-talking-points.md) |
| KQL queries used in the monitoring segment | [../monitoring/queries.kql](../monitoring/queries.kql) |
| Deployable monitoring workbook template | [../monitoring/workbook.json](../monitoring/workbook.json) |
