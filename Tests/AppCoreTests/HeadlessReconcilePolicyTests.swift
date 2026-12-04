import XCTest
@testable import AppCore

final class HeadlessReconcilePolicyTests: XCTestCase {
    func testDefaultHomeWithoutTheFlagNeverReconciles() {
        XCTAssertFalse(
            HeadlessReconcilePolicy.mayReconcile(
                providerHomeGiven: false, explicitlyRequested: false))
    }

    func testAnExplicitHomeOrFlagAllowsTheReconcile() {
        XCTAssertTrue(
            HeadlessReconcilePolicy.mayReconcile(
                providerHomeGiven: true, explicitlyRequested: false))
        XCTAssertTrue(
            HeadlessReconcilePolicy.mayReconcile(
                providerHomeGiven: false, explicitlyRequested: true))
    }
}
