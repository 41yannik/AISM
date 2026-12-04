import XCTest
@testable import AdapterCore

final class AccessibilityNavigationRoutePolicyTests: XCTestCase {
    func testVSCodeFamilyUsesItsExactWindowMenuRoute() {
        XCTAssertEqual(
            AccessibilityNavigationRoutePolicy.route(for: .vsCodeFamily),
            .selectWindowMenuItem)
    }

    func testTerminalFamiliesUseRawAXRaise() {
        for family in [HostFamily.appleTerminal, .terminalEmulator] {
            XCTAssertEqual(
                AccessibilityNavigationRoutePolicy.route(for: family),
                .raiseWindow)
        }
    }
}
