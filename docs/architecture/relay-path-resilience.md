# Relay-path resilience

## Decision

Provider hook registrations necessarily need an executable entry point, but
the application's result must not depend on the path from which its current
process was launched. Since 2026-10-01 hooks name a **stable relay copy** at
`<socket directory>/bin/aism-relay`, by default
`~/.config/ai-session-monitor/bin/aism-relay`, never the bundle
(`StableRelay.swift`). The packaged sibling `Contents/MacOS/aism-relay`, whose
location is resolved from the running executable vnode, is only the *source*
of that copy.

Every read of the expected relay invocation syncs the copy: two `lstat` calls
when nothing changed, an atomic temp-file-and-rename when size or modification
time differ (a rebuild), a 0700 owner-only `bin/` directory, and a refusal when
`bin/` is a symlink or not owned by the user, because provider tools execute
whatever this path names. On the first sync the app opens the source and holds
the descriptor for the process lifetime: if the bundle is deleted while the app
runs and the copy is also gone, the copy is rebuilt from the unlinked file.

**Why (2026-10-01 incident).** An app launched from a temporary worktree's
`dist/AISessionMonitor.app` wrote that path into Claude Code, Codex, Gemini and
OpenCode. The worktree was then deleted while the app kept running. Every hook
failed silently, the panel showed "Statusanbindung defekt", and the guardian
rewrote the identical dead string every few seconds (`unchanged`), because the
only source of the expected command was the deleted bundle itself. A stable
target removes that dependency, and a repair that changes nothing is now
recorded once per day instead of evicting the audit history.

The Claude Code status line follows the same rule: it names
`<copy> statusline [--wrap <token>]`, served by `aism-relay statusline`
(`ClaudeStatusLineBridge.swift`, shared with `aism statusline`). In the
incident the status line wrapped the user's own status line, so a dead bundle
also took the user's footer down. An earlier install from a bundle path is
recognised as ours and repointed with its wrapped command intact; one from a
bare development path (`.build/debug/aism statusline`) is still refused as
ambiguous ownership, as before.

The bundle-path fallback (`<executable> relay`) remains only for a binary with
no sibling relay and no copy, i.e. an unpackaged development run.

On macOS a process continues running after its bundle is renamed or moved.
`CommandLine.arguments[0]` remains the old launch path, so it is not a live
location source. `CurrentExecutablePath.live` uses `proc_pidpath(getpid())`,
which follows the executable vnode to its current location, and uses argv only
as a fail-safe fallback when libproc cannot answer.

`AppConfig`, `AppDelegate` and `SettingsModel` retain a provider for the relay
invocation rather than one startup value. The existing five-second projection
tick compares the current command with the last observed command. A change
starts the same bounded, audited reconciliation used at launch and wake. This
updates Claude, Codex and the other detected provider registrations without an
application restart. Opening the panel also forces the health/reconciliation
path immediately.

## Impact of a stale or missing path

| Capability | Impact | Reason |
|---|---:|---|
| Exact permission, question, error and turn-boundary evidence | High | The provider cannot start the relay, so the event never reaches the socket or offline spool. |
| Local session-file recovery | Low | It reads provider-owned files directly and can continue showing bounded, lower-confidence state. |
| Codex loopback OTLP | None from the relay path | It uses its own loopback receiver configuration and credential. |
| Controlled runtime observation | None from the relay path | It enters through the runtime bridge rather than the hook executable. |
| Persistence and previously known sessions | None | `state.json` and the store do not contain or resolve the app-bundle path. |
| UI correctness | High if hidden | Local recovery can keep rows visible while exact hooks are dead; health therefore continues to surface the failure over visible rows. |
| SwiftPM development cache after moving a checkout | High but derived-only | Clang/Swift module caches embed absolute build paths and must be regenerated; this does not affect a packaged app or user state. |

## Resulting invariants

1. No long-lived app model may capture a relay invocation as a startup
   constant; it must query the live invocation source for status and writes.
2. A changed executable location is reconciled within the five-second path
   check, on panel open, wake or the next provider reconciliation, whichever is
   first.
3. Provider writes remain structured, atomic, backed up and limited to
   AISM-owned entries. Path recovery does not weaken installer ownership.
4. A broken relay never reads as healthy merely because local recovery still
   supplies sessions.
5. The audit log stores fixed outcome identifiers and backup filenames, never
   the old or current filesystem path.
6. Provider configurations name the stable relay copy. No default code path
   writes a bundle, build-directory or worktree path into a provider file.
7. A repair that writes nothing is not progress: the same `previous` state with
   outcome `unchanged` is recorded at most once per 24 hours.

## Residual boundaries

- Moving a bundle can lose hook events during the bounded interval before
  reconciliation; upstream providers do not promise replay. The interval is at
  most five seconds while the app run loop is responsive and is zero for the
  first health refresh after opening the panel.
- Deleting the bundle no longer breaks hooks: the copy outlives it, and the
  held descriptor restores the copy if both are removed while the app runs.
  Deleting the copy *and* the bundle while the app is not running cannot be
  repaired until an installed app launches again; the UI then reports the
  broken target rather than assuming an old path.
- Two installations used alternately (for example `/Applications` and a
  development build) sync their own relay into the one copy. The relay is a
  thin forwarder with an explicit `--socket`, so this is harmless across
  compatible versions; an incompatible relay contract would need a versioned
  copy name.
- Rows already on screen are not degraded when the relay is broken; the health
  banner stays above them (invariant 4). Degrading rows per source is an open
  product decision, not part of this fix.
- When the app is not running, a move is repaired on its next launch. Exact
  hooks cannot be delivered while both their old target and the receiver are
  absent.
- Release installation should still use `/Applications/AISessionMonitor.app`
  for stable Login Item, Accessibility and signing identity. Dynamic path
  recovery is resilience for relocation, not a replacement for stable product
  installation.

No network access, telemetry, persistence-format change or new third-party
dependency is introduced by this decision.
