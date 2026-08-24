# Troubleshooting

Symptom-driven recovery reference for the Azure API Management demonstration. Use it during
preparation to fix root causes, and during delivery to recover in seconds without losing the room.

> All data in this environment is synthetic sample content. Never troubleshoot by exposing
> credentials, tokens, subscription keys, or `.demo-state` contents on a shared screen.

## Live delivery rules

1. Two failures on the same call means switch to the offline fallback. Do not attempt a third.
2. Never open a configuration blade to change settings while presenting. Note the issue and continue.
3. Keep narrating while something loads. Silence is what the room remembers, not latency.
4. If a recovery would take more than fifteen seconds, take the verbal path instead and move on.
5. Protect the timing gate for the current block. Cut inside the block rather than borrowing from the next one.

## Fast triage

| What you see | Go to |
|---|---|
| 401 or a sign-in prompt | Section 1, identity and tokens |
| 403 on a call that worked earlier | Section 2, authorization, products, and IP |
| 429 | Section 3, rate limits, quotas, and token limits |
| 404, 500, or a backend error | Section 4, gateway and backend |
| Empty or identical search results | Section 5, Azure AI Search |
| Missing citations, refusals, or slow completions | Section 6, AI gateway and Microsoft Foundry |
| Empty charts or missing records | Section 7, telemetry and workbook |
| Portal missing APIs or products | Section 8, developer portal |
| Nothing is working | Section 9, fallback switching |

---

## 1. Identity and tokens

| Symptom | Likely cause | Live recovery | Root-cause fix |
|---|---|---|---|
| Call returns 401 `invalid_token` with a valid-looking request | Access token expired | Follow the token refresh procedure below, resend, and explain that short token lifetime is the control working | Acquire tokens at T minus 60 minutes, not the night before |
| Token acquisition prompts for consent | Admin consent was not granted for the app registration | Do not attempt consent live. Use a pre-acquired token and continue | Grant admin consent during Phase 1 of the rehearsal checklist |
| Device code flow times out | The code was not entered within the allowed window | Rerun the token command and complete it promptly, or use the token already stored for the role | Stage tokens for every role before the session |
| Token has no role claim | App role not assigned to the demo identity | Switch to the role that works and describe the second role verbally | Assign app roles to every demo identity and verify claims during rehearsal |
| The intended 401 `missing_token` demonstration returns 200 | A cached authorization header is still attached | Use the request that has no authorization header at all | Keep a dedicated no-token request in the collection |
| Two role tokens behave identically | The second token is stale or was issued for the same identity | Reacquire the second token, or narrate the expected difference | Verify both tokens carry different role claims during warm-up |

Guardrail: never display raw token values. Show decoded claim names and values only, and only
when the audience needs them.

## 2. Authorization, products, and IP filtering

| Symptom | Likely cause | Live recovery | Root-cause fix |
|---|---|---|---|
| 403 `insufficient_role` on an internal call that worked in rehearsal | Role claim missing or product entitlement changed | Switch to the operation and product confirmed during warm-up | Recheck product association and role assignment in Phase 4 |
| 403 on a partner operation only | Presenter public IP is not in the allow list, or the address changed | Move to the internal operation and cover the partner control verbally | Confirm the public IP at T minus 60 minutes and again at T minus 5 |
| The partner operation succeeds from an unapproved address | `demo-ip-allowlist-enabled` is still `false`, which is the shipped default | Describe the control from the `ip-filter` statement in code view rather than enabling it live | Set the named value to `true` with a real range during Phase 2 |
| Allow list update does not take effect immediately | Policy propagation delay | Do not wait on screen. Describe the control and continue | Update the allow list at least thirty minutes before the session |
| Missing subscription key returns 200 | The product does not require a subscription, or the wrong API was called | Use the request configured against the subscription-required product | Verify subscription requirements on `apim-demo-internal` and `apim-demo-partner` during rehearsal |
| The partner AI denial returns 200 instead of 403 | The token carries an internal role, or the wrong request was sent | Show the decoded role claim, reacquire the `Partner.Read` token, and describe the two independent controls | Verify the `Partner.Read` plus `apim-demo-internal` key path during Phase 4 |
| An out-of-contract request body is accepted | Schema validation applied to a different operation | Point at the `validate-content` statement in code view and describe the enforcement | Confirm which operation carries validation before the session |
| A 403 returns a different code than you expected | The gateway returns the first match in a fixed order: `Confidential` item gives `insufficient_role`, above-level gives `classification_denied`, non-shared partner product gives `partner_scope_denied`, role excluded from the product or API gives `insufficient_role` | Read the code out loud against that order and name which control fired. Do not relabel it | Rehearse one example per code so the order is familiar |
| `getDocumentById` returns 404 for a document you expected to be denied | Working as designed. The identifier is folded into the claim-derived filter, so an unauthorized record never reaches the gateway | Say that a 403 would confirm the identifier exists, so the API answers 404 instead | Cover the non-disclosure choice during rehearsal so it is not a surprise |

