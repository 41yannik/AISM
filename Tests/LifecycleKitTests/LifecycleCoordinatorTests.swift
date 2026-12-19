import XCTest
import DomainCore
import Darwin
@testable import LifecycleKit

final class LifecycleCoordinatorTests: XCTestCase {

    let base = Date(timeIntervalSince1970: 100_000)
    let key = SessionKey(provider: "claude-code", providerSessionID: "s1")
    let key2 = SessionKey(provider: "claude-code", providerSessionID: "s2")

    func live(_ key: SessionKey, process: ProcessIdentity? = nil) -> SessionSnapshot {
        SessionSnapshot(key: key, assessment: .live, processIdentity: process)
    }

    /// A live session that carries a process identity, so process checks can
    /// actually track it (a session without identity is never process-checked).
    func tracked(
        _ key: SessionKey,
        process: ProcessIdentity = ProcessIdentity(pid: 42, startTimeMicros: 7)
    ) -> SessionSnapshot {
        live(key, process: process)
    }

    func kinds(_ events: [SessionEvent]) -> [String] {
        events.map { "\($0.kind)" }
    }

    func testDidWakeMarksEveryLiveSessionSuspect() {
        var coordinator = LifecycleCoordinator()
        let events = coordinator.handle(.didWake, sessions: [live(key), live(key2)], now: base)
        XCTAssertEqual(events.count, 2)
        XCTAssertTrue(events.allSatisfy { $0.kind == .wake && $0.source == .system })
        XCTAssertEqual(Set(events.map { $0.observation.key }), [key, key2])
    }

    func testDidWakeIgnoresAlreadyStaleAndEndedSessions() {
        var coordinator = LifecycleCoordinator()
        let stale = SessionSnapshot(
            key: key, assessment: .staleSuspected(reason: .recovery, since: base),
            processIdentity: nil)
        let ended = SessionSnapshot(
            key: key2, assessment: .ended(reason: .sessionEnd, at: base), processIdentity: nil)
        XCTAssertTrue(coordinator.handle(.didWake, sessions: [stale, ended], now: base).isEmpty)
    }

    func testAliveProcessCheckEmitsLivenessConfirmed() {
        var coordinator = LifecycleCoordinator()
        let events = coordinator.handle(
            .processCheckResult(key: key, alive: true), sessions: [live(key)], now: base)
        XCTAssertEqual(events.map(\.kind), [.livenessConfirmed])
        XCTAssertEqual(events.map(\.sensorID), [SensorID(kind: .process, instance: "lifecycle")])
    }

    func testMissingProcessNeedsGraceBeforeProcessMissing() {
        var coordinator = LifecycleCoordinator()
        // First miss: grace starts, and the display is told it is no longer exact.
        var events = coordinator.handle(
            .processCheckResult(key: key, alive: false), sessions: [tracked(key)], now: base)
        XCTAssertEqual(events.map(\.kind), [.processUnconfirmed])
        // Still inside the 60 s grace window: nothing.
        events = coordinator.handle(
            .processCheckResult(key: key, alive: false), sessions: [tracked(key)],
            now: base.addingTimeInterval(30))
        XCTAssertTrue(events.isEmpty)
        // Beyond the grace window: processMissing.
        events = coordinator.handle(
            .processCheckResult(key: key, alive: false), sessions: [tracked(key)],
            now: base.addingTimeInterval(61))
        XCTAssertEqual(events.map(\.kind), [.processMissing])
        XCTAssertEqual(events.first?.sensorID.kind, .process)
    }

    func testAliveResultResetsMissingClock() {
        var coordinator = LifecycleCoordinator()
        _ = coordinator.handle(
            .processCheckResult(key: key, alive: false),
            sessions: [tracked(key)], now: base)
        _ = coordinator.handle(
            .processCheckResult(key: key, alive: true),
            sessions: [tracked(key)], now: base.addingTimeInterval(30))
        let events = coordinator.handle(
            .processCheckResult(key: key, alive: false), sessions: [tracked(key)],
            now: base.addingTimeInterval(65))
        XCTAssertEqual(
            events.map(\.kind), [.processUnconfirmed],
            "alive in between must restart the grace clock")
    }

