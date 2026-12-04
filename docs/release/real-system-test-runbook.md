# Real-System Test Runbook (Draft)

> **DRAFT for the operator, 2026-10-10.** This runbook orders the manual
> acceptance work that no desk session can do: the R4 navigation matrix, the R5
> provider live matrix, the R6 system matrix, the B7 Grok end path and the B13
> hover rows. It holds no results. Results go to the places named per row.
> Signing and notarization stay deferred release gates
> ([release-checklist.md](release-checklist.md)); this runbook does not script
> them.

## 1. Safety preamble

### 1.1 Two run classes

| Class | Where | Allowed rows |
|---|---|---|
| **S (sandbox)** | any account, isolated launch (1.2) | rows that only read synthetic input: panel, hover, diagnostics, corrupt or newer state, sleep/wake with synthetic sessions. Never Settings → Accounts, the account detail dialog or the usage-limit overview (1.2) |
| **T (test account)** | a separate local macOS user account with the frozen installed bundle | every row that mutates real provider configuration, hooks, Accessibility/TCC grants, login start, data deletion, needs a real provider sign-in, or touches the Keychain or the balance fetch (with a disposable keychain and a fake secret) |

Rules for both classes (from
Codex 13 §3,
safety rules 1 and 9, and the AGENTS.md worker limits):

1. No row runs from a worktree build or a `dist/` build. Class T uses the
   installed, frozen bundle. Class S launches only that installed, frozen
   bundle as well; its bundle identity, `build.json` `sourceRevision` and ZIP
   SHA-256 are recorded in the run header.
2. Without a test account, Class T rows are recorded as `Blocked`, not run on the
   everyday account. The only override of this rule is a recorded owner decision
   (see "Operator decisions" at the end); no agent or Orchestrator message
   replaces it.
3. Freeze the bundle per run: record the ZIP SHA-256 and the `build.json`
   `sourceRevision` (see [packaging guide](../guides/packaging.md)). Any code,
   package or signature change invalidates the run.
4. Record no window titles, paths, session IDs, PIDs, account names or prompt
   text. Record field names and outcomes only.
5. One provider client at a time.
6. Only one AISM instance runs. Check with `pgrep -lf AISessionMonitor` before
   each block; a second instance invalidates the panel rows.

### 1.2 Isolated launch for Class S

**Launch artifact:** only the installed, frozen bundle (`APP` below), recorded
per 1.1 rule 1. Never a worktree or `dist/` build: AGENTS.md (worker limits)
states that a worktree build takes over the Login Item, the Accessibility grant
and the socket of the real installation, and the temp roots below do not
prevent that. Any other copy with the same bundle identity is out of scope for
Class S.

**Not covered by the temp roots:** the login Keychain and the ADR-021 balance
fetch. Account keys are read from the Keychain, which ignores `HOME` and
`CFFIXED_USER_HOME`, and the balance fetch runs whenever a stored key exists and
the usage overview or the settings are open. A Class S run therefore never opens
Settings → Accounts, an account detail dialog or the usage-limit overview in the
panel. Any row that touches the Keychain or the balance fetch is Class T, with a
dedicated disposable keychain and a fake secret; never lock or modify the login
Keychain, item ACLs or real accounts (stop rules of
P2 in the 2026-10-09 plan).
The run header records which keychain was in scope (`login keychain, not
opened` for Class S, or the disposable keychain's role for Class T, never its
path or secret).

Every manual app run in Class S isolates all five roots: temp `HOME`,
`CFFIXED_USER_HOME`, `--socket`, `--provider-home` and `--preferences-suite`.
The app runs the installed provider CLIs with `--version` at start, and these
write side files into `$HOME`, so `HOME` must point into the temp root as well.

> **Interim rule (2026-10-10, Orchestrator):** no run uses
> `--preferences-suite` without a recorded Orchestrator or owner approval. With
> approval, the run uses a unique suite name (below) and ends with the cleanup
> in 1.3. Reason: a suite domain always lands in the real
> `~/Library/Preferences` (1.3), and the pending ENV-E1E2 guard does not exist
> yet. The app refuses sandbox flags without a suite, so every Class S app
> launch falls under this rule. Record the approval in the run header (P8).

Never `export` `HOME`, `CFFIXED_USER_HOME` or `TMPDIR` in the operator's shell.
Scope them to the launched process with `env`, so every later `~`, cleanup and
Class T step in the same shell still resolves to the real home:

