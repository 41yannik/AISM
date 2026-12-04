import XCTest
import AdapterCore
@testable import AppCore

@MainActor
final class AXSettingsModelTests: XCTestCase {

    func testPollUpdatesStateAndNotifiesOnChange() {
        var trusted = false
        var changes = 0
        let model = AXSettingsModel(isTrusted: { trusted }, onTrustChanged: { changes += 1 })
        model.poll()
        XCTAssertEqual(model.state, .denied)
        XCTAssertEqual(changes, 1)
        model.poll()
        XCTAssertEqual(changes, 1, "no change, no notification")
        trusted = true
        model.poll()
        XCTAssertEqual(model.state, .granted)
        XCTAssertEqual(changes, 2)
        XCTAssertFalse(model.shouldPoll)
    }

    func testForcedPollDetectsRevocationAfterGranted() {
        var trusted = true
        var changes = 0
        let model = AXSettingsModel(isTrusted: { trusted }, onTrustChanged: { changes += 1 })
        model.poll()
        XCTAssertEqual(model.state, .granted)
        XCTAssertFalse(model.shouldPoll)

        trusted = false
        XCTAssertTrue(model.poll(notify: false))
        XCTAssertEqual(model.state, .denied)
        XCTAssertTrue(model.shouldPoll)
        XCTAssertEqual(changes, 1, "glue handles forced refresh without recursive notification")
    }
}
