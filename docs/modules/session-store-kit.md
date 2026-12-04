# SessionStoreKit module

The `SessionStore` **actor**: the single place where events are applied and state is persisted. It serialises all mutation, runs recovery + retention, and publishes state changes to the UI as an ordered stream.

**Layer:** Headless core  |  **Links AppKit:** no
**Depends on:** DomainCore, Persistence  |  **Used by:** ServerKit, ServerHost, AppCore, AppKitUI
**Source:** `Sources/SessionStoreKit/`  |  **Tests:** `Tests/SessionStoreKitTests/`

## Why it exists

Events arrive concurrently (many parallel sessions, socket connections handled off the main thread) and must be applied one at a time, in a well-defined order. Persistence is deliberately write-behind, but its revision must remain observable and flushable. An `actor` gives exactly that: serialised access to the mutable `MonitorState`, with reads exposed as immutable value snapshots. It is the bridge between the pure [domain-core.md](domain-core.md) reducer and the messy concurrent world around it.

## Public API

```swift
public actor SessionStore {
    public static let closedRetention: TimeInterval = 24 * 60 * 60   // 24 h

    public init(persistence: any StatePersisting, now: @escaping @Sendable () -> Date = { Date() })
    public func apply(_ event: SessionEvent)
    public func snapshot() -> MonitorState
    public func clearSessionData() async throws
    public func flush() async -> FlushResult
    public var hasUnwrittenChanges: Bool

    // The ordered change feed for the UI (single consumer, coalesced to newest).
    public nonisolated let stateStream: AsyncStream<MonitorState>
}
```

- **`init`** — loads the persisted state, then runs **recovery**: `markingAllLiveStale` (nothing loaded from disk may pose as confirmed-live) and `purgingClosed` (drop closed sessions older than 24 h). It primes `stateStream` with this recovered state so a late-attaching consumer still sees it.
- **`apply(_:)`** — the mutation path: `reduce` → `purgingClosed` → `SessionCapPolicy.evictingExpendable` (ended, then stale-suspected sessions beyond the 2048 cap; live sessions are never removed from memory) → increment the mutation revision → immediately `yield` the new state. The default writer uses two-tier coalescing: 3.0 s for routine updates and 0.25 s for critical transitions (session added/removed, activity, liveness, or attention changes); `flushInterval: 0` remains the explicit write-through mode.
- **`flush()`** — cancels a pending timer and writes until the revision visible when the call began is durable, deletion supersedes it, or a real write error is returned as `FlushResult`.
- **`snapshot()`** — returns the current `MonitorState` (an immutable value copy). Used to prime the UI at launch and by anything that needs a one-off read.
- **`clearSessionData()`** — user-controlled deletion phase. The empty primary state is committed and published as a barrier before sidecar cleanup. Events arriving during a successful deletion belong to the barrier. If the primary write fails, memory stays dirty; if only sidecar cleanup fails, an old primary snapshot can never reappear.
- **`stateStream`** — a `nonisolated let AsyncStream<MonitorState>` with a `bufferingNewest(1)` policy. A single consumer (`AppModel`) reads it with `for await`; bursts coalesce to the latest full state, and delivery is FIFO-ordered.

## How it fits in

`SessionStore` sits at the centre of the pipeline. [server-kit.md](server-kit.md) calls `apply(_:)` for each event off the socket; [app-core.md](app-core.md)'s `AppModel` consumes `stateStream` on the main actor and also calls `apply(_:)` for `markSeen` events; [server-host.md](server-host.md) constructs it with a `FileStateStore`. The `cwd`/`state.json` path is the same file [persistence.md](persistence.md) writes.

## Invariants & gotchas

- **Recovery at construction.** The moment a `SessionStore` exists, its loaded `live` sessions are already `stale` — the "no stale-as-current after restart" promise is enforced here, not in the UI.
- **Explicit revisions, not a boolean dirty flag.** `mutationRevision`, the in-flight write revision and `persistedRevision` state exactly what was mutated, is being written and is durable.
- **Bounded write-behind.** The default lag is two-tier: 3.0 s for routine updates and 0.25 s for critical transitions. A successful orderly shutdown calls `flush`; a hard process kill may lose at most 3.0 s of routine freshness (0.25 s for critical transitions) and startup still marks recovered sessions stale.
- **Bounded persisted count.** What goes to disk is bounded to `SessionCapPolicy.maxSessions` (2048) with the same policy the loader uses, so a saved file always loads without a repair. Only when live sessions alone exceed the cap does the snapshot omit the ones with the oldest `lastObservedAt`; they stay in memory and `capDiagnostics.liveOmittedFromPersistence` counts them, so the bound is never hit silently.
- **Failure backoff.** Repeated failures retry after 1, 2, 4, 8, 15, 30 and at most 60 seconds. Success resets the sequence; an explicit flush may bypass it once.
- **Ordered, single-consumer stream.** `stateStream` must have exactly one `for await` consumer; a second iterator would split elements nondeterministically. `bufferingNewest(1)` is safe only because each element is a *full* state snapshot (dropping intermediate states can't lose the final truth).
- **Injectable clock & persistence.** `now` and `persistence` are injected so tests can drive retention deterministically and avoid the disk.

## Tests

`Tests/SessionStoreKitTests/` verifies recovery, retention, revision-aware flush, writes racing new events, failure backoff, stream delivery and the primary/sidecar phases of local session deletion.