```bash
RUN="$(mktemp -d "${TMPDIR:-/tmp}/aism-accept.XXXXXX")"
SUITE="aism.accept.$(basename "$RUN")"         # unique per run; record it in the run header for 1.3
APP="/Applications/AISessionMonitor.app"       # the installed, frozen bundle only
mkdir -p "$RUN/home" "$RUN/providers" "$RUN/tmp"

env HOME="$RUN/home" CFFIXED_USER_HOME="$RUN/home" TMPDIR="$RUN/tmp" \
"$APP/Contents/MacOS/AISessionMonitor" app \
  --socket "$RUN/aism.sock" \
  --state "$RUN/state.json" \
  --settings "$RUN/settings.json" \
  --provider-home "$RUN/providers" \
  --preferences-suite "$SUITE" \
  --legacy-preferences-suite "$SUITE.legacy" \
  --otlp-port 0
```

The bundle executable is `Contents/MacOS/AISessionMonitor`
(`Resources/Info.plist` `CFBundleExecutable`; `scripts/rebuild-and-relaunch-app.sh:67`).
`aism` is the separate SwiftPM CLI product (`Package.swift:14`); the packager
copies that product into the bundle under the bundle name
(`scripts/package-app.sh:210`), so the bundle executable accepts the same
subcommands and flags ([CLI reference](../guides/cli-reference.md)). In this
runbook every CLI call uses the bundle executable of the launch artifact
(`"$APP/Contents/MacOS/AISessionMonitor" <subcommand>`), never an `aism` from
`PATH` or from a build directory, so the run stays bound to the recorded
artifact.
Sandbox flags without a preferences suite end with exit code 2
(`Sources/AppCore/PreferenceWriteSandboxPolicy.swift`). Hook setup writes only
under `--provider-home`.

### 1.3 Preferences suite caveat and cleanup

A `--preferences-suite` domain is **not** isolated by the temp `HOME`. cfprefsd
ignores `HOME` and writes the domain into the real `~/Library/Preferences`
(observed 2026-10-10 during the wave-2 functional check). Every Class S run
therefore ends with an operator cleanup. Quit the app first (menu bar → Quit,
or Ctrl-C in the launch terminal), confirm nothing runs, then delete and verify
both domains:

```bash
pgrep -lf AISessionMonitor                        # expect: no output
defaults delete "$SUITE"
defaults delete "$SUITE.legacy"
defaults read "$SUITE" 2>&1 | head -1          # expect: "... does not exist"
defaults read "$SUITE.legacy" 2>&1 | head -1   # expect: "... does not exist"
```

Leftover suites from earlier agent runs are an operator cleanup as well
(operator decision 2 below). This runbook does not delete them.

### 1.4 Class T preparation

1. Create or reuse the local test account. Sign in to it, not to the everyday
   account.
2. Install the frozen bundle per
   [install-update-uninstall.md](install-update-uninstall.md) and run
   `verify-installed-build.sh` against the manifest.
3. Run every Class T step from a shell whose `HOME` was never changed (no
   `export` from 1.2, no `env` prefix).
4. Before a provider row: copy the provider configuration file into a backup
   directory under a temporary root outside the repository and every worktree,
   for example `BAK="$(mktemp -d "${TMPDIR:-/tmp}/aism-provider-backup.XXXXXX")"`,
   and record only its `shasum -a 256`. **Never place a backup inside the
   repository.** Agents never read its content.
5. Record permission state for Accessibility, Screen Recording and Automation
   separately ([AX test matrix](../guides/ax-test-matrix.md)).

## 2. Order of work

Run the blocks in this order. A red row stops its block; it does not stop
independent blocks.

1. Preconditions (section 3)
2. R6 recovery rows in Class S (section 6.2), only with a recorded approval
   under the interim rule in 1.2
3. B13 hover rows (section 8)
4. R4 navigation matrix, Class T (section 4)
5. R5 provider matrix, Class T (section 5)
6. B7 Grok end path, Class T (section 7)
7. R6 install, login start, VoiceOver, display and Accessibility rows, Class T
   (section 6.1)
8. R6 platform floor on macOS 14.x (section 6.3); R6-16 needs the Class T pass
   of 6.1 on that machine

## 3. Preconditions

