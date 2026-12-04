import XCTest
@testable import UIModel

final class PanelChromePolicyTests: XCTestCase {
    func testEscapeHidesOnlyForLocalEvents() {
        XCTAssertTrue(PanelChromePolicy.shouldHideOnEscape(eventIsLocal: true))
        XCTAssertFalse(PanelChromePolicy.shouldHideOnEscape(eventIsLocal: false))
    }
}
