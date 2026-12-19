# Aktuelle technische Baseline (Quellstand 2026-12-19, Doku-Stand 2026-12-19)

Dieses Dokument trennt zwei Stände, die nicht gleichgesetzt werden dürfen:
den aktuell automatisiert geprüften Quellstand und das zuletzt vollständig
gebaute Paket. Historische Abnahmeprotokolle behalten ihre eigenen Revisionen
und Messwerte.

## Aktueller Quellstand

### v0.1.2 local test candidate, build 5 (2026-12-19)

This candidate uses the public v0.1.1 tree as its base. It includes the
provider version cache, overlapping scan fix, session recovery and process checks, window matching
and account-specific usage fixes. The local package targets Apple silicon
and uses ad hoc signing. No GitHub publication or app installation occurred.
Full AppKit and real provider acceptance remain open.

### v0.1.1 pre-release, build 3 (2026-12-12)

The relay checks for a running host before reading session events. Routine
updates share a 30-second write window. Critical transitions retain the
250 ms window. See the [performance report](performance-2026-12-12.md)
for test conditions and delivery limits. Synthetic account tests cover
profile routing. Further sign-ins for Claude, Codex and Grok remain gated.

### Launch-Vorbereitung, Update-Check und Website (2026-12-04)

Auf Basis des letzten `main`-Stands (Paket-Fingerprint
`e9abe9ffc776a70d128bb7cd3677f660ea34624766c2186cb6d870330a3f6634`,
`e99f010b` inkl. OpenCode-Go-API, Meta-Muse-`no_allowance`-Anzeige und
Grok-Build-Erklärung) erweitert `feat/v0.1-public-beta-readiness` Code, Tests,
Skripte und Doku um den manuellen, Ed25519-verifizierten Update-Check
(`Sources/UpdateCheckKit/`, `UpdateCheckController`,
`scripts/sign-update-manifest.swift`, ADR-027), Review-Härtungen in Kern- und
Account-Modulen sowie die statische Download-Website unter `website/` (für
`aisessionmonitor.yannik-h-huber.de` auf Hetzner; Rechtstexte als Entwurf vor
Betreiberfreigabe) sowie die MIT-Open-Source-Umstellung, Host-Migration auf
`aisessionmonitor.yannik-h-huber.de` und englische OSS-Website (`785fe321`).
Der unten eingetragene Paket-Fingerprint
`4ed9560f53758c33e62b4bcf355a4dfc077c0af6a59726696e41c7ac0f828ebf` (öffentlicher
MIT-OSS-Export inkl. SAST-Triage und App-Icon-Asset) und der verifizierte Prüflauf mit **3923** Tests beschreiben diesen
Quellstand; kein neues App-Bundle gebaut. Grok-B7-Live-Prüfung,
Lead-1- sowie reale Host-/Provider-Abnahmen bleiben offen; notarisierter
Direkt-Download bleibt `NO-GO`.

### System completion wave — 2026-11-21

`integrate/system-v1` (on top of `main` at `1d109715`) integrates the four
system-completion packets and their multi-engine review rework (Antigravity
Claude Opus 5.5 across all four departments plus DeepSeek on `core` and
`accounts`):

