# Slide Outline

Slide sequence for the 45-minute session. Titles are final. Bullets are speaker-facing and
should be tightened to five words or fewer per line when built into slides.

> All content uses fictional products, documents, and people. This is a public, vendor-neutral
> sample. Do not add any organization mark, seal, or logo that implies endorsement. Use a
> neutral template.

## Slide map

| Slide | Title | Clock | Segment |
|---|---|---|---|
| 1 | Governed API and AI Access on Azure | 0:00 | Opening |
| 2 | Scope, Data, and Boundaries | 0:30 | Opening |
| 3 | The Problem Is Not Moving Data | 1:15 | Opening |
| 4 | What You Will See in 45 Minutes | 2:15 | Opening |
| 5 | Demo 1: A Governed Front Door | 3:00 | Demo 1 |
| 6 | From Contract to Governed Product | Reference | Demo 1 |
| 7 | Demo 2: Identity Decides the Outcome | 12:00 | Demo 2 |
| 8 | Credential Termination and Re-Establishment | Reference | Demo 2 |
| 9 | Demo 3: Authorization Before Retrieval | 22:00 | Demo 3 |
| 10 | Claim-Derived Search Authorization | Reference | Demo 3 |
| 11 | Demo 4: Grounded AI With Guardrails | 33:00 | Demo 4 |
| 12 | AI Gateway Controls | Reference | Demo 4 |
| 13 | What the Assistant Will Not Do | Reference | Demo 4 |
| 14 | The Pattern End to End | 42:00 | Closing |
| 15 | Governance Posture and Honest Limits | 43:00 | Closing |
| 16 | Recommended Next Step | 44:00 | Closing |
| 17 | Questions | 45:00 | Closing |
| A1 to A5 | Appendix | On demand | Q&A support |

Slides marked "Reference" are held in reserve. Show them only if the room asks for the concept
rather than the live screen, or if a live call fails.

---

## 1. Governed API and AI Access on Azure

- Azure API Management demonstration
- Public sample, synthetic data only
- Presenter name, role, and date
- Session length and format

## 2. Scope, Data, and Boundaries

- Every product, document, and person is invented
- Public MIT-licensed sample, no endorsement implied
- Pattern demonstration, not a certification
- AI drafts and cites, people decide
- Not deployed or validated in your subscription

## 3. The Problem Is Not Moving Data

- Many systems, many partners, many requests
- Access decisions live in scattered places
- Proving who saw what is manual and slow
- Every new integration repeats the same work
- One governed front door changes the economics

## 4. What You Will See in 45 Minutes

- Governed API front door in minutes
- Security controls that decide by identity
- Document search filtered by validated claims
- Grounded AI with citations and guardrails
- Telemetry and audit for every decision

## 5. Demo 1: A Governed Front Door

- Import an existing OpenAPI contract
- Package access as products and subscriptions
- Publish to a partner-facing developer portal
- Version and revise without a maintenance window
- See traffic, latency, and failures immediately

## 6. From Contract to Governed Product

- Public contract separated from internal service
- Policy is declarative, versioned, and reviewable
- Backends change without breaking consumers
- Discovery and access requests become records
- No backend code change required

## 7. Demo 2: Identity Decides the Outcome

- No token means no entry
- Entitlement is checked separately from identity
- Network context added for external partners
- Malformed requests stop at the edge
- Every allow and deny is recorded

## 8. Credential Termination and Re-Establishment

- Caller credential stops at the gateway
- Gateway uses its own managed identity
- Backends trust the gateway, not the caller
- No keys in clients, policies, or source control
- Revocation is one role assignment

### Denial codes, in order

- Confidential item, insufficient_role
- Above caller level, classification_denied
- Product not partner shared, partner_scope_denied
- Role excluded from product or API, insufficient_role

## 9. Demo 3: Authorization Before Retrieval

- Same query, different role, different results
- Search service is never exposed directly
- Filters built from validated claims only
- Cache keyed by the validated role
- Responses shaped to the minimum fields

## 10. Claim-Derived Search Authorization

- Client sends a question, not an entitlement
- Reserved search properties refused, not_accepted_from_caller
- ProductAdmin, ProductEditor, Partner.Read, ReadOnly differ
- Public, Internal, Restricted, Confidential drive the filter
- Unauthorized document lookup returns 404, not 403

## 11. Demo 4: Grounded AI With Guardrails

- Model endpoint is never exposed directly
- Retrieval is authorized before generation
- Answers carry citations to sample sources
- Unsafe and injected prompts are refused
- Partner identity is refused even with an internal key

## 12. AI Gateway Controls

- Token limits per subscription
- Content safety and prompt shield screening
- Token metrics by product and operation
- Decisions logged, prompt text not logged
- Caching where reuse is safe

## 13. What the Assistant Will Not Do

- No purchase or order approvals
- No contractual commitments
- No pricing decisions or negotiation
- No business decision without review
- Human review flagged on every output

## 14. The Pattern End to End

- One front door for APIs and AI
- Identity decides, policy enforces
- Authorization precedes retrieval
- Retrieval precedes generation
- Every decision leaves a record

## 15. Governance Posture and Honest Limits

- Alignment considerations, not certification claims
- Synthetic sample data keeps this out of scope
- Retention, residency, and records need decisions
- Prompt logging deliberately off by default
- Production adoption requires formal reviews

## 16. Recommended Next Step

- One scoped scenario, still synthetic
- Security, records, and privacy in one room
- Technical review of policies and identity model
- Decide on network profile and residency
- Define success criteria before any pilot

## 17. Questions

- What would you need to see next
- Which control raises the most concern
- Which scenario is worth scoping first
- Who else needs to be in the review

---

## Appendix slides

### A1. Balanced Reference Architecture

- Clients, Microsoft Entra ID, API Management, backends
- Managed identity to Search, model, and safety
- Application Insights and Log Analytics
- Public endpoints with identity and RBAC
- Diagram sourced from the architecture document

### A2. Optional Secure-Network Profile

- Public network access disabled on services
- Private endpoints and private DNS zones
- Gateway integrated with a virtual network
- Same policies, same identity model
- Network isolation is one control, not compliance

### A3. Monitoring and Audit Views

- Traffic, latency, and failure rate by operation
- Authentication and authorization denials
- Throttling and quota enforcement
- Token consumption by product
- Correlation id traces a single request

### A4. Cost and Capacity Levers

- Product-level rate limits and quotas
- Token limits per subscription
- Response caching where safe
- Right-sized gateway and search tiers
- Consumption attributed to owners

### A5. What Production Would Still Require

- High availability and disaster recovery design
- Immutable audit export and retention schedule
- Security monitoring and detection engineering
- Formal model evaluation and red teaming
- Accessibility, privacy, and records review

---

## Related material

| Topic | Location |
|---|---|
| Step-by-step session script | [presenter-guide.md](presenter-guide.md) |
| Governance and responsible AI discussion | [governance-talking-points.md](governance-talking-points.md) |
| Diagrams used by the appendix slides | [../architecture/architecture.md](../architecture/architecture.md) |
| Telemetry views used by slide A3 | [../monitoring/README.md](../monitoring/README.md) |