| # | Step | Expected | Record in |
|---|---|---|---|
| P1 | `shasum -a 256` of the ZIP, compare with the published `.sha256` | equal | run header of the acceptance file |
| P2 | `./verify-installed-build.sh <app> <build.json>` | `OK:` line | run header |
| P3 | `pgrep -lf AISessionMonitor` | at most the instance under test | run header |
| P4 | permission state AX / Screen Recording / Automation | each recorded on its own | run header |
| P5 | macOS version and hardware class (no serials) | recorded | run header |
| P6 | launch artifact (the installed, frozen bundle) with bundle identity, `sourceRevision`, ZIP SHA-256 | recorded | run header |
| P7 | keychain in scope (Class S: login keychain, not opened; Class T: disposable keychain) | recorded | run header |
| P8 | Class S only: who approved the `--preferences-suite` use and when (interim rule in 1.2), and the unique suite name | approval and name recorded; without an approval the Class S block is `not run` | run header, used for the 1.3 cleanup |

## 4. R4 navigation matrix (Class T)

Source of cases and criteria:
[AX test matrix](../guides/ax-test-matrix.md) (cases 1 to 21) and
R4 plan Task 5.
Pass criterion for the whole block: **zero false activations and zero false
Seen events**. An ambiguous match never activates a window (AGENTS.md rule 4).
A missing host or environment is recorded as `not run`, never as pass.

Tier order:

| Tier | Cases | Expected |
|---|---|---|
| Positive | 1, 2, 14, 18 | jump lands on the session's own window; Seen set only after verified arrival |
| Collision | 3, 4, 15, 16, 19, 20 | no automatic activation; chooser or a clear refusal |
| Cross-host | 13, 17, 21 | no jump into a foreign host |
| Degradation | 9, 10, 11, 12 | a user-facing reason, no activation |
| System surfaces | 5, 6, 7, 8 | per matrix row |

Per case: start the session, trigger the jump from panel and from the menu,
note the outcome. User-facing outcomes the app may show
(`Sources/AppCore/NavigationController.swift`): "Fensterzuordnung veraltet",
"Die Ziel-App läuft nicht mehr", "Aktivierung abgelehnt", "Fenster reagiert
nicht". Each one is acceptable only where the matrix expects a refusal.

Additional rows from the 2026-10-10 wave:

| # | Step | Expected | Record in |
|---|---|---|---|
| R4-A | duplicate session reached through the Window menu route | reported, unverified on a real host: shows "Aktivierung abgelehnt" (wave-2 A7 review, 2026-10-10; Track C task C5 adds it to the register); record what appears and whether any window activated, independent of that report | acceptance file plus Track C register row |
| R4-B | VS Code window chooser with two windows of the same workspace | chooser appears, nothing activates by itself | acceptance file |
| R4-C | context menu opened via the panel (`NSMenu.popUp`) | menu opens at the pointer, no activation | acceptance file |

Record in: a new `docs/release/ax-acceptance-<date>.md` per R4 plan Task 5, one
row per case with tier, host, outcome and `pass` / `fail` / `not run`.

## 5. R5 provider live matrix (Class T)

Source: R5 plan
(ten-step procedure, Task 11, Task 12, gate) and
Codex 13 T4.4
(ten criteria). Order follows
[provider-acceptance-2026-08-16.md](provider-acceptance-2026-08-16.md):

1. Claude Code
2. Codex (hooks and OTel)
3. Qwen
4. Grok, then Kimi
5. further clients once available on the test account

Gemini, Kimi and Mistral stay out of the multi-account instance flow until
their clients are verified; their rows cover session status only.

Per client, the ten steps of R5 plan Tasks 3 to 9 (Claude Code has its own
Task 2 with a settings backup plus SHA-256, a `/hooks` check for 8 entries, the
privacy marker and a rollback diff):

