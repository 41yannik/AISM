import Foundation
import DomainCore
import Persistence

public enum FlushResult: Equatable, Sendable {
    case written(revision: UInt64)
    case supersededByDeletion(revision: UInt64)
    case failed(revision: UInt64, issue: PersistenceIssue)
}

/// What the session cap has cost so far in this process. Diagnostics only:
/// the counts say that the bound was hit, never which session was dropped.
public struct SessionCapDiagnostics: Equatable, Sendable {
    /// Ended sessions evicted from memory because the cap was exceeded.
    public var endedEvicted: Int = 0
    /// Stale-suspected sessions evicted from memory for the same reason.
    public var staleEvicted: Int = 0
    /// Live sessions left out of a persisted snapshot because live sessions
    /// ALONE exceeded the cap. They stay in memory; only the file lacks them.
    /// Cumulative over writes, so a long-running overflow keeps counting.
    public var liveOmittedFromPersistence: Int = 0
    /// How many live sessions the most recent write left out. Zero once the
    /// state fits again.
    public var liveOmittedByLastWrite: Int = 0

    public init() {}
}

/// Serializes event application and persistence. All mutation goes through
/// this actor; reads are snapshots of an immutable value type.
public actor SessionStore {
    /// Spec: closed sessions are hidden immediately and deleted after 24 h.
    public static let closedRetention: TimeInterval = 24 * 60 * 60

    /// How long routine persistence may lag behind memory.
    ///
    /// Writing on every event costs a full encode of the whole state, and the
    /// load lab measured that as **99 %** of an applied event: 24 ms per event
    /// at 500 sessions, against 0.27 ms for the state transition itself. Steady
    /// heartbeat and tool-activity bursts share one encode across this window.
    ///
    /// What can be lost by a hard kill is at most this much routine freshness,
    /// and a restart marks every unconfirmed session stale anyway, so the
    /// recovered picture is conservative rather than wrong. Critical state
    /// transitions (session creation/end, activity, liveness, or attention
    /// changes) flush on `defaultCriticalFlushInterval`, and every orderly exit
    /// calls `flush()`.
    public static let defaultFlushInterval: TimeInterval = 30.0
    public static let defaultCriticalFlushInterval: TimeInterval = 0.25

    private var state: MonitorState
    private let persistence: any StatePersisting
    private let now: @Sendable () -> Date
    private let flushInterval: TimeInterval
    private let criticalFlushInterval: TimeInterval
    /// Explicit state-version accounting. `mutationRevision` identifies the
    /// newest in-memory snapshot; `persistedRevision` is the newest revision
    /// confirmed by StateWriter.
    private var mutationRevision: UInt64 = 0
    private var persistedRevision: UInt64 = 0
    private struct InFlightWrite {
        var ticket: UInt64
        var revision: UInt64
        var task: Task<StateWriter.Outcome, Never>
    }
    private var inFlightWrite: InFlightWrite?
    private var pendingFlush: Task<Void, Never>?
    private var pendingFlushIsCritical = false
    private var flushGeneration: UInt64 = 0
    private var persistenceFailureCount = 0
    /// Writes happen on their own actor so an encode never blocks a mutation.
    private let writer: StateWriter
    /// True from the moment a deletion starts until it has finished.
    ///
    /// The deletion suspends on the writer, and this actor is FREE during that
    /// suspension: an event can arrive, mark the state dirty, and a flush can
    /// then write the not-yet-cleared state back with a higher ticket than the
    /// deletion took. The user would be told the data was gone while the file
    /// still held it, and a restart would bring it all back.
    private var isClearing = false
    /// Monotone write order, independent of actor scheduling.
    private var writeTicket: UInt64 = 0
    private static let retryBackoff: [TimeInterval] =
        [1, 2, 4, 8, 15, 30, 60]

    /// Persistence health as observed by the most recent `apply`'s save
    /// attempt. Consumed by the CLI/status surface to warn when the
    /// on-disk state may be lagging behind the in-memory truth.
    public private(set) var health: PersistenceHealth = .healthy(lastSuccessfulWrite: .distantPast)
    public private(set) var recovery: PersistenceRecovery?
    /// Session-cap evictions since this store was created.
    public private(set) var capDiagnostics = SessionCapDiagnostics()
    /// Carries the last successful write time forward across failures, so a
    /// `.degraded` health can still report when persistence last worked.
    private var lastGoodWrite: Date?

    /// Emits the state after every apply (and once at init). A single MainActor
    /// consumer reads this; `.bufferingNewest(1)` coalesces bursts to the
    /// latest state and guarantees ordered delivery.
    public nonisolated let stateStream: AsyncStream<MonitorState>
    private nonisolated let stateContinuation: AsyncStream<MonitorState>.Continuation

    /// Extra local data that "delete session data" must remove alongside the
    /// state file: the relay spool and the integration audit log both live
    /// outside `StatePersisting`. A throw here fails the deletion, so the UI
    /// can never report success while data remains.
    private let additionalCleanup: @Sendable () throws -> Void

    /// - Parameters:
    ///   - flushInterval: how long routine writes may be coalesced. Zero means
    ///     every mutation is written before `apply` returns, which is what
    ///     tests asserting on-disk content after a single event need.
    ///   - criticalFlushInterval: shorter coalescing window for critical state
    ///     transitions (session added/removed, activity, liveness, or attention
    ///     changes). Defaults to `defaultCriticalFlushInterval` when using the
    ///     default `flushInterval`, otherwise matches `flushInterval`.
    public init(
        persistence: any StatePersisting,
        lastKnownGoodWrite: Date? = nil,
        initialRecovery: PersistenceRecovery? = nil,
        additionalCleanup: @escaping @Sendable () throws -> Void = {},
        flushInterval: TimeInterval = SessionStore.defaultFlushInterval,
        criticalFlushInterval: TimeInterval? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.persistence = persistence
        self.writer = StateWriter(persistence: persistence)
        self.now = now
        let resolvedFlush = max(0, flushInterval)
        self.flushInterval = resolvedFlush
        if let criticalFlushInterval {
            self.criticalFlushInterval = min(resolvedFlush, max(0, criticalFlushInterval))
        } else if resolvedFlush == Self.defaultFlushInterval {
            self.criticalFlushInterval = min(resolvedFlush, Self.defaultCriticalFlushInterval)
        } else {
            self.criticalFlushInterval = resolvedFlush
        }
        self.recovery = initialRecovery
        self.additionalCleanup = additionalCleanup
        let (stream, continuation) = AsyncStream.makeStream(
            of: MonitorState.self, bufferingPolicy: .bufferingNewest(1))
        self.stateStream = stream
        self.stateContinuation = continuation
        if let lastKnownGoodWrite {
            self.lastGoodWrite = lastKnownGoodWrite
            self.health = .healthy(lastSuccessfulWrite: lastKnownGoodWrite)
        }
        let loaded: MonitorState
        switch persistence.loadForWriterChecked() {
        case .none:
            loaded = .empty
        case .loaded(let state):
            loaded = state
        case .loadedRepaired(let state, let dropped, _, let capped):
            loaded = state
            // See ServerHost: a sanitized model label is not a persistence
            // recovery, only a lost session is. A repair that reports nothing
            // leaves `initialRecovery` alone rather than clearing a recovery
            // the caller already knows about.
            if let repair = PersistenceRecovery.forRepair(
                droppedSessionKeys: dropped, cappedSessionKeys: capped)
            {
                self.recovery = repair
            }
        case .recoveredEmpty(let recovery):
            loaded = .empty
            self.recovery = recovery
        case .failed(let issue):
            loaded = .empty
            self.health = .unavailable(issue: issue)
        }
        // Recovery rule: clamp any future-skewed persisted stamps first, then
        // mark every unconfirmed live session stale.
        let initialNow = now()
        var state = Reducer.clampingFutureEvidence(loaded, to: initialNow)
        state = Reducer.markingAllLiveStale(state, at: initialNow)
        state = Reducer.purgingClosed(
            state, before: initialNow.addingTimeInterval(-Self.closedRetention))
        // The same bound `apply` enforces; spelled out because an initializer
        // cannot call the actor-isolated helper.
        let bounded = SessionCapPolicy.evictingExpendable(state)
        state = bounded.state
        var diagnostics = SessionCapDiagnostics()
        diagnostics.endedEvicted = bounded.eviction.endedKeys.count
        diagnostics.staleEvicted = bounded.eviction.staleKeys.count
        self.capDiagnostics = diagnostics
        self.state = state
        // Prime the stream so a late-attaching consumer still sees the
        // recovered/stale set at launch.
        continuation.yield(state)
    }

    public func apply(_ event: SessionEvent) async {
        let previousState = state
        var next = Reducer.reduce(previousState, event)
        next = Reducer.purgingClosed(next, before: now().addingTimeInterval(-Self.closedRetention))
        next = boundedInMemory(next)
        guard next != previousState else { return }
        state = next
        // Publish before persisting: the UI is a consumer of memory, not of
        // the file, and making it wait for a write it does not read would be
        // latency for nothing.
        stateContinuation.yield(state)
        mutationRevision &+= 1
        let critical = Self.isCriticalTransition(
            from: previousState, to: next, storageKey: event.observation.key.storageKey)
        let targetInterval = critical ? criticalFlushInterval : flushInterval
        guard targetInterval > 0 else {
            // Write-through: the caller asked to be able to say "applied means
            // written". Every mutation happens before this suspension point,
            // and writes are ticketed, so an interleaved apply cannot put an
            // older state on disk.
            _ = await persistThrough(revision: mutationRevision)
            return
        }
        scheduleFlush(critical: critical)
    }

    private static func isCriticalTransition(
        from previous: MonitorState,
        to next: MonitorState,
        storageKey: String
    ) -> Bool {
        if previous.sessions.count != next.sessions.count {
            return true
        }
        let oldRecord = previous.sessions[storageKey]
        let newRecord = next.sessions[storageKey]
        guard let oldRecord, let newRecord else {
            return oldRecord != nil || newRecord != nil
        }
        if oldRecord.evidence.providerStatus?.activity
            != newRecord.evidence.providerStatus?.activity
        {
            return true
        }
        if oldRecord.evidence.liveness.assessment
            != newRecord.evidence.liveness.assessment
        {
            return true
        }
        if oldRecord.evidence.attention?.state
            != newRecord.evidence.attention?.state
        {
            return true
        }
        return false
    }

    /// Makes sure exactly one flush is pending. Bursts collapse into a single
    /// write, which is the whole point: a turn produces several events within
    /// milliseconds and they share one encode. If a routine flush is pending
    /// and a critical transition arrives (outside failure backoff), the pending
    /// timer is upgraded to the shorter critical window.
    private func scheduleFlush(critical: Bool = false, after explicitDelay: TimeInterval? = nil) {
        if let explicitDelay {
            guard pendingFlush == nil else { return }
            pendingFlushIsCritical = false
            startPendingFlush(after: explicitDelay)
            return
        }
        if pendingFlush != nil {
            guard critical, !pendingFlushIsCritical, persistenceFailureCount == 0,
                criticalFlushInterval < flushInterval
            else { return }
            pendingFlush?.cancel()
            pendingFlush = nil
        }
        pendingFlushIsCritical = critical
        let interval = critical ? criticalFlushInterval : flushInterval
        startPendingFlush(after: interval)
    }

    private func startPendingFlush(after interval: TimeInterval) {
        flushGeneration &+= 1
        let generation = flushGeneration
        let nanos = Self.clampedNanoseconds(interval)
        pendingFlush = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: nanos)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            await self?.flushFromTimer(generation: generation)
        }
    }

    private func flushFromTimer(generation: UInt64) async {
        guard generation == flushGeneration, !Task.isCancelled else { return }
        pendingFlush = nil
        pendingFlushIsCritical = false
        guard hasUnwrittenChanges else { return }
        _ = await persistThrough(revision: mutationRevision)
    }

    private static func clampedNanoseconds(_ interval: TimeInterval) -> UInt64 {
        guard interval.isFinite, interval > 0 else { return 0 }
        let scaled = interval * 1_000_000_000
        let maxSafeNanos = Double(Int64.max / 2)
        guard scaled.isFinite, scaled > 0 else { return 0 }
        return UInt64(min(scaled, maxSafeNanos))
    }

    /// Writes any unwritten state right now and cancels a pending flush.
    /// Call before shutting down, and wherever a caller must be able to state
    /// that what is in memory is also on disk.
    @discardableResult
    public func flush() async -> FlushResult {
        flushGeneration &+= 1
        pendingFlush?.cancel()
        pendingFlush = nil
        pendingFlushIsCritical = false
        let targetRevision = mutationRevision
        return await persistThrough(revision: targetRevision)
    }

    /// True while memory holds something persistence has not seen. Exposed for
    /// diagnostics and tests: "the file is behind" should be observable rather
    /// than inferred from timing.
    public var hasUnwrittenChanges: Bool {
        mutationRevision > persistedRevision
    }

    /// A failed save must not drop the in-memory state; the next flush
    /// retries. Health reflects the outcome instead of swallowing it.
    ///
    /// The snapshot is taken before suspending, so what reaches disk is the
    /// state as of this call even if newer events arrive while it is written.
    private func persistThrough(revision targetRevision: UInt64) async -> FlushResult {
        while persistedRevision < targetRevision {
            let result = await persistOnce()
            switch result {
            case .written:
                continue
            case .supersededByDeletion:
                return result
            case .failed:
                return result
            }
        }
        return .written(revision: persistedRevision)
    }

    private func persistOnce() async -> FlushResult {
        // Never while a deletion is in flight. This is the guard that actually
        // holds: a task cancelled after its sleep already returned would still
        // reach this, and ticket ordering cannot help because such a write
        // legitimately carries a NEWER ticket than the deletion.
        guard !isClearing else {
            return .supersededByDeletion(revision: persistedRevision)
        }

        let write: InFlightWrite
        if let existing = inFlightWrite {
            write = existing
        } else {
            writeTicket &+= 1
            let ticket = writeTicket
            let revision = mutationRevision
            let snapshot = boundedForPersistence(state)
            let writer = writer
            let task = Task {
                await writer.write(snapshot, ticket: ticket)
            }
            write = InFlightWrite(
                ticket: ticket, revision: revision, task: task)
            inFlightWrite = write
        }

        let outcome = await write.task.value
        if inFlightWrite?.ticket == write.ticket {
            inFlightWrite = nil
        }
        switch outcome {
        case .written:
            persistedRevision = max(persistedRevision, write.revision)
            persistenceFailureCount = 0
            lastGoodWrite = now()
            health = .healthy(lastSuccessfulWrite: lastGoodWrite!)
            return .written(revision: persistedRevision)
        case .superseded:
            // A newer ticket is already on disk. Let its waiter publish the
            // matching persisted revision, then re-check the target.
            await writer.barrier()
            return .written(revision: persistedRevision)
        case .failed(let issue):
            if write.revision > persistedRevision {
                health = .degraded(
                    lastSuccessfulWrite: lastGoodWrite, issue: issue)
                persistenceFailureCount += 1
                let index = min(
                    persistenceFailureCount - 1,
                    Self.retryBackoff.count - 1)
                scheduleFlush(after: Self.retryBackoff[index])
            }
            return .failed(revision: write.revision, issue: issue)
        }
    }

    public func snapshot() -> MonitorState {
        state
    }

    /// The write-side half of the session cap. Ended sessions go first, then
    /// stale-suspected ones; live sessions are never removed from memory,
    /// because the product shows them and they are, as far as anyone knows,
    /// still working. Within the cap this is a count check and nothing else.
    private func boundedInMemory(_ state: MonitorState) -> MonitorState {
        let result = SessionCapPolicy.evictingExpendable(state)
        capDiagnostics.endedEvicted += result.eviction.endedKeys.count
        capDiagnostics.staleEvicted += result.eviction.staleKeys.count
        return result.state
    }

    /// What goes to disk must load again, and the loader keeps at most
    /// `SessionCapPolicy.maxSessions`. When live sessions alone exceed that,
    /// the file gets the newest ones by evidence time and the rest stay in
    /// memory only; the omission is counted so it is never silent.
    private func boundedForPersistence(_ state: MonitorState) -> MonitorState {
        let result = SessionCapPolicy.bounding(state)
        capDiagnostics.liveOmittedByLastWrite = result.eviction.liveKeys.count
        capDiagnostics.liveOmittedFromPersistence += result.eviction.liveKeys.count
        return result.state
    }

    /// Time-based retention without requiring a new provider event. This is
    /// safe to call periodically; it writes and publishes only when records
    /// actually expire.
    public func performMaintenance() async {
        let purged = boundedInMemory(
            Reducer.purgingClosed(
                state,
                before: now().addingTimeInterval(-Self.closedRetention)))
        // Also the periodic safety net for coalesced writes: a state that went
        // quiet with an unwritten change must not sit in memory indefinitely.
        guard purged != state else {
            _ = await flush()
            return
        }
        state = purged
        mutationRevision &+= 1
        _ = await flush()
        stateContinuation.yield(state)
    }

    /// Removes all locally retained session records. The empty state is
    /// persisted before it is published so the UI never reports successful
    /// deletion while sensitive state still remains on disk.
    public func clearSessionData() async throws {
        let cleared = MonitorState.empty
        // A coalesced write must never resurrect data the user just deleted:
        // the pending flush is cancelled, and the deletion takes a NEWER
        // ticket than any write still in flight, which the writer then drops.
        flushGeneration &+= 1
        pendingFlush?.cancel()
        pendingFlush = nil
        pendingFlushIsCritical = false
        isClearing = true
        defer { isClearing = false }
        writeTicket &+= 1
        let ticket = writeTicket
        do {
            try await writer.clearRetainedSessionData(ticket: ticket)
            // The primary state is gone. Publish that barrier BEFORE sidecar
            // cleanup, so a later sidecar failure can never resurrect the old
            // snapshot in memory or on disk.
            state = cleared
            mutationRevision &+= 1
            persistedRevision = mutationRevision
            inFlightWrite = nil
            stateContinuation.yield(cleared)
            let writtenAt = now()
            lastGoodWrite = writtenAt
            health = .healthy(lastSuccessfulWrite: writtenAt)
            recovery = nil
            try additionalCleanup()
        } catch let error as PersistenceError {
            if case .issue(let issue) = error {
                health = .degraded(lastSuccessfulWrite: lastGoodWrite, issue: issue)
            }
            if hasUnwrittenChanges {
                scheduleFlush(after: Self.retryBackoff[0])
            }
            throw error
        } catch {
            health = .degraded(lastSuccessfulWrite: lastGoodWrite, issue: .unknown)
            if hasUnwrittenChanges {
                scheduleFlush(after: Self.retryBackoff[0])
            }
            throw error
        }
    }
}