Presenter note: a 403 is a demonstration asset. If one appears unexpectedly, name it as the
control working, then pivot to a known-good call rather than debugging.

## 3. Rate limits, quotas, and token limits

| Symptom | Likely cause | Live recovery | Root-cause fix |
|---|---|---|---|
| Unexpected 429 `rate_limit_exceeded` early in a block | Warm-up calls consumed the demonstration budget | Use it. Show the throttling view in the workbook and make the cost-control point early | Size limits for the session, and warm up against a separate subscription where possible |
| The `token_limit_exceeded` example does not throttle | Budget is larger than the example consumes, or the counter reset | Describe the `llm-token-limit` policy in code view rather than retrying | Tune the budget during rehearsal so the example reliably trips |
| Backend returns 429 from the model endpoint | Deployment capacity saturated or shared with another workload | Say capacity planning is a first-class input, show token metrics, and use the fallback response | Reserve capacity for the session, or schedule around competing workloads |
| Throttling appears for every caller | Limit is scoped more broadly than intended | Move to a different product or subscription | Scope rate limits by subscription key, not globally, for demonstrations |

## 4. Gateway and backend

| Symptom | Likely cause | Live recovery | Root-cause fix |
|---|---|---|---|
| 404 `not_found` on an operation that exists | Path or version mismatch between the request and the imported contract | Send the operation confirmed during warm-up | Re-run the deployed smoke tests after any contract change |
| 500 from the backend | Backend service unavailable, or a policy expression failed | Switch to the fallback and continue the narrative | Review policy expressions and backend health during Phase 2 |
| First call is slow, later calls are fast | Cold connection after idle time | Send the request twice and make the caching point early | Warm up every operation before the session |
| Policy editor will not save | Concurrent edit or a syntax error | Do not edit policy live. Close the editor and continue | Make all policy changes before the session and verify with smoke tests |
| Revision or version content looks wrong | Presenting a non-current revision | State clearly which revision is current, and read `X-Api-Revision` from the response | Confirm the current revision marker during Phase 2 |

## 5. Azure AI Search

| Symptom | Likely cause | Live recovery | Root-cause fix |
|---|---|---|---|
| Empty results for every role | Index seeding incomplete, or the index name drifted from `demo-product-documents` | Switch to fallback fixtures and keep the authorization narrative | Verify the document count after seeding in Phase 2 |
| Backend returns 403 to the gateway | Managed identity role assignment missing or not yet effective | State that backend authorization is doing its job, then use fallback | Assign the least-privilege read role and verify before the session |
| Both roles return identical results | Stale token, or both tokens carry the same claim | Reacquire the second token, or narrate the expected difference | Verify the role comparison during warm-up with both tokens |
| `X-Demo-Cache` never reports `HIT` | Cache duration expired, or the vary-by key differs | Send the pair back to back once. If it still misses, explain the cache key design | Prime and verify caching behavior during Phase 4 |
| The workbook cache tile stays empty | `listProducts` and `searchDocuments` use the value cache, which does not populate the gateway `Cache` column | Point at the `X-Demo-Cache` header, and use `getDocumentById` for the telemetry view | Call `getDocumentById` twice during warm-up so the tile has response-cache rows |
| The caller-supplied filter attempt returns 200 | The request went to an operation without schema validation | Point at the contract and the policy that refuses reserved search properties with `validation_failed` and `not_accepted_from_caller` | Confirm which operation enforces strict validation |
| Results include fields you did not intend to show | Response shaping not applied on that operation | Move to the shaped operation | Apply and verify field projection on every demonstrated operation |

