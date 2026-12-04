# Release review 2026-10-05

Record of the review of `release/2026-10-03` before its merge to `main`: the
method, the findings, the fixes that landed and what stays open. Current test
counts and the package fingerprint live in
[current-technical-baseline.md](current-technical-baseline.md); the numbers
below describe this review's run.

## 1. Scope and result

- Reviewed: `release/2026-10-03` at `cdfaedd` against `main` at `8ed7606`.
  The branch carried the two 2026-10-02 waves (`8b8463e`, `5d86a27`), the dark
  glass windows (`33778a4`) and three Swift 6.0 and 6.3 compile fixes
  (`8183c55`, `2c9cda9`, `cdfaedd`).
- Merged: PR #61 (head `release/2026-10-05`) by rebase on 2026-10-05; `main`
  now stands at `ea147b1`. The rebase gave every commit a new SHA. This record
  uses the SHAs on `main`; section 8 maps them to the pre-rebase SHAs that
  older documents and commit bodies cite.
- Final suite: 2785 executed, 36 skipped (34 AppKitUI, 2 SessionSourceKit),
  0 failures; `swift build --build-tests` without warnings. The run was taken
  on the review chain head `7668891` (`a7cd667` on `main`). The only later source change,
  `fd173b8`, touches `Sources/LoadHarness/CorrelationExperiment.swift` alone
  and passed the frozen gate before its commit.
- Package fingerprint after the review: `bab764e1`
  (`bab764e18c9cb93ce94f944031162f91a986a9771b80fb1c9e9cb6c7412d5c3a`).
  Before `fd173b8` it was `f7d299e8`; on `cdfaedd` it was `37dbae00`. No
  package was frozen from this source.

## 2. Method

The Orchestrator session split the review into independent dimensions and
gave each one to its own worker session:

- Correctness and privacy against AGENTS.md rules 1, 2 and 4.
- Architecture, persistence, dependencies and test coverage against rules 3,
  5, 6, 7, 10 and 11.
- Documentation consistency against the code and against each other.
- A functional smoke run in a temporary sandbox (section 4).
- Worktree reconciliation: which open worktrees still held work that the
  release branch did not carry. Orchestrator-recorded result: of 38
  pre-release worktrees, 36 were fully represented in `release/2026-10-03`;
  one held the ADR-023 draft (kept), one held hardened `CLILoginRunnerTests`,
  which F4 ported.
- A B7 analysis of the unbound-record end path (section 5).

Each fix had one author session and a reviewer in a second session. The
Orchestrator recorded that every reviewer ran on a different model than the
author; the repository holds only the "Reviewed READY by an independent
session" line of each commit body:

| Change | Author | Reviewer |
|---|---|---|
| F1 to F4 (`f1aad79`) | Opus | Fable |
| Docs alignment (`40747ab`) | Opus | Fable |
| Grok usage, F6 and F7 (`c2a589b`) | Opus | Fable |
| B7 (`157e357`) | Fable | Opus, plus an Opus peer review |
| Docs follow-ups (`a7cd667`) | Sonnet | Opus |
| Baseline (`789da45`) | Sonnet | Fable |
| Swift 6.0 fix (`fd173b8`) | Sonnet | Opus |
| Fingerprint (`ea147b1`) | Haiku | Opus |

The Orchestrator then recorded the review in its core, ran
the frozen gate from `.claude/test-command` (`swift build --build-tests &&
swift test`) and committed. The eight commits from `f1aad79` to `ea147b1`
carry the resulting `Orchestrator-Review` and `Orchestrator-Gate` trailers.
`144ac3c` (PROJECT.yaml) was owner-authorized and gated before the trailers
existed; it is the commit that lets the Orchestrator core gate AISM commits.

## 3. Findings and resolutions

Severity scale: high touches rule 1 or 2 directly,
medium breaks a layer rule, misleads the display or leaves a supported
platform red, low is test robustness or documentation.

