# Runtime subagent aggregation — technical review (2026-08-08)

> **Review status:** Code, tests, repository documentation, and current Anthropic primary documentation were inspected. The remediation below was implemented locally on 2026-08-08; this still is not a live-provider acceptance.
>
> **Scope:** Runtime subagents of monitored coding clients. It does not describe historical "subagent-driven-development" wording, which is an implementation workflow rather than a product session hierarchy.

## Implementation follow-up

The findings below preserve the pre-remediation trace for reviewability. Their
current disposition is:

| Finding | Local disposition | Remaining gate |
|---|---|---|
| SAG-001 shadow collapse | Resolved: legacy/shadow use unaggregated records; fusion alone groups. | Real UI acceptance. |
| SAG-002 cross-origin supersession | Resolved: supersession requires the same root/child origin; both 11-second directions are tested. | None locally. |
| SAG-003 lifecycle loss | Resolved fail-closed: only uniformly, unambiguously live members aggregate. | Rich member-liveness projection remains a possible later enhancement. |
| SAG-004 provider producer | Open by design. | Versioned provider contract, redacted fixture and real E2E run. |
| SAG-005 mutable parent link | Resolved in state V4 with ordered exact `ParentLinkEvidence`, sticky conflict and V3 migration. | Real ingress fixtures. |
| SAG-006 action provenance | Resolved fail-closed: derived state is labelled; acknowledge and navigation are disabled. | Exact child-target navigation would require richer provenance. |
| SAG-007 source asymmetry | Documented; no recursive scan added. | Provider-specific schema evidence. |
| SAG-008 documentation/privacy drift | Resolved in README, state model, Hook contract, privacy inventory, provider guide and limitations. | Keep synchronized during provider acceptance. |
| Topology scale | Resolved: depth 16 and 64 children/root; overflow stays separate. | Nested performance measurement on a real candidate. |

## Bottom line

AISessionMonitor has a deliberately conservative V3 mechanism for aggregating an independently identified child session into an exact parent session. That mechanism is useful, but it is not currently an end-to-end, provider-verified product capability.

1. Local sources intentionally exclude internal child transcripts and cannot produce a parent session ID.
2. Runtime bridges and the command-line emitter cannot produce one either. Only generic Hook and OTLP adapters accept an optional parent ID; no shipped provider contract or live fixture proves that they supply it.
3. The default app uses the shadow/legacy projection. It collapses child rows after V3 aggregation but reads only the root legacy status, so child-derived working, needs-input, or error state is not visible.
4. The V3 fusion path has a safety defect: a newer child witness can delete a parent warning before parent/child arbitration runs. A separate lifecycle gap can hide an active child when the root is closed or stale.

The safe current position is therefore: **never infer a child relationship from paths, CWDs, PIDs, or timing; describe aggregation as an unverified V3 capability; close the blockers before enabling it as visible behaviour.**

## Claim versus effective behaviour

| Area | Current representation | Effective behaviour | Assessment |
|---|---|---|---|
| README | Lists subagent aggregation beside the production fusion path. | The mechanism exists, but no provider-specific parent-link producer is verified and the default panel remains legacy/shadow. | Overstates user-visible coverage. |
| Local source documentation | Correctly says Claude/Kimi child logs are not read. | Those sources cannot create a child-to-parent graph. | Safe, but the consequence is not stated clearly enough. |
| V3 aggregation | Exact parent ID only; no guessed joins, cycles, or cross-provider joins. | Works with synthetic records and preserves topology rules. | Strong foundation. |
| Default panel | Aggregates records, then uses legacy projection. | A child row can disappear without its relevant state reaching the root row. | Rollout blocker. |
| CLI / fusion | Uses V3 effective sessions. | Can show aggregate state, but has supersession and lifecycle/provenance gaps. | Diagnostic path, not safe as the product default. |

## End-to-end data-flow reality

~~~text
Provider files                                  Runtime / CLI
------------------------------                  ----------------------------
Claude subagents/   ─┐                          Runtime bridge: no parent ID
Kimi agents/agent-N ├─ deliberately excluded    aism emit:      no parent ID
Codex/Grok layouts  ┘  (never inferred)

                                                    Hook / OTLP only:
                                                    optional parent ID accepted
                                                               │
                                                               ▼
                                              SessionObservation.parentSessionID
                                                               │
                                                               ▼
                    exact same-provider parent lookup → SessionAggregation
                                                               │
                 ┌─────────────────────────────────────────────┴───────────────────┐
                 ▼                                                                 ▼
       default AppModel: shadow                                       CLI / fusion mode
       legacy root status only                                       V3 ledger projection
       child state is lost                                          subject to SAG-002/003
