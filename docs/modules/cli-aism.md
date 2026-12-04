# AISMCLI and relay executables

The `aism` executable dispatches CLI/app modes. A second minimal
`aism-relay` executable is the packaged hook hot path and links only RelayKit
and HookContract.

**Layer:** Executable (product `aism`)  |  **Links AppKit:** links AppKitUI, but the headless paths never *call* AppKit
**Depends on:** all targets  |  **Used by:** the user and local agent-client hooks/adapters
**Source:** `Sources/AISMCLI/main.swift`  |  **Tests:** `Tests/AISMCLITests/` (black-box, drives the built binary)

## Why it exists

`main.swift` remains the user-facing CLI/app front door. `AISMRelay/main.swift`
is deliberately tiny: bounded stdin, redaction/delivery and owner-only offline
spooling. Keeping `aism relay` compatible makes hook migration reversible.

## Public API

None — it's an executable, not a library. Its "interface" is the command line. The dispatch is a `switch arguments.first ?? "app"` over:

| Command | What it does | Backed by |
|---|---|---|
| `relay` | read one hook payload from stdin, redact + send over the socket, exit 0; Codex response mode prints `{}` | [relay-kit.md](relay-kit.md) |
| `emit` | create one explicit content-free provider lifecycle event | [relay-kit.md](relay-kit.md) |
| `self-test` | nonce-checked local socket health probe without state mutation | [server-kit.md](server-kit.md) |
| `doctor` | read-only installation self-check with typed `{id, ok, reason}` results; exit 0 only when every check passes | [app-core.md](app-core.md) (`DoctorReport`) |
| `serve` | run the headless receiver (single-instance) and block | [server-host.md](server-host.md) |
| `status` | print the current sessions to stdout | [persistence.md](persistence.md) + [domain-core.md](domain-core.md) projections |
| `providers` | list canonical provider IDs and coverage | [domain-core.md](domain-core.md) |
| `install-hooks` | add the explicitly requested legacy/global relay hooks | [installer-kit.md](installer-kit.md) |
| `uninstall-hooks` | remove only the matching owned entries | [installer-kit.md](installer-kit.md) |
| `tracking status --json` | report sessions, decisions and additive provider-channel health | [installer-kit.md](installer-kit.md) |
| `tracking shadow --provider codex --json` | inspect only post-hardening Codex shadow evidence and gates | [domain-core.md](domain-core.md) |
| `help` / `--help` / `-h` | print usage | — |
| *(no argument)* / `app` | launch the menu-bar app | [app-kit-ui.md](app-kit-ui.md) |
| *(anything else)* | print usage to stderr, exit non-zero | — |

The separately packaged `aism-relay` also accepts `self-test --socket …` for
the onboarding flow. It branches before the ordinary provider-stdin reader,
exchanges only a nonce-bearing health frame and emits the same bounded
machine-readable success/failure shape. It never creates a provider event,
spool record, session or persisted state entry.

Shared flags include `--socket`, `--state`, `--settings`, `--provider-home`
(local-source and provider-config root, default `~`), the acceptance-only
`--preferences-suite` and `--legacy-preferences-suite`, `--relay-command`, provider/emit metadata and the
Codex-hook transport flag `--codex-hook-response`. Full details in
[guides/cli-reference.md](../guides/cli-reference.md).

`install-hooks`, `uninstall-hooks`, app launch maintenance and the one-time
`serve` startup reconcile share the same provider-setup decision. New decisions
are written only to the app bundle domain; the old CLI domain remains a
read-only compatibility source. The union fails closed on an unreadable domain,
and an explicit install uses a throwing revocation instead of overwriting
unknown preference data.

Which UserDefaults instance addresses that app domain is decided by
`PreferenceDomainPolicy` in [ui-model.md](ui-model.md), shared with the app
delegate. It matters because this binary is also the app executable inside the
bundle: from there the app domain is the process' own bundle identifier, which
`UserDefaults(suiteName:)` rejects, so it must be addressed through the standard
domain instead. An explicitly named `--preferences-suite` is never redirected
that way and still fails closed when it cannot be opened.

`PreferenceWriteSandboxPolicy` (AppCore) guards the two preference-writing
commands: a sandbox path flag (`--socket`, `--state`, `--settings`,
`--provider-home`) without `--preferences-suite` exits 2 before any write.
Each successful write names its domain on stderr.

## How it fits in

`main.swift` is the top of the dependency graph and links every target.
`aism-relay` is a separate low-level product with no AppKit/SwiftUI
dependency; black-box linkage tests enforce that boundary. `serve` and
`status` go through [server-host.md](server-host.md).

## Invariants & gotchas

- **Minimal packaged hot path.** Hooks prefer `aism-relay`; the transitional
  AppKit-linked `aism relay` path still never invokes AppKit and remains a
  fallback.
- **Codex stdout is exact.** Only `--codex-hook-response` prints `{}\n`, after
  the same bounded best-effort run. Without it both relay executables remain
  byte-silent on stdout.
- **`status` reflects reality safely.** It reads the state file and probes the socket: if no `serve`/app is reachable, it downgrades displayed `live` sessions to stale for display, so a standalone `status` after a crash never shows a dead session as confidently working.
- **No-arg launches the app.** That's what happens when the eventual `.app` bundle is double-clicked (LaunchServices passes no arguments); an unknown command is an error.
- **The launch path is not authoritative.** App mode supplies a live relay
  invocation derived from `proc_pidpath`; argv is only its fallback. The UI can
  therefore reconcile a bundle that is moved while its process remains alive.
- **The `app` case is main-actor-wrapped.** Because `AppRunner.runApp` is `@MainActor` and top-level `main.swift` is nonisolated, the launch is wrapped in `MainActor.assumeIsolated`.

## Tests

`Tests/AISMCLITests/` spawns both products: it drives relay/emit → serve →
status, checks state-neutral health, privacy and offline spooling, verifies
that `aism-relay` has no AppKit/SwiftUI linkage, round-trips structured hook
installation and verifies the provider matrix.
