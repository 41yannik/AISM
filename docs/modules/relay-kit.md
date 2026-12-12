# RelayKit module

The **relay**: the short-lived mode a local agent hook or explicit adapter runs. It redacts the payload, resolves workspace/process metadata, sends it over the socket and exits fast with code 0.

**Layer:** Headless core  |  **Links AppKit:** no
**Depends on:** HookContract  |  **Used by:** the minimal `aism-relay` executable and the transitional AISMCLI `relay` subcommand
**Source:** `Sources/RelayKit/`  |  **Tests:** `Tests/RelayKitTests/`

## Why it exists

Agent clients commonly wait for hook commands. RelayKit therefore does the minimum (bounded read → redact → enrich → send) under monotone deadlines and returns 0 even when the app is offline.

## Public API

```swift
public enum Relay {
    public static func run(input: Data, socketPath: String,
                           provider: String = HookEventMapper.provider,
                           eventID: String = UUID().uuidString, observedAt: Date = Date(),
                           enrichment: ProcessEnrichment = ProcessInspector.current(),
                           deadline: TimeInterval = 1.0) -> Int32   // always returns 0
}

public struct ProcessEnrichment: Sendable {
    public var parentPID: Int32?
    public var processTree: [Int32]
    public var tty: String?
}

public enum ProcessInspector {
    public static func current() -> ProcessEnrichment
}
```

- **`Relay.run(...)`** — canonicalizes the provider, redacts hook JSON to one `WireEvent` NDJSON line and sends it under a monotone socket deadline. Any failure is swallowed and returns `0`.
- **`RelayInputReader`** — uses nonblocking `poll` with a byte cap and monotone timeout, so a caller that leaves stdin open and silent cannot hold the relay indefinitely.
- **`WorkspaceRootResolver`** — keeps current CWD and stable workspace/worktree root separate, preferring allowlisted client environment roots only when they contain CWD, then the nearest Git boundary.
- **`ProcessInspector.current()`** — walks the process ancestry via `sysctl` to collect the parent PID and process tree, and reads the controlling TTY, so the app can later correlate the session with its terminal/editor window (Plan 3).
- **`HostLocatorResolver`** — classifies the host from a closed vocabulary.
  Native VS Code extensions that omit `TERM_PROGRAM` and
  `VSCODE_IPC_HOOK_CLI` are still classified through the strictly numeric
  `VSCODE_PID`; that application PID is never misrepresented as a per-window
  token.
- **`SocketClient`** (internal) — a best-effort, non-blocking POSIX `connect`+`write` with a single hard deadline shared across connect and write, and `SO_NOSIGPIPE` so a vanished peer can't kill the process.

## How it fits in

Packaged hooks invoke the sibling `aism-relay` executable. It links only
RelayKit and HookContract, preserving the wire contract without
AppKit or SwiftUI startup cost. [cli-aism.md](cli-aism.md)'s `aism relay`
remains compatible for one transition version and is used automatically when
the sibling helper is unavailable.

## Invariants & gotchas

- **Never blocks the client indefinitely.** Stdin, connect and write are bounded; offline returns in well under a second. Silent-pipe, size-cap, offline and AppKit-linked tests verify the contract.
- **Quit stops collection.** Provider clients may still invoke their installed helper. The helper checks the local listener before reading a session event. When the check fails it returns the provider’s required neutral response and exits successfully. A failed send leaves no offline queue. Only the running host can defer accepted events to its bounded overflow file.
- **Codex response mode is exact and separate.** The executable layer prints
  exactly `{}` plus one newline when `--codex-hook-response` is present,
  regardless of online/offline delivery. RelayKit itself still returns only an
  exit code and never writes hook payload content to stdout.
- **TTY is often nil in practice.** When Claude Code spawns the hook, stdin/stdout are usually pipes, so `controllingTTY()` frequently returns nil today — `parentPID`/`processTree` still work. This matters for the correlation work in Plan 3.
- **Local evidence may not downgrade ancestry.** The full hook chain is
  stronger than a local roster's single PID and survives later polling ticks.

## Tests

`Tests/RelayKitTests/` verifies that a relay delivers to a running server, that an offline relay exits 0 in under a second (never blocking), that garbage input and unsupported hook events still exit 0 and send nothing, and that `ProcessInspector.current()` sees the real parent-process ancestry.
