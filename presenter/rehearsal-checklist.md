# Rehearsal Checklist

Run this checklist for every delivery. The demonstration is timed to the minute, so preparation
is the difference between a 45-minute session and a 60-minute apology.

> The environment uses synthetic sample data only. Confirm before every session that no real
> record, credential, or internal system is reachable from any surface you will show.

## How to use

- Work top to bottom. Each phase assumes the previous one passed.
- If an item fails, fix it in that phase. Do not carry a failure forward and plan to work
  around it live.
- Record the result of the full dress rehearsal. A session that has not been rehearsed end to
  end with a timer is not ready.

---

## Phase 1: T minus 7 days, environment readiness

- [ ] Target subscription confirmed, with rights to create resources and role assignments
- [ ] Region confirmed to support API Management Standard v2, Azure AI Search, Microsoft Foundry model capacity, and Azure AI Content Safety
- [ ] Separate Microsoft Entra API and public-client registrations created, the `ProductAdmin`, `ProductEditor`, `Partner.Read`, and `ReadOnly` app roles defined on the API, and consent granted
- [ ] Model deployment name, version, and capacity confirmed against what is actually available in the subscription
- [ ] Resource naming prefix and publisher email agreed with whoever owns the subscription
- [ ] Cost expectation reviewed and an owner identified for teardown
- [ ] Calendar hold placed for the dress rehearsal, not just for the delivery

## Phase 2: T minus 48 hours, deployment and seeding

- [ ] `.\scripts\Invoke-Preflight.ps1` run and every blocking finding resolved
- [ ] Balanced profile deployed with `.\scripts\Deploy-Demo.ps1` and the resource group inventory reviewed
- [ ] `.\scripts\Seed-Search.ps1` completed and the `demo-product-documents` index reports sixteen documents
- [ ] Managed identity role assignments confirmed on Azure AI Search, the model endpoint, and content safety
- [ ] Deployed smoke tests run with `.\scripts\Test-Demo.ps1 -Mode Live` and all checks passing
- [ ] Developer portal published, and `apim-demo-internal` and `apim-demo-partner` are visible to a demo identity under their display names Internal Catalog Staff and External Reseller Partner
- [ ] Version set present with revision 1 current and revision 2 present as a draft, so Demo 1 step 7 has something to show
- [ ] Diagnostic settings confirmed to send gateway logs and AI gateway logs to the Log Analytics workspace
- [ ] Payload and message content logging confirmed to be disabled
- [ ] Monitoring workbook loaded, workspace parameter bound, and tiles returning data

## Phase 3: T minus 24 hours, full dress rehearsal

- [ ] Timer visible and started at zero
- [ ] Opening delivered in three minutes or less
- [ ] Demo 1 completed by minute 12 without borrowing time
- [ ] Demo 2 completed by minute 22, with the managed identity step delivered
- [ ] Demo 3 completed by minute 33, with the role comparison delivered
- [ ] Demo 4 completed by minute 42, with citations, the partner denial, and token metrics delivered
- [ ] Closing delivered by minute 45
- [ ] Each shortened cut path practiced at least once, out loud
- [ ] Offline fallback started, exercised on at least one call per demo block, and stopped
- [ ] Every troubleshooting row in the presenter guide read and understood
- [ ] Prepared answers reviewed, including the governance framing statement
- [ ] Any content implying certification, endorsement, or live Azure validation removed from slides and speech

Record the rehearsal result:

| Item | Result |
|---|---|
| Dress rehearsal date | |
| Total elapsed time | |
| Blocks that ran long | |
| Cut paths practiced | |
| Open issues to resolve | |

## Phase 4: T minus 60 minutes, live readiness

- [ ] Signed in to Azure with the operator account, correct subscription selected
- [ ] Each role assigned singly with `.\scripts\Initialize-Entra.ps1 -AssignRoleToSignedInUser -SignedInUserRole "<role>"`, followed by `.\scripts\Get-DemoToken.ps1 -Role "<role>"`
- [ ] `apim-demo-internal-sub` and `apim-demo-partner-sub` keys loaded separately; partner calls use only the partner key
- [ ] Token expiry noted, with a plan to refresh if the session starts late
- [ ] Presenter public IP address confirmed, `demo-partner-ip-allow-from` and `demo-partner-ip-allow-to` set to a range that includes it, and `demo-ip-allowlist-enabled` set to `true`
- [ ] Warm-up calls sent on every operation in the run of show, using both role tokens and both product keys
- [ ] Warm-up calls confirmed visible in the monitoring workbook
- [ ] Cache primed for `searchDocuments`, then allowed to expire so the demo can show a miss first
- [ ] `getDocumentById` called twice so the workbook response-cache tiles have rows
- [ ] Prompt-injection and unsafe-content examples confirmed to produce the expected refusals
- [ ] `Partner.Read` plus the `apim-demo-internal-sub` key confirmed to return 403 with `product_entitlement_denied`
- [ ] One example rehearsed per 403 code so the evaluation order is familiar: `Confidential` item gives `insufficient_role`, above-level gives `classification_denied`, non-shared partner product gives `partner_scope_denied`, excluded role gives `insufficient_role`
- [ ] `getDocumentById` confirmed to return 404 `not_found` for a document the role may not read, not a 403
- [ ] Token limit example confirmed to produce `token_limit_exceeded`
- [ ] Offline fallback started once to prove it works, then stopped