~~~

This split explains why the V3 unit tests can look complete while the user-facing result is incomplete.

## Verified design strengths

The following choices should be retained. They implement the project's “unknown rather than guessed” invariant.

- Aggregation requires an explicit parent ID from the same provider; missing parents, cycles, and cross-provider links remain separate ([SessionAggregation](../../Sources/DomainCore/SessionAggregation.swift)).
- Child evidence is derived at read time rather than persisted as a synthetic sensor ([SensorFusion](../../Sources/DomainCore/SensorFusion.swift)).
- Child evidence is designed not to count as a second root sensor, preventing artificial consensus.
- Claude's lookup never descends into the nested subagents directory, and sidechain lines are discarded ([ClaudeCodeLocalSource](../../Sources/SessionSourceKit/ClaudeCodeLocalSource.swift), [TranscriptTail](../../Sources/SessionSourceKit/TranscriptTail.swift)).
- Kimi deliberately reads agents/main/wire.jsonl, never agents/agent-N ([KimiCodeLocalSource](../../Sources/SessionSourceKit/KimiCodeLocalSource.swift)).
- Negative tests establish that adjacent child activity must not make a parent look busy ([Claude source tests](../../Tests/SessionSourceKitTests/ClaudeCodeLocalSourceTests.swift), [Kimi source tests](../../Tests/SessionSourceKitTests/OtherSourcesTests.swift)).

## Findings and root causes

### SAG-001 — P0: default UI collapses a child without showing its state

**Affected path**

AppModel defaults to shadow ([AppModel](../../Sources/AppCore/AppModel.swift)). SessionDisplayProjection aggregates records first, then uses the legacy projector for legacy and shadow ([SessionDisplayProjection](../../Sources/UIModel/SessionDisplayProjection.swift)). That projector reads the root providerStatus only ([Projector](../../Sources/DomainCore/Projector.swift)).

**Why it does not work**

SessionAggregation copies eligible child evidence only into the V3 status ledger; it never updates the root legacy slot ([SessionAggregation](../../Sources/DomainCore/SessionAggregation.swift)). The child is flattened into the root record, while the panel still renders the root's old idle, finished, or unknown status. The CLI uses V3 effective sessions, so CLI and panel can contradict each other.

**Impact**

Once a true parent link arrives, a child that needs input or has an error can disappear as a row without its actionable state being shown. This is a correctness failure, not merely a missing indicator.

**Safe resolution**

Do not collapse child rows in legacy/shadow mode. Alternatively specify and test an equivalent legacy aggregation policy. Do not use a fusion-default change as a shortcut before SAG-002 and SAG-003 are resolved.

### SAG-002 — P0: cross-origin supersession can erase a parent or child warning

**Affected path**

FusionEngine filters all witnesses using the supersession check before grouping them by root versus child origin ([SensorFusion](../../Sources/DomainCore/SensorFusion.swift)). The supersession predicate does not require both witnesses to come from the same origin.

**Deterministic trace**

1. A root has exact needs-input(permission) evidence at t0.
2. A child has exact working evidence at t0 plus 11 seconds.
3. Aggregation assigns the child a subagent-derived sensor identity.
4. The authoritative-freshness threshold is 10 seconds, so the newer child witness removes the root witness.
5. Parent/child arbitration never sees the permission and reports working.

The inverse direction is possible too: newer root activity can erase a child warning. The existing permission-survives-busy-child test uses exactly ten seconds while the implementation uses a strict greater-than boundary; it does not cover the 11-second failure ([aggregation tests](../../Tests/DomainCoreTests/SessionAggregationTests.swift)).

**Impact**

This directly contradicts the intended rule that busy child work must not hide a parent permission. It can also hide an error. It is the first change that must be made before any visible fusion rollout.

**Safe resolution**

