import XCTest
@testable import DomainCore

/// Presentation rest/hide clocks for finished sessions and the expiry-stale
/// backstop. Clocks never mutate store lifecycle.
final class SessionRestClockTests: XCTestCase {

    private let t0 = Date(timeIntervalSince1970: 5_000_000)
    private let policy = ProjectionPolicy()

    private func finished(
        id: String = "fin",
        age: TimeInterval,
        lifecycle: Lifecycle = .live,
        attention: AttentionState = .seen
    ) -> EffectiveSession {
        EffectiveSession(
            key: SessionKey(provider: "claude-code", providerSessionID: id),
            cwd: "/tmp/\(id)", tty: nil, parentPID: nil, processTree: [],
            activity: .turnFinished, attention: attention, confidence: .exact,
            lifecycle: lifecycle,
            activityChangedAt: t0.addingTimeInterval(-age),
            lastObservedAt: t0.addingTimeInterval(-age),
            closedAt: nil,
            firstPromptAt: t0.addingTimeInterval(-age - 60))
    }

    private func session(
        id: String,
        activity: ActivityState,
        age: TimeInterval,
        lifecycle: Lifecycle = .live,
        staleReason: StaleReason? = nil,
        staleSince: Date? = nil,
        hasProcessIdentity: Bool = false,
        fusionReason: FusionReason? = nil,
        lastObservedAge: TimeInterval? = nil
    ) -> EffectiveSession {
        let changed = t0.addingTimeInterval(-age)
        let observed = t0.addingTimeInterval(-(lastObservedAge ?? age))
        let activity = activity
        let confidence: Confidence =
            lifecycle == .stale && fusionReason == .expired
            ? .unknown : .exact
        let fusion = FusionDecision(
            activity: fusionReason == .expired ? .unknown : activity,
            lifecycle: lifecycle,
            confidence: confidence,
            score: confidence == .exact ? 1 : 0,
            supportingSensors: [],
            conflicts: [],
            reason: fusionReason ?? (confidence == .exact ? .authoritative : .noEvidence),
            observedAt: observed,
            activitySince: changed,
            age: age)
        return EffectiveSession(
            key: SessionKey(provider: "claude-code", providerSessionID: id),
            cwd: "/tmp/\(id)", tty: nil, parentPID: nil, processTree: [],
            activity: fusionReason == .expired ? .unknown : activity,
            attention: .seen,
            confidence: confidence,
            lifecycle: lifecycle,
            activityChangedAt: changed,
            lastObservedAt: observed,
            closedAt: nil,
            firstPromptAt: changed.addingTimeInterval(-60),
            fusionDecision: fusion,
            staleReason: staleReason,
            staleSince: staleSince,
            hasProcessIdentity: hasProcessIdentity)
    }

    // MARK: isResting boundaries

    func testIsRestingFalseBelowThreshold() {
        let s = finished(age: 599)
        XCTAssertFalse(SessionSort.isResting(s, now: t0, policy: policy))
        XCTAssertEqual(SessionSort.rank(s, now: t0, policy: policy), 1)
    }

    func testIsRestingTrueAtAndAboveThreshold() {
        let at = finished(age: 600)
        let above = finished(age: 601)
        XCTAssertTrue(SessionSort.isResting(at, now: t0, policy: policy))
        XCTAssertTrue(SessionSort.isResting(above, now: t0, policy: policy))
        XCTAssertEqual(SessionSort.rank(at, now: t0, policy: policy), 4)
        XCTAssertEqual(SessionSort.rank(above, now: t0, policy: policy), 4)
    }

    // MARK: isInactive boundaries

    func testIsInactiveFalseBelowThreshold() {
        let s = finished(age: 899)
        XCTAssertFalse(SessionSort.isInactive(s, now: t0, policy: policy))
    }

