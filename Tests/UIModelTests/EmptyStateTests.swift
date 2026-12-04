import XCTest
@testable import UIModel

final class EmptyStateTests: XCTestCase {

    func kind(
        _ sessions: Int = 0,
        hooks: HookHealth = .complete,
        integration: IntegrationHealth = .ok,
        persistence: PersistenceHealthLevel = .healthy,
        recovery: Bool = false
    ) -> EmptyStateKind? {
        EmptyStateProjection.emptyState(
            visibleSessionCount: sessions, hooks: hooks,
            integration: integration, persistence: persistence, recovery: recovery)
    }

    /// An empty list now means the list is genuinely empty: finished sessions
    /// stay on the rail as "inaktiv" instead of being hidden behind an
    /// "everything is done" card.
    func testAnEmptyListIsReportedAsNoSessions() {
        XCTAssertEqual(kind(0), .noSessions)
        XCTAssertNil(kind(2), "visible rows suppress any empty state")
    }

    /// A broken setup is worse news than an empty desk, so it still wins.
    func testBrokenSetupOutranksAnEmptyList() {
        XCTAssertEqual(kind(0, hooks: .incomplete), .hooksMissing)
        XCTAssertEqual(kind(0, persistence: .degraded), .hostDegraded)
        XCTAssertEqual(kind(0, integration: .brokenTarget), .integrationBrokenTarget)
    }

    /// Partial / incomplete setup signals stay quiet while rows are visible so
    /// a populated list is not interrupted by onboarding noise. Dead tracking
    /// is covered by `testDeadTrackingSurfacesDespiteVisibleSessions`.
    func testVisibleSessionsSuppressOnlyPartialSignals() {
        XCTAssertNil(kind(1))
        XCTAssertNil(kind(3, hooks: .incomplete))
        XCTAssertNil(kind(1, hooks: .unreadable))
        XCTAssertNil(kind(1, integration: .notInstalled))
    }

    /// Dead-tracking causes must surface even with rows present. Transcript
    /// tailing can fill the list while the hook chain is dead; the old claim
    /// that "problems surface via the health snapshot" was insufficient
    /// because that snapshot only appears in the Diagnostics window.
    func testDeadTrackingSurfacesDespiteVisibleSessions() {
        XCTAssertEqual(kind(1, integration: .pointsElsewhere), .integrationPointsElsewhere)
        XCTAssertEqual(kind(1, integration: .brokenTarget), .integrationBrokenTarget)
        XCTAssertEqual(kind(2, persistence: .unavailable), .hostDegraded)
        XCTAssertEqual(kind(1, hooks: .disabledGlobally), .hooksDisabledGlobally)
        XCTAssertEqual(
            kind(1, hooks: .disabledGlobally, persistence: .degraded),
            .hostDegraded)
    }

    func testHealthyEmptyEnvironmentIsNoSessions() {
        XCTAssertEqual(kind(), .noSessions)
    }

    func testRecoveredStateIsVisibleWithoutPretendingTrackingIsBroken() {
        XCTAssertEqual(kind(recovery: true), .stateRecovered)
        XCTAssertEqual(kind(2, recovery: true), .stateRecovered)
        XCTAssertFalse(EmptyStateKind.stateRecovered.indicatesDeadTracking)
        XCTAssertNil(EmptyStateKind.stateRecovered.actionTitle, "no diagnose tool in the panel")
    }

    /// Product decision 2026-10-01: the app repairs integration faults itself
    /// before every health read; the panel never offers a repair button.
    func testIntegrationFaultsOfferNoPanelAction() {
        XCTAssertNil(EmptyStateKind.integrationPointsElsewhere.actionTitle)
        XCTAssertNil(EmptyStateKind.integrationBrokenTarget.actionTitle)
        XCTAssertFalse(EmptyStateKind.all.contains { $0.actionTitle == "Reparieren" })
        // The notice itself stays: a dead tracker must not look healthy.
        XCTAssertTrue(EmptyStateKind.integrationBrokenTarget.indicatesDeadTracking)
    }

    func testCurrentFailuresOutrankAnEarlierRecovery() {
        XCTAssertEqual(kind(persistence: .degraded, recovery: true), .hostDegraded)
        XCTAssertEqual(kind(hooks: .disabledGlobally, recovery: true), .hooksDisabledGlobally)
        XCTAssertEqual(
            kind(integration: .brokenTarget, recovery: true), .integrationBrokenTarget)
    }

