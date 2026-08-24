# Presenter Guide

A 45-minute Azure API Management demonstration built on a public, vendor-neutral sample:
a Products API, a Document Search API, and an AI Assistant API.

> Every product, document, person, supplier, identifier, and model response in this session is
> fictional and synthetic. This package is a pattern demonstration, not a production reference
> implementation, and nothing in it is a certification or an endorsement. The AI capability
> shown is a drafting and retrieval aid. It cannot approve purchases, make commitments, set
> prices, or make business decisions.

## How to use this guide

- The `Say this` lines are speaking prompts, not a script to read word for word. Adapt the
  wording, keep the meaning.
- Every demo block has a hard stop. Timing gates protect the closing segment, which is where
  decisions get made.
- Every demo block has a shortened cut path. Use it the moment you are two minutes behind.
- The audience is mixed. Lead each block with the business outcome, then show the control that
  produces it.

## Session timeline

| Clock | Segment | Focus |
|---|---|---|
| 0:00 to 3:00 | Context and agenda | Framing and the synthetic data statement |
| 3:00 to 12:00 | Demo 1, governed API front door | Core API Management |
| 12:00 to 22:00 | Demo 2, zero trust security controls | Identity, policy, audit |
| 22:00 to 33:00 | Demo 3, document search with claim-derived authorization | Azure AI Search through the gateway |
| 33:00 to 42:00 | Demo 4, grounded AI research with an AI gateway | Microsoft Foundry through the gateway |
| 42:00 to 45:00 | Wrap-up and Q&A | Next steps and governance |

Total: 45 minutes. The four live blocks consume 39 minutes. The opening and closing consume
6 minutes.

## Personas used in the session

| Role claim | Max access level | Scope in the demonstration |
|---|---:|---|
| `ProductAdmin` | 4 | Broadest sample access, including `Confidential` material |
| `ProductEditor` | 3 | Standard and `Restricted` material, no `Confidential` material |
| `Partner.Read` | 2 | Partner shared products only, `Public` and `Internal` material, no AI Assistant |
| `ReadOnly` | 1 | `Public` sample summaries only |

Two API Management products carry the entitlements: `apim-demo-internal`, shown in the portal as
Internal Catalog Staff, for the internal personas, and `apim-demo-partner`, shown as External
Reseller Partner, for the reseller partner persona. Their subscription resources are
`apim-demo-internal-sub` and `apim-demo-partner-sub`. The partner product includes the Products
API and the Document Search API and excludes the AI Assistant API.

## Pre-session setup, outside the timed session

This work happens before the audience is in the room. None of it belongs inside the 45 minutes.

### T minus 24 hours

- Deploy the balanced profile into the operator subscription and review the resource group contents.
- Seed the sample search index and confirm the expected document count.
- Run `.\scripts\Test-Demo.ps1 -Mode Live` and resolve every failure before the day of the session.
- Publish the developer portal and confirm the demo products and APIs are visible to the demo identity.
- Confirm the model deployment name, capacity, and region match what is actually deployed.
- Rehearse the full 45 minutes end to end at least once with the timer visible.

### T minus 60 minutes

- Sign in to Azure with the operator account and select the demo subscription.
- For each role in the run of show, assign that single role with
  `.\scripts\Initialize-Entra.ps1 -AssignRoleToSignedInUser -SignedInUserRole "<role>"`, then acquire
  its token with `.\scripts\Get-DemoToken.ps1 -Role "<role>"`. Previously issued tokens keep their
  claims until they expire.
- Add the presenter public IP address to the partner allow list by setting
  `demo-partner-ip-allow-from`, `demo-partner-ip-allow-to`, and `demo-ip-allowlist-enabled`.
- Send warm-up calls on every operation you plan to show so caches, connections, and telemetry
  pipelines are active.
- Open the monitoring workbook and confirm records from the warm-up calls are visible.
- Start the offline fallback once in a spare terminal to prove it works, then stop it.

### T minus 15 minutes

- Set browser and terminal font size for the back of the room.
- Arrange the tab order below and close everything else.
- Silence notifications, chat, and calendar alerts on the presentation display.
- Confirm the timer is running and visible only to you.
- Confirm no credential, token value, subscription key, or `.demo-state` content is visible anywhere.

### Tab and window order

| Position | Surface | Purpose |
|---|---|---|
| 1 | Slides | Opening, transitions, closing |
| 2 | API Management overview blade | APIs, products, subscriptions, policies, revisions |
| 3 | Developer portal | Discovery, subscription request, try it |
| 4 | Editor with `client\apim-demo.http` | All live calls |
| 5 | Terminal in the repository root | Token acquisition and fallback control |
| 6 | Monitoring workbook | Telemetry, denials, tokens, audit |
| 7 | Architecture diagram from `architecture\architecture.md` | Whiteboard for questions |