    func testIsInactiveTrueAtAndAboveThreshold() {
        let at = finished(age: 900)
        let above = finished(age: 901)
        XCTAssertTrue(SessionSort.isInactive(at, now: t0, policy: policy))
        XCTAssertTrue(SessionSort.isInactive(above, now: t0, policy: policy))
    }

    /// The two clocks are a ramp, not alternatives: everything inactive is also
    /// resting, and the 10-15 min window is resting only.
    func testInactiveImpliesRestingAndKeepsRestRank() {
        let restingOnly = finished(age: 12 * 60)
        XCTAssertTrue(SessionSort.isResting(restingOnly, now: t0, policy: policy))
        XCTAssertFalse(SessionSort.isInactive(restingOnly, now: t0, policy: policy))

        let inactive = finished(age: 20 * 60)
        XCTAssertTrue(SessionSort.isResting(inactive, now: t0, policy: policy))
        XCTAssertTrue(SessionSort.isInactive(inactive, now: t0, policy: policy))
        XCTAssertEqual(SessionSort.rank(inactive, now: t0, policy: policy), 4)
    }

    /// Attention does not prove liveness. An unread finished session therefore
    /// follows the same inactive clock as a read one.
    func testUnseenFinishedBecomesInactive() {
        let s = finished(age: policy.finishedInactiveAfter, attention: .unseen)
        XCTAssertTrue(SessionSort.isInactive(s, now: t0, policy: policy))
    }

    func testActionableAndWorkingNeverBecomeInactiveEvenAfter24h() {
        let age: TimeInterval = 24 * 60 * 60
        let activities: [ActivityState] = [
            .needsInput(.permission), .needsInput(.question), .needsInput(.elicitation),
            .needsInput(.sessionLimit), .needsInput(.interrupted), .error, .working,
        ]
        for activity in activities {
            let s = session(id: "\(activity)", activity: activity, age: age)
            XCTAssertFalse(SessionSort.isInactive(s, now: t0, policy: policy), "\(activity)")
        }
        // A stale finished session is "unklar", not "inaktiv".
        let staleFinished = finished(age: age, lifecycle: .stale)
        XCTAssertFalse(SessionSort.isInactive(staleFinished, now: t0, policy: policy))
    }

    // MARK: finished-session retirement

    func testFinishedSessionHidesAtThreshold() {
        let below = finished(age: policy.finishedHideAfter - 1)
        let at = finished(age: policy.finishedHideAfter)
        let above = finished(age: policy.finishedHideAfter + 1)

        XCTAssertTrue(SessionSort.shouldPresent(below, now: t0, policy: policy))
        XCTAssertFalse(SessionSort.shouldPresent(at, now: t0, policy: policy))
        XCTAssertFalse(SessionSort.shouldPresent(above, now: t0, policy: policy))
        XCTAssertTrue(SessionSort.isInactive(below, now: t0, policy: policy))
    }

    // MARK: never hide needsInput / error / working

    func testActionableAndWorkingNeverRestOrHideEvenAfter24h() {
        let age: TimeInterval = 24 * 60 * 60
        let variants: [(ActivityState, Int)] = [
            (.needsInput(.permission), 0),
            (.needsInput(.question), 0),
            (.needsInput(.elicitation), 0),
            (.needsInput(.sessionLimit), 0),
            (.needsInput(.interrupted), 0),
            (.error, 0),
            (.working, 2),
        ]
        for (activity, expectedRank) in variants {
            let s = session(id: "\(activity)", activity: activity, age: age)
            XCTAssertFalse(SessionSort.isResting(s, now: t0, policy: policy), "\(activity)")
            XCTAssertTrue(SessionSort.shouldPresent(s, now: t0, policy: policy), "\(activity)")
            XCTAssertEqual(
                SessionSort.rank(s, now: t0, policy: policy), expectedRank, "\(activity)")
        }
    }

    // MARK: expiry-stale backstop

