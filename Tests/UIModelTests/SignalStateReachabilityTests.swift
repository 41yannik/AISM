import XCTest
import DomainCore
@testable import UIModel

final class SignalStateReachabilityTests: XCTestCase {
    private let at = Date(timeIntervalSince1970: 1_000)

    private func session(
        _ activity: ActivityState,
        firstPromptAt: Date?,
        lifecycle: Lifecycle = .live,
        changedAt: Date? = nil,
        backgroundAt: Date? = nil
    ) -> EffectiveSession {
        EffectiveSession(
            key: SessionKey(provider: "claude-code", providerSessionID: "s"),
            cwd: "/Users/dev/s", tty: nil, parentPID: nil, processTree: [],
            activity: activity, attention: .seen, confidence: .exact,
            lifecycle: lifecycle,
            activityChangedAt: changedAt ?? at, lastObservedAt: at, closedAt: nil,
            firstPromptAt: firstPromptAt,
            backgroundActivityAt: backgroundAt)
    }

    func testNeverUsedIdleIsHiddenAndDoesNotNeedALegendLine() {
        let hidden = session(.idle, firstPromptAt: nil)
        XCTAssertFalse(SignalVisibility.carriesSignal(hidden))
        XCTAssertTrue(PanelViewModel.rows([hidden], now: at).isEmpty)
    }

    func testReducerIdlePromptShapeIsFinishedNotBereit() {
        let finished = session(.turnFinished, firstPromptAt: at)
        XCTAssertEqual(PanelViewModel.signalState(for: finished, now: at), .finished)
    }

    func testIdleIsNotABoardLegendState() {
        XCTAssertFalse(SessionBoardLabels.legendOrder.contains(.idle))
        let legend = SessionBoardProjection.legend(from: [
            SessionRowModel(
                id: "1", signalState: .finished, name: "s",
                activityLabel: "fertig", durationText: "1m",
                confidenceText: "exakt", accessibilityLabel: "s")
        ])
        XCTAssertNil(legend.first { $0.state == .idle })
    }

    func testPromptedIdleProjectsAsFinished() {
        let prompted = session(.idle, firstPromptAt: at)
        XCTAssertTrue(SignalVisibility.carriesSignal(prompted))
        XCTAssertEqual(PanelViewModel.signalState(for: prompted, now: at), .finished)
        XCTAssertEqual(PanelViewModel.rows([prompted], now: at)[0].signalState, .finished)
    }

    func testPromptedIdleRowSaysFertigNotBereit() {
        let row = PanelViewModel.rows([session(.idle, firstPromptAt: at)], now: at)[0]
        XCTAssertEqual(row.activityLabel, "fertig")
    }

    func testPromptedIdleAgesRanksAndHidesLikeAFinishedTurn() {
        let policy = ProjectionPolicy()
        let prompted = session(.idle, firstPromptAt: at)
        let finished = session(.turnFinished, firstPromptAt: at)
        XCTAssertEqual(SessionSort.rank(prompted, now: at), SessionSort.rank(finished, now: at))

        let inactiveAt = at.addingTimeInterval(policy.finishedInactiveAfter)
        XCTAssertEqual(PanelViewModel.signalState(for: prompted, now: inactiveAt), .inactive)

        let hiddenAt = at.addingTimeInterval(policy.finishedHideAfter)
        XCTAssertFalse(SessionSort.shouldPresent(prompted, now: hiddenAt))

        let neverUsed = session(.idle, firstPromptAt: nil)
        XCTAssertFalse(SessionSort.isInactive(neverUsed, now: inactiveAt))
        XCTAssertTrue(SessionSort.shouldPresent(neverUsed, now: hiddenAt))
    }

    func testEveryNonIdleLegendStateHasAVisibleRow() {
        let cases: [(SessionSignalState, EffectiveSession)] = [
            (.working, session(.working, firstPromptAt: at)),
            (.needsInput, session(.needsInput(.permission), firstPromptAt: at)),
            (.finished, session(.turnFinished, firstPromptAt: at)),
            (.error, session(.error, firstPromptAt: at)),
            (.uncertain, session(.working, firstPromptAt: at, lifecycle: .stale)),
            (
                .inactive,
                session(
                    .turnFinished, firstPromptAt: at,
                    changedAt: at.addingTimeInterval(-20 * 60))
            ),
            (
                .backgroundActive,
                session(
                    .turnFinished, firstPromptAt: at,
                    backgroundAt: at)
            ),
        ]
        for (state, value) in cases {
            XCTAssertTrue(SignalVisibility.carriesSignal(value), "\(state)")
            XCTAssertEqual(PanelViewModel.signalState(for: value, now: at), state)
            XCTAssertTrue(SessionBoardLabels.legendOrder.contains(state), "\(state)")
        }
    }
}
