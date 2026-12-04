# ServerKit module

The **receiver**: a Unix-domain socket server that accepts redacted events from relays, validates and rate-limits them, and applies them to the store. Owner-only permissions, no TCP.

**Layer:** Headless core  |  **Links AppKit:** no
**Depends on:** HookContract, SessionStoreKit  |  **Used by:** ServerHost (which starts it), AppCore/AppKitUI (via ServerHost)
**Source:** `Sources/ServerKit/`  |  **Tests:** `Tests/ServerKitTests/`

## Why it exists

Something has to listen for the tiny status events the relays send and turn them into store mutations, safely. ServerKit is that listener. It is deliberately paranoid about its input: a local socket is still an untrusted channel, so it caps payload size, caps rate, validates every line against the known schema, and never opens a network port.

## Public API

```swift
public enum ServerError: Error, Equatable { case socketFailed(Int32), bindFailed(Int32), listenFailed(Int32), chmodFailed(Int32), pathTooLong }

public struct RateLimit: Sendable {
    public var maxEvents: Int      // default 200
    public var perSeconds: TimeInterval  // default 10
    public init(maxEvents: Int = 200, perSeconds: TimeInterval = 10)
}

public struct ServerDiagnostics: Equatable, Sendable {
    public var accepted = 0
    public var deferred = 0
    public var droppedInvalid = 0
    public var droppedCapacity = 0
    public var applied = 0
    public var lastError: String?
    public var lastEventAt: Date?
}

public final class EventSocketServer: @unchecked Sendable {
    public init(socketPath: String, store: SessionStore, maxLineBytes: Int = 32_768,
                rateLimit: RateLimit = RateLimit(), readTimeout: TimeInterval = 5,
                deferValid: @escaping @Sendable (Data) -> Bool = { _ in false },
                now: @escaping @Sendable () -> Date = { Date() })
    public func start() throws
    public func stop()
    public func diagnosticsSnapshot() -> ServerDiagnostics
}
```

- **`EventSocketServer`** — binds a listening `AF_UNIX` socket and dispatches connections. Each connection sends NDJSON `WireEvent` lines; the server bounds attempts, decodes and validates, applies a processing budget, and queues accepted events. Valid overflow is handed to the owner-only relay spool through `deferValid`; invalid input and real capacity loss have separate counters.
- **`start()`** — creates the socket **owner-only from the start** (`umask(0o077)` around `bind`, then a checked `chmod 0600`), `listen`s, and attaches a `DispatchSource` accept loop. Throws a typed `ServerError` on failure.
- **`stop()`** — cancels the accept source, closes the listener (via its cancel handler so it can't race the accept loop), and `unlink`s the socket file.
- **`diagnosticsSnapshot()`** — a thread-safe copy of the counters. `accepted` means schema-valid input; `applied`, `deferred`, `droppedInvalid` and `droppedCapacity` make its actual disposition explicit.
- **`HealthProbeClient`** — sends a bounded `healthProbe` and validates the echoed nonce in `healthProbeResult` under one monotonic deadline. Valid probes bypass event diagnostics, rate limiting, ingestion and persistence.

## How it fits in

Receives what [relay-kit.md](relay-kit.md) sends; validates via [hook-contract.md](hook-contract.md); applies to [session-store-kit.md](session-store-kit.md). It is started/stopped by [server-host.md](server-host.md), and its `diagnosticsSnapshot()` feeds the diagnostics window through [app-core.md](app-core.md).

## Invariants & gotchas

- **No TCP, owner-only.** It is `AF_UNIX` at a filesystem path, mode `0600`, created that way to avoid any window where another user could connect.
- **Bounded but loss-aware.** Payload size, hard attempt rate, valid processing rate and read time are capped. Above the processing budget, valid events move to the owner-only spool; only malformed input or exhausted hard capacity is dropped.
- **Application is FIFO.** Valid events enter one bounded `IngestionQueue`; one consumer applies and persists them in `ingestSequence` order. Domain timestamps still prevent a late older fact from rewinding state.
- **Health probes are state-neutral.** A valid probe is answered on its connection and never consumes an event attempt, changes diagnostics, enters the queue or touches `SessionStore`.
- **`@unchecked Sendable`.** Its mutable state (diagnostics, rate window, listener fd) is confined to one serial `DispatchQueue`; that confinement is the reason the unchecked conformance is sound.

## Tests

`Tests/ServerKitTests/` opens real sockets and verifies 0600 permissions, event validation/rate/timeout boundaries, nonce correctness, probe timeout/offline/oversize handling, state neutrality and coexistence with parallel provider events.