## 6. AI gateway and Microsoft Foundry

| Symptom | Likely cause | Live recovery | Root-cause fix |
|---|---|---|---|
| Answer arrives without citations | Retrieval returned nothing for the question as phrased | Use the rehearsed question known to retrieve, and state that an uncited answer is unusable by design | Lock the demonstration questions during rehearsal and do not improvise live |
| Completion takes longer than thirty seconds | Cold start, long completion, or capacity contention | Keep narrating the architecture, then switch to the fallback response | Warm the deployment before the session and cap response length |
| Prompt-injection example is answered normally | Safety policy applied to a different operation | Show the `llm-content-safety` statement in code view and describe the control | Verify both safety examples during Phase 4 |
| Unsafe-content example is not blocked | Threshold configured above the example severity | Describe the configured thresholds rather than escalating the example live | Tune thresholds so the rehearsed example reliably blocks |
| Response contains material the role should not see | Grounding filter not applied on that operation | Stop the demonstration of that operation immediately, switch to the correct operation, and record the finding | Verify claim-derived grounding on every AI operation before the session |
| Token metrics view is empty | Metric dimensions not enabled, or ingestion delay | Show the AI gateway token accounting table instead | Enable dimensions and verify metrics during Phase 2 |

If a response ever appears to include material outside the caller scope, treat it as a stop
condition for that operation. Do not repeat the call in front of the audience, and record it for
investigation.

## 7. Telemetry and workbook

| Symptom | Likely cause | Live recovery | Root-cause fix |
|---|---|---|---|
| Workbook tiles are empty | Ingestion delay between the call and the workspace | Show records from the warm-up calls and state the normal delay | Send warm-up calls well before the session |
| Workbook prompts for a workspace | Workspace parameter not bound in this browser session | Select the workspace from the parameter picker | Bind and save the workbook in the demo resource group during Phase 2 |
| Correlation lookup returns nothing | Correlation id pasted from the wrong call, or outside the time range | Widen the time range once, then move on | Copy the correlation id directly from the `X-Correlation-Id` response header |
| Denials do not appear | Diagnostic settings missing, or ingestion delay | Use the warm-up denials instead of retrying repeatedly | Confirm diagnostic settings in Phase 2 |
| Query returns a column error | Table schema differs in the target environment | Switch to another query block rather than editing live | Validate every query block against the target workspace during Phase 2 |
| Audit continuity check reports a gap | Telemetry pipeline interruption | Note it honestly as a detection working, and follow up afterward | Investigate the gap before the next delivery |

Never enable payload or message content logging to troubleshoot a live session. That decision has
retention, access, and records consequences and belongs in a governance review.

## 8. Developer portal

| Symptom | Likely cause | Live recovery | Root-cause fix |
|---|---|---|---|
| Portal shows no APIs or an empty product | Portal was never published after the last change | Say that publication is a separate step, then show the same content in the APIs and Products blades | Publish the portal in Phase 2 and re-verify after any change |
| Portal shows stale content | Cached portal content in the browser | Do not clear caches live. Use the management blades instead | Publish and verify in a clean browser profile during rehearsal |
| Sign-in on the portal fails | Identity configuration differs from the API path | Demonstrate discovery only, and explain the subscription request flow verbally | Verify portal identity configuration before the session |
| Try-it call fails from the portal | Missing subscription or a different origin path | Run the same call from `client\apim-demo.http` instead | Confirm the try-it experience during rehearsal |

