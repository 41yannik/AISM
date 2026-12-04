# B7: end path for session records without process identity

**Status:** Accepted with conditions, 2026-10-05 (two independent design
reviews; the binding conditions are in section 4.0 and supersede sections 3
and 4 where they differ)
**Worker:** w2-b7, branch `fix/b7-unbound-end-path` from `release/2026-10-03`
**Scope:** records that the local sources emit with `pid == nil` ("unbound")
**Not in scope:** the original three-hour B7 incident (unreproduced, stays open),
any change to an existing clock value, live acceptance on a real system

## 1. Problem

A record whose `identity.process` is nil is invisible to the lifecycle rules
that end every other record. The characterization tests in
`Tests/ServerHostTests/B7GrokUnboundCharacterizationTests.swift` (three tests,
green on this branch, run 2026-10-05: `Executed 3 tests, with 0 failures`)
pin the current behaviour.

### 1.1 Who emits unbound records

| Source | Site | When `pid` is nil |
|---|---|---|
| Grok | `Sources/SessionSourceKit/GrokLocalSource.swift:111,134,159` | `RosterSessionProcessLocator` did not bind the roster PID to the exact `events.jsonl` holder (`binding == nil`); the roster PID itself still answers `sysctl` (line 102, otherwise the entry is skipped) |
| Qwen | `Sources/SessionSourceKit/QwenCodeLocalSource.swift:92-94,109,136` | same locator contract (`binding?.pid`) |
| Codex | `Sources/SessionSourceKit/CodexLocalSource.swift:150,178` | `process?.pid`, nil when `lsof` finds no holder |
| Kimi | `Sources/SessionSourceKit/KimiCodeLocalSource.swift:156,182` | `process?.pid`, Kimi has no locator (session-end-detection.md "Provider notes") |
| Claude Code | `Sources/SessionSourceKit/ClaudeCodeLocalSource.swift:119,145` | never, `entry.pid` is non-optional |

The scanner turns `pid == nil` into `processIdentity == nil` on the ledger entry
(`LocalSourceScanner.swift:218-222`) and the reducer stores no process identity.

### 1.2 Where the end paths stop

1. **Driver never probes.** `LifecycleDriver.tick` skips every snapshot without
   identity (`Sources/LifecycleKit/LifecycleDriver.swift:48`). No
   `processUnconfirmed`, no `processMissing` from the probe.
2. **Coordinator only ages stale records.** `reconciliationTick` filters on
   `.staleSuspected` (`Sources/LifecycleKit/LifecycleCoordinator.swift:81-82`). A
   `.live` record without identity is never touched. Once stale, a record
   without identity waits `unverifiableStaleToEnded` = 4 h regardless of the
   stale reason (lines 84-85); the 5 min `staleToEndedByReconciliation` applies
   only with identity (lines 86-88).
3. **Scanner: readable roster, key absent.** `LocalSourceScanner.swift:442-467`
   emits `processMissing` after `rosterMissingToStale` = 60 s and drops the
   ledger entry. This is the only path that can move an unbound record out of
   `.live`. Combined with point 2 the record ends 4 h later
   (characterization test 3: stale at t=120, hidden at t=210, still stale at
   t=14 400, ended at t=14 550).
4. **Scanner: roster unreadable.** `LocalSourceScanner.swift:448-451` keeps the
   entry ("keep, decide later") and emits nothing, for as long as the roster
   stays unreadable. For a bound record the probe takes over (RF-01
   `testRF01UnreadableRosterCannotPreventKnownDeadProcessRecovery`). For an
   unbound record nothing takes over: the record is `.live` three hours later
   (characterization test 1). Display: "fertig" until the 180 s status decay,
   "unklar" until the expiry backstop hides it at `lastObservedAt` + 30 min
   (`Sources/DomainCore/Projections.swift:194-199`), then hidden but never
   ended and never swept.
5. **Scanner: roster lists the key, PID answers, no binding, no turn edge.**
   Characterization test 2 (`basis: .rosterOnly`, `phase: .indeterminate`):
   the record stays `.live` for as long as the roster entry exists. Display:
   "unklar" after 180 s, hidden after 30 min.

### 1.3 What is defensible today and what is not

