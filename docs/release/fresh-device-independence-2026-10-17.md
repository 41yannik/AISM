# Fresh-device functional independence: sessions, window jump, quota

Date: 2026-10-17
Scope: Worker-session audit. Question: when a user downloads AISessionMonitor onto a
completely fresh device, do the three core functions work without prerequisites,
or do they degrade honestly? Session detection, window jump ("Fenstersprünge"),
and the usage-limit overview (quota, ADR-021).

Fresh device is defined as: no provider CLIs installed, no `~/.claude`, `~/.codex`,
`~/.grok`, `~/.qwen` and similar directories, no hooks installed, no state.json,
no keychain entries, no accessibility permission granted.

## Verdict

All three functions are functionally independent of prior setup. A fresh device
starts with an empty, honest UI: zero sessions shown as an explicit empty state,
no window-jump affordance acting on nothing, and every account reported
`notConnected` / `noRecentValue`. No function crashes, hangs, fabricates a state,
or makes a network call at launch. The remaining prerequisites are unavoidable
product facts (a provider CLI must exist for its sessions to exist; accessibility
permission is needed for the jump to activate a window; a provider must expose a
documented quota source for a quota number), and each is surfaced as visible
guidance rather than hidden failure.

## Method

Static code audit of the three pipelines (three parallel scouts, 2026-10-17,
worktree `feat/cursor-muse-gemini-antigravity`), plus the automated contract gate
in the test suite. No app launch against real provider configurations (worker
boundary); the real-device acceptances stay open per the
[current technical baseline](current-technical-baseline.md) and README status.

## Finding 1: Session detection

**Degradation, never fabrication.** Every local file source guards on an absent or
unreadable roster and returns `ScanResult(sessions: [], rosterReadable: false)`:
"unknown", never "nothing running". This is explicit design:
`Sources/SessionSourceKit/ClaudeCodeLocalSource.swift:89-94` (comment at :90), same
pattern in `CodexLocalSource.swift:57`, `GrokLocalSource.swift:85`,
`KimiCodeLocalSource.swift:87`, `QwenCodeLocalSource.swift:68`. The scanner counts
these as `unreadableSources` and never treats a dark roster as evidence of absence
(`LocalSourceScanner.swift:227-246`, `:542-549`).

**No crash on empty HOME.** `ProviderVersionDetector.detectAll()` omits any provider
whose CLI is absent (`Sources/InstallerKit/ProviderVersionDetector.swift:35-49`); the
`--version` probe never runs when the executable is missing, and a failed launch
returns nil (`:224-231`). `configHomeSignals` misses mean "not configured"
(`:72-85`). At launch and every 60 s, `AppDelegate` skips the unattended reconcile
when nothing is detected (`Sources/AppKitUI/AppDelegate.swift:567-574`, `:691-702`).

**Onboarding is consent-gated and non-blocking.** First launch shows onboarding
(`AppDelegate.swift:598-600`); the tools page is a read-only projection of account
evidence into `signedIn` / `detected` / `notInstalled` rows
(`Sources/AppCore/OnboardingToolsProjection.swift:35-88`), where unknown or
unreadable account states are never turned into found tools (`:70-79`). Declining
consent is a supported outcome (`Sources/AppCore/OnboardingSetupModel.swift:97-104`,
`:115-120`). With no state.json, `FileStateStore` starts from empty
(`Sources/Persistence/FileStateStore.swift:88-89`).

**Zero-prerequisite path.** Install the app → onboard → when a provider CLI later
appears, it is detected within 60 s and hooks are installed automatically; until
then the UI is empty. No manual configuration, no network, no accessibility needed
for detection.

## Finding 2: Window jump