- **Core, IPC, OTLP and Persistence:** `EventSocketServer` `0x06` delivery ACK
  and bounded socket lifetimes (`P1.4`, `P1.5`, PR #40), future-timestamp
  clamping in `Reducer.clampingFutureEvidence` and monotone `markingAllLiveStale`
  sequence advancement (`P1.7`), typed `RPCRequestID` and Kimi direction scoping
  (`P2.1`), `O_NOFOLLOW | O_NONBLOCK` regular-file checks removing the last
  `directReadBudget` exception (`P2.4`, `P2.6`, `P2.10`), thread-safe single-call
  `open(..., 0o600)` without process-global `umask` races, and finite math in
  `LicenseEvaluator` (`P2.7`).
- **Providers and Local Sources:** Antigravity promoted back to a full usage
  account (`agy acp --login`, `statusLine` bridge in
  `~/.gemini/antigravity-cli/settings.json` writing `<quotaDir>/antigravity.json`
  `0600`, structural `AntigravityLocalSource` over `brain` step metadata and
  subagent links without reading text fields), read-only SQLite
  `OpenCodeLocalSource` for OpenCode and MiMo Code, `MuseLocalSource`
  (`muse sessions --json`) and `MuseUsageQuota` (`muse usage --json`), Kimi
  `wire.jsonl` token usage, `GROK_HOME`-aware `GrokLocalSource` with `lsof`
  process binding, and immediate-parent foreign Claude-hook suppression for
  Cursor and Grok.
- **Accounts, Quotas and Settings (`P7b`, `P8b`):** reachable `"Details"` button
  and persistent sheet banner, `SettingsWindowController` 75 s refresh teardown
  on `willClose`, `AccountHoverQuotaGate`, single-line `CodexQuotaFile` window
  extraction, Keychain-inaccessible visibility for default and organization
  slots (`P7b`), and multi-account instance management (`P8b`) immediately open
  for `.keyOnly` providers and gated on `tokenSeparationVerifiedProviders` for
  `.signInRoot` providers.
- **Hosts, Installers and Isolation (`ENV-001`):** 14 auto-integrated providers
  (adding `ClineHookInstaller`, `DroidHookInstaller`, `MistralVibeHookInstaller`
  and `AntigravityStatusLineInstaller`), 9 host profiles (adding `Windsurf`,
  `Zed`, `iTerm2`, `Ghostty` and `Warp`, with `--reuse-window` restricted to
  verified Electron hosts and bare-vs-full Electron title reconciliation),
  `DevelopmentIsolationGuard` plus `scripts/check-environment-isolation.sh`,
  isolated `ProviderVersionDetector` probes, crash-left Codex OTel withdrawal
  scoped to the default state store, and SHA-pinned GitHub Actions / hardened
  `.gitleaks.toml`.

The fingerprint and **3866-test** run below describe this source tree; no new
app bundle was packaged or relaunched.

### Wave 2 — 2026-10-10

`integration/wave2-2026-10` at `cc3485c` carries the clean base below plus the
wave-2 merges from `ead4158` to `cc3485c`: the navigation A7 follow-ups, the
quota-launcher flake fix, the CI quality gates, account instances, the store
lifecycle tests, the TTY validator and Semgrep fixes, the probe revival cap,
the preferences guard, documentation-only legal, runbook, host-list and
REIFEGRAD records, the ADR-023 decision record and the E1 runtime
environment profile. `main` points at the same commit. The
fingerprint below describes this source; the locally deployed bundle
(`dist/AISessionMonitor.build.json`, source state `clean`) was built from it
and carries the same source fingerprint. That bundle is a local developer
deployment, not a frozen or released candidate.

### Clean base — 2026-10-10

`integration/2026-10-10` merges the session improvement packets onto one line:
P2, P6 and P7 (`feat/dual-method-accounts`, `8ce1cb6`) plus P3
(`fix/navigation-outcome-precision`), P4 (`improve/compact-session-hover`) and
P5 (`fix/provider-background-contracts`, which carries P1) in merge `9b807b4`,
and the P0 baseline record in merge `2b911ee`. Every branch from 2026-10-05 to
2026-10-08 was already contained. The P0 record merge is documentation-only,
so the test run before it measured the same Sources and Tests. The 3264-test
run basis and the fingerprint entry marked "2026-10-10 clean base" below
describe this source, not a built or released bundle; no package was frozen. Acceptance rows that need a packaged candidate
keep citing the frozen-candidate fingerprint.

### Outcome precision (P3, A7 follow-up) — 2026-10-10

P3 and its A7 follow-up change outcome precision and feedback, not navigation
itself; no reproduced wrong-target defect was fixed. Changed label meanings in
the navigation outcome log (no new persisted class, no format change):

- `verificationTimedOut` no longer covers "right app in front, focused window
  not observable"; that is `unverifiable`. A frontmost app that cannot be
  observed at all is recorded as `unverifiable` too, no longer
  `wrongAppInFront`, but with its own message ("Sprung nicht bestätigt –
  Vordergrund nicht lesbar", with retry): nobody observed the app in front.
- Two Window-menu items with the exact target title are `ambiguous` (feedback
  "Mehrere Fenster passen – gleicher Fenstertitel", no retry). The menu walk
  no longer stops at the first two folder-name hits; it continues within its
  depth and deadline budget until two exact items are proven or the menu ends,
  and an unreadable item does not stop it from searching below that item. On
  both the folder walk and the window pick, a proven exact duplicate is
  reported as `ambiguous` first, also when the budget ran out; otherwise a
  passed deadline is a timeout, and a walk that could not read every item
  presses nothing, even with a single exact match. The press decision no
  longer depends on menu order; whether an unfinished walk reads as a timeout
  or as not found still depends on how far it got. Items that share only the
  folder name, no match and an unreadable menu stay `raiseFailed`.
- A window token Accessibility no longer knows is `staleBinding` ("Fensterzuordnung
  veraltet", with retry), no longer `raiseFailed`. That includes a token for
  which the Window-menu route finds no remembered title.
- `raiseFailed` still absorbs cancelled attempts, a missing AX value and the
  fallback reason behind an ambiguity.
- For a live Terminal tab, the tab channel's answer wins over a lost
  Accessibility grant, a duplicate title or a stale token reported by the
  window-precision fallback after it.

Known pre-existing limit: the Accessibility channel activates the target app
before it walks the Window menu. On a refusal nothing is pressed and the
previously frontmost app is restored when it is still safe to do so, but the
app itself was briefly brought forward. The real-host matrix and the P3
reproduction row stay open.

### Release branch — 2026-10-03

`release/2026-10-03` carries everything below plus the dark glass windows of
commit `33778a4` (2026-10-03): settings, onboarding and diagnostics are dark
glass windows while the panel keeps its matte surface, the app icon is built
from `Stilbook/AISM-App-Icon.png` (the menu-bar glyph, first cropped from it,
is drawn in code since 2026-10-06), and settings,
onboarding and diagnostics each reopen as one window on the current Space.
Three compile fixes for Swift 6.0 and 6.3 follow it (`8183c55`, `2c9cda9`,
`cdfaedd`). The count and fingerprint below describe this source; no package
was frozen.

### Readiness wave — 2026-10-02

Committed on 2026-10-03 as `8b8463e` and `5d86a27` and carried by
`release/2026-10-03`: the sign-in and usage-limit fixes (MiMo login in the
home directory, honest sign-in evidence, cards for connected accounts without
a quota, Abmelden), the Swift 6.4 packaging fix, the security PR suite, the
boundary sweeps, the control inventory for every surface, `aism doctor`, the
session cap, the migration matrix with downgrade preservation, the
diagnostics export and the OTLP receiver hardening. Contents and owner
decisions: [readiness-wave-2026-10-02.md](readiness-wave-2026-10-02.md).

### Main merge — 2026-10-01

`main` now carries the settings and usage redesign, the stable relay copy,
the background shell command signal (ADR-022), MiMo Code through the
OpenCode family, the corrected Codex hook events (`Interrupt` instead of the
dead `PostToolUseFailure`) and the desk-work pass of 26 September with its
review fixes. Full suite on the merged source: **2278 tests, 35 skips, 0
failures, 0 warnings**, locally and on CI (PR #58). The installed app is a
local-signing package of `5e0b9e9` from this line; no new frozen candidate
was cut, so the package fingerprint below describes the source, not a
released bundle.

### Observed-only harness providers — 2026-09-21

`scripts/provider-acceptance-harness.py` accepts `claude-code`, `kimi-code`
and `opencode` only with `--observe-pid`. Native launch of those ids stays
refused. Codex/Qwen headless and Grok one-shot gates are unchanged. This is
tooling; the running G5 bundle (`946c070`, fingerprint `8b684c91…`) was not
rebuilt. Python harness tests: 30 passed. Swift suite unchanged: **2,025 /
33 / 0**.

### Observed-only harness providers extended — 2026-10-15

`scripts/provider-acceptance-harness.py` additionally accepts `muse-code`,
`cursor`, `antigravity` and `gemini-cli`, each only with `--observe-pid`; native
launch of those ids stays refused. The config snapshot now also covers
`.cursor/hooks.json`, `.config/muse/settings.json`, `.gemini/config/hooks.json`
and the OpenCode plugin file, so `configuration.preserved` checks them instead
of passing vacuously. Python harness tests: 39 passed. Swift suite unchanged.

### Frozen local candidate — 2026-09-21

Source, `dist/` bundle and the running GUI now share one identity. Packaged
with `AISM_VERIFICATION_RUN=1` via `scripts/rebuild-and-relaunch-app.sh`.
Live state compatibility reported `readable` / schema 6 before the swap.
The September 6 bundle (`da3b4b2`, fingerprint `072092fd…`) is retired for
new G6/G7 acceptance. `/Applications` was not replaced.

- Source revision: `946c070e27d14b91a1e37b1d032f12cd1aced5b1`
- Source state: **clean**
- Source fingerprint: `8b684c9180edc70ab46d69919d7b42f9d9f24dbf665fa75db169b203111125df`
- Signing: **adhoc** (verification run; Developer-ID unreachable)
- Version/build/channel: `0.1.0` (1), Direct-Beta, arm64 + x86_64
- Executable SHA-256: `6df7d1ebc30493c9fd9dac35c683a1d922b9ba5976fd4c4f213efb3f80cdc6ec`
- Relay SHA-256: `72c68496fe2a1f49fa70a6614768ac95ccaea88c2113567169ce0074a9ba3aa2`
- ZIP SHA-256: `b0190aad6ccb9d746d4a1baa6556b1f779cef4d82c5b5ee7e4a61b65210c362f`
- Running: `dist/AISessionMonitor.app`, one instance, socket self-test `ok`
- Repo-suite gate: **2,025 tests, 33 skipped, zero failures**, 111.106 s,
  no build warnings
- Scratch-path full suite listed 23 assertion failures, all in
  `PanelHoverLifecycleIntegrationTests`, counting leftover 240-pt windows
  from earlier AppKit tests in the same process. The same 16 cases pass in
  isolation (9.363 s). Not a product defect; not used as a packaging fail.

This is not a public RC. G6/G7 and R6 due-again rows must cite this
fingerprint. Source commits after `946c070` are not this package. Do not
treat a later `HEAD` as the frozen candidate until this section is replaced
with a new packaged fingerprint and a suite run on that tree.

### Session deletion covers diagnostic logs — 2026-09-21

“Sessiondaten löschen” now removes the exact basenames
`integration-audit.json`, `fusion-shadow.json`, `fusion-shadow-codex.json`
and `navigation-outcomes.json` when they are regular files next to
`state.json`. Symlinks, panel position, quota, hooks and preferences stay.
Full suite: **2,025 tests, 33 skipped, zero failures**, no build warnings,
113.568 s XCTest wall time. The running app bundle has not been replaced.

### Board legend reachability (B11) — 2026-09-21

`bereit` is unreachable on the visible board: production writers of `.idle`
are only session start and first local observation, and never-used idle is
hidden. Prompted leftover idle now projects as `fertig`. The legend drops
`.idle`. Menu-bar badges follow the same mapping. Review follow-up
(2026-09-23): prompted idle also reads `fertig` in the row text and rests,
ages to `inaktiv` and hides on the finished-turn clocks, instead of staying
a fresh finish indefinitely. Full suite: **2,024 tests,
33 skipped, zero failures**, no build warnings, 145.245 s XCTest wall time.
The running app bundle has not been replaced.

### Grok hook backup isolation — 2026-09-21

Grok repairs no longer write `aism-backup-*.json` into `~/.grok/hooks/`. Future
copies go to a private sibling `aism-hook-backups` (0700 / 0600). An unsafe
archive refuses the repair and leaves the active file unchanged. Retention
stays five regular managed copies; foreign hook JSON and uninstall of the
active file are unchanged. Historical adjacent copies are not moved by
`reconcile`. The running app bundle has not been replaced.

Full suite: **2,019 tests, 33 skipped, zero failures**, no build warnings,
130.625 s XCTest wall time.

### Provider remediation E2/E3 — 2026-09-15

OpenCode outcomes are correlated to native chat turns; standalone user-message
replays cannot reset them. Idle cannot turn failure/abort into success, and
uncorrelated outcomes remain unknown. Future plugin backups live outside the
autoload directory. Historical duplicate migration remains open.

Re-check 2026-11-10 on `main` at `a6d180d` (T-009): the PA-02 replay in
`OpenCodePluginEventSequenceTests`, reconstructed from the report, passes with
four copies of the current v5 plugin for four abort shapes and fails when idle
may send `Stop` unconditionally. The recorded run had pre-v5 copies, whose idle
sends `Stop` unconditionally. Any pre-v5 copy left in the autoload directory
still yields the symptom, so PA-02 stays open with the historical duplicate
migration. The live OpenCode repeat stays open.

Client presence discovery no longer executes version probes or mistakes
configuration remnants for an installed client. It recognizes Cline CLI and
stable versioned Cline/Roo/Kilo extension directories. Prerelease footprints
remain unsupported pending installation evidence.

Luna independently reviewed each correction and Astra verified the actual
diffs and full suite: **2,014 tests, 33 skipped, zero failures**, no build
warnings. The separately reviewed headless closure harness passes **17 Python
tests**. These counts do not establish native provider or UI acceptance; see
the execution record.
The running app bundle has not been replaced.

### Provider remediation E1 — 2026-09-15

Local roster refreshes no longer clear established process loss for a bound
PID/start-time identity. The reducer preserves both legacy liveness and the
fusion ledger while allowing fresh process confirmation and stronger hooks.
The persistent-finished-roster counterexample failed before the correction;
the corrected source passes the focused controls and full suite. Luna reviewed
the implementation and Astra verified the result. See the
execution record.
This is deterministic source acceptance only: real Codex/Qwen shutdown repeats
and the remaining native-provider work are open. No replacement bundle was built or launched.

Re-check 2026-11-10 (T-009, `main` sources at `a6d180d`, run on
`fix/t009-pa01` at `8d87f3e`): the PA-01 process-death sweep in
`ReadinessLifecycleEvidenceTests` reproduced a related PA-01 path in source.
The real adapters drop an exited entry from the roster minutes after the
failed probe, and the reducer wrote the scanner's grace-delayed
`processMissing` with a new since, which restarted the hide and end clocks
(16 of 72 cases red: rows hidden on time, shown again from 90 s to 150 s
after the hide bound in the idle shape and from 150 s to 210 s in the
relaunch shape, and closed 180 s and 240 s after the end bound). The
reducer now keeps an established `processMissing` since; the sweep over 18
shapes, both providers and both tick orders passes, and 36 of 72 cases fail
when the local-store guard is mutated out. The live shutdown repeats stay
open.

### Provider recognition acceptance — 2026-09-14

The catalog-wide acceptance report
records seven real clients and shared contracts for all 19 catalog entries.
The expanded tests pass, but live acceptance fails: Codex/Qwen repeatedly
reset process-missing staleness after exit; OpenCode turns real abort/error
sequences into completion; Cline has no automatic session evidence. Grok
recognition differs between interactive and one-shot modes. Qwen, GLM and
DeepSeek model identities were observed through Qwen/OpenCode; the DeepSeek
inference itself failed. Unavailable clients remain unaccepted. Production
sources and the bundle fingerprint were unchanged at that checkpoint. Its
test/documentation evidence is now committed with the E1 execution checkpoint.

The September 14 remediation plan (internal planning archive)
routes these findings into regression-first work packages for all 19 entries.
Its execution progress is recorded above; real acceptance remains open. R5
links to it as the current execution addendum.

### Grok terminal-closure follow-up — 2026-09-14

At that checkpoint, the package fingerprint and manifest matched the September 6 local bundle.
A new real Grok 1.0.24 session completed one tool-free turn in Apple Terminal;
closing its owned window removed the provider process and readable roster
entry. The existing lifecycle policy made the session process-missing stale
and removed it from the visible projection; its stored lifecycle then ended
by reconciliation. The dated live report
records observations and timing limitations. B7's original three-hour incident
remains unreproduced; on 2026-11-10 a deterministic sweep over seven close
shapes on `main` at `a6d180d` did not reproduce it either
(`B7UnboundRecordEndPathTests`). There is no production source, timer, signing or provider
configuration change, and no wider provider/host or public-release approval.

### Readiness implementation — 2026-09-06

The stepwise implementation record
documents fixes for ordered process identity (schema V6), verified Grok/Qwen
file-holder binding, status-line command preservation, bounded hover scrolling
and current-document contradictions. RF-01 adds composed recovery controls
without guessing a timer fix for B7. RF-05 retains the shadow default. Each
finding received a completed Grok 4.6 review with adjudicated feedback.

The ten expected failures from the September 5 investigation have been
replaced by ordinary passing contracts in their respective focused tests.
Final consolidated results are recorded below and in the
verification follow-up.
Historical Fable 5.1 evidence and the initial counterexamples remain dated.

Source status: **committed and rebuilt locally**, source
`da3b4b2efda83076776427d1c0323bcb84ab223d`. The original clean-package/docs
gate passed after the commit. The universal bundle was rebuilt with the
existing local signature, verified and restarted from `dist` on September 6.
The production state migrated from V5 to V6 with an automatic V5 backup.
Eight synthetic lifecycle transitions were verified in a separate native UI
instance of the same bundle; final production self-tests passed three times.
The separate Applications copy is older and does not match this manifest.
See the live restart report
for exact evidence, incomplete hover checks and launch-path limits. This is
not a frozen public release candidate. Real provider/host, keyboard/VoiceOver,
performance/platform and distribution gates remain open; see the
go-live matrix.

- Paket-Fingerprint: `0a33366fa969b57b1f24f75df3603920ddf508f9c8e086dce863eeb67c9c1716`
  (v0.1.2 build 5, local candidate).
- Previous Paket-Fingerprint `50d6d360f610e0fc7167cff9c521d8b85a92f3d4087046ac4ce3861e2b6423a1`
  (v0.1.1 build 3, public source tree).
- Previous Paket-Fingerprint `4ed9560f53758c33e62b4bcf355a4dfc077c0af6a59726696e41c7ac0f828ebf`
  (Public MIT OSS export on `main` after Semgrep SAST triage annotations in `AppDelegate.swift` and `UpdateCheckClient.swift`, `XCTUnwrap` test hardening, and adding `Stilbook/AISM-App-Icon.png` for DMG packaging; source content only.)
- Previous Paket-Fingerprint `0a2a9ac0c4e6f9737c0f485c562e6b28f7c6f3a7c544e2a89a34a727fa3ad3c6`
  (Public MIT OSS export on `main`: `LicensingKit` retired, website v0.1.0 Build 2 signed manifest and verification tests, host migration to `aisessionmonitor.yannik-h-huber.de`, English OSS website and doc cleanup; source content only.)
- Previous Paket-Fingerprint `403c5ce9017affde7ee98c2d8e5bb6719c2faefed56ee17092d623d45716ea80`
  (`feat/v0.1-public-beta-readiness` at `785fe321`: MIT license migration, host migration to `aisessionmonitor.yannik-h-huber.de`, English OSS website and doc cleanup; source content only, no app bundle rebuilt.)
- Previous Paket-Fingerprint `16545a5473ca8b47f7684454300b37272929c5187e5b063c7d88f5e7669802ea`
  (`feat/v0.1-public-beta-readiness` at `f5aa2ad0`: embedded Ed25519 release update public key in `UpdateChecker.releasePublicKeyBase64`, bumped `APP_BUILD=2` and website Build 2 metadata; source content only, no app bundle rebuilt.)
- Previous Paket-Fingerprint `964d194e5a417d7cf42a88147b444afe25f21245bcb8b4f3ddd6e8fbdf23b40a`
  (`feat/v0.1-public-beta-readiness` at `d4d8fbfc`: core/account review hardenings, manual Ed25519-verified update check ADR-027, manifest signing script, and static v0.1 beta website; source content only, no app bundle rebuilt.)
- Previous Paket-Fingerprint `e9abe9ffc776a70d128bb7cd3677f660ea34624766c2186cb6d870330a3f6634`
  (`main` after OpenCode Go official usage API `GET https://opencode.ai/inference/go/v1/usage`, Meta Muse explicit `no_allowance` handling, and Grok Build honest explanation + non-invocation guard; source content only.)
- Previous Paket-Fingerprint `dd3d033c73435f452663ed6eea6b166162209cad4e2c5e0e1da5db21b0e51e45`
  (`main` after Keychain authorization re-save, Terminal subcommand auto-run, and omitting dropped accounts without leftover keys from Settings; source content only.)
- Previous Paket-Fingerprint `f9142663cd733ec7698b8d4dc6e78427a8d075ea36cb97e39e0e8450527cf03a`
  (`main` after compact Settings window 680x500, Usage Overview hiding uncheckable accounts without readings, and direct visibility for all catalog providers in Settings; source content only.)
- Previous Paket-Fingerprint `590b54ca3a323c5c1e64ed0e927f9574647b1a742fb8d41983833c34f616755b`
  (`fix/core-signals-navigation-signin` after second-model review fix on top of `8dc35955`: Antigravity CLI limits, Claude ESC marker, sign-ins kept through failed checks, `antigravitySignInSeenAtByID` cleared in `clearPerInstanceState`; source content only.)
- Previous Paket-Fingerprint `0939af2a82d478ceeebe3b5657bc36d11471eb152df4790c10e965520b04ef27`
  (`main` after wiring Antigravity `.gemini/oauth_creds.json` presence check and usage overview hint; source content only.)
- Previous Paket-Fingerprint `59d086a728fec34122b4e304b05b9762c888e3bbcdf13d0d9f766c8547afbf50`
  (`main` after Cursor `cursor-agent` + Team Spend API, OpenCode `auth login`/`list`, and uninstalled `terminalCLI` grouping cleanup; source content only.)
- Previous Paket-Fingerprint `1585a43697f242a8de87d474fa19ef743eea07feb8f7b87470c028773a3e0465`
  (`integrate/system-v1` on top of `main` at `1d109715`: the four
  system-completion departments plus multi-engine cold-review rework; source
  content only, no bundle was rebuilt or relaunched from it.)
- Previous Paket-Fingerprint `b6f051b7bf4458332b3bcf8146fcf363bd9a7e9e80a138c4e7656e1d0ac7ec87`
  (`fix/t009-pa01` at `8d87f3e`, the B7 commit on `main` `a6d180d`, plus the
  change that the commit carrying this line makes: a later `processMissing`
  keeps an established `processMissing` since in `Reducer`.) The previous
  fingerprint `7e9d073874b7b839dcdef7fe4154dad8b6828e5743daac606f055dc3b5057b4b`
  described `main` at `a6d180d`.
- Previous Paket-Fingerprint `6ce8ca6a792964517112a380f334dc34129c988192f7b5a49008ba0dd3811513`
  (`integrate/hardening-to-main` at `1bccc86`, the merge of `main` at
  `f7b3e46` into `integrate/security-hardening` at `2ac50e7`; source content
  only, no bundle was rebuilt or relaunched from it.)
- Previous Paket-Fingerprint `f335f4ec949df7bf6584bc29b72635d6e44614172933da0725fea3968d896c18`
  (`integrate/security-hardening` with the commit that carries this line,
  the cold re-review of `e8c13f1`: every start deletes a token file a
  crash left behind right after it takes the state lock, before any bind,
  and the receiver's `stop()` asserts it never runs on the receiver queue;
  source content only, no bundle was rebuilt or relaunched from it.)
- Previous Paket-Fingerprint `f02f257615c0f2b975a888ecbe2216cd76adca48871602a59c7835ce2219ba93`
  (`integrate/security-hardening` at `e8c13f1`,
  the closing review of the integrated range `edcc43e..9bfd017`: the OTLP
  receiver's `stop()` closes requests still in flight, `aism serve`
  withdraws block and token when its listener fails after ready, and a bind
  failure after a crash deletes the stale token file and takes the stale
  block out; source content only, no bundle was rebuilt or relaunched from
  it.)
- Previous Paket-Fingerprint `186d702f8cbaf8ac491243da544b692cb0f54d4fb082a47d229d2c19330f9e9b`
  (`integrate/security-hardening` at `9bfd017`, cherry-picked from
  `fix/security-hardening-p0-p1` at `7550077`, the second closing review of the 2026-11-09 security audit: Codex
  `hooks.json` is written owner-only through a dotfile link like
  `config.toml`, a mode repair spends no automatic write budget, and a write
  target AISM refuses reports `unsafePermissions` instead of
  `unreadableConfiguration`; source content only, no bundle was rebuilt or
  relaunched from it.)
- Previous Paket-Fingerprint `caf058d07194220249ffde32d92b238eed4e2b0f2350c20d8bc420a54e6168c1`
  (`fix/security-hardening-p0-p1` at `f6a09ad`, after the first closing
  review of phase P1: a full table evicts the oldest connection still
  waiting for its headers, provider files are written owner-only through a
  dotfile link, and a mode repair reports `configured`; source content only.)
- Previous Paket-Fingerprint `4b115dd25c77a41581547cc4a68b0fce2bea4d366449de68f28edc5842094b22`
  (`fix/security-hardening-p0-p1` at `7dda023`, phase P1 of the 2026-11-09
  security audit: the Codex `[otel]` block and its token live exactly as long
  as one bound receiver, every Codex reconcile keeps `~/.codex`,
  `config.toml` and `hooks.json` owner-only, the OTLP receiver caps
  connections and enforces header and connection deadlines before
  authentication, and the token file is created with mode 0600 before it
  holds the value; source content only.)
- Previous Paket-Fingerprint `8ff88d6798c3f993fa7d01ba4d7f78e1d9c92401dbb514478dea92589830d44b`
  (`fix/security-hardening-p0-p1` at `cd1465e`, phase P0 of the 2026-11-09
  security audit: the Antigravity relay answers `{}` for every event except
  PreToolUse and Stop, `KeychainSecretStore.setSecret` replaces an item
  instead of updating it, and the editor launcher and the hook and OTLP
  receivers accept only an absolute workspace path; source content only, no
  bundle was rebuilt or relaunched from it.)
- Previous Paket-Fingerprint `f4188f348b303becb3a5c0a837cff9b80760ba5b65e8238c8165f122b7822680`
  (`fix/wave2-review-leftovers` at `393bfa1`, merged to `main` as `f7b3e46`: the preferences file store
  holds a directory `flock` across load, modify, replace; the interactive
  Keychain read runs off the main actor, a repeat click while its prompt is
  open asks nothing, refresh passes and rechecks wait for the prompt's
  answer and key actions are refused meanwhile; source content only, no
  bundle was rebuilt or relaunched from it.)
- Previous Paket-Fingerprint `a5bd2b2de9a373467674a80cd6e128055f7eefb4bd95e8fe699a63eb8abe4b71`
  (`fix/wave2-review-leftovers` at `d0002c3`, before the prompt gate for
  refresh passes and key actions; source content only.)
- Previous Paket-Fingerprint `eeb7f9e325f5c9881c3f7487b8ac21e61b5b55aed23d16e1d0f245c4d5a24b37`
  (`fix/strict-swift-lint-in-local-gate` with the commit that carries this
  line: `swift-format` layout fixes in `Sources/AccountKit` and
  `Sources/AppKitUI` so the strict lint in CI passes again; whitespace and
  line breaks only, source content only.)
- Previous Paket-Fingerprint `4e44fc5ce18da0f116be6454f093501dbc9223a8d1113af4cd1b285318a3f8be`
  (`fix/editor-launcher-test-without-running-editor` at `4b0c31a`: `EditorCLIChannel.bundleLauncher` resolves the launcher
  from a given bundle URL in a separate internal helper, so its test no longer
  needs a running editor; behavior unchanged, source content only.)
- Previous Paket-Fingerprint `04cdfebb019c2c292ce8ae25071160f1ddd91bf5be462f843c7ab5b3a8bafd5a`
  (`release/v0.1-prep` at `941d4f6`: the in-app
  support link opens an e-mail address instead of the repository, and the
  network-boundary tests pin it; source content only, no bundle was rebuilt
  or relaunched from it and nothing was frozen.)
- Previous Paket-Fingerprint `a5d26c7d03daf7ea28d78f632074c25c1597214ba7679bc0dd697d97efe21a79`
  (`release/v0.1-prep` at `e679e9e`: the in-app privacy texts in
  `Sources/AppKitUI` name every network path, and
  `scripts/test-verify-installed-build.sh` points to the DMG; source content
  only.)
- Previous Paket-Fingerprint `b971bb0b827e2c9b77d71f309a64cdaf0e65c35b90418ae21a1076221889f7c2`
  (`release/v0.1-prep` at `7911f3f`: that commit moved the default DevKit
  catalog path to `~/Developer/Anwendungen/Orchestrator` in
  `scripts/collect-readiness-plan-ids.py` and
  `scripts/test-collect-readiness-plan-ids.sh` without updating this line, so
  `scripts/check-current-docs.sh` failed on the fingerprint until 2026-11-03;
  no Swift source changed, source content only, no bundle was rebuilt or
  relaunched from it and nothing was frozen.)
- Previous Paket-Fingerprint `fa6307c2a6ecf17921911212ad1a09a5c2ab9d0338ce9faebab9d8840a2726b0`
  (`release/v0.1-prep` after the W9 test-gap commit `4573b46`: the fingerprint covers
  all of `scripts/`, so the new mounted-image case in
  `scripts/test-fresh-machine-check.sh` and `CFFIXED_USER_HOME` in
  `scripts/measure-idle-cpu.py` changed it; no Swift source changed; source content only,
  no bundle was rebuilt or relaunched from it and nothing was frozen)
- Previous package fingerprint, also in the ad-hoc DMG of the
  [RC dry run](v0.1-rc-dry-run-2026-10-24.md) at `b319e40`:
  `a61afae98043df488d7626b795fff6f909addb97d0028893f4d4a98be5d15164`
  (`release/v0.1-prep` at `f7de0d0` after the 2026-10-23 night run plus the
  W7 neutral-path comment in `Sources/SessionSourceKit/GrokLocalSource.swift`:
  Session Deck removed, browser-first sign-in, ad-hoc DMG pipeline, fresh-Mac
  sandbox check, Grok B7 fix; source content only, no bundle was rebuilt or relaunched
  from it and nothing was frozen)
- Previous package fingerprint (`main` at `836f4ec` after the provider wave
  and the October closure fixes; local deployment only, rebuilt and relaunched
  on 2026-10-17 with a passing self-test, not a frozen candidate):
  `0ba94a83bb4c73421330554b0b8d63d8ca9e47e8addb7b613dce5d9e8b302362`
- Previous package fingerprint (provider-integration wave at `484aa27`; source
  content only, no bundle was rebuilt from it and nothing was frozen):
  `6b11b710ec50a011284eef11d6a3be2d16b45b06963ea7f7cddb1c82bc90d9b1`
- Previous package fingerprint (wave 2 at `cc3485c`; local deployment only, not
  a frozen candidate):
  `8c6774676f07d066cd4547e13141ea3cf6b29287c5048fe02b83c6d5d1ee2fec`
- Previous package fingerprint (2026-10-10 clean base, source content only):
  `847c0721db1e7f24ef203b381921df9474107317a1f1e8ca6fe61f400250df6b`
- Previous package fingerprint (before the 2026-10-10 clean base):
  `7cbaebfe80bda4f00b2f4e79f0e26a4371addcb638ffae738dbcd4d56be66e83`
- Previous package fingerprint (main `08408a0`, before the 2026-10-06 integration branch):
  `611973d33ed6f6dadae58e4d352a9f2442d3b9c325dd28519a1f56bbcbc1a9ab`
- Previous package fingerprint (main `ea147b1`, before the menu-bar icon fix):
  `bab764e18c9cb93ce94f944031162f91a986a9771b80fb1c9e9cb6c7412d5c3a`
- Previous package fingerprint (chain head `789da45`, before the Swift 6.0 load-harness typing fix `fd173b8`):
  `f7d299e8c6fb56b65b941e0be5b631d062aff6c8a890841aee92038045480997`
- Previous package fingerprint (release/2026-10-03 at `cdfaedd`, before the 2026-10-05 chain):
  `37dbae0050c579a5a32a44649964a894731db76c0a15fff4d07989be3cb010c7`
- Previous package fingerprint (before the 2026-10-03 dark glass windows):
  `9754cc7d9ee1e50e93fb1161bd863702597c33a8f91febe5163b3750c7f04ce6`
- Previous package fingerprint (before the 2026-10-02 readiness wave):
  `8ea4f475a0697a2bd8e71be630ce6df419c1d3656913a047dce065a3ed258922`
- Previous package fingerprint (before the 2026-10-01 main merge):
  `b2cd213394767fe81a1af67e76536ff8eb22c9c6d57e5d0668c71af090ac505a`
- Previous package fingerprint (G5 freeze, source `946c070`):
  `8b684c9180edc70ab46d69919d7b42f9d9f24dbf665fa75db169b203111125df`
- Previous package fingerprint (B11 legend, September 21):
  `ebb25f79f8639564b0f6a68a7275b84a820e49cd12b15e61b0d710d71a3524c7`
- Previous package fingerprint (Grok backup isolation, September 21):
  `9380949c3f3993f50f08cfbb3ec405b109108170ed4a763e25a0baab195a1ca8`
- Previous package fingerprint (source `a9de382`, September 17):
  `85b70858358e4a5a84c46916b0fd103035ef5aaac8a4b7ea1f70c0f50ad10166`
- Previous package fingerprint (source `f3f0fc2`, September 15):
  `70fd0d9ea98a0a569beacd9228e438c817d1dba1e66bedda73dad170d2faaab9`
- Last built bundle fingerprint (2026-10-10 local deployment, source `cc3485c`,
  not a frozen candidate): `8c6774676f07d066cd4547e13141ea3cf6b29287c5048fe02b83c6d5d1ee2fec`
- Last frozen-candidate bundle fingerprint (September 21, source `946c070`):
  `8b684c9180edc70ab46d69919d7b42f9d9f24dbf665fa75db169b203111125df`
- Previous built bundle fingerprint (September 6, source `da3b4b2`):
  `072092fd4cfe6130e471d3702acc849df3fe6eaa6cfdecd7727df46eb840ae9a`
- Previous investigated package fingerprint (source `3711f82`):
  `dc94b239b4bd751c6f38e7166b7ddba01f92839df40ad282800de27927fa76d8`

### Historical source milestones through September 5

The following dated milestones describe their original implementations and
measurements, including former clipping, schema and clean-tree statements.
They are superseded for current behavior by the September 6 follow-up above.
The initial investigation passed 1,931 tests with 32 skips and ten expected
failures; the first lifecycle extension passed 1,935 with the same skips and
expected failures. Neither run accepted the known unmet contracts.

- Der Refresh vom 2026-09-03 korrigiert die isolierte Hover-Geometrie, schließt
  den auf dem Nutzerscreenshot sichtbaren Laufzeitfehler aber noch nicht. Passt
  eine hohe Karte weder vollständig über noch unter das Rail, bleibt ihre
  Oberkante jetzt 8 pt unter dem Rail, statt die Karte am unteren Bildschirmrand
  davon zu trennen; der aktuelle Vertrag erlaubt in diesem Grenzfall jedoch
  weiterhin ausdrücklich, dass der Kartenkörper am unteren Bildschirmrand
  abgeschnitten wird. Zwei reine Geometrieregressionen pinnen die gemessene
  1280×832-Konstellation und eine noch höhere Karte. Zwei echte `NSPanel`-Tests
  belegen sowohl die Kante bei Anzeigen/Aktualisieren als auch den exakten
  gemeldeten AISM-Inhalt an der 199-pt-Rail: isoliert sitzt die Karte 8 pt unter
  dem Rail, übernimmt ihre gemessene Höhe vollständig und bleibt sichtbar.
  Ein weiterer Live-Lauf zeigte dagegen kurzzeitiges Aus- und Wiedereinblenden
  bei ruhendem Zeiger. Damit liegt der verbleibende Fehler im zusammengesetzten
  Tracking-/Refresh-/Fenster-Lifecycle; ein End-to-End-Test dieses Pfads fehlt
  noch. Der Befund ist als B13 im Issue-Register erfasst; die Codeanalyse vom
  2026-09-04 benennt dafür fünf konkrete Mechanismen (eingefrorener
  Rail-Anker ohne Neuplatzierung bei Bewegung oder Größenänderung, blockierende
  `setFrame`-Animation mit 388 pt Kantenweg beim Einklappen, Besitzwechsel nur
  über Row-ID, Selbstgrößenänderung des Kartenfensters durch die
  Standard-`sizingOptions` des Hosting-Controllers, Messung am sichtbaren
  Hosting-View) und der überarbeitete Plan schließt sie gemeinsam. Chat-Titel sind auf drei
  Zeilen, Nutzungsdetails auf eine und Provenienz auf zwei Zeilen begrenzt.
  Das Hintergrundsignal nutzt nun sattes Blau `#0A84FF` (`#0064D8` auf
  hellen Flächen), erreicht im ruhigen 2,4-s-Puls den vollen Halo und heißt auf
  Hoverkarte, Board und Menüleisten-Sprachausgabe einheitlich
  „Hintergrundarbeit“. An der 199-pt-Mindestbreite steht die Dauer darunter,
  ohne das Statuswort zu zerlegen. Im Board sind Sidebar und Statusspalte so
  neu austariert, dass die vollständige Aussage sichtbar bleibt und die
  Session-Spalte weiterhin mindestens 180 pt breit ist. Der ebenfalls
  enthaltene aktuelle Farbstand zeigt Fehler orange statt als gelbe
  Eingabeanforderung; Board-Legenden verwenden die jeweilige Zustandsfarbe,
  während nur der Verhältnisbalken nach Buckets aggregiert. CLI-Tests erhalten
  für Provider-Home sowie aktuelle und alte Preferences-Domain automatisch
  eigene Fixtures; Hook-Install/Uninstall verweigert ohne alle drei Angaben
  den Prozessstart. `uninstall-hooks` reicht das gewählte Provider-Home nun
  tatsächlich bis zum Entfernen aller Provider durch. Ein lesender Nachcheck
  nach dem finalen Gesamtlauf fand die verwalteten OpenCode- und Grok-Dateien
  vorhanden und beide Produktions-Opt-outs nicht gesetzt. Die Evidenz-,
  Zeit-, Persistenz- und Datenschutzsemantik ist unverändert. Das vollständige Gate
  lief nach der Diagnose mit **1882 Tests, 31 Übersprüngen, 0 Fehlern und 0
  Warnungen**. Der neue exakte AISM-Render lief separat mit erzeugtem PNG grün
  und zeigt den gemeldeten Chat-Titel korrekt auf zwei Zeilen.
- Der Fingerprint-Refresh vom 2026-08-29 integriert Schema V5 und die
  Provider-/OpenCode-Baseline mit der nutzbaren Usage-/Health-/Settings-
  Korrektur einschließlich Opus-5-Review: Kontingente erscheinen ausschließlich
  in der Session-Hoverkarte als providerberichteter Restwert mit neutralem
  Balken; Kontoquote und Sessionzähler sind getrennt, unvollständige Zähler und
  unbekannte Preise werden ausdrücklich markiert. Groks nur synthetisch belegte
  Billing-Semantik ist fail-closed aus dem produktiven Usage-Pfad entfernt;
  Codex bleibt die einzige verifizierte lokale Kontingentquelle. Eine sichere
  State-Recovery erscheint im selben App-Lauf als neutraler Diagnosehinweis,
  degradiert aber weder aktuelle Writes noch das Menüleisten-Tracking.
  Anbieter-Einstellungen lesen reale lokale Integrationszustände und Versionen;
  ein alter, für Claude nicht darstellbarer Abo-Modus wird zu `auto` migriert.
  Der Relaunch prüft vor Prozessstopp und
  Swap die State-Kompatibilität des Kandidaten. Fertige Sessions werden nach
  15 Minuten inaktiv und nach 60 Minuten ausgeblendet; geschlossene Parent- und
  Child-Sessions verschwinden sofort. Die Hoverkarte übernimmt jetzt exakt die
  Breite und linke Kante des kompakten Rails und sitzt unabhängig von Maus- und
  Multi-Display-Position mit 8 pt Abstand direkt darunter; nur fehlender Platz
  klappt sie unmittelbar oberhalb auf. Größenänderungen halten auch oberhalb
  die railnahe Kante fest, und bei überlappenden Displays entscheidet die größte
  Rail-Fläche. Der lokale Gesamtlauf umfasst 1875
  Tests, 29 Übersprünge, 0 Fehler und 0 Warnungen; alle 17 Renderfälle liefen
  in einem separaten visuellen Lauf grün, die neue 199-pt-Minimalbreite wurde
  zusätzlich mit realer SwiftUI-Fitting-Höhe gerendert.
- Der Fingerprint-Refresh vom 2026-08-27 (dritter) enthält die OpenCode-Slices
  OC1–OC3: `opencode` als Katalog-Provider mit `clientEventsOnly`-Label und
  `--model` am `emit`-Boundary; der Modell-Gate trägt OpenCode auf
  `SessionStart` und leitet den Vendor fail-closed aus dem Modell-Präfix her
  (glm-→zhipu, deepseek-→deepseek, qwen→alibaba); OC3 fügt den verwalteten
  Plugin-Installer hinzu (`~/.config/opencode/plugins/aism-session-monitor.js`,
  ganze-Datei-Ownership wie Grok, Fremd-Datei bleibt Konflikt), der
  Lifecycle-Events content-frei über den Relay-stdin-Kanal reicht und das
  strukturierte Modellfeld auf `SessionStart`, `UserPromptSubmit` und `Stop`
  übergibt (reale Messung 2026-08-27: OpenCode hängt das Modell erst nach
  session.created an, was gegen die ersten Arbeitsevents racen kann).
  Wire-Schema, Persistenzformat und Privacy-Allowlist sind unverändert; der
  Suite-Lauf vom selben Tag zählt 1840 Tests, 29 Übersprünge, 0 Fehler,
  0 Warnungen. Reale OpenCode-Abnahme (OC4) am 2026-08-27 bestanden:
  Lifecycle-Kette (created/working/finished) und Modellidentität
  (zhipu/glm-5.3-flash) im persistierten State einer echten OpenCode-Session
  nachgewiesen; die formale R5-Matrix bleibt offen.
- Der Fingerprint-Refresh vom 2026-08-27 deckt ausschließlich den CI-Split ab
  (`scripts/check-current-docs.sh` mit `AISM_SKIP_TEST_COUNT`, Linux-Docs-Job,
  macOS-Path-Filter, grep statt rg im Private-Symbol-Gate). Keine Änderung an
  `Sources/`, `Tests/`, Wire-, Persistenz- oder Privacy-Verhalten; der
  Suite-Lauf vom selben Tag zählt unverändert 1827 Tests, 29 Übersprünge,
  0 Fehler, 0 Warnungen.
- Der zuvor offene Release-Blocker ist behoben: die gebündelte App und die in
  ihr ausgelieferte CLI adressierten die Produkt-Preference-Domain als benannte
  Suite, was Foundation für die eigene Bundle-ID des Prozesses ablehnt. Jede
  Präferenz las damit im Paketbau `unreadable` und der Provider-Setup-Opt-out
  griff fail closed, obwohl niemand widersprochen hatte. `PreferenceDomainPolicy`
  ist jetzt die gemeinsame Auflösung beider Einstiegspunkte; eine ausdrücklich
  benannte Suite bleibt isoliert und fail closed.
- Historical source status (August milestone): **clean** (State V5 mit geordneter Modellevidenz und expliziter
  V4→V5-Migration, unbrauchbare Modellidentität wird deterministisch bereinigt
  statt die Session zu verwerfen und getrennt als saniert gemeldet; fail-closed
  Subagent-Aggregation; gemeinsame strukturelle Hookvalidierung; reversibler,
  domainübergreifender Provider-Setup-Opt-out auf einer gemeinsamen
  Preference-Domain-Auflösung; getrennte Sessionmodell-/Kostenprovenienz;
  sessionfreier Selbsttest über den gebündelten Relay; scope-treue
  Health-Präsentation, deren globales Banner die tatsächliche Ursache benennt
  und für Nicht-Tracking-Ursachen gar nicht konstruierbar ist; strikt
  klickgebundener, verifizierter Fenstersprung ohne Application-only-Fallback,
  ein abgelöster Terminal-Sprung wird sofort abgebrochen statt nach seinem
  Abschluss verworfen; Client-/Modellvendor-Trennung an den produktiven Grenzen
  (`LocalSourceRegistry`, `ProviderIntegrationManager`) statt in einer zweiten
  Aliastabelle; invariante Hauptpanel-Geometrie mit separatem
  nicht-aktivierendem Status-/Feedback-Accessory; gehärteter
  Standalone-Paketverifier; bestehende Multi-Provider-Quellen, Recovery,
  Session Board und Privacy-Grenzen unverändert erhalten)
- Paketumfang für die Driftprüfung: `Sources`, `Resources`, `scripts`,
  `config`, `Package.swift` und `Package.resolved`
- `.vscode/` ist ausdrücklich nicht paket-relevant.
- Die Driftprüfung bindet **Inhalt statt Revision**. Eine gepinnte Revision
  überlebt den Squash-Merge nicht: der Branch-Commit, den die Baseline nannte,
  existiert danach auf `main` nicht mehr, und das Gate scheiterte an jedem
  Merge statt an echter Drift. `scripts/package-fingerprint.sh` berechnet den
  Wert neu, `scripts/check-current-docs.sh` vergleicht ihn.
- Laufzeitminimum: **macOS 14** (Audit 2026-07-29: Debug, Tests und beide
  Release-Architekturen bauen sauber; macOS 13 scheitert an
  `onChange(of:initial:_:)` in `OnboardingView`). Die automatisierte
  Suite lief zuletzt auf macOS 27.0.1 (03.11.2026), Realsystemprüfungen gibt es
  nur auf macOS 26; die reale 14.x-Systemmatrix ist offen.
- Suite-Lauf 2026-08-25, zweiter, auf `9e388ab` (Opus-Review-Befunde: geteilte
  Preference-Domain-Auflösung für App und gebündelte CLI, sofortiger Abbruch
  eines abgelösten Terminal-Sprungs, deterministische Bereinigung unbrauchbarer
  Modellidentität mit getrennt gemeldeten verworfenen und sanierten Sessions,
  Client-/Vendor-Invariante an den produktiven Grenzen, ursachenspezifische
  globale Bannertitel; frischer Scratch-Pfad statt des veralteten
  Repository-Caches, warnungsfreier Build):
  **1827 Tests, 29 Übersprünge, 0 Fehler, 0 Warnungen** (67,5 s lokal)
- Suite-Lauf 2026-08-25 auf dem integrierten Deep-Implement-Recovery-Kandidaten
  `d54a69d` (alle oben genannten Slices; warnungsfreier Build, isolierte
  Provider-/Preference-Fixtures, reale SwiftUI-Fit- und Render-Harnesses
  getrennt von den weiterhin offenen Host-/Provider-Livematrizen):
  **1793 Tests, 29 Übersprünge, 0 Fehler, 0 Warnungen** (70,0 s lokal)
- Suite-Lauf 2026-08-18 (fehlendes AX-Vertrauen verwirft an den drei
  `AXClient`-Eingängen nur noch die AX-Einträge der Fensterregistry; Testnaht
  `isTrusted` dort, weil der Testläufer die Freigabe seines Wirts erbt und ein
  Test gegen `AXIsProcessTrusted()` den untrusted Zweig nie erreicht hätte.
  **Unvollständig, korrigiert am selben Tag:** der Pfad, den die App bei
  Entzug tatsächlich nimmt (`applyAXTrustState` → `WindowNavigator.reset()`),
  leerte weiterhin alles; siehe den vierzehnten Lauf und Befund B-2):
  **1557 Tests, 30 Übersprünge, 0 Fehler, 0 Warnungen** (62,2 s lokal)
- Suite-Lauf 2026-08-18, zweiter (`disableAllHooks` gilt jetzt auch beim
  Schreiben: `install()` und `repair()` verweigern fail closed mit
  `hooksDisabled`, `uninstall()` bleibt bewusst erlaubt, weil es sich der
  Abschaltung annähert): **1561 Tests, 30 Übersprünge, 0 Fehler,
  0 Warnungen** (62,4 s lokal)
- Suite-Lauf 2026-08-18, dritter (Sicherungskopien begrenzt: `ManagedBackup`
  ist der einzige Schreib- und Kappweg für alle drei Installer, hält je
  Zieldatei die fünf jüngsten eigenen Kopien und schreibt keine zweite Kopie
  desselben Zustands; gelöscht wird ausschließlich das eigene, komponentenweise
  geprüfte Namensmuster `<basis>.aism-backup-<stempel>-<uuid>`; fremde
  Sicherungen wie `settings.backup-pre-devkit-*` und der gesamte vor dem
  18.08.2026 angelegte Bestand bleiben unberührt, weil sie das Präfix `aism-`
  nicht tragen): **1570 Tests, 30 Übersprünge, 0 Fehler, 0 Warnungen**
  (61,9 s lokal)
- Suite-Lauf 2026-08-18, vierter (Accept-Pfad: der Leseworker hält den Server
  stark, solange er im Shutdown-Barrier steht, `stop()` setzt `runState` auf
  `.stopping`, zwei `dispatchPrecondition`-Wächter gegen künftige
  Queue-Deadlocks): **1574 Tests, 30 Übersprünge, 0 Fehler, 0 Warnungen**
  (64,2 s lokal)
- Suite-Lauf 2026-08-18, fünfter (`AutomaticWriteGuard` bremst den
  unbeaufsichtigten 60-Sekunden-Reconcile über alle sechs Provider:
  Mindestabstand 300 s, drei ändernde Läufe je Tag, zwanzig je
  Prozesslaufzeit als Rückfallgrenze; stille Läufe kosten nichts, eine
  Ablehnung ist als `automaticWriteBudgetExhausted` sichtbar statt still):
  **1581 Tests, 30 Übersprünge, 0 Fehler, 0 Warnungen** (77,0 s lokal)
- Suite-Lauf 2026-08-18, sechster (Deinstallation über alle sechs Provider
  statt nur Claude, einschließlich der Codex-OTel-Sektion; der automatische
  Reconcile wird nach einer bewussten Deinstallation für den Rest der
  Prozesslaufzeit stillgelegt; **unvollständig, am selben Tag korrigiert:**
  Launch/Wake und `aism serve` schrieben weiter ungebremst, und die Sperre
  überlebte keinen Neustart, siehe Befund B-3): **1586 Tests, 30 Übersprünge, 0 Fehler,
  0 Warnungen** (135,4 s lokal, Kaltbauanteil enthalten)
- Suite-Lauf 2026-08-18, siebter (`diagnosticsSnapshot()` betritt die
  Socket-Queue nicht mehr, sondern liest eine unter kurzer Sperre
  veröffentlichte Kopie; veröffentlicht wird an allen fünf Mutationsstellen,
  nie zwischen zwei Teilmutationen): **1589 Tests, 30 Übersprünge, 0 Fehler,
  0 Warnungen**
- Suite-Lauf 2026-08-18, achter (Spool löscht nicht mehr bei gescheitertem
  Merge und wertet sein Drain-Ergebnis aus; Kimi- und Codex-Locator verlangen
  einen belegten Halter: Kommandofilter `-a -c kimi` und eine gemeinsame
  Vorrangregel, nach der zwei verschiedene Halter derselben Datei keine
  Identität mehr liefern statt der zuletzt ausgegebenen): **1600 Tests,
  30 Übersprünge, 0 Fehler, 0 Warnungen**
- Suite-Lauf 2026-08-18, neunter und letzter der Korrekturphase
  (Shadow-Vergleich und Panel messen dieselbe Datensatzmenge; die drei
  Diagnoselogs sind inventarisiert samt der Einschränkung, dass der
  Sessiondaten-Löschpfad sie nicht erfasst; die Guardian-Bremse zählt nur noch
  eigene Sätze, nicht die verdrängbaren Provider-Sätze): **1604 Tests,
  30 Übersprünge, 0 Fehler, 0 Warnungen** (79,0 s lokal)
- Suite-Lauf 2026-08-18, zehnter (`PanelE2EGate`: die Abnahmelogik des
  Panel-E2E-Laufs trennt Umgebungsübersprung von Produktfehler, und nur ein
  `pass` zählt als Abnahme): **1615 Tests, 30 Übersprünge, 0 Fehler,
  0 Warnungen** (65,2 s lokal)
- Suite-Lauf 2026-08-18, elfter (B-1 aus dem Grok-Review: eigene
  Sicherungskopien tragen das Präfix `aism-backup-`, womit der vor dem
  18.08.2026 angelegte Bestand konstruktiv außerhalb der Kappung liegt;
  am realen Verzeichnis gegengeprüft, 0 von 428 Dateien werden noch als
  eigene erkannt, vorher 388): **1618 Tests, 30 Übersprünge, 0 Fehler,
  0 Warnungen** (64,8 s lokal)
- Suite-Lauf 2026-08-18, zwölfter und vierzehnter Bezugspunkt (B-2 aus dem
  Grok-Review: der Pfad, den die App bei AX-Entzug nimmt, verwirft jetzt über
  `WindowNavigator.discardAccessibilityEntries()` nur die AX-Einträge; der
  totale Reset hat nur noch einen Aufrufer, `applicationWillTerminate`):
  **1620 Tests, 30 Übersprünge, 0 Fehler, 0 Warnungen** (63,8 s lokal)
- Suite-Lauf 2026-08-18, dreizehnter (B-3: alle drei Produktionsaufrufer von
  `reconcile` tragen den Guard, die Deinstallation wird persistiert und beim
  nächsten Start einmal zur Wiedereinrichtung angeboten; das Schreibverbot
  gilt ab dem Opt-out, nicht ab der Antwort): **1630 Tests, 30 Übersprünge,
  0 Fehler, 0 Warnungen** (64,5 s lokal)
- Suite-Lauf 2026-08-18, vierzehnter (B-5 und B-6: eine per `disableAllHooks`
  abgeschaltete Integration meldet `managedPolicy` statt `unreadable`, und
  eine abgelehnte Reconcile-Runde nennt die Provider unter den
  produktweiten Kennungen `kimi-code` und `qwen-code`): **1632 Tests,
  30 Übersprünge, 0 Fehler, 0 Warnungen** (63,4 s lokal)
- Suite-Lauf 2026-08-18, fünfzehnter (Panel-E2E Phase A vollständig:
  `PanelE2EGate` trennt Umgebungsübersprung von Produktfehler, `AXOwnership`
  führt jedes Element auf seinen Prozess zurück, `PanelE2ECaseExpectation`
  macht die vier Abnahmefälle zur Tabelle mit geprüfter Kardinalität; keine
  Verhaltensänderung am Produkt): **1644 Tests, 30 Übersprünge, 0 Fehler,
  0 Warnungen** (64,4 s lokal)
- Suite-Lauf 2026-08-18, sechzehnter (acht Befunde eines Vor-Push-Reviews
  behoben, davon fünf Regressionen desselben Tages: Auditflut bei
  Budget-Ablehnung, `manual` fälschlich gebremst, CLI-Uninstall ohne
  Persistenz und ohne Fehlerexit, Reihenfolge in `installHooks`, fremde
  Konfigurationen wurden umgeschrieben): **1646 Tests, 30 Übersprünge,
  0 Fehler, 0 Warnungen** (63,3 s lokal)
- Suite-Lauf 2026-08-18, siebzehnter (`aism uninstall-hooks` schreibt die
  persistierte Entscheidung in dieselbe Defaults-Domain, die die App liest,
  statt fest in `.standard`; schwarzkastig gegen das gebaute Binary geprüft):
  **1648 Tests, 30 Übersprünge, 0 Fehler, 0 Warnungen** (71,5 s lokal)
- Suite-Lauf 2026-08-18, achtzehnter (drittes modellfremdes Review: der
  Queue-Schlüssel trägt jetzt die Instanz statt eines typglobalen Markers,
  die CLI hält die Entscheidung vor dem Entfernen fest, und die zwei vom
  Review als unzureichend benannten Testlücken sind geschlossen):
  **1649 Tests, 30 Übersprünge, 0 Fehler, 0 Warnungen** (64,2 s lokal)
- Suite-Lauf 2026-08-19 (erster Lauf auf `main` nach dem Merge der
  Nutzungsanzeige `f2906ee`: Session Board mit Nutzungsstreifen je Session
  und Codex-Abonnementfenstern. Der Merge hat `Sources/` und den
  Panel-UI-Vertrag geändert, ohne diese Baseline nachzuziehen; Fingerprint,
  Testzahl und die Vertragszeile in `scripts/check-current-docs.sh`
  (`| Activity | 96 pt strip` → `| Usage | 96 pt strip`) sind mit diesem
  Lauf nachgeführt, das Doku-Gate war bis dahin rot):
  **1710 Tests, 30 Übersprünge, 0 Fehler, 0 Warnungen** (69,2 s lokal)
- Suite-Lauf 2026-08-17 (Scan-Kappung entkoppelt von der Verschwinden-Logik,
  Auswahl nach Aktualität statt alphabetisch, Ledger-Übertragung für gekappte
  Sessions, Kimi-Index am jüngsten Ende gekappt): **1552 Tests,
  30 Übersprünge, 0 Fehler, 0 Warnungen** (66,1 s lokal)
- Suite-Lauf 2026-08-15 (Hintergrund-Agenten-Erkennung plus
  `--provider-home` auf dem Live-Scanner von `serve`/`app`; attributes-only
  Subagent-Scan, `.localBackgroundActive`-Kadenz, Metadaten-Reducer,
  90-s-Projektionsfenster, blaues Signal auf Rail/Board/Menüleiste/CLI,
  additive State-v4-Rückwärtskompatibilität; nach Cross-Model-Review
  gehärtet: unbounded Subagent-Scan, beidseitiges Frischefenster mit
  2-s-Skew-Toleranz, kein Liveness-Revival, Append-verankerte Dauer,
  Render-Harness-Abdeckung): **1527 Tests, 27 Übersprünge, 0 Fehler,
  0 Warnungen** (61,1 s lokal)
- Suite-Lauf 2026-08-16 (gesture-only navigation policy im Produktionspfad,
  hidden-panel chrome policy, lokales statt globales Escape und
  ereignisgesteuertes Hover-Re-Arm, Qwen-Auto-Setup und vollständige
  Provider-Fallback-Diagnostik; nach Erweiterung des reproduzierbaren
  Panel-offen-Messwerkzeugs erneut vollständig geprüft): **1538 Tests,
  26 Übersprünge, 0 Fehler, 0 Warnungen** (64,3 s lokal)
- Suite-Lauf 2026-08-13 (Cold-build dependency graph, bounded provider process
  lifetime and output, Hover-Ownership across adjacent chips and lifecycle
  reset, live-row removal and repeated kernel process metadata queries,
  Kimi open-file process identity, Qwen-Code-Transkriptquelle, geteilter
  `integrationBroken`-Empty-State, plus prior State V4 / labels / navigation /
  multi-provider):
  **bestanden**

### Candidate verification, 2026-12-19

- Compilerwarnungen im aktuellen Buildlauf: **0**
- Automatisierte Tests: **4004**
- Übersprünge im normalen Lauf: höchstens **40**
- Swift test discovery supplied the candidate count. CI must verify the
  full execution count and skip limit before publication.

### Previous verification, 2026-12-12

- The full lint, build and test gate passed on 2026-12-12 with zero
  warnings. The 23 XCTest bundles reported 3,933 cases, including 40 skips
  and zero failures. The default suite includes the routine write replay.
- Earlier run: `scripts/lint-swift.sh --full` (exit 0), full `swift build
  --build-tests` (0 warnings, exit 0) and full isolated `swift test` (exit 0)
  on 2026-12-04 on `feat/v0.1-public-beta-readiness` (`785fe321`, Apple silicon,
  Xcode toolchain): **3923** executed tests across 24 XCTest bundles, **40**
  skipped, **0** failures. Delta vs. prior 3941 count: `-18` tests from removing
  `LicensingKitTests` as part of the MIT Open-Source switch (`785fe321`).
- Run basis, earlier 2026-11-21: `scripts/lint-swift.sh --full` (exit 0),
  `scripts/test-check-environment-isolation.sh` (exit 0), full `swift build
  --build-tests -Xswiftc -warnings-as-errors` (0 warnings, exit 0) and full
  isolated `swift test` (exit 0) on 2026-11-21 on `integrate/system-v1` (base
  `main` `1d109715`), Xcode toolchain on Apple silicon: **3866** executed tests
  across 23 XCTest bundles, **39** skipped, **0** failures (wall clock about
  309 s, `15:44:38` to `15:49:47`).
- Run basis, earlier 2026-11-10: `scripts/lint-swift.sh --full` (exit 0), full `swift build
  --build-tests` without warnings (0 `warning:` lines, exit 0) and full
  `swift test` (exit 0) on 2026-11-10, on `fix/t009-pa02` at `1c481ffe`
  (the PA-01 commit on top of the B7 commit on `main` `a6d180d`) plus the
  change that the commit carrying this line makes (one PA-02 regression
  test,
  `OpenCodePluginEventSequenceTests.testPA02ReconstructedAbortAndErrorSequenceWithFourPluginCopies`,
  and its test-only multi-copy loader; no production source change), host
  macOS 27.0.1 on Apple silicon, macOS 27.2 SDK, Xcode toolchain: 3749
  individual `Test Case` result lines, 39 skipped, 0 failures. Suite wall
  clock from the first to the last bundle summary: 09:53:27 to 09:58:37.
- Run basis, earlier 2026-11-10 (PA-01 fix):
  `scripts/lint-swift.sh --full` (exit 0), full `swift build
  --build-tests` without warnings (0 `warning:` lines, exit 0) and full
  `swift test` (exit 0) on 2026-11-10, on `fix/t009-pa01` at `8d87f3e`
  (the B7 commit on `main` `a6d180d`) plus the change that the commit
  carrying this line makes (the PA-01 fix in `Reducer` that keeps an
  established `processMissing` since, two `LocalStoreFusionTests` for it,
  and the PA-01 sweep
  `ReadinessLifecycleEvidenceTests.testPA01NoProcessDeathShapeKeepsABoundCodexOrQwenRowPastTheEndHorizon`
  with its test-only relaunch helper), host
  macOS 27.0.1 on Apple silicon, macOS 27.2 SDK, Xcode toolchain: 3748
  individual `Test Case` result lines, 39 skipped, 0 failures. Suite wall
  clock from the first to the last bundle summary: 08:38:03 to 08:42:45.
- Run basis, earlier 2026-11-10 (B7 regression guard):
  `scripts/lint-swift.sh --full` (exit 0), full `swift build
  --build-tests` without warnings (0 `warning:` lines, exit 0) and full
  `swift test` (exit 0) on 2026-11-10, on `fix/t009-b7` at `main` `a6d180d`
  plus the change that the commit carrying this line makes (one B7
  regression test,
  `B7UnboundRecordEndPathTests.testT4NoTerminalCloseShapeKeepsAGrokRowPresentedPastThirtyMinutes`,
  and its test-only relaunch helper; no production source change), host
  macOS 27.0.1 on Apple silicon, macOS 27.2 SDK, Xcode toolchain: 3745
  individual `Test Case` result lines, 39 skipped, 0 failures. Suite wall
  clock from the first to the last bundle summary: 07:22:53 to 07:29:18.
- Run basis, earlier 2026-11-10 (hardening landing): `scripts/lint-swift.sh
  --full` (exit 0), full `swift build --build-tests` without warnings (0
  `warning:` lines, exit 0) and full `swift test` (exit 0) on 2026-11-10, on
  `integrate/hardening-to-main` at
  `1bccc86` (the merge of `main` at `f7b3e46` into
  `integrate/security-hardening` at `2ac50e7`) plus the change that the commit
  carrying this line makes (key saves and the key hand-over wait for an open
  Keychain prompt, a prompt waits for a running pass with a message), host
  macOS 27.0.1 on Apple silicon, macOS 27.2 SDK, Xcode toolchain: 3744
  executed (sum of the 23 bundle "Executed" lines, cross-checked against 3744
  individual `Test Case` result lines), 39 skipped, 0 failures. Suite wall
  clock from the first to the last bundle summary: 04:05:24 to 04:09:40. The
  cases beyond the hardening run below come from `main` at `f7b3e46` and from
  this change, which replaces one refusal test with four tests of both halves
  of the prompt gate.
- Run basis, earlier 2026-11-10 (`integrate/security-hardening` re-review): full `swift build --build-tests` without warnings (0 `warning:`
  lines, exit 0) and full `swift test` (exit 0) on 2026-11-10, on
  `integrate/security-hardening` at `e8c13f1` plus the change that the commit
  carrying this line makes (every start deletes a crashed receiver's token
  file right after the state lock, `stop()` asserts it runs off the receiver
  queue), host macOS 27.0.1 on Apple silicon, macOS 27.2 SDK, Xcode
  toolchain: 3736 executed (sum of the 23 bundle "Executed" lines,
  cross-checked against 3736 individual `Test Case` result lines), 39
  skipped, 0 failures. Suite wall clock from the first to the last bundle
  summary: 02:41:43 to 02:45:47. The 1 case beyond the run below is the
  red-first test of the re-review's fix (`--otlp-port 0` after a crash).
- Run basis, earlier 2026-11-10 (closing review of the integrated range): full `swift build --build-tests` without warnings (0 `warning:`
  lines, exit 0) and full `swift test` (exit 0) on 2026-11-10, on
  `integrate/security-hardening` at `9bfd017` plus the change that the commit
  carrying this line makes (receiver `stop()` closes in-flight requests,
  `aism serve` withdraws after a lost listener, a bind failure after a crash
  clears the stale token and block), host macOS 27.0.1 on Apple silicon,
  macOS 27.2 SDK, Xcode toolchain: 3735 executed (sum of the 23 bundle
  "Executed" lines, cross-checked against 3735 individual `Test Case` result
  lines), 39 skipped, 0 failures. Suite wall clock from the first to the last
  bundle summary: 02:14:55 to 02:18:42. The 2 cases beyond the run below are
  the red-first tests of the closing review's fixes. The same range at
  `9bfd017` alone passed 3733 cases with 39 skipped; one earlier run of it
  under a load average near 10 failed two timing tests in untouched
  SessionSourceKit and ServerHost code, which passed in isolation and in the
  full rerun.
- Run basis, earlier 2026-11-10 (second closing review): full `swift build --build-tests` without warnings (0 `warning:`
  lines, exit 0) and full `swift test` (exit 0) on 2026-11-10, on
  `fix/security-hardening-p0-p1` at `f6a09ad` plus the change that the commit
  carrying this line makes (Codex `hooks.json` is written through a dotfile
  link, a mode repair spends no write budget, a refused write target reports
  `unsafePermissions`), host macOS 27.0.1 on Apple silicon, macOS 27.2 SDK,
  Xcode toolchain: 3733 executed (sum of the 23 bundle "Executed" lines,
  cross-checked against 3733 individual `Test Case` result lines), 39
  skipped, 0 failures. Suite wall clock from the first to the last bundle
  summary: 01:38:25 to 01:42:12. The 3 cases beyond the run below are the
  red-first tests of the second closing review's fixes.
- Run basis, earlier 2026-11-09 (first closing review): full `swift build --build-tests` without warnings (0 `warning:`
  lines, exit 0) and full `swift test` (exit 0) on 2026-11-09, on
  `fix/security-hardening-p0-p1` at `bf69580` plus the change that the commit
  carrying this line makes (provider files are written owner-only through a
  dotfile link, and a mode repair reports `configured`), host macOS 27.0.1 on
  Apple silicon, macOS 27.2 SDK, Xcode toolchain: 3730 executed (sum of the 23
  bundle "Executed" lines, cross-checked against 3730 individual `Test Case`
  result lines), 39 skipped, 0 failures. Suite wall clock from the first to
  the last bundle summary: 14:59:47 to 15:03:48. The 6 cases beyond the run
  below are the red-first and pin tests of the closing review's fixes.
- Run basis, earlier 2026-11-09 (phase P1 close): full `swift build --build-tests` without warnings (0 `warning:`
  lines, exit 0) and full `swift test` (exit 0) on 2026-11-09, on
  `fix/security-hardening-p0-p1` at `3a9a266` plus the change that the commit
  carrying this line makes (the OTLP token file is created with mode 0600
  before it holds the value), host macOS 27.0.1 on Apple silicon, macOS 27.2
  SDK, Xcode toolchain: 3724 executed (sum of the 23 bundle "Executed" lines,
  cross-checked against 3724 individual `Test Case` result lines), 39 skipped,
  0 failures. Suite wall clock from the first to the last bundle summary:
  10:41:17 to 10:45:23. The 26 cases beyond the run below are the red-first
  and pin tests of the P0 review fixes and of phase P1.
- Run basis, earlier 2026-11-09 (phase P0): full `swift build --build-tests` without warnings (0 `warning:`
  lines, exit 0) and full `swift test` (exit 0) on 2026-11-09, on
  `fix/security-hardening-p0-p1` at `1a989e5` plus the change that `cd1465e`
  carries (editor launcher path checks and the receivers' absolute-path rule),
  host macOS 27.0.1 on Apple silicon, macOS 27.2 SDK, Xcode toolchain: 3698
  executed (sum of the 23 bundle "Executed" lines, cross-checked against 3698
  individual `Test Case` result lines), 39 skipped, 0 failures. Suite wall
  clock from the first to the last bundle summary: 06:20:28 to 06:24:13. The
  17 cases beyond the earlier run are the red-first tests of phase P0.
- Run basis, earlier 2026-11-10 (`fix/wave2-review-leftovers`, merged to `main` as `f7b3e46`): `scripts/lint-swift.sh --full` (exit 0), full
  `swift build --build-tests` without warnings (0 `warning:` lines, exit 0)
  and full `swift test` (exit 0) on 2026-11-10, on
  `fix/wave2-review-leftovers` (`main` at `fcb5d17` plus the three PR #66
  fixes, `d0002c3` and the prompt gate that `393bfa1` carries:
  `PlistFileKeyValueStoreTests.testConcurrentWritersOnOneFileKeepEveryChange`,
  `AccountsModelTests.testTheInteractiveReadRunsOffTheMainThread`,
  `AccountsModelTests.testARepeatedAuthorizationWhileThePromptIsOpenAsksOnce`,
  `AccountsModelTests.testARefreshWhileThePromptIsOpenWaitsForTheAnswer` and
  `AccountsModelTests.testKeyActionsWhileThePromptIsOpenAreRefused` are new),
  host macOS 27.0.1 on Apple silicon, macOS 27.2 SDK, Xcode toolchain: 3686
  executed (sum of the 23 bundle "Executed" lines, cross-checked against
  3686 individual `Test Case` result lines), 39 skipped, 0 failures. Suite
  wall clock from the first to the last bundle summary: 03:10:47 to
  03:15:04.
- Run basis, earlier 2026-11-09: full `swift build --build-tests` without warnings (0 `warning:`
  lines, exit 0) and full `swift test` (exit 0) on 2026-11-09, on `main` at
  `031b3ea` plus the change that this commit carries
  (`EditorCLIChannelTests.testLauncherIsResolvedInsideTheAppBundle` runs
  against a fake bundle instead of a running VS Code family editor, plus two
  new cases for a non-executable launcher and an unknown bundle ID), host
  macOS 27.0.1 on Apple silicon, macOS 27.2 SDK, Xcode toolchain:
  3681 executed (sum of the 23 bundle "Executed" lines, cross-checked against
  3681 individual `Test Case` result lines), 39 skipped, 0 failures. Suite
  wall clock from the first to the last bundle summary: 02:53:44 to 03:01:21.
  Before this change the editor case skipped whenever no such editor was
  running, which moved the skip count to 40 and failed this gate.
- Run basis 2026-11-03: full `swift build --build-tests` without warnings (0 `warning:`
  lines, exit 0) and full `swift test` (exit 0) on 2026-11-03, on
  `release/v0.1-prep` at `e679e9e` plus the uncommitted change that this
  commit carries (the in-app support link opens the e-mail address
  `yannik_huber@gmx.de`, pinned in `NetworkBoundaryPinningTests.mailtoBudget`;
  the dead `github.com` support allowance left `NetworkBoundarySweepTests`;
  colleague beta guide and feedback log),
  host macOS 27.0.1 on Apple silicon, macOS 27.2 SDK, Xcode toolchain through
  `.claude/test-command`: 3679 executed (sum of the 23 bundle "Executed"
  lines, cross-checked against 3679 individual `Test Case` result lines), 39
  skipped, 0 failures. Suite wall clock from the first to the last bundle
  summary: 21:16:49 to 21:21:41, about 292 s including bundle start-up.
- Run basis 2026-11-03, earlier: full `swift build --build-tests` without
  warnings (0 `warning:` lines, exit 0) and full `swift test` (exit 0) on
  2026-11-03, on `release/v0.1-prep` at `7911f3f` (equal to `origin/release/v0.1-prep`),
  host macOS 27.0.1 on Apple silicon, macOS 27.2 SDK, Xcode toolchain through
  `.claude/test-command`: 3676 executed (sum of the 23
  bundle "Executed" lines, cross-checked against 3676 individual `Test Case`
  result lines), 39 skipped, 0 failures. Suite wall clock from the first to
  the last bundle summary: 18:16:26 to 18:20:51, about 265 s including bundle
  start-up. No Swift source changed since the 2026-10-24 run; this run is the
  recorded gate for the head that carries the path-move commit.
- Run basis 2026-10-24: full `swift build --build-tests` without warnings (0 `warning:`
  lines, exit 0) and full `swift test` (exit 0) on 2026-10-24, on
  `night/w7-release` at `f7de0d0` (equal to `release/v0.1-prep`, not pushed)
  plus the uncommitted W7 fixture-path cleanup in five
  `Tests/SessionSourceKitTests` files and one comment in
  `Sources/SessionSourceKit/GrokLocalSource.swift`: 3676 executed (XCTest "Executed" total
  over the bundle summaries, skipped cases included), 39 skipped, 0 failures.
  This run covers the v0.1 night: Session Deck removal, Grok B7, the ad-hoc
  disk image, browser-first sign-in and the fresh-Mac sandbox check.
- Run basis 2026-10-17: full `swift build --build-tests` without warnings (0 `warning:`
  lines, exit 0) and full `swift test` (exit 0) on 2026-10-17, on `main` at
  `836f4ec` (equal to `integration/wave3-2026-10`, not pushed), clean
  worktree: 3582 executed (XCTest "Executed" total over the bundle summaries,
  skipped cases included), 39 skipped, 0 failures. This run adds the October
  closure work on top of the provider wave: the Cursor and Antigravity status
  fixes, the Antigravity hook answer that follows the client's own event, the
  signed-out onboarding evidence, the Claude quota reader hardening and the
  catalog and settings pins. The release bundle built from this commit runs
  as the single live instance.
- Run basis 2026-10-16: full `swift build --build-tests` without warnings (0 `warning:`
  lines, exit 0) and full `swift test` (exit 0) on 2026-10-16, on the
  provider-integration branch `feat/cursor-muse-gemini-antigravity` at `484aa27`
  (25 commits ahead of `main` at `0293fb4`, not pushed), clean worktree:
  3539 executed (XCTest "Executed" total over the 23 bundle summaries, skipped
  cases included), 39 skipped, 0 failures. This run covers the Cursor, Muse
  Code, Gemini and Antigravity wave: catalog rows, hook mappers and installers,
  the clean-room check, the onboarding sign-in state, the CLI help and the
  provider documentation. One case,
  `OnboardingSelfTestSocketEndToEndTests.testRealRelayFailureIsLocalizedAndBounded`,
  is timing-sensitive and passed in this run.
- Run basis 2026-10-10, wave 2 at `cc3485c`: full `swift build --build-tests`
  without warnings (0 `warning:`
  lines, exit 0) and full `swift test --skip-build` (exit 0) by the
  orchestrator session (`main` and `integration/wave2-2026-10`), clean
  worktree: 3442 executed, 39 skipped, 0 failures.
- Run basis 2026-10-10 clean base: full `swift build --build-tests` without warnings (0 `warning:`
  lines) and full `swift test` (exit 0) by the A1 integration worker on
  2026-10-10, on the uncommitted octopus merge that became `9b807b4`: 3264
  executed (XCTest "Executed" total over the 23 bundle summaries, skipped
  cases included), 39 skipped, 0 failures.
- Run basis 2026-10-06: full `swift build --build-tests` without warnings (0 `warning:`
  lines, exit 0) and full `swift test --skip-build` (exit 0) by the
  w19-baseline worker on 2026-10-06, on `integration/2026-10-06` at `4d23d9a`
  on top of `main` (`08408a0`), clean worktree: 2920 executed (XCTest
  "Executed" total over the 23 bundle summaries, skipped cases included),
  39 skipped, 0 failures. Log: `AISM-w19-full.log` of the worker scratchpad.
  The 2026-10-05 runs below reported 2785 / 36 / 0 and 2789 / 36 / 0.
- Previous run basis: full `swift build --build-tests` without warnings (0 `warning:`
  lines) and full `swift test` by the w4-baseline worker on 2026-10-05, on
  chain head `a7cd667` on top of `release/2026-10-03` (`cf41bf6` on `main`), clean
  worktree: 2785 executed (XCTest "Executed" total over the 23 bundle
  summaries, skipped cases included), 36 skipped, 0 failures. Log:
  `w4-test.log` of the worker scratchpad. The previous run on `cdfaedd`
  (and the commit gate of `33778a4`, 2026-10-03) reported 2735 / 36 / 0.
  Scratch-path isolation of the hover suite is recorded in the
  frozen-candidate section.
- Source state 2026-10-05, commits on top of `release/2026-10-03`:
  `144ac3c` chore: add PROJECT.yaml so the Orchestrator core can gate AISM
  commits; `f1aad79` fix: keep UI copy out of DomainCore, check the guardian
  gate on the main actor and test live usage facts; `40747ab` docs: align
  README, baseline, provider guide and REIFEGRAD with the release branch;
  `c2a589b` fix: age the Grok rate-limit mark and keep totals visible behind
  flag-only samples; `157e357` fix: give unbound Grok records an end path on
  kernel evidence (B7); `a7cd667` docs: describe the dark-glass settings
  window truthfully and isolate HOME in manual checks.
- Source state 2026-10-05, menu-bar icon fix on top of `b92731e`: the status
  item has variable length instead of square length, so the 30 x 14 pt
  monitor glyph is no longer cropped, and the button scales it only
  proportionally down. Full `swift build --build-tests` (0 warnings) and
  `swift test` by the w8-menubar-icon worker on `b92731e` plus the fix,
  after the status-item render tests moved to a fixed 3x bitmap: 2789
  executed, 36 skipped, 0 failures (four new status-item tests).
- Source state 2026-10-06, `integration/2026-10-06` on top of `main`
  (`08408a0`), merged branch commits: `be19546` fix: draw the menu-bar glyph
  as a vector template at menu-bar scale; `6d7163d` improve: give settings and
  onboarding a green control accent; `22fec22` fix: clean atomic-write
  leftovers and find the last Codex limits reliably; `4744fb8` fix: keep usage
  bars visible and label old limits honestly; `bf6db55` fix: resolve VS Code
  window ambiguity safely and let the user pick; `4df0dfe` fix: make the
  status-line quota privacy test deterministic; `80a9444` fix: wait for the
  relay socket to answer before the doctor test; `17fe760` improve: show
  verified sign-in, the Codex plan and clean versions; `31c7e60` fix: show the
  same usage limits in the hover card as in the panel; `fc0d922` improve: show
  the real panel in onboarding and a button per permission; `4d23d9a` chore:
  remove dead code and duplicated helpers from today's changes.
- Review record of the 2026-10-05 chain: [release-review-2026-10-05.md](release-review-2026-10-05.md).
- Expected failures in the current full run: **0**
- Current build: incremental after a second fresh September 15 external scratch
  build (**84.03 s**, measured 2026-09-15, not re-measured for this run), no warnings. The first fresh baseline build took
  **86.70 s**. The initial run from
  the older `.build` directory crashed with XCTest signal 11; the fresh baseline
  and post-E1 full suite both passed. E2 required a new clean build after an
  EventKind addition exposed stale incremental enum mappings. The fresh E2,
  replay correction, backup isolation and E3 full suites all passed.
  Historical September 6 clean build:
  **57.96 s**, no warnings.
- Historical September 6 strict acceptance: **83 tests × 3**, zero skips/failures/expected failures
- Historical AddressSanitizer run (not repeated for this implementation): **1441 Tests, 26 Übersprünge, 0 Fehler,
  0 Sanitizer-Befunde**
- The 39 skipped cases of the 2026-10-06 run are explicit, environment-gated
  cases: 37 in AppKitUITests (311 executed) and 2 in SessionSourceKitTests
  (444 executed, both `AISM_GROK_EVENTS` lab cases); the other 21 bundles
  skipped none. Until 2026-11-09 AccessibilityKitTests added a 40th skip on
  any machine without a running VS Code family editor; that case now runs
  against a fake bundle and never skips. The three additional AppKitUITests skips are new
  `AISM_RENDER_DIR` render cases (`testRenderOnboardingHeader`,
  `testRenderHoverCardWithStaleUsageLikeThePanel`,
  `testRenderStaleOverviewWithFourHeaderButtons`);
  `testRenderMenuBarMonitorIcon` was renamed to
  `testRenderMenuBarGlyphAtTwoAndThreeTimes`. The 2026-10-05 run skipped 36:
  34 in AppKitUITests (287 executed) and 2 in SessionSourceKitTests
  (428 executed). A per-case
  breakdown was not re-recorded for this run. The breakdown below belongs to
  the 33 skips of the 2026-09-21 run: 20 optional render cases
  (including the new viewport capture), eight real navigation lab cases, two
  panel navigation acceptance cases, two real Grok-data cases and one older
  real-screen geometry case whose card is too short to block both sides of
  this display. The injected-screen viewport tests execute independently.
  The historical viewport capture separately executed its render case. On
  September 14, the real Grok parser separately passed one case and skipped
  its permission case because the new tool-free session had no such event.
- Compiler/toolchain: Apple Swift 6.4 (swiftlang-6.4.0.34.1), Xcode 27.2 (27B52), arm64,
  macOS 27.0.1 (26A434), macOS 27.2 SDK.
- Current provider results and limitations:
  provider acceptance.
- Historical repeated results, failed intermediate attempts and fingerprints:
  verification.

### Earlier feature milestones (historical)

Neu gegenüber dem Stand vom 31. Juli 2026 ist das **Session Board**: derselbe
Panel wächst per Kopfzeilen-Knopf auf eine feste 760×440-Ansicht mit
Statusspalte, Sessiontabelle und Aktivitätsprotokoll und klappt wieder auf die
kompakte Leiste zusammen; nach dem Schließen öffnet er immer kompakt. Damit
einher geht die **Panel-Vereinfachung**: kein freies Ziehen der Fenstergröße
mehr, kein Ebenen-Umschalter und kein `⌥⌘P`. Der Panel schwebt jetzt
unverhandelbar über allen Fenstern, wodurch rund 180 Zeilen Größen- und
Ebenenlogik in `PanelController` entfallen sind.

Gegenüber dem Stand vom frühen 3. August 2026 (Statuskorrektheit #19) enthält
dieser Quellstand zusätzlich: Grok-Turn-Phase aus strukturellen
`events.jsonl`-Feldern (`phase_changed` / `tool_*` / `turn_*`, nie Chat-Text),
Prozessancestry am Grok-Local-Source für Host-Fensterlabels, und ehrlichere
Board-Strings bei unklarer Aktivität bzw. fehlendem Fenster. Dazu die beiden
Darstellungskorrekturen vom Abend des 3. August: leere Problemzustände tragen
ein neutrales statt eines bereitgrünen Beacons, und die Harness-Beschriftungen
folgen der Board-Wortwahl.

Neu am 4. August 2026 ist der **Freigabe-Wartezustand aus lokalen Dateien**.
Eine Grok-Session, die auf eine Freigabe wartet, wurde bisher weiter als
„arbeitet“ gemalt, bis der lokale Slot nach 90 s zerfiel; Groks Hookvertrag
kennt kein `PermissionRequest`, die `events.jsonl` ist der einzige Kanal. Der
Adapter paart Anfrage und Auflösung beim Rückwärtslesen, und erst eine
unbeantwortete Anfrage jenseits der Verweildauerschwelle von 3 s wird gemeldet
(kalibriert an 2958 realen Vorgängen: Median 0 ms, p99 1452 ms). G5 erlaubt
lokalen Quellen damit einen zweiten strukturellen Blocker; G6 und G7 gelten
unverändert. Im Tracking-Lab steigt `current-aism` im neuen Szenario
`grok-permission-file-only` von 0,789 auf 0,955 Genauigkeit und von 0,544 auf
0,944 Actionable Recall, ohne dass sich eine der zwölf bestehenden
Szenarienmessungen für den Produktionskandidaten verändert.

Ebenfalls neu: **Kimi** leitet seine Turnphase aus
`<sessionDir>/agents/main/wire.jsonl` ab statt gar nichts beizutragen (ohne
Turn-Ende und ohne PID, beides unbelegt), und **Codex** überspringt den
Tail-Read unveränderter Rollouts und kennt die Werkzeugkanten aus
`response_item` samt `toolRunning`.

Neu am späten 4. August 2026, am 15. und 28. August 2026 überarbeitet: **finished
rest/inactive** (nur Darstellung). Live-`turnFinished` wird nach 10 min
abgestuft und nach 15 min als violettes „inaktiv" gezeigt (Messung N=1638
Resume-Pausen, siehe ADR-017); nach 60 min wird die Zeile aus Panel und
Menüleisten-Zähler ausgeblendet, solange keine frische Hintergrundaktivität
belegt ist. Seen und unseen nutzen dieselben Uhren; der Store-Lifecycle bleibt
unverändert.
`needsInput`,
`error` und `working` bleiben dauerhaft sichtbar. Codex hält finished Sessions
mit lebendem Prozess trotz alter mtime auf dem Scan-Roster, damit die
Reaffirmation nicht zu „unklar“ zerfällt. Menüleisten-Badge und Panel zählen
dieselbe `shouldPresent`-Menge (stale sichtbar → unklar).

Neu am 6. August 2026 ist die **Freigabe-Signalkorrektheit für Claude Code**.
Claude Code feuert kein Hook-Ereignis, wenn ein Freigabedialog beantwortet wird
(die Antwort ist ein Tastendruck in seiner eigenen Oberfläche), also blieb
`needsInput(.permission)` nach jeder echten Freigabe bis zum Turn-Ende stehen,
während der Client längst weiterarbeitete. `PostToolUse` und
`PostToolUseFailure` sind jetzt verwaltete Hooks; ein abgeschlossener
Werkzeugaufruf löst eine offene Freigabe nur dann auf, wenn sein Werkzeugname
zu einem tatsächlich offenen passt. Die offenen Namen sind eine **Menge**, weil
Claude Code Werkzeuge parallel ausführt: zwei gleichzeitig offene Freigaben
lösen sich unabhängig auf, und die Session bleibt gelb, bis die letzte
beantwortet ist. Über die Relay-Grenze geht dabei ausschließlich der
Werkzeugname aus festem Vokabular, nie `tool_input`. Ohne `tool_use_id` im
`PermissionRequest`-Vertrag bleibt die Grenze, dass zwei gleichzeitige
Freigaben für denselben Werkzeugnamen nicht unterscheidbar sind.

Ebenfalls neu: die **Notification-Klassifikation rät für Claude Code nicht
mehr aus Freitext**. Ohne explizites `notification_type` liefert der Mapper
`unclassified` statt einer geratenen `permission_prompt`-Einstufung; die alte
Teilstringsuche traf auch aufgelöste Freigaben, Ablehnungen und
Konfigurationsmeldungen. Für alle anderen Provider bleibt der Textpfad
unverändert aktiv, weil dort ungeprüft ist, ob `notification_type` überhaupt
gesetzt wird, und ein stilles Nie-mehr-gelb schlechter wäre als ein seltenes
Falsch-gelb.

Der aktuelle Lauf belegt die automatisierten Verträge einschließlich
cancellable Fenstersprung, sicherem `--reuse-window`, strukturierten Remedies,
revisioniertem Flush/Shutdown, verlustfreiem validem Ingress-Overflow,
minimalem Relay-Linkage-Test, gemeinsamem Produktions-/Harness-Lesepfad und den
reinen Board-Projektionen (Zeilen, Legende, Aktivitätsdiff mit Ringpuffer).
Er ist kein Ersatz für eine installierte reale Systemmatrix (R2–R7).

Normative Architektur- und Modulseiten (Panel-Chrome, Permission-Auflösung,
rest/hide) wurden am 2026-08-07 an diesen Quellstand angeglichen (Doku-Protokoll
Codex 21, internes Archiv).

Neu am 7. August 2026: **Session-Display-Labels** (Hover-Chat unter dem
Projektnamen; seit dem 2026-09-05 einzeilig mit 48-Zeichen-Cap), **Best-effort Fenstersprung** (Recovery vor Screen Recording;
Process-Tree-Hosts inkl. untabled forks), **Already-here-Pulse**
(„Bereits in diesem Fenster“ / kurze Info-Toasts ohne Remedy-Buttons,
Auto-Dismiss 1,5 s / 3,5 s). Policy:
[session-display-label](../architecture/session-display-label.md),
[known-limitations](known-limitations.md),
window-jump-hardening plan (2026-08-07, internal archive),
Codex 22 (internal archive).

Neu am 8. August 2026: **fail-closed Subagent-Aggregation**. State V4 speichert
Parent-Verknüpfungen als geordnete Evidenz statt als frei überschreibbare
Metadaten; alte V3-Links migrieren heuristisch, widersprüchliche exakte Links
bleiben ungruppiert. Cross-origin-Status darf sich nicht mehr gegenseitig
widerlegen. Shadow/Legacy hält Child-Zeilen getrennt, Fusion aggregiert nur bei
einheitlich eindeutiger Live-Liveness. Abgeleitete Zustände sind markiert und
deaktivieren Acknowledge sowie Navigation. Ketten sind auf 16 Ebenen, Gruppen
auf 64 Kinder begrenzt; jeder Überlauf bleibt sichtbar. Hook und OTLP validieren
die opaque Parent-ID, ohne Prompt-/Antwortfelder einzuführen. Die reale
Provider-Parent-ID-Abnahme bleibt ausdrücklich offen; Details:
[Subagent review](../architecture/subagent-aggregation-review-2026-08-08.md).

Neu am 9. August 2026: **Codex-Top-Level-Klassifikation**. Eine Live-Prüfung
belegte, dass ein multiplexender Codex-Appserver neben einem Haupt-Rollout sechs
offene interne Rollouts mit `parent_thread_id` und `source.subagent` hielt. Der
lokale Adapter liest deshalb die erste `session_meta`-Zeile getrennt und
begrenzt, übernimmt daraus Projekt und Startzeit und lässt providerdeklarierte
Childs nicht mehr in das sichtbare Roster oder den Open-File-Livenesspfad. Ein
bereits persistierter Child-Key wird ohne Missing-Grace über Reconciliation
geschlossen. Große Rollouts verlieren ihr Projekt nicht mehr, weil `cwd` nicht
mehr im 64-KiB-Tail gesucht wird. Unklassifizierte Codex-Header werden
fail-closed ausgelassen; Codex-Zeilen ohne belegten Projektpfad dürfen nicht
allein über gemeinsame Editor-Ancestry navigieren.

Ebenfalls neu am 9. August 2026: **Codex-Session-Tracking-Härtung** gemäß
[ADR-011](../architecture/adr-011-codex-tracking-channels.md). Native Hooks in
`~/.codex/hooks.json` sind der primäre passive Live-Kanal; AISM besitzt nur
Handler namens `aism-session-monitor`, erhält Fremdkonfiguration, schreibt
atomisch mit `0700`/`0600` und unterscheidet Konfiguration von tatsächlich
beobachteter Zustellung. Der Hook-Relay antwortet nur im Codex-Modus exakt mit
`{}\n`; der bestehende Modus bleibt still. Ein fremder OTel-Exporter blockiert
nicht die unabhängige Hook-Installation.

Der kontrollierte App-Server-Observer dekodiert den aktuellen strukturellen
Vertrag fail-closed: Stringlisten-`activeFlags`, Turnabschlussstatus,
Approval-, User-Input- und MCP-Elicitation-Requests sowie ihre nach ID, Thread
und Typ getrennte Auflösung. Payloadtext, Command, Reason, URL, Formularschema
und Berechtigungsdetailpfade können den strukturellen Rückgabetyp nicht
erreichen. Die lokale Gegenprüfung verwendete Codex CLI `0.144.1`; das frisch
generierte experimentelle Schema umfasst 337 Dateien. Die aggregierten
Schema-SHA-256 sind
`85ea836927d6cfdd3c68a9bda17dba48d2573bbc282ab2d5775a5005e40bc9c3` und
`df88139347be556f1a8cb8b7177b2f7a111ffe345b2c272efaeef24b70be20e7`.
Nur diese redigierten Vertragsmetadaten, nicht das Gesamtschema, werden
dokumentiert.

Die Recovery behält den schnellen Heute-/Gestern-Scan und ergänzt eine auf
250 ms und 256 Kandidaten begrenzte Open-File-Erkennung. Jeder zusätzliche
Rollout muss kanonisch und symlinkfrei unter `~/.codex/sessions` liegen, einen
gültigen UUID-Dateinamen besitzen und die begrenzte `session_meta`-Prüfung
bestehen. Fehler fallen ohne Statusbehauptung auf den schnellen Scan zurück.

Diagnose und `tracking status --json` weisen Codex-Kanäle einzeln aus:
`hooks`, `otel`, `controlledRuntime`, `localRecovery` und `processLiveness`.
`aism tracking shadow --provider codex --json` liest ausschließlich den neuen
post-hardening Shadow-Log. Die Aktivierungsgates stehen weiterhin bei **0 von
100 realen Referenzläufen** und **0 von 7 konfliktfreien neuen Shadow-Tagen**;
deshalb bleibt `.shadow` der Default und `.fusion` wird in diesem Quellstand
nicht sichtbar aktiviert. Reale Codex-CLI-/IDE-/Trust-/SessionEnd-Smokes sind
noch keine bestätigte Produktabdeckung.

Neu am 13. August 2026: **Kimi-Prozessidentität per Open-File-Locator**. Der
`KimiOpenSessionProcessLocator` mappt `agents/main/wire.jsonl` fail-closed über
`lsof` auf den Prozess, der die Datei offen hält, und liefert PID, Startzeit und
Ancestry. Damit kann LifecycleKit Kimi-Sessions reconciliert, und eine offene
Session überlebt ihr 15-Minuten-Frischefenster. Der Locator kann nur eine PID
liefern, wo `lsof` sie real findet — ohne Treffer bleibt die bisherige
recency-only-Liveness unverändert. Ob der reale Kimi-Prozess die Datei
tatsächlich offen hält, ist nicht live belegt und bleibt Teil von R5. Details:
[known-limitations](known-limitations.md).

Ebenfalls am 13. August 2026: **Qwen-Code-Local-Source und zwei Katalog-Stubs**.
`QwenCodeLocalSource` liest `~/.qwen/projects/<slug>/chats/<id>.jsonl`
(`type` ∈ `user`/`assistant`/`tool_result`/`system` plus die Art des letzten
Assistant-Parts) und — wenn vorhanden — `<id>.runtime.json` (`pid`,
`work_dir`, `started_at`). Die `.runtime.json` fehlt der laufenden Session
typischerweise, daher bleibt live die `.jsonl`-mtime die Liveness-Quelle;
reale Turn-Semantik-Abnahme ist Teil von R5. `deepseek` und `glm` stehen neu im
Katalog als `declared` (lesen nichts, keine Pfade angenommen), bis der reale
Client ein messbares Layout liefert.

Dazu der **geteilte `integrationBroken`-Leerzustand**: `.integrationBroken`
wird zu `.integrationPointsElsewhere` (Hook zeigt auf ein anderes/altes Bundle)
und `.integrationBrokenTarget` (Relay-Binary fehlt/nicht lauffähig), mit
eigenen Titeln statt des missverständlichen „Relay nicht erreichbar".

Dazu der **Kimi-Custom-Titel** im Hover-Chat: `state.json.title` wird nur bei
`isCustomTitle == true` gelesen. Kimis automatisch gesetzter Titel ist der
erste Prompt und wird nie übernommen; `lastPrompt` wird nie dekodiert. Qwen,
DeepSeek und GLM haben kein dediziertes Titelfeld und zeigen keine Chat-Zeile.

### Codex-Erkennungssmoke — 2026-08-09

Die letzte lokale Iteration prüfte die Erkennung zusätzlich außerhalb der
Unit-Fixtures. Ein isolierter Testreceiver und
`tracking self-test --provider codex` erkannten die reale Installation als
`codex-cli 0.144.1`, meldeten den Receiver gesund und die lokale Recovery als
`verifiedOnReferenceMachine`. Im isolierten Provider-Home installierte der
Manager sieben AISM-benannte Hooks mit Timeout 3, `hooks.json`/`config.toml`
`0600` und `.codex` `0700`; der Status war `configured` und `native-events`.
Ein synthetisches inhaltsfreies `SessionStart` antwortete exakt mit `{}` plus
Zeilenumbruch und setzte ausschließlich den Hook-Kanal von
`configuredUnverified` auf `observed` (zwei Ledgerbeiträge: Status und
Liveness), während OTel `configuredUnverified` blieb.

Der erste GUI-Umgebungslauf deckte einen echten Fehler auf: Unter
`PATH=/usr/bin:/bin:/usr/sbin:/sbin` wurde zwar das npm-installierte
`~/.npm-global/bin/codex` gefunden, dessen `#!/usr/bin/env node` aber nicht
aufgelöst; stderr wurde fälschlich als Versionsstring akzeptiert. Commit
`794a92a` erweitert den Probe-`PATH` deterministisch um bekannte
Installationsorte und das Verzeichnis der gefundenen CLI, trennt stderr,
verlangt Exitcode 0 und begrenzt/validiert stdout. Der wiederholte reale Smoke
lieferte danach korrekt `codex-cli 0.144.1`. Die echte Nutzerkonfiguration
wurde bei diesen Smokes nur gelesen; automatische Writes liefen ausschließlich
im temporären Provider-Home.

## Current built and running package — 2026-09-21

The ad-hoc universal bundle identifies source `946c070`, clean at build,
fingerprint `8b684c91…`. It is running from `dist/AISessionMonitor.app`;
the standalone manifest verifier passed after restart. Version 0.1.0 (1),
Direct-Beta, arm64 + x86_64. The older Applications copy was not replaced.
No public distribution occurred. G6/G7 must use this fingerprint.

## Previous built and running package — 2026-09-06

The locally signed universal bundle identified source `da3b4b2`, clean at
build. It ran from `dist/AISessionMonitor.app` until the 21 September swap.
Full executable and archive hashes, state migration, actual native UI
observations and remaining acceptance limits of that restart are in the
live restart report.
The Applications copy was not replaced then either. No public distribution
occurred. That fingerprint is retired for new acceptance.

## Historical built package — 2026-08-25

Dieser Abschnitt beschreibt das am 25. August 2026 gebaute lokale
Abnahmeartefakt. Seine Werte gelten ausschließlich für das per Manifest
fixierte Artefakt.

- Paket-Revision: `d54a69d0a9662609cef387026921b3691cf29b48`
- Paket-Quellzustand: **clean**
- Version/Build/Kanal: `0.1.0` (1), `Direct-Beta`
- Mindestversion: macOS 14 (Audit vom 29.07.2026; belegte Laufzeit macOS 26)
- Architekturen: `arm64`, `x86_64` (Universal Binary, per `lipo -info` in beiden
  Executables belegt)
- Signaturmodus: **ad-hoc** (`AISM_VERIFICATION_RUN=1`; keine
  Release-Credentials oder Notarisierung)
- Designated Requirement:
  `cdhash H"9b5c0f7dd7c54e4f69fc8cfe573ee08197afc6fa" or cdhash H"d101e9d0dfcdfbb795f53fcd38f17d827de72143"`
- Executable-SHA-256:
  `5f480e3c70456ae2a534bce402a01514f6c3177ab9ed88808b500af54488d66b`
- Relay-SHA-256 (`aism-relay`):
  `bddb5579cf2d5ee7a798eebbc3a8fe93ed12027a5b83f8846d3f0ac4d6629728`
- ZIP-SHA-256:
  `0efefede517e26fa59d20b5289706bd776381dc13f36d04a5c5e13bbb72a3af2`
- Buildmanifest: `dist/AISessionMonitor.build.json`
- Paket-Fingerprint:
  `3d3102afb36ee26dbcb5288002897394f54739b1c8c79cb49506b2145c32e2b6`
- Manifest-, Bundle-, Signatur-, Relay-, Architekturen- und ZIP-Prüfung:
  **bestanden** (`scripts/verify-installed-build.sh` und SHA-256-Check)
- Die vier Paket-Harnesses für Quellzustand, Dirty-Guard, Staging-Swap und
  Standalone-Verifier: **bestanden**. Der Standalone-Fall wurde außerhalb eines
  Git-Checkouts gegen ein echtes ZIP einschließlich Manipulationsfällen geprüft.
- Das Artefakt wurde bewusst **nicht gestartet oder nach `/Applications`
  installiert**. Es ist automatisierte lokale Paket-Evidenz, keine reale
  Provider-, Accessibility-, Host- oder Clean-Device-Abnahme.
- Der temporäre Abnahmeartefakt wurde nach der Verifikation zusammen mit dem
  Integrations-Worktree entfernt; die hier dokumentierten Manifest- und
  Hashwerte bleiben das historische Prüfprotokoll dieses Builds.

## Night run 2026-10-23 check sweep

Source: `main` at `ec0d8ad`, clean package tree before the sweep (package
fingerprint of that tree `eec10d95b738b04162d14fc869f939d85651fa8ec83ff3f9a2a680d99089c0f9`).
Swift commands ran with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`,
Python with `/opt/anaconda3/bin/python3`. Durations are wall clock on a shared
machine with parallel builds.

| Check | Command | Exit | Result |
| --- | --- | --- | --- |
| Full gate | `swift build --build-tests && swift test` | 0 | 0 warnings; 23 XCTest bundles, 3805 executed, 39 skipped, 0 failures; 281 s |
| Clean-room contract | `scripts/test-check-clean-room.sh` | 0 | all cases passed; 7 s |
| Readiness plan IDs | `scripts/test-collect-readiness-plan-ids.sh` | 0 | contract holds (130 IDs); <1 s |
| Lint contract | `scripts/test-lint-swift.sh` | 0 | fails closed as specified; 3 s |
| Dirty-tree packaging guard | `scripts/test-package-app-dirty-guard.sh` | 0 | all cases passed; 10 s |
| Relaunch staging swap | `scripts/test-rebuild-relaunch-swap.sh` | 0 | all cases passed; <1 s |
| Source state | `scripts/test-source-state.sh` | 0 | passed; <1 s |
| Installed-build verifier | `scripts/test-verify-installed-build.sh` | 1, then 0 | first run under the Command Line Tools: universal release build failed, x86_64 `@State` macro plugin `SwiftUIMacros` not found; fixed in the test script (Xcode fallback, same condition as `.claude/test-command`), rerun without `DEVELOPER_DIR` passed |
| Swift lint | `scripts/lint-swift.sh` | 1 | 3 rule findings: `Sources/AccountKit/OpenRouterPKCE.swift:90:9` OneVariableDeclarationPerLine (reported twice), `Tests/AccountKitTests/OAuthLoopbackListenerTests.swift:176:18` AlwaysUseLowerCamelCase (`XCTUnwrapAsync`); both from `164535f`. Fixed in the same run (declaration split, helper renamed to `unwrapAsync`): rerun exit 0, 0 rule findings, `swift test --filter AccountKitTests` 159 passed |
| Clean room | `scripts/check-clean-room.sh` | 1 | premise false on this machine (`claude` on PATH); rerun with `PATH=/usr/bin:/bin:/usr/sbin:/sbin`: exit 0, nothing detected, nothing written |
| Current docs | `scripts/check-current-docs.sh` | 1 | package fingerprint drift: this baseline still names `0ba94a83…`, source is `eec10d95…`; later checks in the script did not run |
| Acceptance harness (offline) | `python3 -m unittest discover -s Tests/AcceptanceHarnessTests` | 0 | 39 tests OK; the harness itself has no fixture mode, every run needs a real client executable and was not started |
| Idle CPU | `scripts/measure-idle-cpu.py` | not run | needs a packaged `dist/AISessionMonitor.app` (none in the worktree, packaging belongs to the distribution path) and launches the GUI app with a temp `HOME` but without `CFFIXED_USER_HOME` |
| DevKit maturity | `devkit reifegrad . --pruefen` | 0 | L1, 96 of 219; open: CIC-006, ENV-001, PRV-001, PRV-003, LEG-002, BCP-005, all owner, legal, account or real-environment work |

## Offene reale Freigabegates

- The current locally signed `da3b4b2` bundle has a completed bounded restart
  and synthetic native-UI smoke. R2–R7 still require their full real matrix
  on an unchanged identified candidate; the historical `d54a69d` ad-hoc
  artifact and the older Applications copy do not provide that evidence.
- Die reale [Navigationsmatrix](../guides/ax-test-matrix.md) mit Provider,
  Cursor/VS Code/Terminal, kalten und warmen Zielen, falschem Fenster derselben
  App, zwei Hosts, VoiceOver, mehreren Monitoren und Spaces ist offen.
- Historical Accessibility grants and host inventory are not current
  navigation acceptance. The UI driver's successful AX reads of the current
  panel do not establish the app's target-navigation permissions or behavior.
  Automation, revoke/regrant and the full real matrix remain open.
- Login-Start sowie Install-/Update-/Uninstallzyklen bleiben offen; siehe
  [System- und Bedienabnahme](system-acceptance-2026-07-27.md).
- Die zwei Fünfminuten-CPU/RSS-Reihen bei geschlossenem Panel stammen aus
  einem älteren Entwicklungsbundle. Auf dem aktuellen Bundle bleiben Panel
  offen/geschlossen, Warm-/Kalt-Navigation, Hook→sichtbare UI und
  Actuation→sichtbares Ziel formal neu zu erheben; siehe
  [Performanceprotokoll](performance-2026-07-29.md).
- Developer-ID-Signatur und Notarisierung sind weiterhin nicht erfolgt.
- Grok: Turn-Status und Fensterhost stützen sich live auf Local Source
  (`events.jsonl` + Ancestry). Installierter Hook-Pfad und manuelles Relay
  mit `--provider grok` sind belegt; natürliche Hook-Zustellung durch den
  Grok-Client in der geprüften Session war in der History nicht sichtbar
  (siehe `known-limitations.md`).

## Entscheidung

The current package contents pass their automated checks and are running as
a manifest-verified, ad-hoc universal bundle of source `946c070`. Real
host/provider acceptance and the wider release matrix remain open and must
be measured on this fingerprint, not on the retired September 6 bundle.

Ein öffentliches RC bleibt **No-Go**. Die reale Provider-, Navigations-,
VoiceOver-, System- und Performance-Matrix ist auf diesem Kandidaten offen.
Developer-ID-Signatur, Notarisierung, Clean-Device-Installation und externe
Freigaben sind ebenfalls nicht erfolgt.