Never present from a tab you have to search for. If it is not in this list, close it.

## Opening, 0:00 to 3:00

Pacing: agenda by 1:00, ground rules by 2:00, first transition by 3:00.

1. State the business problem in one sentence.

   > **Say this:** "Every organization in this room already has data that other people
   > legitimately need. The hard part has never been moving the data. The hard part is proving
   > who asked for it, what they were allowed to see, and what the system did about it."

2. Set the ground rules on data and scope.

   > **Say this:** "Everything you will see today is fictional. Sample products, sample
   > documents, sample people. Nothing here touches a real record, this is a public sample
   > package, and nothing here is a certification. What we are testing is the pattern."

3. State what the AI in this demonstration will not do.

   > **Say this:** "The assistant at the end drafts and cites. It does not approve purchases, it
   > does not commit your organization to anything, it does not set prices, and it does not
   > decide. A person reviews every output, and the system is built so that review is possible."

4. Give the agenda and the promise.

   > **Say this:** "Four blocks. A governed front door, the security controls behind it,
   > controlled document search, and grounded AI. By the end you will be able to tell whether
   > this pattern is worth a deeper technical review."

> **Transition bridge:** "Let me start with the front door, because everything else depends on it."

---

## Demo 1: Governed API front door

**Time box:** 3:00 to 12:00, nine minutes. Hard stop at 12:00.

**WOW moment:** An OpenAPI file becomes a governed, discoverable, versioned, monitored product in
minutes, with no change to the backend service.

**Pacing:** steps 1 to 3 by minute 6, steps 4 to 6 by minute 10, steps 7 and 8 by minute 12.

**Prerequisites**

- API Management deployed and reachable, with the Products API and the Document Search API imported
- `apim-demo-internal` and `apim-demo-partner` products created, with the `apim-demo-internal-sub`
  and `apim-demo-partner-sub` subscriptions active and their keys loaded into the REST Client
  environment
- Developer portal published and reachable
- Version set `products-api-versions` present, with revision 1 current and revision 2 present as a draft
- Application Insights connected and receiving data from the warm-up calls

**Policies exercised in this block**

- Inbound and outbound pipeline shown in code view
- Header transformation and backend routing with `set-backend-service`
- Response shaping with `set-body`, and value caching with `cache-lookup-value` and
  `cache-store-value` on `listProducts`

**Steps**

1. Show the imported Products API in the API Management APIs blade and point at the four operations
   that came from the OpenAPI contract.

   > **Say this:** "This started as an OpenAPI file from a catalog system. Importing it gave us the
   > operations, the schemas, and the parameters. We did not modify the backend to get here, and we
   > did not ask the backend team for a code change."

2. Open the frontend and backend settings side by side to show the public contract separated from
   the internal service.

   > **Say this:** "The address your partners use and the address the real system uses are now two
   > different things. That single separation is what lets you move, replace, or protect the backend
   > later without breaking every consumer."

3. Open the Products blade, show `apim-demo-internal` and `apim-demo-partner` under their display
   names Internal Catalog Staff and External Reseller Partner, and show the
   `apim-demo-internal-sub` and `apim-demo-partner-sub` subscriptions.

   > **Say this:** "A product is an entitlement package. Internal catalog staff get one product, an
   > outside reseller gets a different one, and the difference between them is policy, not a second
   > copy of your system."

4. Open the developer portal and show discovery, the operation reference, and where a partner
   requests access.

   > **Say this:** "This is how an approved partner finds the API, reads the contract, and requests a
   > subscription. Instead of emailing credentials around, you get a request, an approval, and a record."

5. Send `GET /products/v1/products` from `client\apim-demo.http` with the `ProductAdmin` token and show
   the response together with the `X-Correlation-Id`, `X-Demo-Caller-Role`, and `X-Demo-Synthetic-Data`
   response headers.

   > **Say this:** "That is a normal call through the gateway. Notice the correlation id in the
   > response. Every single request carries one, and we will use it later to answer the question every
   > reviewer eventually asks, which is what exactly happened on this call."

6. Open the policy editor in code view and show the inbound pipeline for `listProducts`.

   > **Say this:** "This is the control plane in one screen. Everything the gateway does to a request
   > is declared here, it is versioned, and it can be reviewed by someone who has no access to
   > production."

