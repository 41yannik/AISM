import XCTest
@testable import DomainCore

/// Attention is acknowledgement, not liveness. Seen and unseen completed
/// turns therefore share the same bounded presentation clocks.
final class UnseenFinishedSessionTests: XCTestCase {

    private let base = Date(timeIntervalSince1970: 5_000_000)

    private func session(
        activity: ActivityState = .turnFinished,
        attention: AttentionState,
        lifecycle: Lifecycle = .live
    ) -> EffectiveSession {
        EffectiveSession(
            key: SessionKey(provider: "claude-code", providerSessionID: "s1"),
            cwd: "/repo", workspaceRoot: "/repo", tty: nil,
            parentPID: 42, processTree: [42],
            activity: activity, attention: attention, confidence: .exact,
            lifecycle: lifecycle, activityChangedAt: base,
            lastObservedAt: base, closedAt: nil)
    }

    func testFinishedSessionsRetireHoweverAttentionWasRecorded() {
        let policy = ProjectionPolicy()
        for attention in [AttentionState.unseen, .seen] {
            let ages: [TimeInterval] = [
                policy.finishedHideAfter,
                4 * 60 * 60,
                7 * 24 * 60 * 60,
            ]
            for age in ages {
                let now = base.addingTimeInterval(age)
                XCTAssertFalse(
                    SessionSort.shouldPresent(session(attention: attention), now: now),
                    "\(attention) at \(age)s must leave the rail")
            }
        }
    }

    func testUnseenAnswerRestsOnSchedule() {
        let policy = ProjectionPolicy()
        let past = base.addingTimeInterval(policy.finishedRestAfter + 1)
        XCTAssertTrue(SessionSort.isResting(session(attention: .unseen), now: past))
        XCTAssertEqual(SessionSort.rank(session(attention: .unseen), now: past), 4)
    }

    func testUnseenAnswerBecomesInactiveBeforeRetirement() {
        let policy = ProjectionPolicy()
        for age: TimeInterval in [
            policy.finishedInactiveAfter,
            policy.finishedHideAfter - 1,
        ] {
            let now = base.addingTimeInterval(age)
            XCTAssertTrue(
                SessionSort.isInactive(session(attention: .unseen), now: now),
                "unseen at \(age)s")
            XCTAssertTrue(SessionSort.shouldPresent(session(attention: .unseen), now: now))
        }
    }

    /// The counterpart: once it is seen, the clocks apply as designed.
    func testSeenAnswerRestsAndGoesInactiveOnSchedule() {
        let policy = ProjectionPolicy()
        let resting = base.addingTimeInterval(policy.finishedRestAfter + 1)
        let inactive = base.addingTimeInterval(policy.finishedInactiveAfter + 1)
        XCTAssertTrue(SessionSort.isResting(session(attention: .seen), now: resting))
        XCTAssertFalse(SessionSort.isInactive(session(attention: .seen), now: resting))
        XCTAssertTrue(SessionSort.isInactive(session(attention: .seen), now: inactive))
        XCTAssertTrue(SessionSort.shouldPresent(session(attention: .seen), now: inactive))
    }

    /// Acknowledgement does not reset or otherwise alter the finish clock.
    func testMarkingSeenDoesNotChangeAgeProjection() {
        let policy = ProjectionPolicy()
        let late = base.addingTimeInterval(policy.finishedInactiveAfter + 1)
        XCTAssertTrue(SessionSort.isResting(session(attention: .unseen), now: late))
        XCTAssertTrue(SessionSort.isInactive(session(attention: .unseen), now: late))
        XCTAssertTrue(SessionSort.isResting(session(attention: .seen), now: late))
        XCTAssertTrue(SessionSort.isInactive(session(attention: .seen), now: late))
    }
}