    func testExpiryStaleShownAt29MinHiddenAt31Min() {
        let shown = session(
            id: "exp-shown",
            activity: .working,
            age: 29 * 60,
            lifecycle: .stale,
            staleReason: nil,
            hasProcessIdentity: true,
            fusionReason: .expired,
            lastObservedAge: 29 * 60)
        let hidden = session(
            id: "exp-hidden",
            activity: .working,
            age: 31 * 60,
            lifecycle: .stale,
            staleReason: nil,
            hasProcessIdentity: true,
            fusionReason: .expired,
            lastObservedAge: 31 * 60)
        XCTAssertTrue(SessionSort.shouldPresent(shown, now: t0, policy: policy))
        XCTAssertFalse(SessionSort.shouldPresent(hidden, now: t0, policy: policy))
        // Exact threshold also hides.
        let at = session(
            id: "exp-boundary",
            activity: .working,
            age: 30 * 60,
            lifecycle: .stale,
            staleReason: nil,
            hasProcessIdentity: true,
            fusionReason: .expired,
            lastObservedAge: 30 * 60)
        XCTAssertFalse(SessionSort.shouldPresent(at, now: t0, policy: policy))
    }

    // MARK: Reducer round trip

    func testReducerRoundTripAgesAndReturnsOnNewEvidence() {
        let key = SessionKey(provider: "claude-code", providerSessionID: "roundtrip")
        func event(_ kind: EventKind, at offset: TimeInterval) -> SessionEvent {
            SessionEvent(
                eventID: UUID().uuidString, schemaVersion: 1, source: .localStore,
                observedAt: t0.addingTimeInterval(offset),
                receivedAt: t0.addingTimeInterval(offset),
                observation: SessionObservation(key: key, cwd: "/repo"), kind: kind)
        }

        // Reaffirm every 60 s so the local slot stays exact; activityChangedAt
        // stays at the finish instant (reaffirmation does not move it), so at
        // +61 min the row is past the presentation-retirement clock.
        var state = MonitorState.empty
        state = Reducer.reduce(state, event(.localSessionObserved, at: 0))
        state = Reducer.reduce(state, event(.localTurnIdle, at: 0))
        var t: TimeInterval = 60
        while t < 61 * 60 {
            state = Reducer.reduce(state, event(.localTurnIdle, at: t))
            t += 60
        }

        let hideAt = t0.addingTimeInterval(61 * 60)
        let record = try! XCTUnwrap(state.sessions[key.storageKey])
        let aged = SessionProjector.project(record, now: hideAt)
        XCTAssertEqual(aged.activity, .turnFinished)
        XCTAssertFalse(SessionSort.shouldPresent(aged, now: hideAt, policy: policy))
        XCTAssertTrue(SessionSort.isInactive(aged, now: hideAt, policy: policy))

        // New active work at the same clock reopens the row in one projection.
        state = Reducer.reduce(state, event(.localTurnActive, at: 61 * 60))
        let working = SessionProjector.project(
            try! XCTUnwrap(state.sessions[key.storageKey]), now: hideAt)
        XCTAssertEqual(working.activity, .working)
        XCTAssertTrue(SessionSort.shouldPresent(working, now: hideAt, policy: policy))

        // Permission wait also returns instantly.
        var state2 = MonitorState.empty
        state2 = Reducer.reduce(state2, event(.localSessionObserved, at: 0))
        state2 = Reducer.reduce(state2, event(.localTurnIdle, at: 0))
        t = 60
        while t < 61 * 60 {
            state2 = Reducer.reduce(state2, event(.localTurnIdle, at: t))
            t += 60
        }
        XCTAssertTrue(
            SessionSort.isInactive(
                SessionProjector.project(
                    try! XCTUnwrap(state2.sessions[key.storageKey]), now: hideAt),
                now: hideAt, policy: policy))
        state2 = Reducer.reduce(state2, event(.localTurnAwaitingPermission, at: 61 * 60))
        let needs = SessionProjector.project(
            try! XCTUnwrap(state2.sessions[key.storageKey]), now: hideAt)
        XCTAssertEqual(needs.activity, .needsInput(.permission))
        XCTAssertTrue(SessionSort.shouldPresent(needs, now: hideAt, policy: policy))
    }

