import XCTest
@testable import AdapterCore

final class AXOnboardingModelTests: XCTestCase {

    func testStartsUnknownAndPolls() {
        let model = AXOnboardingModel()
        XCTAssertEqual(model.state, .unknown)
        XCTAssertTrue(model.shouldPoll)
    }

    func testGrantTransitionReportsChangeAndStopsPolling() {
        var model = AXOnboardingModel()
        XCTAssertTrue(model.update(trusted: true))
        XCTAssertEqual(model.state, .granted)
        XCTAssertFalse(model.shouldPoll)
        XCTAssertFalse(model.update(trusted: true), "no change, no notification")
    }

    func testDenyThenGrantWithoutRestart() {
        var model = AXOnboardingModel()
        XCTAssertTrue(model.update(trusted: false))
        XCTAssertEqual(model.state, .denied)
        XCTAssertTrue(model.shouldPoll)
        XCTAssertTrue(model.update(trusted: true))
        XCTAssertEqual(model.state, .granted)
    }

    func testRevocationIsObservable() {
        var model = AXOnboardingModel()
        _ = model.update(trusted: true)
        XCTAssertTrue(model.update(trusted: false))
        XCTAssertEqual(model.state, .denied)
        XCTAssertTrue(model.shouldPoll)
    }
}