    func testProcessIdentityChangeRestartsMissingClockForSameSessionKey() {
        var coordinator = LifecycleCoordinator()
        let oldProcess = ProcessIdentity(pid: 42, startTimeMicros: 7)
        let newProcess = ProcessIdentity(pid: 42, startTimeMicros: 8)
        _ = coordinator.handle(
            .processCheckResult(key: key, alive: false),
            sessions: [tracked(key, process: oldProcess)],
            now: base
        )

        var events = coordinator.handle(
            .processCheckResult(key: key, alive: false),
            sessions: [tracked(key, process: newProcess)],
            now: base.addingTimeInterval(61)
        )
        XCTAssertEqual(
            events.map(\.kind), [.processUnconfirmed],
            "a new process identity needs its own grace period")

        events = coordinator.handle(
            .processCheckResult(key: key, alive: false),
            sessions: [tracked(key, process: newProcess)],
            now: base.addingTimeInterval(122)
        )
        XCTAssertEqual(events.map(\.kind), [.processMissing])
    }

    func testStaleProcessMissingEndsAfterEndTTL() {
        var coordinator = LifecycleCoordinator()
        let suspect = SessionSnapshot(
            key: key,
            assessment: .staleSuspected(reason: .processMissing, since: base),
            processIdentity: ProcessIdentity(pid: 42, startTimeMicros: 7))
        // Before the 5 min TTL: reconciliation tick does nothing.
        var events = coordinator.handle(
            .reconciliationTick, sessions: [suspect],
            now: base.addingTimeInterval(299.999))
        XCTAssertTrue(events.isEmpty)
        // At the TTL: endedByReconciliation.
        events = coordinator.handle(
            .reconciliationTick, sessions: [suspect],
            now: base.addingTimeInterval(300))
        XCTAssertEqual(events.map(\.kind), [.endedByReconciliation])
    }

    /// Documents the full product SLA timeline for agent process death:
    /// t=0 live + identity; first miss starts grace only.
    /// t=61 processMissing from coordinator (after processMissingToStale 60s).
    /// t=61+91 presentation hide via SessionSort (processMissingHideAfter 90s).
    /// t=61+301 endedByReconciliation (staleToEndedByReconciliation 5 min from stale-since).
    func testEndDetectionTimelineProcessDeath() {
        let policy = ProjectionPolicy()
        XCTAssertEqual(policy.processMissingToStale, 60)
        XCTAssertEqual(policy.processMissingHideAfter, 90)
        XCTAssertEqual(policy.staleToEndedByReconciliation, 5 * 60)

        var coordinator = LifecycleCoordinator()
        let process = ProcessIdentity(pid: 42, startTimeMicros: 7)
        let liveSession = tracked(key, process: process)

        // t=0: first process miss starts the grace clock; no processMissing yet.
        var events = coordinator.handle(
            .processCheckResult(key: key, alive: false),
            sessions: [liveSession],
            now: base)
        XCTAssertEqual(
            events.map(\.kind), [.processUnconfirmed],
            "grace: first miss must not emit processMissing")

        // Still inside 60 s grace.
        events = coordinator.handle(
            .processCheckResult(key: key, alive: false),
            sessions: [liveSession],
            now: base.addingTimeInterval(59))
        XCTAssertTrue(events.isEmpty)

        // t=61: past processMissingToStale → processMissing event.
        events = coordinator.handle(
            .processCheckResult(key: key, alive: false),
            sessions: [liveSession],
            now: base.addingTimeInterval(61))
        XCTAssertEqual(events.map(\.kind), [.processMissing])

        // Stale-since is the moment processMissing is established (t=61).
        let staleSince = base.addingTimeInterval(61)
        let staleEffective = EffectiveSession(
            key: key,
            cwd: "/tmp/proj",
            tty: nil,
            parentPID: process.pid,
            processTree: [process.pid],
            activity: .working,
            attention: .seen,
            confidence: .exact,
            lifecycle: .stale,
            activityChangedAt: base,
            lastObservedAt: staleSince,
            closedAt: nil,
            staleReason: .processMissing,
            staleSince: staleSince,
            hasProcessIdentity: true)

        // t=61+89: still visible (under processMissingHideAfter 90s).
        let stillVisible = SessionSort.visibleSorted(
            [staleEffective],
            now: staleSince.addingTimeInterval(89),
            policy: policy)
        XCTAssertEqual(stillVisible.count, 1)

        // t=61+91 (=152 from t=0): presentation hide.
        let hidden = SessionSort.visibleSorted(
            [staleEffective],
            now: staleSince.addingTimeInterval(91),
            policy: policy)
        XCTAssertTrue(hidden.isEmpty, "processMissing age >= 90s must hide in SessionSort")

        // State end: reconciliation after 5 min of processMissing stale (from stale-since).
        let suspect = SessionSnapshot(
            key: key,
            assessment: .staleSuspected(reason: .processMissing, since: staleSince),
            processIdentity: process)

        events = coordinator.handle(
            .reconciliationTick,
            sessions: [suspect],
            now: staleSince.addingTimeInterval(299))
        XCTAssertTrue(events.isEmpty, "before 5 min end TTL: no endedByReconciliation")

        // t=61+301: ended after 5 min of processMissing stale.
        events = coordinator.handle(
            .reconciliationTick,
            sessions: [suspect],
            now: staleSince.addingTimeInterval(301))
        XCTAssertEqual(events.map(\.kind), [.endedByReconciliation])
    }

