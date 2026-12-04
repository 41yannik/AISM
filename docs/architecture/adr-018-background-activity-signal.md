# ADR-018 — Background-activity signal for finished Claude turns

**Status:** accepted for the technical pre-RC
**Date:** 2026-08-15
**Scope:** Claude Code local source, `MonitorState` metadata, presentation of
live `turnFinished` sessions; complements [ADR-015](adr-015-fail-closed-subagent-aggregation.md)
and [ADR-017](adr-017-inactive-presentation-state.md)

## Context

A Claude Code session whose main turn ends fires `Stop` and its transcript's
last line reads `end_turn`, so AISM presented it as a completed "fertig" —
while sub-agents launched in the background demonstrably kept working.
Measured on the reference machine (2026-08-15): running background agents
append continuously to
`~/.claude/projects/<slug>/<sessionId>/subagents/agent-<id>.jsonl`; the file
stops growing when the agent finishes; neither the transcript nor the
`.meta.json` carries a terminal marker. Presenting "fertig" while agent work
runs violates the first product rule: the display claimed more certainty of
completion than the evidence held (issue B1 in the
2026-08-15 register).

## Decision

1. **Attributes, never content.** `ClaudeCodeLocalSource` stats every
   `<sessionId>/subagents/*.jsonl` and surfaces exactly one value: the newest
   mtime. Deliberately unbounded — a truncated, name-ordered sample could
   permanently miss the one file an active agent is appending to, which is
   exactly the confident-but-wrong "fertig" this evidence prevents; the cost
   is one stat per file. mtimes further than 2 s ahead of the scan clock
   (clock correction, restored file) are dropped, not announced. No tail
   read, no identity, no text. ADR-015 is untouched — sub-agent transcripts
   still never become sessions and are never attributed to the parent's
   *turn phase*.
2. **A metadata fact, not an activity.** The scanner emits
   `.localBackgroundActive` stamped with the file's own mtime, throttled to
   the 60 s heartbeat cadence; the reducer stores it as
   `MetadataEvidence.backgroundActivityAt`, monotonic, strictly
   metadata-only. The stored claim stays `.turnFinished`; G5–G7 are not
   widened; attention is never touched; liveness is never touched (a file
   mtime is weaker than the process probe behind a stale suspicion, so it
   must not revive one — review finding 2026-08-15); an ended session is
   never revived. Stamps beyond the arrival clock plus the 2 s skew tolerance
   are rejected, and a persisted bogus future stamp is healed by the next
   valid append instead of gating it as "older". The field is additive to
   state v4 (absent key decodes to nil, pinned by migration tests).
3. **A derived presentation state.** `SessionSort.isBackgroundActive` is true
   for a live, `turnFinished` session whose `backgroundActivityAt` is within
   `backgroundActiveWindow` = **90 s** — 1.5× the emit cadence, the same
   one-missed-tick-tolerant ratio `localStoreConfidenceDecay` uses, and
   bounded on BOTH sides: a stamp more than 2 s in the future is no evidence,
   not fresh evidence. Stale and unknown exits always win; fresh background
   evidence beats the inactive age statement and suspends the resting rank
   drop. The row's visible duration anchors at the newest append, never at
   the main turn's finish, so the label cannot claim hours of background work
   on the strength of one append.
