# AISessionMonitor

[![CI](https://github.com/41yannik/AISM/actions/workflows/ci.yml/badge.svg)](https://github.com/41yannik/AISM/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-black.svg)](LICENSE)

AISessionMonitor (AISM) is a privacy-first macOS menu-bar app that tracks local AI coding sessions. It shows which sessions are working, waiting for input, finished, stale, or uncertain, without storing prompts, answers, or raw notification text.

Website: [https://aisessionmonitor.yannik-h-huber.de](https://aisessionmonitor.yannik-h-huber.de)
Releases: [GitHub Releases](https://github.com/41yannik/AISM/releases)

> **Release status (2026-12-04):** Source code is open source under the MIT License. Pre-built `v0.1.0` disk images are published as **ad-hoc signed GitHub Pre-Releases** for Apple silicon (`arm64`). Notarized direct downloads remain `NO-GO` until Apple Developer ID signing, notarization, and full real-machine host/provider acceptance are complete. See [oss-release-decision-2026-12-04.md](docs/release/oss-release-decision-2026-12-04.md).

## Why it exists

Running multiple AI coding assistants across terminals and editors forces constant window switching just to see what is still running or waiting for input. AISessionMonitor collects small, allowlisted lifecycle events locally and presents them in one explainable menu-bar panel. The panel always floats above other windows across all Spaces and expands from its compact signal rail into a fixed 760×440 overview with a status legend and session table.

The core rule is **correctness over coverage**: uncertain, ambiguous, or stale evidence is never shown as a confident live status.

## Visual overview

![AISessionMonitor compact signal rail in dark chrome showing live AI coding session beacons](website/assets/snapshot-compact-rail.png)
*Compact signal rail: sits calmly in the menu bar and surfaces active, waiting, and finished sessions without crowding your workspace.*

![AISessionMonitor expanded fixed 760x440 Session Board showing status legend and active sessions](website/assets/snapshot-session-board.png)
*Expanded Session Board: fixed 760×440 overview with status legend, evidence confidence, and verified click-to-focus window navigation.*

![AISessionMonitor local-only privacy and allowlisted IPC flow diagram](website/assets/snapshot-privacy-flow.png)
*Local privacy boundary: allowlisted lifecycle events flow over an owner-only Unix socket with zero prompt text, answers, or telemetry.*

## Quickstart & Setup Guide

### Option A: Download the GitHub Pre-Release (ad-hoc DMG)

Download `AISessionMonitor-0.1.0.dmg` and `AISessionMonitor-0.1.0.dmg.sha256` from [GitHub Releases](https://github.com/41yannik/AISM/releases) (Apple silicon `arm64`, macOS 14+).

1. Verify the SHA-256 checksum before opening the disk image:

   ```bash
   shasum -a 256 -c AISessionMonitor-0.1.0.dmg.sha256
   ```

   If verification fails, delete the file and do not install it.

2. Open `AISessionMonitor-0.1.0.dmg` and drag `AISessionMonitor.app` into `/Applications`.

3. Clear Gatekeeper for the ad-hoc signed build (one-time per build):
   - **macOS 15 and later:** Launch `/Applications/AISessionMonitor.app` once (macOS blocks the first launch), then open **System Settings -> Privacy & Security -> Open Anyway** and confirm with your account password. Alternatively, remove the quarantine attribute in Terminal before launching:

     ```bash
     xattr -dr com.apple.quarantine /Applications/AISessionMonitor.app
     ```

   - **macOS 14:** Right-click `/Applications/AISessionMonitor.app`, choose **Open**, and confirm **Open** in the dialog.

4. AISessionMonitor starts in the menu bar and opens the 3-step first-run onboarding.

> **Honest note on ad-hoc updates:** Because the pre-release DMG is ad-hoc signed rather than signed with an Apple Developer ID, replacing `/Applications/AISessionMonitor.app` with a newer ad-hoc build can reset macOS **Accessibility** and **AppleEvents** grants. If verified window jumping stops working after an update, re-enable AISessionMonitor under **System Settings -> Privacy & Security -> Accessibility**.

### Option B: Build from Source

Requirements: macOS 14+, Swift 5.9+, and a **full Xcode installation** (Command Line Tools alone do not include XCTest or app packaging tooling). AISessionMonitor has zero third-party Swift package dependencies.

```bash
git clone https://github.com/41yannik/AISM.git
cd AISM
./scripts/package-app.sh --adhoc
```

`./scripts/package-app.sh --adhoc` builds and packages `dist/AISessionMonitor.app`, a ZIP archive, SHA-256 checksums, and `dist/AISessionMonitor.build.json`. Copy `dist/AISessionMonitor.app` to `/Applications` or launch it directly.

Note: running `swift build` alone compiles the SwiftPM targets and CLI binary under `.build/`, not a macOS `.app` bundle.

To run the full automated test suite and launch an isolated development binary without touching your real provider configurations:

```bash
swift build --build-tests
swift test
swift run aism
```

## Connecting local AI tools

### 1. Automatic 3-step onboarding (installed app)

On first launch, `/Applications/AISessionMonitor.app` opens a resumable 3-step setup:

1. **Choose local status sources:** Installs AISM-owned hooks for detected providers while backing up existing files and preserving foreign configuration. Malformed, unreadable, or globally disabled provider configs fail closed and are never rewritten.
2. **Optional Accessibility access:** Grants window correlation for verified click-to-focus navigation (optional; session monitoring works without it).
3. **Session-free system check:** Runs `aism-relay self-test` with a random health nonce against the local Unix socket, using zero network calls and creating no session state.

Managed hooks point to a stable relay copy next to the event socket (`~/.config/ai-session-monitor/bin/aism-relay` for the installed app) rather than into a build folder or app bundle.

### 2. Verify your setup from the CLI

Run the read-only health check and machine-readable tracking snapshot against your installed app:

```bash
/Applications/AISessionMonitor.app/Contents/MacOS/AISessionMonitor doctor
/Applications/AISessionMonitor.app/Contents/MacOS/AISessionMonitor tracking status --json
```

> **Development vs. installed environment:** Unbundled runs (`swift run aism ...` or `.build/.../aism`) automatically target the isolated development environment (`~/.config/ai-session-monitor-dev/events.sock`, `~/Library/Application Support/AISessionMonitor-Dev`, OTLP port `43184`, Keychain service `...accounts.dev`, no login item) and refuse writes to real provider configurations. Use the installed `/Applications/AISessionMonitor.app/Contents/MacOS/AISessionMonitor` binary when checking or managing your real local AI tools.

## Supported AI clients

AISessionMonitor distinguishes between integrations with live-observed local hooks, probes, and session sources and integrations that are implemented as beta, experimental, or status-only adapters. Full real-system E2E acceptance across all providers remains open; see [known limitations](docs/release/known-limitations.md).

| Client | Evidence channels | Maturity |
| --- | --- | --- |
| **Claude Code** | Managed hooks, local structural session source, official status-line quota bridge | Live-observed (local hooks, session source & quota bridge; full E2E open) |
| **Codex** | Managed hooks, local OTLP receiver, controlled App Server, local rollout source | Live-observed (local hooks, rollout source & windows; full E2E open) |
| **Antigravity** | Managed hooks, local `brain` structural step logs, CLI `statusLine` quota bridge | Live-observed (local hooks, step logs & CLI limits; full E2E open) |
| **Grok** | Managed hooks, local session files (session totals, rate-limit state, child-process liveness) | Beta (live B7 terminal-close check open) |
| **OpenCode** | Managed plugin/hooks, local source, opt-in Go usage endpoint (`opencode.ai`) | Beta (live usage probe checked) |
| **Meta Muse** | Managed hooks, `muse sessions --json` source, `no_allowance` handling | Beta (live probe checked) |
| **Kimi Code** | Managed hooks, local structural source, opt-in balance endpoint (`api.moonshot.ai`) | Beta / experimental |
| **Qwen Code** | Managed hooks, local structural source | Beta / experimental |
| **Xiaomi MiMo** | Managed hooks, read-only SQLite metadata source | Beta / experimental |
| **Cursor** | Managed hooks, host window correlation, opt-in Team Spend endpoint (`api.cursor.com`) | Beta / experimental |
| **Gemini CLI** | Managed hooks, declared status-only adapter | Beta / experimental |
| **Cline, Factory Droid, Mistral Vibe, Kilo Code** | Managed hooks / declared status-only adapters | Experimental |
| **DeepSeek, OpenRouter, Z.ai GLM** | Usage-account balance/key integrations (OpenRouter OAuth PKCE, DeepSeek balance API) | Opt-in quota/key accounts |

Host window correlation supports Cursor, Terminal, VS Code, Antigravity, Windsurf, Zed, iTerm2, Ghostty, and Warp with conservative, click-owned verified navigation (real-system host acceptance matrix remains open; see [known limitations](docs/release/known-limitations.md)).

## Privacy and network boundary

- **Local by default:** All session tracking runs locally on your Mac. Prompts, answers, raw notification text, and persistent full window titles never cross the allowlisted relay or OTLP boundary.
- **Owner-only IPC:** The relay communicates over an owner-only Unix domain socket (`0600` inside a `0700` directory). The local OTLP receiver binds strictly to `127.0.0.1`.
- **Zero telemetry:** No analytics, no crash uploader, no cloud backend, no AISM account.
- **Only two opt-in outbound network surfaces:**
  1. **Provider quota and balance checks ([ADR-021](docs/architecture/adr-021-provider-accounts-and-quota-sources.md)):** Only for documented endpoints (`openrouter.ai`, `api.deepseek.com`, `api.moonshot.ai`, `opencode.ai`, `api.anthropic.com`, `api.openai.com`, `management-api.x.ai`, `api.cursor.com`), only with a user-stored Keychain key, and only while the usage overview or Settings is open (plus the one-time OpenRouter OAuth PKCE key exchange when initiated by the user).
  2. **Manual update check ([ADR-027](docs/architecture/adr-027-zero-dependency-update-check.md)):** Strictly user-triggered HTTPS `GET` to `https://aisessionmonitor.yannik-h-huber.de/latest.json` using an ephemeral session (no cookies, no cache, neutral `User-Agent`, suppressed `Accept-Language`, no version/OS/locale headers, Ed25519 signature verification via `CryptoKit`, fail-closed browser hand-off only).

## Architecture

```mermaid
flowchart LR
    H["Local agent lifecycle hooks"] --> R["aism relay"]
    O["Local OTLP protobuf"] --> F["allowlist parser"]
    A["Controlled Codex App Server / ACP"] --> B["runtime bridge"]
    E["Explicit host adapters"] --> X["aism emit"]
    X --> R
    R -->|allowlisted NDJSON| S["Unix socket server"]
    B --> S
    F --> ST
    S --> Q["ordered ingestion"]
    Q --> ST["SessionStore actor"]
    ST --> D["pure evidence reducer"]
    D --> P[("atomic V6 state / evidence ledgers")]
    D --> V["deterministic FusionEngine"]
    V --> UI["menu bar and panel"]
```

`DomainCore` is pure, deterministic, and independent of AppKit and concurrency infrastructure. `UIModel` holds testable presentation logic without importing AppKit. `AppCore` coordinates state on the main actor, and `AppKitUI` stays thin.

See [docs/architecture/overview.md](docs/architecture/overview.md) for the module dependency map and full data flow.

## Clean uninstall

1. Remove all AISM-owned provider hooks cleanly (this backs up modified files, leaves all foreign hooks and settings intact, and records an opt-out so hooks are not silently reinstalled):

   ```bash
   /Applications/AISessionMonitor.app/Contents/MacOS/AISessionMonitor uninstall-hooks
   ```

2. Quit AISessionMonitor from the menu bar (right-click the status icon -> **Quit**) so the local Unix socket unlinks cleanly.

3. Remove the application bundle and optional local state/runtime directories:

   ```bash
   rm -rf /Applications/AISessionMonitor.app
   rm -rf ~/.config/ai-session-monitor
   rm -rf ~/Library/Application\ Support/AISessionMonitor
   ```

   If you also tested unbundled development builds (`swift run aism`), you can remove the isolated dev directories:

   ```bash
   rm -rf ~/.config/ai-session-monitor-dev
   rm -rf ~/Library/Application\ Support/AISessionMonitor-Dev
   ```

4. Optionally remove AISessionMonitor from **System Settings -> Privacy & Security -> Accessibility** if you granted window-navigation access.

## Development status

Current state on `main` (2026-12-04). Technical measurements live in [docs/release/current-technical-baseline.md](docs/release/current-technical-baseline.md).

| Area | Status | Evidence |
| --- | --- | --- |
| Core ingestion, state V6, evidence fusion | Complete | `Tests/DomainCoreTests`, `Tests/ServerKitTests`, `Tests/SessionStoreKitTests`, `Tests/PersistenceTests` |
| Menu-bar shell, rail/board panel, settings, onboarding | Complete in code; real login-item/update cycles open | `Tests/AppCoreTests`, `Tests/AppKitUITests` |
| Window correlation (9 host profiles) | Implemented; real-host matrix open | `Tests/AccessibilityKitTests`, [known limitations](docs/release/known-limitations.md) |
| Provider hooks, sources, and opt-in quotas | Implemented; live sign-in matrix partially verified | [provider integrations](docs/guides/provider-integrations.md) |
| Zero-dependency Ed25519 update check (ADR-027) | Implemented for `aisessionmonitor.yannik-h-huber.de` | `Sources/UpdateCheckKit`, [ADR-027](docs/architecture/adr-027-zero-dependency-update-check.md) |
| Open-source release (MIT) & GitHub Pre-Release DMG | GO (ad-hoc `arm64` DMG) | [oss-release-decision-2026-12-04.md](docs/release/oss-release-decision-2026-12-04.md) |
| Developer ID signing & notarized direct download | NO-GO (awaiting Developer ID and real-machine acceptance) | [distribution.md](docs/release/distribution.md) |

## Documentation

- [Documentation index](docs/README.md)
- [Getting started](docs/guides/getting-started.md)
- [Development guide](docs/guides/development.md)
- [Provider integrations](docs/guides/provider-integrations.md)
- [Architecture overview](docs/architecture/overview.md)
- [IPC and privacy](docs/architecture/ipc-and-privacy.md)
- [Packaging guide](docs/guides/packaging.md)
- [CLI reference](docs/guides/cli-reference.md)
- [Known limitations](docs/release/known-limitations.md)
- [Contributing](CONTRIBUTING.md)
- [Security policy](SECURITY.md)
- [Code of Conduct](CODE_OF_CONDUCT.md)

## License

MIT License. See [LICENSE](LICENSE) for full terms.