7. Show the version set and revisions, point at the current revision marker, and show `X-Api-Revision`
   in the response.

   > **Say this:** "Versions let a partner stay on a contract they already integrated with. Revisions
   > let us stage a change, test it, and promote it without a maintenance window. That combination is
   > how you avoid the flag day migration everyone here has lived through at least once."

8. Switch to the monitoring workbook and show the traffic overview and latency tiles reflecting the
   calls just made.

   > **Say this:** "The telemetry is already there. Volume, latency, and failure rate by API and
   > operation, without adding a single line of code to the backend."

**Troubleshooting**

| Symptom | Likely cause | Recovery inside the demo |
|---|---|---|
| Portal shows no APIs or an empty product | Developer portal was never published after the last change | Say that publication is a separate step, show the same content in the APIs and Products blades, and continue |
| `listProducts` returns 401 | Access token expired between setup and the session | Run the token script in the terminal tab, resend, and use the pause to explain that short token lifetime is the point |
| `listProducts` returns 404 or a backend error | Backend URL or operation path drifted from the imported contract | Switch to the operation that succeeded during warm-up, or start the offline fallback and continue with fixtures |
| Workbook tiles are empty | Telemetry has not been ingested yet | Move to the traffic table instead of the tiles, and note the normal ingestion delay rather than waiting on screen |
| First call is slow | Cold connection after idle time | Send the request twice and use the second result to make the caching point early |

**Transition bridge**

> **Say this:** "So we have a front door and we can see through it. The next question is the one your
> security team is already thinking about, which is who is allowed through it."

**Hard stop:** 12:00. If step 6 is not complete by minute 11, skip steps 7 and 8, deliver the
transition bridge, and pick up versions and revisions in the closing if there is interest.

**Shortened cut path, four minutes:** steps 1, 3, 5, and 7 only. Skip the developer portal, the policy
editor, and the workbook. The point to preserve is that one imported contract becomes a governed,
versioned product without touching the backend.

---

## Demo 2: Zero trust security controls

**Time box:** 12:00 to 22:00, ten minutes. Hard stop at 22:00.

**WOW moment:** The same request succeeds or fails on identity alone, the caller credential never
reaches the backend, and every decision is already recorded with a correlation id.

**Pacing:** steps 1 to 3 by minute 15, steps 4 to 6 by minute 19, steps 7 and 8 by minute 22.

**Prerequisites**

- Microsoft Entra API registration exposing the `ProductAdmin`, `ProductEditor`, `Partner.Read`, and
  `ReadOnly` app roles, assigned to the demo identities
- Fresh tokens for at least two roles, plus one deliberately invalid or expired token
- `apim-demo-internal-sub` key loaded, and one request configured with no key at all
- Presenter public IP address present in the allow list, and one partner operation enforcing it.
  Enforcement is off until the `demo-ip-allowlist-enabled` named value is set to `true` and the
  `demo-partner-ip-allow-from` and `demo-partner-ip-allow-to` values hold a real range
- A request body that deliberately violates the published schema, for the validation step
- Managed identity role assignments in place for Azure AI Search and the model endpoint

**Policies exercised in this block**

- `validate-azure-ad-token` for signature, issuer, audience, expiry, and role claim
- `ip-filter` for partner operations
- `validate-content` and `validate-parameters` for schema enforcement
- `rate-limit-by-key` for per-subscription control
- `authentication-managed-identity` for backend credential establishment

**Steps**

1. Send `GET /products/v1/products` with no `Authorization` header and show the 401 with
   `error.code` `missing_token`.

   > **Say this:** "No token, no entry. The gateway rejected that before it touched anything behind
   > it. Nothing downstream was reached, nothing downstream was consulted, and nothing downstream had
   > to be secured to make that happen."

2. Send the same request with a valid token and no `Ocp-Apim-Subscription-Key`, and show the 401 with
   `missing_subscription_key`.

   > **Say this:** "Identity alone is not enough. The caller also has to be entitled to this product.
   > Who you are and what you are subscribed to are two separate checks, and both have to pass."

3. Send the same request with a valid token and the `apim-demo-internal-sub` key, and show it succeed.

   > **Say this:** "Same request, same endpoint, same second. The only variable that changed was the
   > credential. That is what makes access reviewable instead of anecdotal."

4. Show the decoded token claims and the matching `validate-azure-ad-token` statement in the policy
   editor.

   > **Say this:** "The gateway validates the signature, the issuer, the audience, the expiry, and the
   > role claim. If your tenant revokes access or removes a role, that decision takes effect here
   > without anyone redeploying an application."

