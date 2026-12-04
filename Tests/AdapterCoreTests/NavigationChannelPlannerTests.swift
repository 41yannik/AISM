import XCTest
import DomainCore
@testable import AdapterCore

final class NavigationChannelPlannerTests: XCTestCase {

    private struct Channel: NavigationChannel {
        var id: NavigationChannelID
        var precision: NavigationPrecision
        var permission: NavigationPermission
        var handles = true
        var addressesWindowExactly = false

        func canHandle(_ target: NavigationTarget) -> Bool { handles }
        func start(
            _ target: NavigationTarget
        ) async -> Result<NavigationActuation, NavigationChannelFailure> {
            .success(
                NavigationActuation(
                    completed:
                        NavigationEvidence(commandAccepted: true)))
        }
    }

    private func target(family: HostFamily = .vsCodeFamily) -> NavigationTarget {
        NavigationTarget(
            fingerprint: WindowFingerprint(
                hostBundleID: "com.microsoft.VSCode",
                windowToken: WindowToken(rawValue: "w1"),
                workspaceToken: nil,
                capturedAt: Date(timeIntervalSince1970: 0)),
            hostProfileID: "vscode",
            family: family,
            workspaceRoot: "/repo/alpha",
            sessionIsLive: true)
    }

    /// A tab beats a window beats an app, and only then does cost decide.
    func testPrecisionOutranksPermissionCost() {
        let plan = NavigationChannelPlanner.plan(
            for: target(),
            channels: [
                Channel(id: .editorCLI, precision: .window, permission: .none),
                Channel(
                    id: .appleScriptTerminal, precision: .tab,
                    permission: .automation(bundleID: "com.apple.Terminal")),
            ])

        XCTAssertEqual(plan.map(\.id), [.appleScriptTerminal, .editorCLI])
    }

    /// Given equal precision, the free path must come first: never make the
    /// user grant a permission when something already works without one.
    func testEqualPrecisionPrefersTheCheaperPermission() {
        let plan = NavigationChannelPlanner.plan(
            for: target(),
            channels: [
                Channel(id: .accessibility, precision: .window, permission: .accessibility),
                Channel(id: .editorCLI, precision: .window, permission: .none),
            ])

        XCTAssertEqual(plan.map(\.id), [.editorCLI, .accessibility])
    }

    /// The imprecise channel is a FALLBACK, not a loser: it stays in the plan
    /// because the precise one may fail.
    func testLessPreciseChannelsRemainInThePlan() {
        let plan = NavigationChannelPlanner.plan(
            for: target(),
            channels: [
                Channel(id: .accessibility, precision: .window, permission: .accessibility),
                Channel(
                    id: .appleScriptTerminal, precision: .tab,
                    permission: .automation(bundleID: "com.apple.Terminal")),
            ])

        XCTAssertEqual(plan.count, 2)
    }

    func testChannelsThatCannotHandleTheTargetAreDropped() {
        let plan = NavigationChannelPlanner.plan(
            for: target(),
            channels: [
                Channel(id: .editorCLI, precision: .window, permission: .none, handles: false),
                Channel(id: .accessibility, precision: .window, permission: .accessibility),
            ])

        XCTAssertEqual(plan.map(\.id), [.accessibility])
    }

    func testOrderIsStableForIdenticalRanks() {
        let channels: [any NavigationChannel] = [
            Channel(id: .editorCLI, precision: .window, permission: .none),
            Channel(id: .accessibility, precision: .window, permission: .none),
        ]
        let first = NavigationChannelPlanner.plan(for: target(), channels: channels).map(\.id)
        let second = NavigationChannelPlanner.plan(
            for: target(), channels: channels.reversed()
        ).map(\.id)

        XCTAssertEqual(first, second, "a reordered registry must not reorder the plan")
        XCTAssertEqual(first, [.accessibility, .editorCLI])
    }

    func testNoChannelMeansAnEmptyPlanRatherThanAGuess() {
        XCTAssertTrue(NavigationChannelPlanner.plan(for: target(), channels: []).isEmpty)
    }

    // MARK: Evidence grading

    /// Only a verified window earns `seen`. A channel that merely reported
    /// success has proved nothing about where the user is now looking.
    func testCommandAcceptedIsNotWindowVerified() {
        let accepted = NavigationEvidence(commandAccepted: true)

        XCTAssertFalse(accepted.windowVerified)
        XCTAssertFalse(NavigationEvidence.none.windowVerified)
    }

    func testPermissionCostsAreOrdered() {
        XCTAssertLessThan(
            NavigationPermission.none.cost,
            NavigationPermission.accessibility.cost)
        XCTAssertLessThan(
            NavigationPermission.accessibility.cost,
            NavigationPermission.automation(bundleID: "x").cost)
    }
}
