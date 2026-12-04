# The concurrency model

Events arrive concurrently, state must change one-at-a-time, and the UI must update on the main thread. This page explains how those three worlds are kept separate and safe. It's the second of the two hard parts (the first is the [state model](state-model.md)).

## Three isolation domains, connected only by values

```mermaid
flowchart LR
    subgraph server[EventSocketServer]
        Q[serial DispatchQueue<br/>accept · diagnostics · rate-limit]
        RW[read workers<br/>global queue]
    end
    subgraph actor[SessionStore actor]
        STATE[(MonitorState)]
    end
    subgraph main[MainActor]
        AM[AppModel]
        UI[AppKit UI]
    end
    subgraph ax[AXResolutionWorker actor]
        AX[public AX reads<br/>serial scan + correlation]
    end
    RW -->|EventEnvelope| Q
    Q -->|SessionEvent<br/>ordered + Sendable| STATE
    STATE -->|MonitorState<br/>Sendable, AsyncStream| AM
    AM -->|SessionContext values| AX
    AX -->|generation-tagged<br/>WindowResolution values| AM
    AM --> UI
```

The only things that cross a boundary are **`Sendable` value types** — `SessionEvent` and `MonitorState`. No shared mutable object is ever passed between domains, so there is nothing to race on.

1. **`EventSocketServer`** confines its mutable state (diagnostics counters, rate window, listener fd) to one serial `DispatchQueue`; connection reads happen on a global queue, then accepted envelopes enter one bounded `IngestionQueue` actor. Exactly one consumer applies them in enqueue order. Valid overflow moves to the owner-only spool rather than disappearing.
2. **`SessionStore` actor** owns the one piece of mutable domain state. All mutation goes through `apply`; reads are immutable snapshots. Mutation, in-flight and persisted revisions make write-behind progress explicit; encoding runs in `StateWriter`, not on the store actor.
3. **MainActor** owns `AppModel` and all AppKit UI. Its state (`@Published` projections) is only ever touched on the main thread.

4. **`AXResolutionWorker` actor** owns adapter enumeration and correlation. Public AX reads run serially outside the MainActor; only redacted values cross back. `WindowResolutionService` accepts a result only when its generation is still current.

## Ordering: a single ingestion lane

Every accepted socket envelope enters the bounded `IngestionQueue`. One long-lived consumer drains that queue and calls `SessionStore.apply`, so equal-timestamp FIFO semantics are stable. Valid events beyond the processing budget are deferred into the same owner-only spool used for offline delivery; diagnostics distinguish deferred, invalid and genuine capacity loss. The reducer additionally rejects strictly older hook evidence, which protects state from delayed upstream delivery; it complements the ordered local lane instead of replacing it.

## AX responsiveness and stale-result prevention

`WindowResolutionService` is a MainActor-owned observable façade. Each resolve increments a generation and sends immutable `SessionContext` values to `AXResolutionWorker`. The worker owns the injected adapters and executes synchronous Accessibility calls inside its actor, away from UI isolation. Cancellation is cooperative, while the generation check is authoritative: even if an older blocking scan finishes late, it cannot publish. Trust revocation, screen/Space changes and shutdown invalidate outstanding generations; trust revocation also clears the window-token registry.

The click path has the same isolation rule. `NavigationChannel.start` returns a
cancellable `NavigationActuation`; Process, AppleScript and AX completion work
runs outside MainActor. Each click owns an immutable origin plus `attemptID`.
“Latest click wins” is checked before seen, feedback, return offers and outcome
records, so a cancelled earlier attempt cannot publish after reentrancy. Target
verification starts immediately and then uses absolute 25/75/150/300/600/1,200
ms deadlines.

## Write-behind and ordered shutdown

The store publishes memory immediately and uses two-tier write-behind
coalescing: 3.0 s for routine updates (heartbeats, tool-activity bursts) and
0.25 s for critical transitions (session creation/end, activity, liveness, or
attention changes). A hard process kill can lose at most 3.0 s of routine
freshness (0.25 s for critical transitions), and startup marks all recovered
live sessions stale anyway. `flush()` targets the mutation revision visible at
entry and shares any in-flight write. Persistent failures use bounded
exponential backoff rather than a tight retry timer.