    /// The inactive clock must survive the local scanner's 60 s idle heartbeat
    /// and must lose to the first real turn: an aged label that outlives the
    /// work it describes is worse than no label.
    func testReducerRoundTripInactiveAndInstantReturnOnNewEvidence() {
        let key = SessionKey(provider: "claude-code", providerSessionID: "inactive-roundtrip")
        func event(_ kind: EventKind, at offset: TimeInterval) -> SessionEvent {
            SessionEvent(
                eventID: UUID().uuidString, schemaVersion: 1, source: .localStore,
                observedAt: t0.addingTimeInterval(offset),
                receivedAt: t0.addingTimeInterval(offset),
                observation: SessionObservation(key: key, cwd: "/repo"), kind: kind)
        }
        func reduced(through end: TimeInterval) -> MonitorState {
            var state = MonitorState.empty
            state = Reducer.reduce(state, event(.localSessionObserved, at: 0))
            state = Reducer.reduce(state, event(.localTurnIdle, at: 0))
            var t: TimeInterval = 60
            while t < end {
                state = Reducer.reduce(state, event(.localTurnIdle, at: t))
                t += 60
            }
            return state
        }

        let sixteenMinutes: TimeInterval = 16 * 60
        let observedAt = t0.addingTimeInterval(sixteenMinutes)
        var state = reduced(through: sixteenMinutes)

        // Reaffirmation keeps observedAt fresh but must not move the finish
        // instant, or the row would never age at all.
        let cold = SessionProjector.project(
            try! XCTUnwrap(state.sessions[key.storageKey]), now: observedAt)
        XCTAssertEqual(cold.activity, .turnFinished)
        XCTAssertEqual(cold.activityChangedAt, t0)
        XCTAssertTrue(SessionSort.isInactive(cold, now: observedAt, policy: policy))
        XCTAssertTrue(SessionSort.shouldPresent(cold, now: observedAt, policy: policy))

        // Real work at the same clock reverts the row in one projection.
        state = Reducer.reduce(state, event(.localTurnActive, at: sixteenMinutes))
        let working = SessionProjector.project(
            try! XCTUnwrap(state.sessions[key.storageKey]), now: observedAt)
        XCTAssertEqual(working.activity, .working)
        XCTAssertFalse(SessionSort.isInactive(working, now: observedAt, policy: policy))
        XCTAssertEqual(SessionSort.rank(working, now: observedAt, policy: policy), 2)

        // A permission wait returns just as fast, and outranks everything.
        var awaiting = reduced(through: sixteenMinutes)
        awaiting = Reducer.reduce(awaiting, event(.localTurnAwaitingPermission, at: sixteenMinutes))
        let needs = SessionProjector.project(
            try! XCTUnwrap(awaiting.sessions[key.storageKey]), now: observedAt)
        XCTAssertEqual(needs.activity, .needsInput(.permission))
        XCTAssertFalse(SessionSort.isInactive(needs, now: observedAt, policy: policy))
        XCTAssertEqual(SessionSort.rank(needs, now: observedAt, policy: policy), 0)
    }

    /// Reaffirmation keeps evidence exact but cannot reset the finish clock.
    func testReaffirmedFinishedSessionRetiresOnSchedule() {
        let s = finished(age: 61 * 60)
        XCTAssertFalse(SessionSort.shouldPresent(s, now: t0, policy: policy))
        XCTAssertTrue(SessionSort.isInactive(s, now: t0, policy: policy))
        XCTAssertTrue(
            SessionSort.isResting(
                finished(age: 25 * 60), now: t0, policy: policy))
    }
}