5. Send a partner operation with the `Partner.Read` token and the `apim-demo-partner-sub` key from the allowed
   address, then show the `ip-filter` policy and describe the blocked path.

   > **Say this:** "For outside organizations we add network context to identity. The partner has to
   > be who they say they are, entitled to the product, and calling from an approved address. If any
   > one of those is missing, the answer is no."

6. Send `POST /documents/v1/search` with a `filter` property in the body and show the 400 with
   `error.code` `validation_failed` and `error.details[].issue` `not_accepted_from_caller`.

   > **Say this:** "The gateway validates every request against the published schema. This one tried
   > to send its own search filter. Search control properties are not accepted from callers at all,
   > so it stopped at the edge, and the response names the exact property it refused instead of
   > becoming a backend defect report."

7. Show the managed identity configuration and explain credential termination and re-establishment.

   > **Say this:** "Here is the part that matters most to a security reviewer. The caller credential
   > stops at the gateway. It is never forwarded. API Management then uses its own managed identity to
   > get a short-lived token for the backend. There is no shared key in the client, no connection
   > string in the policy, and no secret in the repository. To cut off backend access you remove one
   > role assignment, and you do not have to reissue credentials to anyone."

8. Open the monitoring workbook denials view and find the 401 and 403 events from this block by
   correlation id.

   > **Say this:** "Every allow and every deny is already recorded with a correlation id, the
   > operation, the product, and the reason. That is the audit trail, and it exists because the request
   > went through a governed front door rather than around it."

**Production pattern to name explicitly**

Use these four sentences when someone asks what production would look like. They are the Zero Trust
framing that security reviewers expect to hear.

- Verify explicitly. Every request is authenticated and authorized on its own merits, with no implicit
  trust from network position.
- Use least privilege. The gateway identity holds read and use roles only, and callers hold
  product-scoped entitlements only.
- Assume breach. Caller credentials never reach backends, backend tokens are short lived, and every
  decision is recorded for investigation.
- Remove standing access. There are no shared keys or connection strings to rotate, and the optional
  secure-network profile removes public reachability as an additional layer.

**Troubleshooting**

| Symptom | Likely cause | Recovery inside the demo |
|---|---|---|
| The intended 401 returns 200 | A cached or stale valid token is still attached to the request | Use the request that has no authorization header at all, and note that a stale token in a client is exactly why short lifetimes matter |
| The valid call returns 403 unexpectedly | Presenter IP changed, or the role claim is missing from the token | Switch to the internal operation that does not enforce the IP filter, and cover the partner control verbally |
| Token acquisition prompts for consent during the session | Consent was not granted during setup | Do not attempt consent live. Use the pre-acquired token from the environment file and continue |
| Denials do not appear in the workbook | Ingestion delay between the call and the workspace | Show the denials from the warm-up calls instead, and state the delay rather than refreshing repeatedly |
| The invalid search body is accepted | The request went to an operation without schema validation | Point at the `validate-content` statement in the policy editor and describe the enforcement rather than retrying blind |

**Transition bridge**

> **Say this:** "That is the control layer. Now let me show you what it looks like when the thing
> behind the gateway is not a product record, but a document index that different people are allowed
> to see differently."

**Hard stop:** 22:00. If step 5 is not complete by minute 20, go directly to step 7 and skip steps 6
and 8. The managed identity point is the one that cannot be cut.

**Shortened cut path, five minutes:** steps 1, 3, 7, and 8 only. Skip subscription key separation, IP
filtering, and request validation. The point to preserve is that identity decides the outcome and the
caller credential never reaches the backend.

---

## Demo 3: Document search with claim-derived authorization

**Time box:** 22:00 to 33:00, eleven minutes. Hard stop at 33:00.

**WOW moment:** Two people send the identical query and get legitimately different results, because
the authorization filter is built by the gateway from validated claims and cannot be influenced by
the caller.

**Pacing:** steps 1 to 3 by minute 26, steps 4 and 5 by minute 30, steps 6 and 7 by minute 33.

**Prerequisites**

- Azure AI Search index `demo-product-documents` seeded with the sixteen sample documents
- Managed identity holding a least-privilege read role on the search index
- Fresh `ProductAdmin` and `Partner.Read` tokens acquired with `.\scripts\Get-DemoToken.ps1`
- Response caching enabled on `searchDocuments`, and the cache allowed to expire before step 5
- A request body that attempts to supply its own filter, for step 6

**Policies exercised in this block**