    func testWakeSuspectIsNotEndedByEndTTL() {
        var coordinator = LifecycleCoordinator()
        let wakeSuspect = SessionSnapshot(
            key: key, assessment: .staleSuspected(reason: .wake, since: base), processIdentity: nil)
        let events = coordinator.handle(
            .reconciliationTick, sessions: [wakeSuspect],
            now: base.addingTimeInterval(10_000))
        XCTAssertTrue(events.isEmpty, "only processMissing suspects may be ended by TTL")
    }

    func testSessionsWithoutProcessIdentityAreNeverEndedByChecks() {
        var coordinator = LifecycleCoordinator()
        // No process identity: coordinator must not even track a missing clock.
        let events = coordinator.handle(
            .processCheckResult(key: key, alive: false),
            sessions: [SessionSnapshot(key: key, assessment: .live, processIdentity: nil)],
            now: base.addingTimeInterval(1000))
        XCTAssertTrue(events.isEmpty)
    }

    func testEmittedEventsHaveUniqueIDsAndSystemSource() {
        var coordinator = LifecycleCoordinator()
        let events = coordinator.handle(.didWake, sessions: [live(key), live(key2)], now: base)
        XCTAssertEqual(Set(events.map(\.eventID)).count, events.count)
        XCTAssertTrue(events.allSatisfy { $0.source == .system && $0.observedAt == base })
    }
}

final class ProcessAncestryProbeTests: XCTestCase {
    func testCurrentProcessAncestryStartsAtTheRequestedPIDAndContainsItsParent() {
        let ancestry = ProcessAncestryProbe().ancestry(ofPID: getpid())

        XCTAssertEqual(ancestry.first, getpid())
        XCTAssertTrue(ancestry.contains(getppid()))
    }

    func testInvalidPIDOrDepthProducesNoAncestry() {
        let probe = ProcessAncestryProbe()

        XCTAssertEqual(probe.ancestry(ofPID: 0), [])
        XCTAssertEqual(probe.ancestry(ofPID: getpid(), maximumDepth: 0), [])
    }

    func testRepeatedLiveProcessQueriesRemainStable() {
        let probe = ProcessAncestryProbe()
        let expectedParent = getppid()

        for _ in 0..<200 {
            let ancestry = probe.ancestry(ofPID: getpid())
            XCTAssertEqual(ancestry.first, getpid())
            XCTAssertTrue(ancestry.contains(expectedParent))
        }
    }
}

// MARK: State that can never be reconciled

extension LifecycleCoordinatorTests {

