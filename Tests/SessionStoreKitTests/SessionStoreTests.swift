import XCTest
import DomainCore
import Persistence
@testable import SessionStoreKit

final class SessionStoreTests: XCTestCase {

    /// Thread-safe in-memory persistence double.
    final class MemoryStore: StatePersisting, @unchecked Sendable {
        private let lock = NSLock()
        private var stored: MonitorState?

        init(initial: MonitorState? = nil) { stored = initial }

        func loadForWriter() -> MonitorState? {
            lock.lock(); defer { lock.unlock() }
            return stored
        }

        func save(_ state: MonitorState) throws {
            lock.lock(); defer { lock.unlock() }
            stored = state
        }

        func storedState() -> MonitorState? {
            lock.lock(); defer { lock.unlock() }
            return stored
        }
    }

    final class FailingAfterFirstSaveStore: StatePersisting, @unchecked Sendable {
        private var saved: MonitorState?
        func loadForWriter() -> MonitorState? { nil }
        func save(_ state: MonitorState) throws {
            if saved != nil { throw PersistenceError(.permissionDenied) }
            saved = state
        }
    }

    let key = SessionKey(provider: "claude-code", providerSessionID: "s1")
    let base = Date(timeIntervalSince1970: 2_000_000)

    func hookEvent(
        _ kind: EventKind, at offset: TimeInterval = 0,
        id: String = UUID().uuidString
    ) -> SessionEvent {
        SessionEvent(
            eventID: id,
            schemaVersion: 1,
            source: .hook,
            observedAt: base.addingTimeInterval(offset),
            receivedAt: base.addingTimeInterval(offset),
            observation: SessionObservation(key: key, cwd: "/tmp/proj"),
            kind: kind
        )
    }

    func persistedState(session activity: ActivityState, lifecycle: Lifecycle, closedAt: Date? = nil) -> MonitorState {
        let at = base.addingTimeInterval(-3_600)
        let liveness: LivenessAssessment
        switch lifecycle {
        case .live: liveness = .live
        case .stale: liveness = .staleSuspected(reason: .recovery, since: at)
        case .closed: liveness = .ended(reason: .sessionEnd, at: closedAt ?? at)
        }
        var state = MonitorState.empty
        state.sessions[key.storageKey] = SessionRecordV2(
            identity: SessionIdentity(key: key, process: nil),
            evidence: SessionEvidence(
                providerStatus: ProviderStatusEvidence(
                    activity: activity, source: .hook, confidence: .exact,
                    observedAt: at, activitySince: at, ingestSequence: 1,
                    terminal: lifecycle == .closed),
                liveness: LivenessEvidence(assessment: liveness, source: .hook, observedAt: at),
                attention: AttentionEvidence(state: .seen, source: .hook, observedAt: at),
                windowBinding: nil,
                metadata: MetadataEvidence(
                    cwd: "/tmp/proj", tty: nil, parentPID: nil,
                    processTree: [], lastObservedAt: at, closedAt: closedAt)),
            history: BoundedEventHistory(entries: []))
        return state
    }

    /// Projects a persisted record to its EffectiveSession display form.
    func effective(_ state: MonitorState, _ storageKey: String, now: Date) -> EffectiveSession? {
        state.sessions[storageKey].map { SessionProjector.project($0, now: now) }
    }

    func testLoadedLiveSessionsBecomeStaleOnInit() async {
        let memory = MemoryStore(initial: persistedState(session: .working, lifecycle: .live))
        let store = SessionStore(persistence: memory, now: { self.base })
        let snapshot = await store.snapshot()
        let session = effective(snapshot, key.storageKey, now: base)
        XCTAssertEqual(session?.lifecycle, .stale)
        // Persisted status is one hour old (beyond 2x hook TTL). Expired
        // evidence must not keep painting working after recovery demotion.
        XCTAssertEqual(session?.activity, .unknown)
        XCTAssertEqual(session?.confidence, .unknown)
    }

    func testOldClosedSessionsArePurgedOnInit() async {
        let old = persistedState(
            session: .turnFinished, lifecycle: .closed,
            closedAt: base.addingTimeInterval(-25 * 3_600))
        let store = SessionStore(persistence: MemoryStore(initial: old), now: { self.base })
        let snapshot = await store.snapshot()
        XCTAssertTrue(snapshot.sessions.isEmpty)
    }

    func testRecentClosedSessionsAreKeptOnInit() async {
        let recent = persistedState(
            session: .turnFinished, lifecycle: .closed,
            closedAt: base.addingTimeInterval(-3_600))
        let store = SessionStore(persistence: MemoryStore(initial: recent), now: { self.base })
        let snapshot = await store.snapshot()
        XCTAssertEqual(effective(snapshot, key.storageKey, now: base)?.lifecycle, .closed)
    }

    /// The contract is two-part since persistence became coalesced: `apply`
    /// publishes immediately, `flush` is what makes the file agree.
    func testApplyReducesAndPersists() async {
        let memory = MemoryStore()
        let store = SessionStore(persistence: memory, now: { self.base })
        await store.apply(hookEvent(.userPromptSubmit))
        let flush = await store.flush()
        let snapshot = await store.snapshot()
        XCTAssertEqual(effective(snapshot, key.storageKey, now: base)?.activity, .working)
        XCTAssertEqual(
            memory.storedState().flatMap { effective($0, key.storageKey, now: base) }?.activity,
            .working)
        XCTAssertEqual(flush, .written(revision: 1))
    }

