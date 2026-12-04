# Session end detection policy

Normative product policy for when a session leaves the panel and when its state becomes `ended` / `closed`. Implementation tasks map these names onto `ProjectionPolicy` (and related lifecycle fields). See also [state-model](state-model.md) (lifecycle invariants) and [LifecycleKit](../modules/lifecycle-kit.md).

## Principles

1. **Evidence only.** End detection never invents status. Hooks, local roster files, process probes and wake recovery emit `SessionEvent`s; `SessionStore.apply` and the reducer remain the only mutation path.
2. **Two clocks.** *Presentation hide* is fast and reversible (panel/menu-bar counts). *State end* is slower, persists, and is purgeworthy. Hide never requires end; end always implies hide.
3. **Window alone never ends.** A closed or missing window is not sufficient evidence that the session is over. It may accelerate multi-signal decisions later, but by itself it does nothing to lifecycle.
4. **Agent process is the liveness subject.** Process identity for liveness probes is the agent/CLI worker (`agentProcessIsLivenessSubject`), not a long-lived parent shell or editor host. Ancestor PIDs may correlate a session to a window; they do not keep a session live after the agent is gone.
5. **Absence only when readable.** An unreadable roster is not “gone”. Roster disappearance counts only when the roster file (or equivalent) is successfully read and the session key is missing.
6. **Grace before death.** Short process gaps and wake/recovery do not immediately end a session. Age alone never ends a session that still has a verifiable process identity.

## Product defaults

Names match the policy fields introduced for implementation. Values are product defaults and must be the test anchors.

| Field | Default | Role |
|---|---|---|
| `processMissingToStale` | **60 s** | Grace after process probe miss before `stale(processMissing)` |
| `staleToEndedByReconciliation` | **5 min** | Age of `stale(processMissing)` before state end by reconciliation |
| `processMissingHideAfter` | **90 s** | Presentation hide for `stale(processMissing)` (not state end) |
| `unverifiableStaleToEnded` | **4 h** | State end for stale sessions without process identity |
| `unverifiableStaleHideAfter` | **30 min** | Presentation hide when stale and unverifiable |
| `finishedRestAfter` | **10 min** | Presentation rest (dim + rank) for live `turnFinished` (not state end) |
| `finishedInactiveAfter` | **15 min** | Presentation relabel of live `turnFinished` to "inaktiv" |
| `finishedHideAfter` | **60 min** | Presentation retirement of live `turnFinished` unless background activity is fresh |
| `localRosterMissingToStale` | **60 s** | Grace after roster-readable key absence before `stale(processMissing)` |
| `authoritativeAbsenceToEnded` | **5 min** | State end for an unbound record after a kernel-confirmed `processMissing` (listed entry, dead PID); equals `staleToEndedByReconciliation` by design |
| `authoritativeRosterProviders` | **{grok}** | Providers whose roster is their own statement of which sessions exist; an unreadable roster beyond `localRosterMissingToStale` marks their unbound records `stale(recovery)` once |
| `windowGoneAloneNeverEnds` | **true** | Window loss never alone ends a session |
| `agentProcessIsLivenessSubject` | **true** | Liveness identity is agent process, not parent |

```text
processMissingToStale              = 60 s
staleToEndedByReconciliation       = 5 min
processMissingHideAfter            = 90 s
unverifiableStaleToEnded           = 4 h
unverifiableStaleHideAfter         = 30 min
finishedRestAfter                  = 10 min
finishedInactiveAfter              = 15 min
finishedHideAfter                  = 60 min
localRosterMissingToStale          = 60 s
windowGoneAloneNeverEnds           = true
agentProcessIsLivenessSubject      = true
```

## Two clocks: hide vs end

| Clock | What it controls | Typical threshold | Effect on state |
|---|---|---|---|
| **Presentation hide** | Visibility in panel and menu-bar signal counts | `processMissingHideAfter` (90 s), `unverifiableStaleHideAfter` (30 min), `finishedHideAfter` (60 min) | Session may remain in the store as `stale` or `live`; UI filters it out |
| **State end** | Lifecycle transition to ended/closed | `staleToEndedByReconciliation` (5 min), `unverifiableStaleToEnded` (4 h), or immediate `SessionEnd` | Persistable end; purge rules of the state model apply |

Immediate end paths (`SessionEnd`, explicit ended-by-reconciliation events that close the session) hide in the UI at once: closed is always presentation-hidden.

## State machine (normative)

