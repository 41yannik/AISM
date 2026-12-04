# InstallerKit module

Installs and removes AISM-owned hooks for Claude Code, Codex, Gemini CLI, Grok,
Kimi Code and Qwen Code, and manages Codex OTel independently. Every editor is
ownership-safe, idempotent and fail-closed.

**Layer:** Headless core  |  **Links AppKit:** no
**Depends on:** Foundation only  |  **Used by:** AISMCLI (`install-hooks`/`uninstall-hooks`), AppCore/AppKitUI (diagnostics: "are hooks installed?")
**Source:** `Sources/InstallerKit/`  |  **Tests:** `Tests/InstallerKitTests/`

## Why it exists

For the tool to receive events, provider clients must run the packaged
`aism-relay` helper (or the transition-compatible `aism relay` fallback).
InstallerKit edits the provider's existing JSON or TOML without clobbering
foreign entries, always leaves a backup, and refuses unsafe input. Codex hooks
and Codex OTel are deliberately separate so an OTel exporter conflict cannot
disable native lifecycle delivery.

## Public API

```swift
public enum HookInstaller {
    public static let managedHookEvents = ["SessionStart", "UserPromptSubmit", "Notification",
                                           "PermissionRequest", "Stop", "StopFailure",
                                           "CwdChanged", "SessionEnd"]

    public struct Outcome: Equatable { public var changed: Bool; public var backupURL: URL? }
    public enum HookInstallationStatus: Equatable {
        case missing, complete, disabledGlobally, malformed, unreadable
        case partial(missing: [String], conflicting: [String])
    }

    public static func install(settingsURL: URL, relayInvocation: RelayInvocation, now: Date = Date()) throws -> Outcome
    public static func repair(settingsURL: URL, relayInvocation: RelayInvocation, now: Date = Date()) throws -> Outcome
    public static func uninstall(settingsURL: URL, relayInvocation: RelayInvocation, now: Date = Date()) throws -> Outcome
    public static func snapshot(settingsURL: URL, relayInvocation: RelayInvocation) -> InstallationSnapshot
}
```

Codex has a separate public editor:

```swift
public enum CodexHookInstaller {
    public static let marker = "aism-session-monitor"
    public static let managedHookEvents = [
        "SessionStart", "UserPromptSubmit", "PermissionRequest",
        "PostToolUse", "Interrupt", "Stop", "SessionEnd"
    ]
    public static let timeoutSeconds = 3

    public static func repair(
        hooksURL: URL, configURL: URL,
        relayInvocation: RelayInvocation, now: Date = Date()
    ) throws -> Outcome
    public static func uninstall(hooksURL: URL, now: Date = Date()) throws -> Outcome
}
```

- **`managedHookEvents`** — the eight normalized lifecycle events the tool registers on. (This set stays identical to `HookEventMapper.supportedHookEvents`; a branch test asserts that.)
- **`RelayInvocation`** — stores executable and arguments separately; new entries use `command` + `args`, so spaces and quotes in app paths need no shell parsing.
- **`CurrentExecutablePath`** — resolves the running executable's current vnode
  path with libproc and falls back to argv only when that lookup fails. This is
  what lets an alive app repair integrations after its bundle was moved.
- **`install(...)`** — adds the structured invocation to every managed event, preserving foreign settings and hooks. It is idempotent, backed up and fail-closed.
- **`uninstall(...)`** — removes only entries whose command equals the relay command, drops managed events that become empty, and leaves everything else untouched.
- **`isInstalled(...)`** — a best-effort read-only check used by the diagnostics view; `false` on a missing/unreadable/malformed file.
- **`snapshot(...)`** — derives hook status and installed relay commands from
  one read and one schema decision, so a concurrent provider edit cannot create
  a status/path pair that never existed on disk.
- **`Outcome`** — reports whether anything changed and where the backup was written.
- **`CodexHookInstaller`** — owns only handlers whose `name` is exactly
  `aism-session-monitor`. Its invocation appends
  `--provider codex --codex-hook-response`, and every handler has a three-second
  timeout. A global `[features] hooks = false` is reported, never overwritten.
- **`ProviderChannelHealth`** — additive per-channel health for `hooks`,
  `otel`, `controlledRuntime`, `localRecovery` and `processLiveness` with state,
  reason, last observation and evidence count. Missing fields still decode for
  older CLI consumers.
- **`ProviderVersionDetector`** — searches beyond the GUI process `PATH`, then
  runs the resolved CLI with an expanded, deduplicated runtime `PATH`. It
  accepts only bounded UTF-8 stdout from a zero exit status; interpreter errors
  on stderr fail closed instead of becoming a displayed version.

## How it fits in

Called by [cli-aism.md](cli-aism.md) for `install-hooks`/`uninstall-hooks`.
Legacy shell entries remain readable and are migrated by repair. Current
packaged writes store the sibling helper executable and an empty argument
array separately; development falls back to the `aism` executable plus
`["relay"]`. The app re-evaluates that invocation for every status and repair
operation instead of retaining the launch path. Codex detection checks its executable or an existing `~/.codex`
before automatic repair and never creates the directory otherwise. AppCore
reads configuration and actual ledger observations separately, so a newly
written Codex hook is `configuredUnverified`, not presumed trusted or live.

## Invariants & gotchas

- **Merge, never replace.** Only the `hooks` sub-tree is edited, and within it only the tool's own command entries; the user's `model`, other settings, and other tools' hooks are preserved.
- **One JSON hook schema.** Status, snapshot, install, repair, uninstall and
  provider reconciliation validate the complete `hooks` dictionary with the
  same policy. Every event is an array of wrapper objects, every wrapper owns a
  nested `hooks` array, and every hook is a non-empty `type: command` plus a
  non-empty string `command`; `args`, when present, is a string array. Missing
  types, unsupported types and malformed nested arrays are not treated as
  foreign hooks.
- **Fail closed.** A missing file is a clean "start fresh"; a
  present-but-unreadable or structurally malformed file is reported separately
  and left byte-identical. Structurally valid foreign command hooks and unknown
  sibling fields remain preserved.
- **Always backed up.** Any write is preceded by a copy-backup, and the write
  itself is atomic. Claude/Gemini/Qwen copies stay adjacent to the target.
  Grok and OpenCode copies live in a private sibling directory outside the
  provider's autoload surface (`aism-hook-backups`, `aism-plugin-backups`).
- **Idempotent.** Re-running install is a no-op that doesn't even rewrite the file (byte-identical), so it's safe to run repeatedly.
- **`.withoutEscapingSlashes`.** The written JSON keeps human-readable paths (matching how Claude Code writes the file) rather than escaping every `/`.
- **Codex ownership is by marker, not command text.** Uninstall removes the
  AISM-named handler even if its path changed, while every foreign handler,
  description and unknown field survives.
- **Permissions are part of the contract.** Provider directories are `0700`;
  Codex `hooks.json` and its backup are `0600`; writes are atomic.

## Tests

`Tests/InstallerKitTests/` covers the generic installer plus Codex round trips,
foreign-hook and unknown-field preservation, shared malformed/unreadable
decisions across every read and write path,
global disablement, file modes, backup, idempotent repair/uninstall, independent
OTel conflicts, provider detection and every aggregate channel-health state.