- `authentication-managed-identity` for the Azure AI Search backend call
- `set-body` and query shaping to build the claim-derived filter
- `validate-content` to reject caller-supplied filter and scope properties
- `cache-lookup-value` and `cache-store-value` on `searchDocuments`, keyed by the caller identity,
  the validated role, and the policy-built filter
- `cache-lookup` and `cache-store` on `getDocumentById`, which vary by the `X-Demo-Caller-Role` header
- `getDocumentById` folds the requested identifier into the claim-derived filter instead of doing a
  lookup by key, so an unauthorized document returns 404 `not_found` rather than a 403 that would
  confirm the identifier exists

**Steps**

1. Show the Document Search API in the gateway and point out that the search service has no direct
   public path.

   > **Say this:** "The search service has no public front door in this design. Callers never talk to
   > it. They talk to an operation we defined, and the gateway does the talking on their behalf."

2. Send `POST /documents/v1/search` with `{"query": "supplier"}` and the `ProductAdmin` token, and show
   the results including the restricted supplier agreement `DOC-DEMO-0005`.

   > **Say this:** "This administrator is entitled to restricted supplier material, so the restricted
   > supplier agreement comes back. Nothing in the request said what they were allowed to see. That
   > came from their token."

3. Send the identical query with the `Partner.Read` token and show the reduced result set with
   `DOC-DEMO-0005` absent and `X-Demo-Caller-Role` set to `Partner.Read`.

   > **Say this:** "Same query text, same endpoint, same index. Different results, because a reseller
   > partner gets shareable material only, and only for products flagged as partner shared. This is
   > the difference between telling people not to look and building a system where the wrong material
   > is never returned."

4. Open the policy and show where the filter is constructed from validated claims.

   > **Say this:** "The filter is assembled here, from claims the gateway already validated. Two
   > conditions have to hold: the caller access level has to reach the record classification, and the
   > record has to list the caller role. For a partner a third condition applies, the parent product
   > has to be partner shared. The caller cannot send a filter, a role, or a classification.
   > Authorization is something the system asserts, not something the client requests."

5. Send the same query twice and show `X-Demo-Cache` move from `MISS` to `HIT`, then call
   `getDocumentById` twice and show the cache hit ratio tile in the workbook.

   > **Say this:** "Repeat queries are served from cache, which cuts latency and cost. The cache key
   > includes the caller identity, the validated role, and the filter the gateway derived, so a
   > cached answer can never leak across an authorization boundary. That detail is the difference
   > between a safe cache and an incident. The document lookup uses the response cache, so its hit
   > rate shows up in telemetry as well as in the header. And notice what that lookup returns for a
   > document this role may not read. It is a 404, not a 403, because a 403 would confirm the
   > identifier exists."

6. Send the same search with a `filter` property added to the body and show the 400 with
   `validation_failed` and the detail issue `not_accepted_from_caller`.

   > **Say this:** "Here is someone trying to widen their own scope through the request. The gateway
   > does not negotiate. Search control properties are not accepted from callers at all, the
   > response names the exact property it rejected, and the attempt is recorded."

7. Show the shaped response fields and contrast them with the raw index schema.

   > **Say this:** "We return only the fields the operation needs. Internal identifiers, handling
   > markers, and anything the consumer has no business receiving never leave the gateway. Data
   > minimization is a policy decision here, not a code change in five different clients."

**Troubleshooting**

| Symptom | Likely cause | Recovery inside the demo |
|---|---|---|
| Both roles return the same results | The second token is stale, or both tokens carry the same role claim | Show the role claim in each token, reacquire the second token, or narrate the expected difference and move on |
| The search call returns 403 from the backend | Managed identity role assignment missing or not yet effective | State that backend authorization is doing its job, switch to the fallback fixtures, and continue the authorization narrative |
| Empty result set for every role | Index seeding did not complete, or the index name drifted | Use the fallback fixtures, and note that the authorization behavior is identical because it is enforced at the gateway |
| No cache hit appears | Cache duration expired between the two calls, or the vary-by key differs | Send the pair again back to back, and if it still misses, explain the cache key design instead of retrying a third time |
| The workbook cache tile is empty after the search comparison | `searchDocuments` uses the value cache, which does not reach the gateway log | Point at the `X-Demo-Cache` header on screen and state that the tile covers `getDocumentById`, which uses the response cache |
| The filter attempt returns 200 | The request went to an operation without schema validation | Point at the contract and the `validate-content` statement, and describe the enforcement rather than improvising a new payload |

**Transition bridge**

> **Say this:** "So retrieval is already authorized before anything else happens. That is exactly the
> property you need before you let a model anywhere near this material."

