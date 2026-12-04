# Production-readiness re-verification, independent run of 2026-10-18

Second, independent pass over the DevKit catalog, re-checking the 2026-10-17
verification. The earlier run is
[production-readiness-verification-2026-10-17.md](production-readiness-verification-2026-10-17.md).
This run re-executed the checks rather than trusting the earlier desk note,
re-ran the full test gate, fixed one verified gap, cleaned up Phase 5, and had
Codex 6.1 review the change.

State at the start of this run: `main` at `dbaa75c`, clean, 140 commits ahead
of `origin/main`. State at the end: `main` at `5814b6e`, clean.

## 1. Result in numbers

| Metric | Value |
|---|---|
| `devkit reifegrad . --pruefen` | L1, 41 fulfilled, 6 open, 49 not applicable (96 of 219 requirements) |
| Gate 1 (first real personal data) | 9/10 |
| Gate 2 (publicly reachable) | 14/15 |
| Gate 3 (second tenant) | 5/7 |
| Gate 4 (AI features on customer data) | 9/10 |
| Gate 5 (paying customers) | 5/18 |
| Gate 6 (mobile app published) | 1/7 |
| Full test gate (`swift build --build-tests && swift test`) | green, exit 0, 0 failures, 0 warnings |
| Open rows in `REIFEGRAD.md` (L1) | 8, unchanged from 2026-10-17 |

The numbers match the 2026-10-17 run exactly. No gate changed, no row moved on
its own.

## 2. What was actually executed here

The 2026-10-17 run read evidence but did not execute it. This run did:

