# Governance Talking Points

Discussion material for the governance, risk, security, and responsible AI questions that
come up during or after the 45-minute Azure API Management demonstration. This is a public,
vendor-neutral sample package. Nothing here is tailored to a specific organization or
industry.

> This document is not legal advice and is not an assessment. It does not assert that any
> product, configuration, or pattern is certified, authorized, or approved under any
> framework. It describes design intent and names the decisions that remain with the
> organization adopting the pattern. All data used in the demonstration is synthetic.

## How to use this document

- Read the framing statement before the session. It answers most governance questions in the room.
- Answer with what the design does, then name what the adopting team still has to decide.
  Do not close that gap with a claim.
- If a question needs a definitive answer about obligations, record it and follow up.
- Prefer "aligns to", "supports", and "is designed for review" over "compliant", "certified",
  "approved", and "meets the requirement".

## Framing statement

> "This environment runs on synthetic sample data, so it is not a system of record and it is
> not in scope for any assessment. What it demonstrates is a control pattern: identity
> decides access, authorization is applied before retrieval, retrieval is applied before
> generation, and every decision is recorded. Whether that pattern satisfies your
> obligations is a determination your own reviewers make."

## 1. Zero Trust

The four Zero Trust talking points map directly to something visible on screen, which is why
this topic leads the list.

| Principle | What the demonstration shows | What the adopting team still owns |
|---|---|---|
| Verify explicitly | Every request presents a Microsoft Entra token and an API Management subscription key. The gateway checks signature, issuer, audience, expiry, and the app role claim, and checks product entitlement separately. | Authenticator strength, conditional access, token lifetime standards, and account lifecycle. |
| Use least privilege | Callers hold product-scoped entitlements. The gateway managed identity holds read and use roles only. | Role definitions, approval workflow, separation of duties, and recertification cadence. |
| Assume breach | Caller credentials stop at the gateway, backend tokens are short lived, and every allow and deny is recorded with a correlation identifier. | Detection engineering, response runbooks, and exercise schedule. |
| Remove standing access | There is no shared key or connection string to rotate. The optional secure-network profile also removes public reachability. | Network architecture approval and the decision on which profile to adopt. |

Say it plainly: network position grants nothing in this design. A request from inside the
network and a request from a partner are evaluated by the same policy pipeline.

## 2. Data classification

- The sample data carries four generic classifications: `Public`, `Internal`, `Restricted`,
  and `Confidential`, mapped to access levels 1 through 4.
- Classification is a property of the record, not of the caller. The four demonstration roles,
  `ProductAdmin`, `ProductEditor`, `Partner.Read`, and `ReadOnly`, each carry a maximum access
  level, and access requires both that the role reaches the record level and that the record
  lists the role.
- The point to make is structural, not semantic. Whatever labels an organization already uses,
  the pattern needs them expressed as a value the gateway can evaluate and a claim the identity
  provider can issue.
- Records with no classification are the hard part in a real adoption. Decide the default
  before the first integration, because a permissive default is very difficult to reverse later.
- Classification drives the search filter, the grounding scope, and the denial reason code, so
  one labeling decision shows up in three places a reviewer will look.

## 3. Least privilege

- The gateway holds a system-assigned managed identity with narrowly scoped roles: read access
  to the search index and use access to the model endpoint. It holds no administrative rights
  on either service.
- Seeding the sample index uses the operator identity with a data contributor role rather than
  an administrative key, so no long-lived administrative credential exists in the package.
- Callers receive entitlements through API Management products and app roles. A caller cannot
  request a broader scope through request content, because the authorization filter is derived
  from validated claims.
- Backend services do not trust caller credentials at all, so a compromised client credential
  does not translate into backend access.
- Revocation is one role assignment, not a credential redistribution exercise. That is the
  operational argument that usually lands hardest.

## 4. Auditability

- Every request carries a correlation identifier that is returned to the caller in the
  `X-Correlation-Id` response header and recorded in telemetry, so a specific request can be
  reconstructed later.
- Allow and deny decisions, the reason for a denial, the entitlement used, the operation
  invoked, and the validated role are all recorded as metadata.
