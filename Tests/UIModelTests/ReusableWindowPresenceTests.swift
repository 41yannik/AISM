import XCTest
@testable import UIModel

/// Settings, onboarding and diagnostics each own exactly one window. Showing
/// it again while it is open brings back the one the user has, as it is;
/// only a window that was closed opens fresh (operator feedback 2026-10-03).
final class ReusableWindowPresenceTests: XCTestCase {

    func testFirstShowOpensFresh() {
        var presence = ReusableWindowPresence()
        XCTAssertFalse(presence.isOpen)
        XCTAssertEqual(presence.show(), .fresh)
        XCTAssertTrue(presence.isOpen)
    }

    func testShowingAnOpenWindowAgainKeepsIt() {
        var presence = ReusableWindowPresence()
        _ = presence.show()
        XCTAssertEqual(presence.show(), .alreadyOpen)
        XCTAssertEqual(presence.show(), .alreadyOpen)
        XCTAssertTrue(presence.isOpen)
    }

    func testShowAfterCloseOpensFreshAgain() {
        var presence = ReusableWindowPresence()
        _ = presence.show()
        presence.didClose()
        XCTAssertFalse(presence.isOpen)
        XCTAssertEqual(presence.show(), .fresh)
    }

    /// A close notification for a window that was never shown changes nothing.
    func testCloseWithoutShowIsHarmless() {
        var presence = ReusableWindowPresence()
        presence.didClose()
        XCTAssertEqual(presence.show(), .fresh)
    }
}