```text
live
  -- process miss beyond processMissingToStale --> stale(processMissing)
  -- roster gone (roster readable) beyond localRosterMissingToStale --> stale(processMissing)
  -- SessionEnd / endedByReconciliation --> ended → UI hidden immediately
  -- wake/recovery --> stale(wake|recovery); process alive heals; no auto-end by age alone

stale(processMissing)
  -- age >= processMissingHideAfter --> hidden in panel/counts (still in state)
  -- age >= staleToEndedByReconciliation --> ended(reason: reconciliation)

stale(wake|recovery) with process identity
  -- process check decides; never age-end while identity present

stale(*) without process identity
  -- age >= unverifiableStaleHideAfter --> hidden
  -- age >= unverifiableStaleToEnded --> ended

live without process identity ("unbound": roster-plus-locator sources only)
  -- authoritative roster readable, entry still LISTED, kernel says PID gone,
     beyond localRosterMissingToStale --> stale(processMissing)
     -- age >= authoritativeAbsenceToEnded --> ended(reconciliation),
        stamped with the processMissing instant; reappearance cancels
  -- authoritative roster readable, entry REMOVED after this monitor process
     saw it listed, and the kernel no longer runs the PID generation the
     roster last attributed to it --> same path as the listed leg above
     (stale(processMissing), then ended(reconciliation) 5 min later)
  -- authoritative roster readable, entry REMOVED while that generation still
     runs, or never seen listed (cold start) --> stale(processMissing)
     -- age >= unverifiableStaleToEnded --> ended (4 h; removal semantics unmeasured)
  -- authoritative roster unreadable (not merely over its size cap) beyond
     localRosterMissingToStale --> stale(recovery) once, stamped with the
     first unreadable instant; the unverifiable hide and end clocks run from it
  -- a record the store holds an identity for is never touched by these paths

live + turnFinished (presentation only; store unchanged)
  -- age(activityChangedAt) >= finishedRestAfter --> resting (dim + lower rank)
  -- age(activityChangedAt) >= finishedInactiveAfter --> shown as "inaktiv"
  -- age(activityChangedAt) >= finishedHideAfter --> hidden in panel/counts
     unless background activity is still fresh

stale with fusionDecision.reason == .expired (no StaleReason; process may still live)
  -- age(lastObservedAt) >= unverifiableStaleHideAfter --> hidden in panel/counts
```

### Notes on transitions

- **Process miss:** A probe against the agent `ProcessIdentity` (PID + start time) that fails for longer than `processMissingToStale` yields `stale(processMissing)`. While the process is observed alive again, the session may heal back toward live (subject to other evidence rules).
- **Roster gone:** Only when the local roster is readable and the session key is absent for longer than `localRosterMissingToStale`. Treat as the same stale reason class as process missing for hide/end clocks unless a more specific reason is required in code.
- **SessionEnd / endedByReconciliation:** Terminal for UI immediately; record remains until the closed-session purge window (see state model).
- **Wake/recovery:** Marks live sessions stale for reconfirmation. If process identity exists and the agent process is alive, heal; do not age-end solely because the session is stale from wake.
- **Unverifiable stale:** No reliable process identity (and no stronger end evidence). Use the longer hide and end clocks so state does not leak forever, without claiming a confident “working” row.

## Rest, inactive and retirement clocks for finished sessions

These clocks never write lifecycle and never open a path to `ended` / `closed`.
They only affect `SessionSort.shouldPresent` / rank / UI dimming. The two-clock
model above is unchanged.

| Field | Default | Clock base | Role |
|---|---|---|---|
| `finishedRestAfter` | **10 min** | `activityChangedAt` (finish instant) | Ranks behind fresh finishes; `signalState` stays `.finished`. The `isResting` flag it sets reaches the row models but no view reads it, so nothing dims |
| `finishedInactiveAfter` | **15 min** | `activityChangedAt` | Relabel to "inaktiv" (violet); the row stays on the rail and keeps its own counted badge role |
| `finishedHideAfter` | **60 min** | `activityChangedAt` | Removes a finished row from panel and menu-bar counts without changing stored lifecycle; fresh background activity delays the removal |
| expiry-stale backstop | **30 min** (`unverifiableStaleHideAfter`) | `lastObservedAt` | Fusion demotion `reason == .expired` with `staleReason == nil` previously matched no hide rule |

**Ungesehene Antworten verwenden dieselben Uhren.** `attention == .unseen`
bleibt bis zur Ausblendung als Hinweis erhalten, ist aber keine
Liveness-Evidenz. Andernfalls könnte ein fertiger, nie bestätigter Chat trotz
unveränderter Aktivität unbegrenzt sichtbar bleiben.

**Alter blendet ausschließlich fertige Sessions aus.** `finishedHideAfter`
greift nicht für `working`, `needsInput`, `error`, stale oder closed. Die
Session bleibt im Store und kehrt im selben Projektionstick zurück, sobald
neue Aktivität ihren Status beziehungsweise `activityChangedAt` verändert.
Frische Kind-/Hintergrundaktivität setzt sich vorübergehend gegen die
Altersaussage durch.

### Measured derivation (2026-08-04)

Script: `Experiments/SessionTracking/scripts/measure-interturn-pauses.py`.

Corpus: real provider files under `~/.grok/sessions` (60 files),
`~/.codex/sessions` (109), `~/.claude/projects` (179),
`~/.kimi-code/sessions` (29). **N = 1638** finish-to-next-user-turn gaps.

Definition measured: gap from a structural turn-end marker (grok `turn_ended`,
codex `task_complete`, claude last assistant message, kimi `step.end`) to the
next genuine user turn start in the same transcript.

