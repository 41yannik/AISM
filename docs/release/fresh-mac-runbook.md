# Fresh-Mac runbook for v0.1 (owner)

Owner decision 2026-10-23: v0.1 must run on a fresh Mac with all hooks and
providers. There is no VM. The check has two halves:

- **Automated** (`scripts/fresh-machine-check.sh`): the ad-hoc DMG installed
  into an empty temp HOME, headless. Evidence:
  [fresh-mac-check-2026-10-24.md](fresh-mac-check-2026-10-24.md).
- **Owner** (this runbook): the same image in a new macOS user account, with
  the GUI, Gatekeeper, Accessibility and the real provider CLIs.

Each step below is marked **[automated]** when the sandbox check already
proved it headless, or **[owner]** when only a real account can show it.
An [automated] step still gets a look here, because the sandbox has no GUI,
no quarantine and no real CLI.

## 0. Before you start (your normal account)

1. Build the image, or take the one the night run built:

   ```sh
   AISM_VERIFICATION_RUN=1 ./scripts/make-dmg.sh --output ~/Desktop/aism-fresh
   ```

2. Run the sandbox half once against exactly that image. It must end with
   `fresh-machine-check: OK` and exit 0:

   ```sh
   ./scripts/fresh-machine-check.sh --dmg ~/Desktop/aism-fresh/AISessionMonitor-0.1.0.dmg
   ```

3. Create the test account: System Settings > Users & Groups > Add User,
   type Standard. Log out of your own account, so its running AISM instance
   stays out of the test.

## 1. Get the image into the new account [owner]

1. Copy `AISessionMonitor-0.1.0.dmg` and `AISessionMonitor-0.1.0.dmg.sha256`
   into the new account, for example via a USB stick or AirDrop. AirDrop and a
   browser download set the quarantine attribute, which is what a tester gets;
   prefer one of those over a shared folder.
2. Verify the checksum (Terminal, in the folder with both files)
   **[automated: checksum check before mount]**:

   ```sh
   shasum -a 256 -c AISessionMonitor-0.1.0.dmg.sha256
   hdiutil verify AISessionMonitor-0.1.0.dmg
   ```

   Expected: `AISessionMonitor-0.1.0.dmg: OK` and `hdiutil` reporting the
   checksum as valid. Record the hash.
3. Open the image and drag `AISessionMonitor.app` onto `Applications`
   **[automated: read-only mount and copy into a temp Applications folder]**.

## 2. Open the ad-hoc app past Gatekeeper [owner]