Allow refutation/supersession only within the same origin. Add regressions for both parent-to-child and child-to-parent transitions immediately beyond the freshness boundary, as well as a same-origin clearing test that retains the anti-resurrection behaviour.

### SAG-003 — P0 before fusion rollout: root lifecycle can hide a live child

**Affected path**

Aggregation transfers selected status evidence, unseen attention, and last-observed time, but not member liveness, process identity, window bindings, or navigation metadata ([SessionAggregation](../../Sources/DomainCore/SessionAggregation.swift)). Fusion and presentation still use the root lifecycle ([Projector](../../Sources/DomainCore/Projector.swift), [Projections](../../Sources/DomainCore/Projections.swift)).

**Why it does not work**

For root closed and child working, the fusion path downgrades working to unknown because the root is closed; presentation then hides the row. A stale root similarly weakens a fresh child. Conversely, a live root can make a stale child look fresher than it is.

**Impact**

An active background child can disappear when its parent exits or ages out. This code path is deterministic, although it is not yet reproduced against a provider fixture.

**Safe resolution**

Keep member liveness and selected-origin provenance in the projection. A group with a live child must stay visible. Navigation and acknowledgement must be limited to a member whose binding is exact; otherwise present uncertainty rather than pretending the root is the child.

### SAG-004 — P1: no verified shipped parent-link producer

**Affected path**

SessionObservation supports a parent session ID, but ObservedSession and LocalSourceScanner do not carry one ([ObservedSession](../../Sources/SessionSourceKit/ObservedSession.swift), [LocalSourceScanner](../../Sources/SessionSourceKit/LocalSourceScanner.swift)). The controlled runtime bridge and aism emit also have no parent field. Hook mapping accepts parent_session_id / parentSessionId and OTLP allows parent.session.id / parent_session_id, but both are generic ingress possibilities rather than provider-proven paths ([HookEventMapper](../../Sources/HookContract/HookEventMapper.swift), [OTLPLogsParser](../../Sources/OTLPKit/OTLPLogsParser.swift)).

**Why it does not work**

The real local files explicitly omit children; no other shipped path creates the relationship. Unit and load tests manufacture parent IDs directly, so they validate the algorithm but not an actual provider-to-UI flow.

**Correct interpretation**

This is an integration and coverage gap, not permission to infer relationships. The repository does not prove that no provider can ever offer an exact link; it proves that AISM currently has no provider-specific, accepted contract or live fixture showing that one does.

**Safe resolution**

Add a provider-specific adapter only when a documented, versioned contract offers both stable child and exact parent identity. Verify those fields in redacted fixtures and a real provider matrix. Otherwise keep the child separate or unobserved.

### SAG-005 — P1: parent links themselves have no evidence policy

The reducer accepts any non-empty, non-self parent ID as mutable metadata; it keeps no source, confidence, timestamp, sequence, or conflict information for the link ([Reducer](../../Sources/DomainCore/Reducer.swift)). A delayed or weaker Hook/OTLP event can consequently regroup a child even when its status evidence would lose to existing status evidence.

Introduce parent-link evidence with source, observed time, sequence, and confidence. An older/weaker link must never replace a fresher exact link. Conflicting exact links should stay separate or visibly uncertain rather than be grouped arbitrarily.

### SAG-006 — P1: provenance is lost for acknowledgement and navigation

Panel rows, mark-seen, and navigation use the root session identity. EffectiveSession does not retain the selected member or action-target provenance ([PanelViewModel](../../Sources/UIModel/PanelViewModel.swift), [AppModel](../../Sources/AppCore/AppModel.swift)).

Even if fusion chooses a child-derived warning, the UI labels it as root state. A click can acknowledge the root and a jump can target the root window rather than the child that created the warning.

Expose nonpersistent selected-origin provenance in the projection. Show that a state is child-derived. Use a child window only with an exact binding; otherwise do not automate the jump.

### SAG-007 — P2: source coverage and diagnostics are asymmetric

Claude and Kimi have explicit child-exclusion policies and tests. A live Codex
inspection on 2026-08-08 then confirmed the missing Codex contract: one app-server
held one top-level rollout and six rollout headers carrying both
`parent_thread_id` and `source.subagent`; all six had been exposed as independent
sessions. The local source now reads only the bounded first `session_meta` line,
excludes either exact child marker, and reports content-free exclusion and
unclassified-header counters. Grok still has no equivalent accepted child shape.