**Pipeline.** Panel row click → `startNavigation` gated by
`NavigationActivationPolicy.mayActivateWindow` (only `sessionRowClick` /
`remedyClick` activate, `Sources/AppCore/NavigationActivationPolicy.swift:19-28`) →
`NavigationController.navigate` → `NavigationPlanner.plan`
(`Sources/AdapterCore/NavigationPlanner.swift:21-42`, only unique + fresh ≤ 10 s
navigates) → `CorrelationScorer.resolve`
(`Sources/CorrelationCore/CorrelationScorer.swift:101-147`) →
`WindowResolutionService` (`Sources/AppCore/WindowResolutionService.swift:96-140`).

**No accessibility permission on a fresh device.** Not silent, not a crash. Every
jump attempt checks `AXTrust.isTrusted()` first
(`Sources/AccessibilityKit/AXTrust.swift:8-10`;
`NavigationController.swift:283, 359, 551`); the system prompt fires only from an
explicit click (`AXTrust.requestWithPrompt()`, `AppDelegate.swift:1468-1477`).
Failure surfaces as visible German feedback with a remedy button ("Zugriff
erbitten" / open System Settings): ambiguous-without-AX maps to
`.unavailable(.axDenied)` (`NavigationController.swift:1029-1037`), and the
AX-denied remedy replaces a retry (`:359-370`). Without the permission, resolution
degrades to the permission-free WindowServer inventory
(`WindowResolutionService.swift:102-136`). Granting the permission later never
auto-navigates (`NavigationActivationPolicy.swift:30-34`, `AppDelegate.swift:1452`).

**Ambiguity can never auto-activate a window.** Enforced at three layers:
`NavigationPlanner.plan` refuses ambiguous resolutions (`NavigationPlanner.swift:33-34`);
`CorrelationScorer` returns `.ambiguous` when the lead over the runner-up is too
small (`CorrelationScorer.swift:143-146`); `NavigationVerifier.verify` only claims
"Seen" on an exact token match of the observed focused window
(`Sources/AdapterCore/NavigationVerifier.swift:38-63`), with
`frontmostUnreadable` / `unverifiable` as explicit non-claims. Ambiguity is resolved
only by an explicit user pick from the window chooser
(`NavigationController.swift:316-331`, chooser only when trusted, `:280-285`).

**Zero sessions.** No candidates → `.unbound` → refuse with `.noResolution` →
"Kein passendes Fenster gefunden" (`NavigationController.swift:1212, 1150`). The
panel shows the explicit `EmptyStateKind.noSessions` state
(`Sources/UIModel/EmptyState.swift:23-40`). `AXClient` returns
`.failure(.notTrusted)` rather than throwing
(`Sources/AccessibilityKit/AXClient.swift:188, 322, 354`); enumeration failures are
collected (`WindowResolutionService.swift:126-133`). No crash path found.

## Finding 3: Quota (usage-limit overview, ADR-021)

**Honest empty states.** Every account starts as
`cliSignIn: .unknown, key: .none, quota: .notConnected`
(`Sources/AppCore/AccountsModel.swift:350`); an unconnected account resolves to
`.notConnected` and is hidden from the overview while counted in the footer
(`AccountsModel.swift:1318-1321`, `Sources/UIModel/UsageOverview.swift:391-437`).
Settings show "Nicht verfügbar" (`Sources/AppKitUI/SettingsPages.swift:950`;
`AccountQuotaState.notConnected` documented at
`Sources/DomainCore/AccountQuota.swift:114-117`). `.noRecentValue`, `.unavailable`
and `.failed` each carry their own honest note (`UsageOverview.swift:523-536`).

**No quota number without prerequisites, and that is stated.** Claude falls back to
the status-line snapshot file, absent file → `.noRecentValue`
(`AccountsModel.swift:1393-1396`); Codex falls back to live rollout / session logs,
absent → `.noRecentValue` (`:1440-1442`), with wording "Noch kein Limit von
Claude/Codex" and the "Aktualisieren" hint (`UsageOverview.swift:55-65`, `:517-520`).
Providers without a documented source show the "Der Anbieter stellt kein Kontingent
bereit" card (`UsageOverview.swift:490-512`).

**Network is double-gated and launch-free.** Balance requests run only inside a
refresh pass started from `surfaceDidOpen()` or a manual refresh
(`AccountsModel.swift:388-407`, `UsageOverviewView.swift:92-98`,
`SettingsPages.swift:187`), and only after a key read returns `.value`. A missing
key short-circuits to `.notConnected` before any fetch (`AccountsModel.swift:1346-1355`).
Startup runs only `refreshProviderVersions` and `refreshHealth`
(`AppDelegate.swift:574, 589-596`); no CLI probe spawns when the executable is
absent (`ProviderVersionDetector.swift:45-49, 299-303`), and probes are bounded
(3 s timeout, output cap, `:145-164, 185-260`).

**Keychain is silent on first launch.** All refresh reads use the non-interactive
policy (`Sources/AccountKit/AccountSecretStore.swift:5-25, 55-62`);
`errSecItemNotFound` classifies as `.missing` (`:41-49`) and reads as "no key". Only
the explicit "Zugriff erlauben …" action reads interactively. `inaccessible` items
get an honest card note (`UsageOverview.swift:384-388, 430-436`).

## Test evidence

`swift build --build-tests` and `swift test` run on this worktree at audit time;
result recorded below. The automated contract gate derives its providers from
`AIProviderCatalog.all` and proves the shared relay/emit boundary over the real
socket path, including independent-session fusion and privacy admission
([provider-integrations](../guides/provider-integrations.md), section
"Verifikation pro Client").

- Live headless check, fresh HOME (2026-10-17, this machine's build,
  `HOME`/`CFFIXED_USER_HOME` redirected to an empty temp directory per the
  worker boundary): `aism providers` exit 0 with the honest catalog (columns
  `installer`/`source`/`relay-flag`/`detected`); `aism sources` exit 0 with every
  provider at "nicht lesbar oder keine Pfade angenommen", the live form of
  "unreadable roster = unknown, never nothing running"; `aism status` exit 0
  with "no sessions". The temp HOME stayed empty afterwards (only the prefs
  directory created by the check itself), so the headless commands wrote
  nothing into the simulated fresh device. Note: `detected=yes` rows appear
  even in the empty HOME because detection probes the system-wide `PATH` and
  this machine has the CLIs installed; on a truly fresh device those rows read
  `no`, which changes nothing about the degradation contract.
- Build: `swift build --build-tests` green on 2026-10-17 (44.76 s), run with
  `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` per the frozen gate
  in `.claude/test-command` (the active Command Line Tools ship no XCTest; the
  first build attempt without the switch failed with `no such module 'XCTest'`,
  a known environment case documented in the gate file, not a code defect).
- Tests: `swift test` full suite green on 2026-10-17 12:11, exit 0: 3541
  executed, 39 skipped, 3502 passed, 0 failures. The immediately preceding run
  of the same unchanged code reported failures in `AppKitUITests` and
  `AppCoreTests`. Its log was not kept, so the failing test names are unknown;
  open item 4 below tracks it.

## Open items for implementation (for the reviewer)

1. The code-level guarantees above rest on static audit and unit tests. The
   real-device matrix (first launch on a clean macOS account, permission grant and
   revocation mid-session, first open of the usage overview with no keychain
   entries) remains the open acceptance named in the README status table. A
   scripted clean-account smoke would close the gap between "unit-proven" and
   "device-proven".
2. `OnboardingToolsProjection.swift` was uncommitted when this audit ran; the
   audit describes that version, later committed as `fix: count signed-out as
   evidence only when a sign-in check exists`. The review should confirm it
   preserves the "unknown is not evidence" rule.
3. Fresh-device first-run latency depends on the 60 s provider re-check; if product
   wants faster pickup of a CLI installed after onboarding, that is a tuning
   decision, not a correctness gap.
4. Possible flake: one full run on 2026-10-17 failed in `AppKitUITests` and
   `AppCoreTests`, and the rerun of the same code was green. If a later full run
   fails there again, keep its log and record the test names here.