The steps come from [distribution.md](distribution.md#gatekeeper-behaviour-for-ad-hoc-images).
The image is ad-hoc signed and not notarized; macOS blocks the first open.

- macOS 14: right-click the app in `/Applications`, choose "Open", confirm
  "Open" in the dialog. Once.
- macOS 15 and later: open the app once (it is blocked), then System Settings
  > Privacy & Security, scroll to the Security section, "Open Anyway", confirm
  with the account password. The right-click shortcut no longer bypasses the
  check there.
- Alternatively remove the quarantine attribute before the first start:
  `xattr -d com.apple.quarantine /Applications/AISessionMonitor.app`.

Record: macOS version, which route you took, the exact dialog text.
Optional hand checks from distribution.md:
`codesign --verify --deep --strict --verbose=2 /Applications/AISessionMonitor.app`
(expected: valid) and
`spctl --assess --type execute --verbose=2 /Applications/AISessionMonitor.app`
(expected: rejected, because ad-hoc).

## 3. First run and onboarding [owner]

Walk the three setup pages as in
[onboarding-manual-check.md](onboarding-manual-check.md) steps 2 to 9, this
time with the real installed app, not a worktree build.

- Page 2 ("Deine Tools"): with no provider CLI installed yet, every tool is
  listed as not installed **[automated: 11 of 11 installer-backed providers
  `notDetected`, 18 of 18 local sources unreadable, no sessions]**.
- Page 3: "Lokaler Test bestanden" in green **[automated: app self-test and
  stable-copy self-test both `ok`]**.
- Accessibility (Fenstersprung, "Erlauben"): grant it in System Settings >
  Privacy & Security > Accessibility. The status must turn "Erteilt".
  The ad-hoc grant is bound to this build; after any update it must be
  granted again.

Record: one screenshot per setup page, the Accessibility state.

## 4. Install the providers and the hooks [owner]

For each provider you want in v0.1, install its CLI in the test account the
way a new user would, and start it once so it creates its configuration
directory. Then:

1. Quit and restart AISM, or open Einstellungen > Integration and press
   "Installieren"/"Reparieren" if the row does not read configured.
   **[automated: with the config directories of all 11 installer-backed
   providers present, the unattended reconcile configured 10; Muse Code stays
   `notDetected` without its executable]**
2. The hooks must name the fixed relay copy next to the socket,
   `~/.config/ai-session-monitor/bin/aism-relay`, never the app bundle. The
   commands skip the `*.aism-backup-*` copies AISM keeps of every file it
   changed; those backups hold the state before the change and stay after an
   uninstall by design:

   ```sh
   grep -rl --exclude='*aism-backup-*' "aism-relay" ~/.claude ~/.codex ~/.gemini \
       ~/.grok ~/.qwen ~/.kimi-code ~/.cursor ~/.config/opencode ~/.config/mimocode 2>/dev/null
   grep -rh --exclude='*aism-backup-*' "AISessionMonitor.app" ~/.claude ~/.codex ~/.gemini \
       ~/.grok ~/.qwen ~/.kimi-code ~/.cursor ~/.config/opencode ~/.config/mimocode 2>/dev/null
   ```

   Expected: the first lists the active hook files, the second prints nothing
   **[automated: every relay reference in 11 written files names the stable
   copy (10 provider files plus one Claude backup); none names the bundle,
   /Applications or the real HOME]**.

Record per provider: CLI version (`<cli> --version`), the Integration row
text before and after.

## 5. One session per installed provider [owner]

Start one short session per installed provider in a project folder, give it
one prompt that makes it work a few seconds, let it finish, then close it.

Expected signals in the menu bar panel, per session:

- the session appears with its project folder name while the provider works
  (arbeitet);
- it moves to waiting (wartet auf dich) when the provider waits for input, and
  to done (fertig) when the turn ends;
- when the evidence is weak or stale, it reads unclear (unklar), never a
  confident live state.

**[automated: one SessionStart through the exact Claude hook command written
into `settings.json`, plus one `emit` per other configured provider: 10 of 10
sessions arrived through the socket, each listed by `status` with
confidence `exact` and lifecycle `live`.]** What the
automation cannot show: real provider events, their timing, state changes
within a turn, and the window jump.

Record per provider: session appeared yes/no, states seen in order, any
wrong state (screenshot), time from prompt to first signal.

## 6. Window jump [owner]

Click a session in the panel. With Accessibility granted, the matching
terminal or editor window comes to the front. An ambiguous match must not
jump. Record per provider: jumped to the right window, no jump, or wrong
window.

## 7. Uninstall [owner]

From [install-update-uninstall.md](install-update-uninstall.md#deinstallation):

1. Einstellungen > Integration > "Entfernen".
   **[automated: `uninstall-hooks` removed the hooks of all 10 configured
   providers; afterwards no provider reports an installed integration]**
2. Einstellungen > Info & Datenschutz > "Sessiondaten löschen".
3. Einstellungen > Allgemein > "Beim Anmelden starten" off.
4. Quit the app and move `/Applications/AISessionMonitor.app` to the Trash.

Then repeat the two `grep` commands from section 4: both must print
nothing. They check the active configuration files only; the
`*.aism-backup-*` files next to them remain and are not a leftover entry.
Record any AISM entry left in an active file, with its path.

Finally delete the test account (System Settings > Users & Groups), which
also removes everything the test wrote.

## What to send back

One note per run with: macOS version and Mac model, the DMG SHA-256, the
Gatekeeper route and dialog text, screenshots of the setup pages, the
Accessibility state, per provider the CLI version, Integration row, session
signals and window-jump result, and any leftover after uninstall.
