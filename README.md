# AISessionMonitor

[![CI](https://github.com/41yannik/AISM/actions/workflows/ci.yml/badge.svg)](https://github.com/41yannik/AISM/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-black.svg)](LICENSE)

**See all your AI coding sessions in one place.** AISessionMonitor (AISM) is a macOS menu-bar app that shows which sessions in Claude Code, Codex, Cursor and other AI coding tools are working, waiting for you, or done. It runs locally and never stores prompts, answers or notification text.

[Website](https://aisessionmonitor.yannik-h-huber.de) · [Download v0.1.2](https://github.com/41yannik/AISM/releases/tag/v0.1.2) · [Documentation](docs/README.md)

![AISessionMonitor compact signal rail in dark chrome showing live AI coding session beacons](website/assets/snapshot-compact-rail.png)

## What it does

- **One rail in the menu bar.** Every running session is a beacon: working, waiting for input, finished, stale or uncertain.
- **One board on click.** The rail expands into a fixed 760×440 overview with a status legend and a session table. The panel always floats above other windows across all Spaces.
- **Jump to the session.** Click a row to bring its terminal or editor window to the front (optional Accessibility access).
- **No guessing.** When the evidence is unclear or stale, AISM shows "uncertain" instead of a confident status.

![AISessionMonitor expanded fixed 760x440 Session Board showing status legend and active sessions](website/assets/snapshot-session-board.png)

## Install

Apple silicon (`arm64`), macOS 14 or later.

1. Download `AISessionMonitor-0.1.2.dmg` and `AISessionMonitor-0.1.2.dmg.sha256` to the same folder. In that folder, run `shasum -a 256 -c AISessionMonitor-0.1.2.dmg.sha256`. [GitHub release](https://github.com/41yannik/AISM/releases/tag/v0.1.2)
2. Open the disk image and drag `AISessionMonitor.app` into `/Applications`.
3. If Gatekeeper blocks the first launch of the ad hoc signed, unnotarized app, allow it for this copy.
   - On macOS 15 and later, open **System Settings > Privacy & Security > Open Anyway** after attempting to launch the app.
   - On macOS 14, right-click the app, choose **Open** and confirm **Open**.
4. A 3-step setup connects your AI tools, asks for optional Accessibility access and runs a local self-test.

Updating to a newer pre-release can reset the Accessibility permission. If jumping to windows stops working, enable AISM again under **Privacy & Security > Accessibility**. Details: [getting started](docs/guides/getting-started.md).

## Works with

| Maturity | Tools |
| --- | --- |
| Live-observed (full end-to-end acceptance open) | Claude Code, Codex, Antigravity |
| Beta | Grok, OpenCode, Meta Muse, Kimi Code, Qwen Code, Xiaomi MiMo, Cursor, Gemini CLI |
| Experimental | Cline, Factory Droid, Mistral Vibe, Kilo Code |
| Opt-in quota and balance accounts | DeepSeek, OpenRouter, Z.ai GLM |

Window jumping works with Cursor, Terminal, VS Code, Antigravity, Windsurf, Zed, iTerm2, Ghostty and Warp. How each tool is connected: [provider integrations](docs/guides/provider-integrations.md). What is not verified yet: [known limitations](docs/release/known-limitations.md).

## Privacy

- **Local only.** Session tracking runs on your Mac. No account, no analytics, no crash uploader, no cloud backend.
- **Nothing sensitive leaves the hooks.** Prompts, answers and raw notification text never cross the relay. The relay talks over an owner-only Unix socket, the OTLP receiver binds to `127.0.0.1`.
- **Two network calls, both opt-in.** Quota checks for providers where you stored your own key, and a manual update check with a signed manifest.

Full boundary: [IPC and privacy](docs/architecture/ipc-and-privacy.md).

## Build from source

Needs macOS 14+, Swift 5.9+ and a full Xcode installation. No third-party Swift packages.

```bash
git clone https://github.com/41yannik/AISM.git
cd AISM
./scripts/package-app.sh --adhoc   # builds dist/AISessionMonitor.app
swift test                         # runs the test suite
```

`swift run aism` starts an isolated development build that never touches your real tool configurations. More in the [development guide](docs/guides/development.md).

## Uninstall

```bash
/Applications/AISessionMonitor.app/Contents/MacOS/AISessionMonitor uninstall-hooks
```

This removes only AISM's own hooks and keeps everything else in your tool configs. Then quit AISM from the menu bar and delete the app, `~/.config/ai-session-monitor` and `~/Library/Application Support/AISessionMonitor`.

## Status

`v0.1.2` (build 5) is a public pre-release for Apple silicon. It improves session discovery during overlapping scans, Antigravity process detection, window selection and account-specific quota display. It groups routine session writes over 30 seconds and flushes accepted updates on a normal quit. The bundled relay skips new hook events while the monitor is closed. Startup can recover older queue files, and events can be dropped if the receiver is busy or shuts down during delivery. Multi-account session tracking remains gated pending per-client isolation checks. [Release notes](https://github.com/41yannik/AISM/releases/tag/v0.1.2)

Developer ID signing and notarization are pending. [Distribution](docs/release/distribution.md) · [Technical baseline](docs/release/current-technical-baseline.md) · [Architecture](docs/architecture/overview.md)

## Contributing

Issues and pull requests are welcome. Read [CONTRIBUTING](CONTRIBUTING.md), the [security policy](SECURITY.md) and the [Code of Conduct](CODE_OF_CONDUCT.md) first.

## License

MIT. See [LICENSE](LICENSE).
