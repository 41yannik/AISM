# ADR-014 — Concurrency and actor isolation model

**Status:** accepted for the technical pre-RC
**Date:** 2026-08-13 (decision first implemented 2026-07-20)
**Scope:** Ingestion, the session store, Accessibility resolution and the AppKit layer

## Context

Events arrive concurrently, state must change one at a time, and the UI must
update only on the main thread. Unstructured per-event tasks had reordered
events in earlier builds, and naive main-actor assumptions either reorder UI
updates or trap on a non-main callback thread.

## Decision

1. Three isolation domains are connected only by `Sendable` value types
   (`SessionEvent`, `MonitorState`); no shared mutable object crosses a
   boundary.
2. `EventSocketServer` confines its mutable state (diagnostics counters, rate
   window, listener fd) to one serial `DispatchQueue`; connection reads run on
   a global queue and accepted envelopes enter a bounded `IngestionQueue`
   actor. Exactly one consumer applies them in enqueue order.
3. `SessionStore` is an actor that owns the single mutable domain state; all
   mutation goes through `apply`, reads are immutable snapshots, and encoding
   runs in `StateWriter` off the actor.
4. `MainActor` owns `AppModel` and all AppKit UI.
5. `AXResolutionWorker` is an actor that owns adapter enumeration and
   correlation; public AX reads run serially off the main actor and only
   generation-tagged values cross back. `WindowResolutionService` accepts a
   result only when its generation is still current.
6. Store→UI is a `bufferingNewest(1)` `AsyncStream` with a single `for await`
   consumer, not a per-event `Task { @MainActor in … }`.
7. `MainActor.assumeIsolated` is used at exactly six verified main-thread
   callback sites, each checked to run on the main thread/queue.
8. Persistence is two-tier write-behind (3.0 s routine coalescing, upgraded to
   0.25 s for critical transitions such as session creation/end, activity,
   liveness, or attention changes) with a shared in-flight flush and bounded
   exponential backoff; a hard kill can lose at most 3.0 s of routine freshness
   (0.25 s for critical transitions) and startup marks recovered live sessions
   stale. Shutdown is one idempotent sequence: close listener → drain ingestion
   → cancel pumps/local sources/spool → flush → release the writer lock.

## Consequences

- No data races, no lost or reordered UI updates, no stale AX publication, no
  MainActor AX scan or actuation wait.
- The store holds only a `Sendable` continuation, so there is no store→AppModel
  retain cycle.
- Equal-timestamp FIFO is stable because a single lane consumes the queue; the
  reducer's late-event rejection complements rather than replaces ordering.

## Revisit

Revisit if a future host needs a second ingestion lane or a richer
back-pressure signal than the bounded queue plus spool.