- The monitoring queries include a continuity check that surfaces telemetry gaps. An audit
  trail with unexplained silence becomes a finding sooner or later.
- Access to the telemetry workspace is itself a privileged access decision and should be
  governed with the same rigor as access to the data.
- Production adoption would add tamper-evident export, immutable retention, and independent
  review. This package does not implement those and should not be described as if it does.

## 5. Data minimization

- Responses are shaped at the gateway. Only the fields an operation needs leave the boundary,
  and internal identifiers and handling markers are not returned.
- Retrieval is limited by the claim-derived filter and by a maximum result count, so a broad
  question cannot pull a broad corpus.
- The model receives only the passages retrieved under the caller's authorization, never the
  whole index.
- Telemetry records metadata and decisions rather than content, which minimizes what the
  observability platform holds.
- Minimization is enforced in one place, which means it can be reviewed in one place. That is
  the operational argument, and it usually lands better than the principle.

## 6. Retention

- Distinguish three categories of retained material in any adoption discussion: telemetry and
  audit records, cached responses, and generated model output.
- Telemetry retention follows the Log Analytics workspace configuration, which the adopting
  team sets. Nothing in this package sets a retention schedule.
- Cached responses are short lived and keyed by role and scope. They are a performance
  mechanism, not a system of record, and they should never be treated as one.
- Generated summaries are work product. Whether they are retained, where, for how long, and
  under what classification is a records decision, not a technical default.
- Adjust the architecture to match the retention decision rather than letting a default
  retention window become the decision by accident.

## 7. External sharing

- Partner access is expressed as a separate API Management product, `apim-demo-partner`, shown in
  the portal as External Reseller Partner, with its own entitlements, its own rate limits, and a
  deliberately narrower API set.
- The partner product includes the Products API and the Document Search API. It excludes the
  AI Assistant API, and the assistant policy denies `Partner.Read` as a second control, so the
  boundary holds even if the wrong entitlement key is presented.
- Partner operations can require network context in addition to identity, so a valid credential
  used from an unapproved address is still refused.
- Field-level shaping means a partner receives only what the arrangement contemplates, enforced
  by the gateway rather than by a promise in a document.
- Every partner call produces the same decision record as an internal call, so sharing activity
  is reportable without a separate process.

## 8. Model and data residency

- Region selection is a deployment-time decision. The package parameterizes it rather than
  assuming it.
- Service availability, model availability, and quota vary by region, so residency constraints
  can limit which models are usable. That is better discovered during design than during a pilot.
- Keeping the model behind the gateway means residency and routing decisions are enforced in one
  place instead of in every application that wants to call a model.
- Residency of telemetry is a separate decision from residency of data. State both explicitly in
  a technical review.
- Do not assert what a specific service does in a specific region from memory. Record the
  question and confirm it against current service documentation.

## 9. Human review

- Every generated response carries `humanReviewRequired: true`, the
  `X-Demo-Human-Review-Required` response header, and a disclaimer in the payload.
- The assistant is a drafting and retrieval aid. It summarizes sample product documents the
  caller is allowed to read and cites every factual statement. It does not approve purchases,
  make contractual commitments, set or negotiate prices, or make business decisions.
- An answer without citations is treated as unusable by design, because a reviewer cannot verify
  it. The response reports grounding coverage, documents considered, and documents withheld so a
  reviewer can see the shape of what was used.
- Accountability stays with the person who acts on the output. The system is designed so that
  person can verify the output rather than trust it.
- Automation bias is a real risk wherever output looks authoritative. Citation-first design is a
  mitigation, not a cure, and training and process controls belong in the plan.

## 10. Prompt logging risk

- Prompt text and model completion text are not logged by this package. Telemetry holds
  decisions, counts, timings, and role metadata.
- The reason generalizes well: request text often reveals intent, strategy, and unreleased
  material, and an observability platform is rarely governed as tightly as the source system.
- Enabling content-level logging creates a new record with its own classification, retention
  schedule, access control, discovery exposure, and privacy implications. It is a deliberate
  decision, not a troubleshooting shortcut.