| # | Step | Expected |
|---|---|---|
| 1 | record `<client> --version` and the hook config path from the client's official docs | both recorded |
| 2 | document the payload skeleton with a trivial hook that prints only the sorted key list | key names only, no values |
| 3 | check mapper coverage for every event name from step 2 | a gap stops the row; a mapper test and fix come first (separate code task) |
| 4 | configure the client on `relay --provider <id>`, or `emit` for clients without a compatible hook contract | events reach the app |
| 5 | play the real lifecycle with the minimum event set from Codex 13 T4.3 | observed in `"$APP/Contents/MacOS/AISessionMonitor" status` (bundle executable, not an `aism` from `PATH`) |
| 6 | check the ten common criteria of Codex 13 T4.4 | session ID stable across events; `working` only at real work start |
| 7 | two parallel sessions of the same client | separate rows, distinguishable names |
| 8 | quit the app, trigger an event, start the app | client not blocked; the event survives in the spool and appears exactly once |
| 9 | privacy marker as in Task 2 step 7 | marker in no AISM file and no diagnostics export |
| 10 | record the reached level and check rollback | on failure: `No-Go` with reason, and the product claim is lowered |

Before step 4 back up the client's config into the temporary backup directory
from 1.4 (never inside the repository) and record its SHA-256; after the row
restore it and compare the SHA-256.

Then per client:

- **Task 11:** menu bar, panel and Settings agree on the same status.
- **Task 12:** the privacy boundary as four separate proofs per the plan.

Keychain row (open since the 2026-10-10 wave): **Q1/Q2: is the Claude and the
Codex credential separated per provider root?** The answer stays `unknown`
until a real sign-in on the test account shows it. Steps: sign in through
Terminal with the default root, then with a second root; check in Settings →
Accounts whether each root shows its own account state; hand the Codex session
over between roots. Record the observation, not the account names.

Record in: the acceptance-test register (Track C) and a dated provider
acceptance file next to `provider-acceptance-2026-08-16.md`.

## 6. R6 system matrix

Source: R6 plan,
launch-readiness-2026-10-06.md §4.

### 6.1 Operation and installation (Class T)

| # | Step | Expected |
|---|---|---|
| R6-1 | keyboard only: open panel, move, jump, close | every action reachable |
| R6-2 | VoiceOver: panel, Settings, onboarding preview | every control has a spoken label; focus order is usable |
| R6-3 | two displays, panel on the secondary display | panel opens on the active display, position kept |
| R6-4 | login start on and off | follows the switch after re-login |
| R6-5 | clean install, update, uninstall per [install-update-uninstall.md](install-update-uninstall.md) | each step behaves as the document describes |
| R6-6 | menu-bar glyph on 2x, 3x and a notched display | glyph sharp, not hidden by the notch |
| R6-7 | Settings switches | green state matches the stored setting |
| R6-8 | onboarding permissions | Accessibility stays optional; denial does not block the app |
| R6-12 | Accessibility revoked and granted again (test account only, mutates TCC) | see R4 cases 11 and 12 |

### 6.2 Recovery (Class S allowed, R6 plan Task 7; R6-12 moved to 6.1)

| # | Step | Expected |
|---|---|---|
| R6-9 | restart the app while a session runs | session appears as stale at once, never as safely working |
| R6-10 | sleep and wake | as R6-9, then reconciliation without invented activity |
| R6-11 | host process ended hard (`kill -9`) | session turns stale, then closes per policy |
| R6-13 | corrupt state file (commands: Codex 13 §7, T2.3) | start stays safely empty, notice in the UI and in `"$APP/Contents/MacOS/AISessionMonitor" status` with the same `--socket` and `--state` as the run (not an `aism` from `PATH`) |
| R6-14 | state with a newer schema version | "requires a newer app" notice, file left untouched |
| R6-15 | second host start: while the first instance runs, start the same launch artifact a second time with the identical §1.2 command line: same `RUN`, same `env` prefix, every flag and value unchanged (`--socket`, `--state`, `--settings`, `--provider-home`, both suites, `--otlp-port`) | the second start is refused and the first keeps running. Mechanism in code: an exclusive non-blocking `flock` on `<canonical state path>.lock` (`Sources/ServerHost/ServerHost.swift:175-211`, error `alreadyRunning`); the app then shows "AISessionMonitor läuft bereits" with "Die vorhandene Instanz bleibt aktiv. Es wurde kein zweiter State-Writer gestartet." (`Sources/AppKitUI/AppDelegate.swift:105-113`). Record the text shown and whether the first instance's status still answers. An exit 2 from the sandbox policy (missing suite) is recorded as `not run`, never as a lock pass. **Stop rule:** if the second start is not refused, stop the second process at once, record a P0 finding, treat the run's state as suspect (no further row uses it) and close the block |

Any deviation that produces an unsafe display (for example a safe `working`
after wake) is a P0 finding.

### 6.3 Platform floor

