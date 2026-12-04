# ADR-016 — Session end detection policy

**Status:** accepted for the technical pre-RC
**Date:** 2026-08-13 (clock defaults derived 2026-08-04)
**Scope:** Lifecycle transitions, presentation hide and purge eligibility

## Context

A session can leave the panel for many reasons that are not "the session
ended", and ending too eagerly turns a recoverable gap into a false "closed".
End detection must never invent a status, and the user-facing hide and the
persisted state end are different concerns.

## Decision

1. Evidence only. Hooks, local roster files, process probes and wake recovery
   emit `SessionEvent`s; `SessionStore.apply` and the reducer remain the only
   mutation path.
2. Two clocks. Presentation hide is fast and reversible (panel/menu-bar
   counts); state end is slower, persisted and purgeworthy. Hide never
   requires end; end always implies hide.
3. Window alone never ends a session. A closed or missing window may accelerate
   a multi-signal decision but does nothing by itself.
4. The agent process is the liveness subject (`agentProcessIsLivenessSubject`),
   not a long-lived parent shell or editor host.
5. Absence only when readable. Roster disappearance counts only when the roster
   file is successfully read and the key is missing.
6. Grace before death. Short process gaps and wake/recovery do not immediately
   end a session; age alone never ends a session that still has a verifiable
   process identity.
7. Product defaults are fixed anchors: `processMissingToStale` 60 s,
   `staleToEndedByReconciliation` 5 min, `processMissingHideAfter` 90 s,
   `unverifiableStaleToEnded` 4 h, `unverifiableStaleHideAfter` 30 min,
   `finishedRestAfter` 10 min, `finishedHideAfter` 60 min.
8. Attention does not stop the rest, inactive or hide clocks; it is an
   acknowledgement facet, not liveness evidence.

**Amended 2026-08-15 and 2026-08-28 by
[ADR-017](adr-017-inactive-presentation-state.md):**
`finishedInactiveAfter` (15 min) relabels before `finishedHideAfter` (60 min)
removes the row from presentation. The latter is not a lifecycle end. Points 1
to 7 are otherwise unchanged.

**Amended 2026-10-05 by
[B7 unbound record end path](b7-unbound-record-end-path.md):** records
without process identity gain two scanner-side paths that need no process
probe. A Grok roster entry that is still listed while the kernel reports its
PID gone ends `authoritativeAbsenceToEnded` (5 min) after its
`processMissing`, the distance a bound record travels after a failed probe.
A Grok roster that stays unreadable beyond `localRosterMissingToStale` marks
its unbound records `stale(recovery)` once; the unverifiable clocks then run.
Amendment 2026-10-23: a Grok entry removed from the readable roster after
this monitor process saw it listed counts as kernel evidence when the PID
generation the roster last attributed to it no longer runs, and takes the
same 5 min end ([B7 end path](b7-unbound-record-end-path.md), section 6).
Points 5 and 6 are unchanged: roster removal without kernel evidence and an
unreadable roster still end nothing by themselves. No clock default in point 7
changes. Records the store holds an identity for are excluded (point 4).

## Consequences

- The end-to-end distance from process death to `closed` is about 440 s
  (quantized by the 30 s driver tick), but the user experiences the much
  earlier presentation hide at 90 s.
- `finishedRestAfter`/`finishedInactiveAfter` are derived from N=1638 real
  finish-to-next-turn gaps (p75 ≈ 10 min; 85.6% resumed within 30 min).

## Revisit

Revisit the clock defaults after the real system matrix (R6) and provider
matrix (R5) are measured on the current bundle.