    func testApplyPurgesClosedSessionsAfterRetention() async {
        final class ClockBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value: Date
            init(_ value: Date) { self.value = value }
            func get() -> Date { lock.lock(); defer { lock.unlock() }; return value }
            func set(_ new: Date) { lock.lock(); defer { lock.unlock() }; value = new }
        }
        let clock = ClockBox(base)
        let store = SessionStore(persistence: MemoryStore(), now: { clock.get() })
        await store.apply(hookEvent(.sessionEnd))
        clock.set(base.addingTimeInterval(25 * 3_600))
        // Any later event triggers the retention sweep.
        let other = SessionEvent(
            eventID: UUID().uuidString, schemaVersion: 1, source: .hook,
            observedAt: clock.get(), receivedAt: clock.get(),
            observation: SessionObservation(
                key: SessionKey(provider: "claude-code", providerSessionID: "s2"),
                cwd: "/tmp/other"
            ),
            kind: .sessionStart
        )
        await store.apply(other)
        let snapshot = await store.snapshot()
        XCTAssertNil(snapshot.sessions[key.storageKey])
        XCTAssertNotNil(snapshot.sessions["claude-code#s2"])
    }

    func testMaintenancePurgesWithoutANewProviderEvent() async {
        final class ClockBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value: Date
            init(_ value: Date) { self.value = value }
            func get() -> Date { lock.lock(); defer { lock.unlock() }; return value }
            func set(_ value: Date) { lock.lock(); defer { lock.unlock() }; self.value = value }
        }
        let clock = ClockBox(base)
        let store = SessionStore(persistence: MemoryStore(), now: { clock.get() })
        await store.apply(hookEvent(.sessionEnd))
        clock.set(base.addingTimeInterval(25 * 3_600))

        await store.performMaintenance()

        let snapshot = await store.snapshot()
        XCTAssertTrue(snapshot.sessions.isEmpty)
    }

    func testFailedSaveDoesNotDropInMemoryState() async {
        struct SaveError: Error {}
        final class ThrowingStore: StatePersisting, @unchecked Sendable {
            func loadForWriter() -> MonitorState? { nil }
            func save(_ state: MonitorState) throws { throw SaveError() }
        }
        let store = SessionStore(persistence: ThrowingStore(), now: { self.base })
        await store.apply(hookEvent(.userPromptSubmit))
        // The save threw, but the applied event must still be in memory.
        let snapshot = await store.snapshot()
        XCTAssertEqual(effective(snapshot, key.storageKey, now: base)?.activity, .working)
    }

    func testHealthReflectsSaveOutcome() async {
        final class ThrowingStore: StatePersisting, @unchecked Sendable {
            func loadForWriter() -> MonitorState? { nil }
            func save(_ state: MonitorState) throws { throw PersistenceError(.unknown) }
        }
        let store = SessionStore(persistence: ThrowingStore(), now: { self.base })
        await store.apply(hookEvent(.userPromptSubmit))
        await store.flush()
        if case .healthy = await store.health { XCTFail("should be degraded/unavailable") }
    }

    // MARK: Coalesced persistence

    /// Counts writes, which is the only way to observe that a burst of events
    /// costs one encode instead of one per event.
    private final class CountingStore: StatePersisting, @unchecked Sendable {
        private let lock = NSLock()
        private var stored: MonitorState?
        private(set) var saves = 0
        private(set) var encodedBytes = 0
        private let measureBytes: Bool

        init(measureBytes: Bool = false) {
            self.measureBytes = measureBytes
        }

        func loadForWriter() -> MonitorState? {
            lock.lock(); defer { lock.unlock() }
            return stored
        }

        func save(_ state: MonitorState) throws {
            lock.lock(); defer { lock.unlock() }
            stored = state
            if measureBytes {
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                encoder.outputFormatting = [.sortedKeys]
                encodedBytes += try encoder.encode(state).count
            }
            saves += 1
        }

        func storedState() -> MonitorState? {
            lock.lock(); defer { lock.unlock() }
            return stored
        }
    }

    /// The whole point of the change: encoding the full state is ~99 % of an
    /// applied event, so a burst must not pay it once per event.
    func testABurstOfEventsCostsASingleWrite() async {
        let counting = CountingStore()
        let store = SessionStore(persistence: counting, now: { self.base })

        for index in 0..<20 {
            await store.apply(hookEvent(.userPromptSubmit, id: "burst-\(index)"))
        }
        await store.flush()

        XCTAssertEqual(counting.saves, 1)
        XCTAssertNotNil(counting.storedState())
    }

    /// The state must reach disk on its own, without anyone calling flush: a
    /// design that only writes when asked would silently lose a quiet session.
    func testAPendingWriteLandsWithoutBeingAskedTo() async throws {
        let counting = CountingStore()
        let store = SessionStore(
            persistence: counting, flushInterval: 0.02,
            now: { self.base })

        await store.apply(hookEvent(.userPromptSubmit))
        XCTAssertEqual(counting.saves, 0, "the write must not be on the event path")

        try await Task.sleep(nanoseconds: 300_000_000)

        XCTAssertEqual(counting.saves, 1)
        let unwritten = await store.hasUnwrittenChanges
        XCTAssertFalse(unwritten)
    }

    func testPermanentFailureUsesBackoffInsteadOfQuarterSecondLoop() async throws {
        final class AlwaysFailingStore: StatePersisting, @unchecked Sendable {
            private let lock = NSLock()
            private var attempts = 0
            func loadForWriter() -> MonitorState? { nil }
            func save(_ state: MonitorState) throws {
                lock.lock()
                attempts += 1
                lock.unlock()
                throw PersistenceError(.diskFull)
            }
            var count: Int {
                lock.lock(); defer { lock.unlock() }
                return attempts
            }
        }
        let persistence = AlwaysFailingStore()
        let store = SessionStore(
            persistence: persistence, flushInterval: 0.01,
            now: { self.base })

        await store.apply(hookEvent(.userPromptSubmit))
        try await Task.sleep(nanoseconds: 400_000_000)

        XCTAssertEqual(
            persistence.count, 1,
            "first retry must wait one second, not spin at 250 ms")
        let unwritten = await store.hasUnwrittenChanges
        XCTAssertTrue(unwritten)
    }

    /// Zero interval restores write-through, which is what a caller that
    /// cannot tolerate any lag has to be able to ask for.
    func testZeroIntervalWritesOnEveryEvent() async {
        let counting = CountingStore()
        let store = SessionStore(
            persistence: counting, flushInterval: 0,
            now: { self.base })

        await store.apply(hookEvent(.userPromptSubmit, id: "a"))
        await store.apply(hookEvent(.userPromptSubmit, id: "b"))

        XCTAssertEqual(counting.saves, 2)
    }

    /// Deleting session data must not be undone by a write that was already
    /// scheduled when the user pressed the button.
    func testDeletionIsNotResurrectedByAPendingWrite() async throws {
        let counting = CountingStore()
        let store = SessionStore(persistence: counting, now: { self.base })

        await store.apply(hookEvent(.userPromptSubmit))
        try await store.clearSessionData()
        try await Task.sleep(nanoseconds: 400_000_000)

        XCTAssertEqual(counting.storedState()?.sessions.isEmpty, true)
        let snapshot = await store.snapshot()
        XCTAssertTrue(snapshot.sessions.isEmpty)
    }

    /// Persistence with a slow `save`, so a test can have a write genuinely in
    /// flight. It sleeps rather than waiting on a semaphore: only one thread is
    /// ever blocked, and nothing else has to be released to make progress.
    private final class SlowStore: StatePersisting, @unchecked Sendable {
        private let lock = NSLock()
        private var stored: MonitorState?
        private var saves = 0
        let duration: TimeInterval

        init(duration: TimeInterval) { self.duration = duration }

        func loadForWriter() -> MonitorState? {
            lock.lock(); defer { lock.unlock() }
            return stored
        }

        func save(_ state: MonitorState) throws {
            Thread.sleep(forTimeInterval: duration)
            lock.lock()
            stored = state
            saves += 1
            lock.unlock()
        }

        var completedSaves: Int { lock.lock(); defer { lock.unlock() }; return saves }
        func storedState() -> MonitorState? { lock.lock(); defer { lock.unlock() }; return stored }
    }

    /// `persistNow` clears the dirty flag before it suspends, so a flush that
    /// arrives while a write is in flight would otherwise see "nothing to do"
    /// and report the file as current. The caller is usually about to exit the
    /// process, which is exactly when that lie costs something.
    func testFlushWaitsForAWriteThatIsAlreadyInFlight() async throws {
        let slow = SlowStore(duration: 0.4)
        let store = SessionStore(
            persistence: slow, flushInterval: 0.01,
            now: { self.base })

        await store.apply(hookEvent(.userPromptSubmit))
        // Long enough for the scheduled flush to have entered save().
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(slow.completedSaves, 0, "the write must still be running")

        await store.flush()

        XCTAssertEqual(
            slow.completedSaves, 1,
            "flush must not return before the write it waited for")
        XCTAssertNotNil(slow.storedState())
    }

    /// Persistence whose DELETION is slow, so a test can reach into the window
    /// where the store is suspended and the actor is free.
    private final class SlowClearStore: StatePersisting, @unchecked Sendable {
        private let lock = NSLock()
        private var stored: MonitorState?
        private var writes: [MonitorState] = []
        let clearDuration: TimeInterval

        init(clearDuration: TimeInterval) { self.clearDuration = clearDuration }

        func loadForWriter() -> MonitorState? {
            lock.lock(); defer { lock.unlock() }
            return stored
        }

        func save(_ state: MonitorState) throws {
            lock.lock(); defer { lock.unlock() }
            stored = state
            writes.append(state)
        }

        func clearRetainedSessionData() throws {
            Thread.sleep(forTimeInterval: clearDuration)
            lock.lock(); defer { lock.unlock() }
            stored = .empty
            writes.append(.empty)
        }

        var persisted: MonitorState? { lock.lock(); defer { lock.unlock() }; return stored }
        var writeCount: Int { lock.lock(); defer { lock.unlock() }; return writes.count }
    }

    /// The privacy path: deleting session data must actually delete it.
    ///
    /// The deletion suspends on the writer and this actor is FREE meanwhile, so
    /// an event arriving in that window marks the state dirty and a flush would
    /// write the NOT-YET-CLEARED state back — with a higher ticket than the
    /// deletion took, so ticket ordering cannot catch it. The user was told the
    /// data was gone while the file still held every record, and a restart
    /// brought them all back.
    ///
    /// Reproduced adversarially at roughly 9 % of attempts before the fix. The
    /// flush here is explicit rather than raced, so the test states the
    /// invariant instead of gambling on a scheduler.
    func testAnEventDuringDeletionCannotResurrectTheData() async throws {
        let persistence = SlowClearStore(clearDuration: 0.3)
        let store = SessionStore(
            persistence: persistence, flushInterval: 10,
            now: { self.base })
        await store.apply(hookEvent(.userPromptSubmit, id: "before-delete"))

        let deletion = Task { try await store.clearSessionData() }
        try await Task.sleep(nanoseconds: 80_000_000)  // inside the deletion

        await store.apply(hookEvent(.userPromptSubmit, id: "during-delete"))
        await store.flush()

        try await deletion.value

        XCTAssertEqual(
            persistence.persisted?.sessions.isEmpty, true,
            "the file must not hold what the user just deleted")
        let snapshot = await store.snapshot()
        XCTAssertTrue(snapshot.sessions.isEmpty)
    }

    /// And the write must not merely be ordered after the deletion: it must not
    /// happen at all while one is in flight.
    func testNoWriteHappensWhileADeletionIsInFlight() async throws {
        let persistence = SlowClearStore(clearDuration: 0.3)
        let store = SessionStore(
            persistence: persistence, flushInterval: 10,
            now: { self.base })
        await store.apply(hookEvent(.userPromptSubmit, id: "a"))
        await store.flush()
        let before = persistence.writeCount

        let deletion = Task { try await store.clearSessionData() }
        try await Task.sleep(nanoseconds: 80_000_000)
        await store.apply(hookEvent(.userPromptSubmit, id: "b"))
        await store.flush()
        let during = persistence.writeCount

        try await deletion.value

        XCTAssertEqual(during, before, "no write may land between clear-begin and clear-end")
    }

    /// Maintenance runs on a timer and is the safety net for a state that went
    /// quiet with an unwritten change.
    func testMaintenanceFlushesUnwrittenState() async {
        let counting = CountingStore()
        let store = SessionStore(
            persistence: counting, flushInterval: 3600,
            now: { self.base })

        await store.apply(hookEvent(.userPromptSubmit))
        XCTAssertEqual(counting.saves, 0)

        await store.performMaintenance()

        XCTAssertEqual(counting.saves, 1)
    }

    func testInitBackfillsLastKnownGoodWrite() async {
        let stamp = Date(timeIntervalSince1970: 1_752_900_000)
        let store = SessionStore(persistence: MemoryStore(), lastKnownGoodWrite: stamp)
        let health = await store.health
        XCTAssertEqual(health, .healthy(lastSuccessfulWrite: stamp))
    }

    func testInitWithoutBackfillKeepsDistantPast() async {
        let store = SessionStore(persistence: MemoryStore())
        let health = await store.health
        XCTAssertEqual(health, .healthy(lastSuccessfulWrite: .distantPast))
    }

    func testRecoveryReasonSurvivesHealthyEmptyStartUntilUserClearsData() async throws {
        final class RecoveredStore: StatePersisting, @unchecked Sendable {
            func loadForWriter() -> MonitorState? { nil }
            func loadForWriterChecked() -> WriterLoadResult {
                .recoveredEmpty(.corruptStateQuarantined)
            }
            func save(_ state: MonitorState) throws {}
        }
        let store = SessionStore(persistence: RecoveredStore(), now: { self.base })
        let recovered = await store.recovery
        XCTAssertEqual(recovered, .corruptStateQuarantined)

        try await store.clearSessionData()

        let clearedRecovery = await store.recovery
        XCTAssertNil(clearedRecovery)
    }

    /// The repair path is not the quarantine path: sessions the migrator kept
    /// must actually reach the running store, not just an empty recovery
    /// state with a reason attached.
    func testLoadedRepairedKeepsTheSurvivingSessionsAndSurfacesRecovery() async throws {
        let key = SessionKey(provider: "claude-code", providerSessionID: "s1")
        let at = Date(timeIntervalSince1970: 1_000_000)
        let survivor = SessionRecordV2(
            identity: SessionIdentity(key: key, process: nil),
            evidence: SessionEvidence(
                providerStatus: nil,
                liveness: LivenessEvidence(assessment: .live, source: .hook, observedAt: at),
                attention: nil, windowBinding: nil,
                metadata: MetadataEvidence(
                    cwd: "/tmp/proj", tty: nil, parentPID: nil,
                    processTree: [], lastObservedAt: at, closedAt: nil)),
            history: BoundedEventHistory(entries: []))
        let repairedState = MonitorState(
            schemaVersion: MonitorState.currentSchemaVersion,
            sessions: [key.storageKey: survivor], recentEventIDs: [])

        final class RepairedStore: StatePersisting, @unchecked Sendable {
            let state: MonitorState
            init(state: MonitorState) { self.state = state }
            func loadForWriter() -> MonitorState? { state }
            func loadForWriterChecked() -> WriterLoadResult {
                .loadedRepaired(
                    state,
                    droppedSessionKeys: ["claude-code#broken"],
                    sanitizedSessionKeys: [],
                    cappedSessionKeys: [])
            }
            func save(_ state: MonitorState) throws {}
        }
        let store = SessionStore(
            persistence: RepairedStore(state: repairedState), now: { self.base })

        let recovery = await store.recovery
        XCTAssertEqual(recovery, .invalidSessionsDropped)
        let snapshot = await store.snapshot()
        XCTAssertNotNil(snapshot.sessions[key.storageKey], "the surviving session must still load")
    }

    /// The load-side cap eviction is its own recovery reason, and a load that
    /// both dropped an invalid session and evicted for the cap reports both.
    func testCapEvictionOnLoadReportsItsOwnRecoveryReason() async {
        final class CappedStore: StatePersisting, @unchecked Sendable {
            let dropped: [String]
            init(dropped: [String]) { self.dropped = dropped }
            func loadForWriter() -> MonitorState? { .empty }
            func loadForWriterChecked() -> WriterLoadResult {
                .loadedRepaired(
                    .empty, droppedSessionKeys: dropped, sanitizedSessionKeys: [],
                    cappedSessionKeys: ["claude-code#oldest"])
            }
            func save(_ state: MonitorState) throws {}
        }

        let capOnly = SessionStore(persistence: CappedStore(dropped: []), now: { self.base })
        let capOnlyRecovery = await capOnly.recovery
        XCTAssertEqual(capOnlyRecovery, .sessionCapExceeded)

        let both = SessionStore(
            persistence: CappedStore(dropped: ["claude-code#broken"]), now: { self.base })
        let bothRecovery = await both.recovery
        XCTAssertEqual(bothRecovery, .invalidSessionsDroppedAndSessionCapExceeded)
    }

    /// A repair that only sanitized session METADATA cost no session, so it
    /// must not report a persistence recovery — that report downgrades health
    /// and would raise a dead-tracking banner for a discarded model label.
    /// It also must not clear a recovery the caller already handed in.
    func testASanitizeOnlyRepairIsNoPersistenceRecovery() async {
        let key = SessionKey(provider: "claude-code", providerSessionID: "s1")
        let at = Date(timeIntervalSince1970: 1_000_000)
        let survivor = SessionRecordV2(
            identity: SessionIdentity(key: key, process: nil),
            evidence: SessionEvidence(
                providerStatus: nil,
                liveness: LivenessEvidence(assessment: .live, source: .hook, observedAt: at),
                attention: nil, windowBinding: nil,
                metadata: MetadataEvidence(
                    cwd: "/tmp/proj", tty: nil, parentPID: nil,
                    processTree: [], lastObservedAt: at, closedAt: nil)),
            history: BoundedEventHistory(entries: []))
        let sanitizedState = MonitorState(
            schemaVersion: MonitorState.currentSchemaVersion,
            sessions: [key.storageKey: survivor], recentEventIDs: [])

        final class SanitizedStore: StatePersisting, @unchecked Sendable {
            let state: MonitorState
            init(state: MonitorState) { self.state = state }
            func loadForWriter() -> MonitorState? { state }
            func loadForWriterChecked() -> WriterLoadResult {
                .loadedRepaired(
                    state,
                    droppedSessionKeys: [],
                    sanitizedSessionKeys: ["claude-code#s1"],
                    cappedSessionKeys: [])
            }
            func save(_ state: MonitorState) throws {}
        }

        let store = SessionStore(
            persistence: SanitizedStore(state: sanitizedState), now: { self.base })
        let recovery = await store.recovery
        XCTAssertNil(recovery)
        let snapshot = await store.snapshot()
        XCTAssertNotNil(snapshot.sessions[key.storageKey], "the session must still load")

        let withPriorRecovery = SessionStore(
            persistence: SanitizedStore(state: sanitizedState),
            initialRecovery: .corruptStateQuarantined,
            now: { self.base })
        let kept = await withPriorRecovery.recovery
        XCTAssertEqual(kept, .corruptStateQuarantined)
    }

    func testBackfilledTimestampCarriesIntoDegraded() async {
        // A failing save after backfill must still report the old good write.
        final class FailingStore: StatePersisting, @unchecked Sendable {
            func loadForWriter() -> MonitorState? { nil }
            func save(_ state: MonitorState) throws { throw PersistenceError(.diskFull) }
        }
        let stamp = Date(timeIntervalSince1970: 1_752_900_000)
        let store = SessionStore(persistence: FailingStore(), lastKnownGoodWrite: stamp)
        let key = SessionKey(provider: "claude-code", providerSessionID: "s1")
        await store.apply(
            SessionEvent(
                eventID: "e1", schemaVersion: 1, source: .hook,
                observedAt: Date(), receivedAt: Date(),
                observation: SessionObservation(key: key), kind: .sessionStart))
        await store.flush()
        let health = await store.health
        XCTAssertEqual(health, .degraded(lastSuccessfulWrite: stamp, issue: .diskFull))
    }

    func testStreamPrimesWithRecoveredStateThenYieldsUpdates() async {
        let memory = MemoryStore(initial: persistedState(session: .working, lifecycle: .live))
        let store = SessionStore(persistence: memory, now: { self.base })
        var iterator = store.stateStream.makeAsyncIterator()
        // Initial delivery is the recovered state: the loaded live session is stale.
        let first = await iterator.next()
        XCTAssertEqual(first.flatMap { effective($0, key.storageKey, now: base) }?.lifecycle, .stale)
        // A subsequent apply is delivered as the next element.
        await store.apply(hookEvent(.userPromptSubmit))
        let second = await iterator.next()
        XCTAssertEqual(second.flatMap { effective($0, key.storageKey, now: base) }?.activity, .working)
        XCTAssertEqual(second.flatMap { effective($0, key.storageKey, now: base) }?.lifecycle, .live)
    }

    func testClearSessionDataPersistsAndPublishesEmptyState() async throws {
        let memory = MemoryStore()
        let store = SessionStore(persistence: memory, now: { self.base })
        await store.apply(hookEvent(.userPromptSubmit))
        var iterator = store.stateStream.makeAsyncIterator()
        _ = await iterator.next()

        try await store.clearSessionData()

        let snapshot = await store.snapshot()
        let streamed = await iterator.next()
        let health = await store.health
        XCTAssertTrue(snapshot.sessions.isEmpty)
        XCTAssertTrue(try XCTUnwrap(memory.storedState()).sessions.isEmpty)
        XCTAssertTrue(try XCTUnwrap(streamed).sessions.isEmpty)
        XCTAssertEqual(health, .healthy(lastSuccessfulWrite: base))
    }

    /// Deleting local session data must also remove data that lives outside
    /// StatePersisting: the relay spool and the integration audit log both
    /// carry session ids and working directories.
    func testClearSessionDataRunsAdditionalCleanup() async throws {
        final class Flag: @unchecked Sendable {
            private let lock = NSLock()
            private var value = false
            func set() { lock.lock(); value = true; lock.unlock() }
            var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
        }
        let cleaned = Flag()
        let store = SessionStore(
            persistence: MemoryStore(),
            additionalCleanup: { cleaned.set() },
            now: { self.base })
        try await store.clearSessionData()
        XCTAssertTrue(cleaned.isSet)
    }

    /// A cleanup failure must fail the whole deletion: the UI may never report
    /// success while local data remains.
    func testClearSessionDataFailsWhenAdditionalCleanupThrows() async {
        struct CleanupError: Error {}
        let memory = MemoryStore()
        let store = SessionStore(
            persistence: memory,
            additionalCleanup: { throw CleanupError() },
            now: { self.base })
        await store.apply(hookEvent(.userPromptSubmit))
        do {
            try await store.clearSessionData()
            XCTFail("expected the cleanup failure to propagate")
        } catch {}
        let snapshot = await store.snapshot()
        XCTAssertTrue(
            snapshot.sessions.isEmpty,
            "primary data already deleted must never be resurrected")
    }

    func testClearSessionDataKeepsCurrentStateWhenPersistenceFails() async {
        let persistence = FailingAfterFirstSaveStore()
        let store = SessionStore(persistence: persistence, now: { self.base })
        await store.apply(hookEvent(.userPromptSubmit))
        // Consumes the one save this fixture allows, so the deletion below is
        // the failing one. Without the flush the apply never wrote at all.
        await store.flush()

        do {
            try await store.clearSessionData()
            XCTFail("expected persistence failure")
        } catch {}

        let snapshot = await store.snapshot()
        let health = await store.health
        XCTAssertFalse(snapshot.sessions.isEmpty)
        XCTAssertEqual(
            health,
            .degraded(lastSuccessfulWrite: base, issue: .permissionDenied))
    }

    // MARK: Session cap

    private func cappedRecord(
        _ id: String, _ assessment: LivenessAssessment, observedAt: Date
    ) -> (String, SessionRecordV3) {
        let key = SessionKey(provider: "claude-code", providerSessionID: id)
        return (
            key.storageKey,
            SessionRecordV3(
                identity: SessionIdentity(key: key, process: nil),
                evidence: SessionEvidence(
                    providerStatus: nil,
                    liveness: LivenessEvidence(assessment: assessment, source: .hook, observedAt: observedAt),
                    attention: nil, windowBinding: nil,
                    metadata: MetadataEvidence(
                        cwd: "/tmp/proj", tty: nil, parentPID: nil,
                        processTree: [], lastObservedAt: observedAt, closedAt: nil)),
                history: BoundedEventHistory(entries: []))
        )
    }

    /// 2047 live sessions plus two ended ones (both inside the 24 h
    /// retention) is 2049 at init. Exactly one goes: the ended session with
    /// the older end, not the newer ended one and not a live one.
    func testInitEvictsTheOldestEndedSessionFirstWhenAboveTheCap() async {
        var state = MonitorState.empty
        for index in 0..<(SessionCapPolicy.maxSessions - 1) {
            let (key, record) = cappedRecord(
                String(format: "l%04d", index), .live, observedAt: base.addingTimeInterval(Double(index)))
            state.sessions[key] = record
        }
        let (olderEnded, olderRecord) = cappedRecord(
            "ended-older", .ended(reason: .sessionEnd, at: base.addingTimeInterval(-7_200)),
            observedAt: base.addingTimeInterval(-7_200))
        let (newerEnded, newerRecord) = cappedRecord(
            "ended-newer", .ended(reason: .sessionEnd, at: base.addingTimeInterval(-3_600)),
            observedAt: base.addingTimeInterval(-3_600))
        state.sessions[olderEnded] = olderRecord
        state.sessions[newerEnded] = newerRecord

        let store = SessionStore(persistence: MemoryStore(initial: state), now: { self.base })
        let snapshot = await store.snapshot()
        let diagnostics = await store.capDiagnostics

        XCTAssertEqual(snapshot.sessions.count, SessionCapPolicy.maxSessions)
        XCTAssertNil(snapshot.sessions[olderEnded])
        XCTAssertNotNil(snapshot.sessions[newerEnded])
        XCTAssertEqual(diagnostics.endedEvicted, 1)
        XCTAssertEqual(diagnostics.staleEvicted, 0)
        XCTAssertEqual(diagnostics.liveOmittedFromPersistence, 0)
    }

    /// Live sessions alone above the cap: memory keeps all of them (the
    /// product shows them), the file gets the newest 2048 by evidence time,
    /// and the omission is counted. What was written loads back without a
    /// repair, which is the whole point of bounding on the write side.
    func testLiveOverflowStaysInMemoryAndPersistsTheNewestWithACounter() async {
        let memory = MemoryStore()
        let store = SessionStore(persistence: memory, now: { self.base })
        let count = SessionCapPolicy.maxSessions + 1
        for index in 0..<count {
            let key = SessionKey(provider: "claude-code", providerSessionID: String(format: "l%04d", index))
            await store.apply(
                SessionEvent(
                    eventID: "cap-\(index)", schemaVersion: 1, source: .hook,
                    observedAt: base.addingTimeInterval(Double(index)),
                    receivedAt: base.addingTimeInterval(Double(index)),
                    observation: SessionObservation(key: key, cwd: "/tmp/proj"),
                    kind: .userPromptSubmit))
        }
        _ = await store.flush()

        let snapshot = await store.snapshot()
        let diagnostics = await store.capDiagnostics
        let persisted = memory.storedState()

        XCTAssertEqual(snapshot.sessions.count, count, "live sessions are never evicted from memory")
        XCTAssertEqual(persisted?.sessions.count, SessionCapPolicy.maxSessions)
        XCTAssertNil(persisted?.sessions["claude-code#l0000"], "the oldest evidence is what the file lacks")
        XCTAssertNotNil(persisted?.sessions["claude-code#l2048"])
        XCTAssertEqual(diagnostics.liveOmittedByLastWrite, 1)
        XCTAssertGreaterThanOrEqual(diagnostics.liveOmittedFromPersistence, 1)
        XCTAssertEqual(diagnostics.endedEvicted, 0)
        XCTAssertEqual(diagnostics.staleEvicted, 0)
    }

    /// At the cap with every session stale, one more live session arriving
    /// evicts exactly one stale session (tier 2) rather than letting the
    /// state grow past what the loader accepts.
    func testApplyEvictsAStaleSessionWhenANewLiveOneCrossesTheCap() async {
        var state = MonitorState.empty
        for index in 0..<SessionCapPolicy.maxSessions {
            let (key, record) = cappedRecord(
                String(format: "s%04d", index), .live, observedAt: base.addingTimeInterval(Double(index)))
            state.sessions[key] = record
        }
        let store = SessionStore(persistence: MemoryStore(initial: state), now: { self.base })
        // init marked every loaded live session stale; none evicted yet.
        await store.apply(hookEvent(.userPromptSubmit, at: 10_000, id: "fresh"))

        let snapshot = await store.snapshot()
        let diagnostics = await store.capDiagnostics
        XCTAssertEqual(snapshot.sessions.count, SessionCapPolicy.maxSessions)
        XCTAssertNotNil(snapshot.sessions[key.storageKey], "the fresh live session is kept")
        XCTAssertNil(snapshot.sessions["claude-code#s0000"], "the stale session with the oldest evidence goes")
        XCTAssertEqual(diagnostics.staleEvicted, 1)
    }

    // MARK: - Start-up from a missing or corrupt state file (real FileStateStore)

    private func withTempStateDirectory(_ body: (URL) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-store-start-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try await body(directory)
    }

    func testMissingStateFileGivesEmptySnapshotAndNoRecovery() async throws {
        try await withTempStateDirectory { directory in
            let fileURL = directory.appendingPathComponent("state.json")
            let store = SessionStore(
                persistence: FileStateStore(fileURL: fileURL),
                flushInterval: 0, now: { self.base })
            let snapshot = await store.snapshot()
            let recovery = await store.recovery
            XCTAssertTrue(snapshot.sessions.isEmpty, "no session, so none can be live or working")
            XCTAssertNil(recovery, "a missing file is a first start, not a recovery")
            XCTAssertFalse(
                FileManager.default.fileExists(atPath: fileURL.path),
                "loading must not create the file")
        }
    }

    func testCorruptStateFileGivesEmptySnapshotAndQuarantineSignal() async throws {
        try await withTempStateDirectory { directory in
            let fileURL = directory.appendingPathComponent("state.json")
            let original = Data("not json {{{".utf8)
            try original.write(to: fileURL)
            let listing = {
                Set(
                    try FileManager.default
                        .contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                        .map(\.lastPathComponent))
            }
            let before = try listing()
            let store = SessionStore(
                persistence: FileStateStore(fileURL: fileURL),
                flushInterval: 0, now: { self.base })
            let snapshot = await store.snapshot()
            let recovery = await store.recovery
            XCTAssertTrue(snapshot.sessions.isEmpty, "no session, so none can be live or working")
            XCTAssertEqual(recovery, .corruptStateQuarantined)
            XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
            let added = try listing().subtracting(before)
            XCTAssertEqual(added.count, 1, "exactly one new entry: the quarantined original")
            let backup = try XCTUnwrap(added.first)
            XCTAssertEqual(
                try Data(contentsOf: directory.appendingPathComponent(backup)), original,
                "original bytes kept")
        }
    }

    func testRestoredFutureStampedSlotProjectsStaleNonExactAndLaterHookStopWins() async {
        let future = base.addingTimeInterval(3_600)
        var initial = MonitorState.empty
        initial.sessions[key.storageKey] = SessionRecordV2(
            identity: SessionIdentity(key: key, process: nil),
            evidence: SessionEvidence(
                providerStatus: ProviderStatusEvidence(
                    activity: .working,
                    source: .openTelemetry,
                    confidence: .exact,
                    observedAt: future,
                    activitySince: future,
                    ingestSequence: 1,
                    terminal: false),
                liveness: LivenessEvidence(assessment: .live, source: .openTelemetry, observedAt: future),
                attention: AttentionEvidence(state: .seen, source: .openTelemetry, observedAt: future),
                windowBinding: nil,
                metadata: MetadataEvidence(
                    cwd: "/tmp/proj",
                    tty: nil,
                    parentPID: nil,
                    processTree: [],
                    lastObservedAt: future,
                    closedAt: nil)),
            history: BoundedEventHistory(entries: []))

        let store = SessionStore(persistence: MemoryStore(initial: initial), now: { self.base })
        let restored = effective(await store.snapshot(), key.storageKey, now: base)
        XCTAssertEqual(restored?.lifecycle, .stale)
        XCTAssertNotEqual(restored?.confidence, .exact)

        await store.apply(hookEvent(.stop(windowFocused: false), at: 1, id: "stop-after-restore"))
        let afterStop = effective(
            await store.snapshot(),
            key.storageKey,
            now: base.addingTimeInterval(1))
        XCTAssertEqual(afterStop?.activity, .turnFinished)
        XCTAssertEqual(afterStop?.lifecycle, .live)
        XCTAssertEqual(afterStop?.confidence, .exact)
    }

    // MARK: - Write reduction and critical-transition coalescing

    func testDuplicateEventDoesNotTriggerWriteOrStreamEmission() async {
        let counting = CountingStore()
        let store = SessionStore(
            persistence: counting, flushInterval: 0,
            now: { self.base })
        var iterator = store.stateStream.makeAsyncIterator()
        _ = await iterator.next()  // initial empty state

        let event = hookEvent(.userPromptSubmit, id: "dup-1")
        await store.apply(event)
        let afterFirst = await iterator.next()
        XCTAssertNotNil(afterFirst?.sessions[key.storageKey])
        XCTAssertEqual(counting.saves, 1)

        // Applying the exact same eventID again is a reducer no-op: no save,
        // and the next state emitted on the stream must be the subsequent real
        // event rather than a duplicate snapshot.
        await store.apply(event)
        XCTAssertEqual(counting.saves, 1)

        await store.apply(hookEvent(.stop(windowFocused: false), at: 1, id: "after-dup"))
        let afterSecond = await iterator.next()
        XCTAssertEqual(counting.saves, 2)
        XCTAssertEqual(
            afterSecond.flatMap { effective($0, key.storageKey, now: base.addingTimeInterval(1)) }?
                .activity,
            .turnFinished)
    }

    func testRoutineUpdatesCoalesceLongerWhileCriticalTransitionUpgradesPendingFlush() async throws {
        let counting = CountingStore()
        let store = SessionStore(
            persistence: counting,
            flushInterval: 10,
            criticalFlushInterval: 0.03,
            now: { self.base })

        func waitForPersistence() async throws {
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .seconds(2))
            while clock.now < deadline, await store.hasUnwrittenChanges {
                try await Task.sleep(for: .milliseconds(10), clock: clock)
            }
        }

        // New session is a critical transition: lands on the fast window.
        await store.apply(hookEvent(.userPromptSubmit, at: 0, id: "start-1"))
        try await waitForPersistence()
        XCTAssertEqual(counting.saves, 1)
        let unwrittenAfterStart = await store.hasUnwrittenChanges
        XCTAssertFalse(unwrittenAfterStart)

        // Routine burst (activity/liveness/attention unchanged) stays on the
        // longer 10 s routine window instead of rewriting on every event.
        for index in 1...10 {
            await store.apply(
                hookEvent(.toolCompleted, at: TimeInterval(index), id: "routine-\(index)"))
        }
        try await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertEqual(
            counting.saves, 1,
            "routine updates must coalesce under flushInterval rather than rewriting immediately")
        let unwrittenDuringRoutine = await store.hasUnwrittenChanges
        XCTAssertTrue(unwrittenDuringRoutine)

        // Critical transition (working -> turnFinished, attention -> unseen)
        // upgrades the pending 10 s routine timer to the fast critical window.
        await store.apply(hookEvent(.stop(windowFocused: false), at: 11, id: "critical-stop"))
        try await waitForPersistence()
        XCTAssertEqual(counting.saves, 2)
        let unwrittenAfterCritical = await store.hasUnwrittenChanges
        XCTAssertFalse(unwrittenAfterCritical)
        XCTAssertEqual(
            counting.storedState().flatMap {
                effective($0, key.storageKey, now: base.addingTimeInterval(11))
            }?.activity,
            .turnFinished)
    }

    func testRoutineBurstRemainsVisibleAndShutdownSavesLatestRevision() async {
        let counting = CountingStore()
        let store = SessionStore(persistence: counting, now: { self.base })
        await store.apply(hookEvent(.userPromptSubmit, id: "start"))
        _ = await store.flush()
        for index in 1...60 {
            await store.apply(hookEvent(.toolCompleted, at: Double(index), id: "tool-\(index)"))
        }
        let live = await store.snapshot()
        XCTAssertNotEqual(counting.storedState(), live)
        XCTAssertEqual(counting.saves, 1)
        _ = await store.flush()
        XCTAssertEqual(counting.storedState(), live)
        XCTAssertEqual(counting.saves, 2)
        await store.performMaintenance()
        XCTAssertEqual(counting.saves, 2)
    }

    /// Compare the same routine burst under both scheduling policies.
    func testRoutineWriteVolumeReplay() async throws {
        let released = CountingStore(measureBytes: true)
        let candidate = CountingStore(measureBytes: true)
        let baseline = SessionStore(
            persistence: released, flushInterval: 3, criticalFlushInterval: 0.25,
            now: { self.base })
        let current = SessionStore(persistence: candidate, now: { self.base })
        for store in [baseline, current] {
            await store.apply(hookEvent(.userPromptSubmit, id: "start"))
            _ = await store.flush()
        }
        for index in 1...40 {
            let event = hookEvent(.toolCompleted, at: Double(index), id: "tool-\(index)")
            await baseline.apply(event)
            await current.apply(event)
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        for store in [baseline, current] { _ = await store.flush() }
        XCTAssertEqual(released.storedState(), candidate.storedState())
        XCTAssertLessThan(candidate.saves, released.saves)
        XCTAssertLessThan(candidate.encodedBytes, released.encodedBytes)
        print(
            "Write replay: release \(released.saves) saves / \(released.encodedBytes) bytes, "
                + "candidate \(candidate.saves) saves / \(candidate.encodedBytes) bytes")
    }

    func testStateWriterSkipsRedundantSaveForIdenticalState() async throws {
        let counting = CountingStore()
        let writer = StateWriter(persistence: counting)
        let firstState = persistedState(session: .working, lifecycle: .live)
        let secondState = persistedState(session: .turnFinished, lifecycle: .live)

        let first = await writer.write(firstState, ticket: 1)
        XCTAssertEqual(first, .written(ticket: 1))
        XCTAssertEqual(counting.saves, 1)

        // Identical MonitorState with a newer ticket skips encoding and disk I/O.
        let redundant = await writer.write(firstState, ticket: 2)
        XCTAssertEqual(redundant, .written(ticket: 2))
        XCTAssertEqual(counting.saves, 1)

        // Changed MonitorState writes normally.
        let changed = await writer.write(secondState, ticket: 3)
        XCTAssertEqual(changed, .written(ticket: 3))
        XCTAssertEqual(counting.saves, 2)

        // Clearing persists .empty; writing .empty again skips redundant save.
        try await writer.clearRetainedSessionData(ticket: 4)
        XCTAssertEqual(counting.saves, 3)
        let redundantEmpty = await writer.write(.empty, ticket: 5)
        XCTAssertEqual(redundantEmpty, .written(ticket: 5))
        XCTAssertEqual(counting.saves, 3)
    }
}
