import Darwin
import DomainCore
import XCTest
@testable import LifecycleKit

final class AntigravityProcessLossTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 100_000)
    private let key = SessionKey(provider: "antigravity", providerSessionID: "synthetic-session")

    private func hook(_ kind: EventKind, at date: Date, process: ProcessIdentity) -> SessionEvent {
        SessionEvent(
            eventID: UUID().uuidString, schemaVersion: 1, source: .hook,
            observedAt: date, receivedAt: date,
            observation: SessionObservation(
                key: key, parentPID: process.pid, processTree: [process.pid],
                processStartTimeMicros: process.startTimeMicros),
            kind: kind)
    }

    func testMismatchedHookParentCannotTriggerImmediateHide() throws {
        var event = hook(.sessionStart, at: start, process: process)
        event.observation.parentPID = process.pid + 1
        let state = Reducer.reduce(.empty, event)
        let record = try XCTUnwrap(state.sessions[key.storageKey])
        XCTAssertFalse(record.hasExactAntigravityProcessBinding)
        var coordinator = LifecycleCoordinator()
        let events = coordinator.handle(
            .confirmedProcessExit(key: key), sessions: SessionSnapshotBuilder.snapshots(from: state),
            now: start.addingTimeInterval(31))
        XCTAssertTrue(events.isEmpty)
    }

    func testConfirmationOfExistingLossDoesNotDelayReconciliation() async throws {
        struct Gone: ProcessProbing {
            func isAlive(_ identity: ProcessIdentity) -> Bool { false }
            func result(for identity: ProcessIdentity) -> ProcessProbeResult { .gone }
        }
        let missing = start.addingTimeInterval(80)
        var loss = try lossEvent(for: started(), at: missing)
        loss.sensorID = SensorID(kind: .process, instance: "lifecycle")
        var state = Reducer.reduce(started(), loss)
        XCTAssertFalse(try XCTUnwrap(state.sessions[key.storageKey]).hasConfirmedProcessLoss)
        let driver = LifecycleDriver(
            probe: Gone(),
            snapshot: { SessionSnapshotBuilder.snapshots(from: state) },
            apply: { state = Reducer.reduce(state, $0) })
        let deadline = missing.addingTimeInterval(300)
        await driver.tick(now: deadline)
        XCTAssertEqual(state.sessions[key.storageKey]?.evidence.metadata.closedAt, deadline)
    }

    func testDelayedHookBetweenFinalSnapshotAndApplyCancelsPendingEnd() throws {
        let missing = start.addingTimeInterval(80)
        let stale = Reducer.reduce(started(), try lossEvent(for: started(), at: missing))
        let deadline = missing.addingTimeInterval(300)
        var coordinator = LifecycleCoordinator()
        let pending = try XCTUnwrap(
            coordinator.handle(
                .reconciliationTick, sessions: SessionSnapshotBuilder.snapshots(from: stale), now: deadline
            ).first)
        let recovered = Reducer.reduce(
            stale, hook(.userPromptSubmit, at: deadline.addingTimeInterval(-1), process: process))
        XCTAssertEqual(recovered.sessions[key.storageKey]?.evidence.liveness.assessment, .live)
        XCTAssertTrue(Reducer.reduce(recovered, pending) == recovered)

        var secondLoss = try lossEvent(for: recovered, at: deadline)
        secondLoss.sensorID = .processLifecycle
        let staleAgain = Reducer.reduce(recovered, secondLoss)
        XCTAssertEqual(
            staleAgain.sessions[key.storageKey]?.evidence.liveness.assessment,
            .staleSuspected(reason: .processMissing, since: deadline))
        XCTAssertTrue(Reducer.reduce(staleAgain, pending) == staleAgain)
    }

    func testRecoveredProcessWinsAtTheReconciliationDeadline() async throws {
        struct Recovered: ProcessProbing {
            func isAlive(_ identity: ProcessIdentity) -> Bool { true }
        }
        let missing = start.addingTimeInterval(80)
        var state = Reducer.reduce(started(), try lossEvent(for: started(), at: missing))
        let driver = LifecycleDriver(
            probe: Recovered(),
            snapshot: { SessionSnapshotBuilder.snapshots(from: state) },
            apply: { state = Reducer.reduce(state, $0) })
        await driver.tick(now: missing.addingTimeInterval(300))
        let record = try XCTUnwrap(state.sessions[key.storageKey])
        XCTAssertEqual(record.evidence.liveness.assessment, .live)
        XCTAssertNil(record.evidence.metadata.closedAt)
    }

    func testConfirmedPIDReuseHidesAntigravityAtFirstLifecycleTick() async throws {
        // A live process with a different generation proves the bound process
        // is gone without killing any real process or reading provider state.
        let oldProcess = ProcessIdentity(pid: getpid(), startTimeMicros: 1)
        var state = Reducer.reduce(.empty, hook(.sessionStart, at: start, process: oldProcess))
        state = Reducer.reduce(
            state, hook(.userPromptSubmit, at: start.addingTimeInterval(1), process: oldProcess))
        let checkAt = start.addingTimeInterval(31)
        let driver = LifecycleDriver(
            probe: LibprocProcessProbe(),
            snapshot: { SessionSnapshotBuilder.snapshots(from: state) },
            apply: { state = Reducer.reduce(state, $0) })

        await driver.tick(now: checkAt)
        let record = try XCTUnwrap(state.sessions[key.storageKey])
        XCTAssertEqual(record.evidence.liveness.assessment, .staleSuspected(reason: .processMissing, since: checkAt))
        for session in [SessionProjector.project(record, now: checkAt), SessionProjector.projectLegacy(record, now: checkAt)] {
            XCTAssertFalse(SessionSort.shouldPresent(session, now: checkAt))
        }
    }

    private let process = ProcessIdentity(pid: 42, startTimeMicros: 7)

    private func started() -> MonitorState {
        Reducer.reduce(
            Reducer.reduce(.empty, hook(.sessionStart, at: start, process: process)),
            hook(.userPromptSubmit, at: start.addingTimeInterval(1), process: process))
    }

    private func lossEvent(for state: MonitorState, at date: Date) throws -> SessionEvent {
        var coordinator = LifecycleCoordinator()
        let events = coordinator.handle(
            .confirmedProcessExit(key: key), sessions: SessionSnapshotBuilder.snapshots(from: state), now: date)
        return try XCTUnwrap(events.first)
    }

    private func assertVisible(
        _ state: MonitorState, at date: Date, _ visible: Bool,
        file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let record = try XCTUnwrap(state.sessions[key.storageKey], file: file, line: line)
        for session in [SessionProjector.project(record, now: date), SessionProjector.projectLegacy(record, now: date)] {
            XCTAssertEqual(SessionSort.shouldPresent(session, now: date), visible, file: file, line: line)
        }
    }

    func testFreshContradictoryHookKeepsSessionVisibleThenLossCanBeConfirmed() throws {
        var state = started()
        let checkAt = start.addingTimeInterval(5)
        state = Reducer.reduce(state, try lossEvent(for: state, at: checkAt))
        try assertVisible(state, at: checkAt, true)
        XCTAssertEqual(state.sessions[key.storageKey]?.evidence.liveness.assessment, .live)
        XCTAssertEqual(state.sessions[key.storageKey]?.evidence.liveness.processUnconfirmedSince, checkAt)

        let later = start.addingTimeInterval(35)
        state = Reducer.reduce(state, try lossEvent(for: state, at: later))
        try assertVisible(state, at: later, false)
    }

    func testDelayedLossDoesNotHideReboundGeneration() throws {
        var state = started()
        let checkAt = start.addingTimeInterval(31)
        let loss = try lossEvent(for: state, at: checkAt)
        let rebound = ProcessIdentity(pid: process.pid, startTimeMicros: process.startTimeMicros + 1)
        let rebindAt = checkAt.addingTimeInterval(1)
        state = Reducer.reduce(state, hook(.userPromptSubmit, at: rebindAt, process: rebound))
        let applied = Reducer.reduce(state, loss)
        XCTAssertEqual(applied, state)
        try assertVisible(applied, at: rebindAt, true)
    }

    func testLocalFileCannotReviveConfirmedLossButNewHookCan() throws {
        var state = started()
        let checkAt = start.addingTimeInterval(31)
        state = Reducer.reduce(state, try lossEvent(for: state, at: checkAt))
        try assertVisible(state, at: checkAt, false)
        let localAt = checkAt.addingTimeInterval(1)
        let local = SessionEvent(
            eventID: UUID().uuidString, schemaVersion: 1, source: .localStore,
            observedAt: localAt, receivedAt: localAt,
            observation: SessionObservation(key: key), kind: .localTurnIdle)
        state = Reducer.reduce(state, local)
        try assertVisible(state, at: localAt, false)

        let restartAt = localAt.addingTimeInterval(1)
        let replacement = ProcessIdentity(pid: 43, startTimeMicros: 8)
        state = Reducer.reduce(state, hook(.userPromptSubmit, at: restartAt, process: replacement))
        try assertVisible(state, at: restartAt, true)
        XCTAssertFalse(try XCTUnwrap(state.sessions[key.storageKey]).hasConfirmedProcessLoss)
    }

    func testAmbiguousProbeKeepsOrdinaryGrace() async {
        struct AmbiguousProbe: ProcessProbing {
            func isAlive(_ identity: ProcessIdentity) -> Bool { false }
        }
        var state = started()
        let driver = LifecycleDriver(
            probe: AmbiguousProbe(),
            snapshot: { SessionSnapshotBuilder.snapshots(from: state) },
            apply: { state = Reducer.reduce(state, $0) })
        let checkAt = start.addingTimeInterval(31)
        await driver.tick(now: checkAt)
        XCTAssertEqual(state.sessions[key.storageKey]?.evidence.liveness.assessment, .live)
        XCTAssertEqual(state.sessions[key.storageKey]?.evidence.liveness.processUnconfirmedSince, checkAt)
    }

    func testExplicitSessionEndHidesImmediately() throws {
        let endedAt = start.addingTimeInterval(2)
        let state = Reducer.reduce(started(), hook(.sessionEnd, at: endedAt, process: process))
        try assertVisible(state, at: endedAt, false)
    }

    func testExplicitEndOutranksNewerLocalFileReaffirmation() throws {
        let endedAt = start.addingTimeInterval(40)
        let localAt = endedAt.addingTimeInterval(1)
        let local = SessionEvent(
            eventID: UUID().uuidString, schemaVersion: 1, source: .localStore,
            observedAt: localAt, receivedAt: localAt,
            observation: SessionObservation(key: key), kind: .localTurnIdle)
        let state = Reducer.reduce(
            Reducer.reduce(started(), local), hook(.sessionEnd, at: endedAt, process: process))
        try assertVisible(state, at: localAt, false)
    }

    func testConfirmedLossDoesNotShortenOtherProvidersOrUnprovenBindings() async {
        struct GoneProbe: ProcessProbing {
            func isAlive(_ identity: ProcessIdentity) -> Bool { false }
            func result(for identity: ProcessIdentity) -> ProcessProbeResult { .gone }
        }
        let otherKey = SessionKey(provider: "codex", providerSessionID: "synthetic-session")
        let snapshots = [
            SessionSnapshot(key: key, assessment: .live, processIdentity: process),
            SessionSnapshot(key: otherKey, assessment: .live, processIdentity: process),
        ]
        var events: [SessionEvent] = []
        let driver = LifecycleDriver(
            probe: GoneProbe(), snapshot: { snapshots }, apply: { events.append($0) })
        await driver.tick(now: start)
        XCTAssertEqual(events.map(\.kind), [.processUnconfirmed, .processUnconfirmed])
    }

    func testLibprocDistinguishesLiveGenerationFromReusedAndInvalidIdentity() throws {
        let info = try XCTUnwrap(LibprocBSDInfo.read(getpid()))
        let actualStart = Int64(info.pbi_start_tvsec) * 1_000_000 + Int64(info.pbi_start_tvusec)
        let probe = LibprocProcessProbe()
        XCTAssertEqual(probe.result(for: ProcessIdentity(pid: getpid(), startTimeMicros: actualStart)), .alive)
        XCTAssertEqual(probe.result(for: ProcessIdentity(pid: getpid(), startTimeMicros: actualStart - 1)), .gone)
        XCTAssertEqual(probe.result(for: ProcessIdentity(pid: 0, startTimeMicros: actualStart)), .unconfirmed)
    }

}