| # | Step | Expected |
|---|---|---|
| R6-16 | full block 6.1 (Class T) and 6.2 on macOS 14.x | same results as on the current macOS |
| R6-17 | host update (macOS minor update) with the app installed | app starts, hooks intact |

The R6 plan Task 8 still names a macOS 13 VM. The floor is macOS 14.0
(`Package.swift`, `Resources/Info.plist`); run on 14.x.

**Deadline note:** the macOS 14 CI job (`.github/workflows/ci.yml`) is a build
and logic proof only, and GitHub retires that runner image on **2026-11-02**.
After that date the only 14.x evidence comes from a real 14.x machine or VM
(operator decision 3).

Record in: a dated system acceptance file next to
`system-acceptance-2026-07-27.md`.

## 7. B7 Grok unbound record end path (Class T)

Source: [B7 end path](../architecture/b7-unbound-record-end-path.md) (§4.2
non-goals) and the procedure template
grok-terminal-closure-2026-09-14.md.

| # | Step | Expected |
|---|---|---|
| B7-1 | start a Grok session, close the terminal tab | session ends or turns stale within the documented bound, never stays working |
| B7-2 | `/new` inside a running Grok session | old record ends, new record appears |
| B7-3 | `/resume` of an earlier session | record resumes, no duplicate |
| B7-4 | long idle (target: the original multi-hour case) | no working status after the bound |

The roster semantics in B7-2 to B7-4 are unmeasured. Record what happens; do not
infer from code. Deleting Grok's own session roster file is not part of this
runbook (it mutates provider data).

Record in: the template file above, plus a known-limitations update by Track C.

## 8. B13 hover (Class S allowed)

Source: open product issues B13,
R6 plan Task 10 (11 rows),
2026-10-09 plan P4.

Precondition: at least two visible sessions, one with a user-set chat label and
one without, and one host with a resolvable window.

| # | Step | Expected |
|---|---|---|
| H1 | pointer rests over a row | card appears with project, chat label if set, window and time |
| H2 | switch to another app and back | hover works again without a click or panel restart |
| H3 | Space switch and back | same as H2 |
| H4 | pointer leaves the row | card disappears, no card stays behind |
| H5 | session with a user-set title | chat line shows exactly that title |
| H6 | session without a set title | no chat line, never the first prompt (a prompt-derived label is a P0 privacy finding) |
| H7 | session without a resolvable window | honest notice instead of an invented window |
| H8 | very long project path | truncated in the middle, card keeps its fixed width |
| H9 | hover on the second display | card on the same screen as the row |
| H10 | hover after sleep and wake | works without panel restart |
| H11 | hover with VoiceOver on | card content readable, focus does not jump |
| H12 | hover over every row type (P4) | no window activates, no Seen event |
| H13 | worst-case card: approval, `100 % übrig`, five-hour reset, account and payer line. **Pending P4/P8/P9:** the account (P8) and payer (P9) lines do not exist in the live app yet; until they land, check the P4 fixture render and record that the live line is absent | 230 pt card stays readable, quota bar keeps full row width, no shrunk text; live run records "account/payer line absent" |
| H14 | pointer stationary over one row through several one-second refreshes (B13) | exactly one current card stays visible, rail-facing edge 8 pt away, no stale predecessor |
| H15 | card that fits neither above nor below the rail (B13) | unverified on a real host: the placement code permits body clipping by design (open-product-issues B13, test `testNeitherSideFitsHangsFromRailEvenWhenBodyClips`); record what appears, the target is a bounded, fully readable card |

Record in: the dated system acceptance file.

## 9. After each block

1. Class S: quit the app, confirm with `pgrep -lf AISessionMonitor` that
   nothing runs, run the cleanup in 1.3 (delete `"$SUITE"` and
   `"$SUITE.legacy"`, verify both with `defaults read <domain> 2>&1 | head -1`,
   expecting "does not exist"), then `rm -rf "$RUN"`.
2. Class T: restore provider configs from the backup directory of 1.4, confirm
   the SHA-256, then remove that directory.
3. Hand results to Track C for the register and known limitations.

## Operator decisions this runbook depends on

See the list in the wave-2 Track F report: test account, suite cleanup,
14.x machine, and whether any R5 row may run on the everyday account. The last
item is the only way to override 1.1 rule 2: until the owner records that
decision, Class T rows without a test account stay `Blocked`.
