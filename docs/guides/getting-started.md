# Getting started

How to install, build, connect, and verify AISessionMonitor (MIT License) on macOS.

## Prerequisites

- **macOS 14 or newer** (Apple silicon `arm64` for the pre-built GitHub Pre-Release DMG). Real-system checks exist for macOS 26; the full macOS 14.x system matrix remains open (see [known limitations](../release/known-limitations.md)).
- **For building from source only: a full Xcode installation** (not just Command Line Tools). The test suite uses XCTest, which ships with Xcode. If `swift test` reports `no such module 'XCTest'`, install Xcode from the App Store and run:

  ```bash
  sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
  sudo xcodebuild -license accept
  sudo xcodebuild -runFirstLaunch
  ```

- **Zero third-party dependencies.** AISessionMonitor uses only Apple system frameworks. There is nothing to install via Homebrew or fetch from external package registries.

## Option A: Install the GitHub Pre-Release (ad-hoc DMG)

Download `AISessionMonitor-0.1.0.dmg` and `AISessionMonitor-0.1.0.dmg.sha256` from [GitHub Releases](https://github.com/41yannik/AISM/releases).

1. Verify the checksum:

   ```bash
   shasum -a 256 -c AISessionMonitor-0.1.0.dmg.sha256
   ```

   If verification fails, delete the image and do not install it.

2. Open `AISessionMonitor-0.1.0.dmg` and drag `AISessionMonitor.app` into `/Applications`.

3. Allow the ad-hoc signed app past Gatekeeper (one-time per build):
   - **macOS 15 and later:** Launch `/Applications/AISessionMonitor.app` once (macOS blocks it), then open **System Settings -> Privacy & Security -> Open Anyway** and confirm with your password. Or clear the quarantine attribute in Terminal before launching:

     ```bash
     xattr -dr com.apple.quarantine /Applications/AISessionMonitor.app
     ```

   - **macOS 14:** Right-click `/Applications/AISessionMonitor.app`, choose **Open**, and confirm **Open**.

4. Launch the app. It appears as a neutral status item in the menu bar and opens the 3-step first-run onboarding.

> **Note on ad-hoc updates:** Because the pre-release DMG is ad-hoc signed rather than signed with an Apple Developer ID, replacing `/Applications/AISessionMonitor.app` with a newer ad-hoc build can reset macOS **Accessibility** and **AppleEvents** grants. Re-enable AISessionMonitor under **System Settings -> Privacy & Security -> Accessibility** if window jumping stops after an update.

## Option B: Build from Source

```bash
git clone https://github.com/41yannik/AISM.git
cd AISM
./scripts/package-app.sh --adhoc
```

`./scripts/package-app.sh --adhoc` builds and packages `dist/AISessionMonitor.app`, a ZIP archive, SHA-256 checksums, and `dist/AISessionMonitor.build.json`. See the [packaging guide](packaging.md) for signing and distribution details.

To compile, run the automated test suite, and launch an isolated development binary:

```bash
swift build --build-tests
swift test
swift run aism
```

### Isolated development environment

An unbundled binary (`swift run aism` or `.build/.../aism`) automatically resolves to the isolated **development** environment:

- Socket: `~/.config/ai-session-monitor-dev/events.sock`
- Data root: `~/Library/Application Support/AISessionMonitor-Dev` (state, provider home, and preferences plist)
- Local OTLP port: `43184`
- Keychain service: `de.yannik.AISessionMonitor.accounts.dev`
- Login item: disabled; global hotkey: off

These defaults share no path, port, or preference domain with an installed `/Applications/AISessionMonitor.app`. `AISM_ENVIRONMENT=production` is ignored for unbundled binaries. `AISM_ENVIRONMENT=test` requires `AISM_TEST_ROOT=<absolute dir>` or exits with status `2`. Run `swift run aism help` to print the resolved environment and defaults.

## Using the menu bar and panel

AISessionMonitor places a small, neutral status item in the menu bar. It stays neutral and clickable at every session count; session colors live inside the panel.

- **Left-click** the menu-bar icon (or press **⌥⌘M**) to toggle the compact horizontal signal rail.
- **Right-click** (or Control-click) the menu-bar icon for **Diagnose...** and **Quit**.
- The panel always floats above other windows across all Spaces and is not freely resizable.
- Its top-right control expands the compact rail into the fixed 760×440 **Session Board** with status legend and session table.
- Health and navigation feedback appear in a separate accessory so they never resize the rail. Closing always reopens compact.

## Connect local AI tools and verify

### 1. Automatic 3-step onboarding

On first launch, the installed app runs a resumable 3-step setup:

1. Installs AISM-owned local status sources for detected providers (backing up existing configs and preserving foreign entries; malformed or unreadable files fail closed).
2. Keeps Accessibility optional for verified click-to-focus window navigation.
3. Runs `aism-relay self-test`, exchanging a random health nonce with the local Unix socket with zero network calls and no session state created.

Managed hooks point to the stable relay copy beside the socket (`~/.config/ai-session-monitor/bin/aism-relay` for the installed app) rather than into a build folder or app bundle.

### 2. CLI diagnostics

Check installation health and inspect the live tracking snapshot for the installed app:

```bash
/Applications/AISessionMonitor.app/Contents/MacOS/AISessionMonitor doctor
/Applications/AISessionMonitor.app/Contents/MacOS/AISessionMonitor tracking status --json
```

Remember that `swift run aism doctor` checks the isolated development environment (`~/.config/ai-session-monitor-dev`), not `/Applications/AISessionMonitor.app`.

Start a supported client session and send it a prompt: the menu-bar icon stays neutral, while the panel shows a red working beacon. Input requests, interruptions, and session limits use yellow; a completed or ready turn uses green. Clicking a row navigates only to a verified exact window target; ambiguity never falls back to focusing an arbitrary window.

### 3. Headless pipeline check (optional)

You can exercise the local ingestion pipeline without opening the GUI:

```bash
# Terminal 1: run the receiver on a scratch socket and state file
swift run aism serve --socket /tmp/aism.sock --state /tmp/aism-state.json --provider-home /tmp/aism-home

# Terminal 2: send one allowlisted lifecycle event and inspect status
printf '{"session_id":"demo","cwd":"/tmp/my-project","hook_event_name":"UserPromptSubmit"}' \
  | swift run aism relay --socket /tmp/aism.sock
swift run aism status --socket /tmp/aism.sock --state /tmp/aism-state.json
```

## Clean uninstall

1. Remove AISM-owned provider hooks (records an opt-out first, backs up modified files, and leaves foreign hooks untouched):

   ```bash
   /Applications/AISessionMonitor.app/Contents/MacOS/AISessionMonitor uninstall-hooks
   ```

2. Quit the app from the menu bar (right-click the status icon -> **Quit**) so the socket unlinks cleanly.

3. Delete the app bundle and optional local data directories:

   ```bash
   rm -rf /Applications/AISessionMonitor.app
   rm -rf ~/.config/ai-session-monitor
   rm -rf ~/Library/Application\ Support/AISessionMonitor
   ```

   For unbundled development runs, remove the isolated dev directories if needed:

   ```bash
   rm -rf ~/.config/ai-session-monitor-dev
   rm -rf ~/Library/Application\ Support/AISessionMonitor-Dev
   ```

## Where to go next

- Understand the status and confidence model: [architecture/state-model.md](../architecture/state-model.md)
- All commands and flags: [cli-reference.md](cli-reference.md)
- Supported providers and coverage levels: [provider-integrations.md](provider-integrations.md)
- Contribute or develop locally: [development.md](development.md)