## 9. Fallback switching

Use the fallback when live calls fail twice, when the network is unreliable, or when a backend
dependency is degraded.

Start it:

```powershell
.\scripts\Start-Fallback.ps1
```

Verify it:

```powershell
.\scripts\Start-Fallback.ps1 -Status
.\scripts\Test-Demo.ps1 -Mode Fallback
```

Stop it after the session:

```powershell
.\scripts\Start-Fallback.ps1 -Stop
```

Switching guidance:

- Announce the switch in one sentence and keep moving. Suggested line: "I am going to run the rest
  of this against local fixtures so we keep our time. The behavior and the controls are the same,
  the data is the same synthetic set."
- The fallback preserves the demonstration narrative. It does not prove live Azure behavior, and
  you should not present fallback output as proof that a deployed environment is working.
- Switch once. Do not toggle between live and fallback during a block.
- If you started the fallback, stopping it is part of the post-session checklist, not optional cleanup.

## 10. Recovery procedures

### Token refresh

1. Move to the terminal tab.
2. If one operator identity is used for all personas, run
   `.\scripts\Initialize-Entra.ps1 -AssignRoleToSignedInUser -SignedInUserRole "<role>"`.
3. Run `.\scripts\Get-DemoToken.ps1 -Role "<role>"` for the role you need, for example
   `ProductAdmin` or `Partner.Read`.
4. Resend the failed request.
5. If it fails again, switch to the fallback and continue.

Use the pause productively: short-lived credentials are a security feature, and saying so turns a
delay into a point.

### Presenter IP update

1. Confirm the current public IP from a source you already have open.
2. Update `demo-partner-ip-allow-from` and `demo-partner-ip-allow-to` so the range covers it, and
   confirm `demo-ip-allowlist-enabled` is `true`.
3. Allow time for the change to take effect. Do not wait on screen.
4. If the session is already running, present the internal operation and cover the partner control
   verbally.

### Recovering the room after a visible failure

1. Name what happened in one plain sentence. Do not narrate a debugging session.
2. State what the control was supposed to show.
3. Move to the fallback or the architecture diagram and make the same point.
4. Offer to follow up with the specific detail after the session.
5. Do not apologize more than once.

### Stop conditions

Stop the affected demonstration immediately, without retrying in front of the audience, if any of
the following occurs:

- A response appears to contain material outside the caller authorized scope
- Any credential, token, or key becomes visible on a shared screen
- Any content appears that is not part of the synthetic sample data set
- A control that the session claims is enforced is demonstrably not enforced

In each situation, move to the next block, record the finding, and follow up privately.

## 11. Post-session teardown handoff

- [ ] Fallback stopped if it was started
- [ ] Presenter IP entry removed from the allow list
- [ ] `.demo-state` cleared of tokens and cached credentials
- [ ] Demo subscription keys rotated or the subscriptions removed
- [ ] Decision recorded on whether the environment stays up, with a named owner and an expiry date
- [ ] Teardown executed with `.\scripts\Remove-Demo.ps1 -ConfirmPhrase 'DELETE APIM DEMO'` if the environment is not retained
- [ ] Microsoft Entra app registrations removed or documented as retained
- [ ] Cost reviewed after teardown to confirm no orphaned resources remain
- [ ] Findings and parked questions delivered with owners and dates

Teardown rules: confirm recorded resource identifiers before removing anything, never target a
shared resource group, and never copy `.demo-state` contents into notes, slides, follow-up email,
or source control.

## Related material

| Topic | Location |
|---|---|
| Step-by-step session script and cut paths | [presenter-guide.md](presenter-guide.md) |
| Preparation phases and teardown handoff | [rehearsal-checklist.md](rehearsal-checklist.md) |
| Telemetry queries behind the workbook tiles | [../monitoring/queries.kql](../monitoring/queries.kql) |
| Offline fallback behavior and fixtures | [../fallback/README.md](../fallback/README.md) |