## Phase 5: T minus 15 minutes, presentation surfaces

- [ ] Tab order arranged exactly as listed below, everything else closed
- [ ] Browser zoom and terminal font size set for the back of the room
- [ ] Notifications, chat, calendar alerts, and update prompts silenced
- [ ] Screen sharing tested on the actual display or conferencing platform
- [ ] Second display or printed timing gates within the presenter line of sight
- [ ] No credential, token value, subscription key, or `.demo-state` content visible on any surface
- [ ] Slides open on slide 1 and advanced once to confirm the deck responds

### Required tab order

| Position | Surface |
|---|---|
| 1 | Slides |
| 2 | API Management overview blade |
| 3 | Developer portal |
| 4 | Editor with `client\apim-demo.http` |
| 5 | Terminal in the repository root |
| 6 | Monitoring workbook |
| 7 | Architecture diagram |

## Phase 6: T minus 5 minutes, final gate

- [ ] One warm-up call sent on `listProducts` and confirmed successful
- [ ] Token expiry re-checked; any refresh repeats the single-role assignment before token acquisition
- [ ] Timer reset to zero
- [ ] Fallback command staged in the terminal, not yet executed
- [ ] Water, timer, and notes in place
- [ ] Opening line rehearsed once, silently

If the final warm-up call fails, start the offline fallback before the session begins rather than
discovering the failure during Demo 1.

---

## In-session timing gates

Keep these visible. Cut inside the block that is running long. Do not borrow minutes from the
next block.

| Gate | Clock | If behind |
|---|---|---|
| Opening complete | 3:00 | Drop the agenda detail, keep the synthetic data statement |
| Demo 1 complete | 12:00 | Use the Demo 1 cut path |
| Demo 2 complete | 22:00 | Use the Demo 2 cut path, protect the managed identity step |
| Demo 3 complete | 33:00 | Use the Demo 3 cut path, protect the role comparison |
| Demo 4 complete | 42:00 | Use the Demo 4 cut path, protect the citations point |
| Closing complete | 45:00 | Cut prepared answers, keep the boundaries statement |

## In-session discipline

- Two failures on the same call means switch to fallback. Do not attempt a third.
- Never open a configuration blade to fix something live. Note it and continue.
- Never read a token, key, or connection value aloud or on screen.
- If the room pulls toward a deep technical thread, park it and offer the technical review.
- Restate the synthetic data boundary any time a question implies real records.

---

## Post-session, immediate

- [ ] Offline fallback stopped with `.\scripts\Start-Fallback.ps1 -Stop` if it was started
- [ ] Screen sharing ended and presentation surfaces closed
- [ ] Questions parked during the session written down while they are still fresh
- [ ] Any statement that needs correction identified, with an owner and a date for the follow-up
- [ ] Rehearsal and delivery notes captured for the next presenter

## Post-session, teardown handoff

Teardown is a named responsibility, not an assumption. Complete this handoff on the day of the
session.

| Item | Owner | Due | Status |
|---|---|---|---|
| Presenter IP entry removed from the allow list | | Same day | |
| Tokens and cached credentials cleared from `.demo-state` | | Same day | |
| Demo subscription keys rotated or the subscriptions removed | | Same day | |
| Decision recorded on whether the environment stays up for follow-up sessions | | Same day | |
| If retained, an owner and an expiry date assigned to the resource group | | Same day | |
| If not retained, teardown executed with `.\scripts\Remove-Demo.ps1 -ConfirmPhrase 'DELETE APIM DEMO'` | | Within 2 business days | |
| Microsoft Entra app registrations removed or documented as retained | | Within 2 business days | |
| Cost reviewed after teardown to confirm no orphaned resources remain | | Within 5 business days | |
| Follow-up items delivered to the audience with owners and dates | | Within 5 business days | |

Teardown rules:

- Confirm the recorded resource identifiers before removing anything.
- Never run the teardown command against a shared resource group.
- Do not copy `.demo-state` contents into notes, slides, follow-up email, or source control.
- If the environment is retained, re-run Phase 2 before the next delivery rather than assuming it
  is still healthy.

## Related material

| Topic | Location |
|---|---|
| Step-by-step session script and cut paths | [presenter-guide.md](presenter-guide.md) |
| Symptom-driven recovery reference | [troubleshooting.md](troubleshooting.md) |
| Governance and responsible AI discussion | [governance-talking-points.md](governance-talking-points.md) |
| Telemetry setup expectations for Phase 2 | [../monitoring/README.md](../monitoring/README.md) |
