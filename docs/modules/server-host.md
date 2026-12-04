# ServerHost module

Brings the server up as a **single instance** and tears it down cleanly. It owns the "the app *is* the server" wiring: private directory, socket, store — plus a race-free flock guard so two copies can never fight over the same state file.

**Layer:** UI/host layer (headless, no AppKit)  |  **Links AppKit:** no
**Depends on:** DomainCore, Persistence, SessionStoreKit, ServerKit  |  **Used by:** AISMCLI (`serve`/`status`), AppKitUI (the app's `AppDelegate`)
**Source:** `Sources/ServerHost/`  |  **Tests:** `Tests/ServerHostTests/`

## Why it exists

Both the headless `aism serve` command and the menu-bar app need to stand up the exact same thing: a `SessionStore` backed by the state file plus an `EventSocketServer` on the socket — and they must be mutually exclusive, because two servers writing the same `state.json` would clobber each other. ServerHost factors that bring-up into one place so the security and single-instance invariants can't drift between the two entry points.

## Public API

```swift
public enum ServerHostError: Error, Equatable { case alreadyRunning, cannotAcquireLock }

public final class RunningServer {
    public let store: SessionStore
    public let server: EventSocketServer
    public func shutdown() -> ShutdownResult
    public func shutdownAsync() async -> ShutdownResult
}

public enum ServerHost {
    public static func isSocketAlive(path: String) -> Bool
    public static func start(
        socketPath: String,
        stateURL: URL,
        pumps: HostPumpConfiguration = .init(),
        providerHome: URL = FileManager.default.homeDirectoryForCurrentUser,
        sources: [any LocalSessionSource]? = nil
    ) throws -> RunningServer
}
```

- **`start(socketPath:stateURL:pumps:providerHome:sources:)`** — the single-instance bring-up. It acquires an atomic, non-blocking `flock` on a lock file (`<socket>.lock`); if the lock is held, another instance owns this socket/state → throws `.alreadyRunning`. Only the lock holder ensures the private directory (`0700`), creates the `SessionStore(FileStateStore(...))`, and starts the `EventSocketServer` (which reclaims a stale socket node and binds `0600`). `providerHome` is the local-source root (default `~`); omitted `sources` resolve to `LocalSourceRegistry.default(home: providerHome)` and both are passed to `LocalSourceDriver`. Returns a `RunningServer` handle.
- **`isSocketAlive(path:)`** — a quick connect-probe used by the `aism status` command to decide whether a live server is maintaining the state file (see [cli-aism.md](cli-aism.md)).
- **`RunningServer.shutdown*()`** — one idempotent barrier shared by synchronous AppKit/signal callers and async callers. It closes socket ingress and drains accepted events, quiesces and awaits all pump/local-source/spool tasks, flushes the store, then releases the flock. `ShutdownResult` makes a persistence failure visible to both the CLI exit status and the app log.

## How it fits in

`start(...)` is called by [cli-aism.md](cli-aism.md) for `serve` and by [app-kit-ui.md](app-kit-ui.md)'s `AppDelegate` at launch; the returned `store` is handed to the [app-core.md](app-core.md) `AppModel`. It wires [session-store-kit.md](session-store-kit.md) + [persistence.md](persistence.md) + [server-kit.md](server-kit.md) together.

## Invariants & gotchas

- **Single instance via flock, not just a probe.** The lock is atomic at the kernel level, so two near-simultaneous starts can't both pass a check-then-bind window — exactly one wins, the other gets `.alreadyRunning`. (An earlier connect-probe-only version had a TOCTOU race; the flock closed it.)
- **The lock file persists.** Only the flock *state* matters; the `<socket>.lock` file is left in place and reclaimed on the next start.
- **App and serve are mutually exclusive** on the same socket/state path, which is why the app can safely assume it is the sole writer.
- **Lock release is last.** No successor can acquire the writer lock while an old ingestion, pump or persistence task can still mutate the owned state.

## Tests

`Tests/ServerHostTests/` verifies that `start` brings up a live socket, that a second start on the same state throws `.alreadyRunning`, that shutdown drains and unlinks the socket, that a stale leftover socket node is reclaimed, and that the flock remains authoritative even with no listener present.
