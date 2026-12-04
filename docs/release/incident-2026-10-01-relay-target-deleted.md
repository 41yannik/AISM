# Incident 2026-10-01: provider hooks pointed at a deleted bundle

## Summary

The panel showed "Statusanbindung defekt" with a "Reparieren" button that
changed nothing. No hook evidence reached the app, and the user's own Claude
Code status line had stopped working too. Branch `fix/stable-relay-path`
removes the cause: hooks and the status line now name a stable relay copy, not
the bundle.

## Timeline

| Time (CEST) | Event |
|---|---|
| 2026-09-28 11:16 | App started from `.claude/worktrees/aism-c4-main/dist/AISessionMonitor.app`. Automatic provider setup wrote that path into Claude Code (11 entries incl. the status line), Codex, Gemini and OpenCode. |
| 2026-10-01 ~09:52 | Orchestrator session moved the `aism-c4-main` worktree to the Trash on instruction, without checking for a running process. The app kept running from the unlinked executable. |
| from 09:52 | Every hook and the wrapped status line failed silently. The guardian logged `unchanged / brokenTarget.missing` every 6 to 15 s. |
| 10:27 | Screenshots: banner "Statusanbindung defekt", four stale session dots. |

## Root causes

1. **Hooks named the bundle.** `relayInvocationForCurrentBinary()` derived the
   hook target from the running executable. Anything that deletes, moves or
   rebuilds the bundle breaks every provider at once.
2. **Repair could not converge.** The expected command came from the same dead
   bundle, so `HookInstaller.repair` (and every provider reconciler) compared
   equal strings and wrote nothing. `RelayPathCheck` probed the file; the write
   paths did not.
3. **The no-op was never throttled.** `IntegrationGuardian` rate-limited only
   `repaired` outcomes, so `unchanged` repeated on every health refresh and
   evicted the 20-record audit history.
4. **The status line had the same defect.** `StatusLineInstaller` wrote the
   main binary path. Because it wraps the user's own status line, the user's
   footer died with the bundle.
5. **Process gap.** Nothing stopped a worktree build from writing the real
   provider configurations, docs told developers to install hooks with
   `--relay-command "$(pwd)/.build/debug/aism relay"`, and worktree cleanup did
   not check for running processes.

## Fixes on this branch

| Finding | Fix | Evidence |
|---|---|---|
| 1, 2 | `StableRelay` keeps `<socket dir>/bin/aism-relay` in sync (0700 dir, atomic rename, symlink/foreign-owner refusal, held descriptor for restore after bundle deletion). `relayInvocationForCurrentBinary()` returns it. | `StableRelayTests` (12) |
| 1 | Existing bundle entries are recognised as ours and repointed without duplicates. | `StableRelayTests.testRepairMovesABundleEntryToTheStableCopyWithoutDuplicates` |
| 3 | Same `previous` + `unchanged` recorded at most once per 24 h; a later real repair still records. | `IntegrationGuardianTests` (2 new) |
| 4 | `aism-relay statusline` via shared `ClaudeStatusLineBridge`; installer recognises `aism-relay` and repoints a bundle status line with its wrapped command intact. | `StatusLineInstallerTests` (2 new), `ClaudeStatusLineBridgeTests` (3) |
| 5 | README, getting-started and CLI reference no longer pass a build path; AGENTS.md forbids launching from a worktree against real provider configs and deleting a worktree a process still runs from; the orchestrator added a running-process check to its worktree sweep. | docs diff |
| ARC-003 | New error-strategy row "Provider → relay executable" in `ipc-and-privacy.md`. | docs diff, REIFEGRAD |

End-to-end check (disposable bundle, temp provider home): a config shaped like
the incident machine was migrated by one `install-hooks`; zero dead paths
remained; after deleting the bundle, the hook relay exited 0 and the wrapped
status line still printed its output.

## Open items, deliberately not changed here

- **Rows are not degraded when the relay is broken.** The health banner stays
  above them (`relay-path-resilience.md`, invariant 4). Degrading per source
  is a product decision; blanket degradation would hide valid OTLP/local rows.
- **Panel "Reparieren" removed (product decision, same day).** The app repairs
  integration faults itself before every health read (guardian every five
  seconds, all providers every 60 seconds), so a fault still on screen is one
  automatic repair could not fix. The panel shows such a fault without any
  button; the notice itself stays, because hiding a dead tracker would present
  stale rows as live. Settings keeps its manual repair as the escape hatch.
- **A bare development status line** (`.build/debug/aism statusline`) is still
  refused as ambiguous ownership, unchanged behaviour.
- **ENV-001** (dev/prod separation) stays open: a development build still
  shares the user's real provider configuration; the stable copy only removes
  the path dependency.
- **Unrelated red test:** `AppleScriptTerminalChannelTests.testACancelledScriptIsReportedAsCancelled`
  fails about 4 in 5 runs on the base commit too (race, introduced with
  `7a3d083`); `AppleScriptTerminalChannel.swift` has uncommitted work in the
  main checkout.

## Recovery on the affected machine

The app in `/Applications` is missing, and the running process is the deleted
build. Quit it, build this branch and launch it once from a stable location.
The first health refresh syncs the copy and repoints every provider and the
status line; no manual edit of provider files is needed.
