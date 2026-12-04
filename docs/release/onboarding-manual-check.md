# Onboarding manual check (owner)

**Branch:** `release/2026-10-03`  **Applies to:** the three-page first-run setup
(a Willkommen step titled "Deine KI-Sessions. Lokal im Blick.", Deine Tools,
Funktionen). Automated gates cover logic, controls and layout; this script
covers what only the real macOS can show.

## Rules for this check

- Never launch the worktree build against the real provider configuration, login item
  or socket (AGENTS.md). Everything below runs isolated.
- macOS permissions (Accessibility, Automation, Screen Recording) and the login item are
  per app identity, not per directory. A worktree build is a different identity from the
  installed app, so a grant you give it is a grant for that build only; revoke it in
  System Settings afterwards. The login-item switch needs a signed app and shows
  "Nur als signierte App verfügbar" in a plain build: check that step only with a signed
  build, ideally in a separate macOS test account.

## Setup (once)

```sh
export AISM_T=$(mktemp -d /tmp/aism-onboarding-check.XXXXXX)
mkdir -p "$AISM_T/home/.claude" "$AISM_T/home/.codex"      # makes Claude Code and Codex "detected"
echo '{}' > "$AISM_T/home/.claude/settings.json"
cd <repo>    # your checkout of release/2026-10-03
swift build
HOME="$AISM_T/home" CFFIXED_USER_HOME="$AISM_T/home" .build/debug/aism app \
  --socket "$AISM_T/events.sock" --state "$AISM_T/state.json" \
  --settings "$AISM_T/home/.claude/settings.json" \
  --provider-home "$AISM_T/home" \
  --preferences-file "$AISM_T/preferences.plist"
```

`HOME` and `CFFIXED_USER_HOME` point at `$AISM_T/home` (created above) because the app
runs the installed provider CLIs with `--version` at start, and they write side files
into `$HOME`. With `--preferences-file` the unattended provider setup is off by design; the consent
installs only the Claude hook file (`--settings`), which is exactly what step 4 checks.
To reset between runs: quit the app, delete `$AISM_T/preferences.plist`,
and restore `settings.json` to `{}`.

## Steps

1. **Look next to Settings.** The setup window opens on page 1. Open the app's
   Einstellungen next to it (menu bar item → Einstellungen). Expect: the same dark glass
   window (dark title bar, black-tinted blurred backdrop; since 2026-10-03 it no longer
   follows the system appearance), the same grouped cards, buttons and toggles, and brand
   yellow only on the primary action, the onboarding progress and the control tint.
   Resize to the minimum: nothing clipped, no scrollbar on any page.
2. **Page 1 (Willkommen step, title "Deine KI-Sessions. Lokal im Blick.").**
   Three facts, then "So sieht der Status aus": the real panel at its real size with four
   made-up sessions (web-app, api, docs, scripts), their legend (arbeitet / wartet auf
   dich / fertig / unklar), and the hover card of "api" at its real width. The preview
   does not react to the pointer and shows no real session. No choice offered.
   "Weiter" is the only action.
3. **Page 2, before consent.** Expect Claude Code and Codex under "Erkannte Tools" with
   "Statusquelle nicht eingerichtet", the rest under "Nicht installiert (n)". Below the
   list, one paragraph explains each status word that appears (and only those). Confirm
   `$AISM_T/home/.claude/settings.json` is still `{}` (nothing installed yet).
4. **Consent on (default).** Press "Weiter". Expect `settings.json` to now contain AISM
   hook entries and a backup file next to it. Back, then Weiter again: no second write
   (file unchanged).
5. **Consent off.** Reset (see Setup), reach page 2, switch the toggle off. The orange
   note "Ohne Einbindung melden Tools keinen Status; das Panel bleibt leer." appears.
   Press "Weiter": `settings.json` stays without AISM entries; page 3 shows the orange
   "Ohne Einbindung kommt kein Status an." row with "Einstellungen öffnen" (opens
   Datenschutz). Quit and relaunch with the same command: no "Integration wieder
   einrichten?" dialog (the answer counts), and nothing is installed.
6. **Where to change it later.** In Einstellungen › Datenschutz › "Einbindung in
   KI-Tools" the state matches your answer; "Wieder einbinden" restores it.
7. **Page 3, permissions** (use a build you are willing to grant):
   - Fenstersprung: press "Erlauben". Expect the macOS Accessibility prompt; after
     granting, switch back to the app: status turns green "Erteilt" and the button
     reads "Ändern", which opens Datenschutz & Sicherheit › Bedienungshilfen. Denying
     leaves "Nicht erteilt"; a second "Erlauben" opens the same pane instead of doing
     nothing. The prompt route applies only on the first setup run per launch: once
     "Erlauben" was pressed, reopening the setup in the same launch goes straight to
     the pane. Finishing still works.
   - Terminal-Tab: status reads "Frage erscheint beim ersten Sprung" (never granted or
     denied). The macOS Automation question appears only at the first real tab jump.
   - VS-Code-Fenster: "Erlauben" shows the Screen Recording prompt (first setup run per
     launch); a second press opens the Bildschirmaufnahme pane. After granting, the row still says "Nicht erteilt" with
     the restart note until AISM is restarted. That is expected. Once granted, the
     button reads "Ändern" and opens the same pane.
   - Beim Anmelden starten (signed build only): switching on either enables it or shows
     "Wartet auf deine Freigabe" with a button to the Login Items settings.
   - Signaldarstellung: switching to Symbole changes the legend/panel shapes; Einstellungen ›
     Allgemein shows the same value.
8. **Self-test.** With consent on, page 3 shows "Lokaler Test bestanden (… s)" in green.
   A failure cannot be provoked safely by hand; it is pinned by the automated
   `OnboardingControlInventoryTests` and `OnboardingSetupModelTests`: it must read
   "Lokaler Test nicht bestanden: <failing check in failure wording>" in orange with
   "Erneut prüfen" and "Einstellungen öffnen", never green. With consent off the row is
   the orange "Ohne Einbindung kommt kein Status an." (step 5).
9. **Finish.** "Fertig" closes the window and sets completion; relaunch does not show the
   setup again. "Einstellungen › Über AISM › Einführung erneut ansehen" reopens it with
   the toggle showing the current state; walk to the end without changing anything:
   `settings.json` is byte-identical before and after.
10. **Interrupt and resume.** Quit on page 2 or 3, relaunch: setup resumes on that page.

## Report

Note per step: pass / fail / not checkable, plus a screenshot of pages 2 and 3 next to
the Settings window. Open problems go to the Orchestrator session.