- If content logging is later required for quality or safety review, scope it narrowly, retain
  it briefly, restrict access explicitly, and document the determination before enabling it.
- The monitoring assets include a guardrail block that prompts the operator to confirm payload
  capture is still disabled rather than assuming it.

## 11. Cost controls

- Rate limits and quotas are applied per API Management subscription, so one integration cannot
  consume the shared budget.
- The AI gateway adds a token limit per subscription, enforced at the gateway rather than
  discovered on an invoice. Callers see remaining budget in the `X-Demo-Remaining-Tokens`
  response header.
- Token metrics are emitted with API, operation, product, and subscription dimensions, so
  consumption can be attributed to an owner without reading a single prompt.
- Response caching on the Document Search API reduces both latency and backend cost, and the
  cache key includes the validated role so reuse never crosses an authorization boundary.
- Gateway tier, search tier, and model capacity are the three levers that dominate cost. Size
  them against measured traffic rather than a forecast, using the same telemetry shown in the
  monitoring segment.

## 12. Responsible AI

- The assistant declares its own boundaries in the API contract, so the limits are part of the
  interface rather than a note in a document.
- Content safety screening runs on the request and on the completion, including a prompt shield
  for injected instructions. Blocked requests return a specific reason code and are recorded as
  a decision.
- Grounding is enforced before generation. The model cannot see a document the caller was not
  entitled to retrieve, so there is no reliance on the model to keep something back.
- Sample content is deliberately routine catalog, documentation, quality, and supplier material.
  There is no sensitive personal content anywhere in the package.
- Formal model evaluation, red teaming, bias assessment, and accessibility review are out of
  scope for a demonstration package and belong in an adoption plan.

## 13. Alignment versus certification

- Azure services carry their own attestations, published and maintained independently of
  anything shown in this demonstration.
- A workload built on those services is not automatically covered by them. Configuration, data
  handling, personnel, and process determine the outcome.
- Nothing in this package has been assessed, certified, authorized, or approved under any
  framework, and no statement made during the session should be recorded as if it were.
- The honest claim is narrow and defensible: the pattern is designed so that the controls a
  reviewer will ask about are present, explicit, and reviewable.
- If someone in the room needs a determination, the correct next step is a scoped review with
  their own reviewers, not a stronger statement from the presenter.

## Questions to bring to a technical review

1. Which scenario would be scoped first, and what would success look like for it?
2. Which data classifications are in scope, and which are excluded at the outset?
3. What is the default classification for records that carry no label today?
4. What retention applies to telemetry, cached responses, and generated output?
5. Who approves entitlements, and how often is access recertified?
6. What residency constraints apply to data, to the model, and to telemetry?
7. Is content-level logging required for any oversight purpose, and under what controls?
8. Who performs human review, what do they record, and what is the escalation path?
9. Which network profile is required, and who approves the boundary design?
10. What audit export and immutability requirements apply?
11. What is the token and request budget, and who owns the consumption report?
12. Which reviewers must sign off before any pilot touches non-synthetic data?

## Language guidance for the presenter

| Use | Avoid |
|---|---|
| "Aligns to controls a reviewer would examine" | "Certified" or "approved" |
| "Supports your retention decision" | "Meets your retention requirement" |
| "Designed for review" | "Audit ready" |
| "Your reviewers determine scope" | "This is in scope for you" |
| "We can enforce the rules you define" | "This satisfies the rules" |
| "Synthetic sample data only" | Any statement implying real records were used |
| "This package has not been deployed or validated in Azure by us" | "We validated this live" |

## Related material

| Topic | Location |
|---|---|
| Diagrams, trust boundaries, and the retrieval design | [../architecture/architecture.md](../architecture/architecture.md) |
| Session script, cut paths, and recovery notes | [presenter-guide.md](presenter-guide.md) |
| Slide sequence mapped to the timeline | [slide-outline.md](slide-outline.md) |
| Telemetry queries and the privacy position | [../monitoring/README.md](../monitoring/README.md) |