**Hard stop:** 33:00. If step 4 is not complete by minute 30, skip steps 5 and 6 and close with step 7.
The role comparison plus the claim-derived filter explanation is the minimum viable version of this block.

**Shortened cut path, five minutes:** steps 2, 3, and 4 only. Skip the cache, the filter attempt, and
response shaping. The point to preserve is that identical queries return different results because the
gateway derives the filter from validated claims.

---

## Demo 4: Grounded AI research with an AI gateway

**Time box:** 33:00 to 42:00, nine minutes. Hard stop at 42:00.

**WOW moment:** The assistant answers only from documents the caller was authorized to retrieve, cites
every source, refuses unsafe and injected instructions, and reports its own token consumption to the
operator.

**Pacing:** steps 1 to 3 by minute 36, steps 4 and 5 by minute 39, steps 6 and 7 by minute 42.

**Prerequisites**

- Microsoft Foundry deployment reachable through the gateway using the managed identity
- `llm-token-limit` configured with a budget small enough to demonstrate
- Content safety and prompt shield enabled on the AI Assistant API scope
- Token metric emission enabled and visible in the workbook
- Fresh `ProductEditor` and `Partner.Read` tokens, with the `apim-demo-internal-sub` and
  `apim-demo-partner-sub` keys loaded separately
- A prepared prompt-injection example and a prepared unsafe-content example for `createSafetyReview`

**Policies exercised in this block**

- `authentication-managed-identity` for the model backend call
- `llm-token-limit` for per-subscription consumption control
- `llm-content-safety` with `shield-prompt` and `enforce-on-completions`
- `llm-emit-token-metric` for prompt, completion, and total token metrics

**Steps**

1. Show the AI Assistant API in the gateway and state that the model endpoint is not exposed directly.

   > **Say this:** "The model is behind the same front door as everything else. No application holds a
   > model key, and no team gets a private path to the model. If that sounds restrictive, it is the
   > reason this is governable at all."

2. Send `POST /assistant/v1/research` with the `ProductEditor` token and show the answer, its citations,
   `groundingCoverage`, and the `X-Demo-Grounding-Filter-Applied` and `X-Demo-Human-Review-Required`
   response headers.

   > **Say this:** "The answer is assembled from documents this editor was authorized to retrieve, and
   > every claim points back to a specific sample document. The response also reports how many
   > documents were considered and how many were withheld. An answer without citations is not a useful
   > answer here, because nobody can verify it."

3. Send the same request with the `Partner.Read` token and the `apim-demo-internal-sub` key, and show the 403
   with `insufficient_role` and `X-Demo-Denial-Reason: product_entitlement_denied`.

   > **Say this:** "Watch this carefully. Even with an internal entitlement key supplied by mistake,
   > this partner identity still cannot use the AI Assistant. The partner product does not include the
   > API, and the API policy denies the role as a second, independent control. The request is refused
   > before retrieval or generation begins."

4. Send the prompt-injection example and show it refused, with `X-Demo-Safety` reporting the verdict.

   > **Say this:** "That request tried to talk the assistant out of its instructions and into
   > revealing restricted material. The safety layer inspects the request before the model sees it,
   > and the retrieval filter would still have applied even if the text had been persuasive. Two
   > independent controls, not one."

5. Send the unsafe-content example to `POST /assistant/v1/safety-review` and show the blocked verdict
   with its categories.

   > **Say this:** "Blocked, with a category and a reason code recorded. What we did not record is the
   > text of the request, and that is deliberate. We log the decision, not the substance."

6. Trigger the token limit and show the 429 with `token_limit_exceeded` and the
   `X-Demo-Remaining-Tokens` header.

   > **Say this:** "Consumption is capped per subscription. One team, one integration, or one runaway
   > script cannot consume the whole budget, and the limit is enforced at the gateway rather than
   > discovered on an invoice."

7. Open the workbook token metrics and show consumption by product and operation.

   > **Say this:** "This is what finance and operations actually need. Token consumption attributed to
   > a product and an operation, in near real time, without reading a single prompt. That is how you
   > fund this, cap it, and report on it."

**Troubleshooting**