| ID | Finding | Severity | Resolution |
|---|---|---|---|
| F1 | UI copy in DomainCore: `AccountSignInState.connectedStatusText` returned German UI strings from `Sources/DomainCore/AccountQuota.swift:90` (rule 3). | Medium | `f1aad79` moves it into `Sources/UIModel/UsageOverview.swift` with unchanged strings; `ConnectedStatusTextTests` pins them. |
| F2 | No tests for `AppModel.liveUsageFacts` and for the rail-dot freeze of the row order (rule 7). | Medium | `f1aad79` adds `Tests/AppCoreTests/AppModelUsageFactsTests.swift` (newest session, provider prefix, max rate limit, no content, `testPointerOverARailDotFreezesTheModelsRowOrderUntilItLeaves`). |
| F3 | `nonisolated(unsafe) let gateStore` at `Sources/AppKitUI/AppDelegate.swift:198`: the guardian's consent gate relied on a comment, not the compiler, to stay on the main actor. | Medium | `f1aad79` makes `IntegrationGuardian.Hooks.mayRepair` and `evaluate` `@MainActor` and drops the `nonisolated(unsafe)` binding. |
| F4 | `CLILoginRunnerTests` could leave an orphaned `login.sh` behind after a failed assertion and read the PID file before the script wrote it. | Low | `f1aad79` ports the hardening: cleanup on every exit path (SIGKILL by PID and `pkill -f` on the script path) and a bounded PID poll. |
| F6 | A Grok rate-limit mark read the present-tense "Erreicht" at any age (`Sources/UIModel/ProviderUsageFacts.swift:54`). | Medium | `c2a589b`: present tense only within the 15-minute hover freshness window (`UsageProviderFacts.rateLimitCurrentWindow`), older marks read "Zuletzt erreicht"; ADR-021 amended; `ProviderRateLimitAgeTests`. |
| F7 | `liveUsageFacts` took totals from the newest sample overall (`Sources/AppCore/AppModel.swift:716`), so a flag-only rate-limit sample stamped at scan time hid the totals. | Medium | `c2a589b`: totals, completeness and cost come from the newest sample that has totals; the rate limit stays the max; `AppModelUsageFactsNewestTests`; six-digit fractional `opened_at` pinned in `GrokOpenedAtParsingTests`. |
| B7 | Unbound Grok records (no process identity) never ended when the roster stayed unreadable, and ended only after 4 h when the roster still listed a dead PID. | High | `157e357`, section 5. |
| D1 | Documentation behind the release branch: README, baseline, provider guide, REIFEGRAD evidence wording, stale branch names and personal paths. | Low | `40747ab`. |
| D2 | Settings window described as fixed-size although it is a resizable dark-glass `NavigationSplitView`; onboarding step title; manual checks did not isolate `HOME`. | Low | `a7cd667` (docs, `scripts/check-current-docs.sh` pins the new contract, AGENTS.md `HOME` and `CFFIXED_USER_HOME` rule). |
| D3 | Baseline numbers and fingerprint behind the chain. | Low | `789da45` (2785 / 36 / 0, fingerprint `f7d299e8`), `ea147b1` (fingerprint `bab764e1` after `fd173b8`). |
| C1 | The macOS 14 CI job (Xcode 16.2, Swift 6.0.3) could not type-check the contexts map closure in `Sources/LoadHarness/CorrelationExperiment.swift` in reasonable time. | Medium | `fd173b8`: explicit closure signature and typed lets, same values and order. |
| I1 | Provenance of the app icon source unrecorded. | Low | `40747ab`: `docs/release/dependency-and-brand-inventory.md` records `Stilbook/AISM-App-Icon.png` as an owner-made brand asset, confirmed by the owner on 2026-10-05. |

F5 is a deliberate non-fix (section 6).

## 4. Smoke run (functional, sandboxed)

The Orchestrator recorded these results from its sandboxed run of the release
branch at `cdfaedd`, in a temporary directory and never against the real
provider configurations. The logs stayed outside the repository.

- Relay events for Claude, Codex and Grok moved a session working, then
  waiting, then done, each state exact.
- Malformed or ambiguous events produced `unknown` or were dropped; none
  surfaced as an exact live state.
- A prompt marker sent through the relay was not found in any persisted file.
- No inet socket was open during the runs.
- The GUI started inside the sandbox.
- At launch the app runs the installed provider CLIs with `--version`
  (`refreshProviderVersions`, `ProviderVersionDetector.detectAll`), and those
  CLIs write side files to `$HOME`. This led to the AGENTS.md rule in
  `a7cd667` that manual checks also point `HOME` and `CFFIXED_USER_HOME` into
  the temp directory.

## 5. B7: unbound Grok records

Full design and test grid:
[b7-unbound-record-end-path.md](../architecture/b7-unbound-record-end-path.md).

**Reproduced gap.** Three characterization tests reproduced it. A record
whose `identity.process` is nil is skipped by `LifecycleDriver.tick`, and the
coordinator ages only stale records. With an unreadable roster the scanner
kept the entry and emitted nothing, so the record stayed `.live` after three
hours and was never swept. With a readable roster that omitted the key, the
record ended only on the 4 h unverifiable clock, against the 5 min promised in
`docs/architecture/session-end-detection.md`.

**Design reviews.** Two independent reviews returned CHANGES and narrowed
the proposal to binding conditions (section 4.0 of the design doc):

- Kernel leg only (C1): Grok reports the keys its roster still lists whose PID
  the kernel no longer runs (`ScanResult.processGoneSessions`). Only those end
  5 min after `processMissing`. Entries Grok removed from its roster keep the
  4 h clock.
- Grok only (E1): `LocalSourcePolicy.authoritativeRosterProviders = ["grok"]`;
  Codex, Kimi and Qwen are unchanged.
