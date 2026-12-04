# ADR-017 — Inactive presentation state for aged finished sessions

**Status:** accepted; amended 2026-08-28 to add bounded retirement
**Date:** 2026-08-15
**Scope:** Presentation of live `turnFinished` sessions; amends [ADR-016](adr-016-session-end-detection-policy.md)

## Context

A finished session rendered as "fertig" whether it had answered a minute ago or
two hours ago. Both claims are true and neither is useful: the rail exists to
say which chat windows are working, which need the user, and which are free,
and "free since a minute" and "free all afternoon" are different answers to the
third question.

The previous attempt at the problem (ADR-016, point 7) solved it by removal:
`finishedRestAfter` dimmed the row at 10 min and `finishedHideAfter` took it
off the rail entirely at 60 min. Hiding answers the question by refusing to,
and the window it hides is the one that has been free the longest.

## Decision

1. **A derived state, not a stored one.** `SessionSort.isInactive` is a
   projection predicate over `activityChangedAt`, guarded exactly like
`isResting`: live, `turnFinished`, aged past the
   threshold. No new `ActivityState`, therefore no persistence change and no
   migration. The stored claim stays `.turnFinished`.
2. **`finishedInactiveAfter` = 15 min.** The measurement script reports the
   15 min mark directly: re-run on 2026-08-15 it gave 80.6% of resumes within
   15 min (N=1816 finish-to-next-turn gaps; the corpus has grown since the
   N=1638 snapshot behind `finishedRestAfter`). Four out of five real resumes
   are past by then. 1.5× `finishedRestAfter` keeps the ramp readable: reorder
   at 10, relabel at 15. (`finishedRestAfter` only lowers the sort rank today.
   Its `isResting` flag reaches `SessionRowModel` and `SessionBoardRow`, but no
   view reads it, so the "dim" half of the older two-stage design is not
   currently rendered.)
3. **`finishedHideAfter` = 60 min.** A live finished row retires from panel and
   menu-bar counts after spending 45 minutes visibly inactive. The threshold
   is the rounded p90 of the measured 58-minute inter-turn gap and is a
   presentation filter only; it does not end or purge the session. Fresh
   background activity suspends retirement until that evidence expires.
4. **Violet `#A78BFA`** (light surfaces `#6D28D9`), its own `SignalBucket`
   rather than a collapse into ready or neutral: the board tints legend and
   ratio bar by bucket, so a collapse would erase the state exactly where the
   mix is meant to be visible at a glance. Non-colour channel is a two-arc ring
   at a third coverage, distinct from finished's three arcs at two thirds.
5. **Label "inaktiv"**, carried by the row's own activity string so row, hover
   card, board and VoiceOver cannot disagree. The existing "seit X" duration is
   unchanged; it already counts from `activityChangedAt`.
6. **Counted under its own role.** An inactive row keeps a menu-bar badge role
   of its own, ranked last in `severityOrder` so a crowded menu bar drops it
   first. The first draft omitted it ("a counter is for signals"), which made
   `accessibleLabel` say "Keine aktiven Sessions" while the rail was showing
   violet rows: the menu bar must never report less than the panel shows.
   Idle remains the one presented-but-uncounted state, because it has never
   carried a turn.

## Consequences

- At 15 min a session moves from the green `finished` count into the violet
  `inactive` count. At 60 min it leaves both surfaces in the same projection
  tick, since badge and panel read the same `now` and `policy`.
- The menu-bar item does not render badges today (`StatusItemController` draws
  a fixed glyph and reads only `accessibleLabel` and `trackingIsDead`), so the
  visible effect of this point is currently limited to VoiceOver.
- Long-lived finished sessions no longer accumulate on the rail. Any new turn,
  actionable state or error returns immediately because the filter only
  matches `turnFinished`.
- Stilbook 7.3 reserved violet for "Limit erreicht". Limits project as
  `needsInput` and render yellow, so the hue had never shipped for them; it now
  means "inaktiv" (Stilbook 7.3 annotated, `panel-ui-design.md` revised).
- The invariants that governed the rest clock still hold: `needsInput`, `error`
  and `working` are never relabelled or hidden at any age; stale or
  unknown-confidence evidence still wins over the age statement; persisted
  lifecycle is untouched; new evidence restores the row in the same projection
  tick. Attention is acknowledgement, not liveness, so unseen finishes use the
  same bounded clocks.

## Revisit

Revisit the 15 min threshold together with the ADR-016 clocks once the real
system matrix (R6) and provider matrix (R5) are measured on the current bundle.
The corpus behind it is claude+codex heavy (94%); kimi's own p75 is far longer,
so a per-provider threshold is the most likely refinement.