    private func snapshot(
        _ id: String, _ assessment: LivenessAssessment, process: ProcessIdentity?
    ) -> SessionSnapshot {
        SessionSnapshot(
            key: SessionKey(provider: "claude-code", providerSessionID: id),
            assessment: assessment,
            processIdentity: process)
    }

    /// Without a process identity no process check can ever run, so the normal
    /// end rules never fire and the record is never eligible for the closed
    /// retention sweep. It would sit in the state file forever.
    func testAStaleSessionWithoutProcessIdentityEventuallyEnds() {
        var coordinator = LifecycleCoordinator()
        let since = Date(timeIntervalSince1970: 1_000_000)
        let session = snapshot(
            "orphan", .staleSuspected(reason: .recovery, since: since),
            process: nil)

        let tooEarly = coordinator.handle(
            .reconciliationTick, sessions: [session],
            now: since.addingTimeInterval(4 * 3600 - 0.001))
        XCTAssertTrue(tooEarly.isEmpty, "the session must remain stale until the exact deadline")

        let later = coordinator.handle(
            .reconciliationTick, sessions: [session],
            now: since.addingTimeInterval(4 * 3600))
        XCTAssertEqual(later.count, 1)
        XCTAssertEqual(later.first?.kind, .endedByReconciliation)
    }

    func testReconciliationEndsAtCustomPolicyBoundaries() {
        var policy = ProjectionPolicy()
        policy.staleToEndedByReconciliation = 12
        policy.unverifiableStaleToEnded = 30
        let bound = snapshot(
            "bound", .staleSuspected(reason: .processMissing, since: base),
            process: ProcessIdentity(pid: 42, startTimeMicros: 7))
        let unbound = snapshot("unbound", .staleSuspected(reason: .recovery, since: base), process: nil)

        for (session, threshold) in [(bound, 12.0), (unbound, 30.0)] {
            var coordinator = LifecycleCoordinator(policy: policy)
            XCTAssertTrue(
                coordinator.handle(
                    .reconciliationTick, sessions: [session], now: base.addingTimeInterval(threshold - 0.001)
                ).isEmpty)
            let events = coordinator.handle(
                .reconciliationTick, sessions: [session], now: base.addingTimeInterval(threshold))
            XCTAssertEqual(events.map(\.kind), [.endedByReconciliation])
            XCTAssertEqual(events.first?.observation.key, session.key)
        }
    }

    /// With an identity the process check is authoritative, and a recovery
    /// suspect must keep waiting for it rather than being aged out early.
    func testARecoverySuspectWithAProcessKeepsWaiting() {
        var coordinator = LifecycleCoordinator()
        let since = Date(timeIntervalSince1970: 1_000_000)
        let session = snapshot(
            "known", .staleSuspected(reason: .recovery, since: since),
            process: ProcessIdentity(pid: 4242, startTimeMicros: 7))

        let events = coordinator.handle(
            .reconciliationTick, sessions: [session],
            now: since.addingTimeInterval(48 * 3600))

        XCTAssertTrue(events.isEmpty)
    }

    /// The short window for a genuinely missing process must not have moved.
    func testAMissingProcessStillEndsAfterTheShortWindow() {
        var coordinator = LifecycleCoordinator()
        let since = Date(timeIntervalSince1970: 1_000_000)
        let session = snapshot(
            "gone", .staleSuspected(reason: .processMissing, since: since),
            process: ProcessIdentity(pid: 99, startTimeMicros: 1))

        let events = coordinator.handle(
            .reconciliationTick, sessions: [session],
            now: since.addingTimeInterval(5 * 60 + 1))

        XCTAssertEqual(events.first?.kind, .endedByReconciliation)
    }

    func testALiveSessionWithoutProcessIdentityIsNeverEndedByThisRule() {
        var coordinator = LifecycleCoordinator()

        let events = coordinator.handle(
            .reconciliationTick,
            sessions: [snapshot("live", .live, process: nil)],
            now: Date(timeIntervalSince1970: 9_000_000))

        XCTAssertTrue(events.isEmpty)
    }
}