`RunningServer` owns one idempotent shutdown task with this order:

1. close the listener and drain already accepted ingestion;
2. stop new pump/local-source/spool work, cancel cooperatively and await it;
3. flush the store and return a typed result;
4. release the single-writer flock.

The lock can therefore never pass to a successor while an old producer or
writer is still active.

## The store → UI stream

`SessionStore` exposes state changes as `nonisolated let stateStream: AsyncStream<MonitorState>` with a `bufferingNewest(1)` policy. `AppModel` consumes it with a single `for await` loop:

```swift
func start() async {
    ingest(await store.snapshot())        // prime immediately so launch is never blank
    let stream = store.stateStream
    streamTask = Task { [weak self] in     // inherits @MainActor isolation
        for await state in stream { guard let self else { break }; self.ingest(state) }
    }
}
```

Three design choices, each deliberate:

- **AsyncStream, not a per-event `Task { @MainActor in … }`.** Per-event tasks don't guarantee they reach the main actor in creation order, so the UI could stick on an older state. A single `for await` consumer *is* ordered.
- **`bufferingNewest(1)`.** Bursts coalesce to the latest state — safe only because each element is a *full* snapshot, so dropping intermediate states can't lose the final truth. Bounded memory, no lag.
- **No `MainActor.assumeIsolated` inside the actor.** The callback runs on the cooperative pool, not the main thread, so assuming main-actor isolation there would trap. The consumer-pulls-via-stream design sidesteps it entirely (and also removes any store→AppModel retain cycle: the actor holds only a `Sendable` continuation, never the AppModel).

## The `@MainActor` glue strategy (AppKit layer)

`AppModel` is `@MainActor` because it holds `@Published` UI state. Anything that *drives* it must therefore also be on the main actor. So the AppKit glue classes are all `@MainActor`: `AppDelegate`, `StatusItemController`, `PanelController`, `DiagnosticsWindowController`, and `AppRunner.runApp`.

The wrinkle: several AppKit callbacks are typed as *nonisolated* even though they genuinely fire on the main thread. Calling `@MainActor` code from them needs a bridge, and the correct one here is `MainActor.assumeIsolated { … }` — which asserts "I really am on the main actor" (and traps if that's ever false). It is applied at exactly these six sites, each verified to run on the main thread/queue:

| Callback | Why it's main-thread |
|---|---|
| `DispatchSource` signal handler | created with `queue: .main` |
| `Timer.scheduledTimer` (duration refresh) | scheduled on the main run loop |
| `NotificationCenter` observer (panel moved) | `queue: .main` |
| `NSEvent` global mouse monitor (outside-click) | delivered on the main thread |
| Carbon hotkey callback | dispatched via the main run loop |
| top-level `main.swift` `case "app"` | the process entry runs on the main thread |

This came out of the design's adversarial verification (which found the naive callback approach would reorder and the `assumeIsolated`-in-actor approach would trap), and the implementation plan pre-authorised the pattern so it was applied consistently rather than guessed at.

## What this buys you

- **No data races.** Only `Sendable` values cross domains; each domain serialises its own mutable state.
- **No lost/stale UI updates.** The single ordered stream consumer always converges to the newest state.
- **No stale AX publication.** Only the current resolution generation can update the MainActor model.
- **No MainActor AX scan.** A blocking-adapter regression test proves independent MainActor work remains responsive.
- **No MainActor actuation wait.** CLI, AppleScript and AX completion are cancellable asynchronous work; immediate click feedback does not await them.
- **No retain cycles over the app's lifetime.** Back-references in glue closures are `[weak self]`; the store holds only a `Sendable` continuation.
- **Verified clean.** The whole thing builds with **0 warnings** under the toolchain, including strict-ish actor isolation (some `@MainActor` violations are hard errors, not warnings, on this toolchain — so a clean build is real evidence).
