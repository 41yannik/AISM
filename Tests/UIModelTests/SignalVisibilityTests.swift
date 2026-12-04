import XCTest
import DomainCore
@testable import UIModel

/// A session earns a signal only once it has carried work. The rail and the
/// menu-bar counter must apply that rule identically, or the badge would claim
/// a session the panel does not show.
final class SignalVisibilityTests: XCTestCase {
    private let at = Date(timeIntervalSince1970: 1_000)

    private func session(
        _ id: String,
        _ activity: ActivityState,
        firstPromptAt: Date?,
        lifecycle: Lifecycle = .live
    ) -> EffectiveSession {
        EffectiveSession(
            key: SessionKey(provider: "claude-code", providerSessionID: id),
            cwd: "/Users/dev/\(id)", tty: nil, parentPID: nil, processTree: [],
            activity: activity, attention: .seen, confidence: .exact, lifecycle: lifecycle,
            activityChangedAt: at, lastObservedAt: at, closedAt: nil,
            firstPromptAt: firstPromptAt)
    }

    func testAnnouncedButNeverUsedSessionIsHidden() {
        let session = session("fresh", .idle, firstPromptAt: nil)

        XCTAssertFalse(SignalVisibility.carriesSignal(session))
        XCTAssertTrue(PanelViewModel.rows([session], now: at).isEmpty)
        XCTAssertTrue(StatusItemProjection.make([session], now: at).badges.isEmpty)
    }

    func testSessionAppearsOnceItCarriesAPrompt() {
        let session = session("used", .working, firstPromptAt: at)

        XCTAssertTrue(SignalVisibility.carriesSignal(session))
        XCTAssertEqual(PanelViewModel.rows([session], now: at).count, 1)
        XCTAssertEqual(
            StatusItemProjection.make([session], now: at).badges.map(\.role), [.working])
    }

    /// Going idle after real work is not the same as never having worked.
    func testIdleAfterWorkStaysVisible() {
        let session = session("done", .idle, firstPromptAt: at.addingTimeInterval(-100))

        XCTAssertTrue(SignalVisibility.carriesSignal(session))
        XCTAssertEqual(PanelViewModel.rows([session], now: at).count, 1)
    }

    /// State written before `firstPromptAt` existed decodes it as nil. Such a
    /// session must not vanish on upgrade just because the field is missing.
    func testRecoveredSessionWithoutTheFieldStaysVisible() {
        let session = session("legacy", .working, firstPromptAt: nil)

        XCTAssertTrue(SignalVisibility.carriesSignal(session))
        XCTAssertEqual(PanelViewModel.rows([session], now: at).count, 1)
    }

    /// The counter and the rail must never disagree about what is open.
    func testRailAndCounterAgreeOnTheSameSet() {
        let sessions = [
            session("a", .idle, firstPromptAt: nil),
            session("b", .working, firstPromptAt: at),
            session("c", .needsInput(.permission), firstPromptAt: at),
        ]

        let rows = PanelViewModel.rows(sessions, now: at)
        let counted = StatusItemProjection.make(sessions, now: at).badges
            .filter { !$0.isOverflow }
            .reduce(0) { $0 + $1.count }

        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(counted, 2)
    }
}

/// The health state only earns its keep if it is visible in the case it exists
/// for: a populated rail whose hook chain is dead.
final class DeadTrackingVisibilityTests: XCTestCase {

    func testOnlyDeadCausesInterruptAPopulatedRail() {
        XCTAssertTrue(EmptyStateKind.hostDegraded.indicatesDeadTracking)
        XCTAssertTrue(EmptyStateKind.hooksDisabledGlobally.indicatesDeadTracking)
        XCTAssertTrue(EmptyStateKind.integrationPointsElsewhere.indicatesDeadTracking)
        XCTAssertTrue(EmptyStateKind.integrationBrokenTarget.indicatesDeadTracking)
        XCTAssertFalse(EmptyStateKind.hooksMissing.indicatesDeadTracking)
        XCTAssertFalse(EmptyStateKind.stateRecovered.indicatesDeadTracking)
        XCTAssertFalse(EmptyStateKind.noSessions.indicatesDeadTracking)
    }

    /// Every dead cause the projection can emit with rows present must also be
    /// one the banner shows, otherwise the fix is invisible again.
    func testEveryDeadCauseEmittedWithRowsIsAlsoBannerWorthy() {
        let cases: [(HookHealth, IntegrationHealth, PersistenceHealthLevel)] = [
            (.complete, .ok, .unavailable),
            (.disabledGlobally, .ok, .healthy),
            (.complete, .pointsElsewhere, .healthy),
            (.complete, .brokenTarget, .healthy),
        ]
        for (hooks, integration, persistence) in cases {
            let kind = EmptyStateProjection.emptyState(
                visibleSessionCount: 3, hooks: hooks,
                integration: integration, persistence: persistence)
            let unwrapped = try? XCTUnwrap(kind)
            XCTAssertEqual(
                unwrapped?.indicatesDeadTracking, true,
                "\(hooks)/\(integration)/\(persistence) emitted \(String(describing: kind))")
        }
    }

    func testStatusItemCarriesTheVerdictAndSaysSoOutLoud() {
        let base = StatusItemProjection.make([], now: Date(timeIntervalSince1970: 1_000))

        XCTAssertFalse(base.trackingIsDead)
        let dead = base.markingTrackingDead(true)
        XCTAssertTrue(dead.trackingIsDead)
        XCTAssertTrue(dead.accessibleLabel.contains("Tracking gestört"))
        XCTAssertEqual(dead.badges, base.badges)
        XCTAssertFalse(dead.markingTrackingDead(false).trackingIsDead)
    }
}