    func testHostDegradedBeatsEverything() {
        XCTAssertEqual(kind(persistence: .degraded), .hostDegraded)
        XCTAssertEqual(kind(persistence: .unavailable), .hostDegraded)
        XCTAssertEqual(
            kind(
                hooks: .disabledGlobally, integration: .pointsElsewhere,
                persistence: .unavailable), .hostDegraded)
    }

    func testDisabledGloballyBeatsIntegrationAndMissing() {
        XCTAssertEqual(kind(hooks: .disabledGlobally), .hooksDisabledGlobally)
        XCTAssertEqual(
            kind(hooks: .disabledGlobally, integration: .pointsElsewhere),
            .hooksDisabledGlobally)
    }

    func testIntegrationBrokenBeatsHooksMissing() {
        XCTAssertEqual(kind(integration: .pointsElsewhere), .integrationPointsElsewhere)
        XCTAssertEqual(kind(hooks: .incomplete, integration: .pointsElsewhere), .integrationPointsElsewhere)
    }

    /// A deleted relay target is at least as severe as a stale path: hooks are
    /// installed and look complete, yet nothing arrives. With rows visible the
    /// banner still surfaces so silent hook death is not hidden behind the list.
    func testBrokenTargetIsIntegrationBrokenEvenWithCompleteHooks() {
        XCTAssertEqual(kind(integration: .brokenTarget), .integrationBrokenTarget)
        XCTAssertEqual(kind(hooks: .complete, integration: .brokenTarget), .integrationBrokenTarget)
        XCTAssertEqual(kind(1, integration: .brokenTarget), .integrationBrokenTarget)
    }

    func testIncompleteUnreadableOrNotInstalledAreHooksMissing() {
        XCTAssertEqual(kind(hooks: .incomplete), .hooksMissing)
        XCTAssertEqual(kind(hooks: .unreadable), .hooksMissing)
        XCTAssertEqual(kind(integration: .notInstalled), .hooksMissing)
        XCTAssertEqual(kind(hooks: .incomplete, integration: .notInstalled), .hooksMissing)
    }

    /// Empty-state beacons: pure empty stays ready-green; problem causes stay
    /// graphite-neutral so they never read as healthy.
    func testBeaconSignalStateMapsEmptyVsProblem() {
        XCTAssertEqual(EmptyStateKind.noSessions.beaconSignalState, .uncertain)
        XCTAssertEqual(EmptyStateKind.stateRecovered.beaconSignalState, .uncertain)
        XCTAssertEqual(EmptyStateKind.hooksMissing.beaconSignalState, .uncertain)
        XCTAssertEqual(EmptyStateKind.hooksDisabledGlobally.beaconSignalState, .uncertain)
        XCTAssertEqual(EmptyStateKind.integrationPointsElsewhere.beaconSignalState, .uncertain)
        XCTAssertEqual(EmptyStateKind.integrationBrokenTarget.beaconSignalState, .uncertain)
        XCTAssertEqual(EmptyStateKind.hostDegraded.beaconSignalState, .uncertain)
    }

    func testBrokenIntegrationExplainsImpactWithoutAssumingOnlyAStalePath() {
        XCTAssertEqual(
            EmptyStateKind.integrationPointsElsewhere.title,
            "Statusquelle veraltet")
        XCTAssertEqual(
            EmptyStateKind.integrationBrokenTarget.title,
            "Statusanbindung defekt")
        XCTAssertEqual(
            EmptyStateKind.integrationPointsElsewhere.detail,
            "Exakte Statusmeldungen fehlen.")
    }

    /// Only the healthy empty list is title-only and drawn in the rail; every
    /// state that reports something keeps the card for its detail or action.
    func testOnlyNoSessionsIsTitleOnly() {
        XCTAssertEqual(EmptyStateKind.noSessions.title, "Keine Sessions")
        for kind in EmptyStateKind.all {
            XCTAssertEqual(kind.isTitleOnly, kind == .noSessions, "\(kind)")
            if kind.isTitleOnly {
                XCTAssertFalse(kind.showsDetail, "\(kind)")
                XCTAssertNil(kind.actionTitle, "\(kind)")
            }
        }
    }
}
