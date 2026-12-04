# ADR-012 — State V4 evidence ledger and deterministic fusion

**Status:** accepted for the technical pre-RC
**Date:** 2026-08-13 (decision first implemented 2026-07-31)
**Scope:** Domain state schema, sensor fusion, migration and the shadow/legacy rollback

## Context

A session's status is not one flag: activity, acknowledgement, confidence and
lifecycle are four independent dimensions, and a single `providerStatus` slot
cannot represent evidence from several sensors (runtime API, native hook, OTel,
verified local artifact, process/window liveness) without one source silently
overwriting another. The order in which that evidence arrived also matters;
equal-timestamp or delayed witnesses must not rewind a fresher state.

## Decision

1. Each session keeps the latest status and liveness evidence per `SensorID`
   in a V3 ledger. The single `providerStatus` slot remains only as a
   one-release rollback projection.
2. `FusionDecision` records activity, lifecycle, confidence, score, supporting
   sensors, age, a fixed reason code and unresolved conflicts.
3. Authority is runtime API → native hook → matching OTel event → verified
   local artifact → process/window liveness. Multiple heuristics never become
   exact. Two simultaneous disagreeing exact sensors project to
   `unknown + conflict`.
4. State schema V4 replaces the mutable `parentSessionID` metadata with ordered
   `ParentLinkEvidence` (parent ID, sensor, confidence, observation time,
   ingest sequence). Only fresh exact evidence may establish a link; an older
   or heuristic observation cannot move an exact link, and two different exact
   links fail closed. A V3 parent ID migrates as heuristic and does not
   aggregate until fresh exact evidence confirms it.
5. Arbitration is bounded (four rules): dominance lasts only
   `authoritativeFreshness` (10 s), valid evidence beats expired evidence, a
   refuted witness stays refuted, and blocking states (`needsInput`, `error`)
   yield only to exact evidence.
6. Expiry: when every status witness has aged past its TTL the projected
   activity is forced to `unknown` and a still-`live` lifecycle is demoted to
   `stale`.
7. `localStore` evidence obeys write gates G1–G7 and is always heuristic; it
   may write only `working`, `turnFinished` and the two structurally
   recognizable blockers, and never attention.
8. A non-optional field added without its own decoder is an undeclared schema
   change. The lossy envelope and `validateAndNormalize` contain the blast
   radius so one undecodable session never takes down the whole file.

## Consequences

- Two models run side by side for one release; divergence is measurable in
  shadow mode.
- Confidence decay is source-dependent (90 s local store, 600 s activity)
  because a missing local heartbeat is itself information.
- Every format change requires an explicit migration plus backwards-
  compatibility tests; unknown newer versions are reported, never quarantined.

## Revisit

Remove the legacy slot one release after fusion becomes the default; fusion
default depends on the real provider gates documented in ADR-011.
