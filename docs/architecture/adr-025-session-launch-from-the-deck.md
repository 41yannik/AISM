# ADR-025: Session launch from the Deck

**Status:** Rejected 2026-10-23 (owner decision: Session Deck dropped)
**Date:** 2026-10-19
**Scope:** Two Deck actions: "Fortsetzen" resumes an ended session, "Neue Session" (the "+" on a frame) starts a provider CLI in that frame's working directory. Both open a new Terminal.app window. Phase 3 of the Session Deck master plan.
**Outcome:** Dropped with the Session Deck on 2026-10-23. `SessionLaunchPolicy` and `TerminalHostLauncher` are removed, AISM starts and resumes no session, and §1.3 of the MVP plan reads as before this ADR again. This record stays as history.
**Touches:** [ADR-024](adr-024-session-deck.md) resume rules 2 and 6 (amended here), [improvement-and-mvp-plan.md](../improvement-and-mvp-plan.md) §1.3 (amended here, reverted on 2026-10-23), [ADR-023](adr-023-session-content-and-follow-up-prompt.md) (unchanged: no text reaches a session).

## Zusammenfassung für Yannik (Deutsch)

Eine beendete Sitzung bekommt im Deck „Fortsetzen", ein Rahmen bekommt „+" mit den installierten CLIs. Beides öffnet ein neues Terminal-Fenster im Arbeitsverzeichnis und startet dort die CLI, mit festen Argumenten und ohne Prompt. Fortsetzen gibt es nur für Anbieter, deren Resume-Befehl aus der installierten Hilfe belegt ist: Claude Code, Codex, Grok, Qwen Code, OpenCode. Akzeptiert am 2026-10-19 („ja ich bestätige und akzeptiere").

## Decision

ADR-024 rules 1, 3, 4, 5, 7, 8 and 9 stay as written. Rules 2 and 6 read:

**2. Terminal host.** Terminal.app runs `cd <cwd> && <argv>` in a new window. The AppleScript is a constant in code (`TerminalHostLauncher.script`) and receives the command line as its only run argument, so no value is ever spliced into AppleScript source. `ShellQuote.single(_:)` builds the command line: it wraps every element in single quotes and turns each embedded single quote into `'\''`. The elements are the validated cwd and the verified argv, nothing else. Tests run the built line through `/bin/sh` and prove that an element with quotes, spaces, `$`, backticks, semicolons or newlines arrives as one argument and never as a second command, including as the `cd` operand and as the executable path. A second test proves that `osascript` hands the run argument to the script unchanged; the probe returns it instead of calling Terminal, so the unit suite opens no window. Terminal's own `do script` delivery is covered by the manual acceptance in the live app, not by a unit test.

**6. Known ID only.** Resume: the ID must equal the provider session ID of a session the store holds and the panel presents. It must also match the provider's ID shape below, so a stored value that starts with `-` can never act as a flag. New session: there is no ID, the argv is the vetted executable alone, and the cwd must equal the `fullPath` of a presented Deck frame.

Both actions go through `SessionLaunchPolicy` (pure, AppCore) and one `TerminalHostLauncher` with one `Process` site (`/usr/bin/osascript` with an argv array). Tests use a fake launcher.

### Ended

A session counts as ended only when its process is proven gone: lifecycle `stale` with reason `processMissing`. A live session, including one with a finished turn, keeps its process and offers focus only (rule 7). A stale session without that proof is not known to be ended and offers neither resume nor anything new; correctness before coverage (AGENTS.md rule 1).

### Working directory

Resume runs in the session's recorded `cwd`, the value the store holds, because the CLIs look sessions up per directory. New session runs in the frame's `fullPath`. Either must be an absolute path to an existing directory. Neither is ever typed.

### Verified syntax (ADR-024 rule 1)

Read from each installed CLI's `--help` on 2026-10-19, with `HOME` pointed at a temporary directory. The store's ID comes from each provider's own payload or file name unchanged (`HookEventMapper.resolvedSessionID`, the local sources); AISM never prefixes or derives it.

| Provider | Command | Help text | Resume argv | ID shape |
|---|---|---|---|---|
| claude-code | `claude` | `-r, --resume [value]` resume a conversation by session ID | `claude --resume <id>` | UUID |
| codex | `codex` | `codex resume [SESSION_ID]`, UUID or name, UUIDs take precedence | `codex resume <id>` | UUID |
| grok | `grok` | `-r, --resume [<SESSION_ID_OR_TITLE>]`, UUID-shaped values are IDs | `grok --resume <id>` | UUID |
| qwen-code | `qwen` | `-r, --resume` resume a specific session by its ID | `qwen --resume <id>` | UUID |
| opencode | `opencode` | `--session, -s` session ID to continue | `opencode --session <id>` | `ses_` plus letters and digits |

Not verified, so no "Fortsetzen":

- **muse-code.** `muse resume <session-ref>` exists, but no code shows that the hook's `session_id` is that reference.
- **antigravity.** `agy --conversation` exists, but the store may fall back from `conversationId` to `session_id`.
- **gemini-cli, kimi-code, droid, cline, mimo-code, cursor.** Not installed on the reference machine; nothing verified.

"Neue Session" offers claude-code, codex, grok, qwen-code, opencode and muse-code: their help states that a bare invocation starts the interactive session. Only providers whose executable `ExecutableResolutionPolicy` vets appear in the picker.

OpenCode creates a session when `--session` names an unknown one. The ID always comes from the store, so this needs a stored OpenCode ID that OpenCode itself has since deleted; the window then shows an empty session, no content crosses.

### Environment

The Terminal window runs the user's login shell, as if the user typed the line. AISM passes no environment, no key and no file. The executable is the vetted absolute path, so a shadowing binary on the shell's `PATH` cannot take its place.

## MVP non-goal

Since the rejection on 2026-10-23, [improvement-and-mvp-plan.md](../improvement-and-mvp-plan.md) §1.3 reads: "AI-Sessions fernsteuern, starten, fortsetzen, Prompts einspeisen oder automatisch beantworten (ADR-025 ist seit 2026-10-23 abgelehnt)". AISM starts and resumes no session.

## Consequences

The Deck can start a process for the first time, always one click, always visible in a new Terminal window. Prompt injection, keystrokes and Accessibility writes stay out (ADR-023). A provider joins the resume table only with verified help text and a proven ID mapping, recorded here.