| Percentile | ALL |
|---|---|
| p50 | 2.9 min |
| p75 | 9.8 min |
| p90 | 58 min |
| p95 | 3.3 h |

Cumulative resumes: **75.5%** within 10 min, **85.6%** within 30 min,
**90.4%** within 60 min.

Decision rule:

- `finishedRestAfter` = 10 min ≈ p75 (three quarters of real resumes already
  happened; equals `activityConfidenceDecay`).
- `finishedInactiveAfter` = 15 min sits between the 10 min mark (75.5% of
  resumes already happened) and the 30 min mark (85.6%): at 15 min roughly four
  out of five historical resumes are past, so the finish has stopped being a
  current result while the session is still far from looking abandoned.
  = 1.5× `finishedRestAfter`, a two-stage ramp: reorder at 10 min, relabel at
  15. (`finishedRestAfter` only re-ranks today; its `isResting` flag is carried
  into the row models but read by no view.)
- `finishedHideAfter` = 60 min ≈ p90 (58 min): 90.4% of observed resumptions
  happened within this window. The row is already visibly inactive for 45 min
  before retirement.

All three clocks use `activityChangedAt`. Reaffirmation deliberately does **not**
move that stamp (measured rows showed 82 m / 127 m durations while re-stamped).

### Invariants

- Presentation-hide only: no new path to ended/closed; store untouched.
- `needsInput` (all variants), `error` and `working` are exempt forever (never
  resting, never rest-hidden).
- Any new evidence that moves `activity` / `activityChangedAt` reverses hide
  instantly in the same projection tick.
- Menu-bar badge counts the rows the panel presents
  (`SessionSort.shouldPresent` ∧ `SignalVisibility.carriesSignal`). Rest-hidden
  finished sessions leave both surfaces in the same tick; still-visible stale
  rows count as uncertain (not dropped from the badge alone). One deliberate
  exception remains: an **idle** row is presented in the panel but carries no
  badge role, because the counter is for signals, not for presence.

### Provider notes (Codex vs Kimi)

- **Codex:** a rollout whose mtime is past `livenessWindow` (15 min) but whose
  process `lsof` still finds stays on the scan roster so finished reaffirmation
  continues. `locate` runs over all today/yesterday candidates (up to 64/day ×
  2), not only mtime-fresh ones: one `lsof` invocation, paths as argv, 5 s
  cache; candidate count (and thus argv size) is higher than the previous
  fresh-only set. Day directories are name-sorted then capped at 64: a live
  process on a name-sorted 65th+ rollout in the same day is not considered.
- **Kimi:** no process identity and no locator; recency remains its only honest
  liveness signal. Roster drop after the recency window resolves via the
  existing `processMissing` hide clocks (brief "unklar" window is accepted).

## What does not end a session

- Window closed or focus lost alone (`windowGoneAloneNeverEnds`).
- A single short process probe miss inside `processMissingToStale`.
- Unreadable local roster (not absence). For an unbound Grok record it may
  mark `stale(recovery)` after the grace, which is "could not verify", not an
  end; see [B7 end path](b7-unbound-record-end-path.md).
- Roster removal of an unbound entry alone: while the last-listed PID
  generation still runs, or when this monitor process never saw the entry
  listed, it stays on the 4 h unverifiable clock.
- Status TTL expiry alone (activity may go `unknown` and live may demote to stale; that does not end the session).
- Age of a stale session that still has a present process identity (wake/recovery path).
- Finished rest/hide clocks (presentation only; they never end a session).

## Target SLAs (acceptance orientation)

| Scenario | Expectation |
|---|---|
| Clean `SessionEnd` | Panel/menu bar clear immediately |
| Agent process dead (correct identity) | Hidden within `processMissingHideAfter` (90 s); state ended within `staleToEndedByReconciliation` (5 min) after stale |

### Measured end-to-end latency

The thresholds above are per stage, not a total. The driver ticks every 30 s and
`processMissingToStale` needs a *previous* miss to compare against, so each stage
is quantized and the real distance from process death to `closed` is about
**440 s**, not 360 s. The tracking suite measures this via the `processExit`
observation kind (scenario `codex-runtime-no-sessionend`).

This is not what the user experiences: the presentation hide clock is what
removes the row, and that fires far earlier. The state transition matters for
persistence and purging, not for the panel. Any future change to the tick
cadence moves this number, which is why it is measured rather than asserted.
| Roster readable and key gone | After grace `localRosterMissingToStale`, same hide/end clocks as process missing |
| Sleep/wake, process still alive | Brief stale, then heal; no end |
| Window closed, process alive | Signal remains |
| Window closed and process dead | Hide/end no slower than process-alone path |

## Relation to other docs

- [state-model.md](state-model.md): reducer invariants; closed hidden immediately; purge after retention; pointer from invariant 6 to this policy for hide vs end clocks.
- [lifecycle-kit.md](../modules/lifecycle-kit.md): module that turns process and wake observations into events using these TTLs.
- DomainCore `ProjectionPolicy` / projections: code-side injection of the fields above; product defaults fixed in tests.
