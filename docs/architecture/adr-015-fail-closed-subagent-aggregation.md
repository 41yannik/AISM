# ADR-015 — Fail-closed subagent aggregation

**Status:** accepted for the technical pre-RC
**Date:** 2026-08-13 (remediation implemented 2026-08-08)
**Scope:** Parent/child grouping in fusion, shadow/legacy and the UI

## Context

An independently identified child session can carry actionable state (needs
input, error) that the user must not lose. The V3 mechanism for aggregating a
child into an exact parent was useful with synthetic data, but two P0 defects
and a missing provider contract meant a child row could disappear without its
state reaching the root, or a newer child witness could erase a parent warning
before arbitration. No shipped provider had proven a real parent link.

## Decision

1. Never infer a child relationship from paths, CWDs, PIDs, process timing or
   nested transcript locations.
2. Aggregate only on a same-provider, fresh, exact parent link. Missing
   parents, cycles and cross-provider links stay separate; conflicting exact
   links fail closed and keep the records ungrouped.
3. State V4 stores parent links as ordered `ParentLinkEvidence` with source,
   confidence, observation time and sequence. An older or weaker link never
   moves an exact one; a V3 parent ID migrates as heuristic and does not
   aggregate until fresh exact evidence confirms it.
4. Refutation and supersession are restricted to the same origin, so a child
   witness cannot erase a parent warning and vice versa.
5. Fusion aggregation requires uniformly, unambiguously live liveness for
   every member. A group with a live child stays visible even when the root is
   closed or stale.
6. Child-derived state is labelled in the UI; it cannot acknowledge the root
   or trigger root-window navigation, because the aggregate has no exact child
   action target.
7. Local sources deliberately exclude internal child transcripts: Claude
   subagents/sidechain, Kimi `agents/agent-N`, and Codex rollouts carrying
   `parent_thread_id` or `source.subagent` are excluded from the top-level
   roster, not aggregated.
8. Chains are bounded at 16 levels and 64 children per root; overflow stays as
   separate visible rows.
9. The default projection remains shadow/legacy, which keeps child rows
   separate. Fusion does not become the default until real provider gates pass.

## Consequences

- Subagent aggregation is a documented, provider-unverified V3 capability, not
  a live product promise.
- The aggregation unit tests validate the algorithm on synthetic records; a
  real provider parent-ID E2E acceptance remains a separate gate (R5).

## Revisit

Revisit when a provider documents a versioned contract with stable child ID
and exact parent ID, verified against redacted fixtures and a real matrix.