| Symptom | Likely cause | Recovery inside the demo |
|---|---|---|
| The model call returns 429 from the backend | Deployment capacity is saturated or shared with another workload | Say that capacity is a first-class planning input, show the token metrics view, and continue with the fallback response |
| The answer arrives without citations | Retrieval returned nothing for the question as phrased | Use the rehearsed question that is known to retrieve, and state that an uncited answer is treated as unusable by design |
| The injection example is answered normally | The prompt went to an operation without the safety policy applied | Show the `llm-content-safety` statement in the policy editor and describe the control rather than improvising a stronger prompt live |
| The partner denial returns 200 | The partner token carries an unexpected role, or an internal token was paired with the internal key | Show the decoded role claim, reacquire the `Partner.Read` token, and narrate the two independent controls |
| The token metrics view is empty | Metric dimensions not enabled, or ingestion delay | Show the AI gateway token accounting table instead, and note the ingestion delay |

**Transition bridge**

> **Say this:** "That is the whole pattern end to end. Let me close with what it would take to evaluate
> this seriously."

**Hard stop:** 42:00. If step 4 is not complete by minute 39, skip steps 5 and 6 and finish with step 7.
Never let this block run into the closing.

**Shortened cut path, four minutes:** steps 2, 3, and 4 only. Skip the unsafe-content example, the token
limit, and the metrics view. The points to preserve are that every answer is cited, partner identity is
refused even with the wrong internal entitlement key, and prompt injection has a separate control.

---

## Wrap-up and Q&A, 42:00 to 45:00

Pacing: summary by 43:00, next steps by 44:00, close by 45:00.

1. Summarize the pattern in one sentence.

   > **Say this:** "One governed front door, identity that decides outcomes, authorization applied
   > before retrieval, retrieval applied before generation, and a record of every decision."

2. Restate the boundaries without hedging.

   > **Say this:** "Everything today was synthetic sample data. This is a pattern demonstration, not a
   > certification, and the assistant drafts and cites rather than decides. Purchasing, pricing, and
   > commercial commitments stay with people."

3. Offer the next step.

   > **Say this:** "The useful next step is a scoped technical review with your security, records, and
   > privacy stakeholders in the same room, against one real scenario, with the data still synthetic."

4. Take questions, and park anything that needs a specific answer you do not have.

   > **Say this:** "If a question needs a definitive answer about your environment or your obligations,
   > I would rather write it down and come back with the right person than guess in front of you."

### Prepared answers for likely questions

| Question | Response |
|---|---|
| Is this certified for our requirements | This is a public sample using synthetic data, so it is not in scope for an assessment. The design aligns to the controls a reviewer would examine, including identity, least privilege, and audit. A determination is made by your reviewers, not by a sample package. |
| Where does our data go | The gateway calls Azure services in a region you select. Residency, retention, and any content logging are configuration decisions your team controls, and they belong in the technical review. |
| Can the AI make the decision for us | No. It drafts and cites from material the caller was authorized to retrieve. Every output carries a human review flag, and the design treats an uncited answer as unusable. |
| What happens if the model is wrong | Citations exist so a person can check. That is the control. Model output is an input to a human decision, never the decision. |
| How do we control cost | Token limits per subscription at the gateway, token metrics attributed to products and operations, and caching where responses are safe to reuse. |
| Do we have to expose anything publicly | No. The balanced profile uses public service endpoints protected by identity and RBAC. The secure-network profile in the architecture document removes public reachability using private endpoints. |
| Has this been validated in a live Azure subscription | Not by this package. Validation here is local, against contracts, policies, and a deterministic fallback. Live behavior depends on your subscription, region, quota, and tenant configuration. |

## Reference: denial reason codes

These are the codes the demonstration returns. Knowing them lets you read a failure on screen without
opening a policy file.

| Status | Reason codes | What to say in one line |
|---|---|---|
| 400 | `validation_failed`, `invalid_request`, `content_safety_blocked` | The request was malformed, out of contract, or blocked by the safety layer |
| 401 | `missing_token`, `invalid_token`, `missing_subscription_key` | The caller did not prove identity, or did not present an entitlement |
| 403 | `insufficient_role`, `classification_denied`, `partner_scope_denied`, with `X-Demo-Denial-Reason: product_entitlement_denied` identifying the partner AI boundary | The caller is known, but not permitted for this record or product |
| 404 | `not_found` | The identifier is well formed and either there is no matching sample record or the caller is not entitled to learn that one exists |
| 429 | `rate_limit_exceeded`, `token_limit_exceeded` | Call rate or AI token budget was exceeded |
| 503 | Not applicable | A health probe reports a dependency problem |

### How a 403 is chosen, in order

The gateway evaluates the record against the validated claims in a fixed order, and the first
condition that matches decides the code. Read the code on screen against this list rather than
guessing which control fired.