- Backdated end (C2, E3): the end is stamped at the `processMissing` emission
  time and the `stale(recovery)` mark at the start of the outage, so
  `Reducer.writeLiveness` drops either when fresher evidence has landed.
- Oversized roster excluded (E2): a roster unreadable because it exceeds
  `maxRosterBytes` starts no clock. Entries past `maxSessions` never count as
  gone.
- Store-identified records excluded (rule 4): keys the store holds a process
  identity for are passed as `identifiedKeys` and skipped by both paths.
- No format change (rule 5): all bookkeeping lives in-memory in
  `LocalSourceScanner.swift`; `LifecycleCoordinator`, `LifecycleDriver`,
  `Reducer`, `Projections` and `state.json` are untouched.

**What is tested.** The characterization tests became the regression
contract in `Tests/ServerHostTests/B7UnboundRecordEndPathTests.swift` (T1 to
T3, including the bound, store-identified, Codex and no-ledger controls), the
"Unbound end paths" section of `LocalSourceScannerTests` and the adapter cases
in `GrokLocalSourceTests`. The code review added the hook-revival race
(`testF1HookRevivalBetweenMissingAndEndDropsTheBackdatedEnd`), the repeat mark
after a readable interlude and the locator-dropout negative control. ADR-016,
session-end-detection.md, known-limitations.md and the roadmap carry the
amendment.

**What stays open.** The original three-hour incident of 2026-09-03 is
unreproduced. Roster-removal semantics and the whole path on a real Grok
installation belong to the R5 live acceptance.

## 6. Deliberate non-fixes

- **F5, PID-reuse guard for Grok usage facts.** The usage overview takes Grok
  facts from every roster entry whose PID is alive, so after PID reuse they
  may describe a dead session. A guard would compare the process start with
  `opened_at`, but whether `opened_at` means process start or session begin is
  unverified on real files, and fitting fixtures to a guess would hide that.
  Requiring the holder binding instead would hide facts wherever the file-open
  lifetime is unproven. Recorded in
  [known-limitations.md](known-limitations.md), pending the owner's R5 check.

## 7. Open items

| Item | Where it is recorded |
|---|---|
| B7 original three-hour incident and live acceptance of the unbound end path (R5) | [b7-unbound-record-end-path.md](../architecture/b7-unbound-record-end-path.md) §4.2, [known-limitations.md](known-limitations.md) |
| F5 PID-reuse guard for Grok usage facts | [known-limitations.md](known-limitations.md) |
| The macOS 14 CI job hangs after `PersistenceTests.BackupRetentionPolicyTests` until its 30-minute timeout (PR #61 run, job "Tests (macOS 14)", 30m16s). Not a required check. | `.github/workflows/ci.yml` (`test-macos14`, `timeout-minutes: 30`); no tracking document yet |
| `PanelHoverLifecycleIntegrationTests.testOwnershipTransferDuringRailAnimationKeepsCardAndPresentsNewOwner` failed in the first CI run of PR #61 at `Tests/AppKitUITests/PanelHoverLifecycleIntegrationTests.swift:363` ("the open card vanished while the rail was animating") and passed in the next run (Orchestrator-recorded) | This record only |
| Stale "not resizable" doc comment and the unused constants `height` and `tabChipHeight` in `Sources/UIModel/SettingsWindowLayout.swift:3-23` | This record only |
| Owner decisions on ADR-023 (follow-up prompt proposal, not on `main`) and CRY-004 | CRY-004: reifegrad-decision-proposals.md; ADR-023: branch `docs/adr-023-follow-up-prompt-proposal` |

## 8. SHA map

The rebase merge rewrote the chain. Older documents and commit bodies,
including the baseline's source-state list, cite the left column.

| Pre-rebase | On `main` | Subject |
|---|---|---|
| `8b8463e` | `3253171` | feat: integrate the 2026-10-02 wave |
| `5d86a27` | `4386670` | feat: integrate the 2026-10-02 readiness wave |
| `33778a4` | `3ad097c` | feat: dark glass settings windows, AISM icons and stable settings reopening |
| `8183c55` | `b8f885a` | fix: name the realpath closure parameter so Swift 6.3 compiles the test |
| `2c9cda9` | `f5cd63e` | fix: resolve the window present closure inside the main-actor initializers |
| `cdfaedd` | `cf41bf6` | test: type the health banner chrome sums per term for Swift 6.0 |
| `e663dfb` | `144ac3c` | chore: add PROJECT.yaml |
| `4716c1c` | `f1aad79` | F1 to F4 |
| `3bffe54` | `40747ab` | D1, I1 |
| `ef51f45` | `c2a589b` | F6, F7 |
| `4a22de1` | `157e357` | B7 |
| `7668891` | `a7cd667` | D2 |
| `0ab0960` | `789da45` | D3 baseline |
| `bcd054a` | `fd173b8` | C1 |
| `7602fba` | `ea147b1` | D3 fingerprint |