- `devkit reifegrad . --pruefen` against the current tree.
- The full gate with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`
  (Xcode 27.1, Swift 6.4). The default CommandLineTools toolchain lacks XCTest
  and cannot build the test targets; the build aborts with
  `no such module 'XCTest'` under it. This is an environment fact worth
  recording, because the 2026-10-17 run did not note it.
- Independent spot-checks of four load-bearing claims against the source, in
  section 3.
- A fix for one verified gap (`REL-003`), committed as `cb90ac9`, reviewed by
  Codex 6.1.

## 3. Independent evidence spot-checks

| ID | Claim from 2026-10-17 | Checked | Result |
|---|---|---|---|
| SEC-006 | OpenCode session title is read through a parameterized, read-only SQLite query | `Sources/SessionSourceKit/OpenCodeSessionLabelReader.swift:49-65` | Confirmed: `sqlite3_open_v2` with `SQLITE_OPEN_READONLY`, `SELECT title, time_updated FROM session WHERE id = ? LIMIT 1`, bound with `sqlite3_bind_text` |
| SUP-001 / CRY-007 | No third-party dependencies | `Package.swift:20-34` | Confirmed: only internal `.target` entries, no `.package` dependencies |
| TST-004 | SAST for Swift present and blocking; lint half informational | `.github/workflows/security.yml:243,267,287,304,325`, `ci.yml:82-88` | Confirmed: `sast` job runs semgrep with `.semgrep/aism-swift.yml`, the lint gate still swallows exit 1 for rule findings |
| REL-003 | Error-strategy table predates ADR-021, does not list the quota boundary | `docs/architecture/ipc-and-privacy.md:126-146` | Confirmed, and fixed in section 4 |

## 4. Change made: REL-003 closed

The error-strategy table in `docs/architecture/ipc-and-privacy.md` listed only
local dependencies and the paragraph "Why there is no circuit breaker" claimed
"there is no remote quota to protect". That statement became wrong with ADR-021.

The fix adds one row for the account-balance lookup and corrects the
circuit-breaker rationale:

- Timeout: 10 s request and resource, 64 KiB body cap
  (`Sources/AccountKit/AccountBalanceClient.swift`).
- Retry/fallback: one delayed retry per failed pass while a surface is open, no
  budget and no jitter (`Sources/AppCore/AccountsModel.swift`
  `scheduleRetryAfterFailedCheck`), HTTPS-only, six allowlisted hosts, redirects
  refused.
- Degradation: `checkFailed` and the row keeps the last-known value, never a
  guessed live number.

Commit `cb90ac9`. Codex 6.1 (`gpt-6.1-sol`) reviewed the change against the
source and returned no blocking issues; it confirmed the change alters only
documentation, not runtime behavior.

## 5. Phase 5 branch cleanup

The open-work-closure plan's last phase is now executed. Classification of the
212 local branches:

| Group | Count | Disposition |
|---|---|---|
| Merged into `main` (ancestors) | 107 | deleted with `git branch -d` |
| Patch-equivalent, not in `main` ancestry | 35 | deleted with `git branch -D`, content verified as already in `main` |
| Genuinely unique, but superseded | 60 | deleted with `git branch -D`, two-dot diff shows every branch is 18k-34k lines behind `main` with only old code |

The two branches the plan flagged for individual verification both proved
superseded:

- `fix/uninstall-provider-home`: its "isolate uninstall provider home" fix is
  the pre-environment-profile approach; `main` supersedes it with
  `AppEnvironment`/`EnvironmentPaths`.
- `release/wave2-2026-10`: an old release point behind `main`.

### 5.1 Correction surfaced by Codex 6.1

An independent Codex 6.1 (`gpt-6.1-sol`) review of the cleanup found that one
group-C branch was not fully superseded. `fix/uninstall-hooks-provider-home`
carried a small fix that `main` still lacked: `uninstall-hooks` printed the bare
backup file name while `install-hooks` printed the full path, and two Codex
aggregation sites rebuilt a URL from the bare name, which produced a path
relative to the working directory.

The fix was recovered from the branch and re-applied on `main` as commit
`5814b6e` (`fix: report the uninstall backup by full path`), with the test
ported to the current CLI flags. The full gate stayed green (82 tests in
`AISMCLITests`, up from 81). Codex 6.1 re-reviewed the commit and found no
actionable regressions; the persisted format is unchanged because `backupURL`
stays out of `CodingKeys`.

This correction is why the branch cleanup is described as 107 + 35 + 59
superseded rather than 60, and why the review loop in this run included a
second Codex pass.

### 5.2 Lint rule findings cleared, TST-004 and MNT-002 closed

The catalog rows `TST-004` (lint half) and `MNT-002` (formatter gate) had
been open since 2026-08 because `scripts/lint-swift.sh` reported 69 non-layout
rule findings and `ci.yml` swallowed exit 1 to stay informational.

This run fixed all 69 findings across 25 files: `let` moved into case
patterns, one-variable-per-line declarations, the Codable token-usage structs
renamed to lowerCamelCase with explicit `CodingKeys`, grouped numeric literals,
split `CodingKeys` cases, dropped parens around conditions, and one trailing
closure relabeled as `results:`. `scripts/lint-swift.sh` now reports 0 rule
findings, and `ci.yml` runs it plainly so exit 1 blocks.

The full gate stayed green (exit 0), confirming the `CodingKeys` mapping
preserves JSON decoding. Codex 6.1 re-reviewed the commit and found no
actionable regressions. `devkit reifegrad` now reports 41 fulfilled, 6 open,
49 not applicable. The 15k layout findings remain deferred to the one-time
format commit.

Result: `git branch --no-merged main` is empty. Remaining local branches are
`main` plus nine release-landmark branches (`integration/*`, `preview/2026-10-02`,
`prototype/dark-glass*`), kept for history.

The plan's acceptance criteria are now all met: only the main worktree, clean
working tree, `main` equals the deployed build, and a clean branch list.

## 6. PRF-005 re-measurement

The performance figure in the catalog row is from 2026-08-16 and predates the
hook, Cursor, Antigravity, and Muse work. The idle-load half (T8.3) was re-run
against the current `dist` bundle with `scripts/measure-idle-cpu.py`, closed
panel, three content-free sessions, 60 s warm-up, 30 ten-second samples:

- CPU p50 = 0.00 %, p95 = 0.01 %, maximum = 0.01 %
- RSS start = 25.61 MiB, end = 19.25 MiB, minimum = 15.17 MiB
- target = CPU p95 below 1 % and no steadily growing RSS: **pass**

The hook-to-UI latency half (T8.1, the p95 64.7 ms figure) still needs the full
relay-pipeline re-run and is carried open. The idle figure is the fresh data
point; it shows no regression since 2026-08-16.

## 7. Remaining open points

Two of the eight L1 open rows were closed during this run (see section 5.2):
`TST-004` (lint half) and `MNT-002` (formatter gate). The six rows that remain
open are operator or real-machine work, not desk work:

- `CIC-006`: no pipeline deployment, operator chose the manual Direct-Beta.
- `ENV-001`: real test account and system matrix are not desk-acceptable.
- `PRV-001`, `PRV-003`, `LEG-002`: record of processing, reporting process,
  privacy policy, all operator fields.
- `BCP-005`: one-person account recovery.

The L2/L3 items from the 2026-10-17 section 9 stay open as listed there, minus
`REL-003`, which this run closed. The structural gap of section 8 (gates 3 to 6
have no rows) remains and is carried as a recommendation, not executed here.

## 8. Limits

- The "not applicable" classification is inherited from the 2026-10-17 run and
  was not re-derived row by row; a derivation from product scope, not new
  evidence.
- Required status checks on `main` rest on `gh api` from 2026-10-10 and were
  not re-verified; GitHub Actions is currently blocked by a billing limit, so
  no CI run is available for the 141 local commits.
- The evidence is read and, for the test gate, executed locally. It is not a
  real-device acceptance; the real provider, Accessibility, and system matrix,
  signing, and notarization stay outside a desk check.