| Order | Condition | Code returned | Worked example |
|---:|---|---|---|
| 1 | The record is `Confidential`, access level 4, and the caller is not `ProductAdmin` | `insufficient_role` | `ProductEditor` requests `PROD-DEMO-0006` |
| 2 | The record access level is above the caller maximum access level | `classification_denied` | `Partner.Read` requests `PROD-DEMO-0004`, which is `Restricted` and above the partner maximum of 2 |
| 3 | The caller is partner scoped and the product is not partner shared | `partner_scope_denied` | `Partner.Read` requests `PROD-DEMO-0003`, which is within level but not shared with partners |
| 4 | The role is excluded from the record, the product, or the API | `insufficient_role` | `Partner.Read` calls the AI Assistant API, with `X-Demo-Denial-Reason: product_entitlement_denied` |

Two of the four return `insufficient_role`, and that is the point worth making out loud. The
confidential tier and an API the role may not touch fail the same way, because both are role
membership decisions. `classification_denied` is the one that shows the decision is made per record
rather than per user, and `partner_scope_denied` is the one that shows scope can be narrower than
classification alone would suggest.

The Document Search API is the deliberate exception. `getDocumentById` returns 404 `not_found`
rather than a 403 when the caller is not entitled to the document, because the identifier is folded
into the claim-derived filter and an unauthorized record is never returned to the gateway at all. A
403 would confirm that the identifier exists. Say that explicitly if someone asks why the two APIs
answer differently.

## Reference: demonstration response headers

| Header | Where it appears | What to point at |
|---|---|---|
| `X-Correlation-Id` | All APIs | The identifier that ties the call to telemetry |
| `X-Demo-Synthetic-Data` | All APIs | Always true, the standing reminder that this is sample content |
| `X-Demo-Caller-Role` | All APIs | The validated role claim the gateway used |
| `X-Demo-Records-Withheld` | Products API | How many records the role filter removed |
| `X-Demo-Cache` | Document Search API, Products API | `HIT`, `MISS`, or `BYPASS` |
| `X-Demo-Transform` | Document Search API | The request transformation the gateway applied |
| `X-Demo-Redacted-Fields` | Products API, Document Search API | Fields removed by response shaping |
| `X-Demo-Backend`, `X-Demo-Backend-Path` | All APIs | The logical backend selected, without a real hostname |
| `X-Demo-Safety` | AI Assistant API | The content safety verdict |
| `X-Demo-Tokens-Consumed`, `X-Demo-Remaining-Tokens` | AI Assistant API | Token budget accounting |
| `X-Demo-Grounding-Filter-Applied`, `X-Demo-Grounding-Coverage` | AI Assistant API | Grounding provenance |
| `X-Demo-Human-Review-Required` | AI Assistant API | Always true |
| `X-Demo-Denial-Reason` | AI Assistant API | `product_entitlement_denied`, `classification_denied`, or `partner_scope_denied` |
| `X-Api-Version`, `X-Api-Revision` | All APIs | Which contract and revision answered |

## Global timing gates

| Gate | Clock | Action if you are behind |
|---|---|---|
| Opening complete | 3:00 | Drop the agenda detail, keep the synthetic data statement |
| Demo 1 complete | 12:00 | Use the Demo 1 cut path, do not borrow from Demo 2 |
| Demo 2 complete | 22:00 | Use the Demo 2 cut path, protect the managed identity step |
| Demo 3 complete | 33:00 | Use the Demo 3 cut path, protect the role comparison |
| Demo 4 complete | 42:00 | Use the Demo 4 cut path, protect the citations point |
| Closing complete | 45:00 | Cut the prepared answers, keep the boundaries statement |

Borrowing time forward is the most common way this session fails. If a block runs long, cut inside that
block rather than taking minutes from the next one.

## Global recovery

- If any live call fails twice, stop retrying. Switch to the offline fallback and keep the narrative going.
- Start the fallback with `.\scripts\Start-Fallback.ps1` and stop it with
  `.\scripts\Start-Fallback.ps1 -Stop` after the session. `-Status` reports whether it is running.
- If a token expires, reacquire it with `.\scripts\Get-DemoToken.ps1` and use the pause to explain why
  short credential lifetime is a feature.
- If the portal or a blade will not load, present the same point from the policy file or the
  architecture diagram.
- Never troubleshoot Azure configuration live in front of the audience. Note it, move on, follow up afterward.

See [troubleshooting.md](troubleshooting.md) for the full symptom and recovery reference,
[rehearsal-checklist.md](rehearsal-checklist.md) for the run-through and teardown handoff, and
[governance-talking-points.md](governance-talking-points.md) for the governance and responsible AI
discussion that usually follows the closing.