### SAG-008 — P2: documentation and privacy inventory drift

README and the experiment document present aggregation as a delivered capability, while the known-limitations page does not state the missing provider validation, shadow behaviour, or member-lifecycle limitation ([README](../../README.md), [experiment](../experiments/session-tracking-method-analysis.md), [known limitations](../release/known-limitations.md)).

The parent ID is persisted opaque metadata and the Hook boundary validates length, control characters, and self-links, but public data inventory and Hook-contract documentation do not describe this retained identifier or its trust boundary. There is no prompt-leak finding: aggregation works only on content-free evidence. The gap is documenting the bounded opaque provider identifier and its retention.

## Provider and contract research

Anthropic's current primary documentation independently confirms the relevant local-source decision: Claude Code stores subagent transcripts in the parent session's nested subagents directory. Its Hook contract identifies subagent execution using agent_id and agent_type; the documented common fields include a session ID but do not document AISM's generic parent_session_id field.

This does not establish a universal parent-link contract. It shows that a future Claude-specific bridge might be designed from explicit provider fields, but it must be versioned, redacted, and accepted against real data before it feeds aggregation.

- [Anthropic: Create custom subagents](https://docs.anthropic.com/en/docs/claude-code/sub-agents)
- [Anthropic: Hooks reference](https://docs.anthropic.com/en/docs/claude-code/hooks)

## Test evidence and missing coverage

| Proven | Required before visible rollout |
|---|---|
| Exact synthetic grouping; cycles, absent parents, chains, deterministic ordering, and no artificial consensus. | Hook payload → mapper → reducer → aggregation → default panel integration. |
| Claude nested child and sidechain exclusion. | OTLP parent attribute → aggregation integration and privacy/validation tests. |
| Kimi agents/main only. | Shadow/legacy versus fusion parity, including CLI/panel parity. |
| Parent permission versus busy child at exactly ten seconds. | Cross-origin supersession just beyond the boundary in both directions. |
| Cache behaviour for synthetic groups. | Root closed/stale with a live child; root live with a stale child; attention, acknowledgement, and navigation provenance. |
|  | Real redacted provider fixtures plus a versioned provider acceptance matrix. |
|  | Conflicting, late, or weak parent links; depth/member caps and a long-chain benchmark. |

## Safe remediation order

1. **Fix SAG-002 first.** Restrict supersession to the same origin and add the boundary tests.
2. **Make the rollout contract honest.** In shadow/legacy, do not silently collapse children; immediately qualify README and release documentation as V3-only and provider-unverified.
3. **Model member liveness and action provenance.** Cover both directions of root/child lifecycle divergence before making fusion visible by default.
4. **Add parent-link evidence policy.** Older/weaker metadata must never move an already-linked child.
5. **Establish provider contracts.** Per provider document: child detected, stable child ID, exact parent ID, redacted fixture, real-version acceptance, default-UI visibility, and navigation policy.
6. **Complete architecture/privacy documentation.** Explain the two distinct cases below and record the bounded opaque parent identifier.
7. **Bound scale explicitly.** Add a group depth/member cap with a separate or unknown fallback, then benchmark nested input rather than only flat synthetic children.

## Current-state wording for public documentation

Use the following qualification wherever aggregation is described as a current capability:

> **Subagent aggregation is not provider-certified.** The core can combine independently identified child sessions only when a Hook or OTLP event carries a matching, provider-reported parent ID. Local sources intentionally do not read Claude subagents/sidechain or Kimi agents/agent-N files. Codex uses its bounded `session_meta` header only to exclude provider-declared `parent_thread_id` / `source.subagent` rollouts from the top-level roster, not to feed aggregation. No source infers relationships from paths, CWDs, PIDs, or time, and no shipped provider currently has a real parent-ID acceptance proving the full aggregation path.

The documentation should distinguish these states explicitly:

| Situation | Product policy |
|---|---|
| Internal transcript/sidechain without independently stable identity | Do not read, infer, or aggregate it. |
| Independently identified child with a fresh, exact, provider-verified parent link | Aggregate only after the rollout and lifecycle/action gates pass. |
| Missing, stale, weak, or conflicting parent link | Keep records separate or present uncertainty; never guess a relationship. |