- Point 5 is Rule 1 behaviour, not a defect: a Grok process with that PID
  exists, the session may well be live, and AISM cannot prove ownership. "unklar"
  then hidden is the honest display. Its end path is point 3 once the roster
  entry goes away, so fixing point 3 fixes the leak of point 5 too.
- Point 4 is a state leak and a presentation defect of the same kind as the
  one `unverifiableStaleToEnded` was added for (`Projector.swift:22-31`): the
  record can never reach the closed-session sweep.
- Point 3 is a code/doc deviation. `docs/architecture/session-end-detection.md`
  (state machine, "roster gone (roster readable) ... --> stale(processMissing)
  ... age >= staleToEndedByReconciliation --> ended") promises a 5 min end
  for `stale(processMissing)` without qualifying it by identity. The coordinator
  applies 4 h when identity is nil.

## 2. Constraints every option is measured against

- **Rule 1** (correctness before coverage): uncertain evidence never appears as
  exact live status; in doubt show unknown. An end is a verdict and needs
  negative evidence, not silence.
- **Rule 4**: weaker or older evidence never overrides fresher, stronger
  evidence. A local roster must not override a hook identity or a live probe.
- **Rule 5**: no persistence format change without migration. `StaleReason`,
  `EndReason`, `LivenessAssessment` and `SessionRecordV3` are in `state.json`
  (schema V6). `ObservationLedger`, `ScanResult`, `ObservedSession` and
  `LocalSourcePolicy` are in-memory types of `SessionSourceKit`
  (`ObservationLedger` is referenced only from `LocalSourceScanner.swift`,
  `LocalSourceDriver.swift`, `UsageLedger.swift`; nothing persists it).
- **Privacy**: no new content, paths or titles leave the allowlisted boundary;
  all candidates below only move timestamps and keys that already exist.
- **Owner constraints**: no cross-provider timer shortening, no guessed fix for
  the unreproduced original incident, bound records (RF-01) must stay
  unchanged.

## 3. Options

### Option A: generic silence clock for live records without identity

Coordinator rule: a `.live` snapshot without identity whose liveness evidence
is older than N minutes becomes stale, then ends on the existing 4 h clock.

- Rule 1: fails. Silence is not negative evidence. Hook-only providers and a
  Grok session legitimately idle for an hour would be marked stale and later
  ended without any statement from the provider or the kernel.
- Rule 4: neutral.
- Rule 5: `SessionSnapshot` would need `lastLivenessAt`, in-memory only; no
  format change.
- Privacy: neutral.
- Bound records: untouched if filtered on nil identity, but the rule is
  cross-provider by construction and is exactly the "generic timer" the owner
  excluded.
- Verdict: rejected.

### Option B: apply the 5 min reconciliation end to every `stale(processMissing)` record, identity or not

Change `LifecycleCoordinator.swift:84-88` so the reason, not the identity,
selects the clock. Aligns the code with the normative state machine.

- Rule 1: fails for recency-rostered providers. For Codex and Kimi (and Qwen
  without binding) absence from the scan result means "no recent mtime and no
  `lsof` hit", not "the provider says gone". An unbound Codex rollout idle for
  the recency window plus 6 min would be ended; a resumed turn afterwards
  could not revive it from file evidence (`LocalSourceScanner.swift:242-246`,
  "an ended record is never resurrected by file evidence"). The 4 h clock exists
  to absorb exactly that.
- Rule 4: neutral.
- Rule 5: no format change.
- Privacy: neutral.
- Bound records: unchanged (already 5 min).
- Verdict: rejected in this generic form. It is the correct clock for providers
  whose roster absence is authoritative, which is Option C.

### Option C: provider-declared authoritative absence ends unbound records after the same 5 min as bound ones

The adapter states a fact it alone knows: whether absence from its scan result
is the provider's or the kernel's own negative statement. `ScanResult` gains
`absenceIsAuthoritative: Bool` (default `false`). Grok sets it `true`: an entry
leaves Grok's observed set only when Grok removed it from its own roster or when
`sysctl` says the PID is gone (`GrokLocalSource.swift:102-105`). Both are
negative evidence of the same strength the process probe produces for bound
records. Codex, Kimi, Qwen stay `false` (recency and `lsof` are not statements
of absence). Claude Code stays `false` (moot, always bound).

The scanner keeps, per unbound key that it reported missing from an
authoritative readable roster, a `PendingEnd(since:, missingEmittedAt:)` in a
new in-memory `ObservationLedger.pendingEnds` map. The ledger entry itself is
dropped as today, so reappearance behaves exactly as today (`existing == nil`,
`phaseChanged == true`, status event, `reviveIfNotEnded`). When the key is
still absent from the authoritative readable roster and `now -
missingEmittedAt >= authoritativeAbsenceToEnded` (new `LocalSourcePolicy`
field, default 5 min, documented as equal to `staleToEndedByReconciliation`),
the scanner emits `.endedByReconciliation` with a deterministic ID (tag
`"authoritativeAbsence"`), the same kind and path it already uses for
provider-declared internal children (`LocalSourceScanner.swift:190-201`).
Reappearance before that removes the pending end. An unreadable roster, an
unknown provider or a key in `endedKeys` leaves the pending end untouched and
emits nothing.

- Rule 1: holds for the kernel leg only, and with a precise reading. Option
  C introduces no new evidence class: the dead-PID answer is the same kernel
  statement the scanner already turns into `processMissing` today. What
  changes is the end clock that follows that unchanged evidence (4 h to 5 min
  for an unbound record), because the 4 h clock exists for records whose
  disappearance might be silence, and a listed entry with a dead PID is not
  silence. Roster removal is a different statement whose semantics are
  unmeasured, so it stays on the 4 h clock (review condition C1; narrowed
  by the 2026-10-23 amendment in section 6).
- Rule 4: holds. Only entries with `processIdentity == nil` qualify; a record
  that a hook bound in the meantime has identity in the store, so phase B must
  also exclude keys the store knows to be bound (see Option E, `identifiedKeys`)
  so a weaker local statement cannot end a hook-identified record. An
  `endedByReconciliation` for an already ended record is a no-op in the reducer
  (`Reducer.swift:638-642`).
- Rule 5: no format change. `ScanResult`, `LocalSourcePolicy`,
  `ObservationLedger` are in-memory.
- Privacy: neutral, only keys and timestamps that exist today.
- Bound records: untouched. The branch requires `entry.processIdentity == nil`.
  RF-01 bound cases keep probe arbitration.
- Cold start: the scanner never saw the key, so it never reports it missing
  (`ReadinessLifecycleEvidenceTests.swift:271-272`); such a record keeps the 4 h
  clock. Bounded and unchanged.
- Known limit: `GrokLocalSource.maxSessions = 64` caps the observed set; a 65th
  live roster entry already reads as missing today and would now end after
  6 min instead of 4 h. Phase B notes this in the adapter comment; the cap is
  outside B7.
- Verdict: recommended for points 3 and 5 (roster-based end).

### Option D: binding retries, then end as unknown

Retry the locator binding for an unbound entry a bounded number of times; if it
never binds, mark the record ended with a new reason.

- Rule 1: fails. Failure to prove ownership is not evidence that the session
  ended. Grok one-shot mode and a session whose `events.jsonl` is not held
  open never bind and are alive.
- Rule 5: a new `EndReason` or `StaleReason` case changes `state.json` and
  needs a migration plus backward-compatibility tests.
- Verdict: rejected.

### Option E: persistently unreadable roster is evidence loss for unbound entries

The scanner tracks, per provider, `unreadableSince` in a new in-memory
`ObservationLedger.unreadableSince: [String: Date]` map (set on the first scan
whose `rosterReadable == false`, cleared when readable again). When a provider
has been unreadable for at least `rosterMissingToStale` (60 s, the existing
grace, reused unchanged), the scanner emits `.markStale(reason: "recovery")`
once (deterministic ID, tag `"rosterUnreadable"`, since = `unreadableSince`)
for each ledger entry of that provider with `processIdentity == nil` whose
storage key is not in `endedKeys` and not in a new `identifiedKeys` set that
the driver passes from the store (keys whose record has
`identity.process != nil`). The entry stays in the ledger ("keep, decide
later" remains for everything else). The reducer maps `"recovery"` to
`StaleReason.recovery` and writes stale only on a `.live` record
(`Reducer.swift:605-610`). From there the existing clocks apply: hidden after
`unverifiableStaleHideAfter` (30 min from `staleSince`,
`Projections.swift:182-188`), ended after `unverifiableStaleToEnded` (4 h,
`LifecycleCoordinator.swift:84-85`). If the roster becomes readable again and
lists the key, the next status event revives the record (`reviveIfNotEnded`,
the local-store guard at `Reducer.swift:376-380` blocks only
`processMissing` on bound records). If it becomes readable and omits the key,
the readable-absence path takes over and, for Grok, Option C ends it.

- Rule 1: holds. The record is not ended; it is marked "could not verify",
  which is what an unreadable roster means. The display moves from "fertig" to
  "unklar" roughly 60 to 90 s earlier than today's 180 s status decay, which is
  more honest, not less. The end still waits 4 h.
- Rule 4: holds with `identifiedKeys`: a record with hook or probe identity is
  never touched by a local roster statement. `recovery` is the weakest stale
  reason; any fresher status event overrides it.
- Rule 5: no format change. `StaleReason.recovery` exists.
- Privacy: neutral.
- Bound records: untouched by the filter; RF-01
  `testRF01UnreadableRosterDoesNotCloseALiveProcessAfterThreeHours` stays as is.
- Hook-only and declared-unverified providers: `ClientEventsOnlySource` and
  `DeclaredUnverifiedSource` always return `rosterReadable: false`, but the
  ledger holds entries only for sessions a local source observed, so they have
  nothing to mark. Phase B asserts this with a scanner table test.
- Side effect on timing: hide moves from `lastObservedAt + 30 min` (1 830 s in
  test 1) to `staleSince + 30 min` (1 920 s). 90 s later, same claim.
- Verdict: recommended for point 4 (unreadable roster). It is cross-provider
  in reach but changes no clock value and ends nothing by itself.

## 4. Recommendation

### 4.0 Binding review conditions (accepted 2026-10-05) and where they live

Two independent reviews narrowed the recommendation. These conditions are
the implemented contract; where sections 3, 4.1 and 5 differ, 4.0 wins.

| Condition | Content | Implementation |
|---|---|---|
| C1 | No blanket "authoritative absence" flag. Grok reports the explicit set of keys its roster still lists whose PID the kernel does not run (`ScanResult.processGoneSessions`). Removed entries keep the 4 h clock. Entries past `maxSessions` are never reported gone. | `Sources/SessionSourceKit/LocalSessionSource.swift:37`; `GrokLocalSource.swift:95,113,180` (insert happens inside the capped loop, after the safe-ID guard, at the existing `skippedNotRunning` branch) |
| C2 | The end event is stamped `observedAt = processMissing emission time`, so `Reducer.writeLiveness` (`Reducer.swift:387-392`) drops it when newer liveness evidence landed. `identifiedKeys` guard kept. | `LocalSourceScanner.swift:566` (pending end records the emission instant), `:590-596` (end event uses it) |
| C3 | Emit C and E events only for `knownKeys`; delete the pending entry on emission and when the key is ended, forgotten or identified. | `LocalSourceScanner.swift:562-567` (creation guards), `:577-589` (drop or carry), emission drops by not re-inserting |
| E1 | Scope E by a scan-independent declaration: `LocalSourcePolicy.authoritativeRosterProviders = ["grok"]`. Codex, Kimi, Qwen unchanged, with a test. | `LocalSourceScanner.swift:131,140`; clock only starts for members at `:228-233`; test `LocalSourceScannerTests.testUnreadableIndexOfARecencyProviderLeavesUnboundEntriesUntouched` |
| E2 | A roster unreadable because it exceeds `maxRosterBytes` must not trigger E. | `ScanResult.rosterOversized` (`LocalSessionSource.swift:32`), set at `GrokLocalSource.swift:84-85`, excluded at `LocalSourceScanner.swift:229` |
| E3 | `markStale(recovery)` stamped `observedAt = unreadableSince`; "once" tracked in the ledger (`LedgerEntry.rosterUnreadableStaleAt`), not via event-ID dedup. | `LocalSourceScanner.swift:35` (field), `:525-537` (emission and mark) |
| Rule 4 | Records the store holds an identity for are excluded from both paths. | `LocalSourceScanner.diff(identifiedKeys:)` `:196`; `LocalSourceDriver.Snapshot.identified` `:17`; filled in `ServerHost.swift:293-304` |

Code-review follow-ups (2026-10-05, second round):

- **F1, snapshot race pinned.** `testF1HookRevivalBetweenMissingAndEndDropsTheBackdatedEnd`
  replays a kernel-gone record, a hook `stop` without identity at t=300 and
  the owed end at t=420: the backdated end is dropped by
  `Reducer.writeLiveness` (`Reducer.swift:392`), the record stays live and
  presented. With the end stamped `now` instead, the same test fails at lines
  220-236 (record ended at t=420, "unexpected end" at every later tick).
- **F2, known pre-existing side effect, no UI consumer.** A dropped
  `endedByReconciliation` still writes `metadata.closedAt = event.observedAt`
  (`Reducer.swift:642` runs after `writeLiveness` returned early) and stores
  an `.ended` claim in the per-sensor `livenessLedger` under the localStore
  sensor (`Reducer.swift:387-391` admit a candidate that is not older than the
  existing claim). The effective `liveness.assessment` stays `.live` and
  both projectors derive `lifecycle` from it; `closedAt` is passed through
  unchanged for a live or stale record (`Projector.swift:234-240, 319-324`),
  so the revived record projects `EffectiveSession.closedAt == missingAt`
  with `lifecycle == .live`, and no `UIModel`, `AppCore` or `AppKitUI` code
  reads `closedAt`. `Reducer` is out of this change's scope;
  the F1 test asserts the current values so a later reducer change is
  noticed.
- **F3, once per dark period.** The unreadable mark compares
  `entry.rosterUnreadableStaleAt != darkSince`, so a roster that goes dark,
  comes back readable without the key, and goes dark again is marked again
  with the new `unreadableSince`. Safe because the mark is backdated and the
  reducer applies `markStale` only to a live record. Test
  `testUnreadableRosterMarksAgainAfterAReadableInterlude`; with the old
  `== nil` condition it fails at its second-mark assertion.
- **N1.** The B7 harness derives `identifiedKeys` from the store
  (`identity.process != nil`) exactly as `ServerHost.swift:299` does; T2e is a
  real locator dropout (bound at t=0, unbound observation at t=30, dark
  roster afterwards) with the identity surviving in the store.
- **N2.** `testLocatorDropoutDoesNotHandTheRecordToTheUnboundEndPaths` runs
  the same dark period without `identifiedKeys` as a negative control and
  observes the `rosterUnreadable` mark, so the exclusion is what protects the
  record.

Persisted format: unchanged. All bookkeeping (`ObservationLedger.pendingKernelEnds`,
`ObservationLedger.unreadableSince`, `LedgerEntry.rosterUnreadableStaleAt`,
`PendingKernelEnd`) lives in `LocalSourceScanner.swift` and dies with the
process. `LifecycleCoordinator`, `LifecycleDriver`, `Reducer`, `Projections`
and `ProjectionPolicy` are untouched.

### 4.0.1 Original proposal (superseded where 4.0 differs)

Implement Option C and Option E together, both inside `SessionSourceKit`:

1. Grok declares `absenceIsAuthoritative = true`; an unbound Grok record that a
   readable roster omits ends 5 min after its `processMissing`, the same
   distance a bound record travels.
2. Any provider whose roster stays unreadable for 60 s marks its unbound,
   store-unidentified entries `stale(recovery)`; the existing 30 min hide and
   4 h end clocks then apply.
3. Point 5 (listed, PID alive, unbound) stays as it is and is pinned by a
   regression test.

No `ProjectionPolicy` value changes. `LifecycleCoordinator` and `Reducer` are
not touched. `state.json` is not touched.

### 4.1 Target behaviour as test assertions (as implemented)

Grid: 30 s ticks, scanner `diff` then `driver.tick` per tick, `base` = t0,
`DeadProbe` unless stated, harness
`Tests/ServerHostTests/B7UnboundRecordEndPathTests.swift`.
"kernel gone" means `ScanResult(sessions: [], rosterReadable: true,
processGoneSessions: [key])`: the roster still lists the entry, the kernel
reports its PID gone.

**T1 Grok unbound, kernel gone from t=60:**

| t | `liveness.assessment` | presentation |
|---|---|---|
| 90 | `.live` | presented, `.turnFinished` |
| 120 | `.staleSuspected(.processMissing, since: 120)` | presented |
| 210 | unchanged | not presented (90 s hide, unchanged) |
| 390 | `.staleSuspected(.processMissing, since: 120)` | not presented |
| 420 | `.ended(.reconciliation, at: 120)`, `closedAt == 120` | `lifecycle == .closed`, not presented |
| 14 550 | still `.ended(.reconciliation, at: 120)` | record present (24 h purge is separate) |

Exactly one scanner `endedByReconciliation`: `source == .localStore`,
`observedAt == base + 120` (C2), ID `local:grok#<id>:kernelGone:<ms of 120>`;
`ledger.pendingKernelEnds` is empty after emission (C3).

**T1b reappearance:** kernel gone for t in 60...270, listed again from t=300
with `phaseAt == t`. Pending end present at 270; t=300 `.live`; pending empty
at 300; `.live` at 900; never ended; no scanner end event.

**T1c roster removed (C1):** Grok roster readable and omits the key from
t=60 (no kernel evidence): stale at 120, hidden at 210, still
`.staleSuspected(.processMissing, since: 120)` at 14 400, ended at 14 550 by
the coordinator's 4 h clock; the scanner emits no end; no pending end ever.
Same replay for provider `codex`: identical.

**T1d bound control:** Grok `pid: 4242, startTimeMicros: 100`, kernel gone
from t=30, `DeadProbe`: as RF-01 (hidden at 180, `.closed` at 420), scanner
emits no end, no pending end. `AliveProbe`: `.live` at 900, never ended.

**T2 Grok unbound, roster unreadable from t=60 (E1, E3):**

| t | `liveness.assessment` | presentation |
|---|---|---|
| 90 | `.live` | presented |
| 120 | `.staleSuspected(.recovery, since: 60)` | presented, `isUnclear`, `staleReason == .recovery` |
| 1 830 | unchanged | presented |
| 1 860 | unchanged | not presented (30 min from the unreadable stamp) |
| 14 460 | `.staleSuspected(.recovery, since: 60)` | not presented |
| 14 490 | `.ended(.reconciliation, at: 14 490)` | `lifecycle == .closed` |

Exactly one `markStale(reason: "recovery")` with `observedAt == base + 60`;
`entries[key].rosterUnreadableStaleAt == base + 60`;
`unreadableSince["grok"] == base + 60`.

**T2b roster readable again and listing the key from t=600:** 570 stale
(recovery), 600 `.live`, `rosterUnreadableStaleAt == nil`, `unreadableSince`
empty, never ended.

**T2c roster readable again from t=600, kernel gone:** 660
`.staleSuspected(.processMissing, since: 660)`; 930 unchanged; 960
`.ended(.reconciliation, at: 660)`.

**T2d bound control:** Grok `pid: 4242`, unreadable roster, `AliveProbe`,
10 800 s: same outcome as RF-01
`testRF01UnreadableRosterDoesNotCloseALiveProcessAfterThreeHours`; no
`markStale`, no pending end.

**T2e store-identified control:** ledger entry unbound, `identifiedKeys`
contains the key: `.live` at 900, no `markStale`, never ended.

**T2f no-ledger provider:** `("gemini-cli", unreadable)` for 600 s: zero
scanner events, no record.

**T3 listed, PID alive, unbound, `.rosterOnly`, no turn edge:** `.live` at
every tick through 10 800; activity `.unknown` and "unklar" at 300; not
presented at 1 830. Kernel gone from 10 830: 10 890
`.staleSuspected(.processMissing, since: 10 890)`; 11 190
`.ended(.reconciliation, at: 10 890)`.

**T4 scanner table tests** (`LocalSourceScannerTests`, "Unbound end paths"
section): pending end created only for kernel-gone, unbound,
non-identified, known keys, with `missingEmittedAt == now`; not for roster
removal; end at exactly `missingEmittedAt + 300` with `>=`, stamped
`observedAt == missingEmittedAt`, deleted on emission; fires even if Grok
removes the dead entry afterwards; waits while the roster is unreadable;
cleared on reappearance; dropped for ended or forgotten keys. Unreadable
grace from the first unreadable scan; mark once, `observedAt ==
unreadableSince`, cleared when the entry is rebuilt; Kimi unbound entries
under an unreadable index byte-for-byte unchanged (E1); oversized roster
starts no clock (E2); bound, identified, ended and forgotten entries are
skipped. `testDisappearanceFromAnUnreadableRosterEmitsNothing` is unchanged.

**T5 adapter tests** (`GrokLocalSourceTests`, all with
`FakeRosterProcessLocator`): dead PID reports `processGoneSessions == [key]`;
empty or unparsable roster reports none; 64 live entries plus a dead 65th
report none (cap); oversized roster is `rosterReadable == false,
rosterOversized == true`; missing roster is not oversized. Adapter-to-scanner:
bound in scan n, locator empty in scan n+1, store identity present, roster lost
afterwards and later kernel gone: no `markStale`, no end, no pending end,
`processMissing` as today.

### 4.2 Non-goals

- No change to `processMissingToStale`, `staleToEndedByReconciliation`,
  `processMissingHideAfter`, `unverifiableStaleToEnded`,
  `unverifiableStaleHideAfter`, `rosterMissingToStale` or any finished clock.
- No change to `LifecycleCoordinator`, `LifecycleDriver`, `Reducer`,
  `Projections`, `state.json` schema.
- The original three-hour B7 incident (2026-09-03) stays open and
  unreproduced; this work closes the characterized end-path gap only.
- Codex, Kimi and Qwen rosters stay non-authoritative until their absence
  semantics are measured live (R5).
- Live acceptance on a real Grok installation by the owner is pending; the
  2026-09-14 live report (bound session, readable roster) is not evidence for
  the unbound paths.
- The Grok `maxSessions = 64` cap and cold-start recovery of unbound records
  keep today's behaviour.

## 5. Files touched in phase B

Production (`SessionSourceKit` plus one snapshot builder):

- `Sources/SessionSourceKit/LocalSessionSource.swift`: `ScanResult.rosterOversized`, `ScanResult.processGoneSessions` (both default to "nothing").
- `Sources/SessionSourceKit/GrokLocalSource.swift`: oversized flag on the unreadable return; `processGone` collected at the `skippedNotRunning` branch inside the capped loop; returned on the readable result.
- `Sources/SessionSourceKit/LocalSourceScanner.swift` (this file holds `LedgerEntry`, `ObservationLedger` and `LocalSourcePolicy`, not `ObservedSession.swift`): `LedgerEntry.rosterUnreadableStaleAt`; `PendingKernelEnd`; `ObservationLedger.pendingKernelEnds`, `.unreadableSince`; `LocalSourcePolicy.authoritativeAbsenceToEnded`, `.authoritativeRosterProviders`; `diff(identifiedKeys:)`; unreadable-clock start in the results pass; E emission in the "keep, decide later" branch; pending-end creation after `processMissing`; owed-end pass; `tag(for:)` comment.
- `Sources/SessionSourceKit/LocalSourceDriver.swift`: `Snapshot.identified` (default empty), passed to `diff`.
- `Sources/ServerHost/ServerHost.swift`: fills `identified` from `record.identity.process != nil`.

Tests:

- `Tests/ServerHostTests/B7UnboundRecordEndPathTests.swift` (replaces the characterization file): T1, T1b, T1c (Grok removed, Codex), T1d, T2, T2b, T2c, T2d, T2e, T2f, T3.
- `Tests/SessionSourceKitTests/LocalSourceScannerTests.swift`: "Unbound end paths" section (T4), added beside the unchanged `testDisappearanceFromAnUnreadableRosterEmitsNothing`.
- `Tests/SessionSourceKitTests/GrokLocalSourceTests.swift`: T5 plus two assertions on `testMissingRosterIsNotEmptyRunning` and `testDeadPIDIsDropped`.
- Unchanged and green: `Tests/ServerHostTests/ReadinessLifecycleEvidenceTests.swift` (RF-01), `LocalSourceDriverTests.swift`, `ClaudeUsageTests.swift` (default argument keeps `Snapshot(known:ended:)` compiling).

Documentation:

- `docs/architecture/session-end-detection.md`: policy table rows, state-machine block for unbound records, "What does not end a session".
- `docs/architecture/adr-016-session-end-detection-policy.md`: amendment 2026-10-05.
- `docs/release/known-limitations.md`: B7 entry (roster-removed unbound Grok records still end after 4 h; removal semantics pending R5).
- `docs/roadmap.md`: B7 paragraph only.
- Not touched on purpose: `docs/release/current-technical-baseline.md` numbers (the Orchestrator records the gate).

## 6. Amendment 2026-10-23: removed-entry leg

Symptom (night run box W3): an unbound Grok record stayed "unklar" after its
terminal closed. The live report of 2026-09-14
(`docs/release/readiness-2026-09-05/grok-terminal-closure-2026-09-14.md`)
shows the shape of a terminal close: the Grok process exits and its roster
entry disappears in the same moment. For an unbound record that shape reached
only the removed branch of C1: `stale(processMissing)` after the roster grace,
hidden 90 s later, but stored as stale for the 4 h unverifiable clock. The
kernel evidence existed and was dropped, because the adapter forgot the
roster's PID together with the entry.

Change: `GrokRosterProcessMemory` keeps, per session id, the PID the readable
roster last listed and the kernel start time that PID had while listed. A
removed entry is reported in `ScanResult.removedProcessGoneSessions` only when
that exact generation no longer runs (no process, or a different start time
after PID reuse). The scanner treats it like `processGoneSessions`: same
pending kernel end, same 5 min `authoritativeAbsenceToEnded`, stamped at the
`processMissing` instant, cancelled by reappearance, never applied to keys the
store holds an identity for.

Late evidence (review finding, same night): when Grok removes the entry
while the process still runs and the process exits after the
`processMissing` mark, the scanner keeps the key in
`ObservationLedger.awaitingKernelEvidence` for
`LocalSourceScanner.lateKernelEvidenceWindow` (10 min, equal to the memory
retention). A kernel report inside that window starts the same 5 min end,
counted from the first scan that carries the evidence and stamped with the
mark's instant, so liveness evidence newer than the mark still outranks it.

What C1 still covers:

- Removal while the recorded generation runs (`/new`, `/resume`, concurrent
  writers): no kernel evidence, 4 h clock. Removal semantics stay an R5 item.
- Entries past `maxSessions`: never examined, never remembered.
- Unreadable roster: no removal statement, memory untouched (E unchanged).
- Cold start: the memory lives in-process only. A monitor that never saw the
  entry listed cannot report its removal; after a restart the record goes
  `stale(recovery)` and shows "unklar" for up to 30 min before it hides.
  Closing that gap needs a persisted or ledger-side notion of "locally
  observed", which this amendment does not add.
- Memory retention (10 min) and cap (128): bookkeeping bounds, not liveness
  clocks; expiry only withdraws the evidence.

Rule 1: the new input is the same kernel statement as the listed leg, bound to
the generation the roster itself attributed to the session. Rule 4: the
identified-key exclusion and the reappearance cancel are unchanged.

Files:

- `Sources/SessionSourceKit/GrokRosterProcessMemory.swift` (new).
- `Sources/SessionSourceKit/GrokLocalSource.swift`: records listed generations,
  reports removed ones.
- `Sources/SessionSourceKit/LocalSessionSource.swift`:
  `ScanResult.removedProcessGoneSessions`.
- `Sources/SessionSourceKit/LocalSourceScanner.swift`: unions both kernel sets.

Tests: `Tests/SessionSourceKitTests/B7GrokTerminalCloseTests.swift` replays the
terminal close through the real adapter, scanner and reducer (red without the
adapter change: still `staleSuspected(processMissing)` at missing + 300 s),
plus PID reuse, removal with a running process, retention, unreadable roster
and the session cap. Live acceptance on a real Grok installation stays open.
