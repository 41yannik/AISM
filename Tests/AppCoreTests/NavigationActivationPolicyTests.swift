import XCTest
@testable import AppCore

final class NavigationActivationPolicyTests: XCTestCase {
    func testOnlyGestureTriggersMayActivateAWindow() {
        XCTAssertTrue(NavigationActivationPolicy.mayActivateWindow(from: .sessionRowClick))
        XCTAssertTrue(NavigationActivationPolicy.mayActivateWindow(from: .remedyClick))
        for trigger in [
            NavigationActivationTrigger.axTrustBecameGranted,
            .projectionTick, .reconcileTimer, .toastExpiry, .pendingReturn,
        ] {
            XCTAssertFalse(
                NavigationActivationPolicy.mayActivateWindow(from: trigger),
                "\(trigger)")
        }
    }

    func testDelayedTrustGrantNeverResumesNavigation() {
        XCTAssertEqual(
            NavigationActivationPolicy.onAccessibilityGranted(hasPendingRetry: true),
            .clearPendingOnly)
        XCTAssertEqual(
            NavigationActivationPolicy.onAccessibilityGranted(hasPendingRetry: false),
            .ignore)
    }
}