4. **Own signal on every surface.** `SessionSignalState.backgroundActive`:
   saturated signal blue `#0A84FF` (light surfaces `#0064D8`), its own `SignalBucket`
   (folding into busy would count delegated work as a blocked main turn on
   the board's mix surfaces), label "Hintergrundarbeit", a nine-dash ring for
   Differentiate Without Colour, a full-halo 2.4 s pulse slower than working's,
   a counted menu-bar role directly after working, and CLI symbol 🔵.
5. **No attention guard.** An unseen finish with running background work
   reads "Hintergrundarbeit"; the unseen badge is carried by attention
   and stays intact, as does `canAcknowledge`.

### Presentation amendment — 2026-09-03

The original sky blue became cyan-white once the nine-point core and radial
halo were composited. The more saturated blue above keeps the state visibly
blue at rail size on both dark and light surfaces. Its pulse now reaches the
full halo but remains the calmest active rhythm. The shorter noun is identical
in the rail hover card, board legend and menu-bar accessibility summary; at the
minimum hover width it moves above `seit …` instead of wrapping inside a word.
No evidence, timing, persistence or privacy behavior changed.

### Unverified completion amendment, 2026-10-09

Claude Code exposes no background lifecycle edge: no `SubagentStart` or
`SubagentStop` hook, no terminal marker in the sub-agent transcript and no
job identity for a background shell (P0 baseline, 2026-10-09). When the
appends stop, AISM cannot tell "finished" from "quiet" from "evidence lost".
Before this amendment the session fell back to a plain "fertig" after 90 s,
which read as a confident whole-session completion. The window itself stays
90 s; what follows it changes.

1. **One content-free fact.** `MetadataEvidence.backgroundCompletionUnverifiedAt`
   records the newest background evidence observed strictly after the ended
   main turn (`observedAt > activitySince` while the turn is finished, idle
   or error). Evidence from inside the turn (a foreground sub-agent the turn
   waited for) records nothing, because the turn's end already proves that
   work ended. Only providers without a completion edge set it
   (`Reducer.providersWithoutBackgroundCompletionEdge`, Claude Code only;
   Grok reports exact `completed` edges, so its silence is not uncertainty).
   No job identity, no per-child tracking, no completion claim.
2. **Ordering.** Monotonic like `backgroundActivityAt`, with the same future
   heal. The existing skew rules reject future-dated events. An ended root
   and a `processMissing` suspicion record nothing, and nothing revives a
   root.
3. **Clearing.** A root end or a `processMissing` suspicion clears the fact.
   A new foreground turn clears it only when the fact is not newer than the
   turn start (the T1 rule above). A wake or recovery suspicion keeps it:
   the stale state already presents as "unklar", and the fact must survive a
   revive so the session does not snap back to a plain finish.
4. **Presentation.** `SessionSort.isBackgroundCompletionUnverified` is true
   for a live session whose fact is present and not in the future, once
   `isBackgroundActive` no longer holds, when the primary activity is
   finished, an idle that presents as finished, needs-input or error. The
   primary state never changes: rank, signal state, badges and attention
   stay those of the main turn or blocker. The row label gains the qualifier
   "· Hintergrundstatus unklar" (so "fertig · Hintergrundstatus unklar",
   "inaktiv · …", "braucht Freigabe · …", "Fehler · …"), which also reaches
   the accessibility label, hover detail and board subtitle. The board's
   narrow status column keeps its one word and speaks the qualifier
   (`SessionBoardRow.spokenStatusLabel`). The menu-bar summary appends
   ", N Hintergrundstatus unklar". The CLI symbol for a finished or inactive
   session gains a "?" (`🟢?`, `🟣?`); blocker symbols are unchanged.
   Working, unknown and stale sessions are never qualified.
5. **Persistence.** The field is optional, encoded only when present and
   read with `decodeIfPresent`. No schema bump (state stays v6), no
   migration step; a v6 file without it loads with the field absent, and
   the fact survives a restart.

Remaining uncertainty, documented rather than solved: the fact can only be
retired by a root end or a new turn, never by proof of completion, because
no such proof exists. A new turn drops the knowledge of a sibling that is
still quiet. A delayed background event older than a retiring turn can
re-set the fact (the same ordering gap the stamp has). A relocated temp root
is still not probed (ADR-022 point 6).

## Consequences

- Since [ADR-022](adr-022-background-shell-commands.md), background shell
  commands feed the same `backgroundActivityAt` channel through the holders
  of their `tasks/*.output` files; nothing below changes for sub-agents.
- An agent that stays quiet longer than 90 s inside one long tool call falls
  back to "fertig" until its next append: a coverage gap in the safe
  direction, never a false confident claim. Symmetrically, the final append
  of a finishing agent keeps the state up to 90 s past the true end.
- A new turn start (a user prompt, or the wake-up turn Claude Code takes when
  a background command ends) clears the stored stamp when the session comes
  from a finished or idle turn (plan T1, reducer only, no format change). A
  sub-agent that is still running re-stamps at its next heartbeat; a stamp
  newer than the turn start survives. A late, replayed or in-turn event never
  clears a stamp.
- Claude Code only. Codex (`parent_thread_id` rollouts) and Kimi
  (`agents/agent-N`) have child layouts, but the 2026-08-15 measurement does
  not support extending the signal (no child outlived the parent turn).
- The scan adds one directory listing plus one stat per sub-agent file per
  session and tick; the file count is naturally bounded by the agents a
  session ever spawned.
- Claude's `SubagentStop` hook could later provide exact "background work
  ended" edges; file freshness would remain the only "running" detector.

## Revisit

The 90 s window was measured against real Claude Code sub-agent transcripts
on the reference machine on 2026-08-15
([subagent-append-cadence](../experiments/subagent-append-cadence.md)):
434 files, 29 382 gaps, p50 1.05 s, p99 63.1 s, 0.63 % of gaps > 90 s
(185 intervals, in 128 of 434 files). Typical appends sit far inside the
window; the tail is thin and long (max 1 061 s), so no alternative constant
is clearly better. The window stays 90 s.

Codex and Kimi were measured on the reference machine on 2026-08-15
([provider-child-activity](../experiments/provider-child-activity.md)): both
have child artefacts and a structural parent link, but no child outlived
its parent's last write (Codex 0/14, Kimi 0/21), so the signal stays
Claude-only until a corpus shows post-turn child work (Kimi also lacks
`turnFinished`).
