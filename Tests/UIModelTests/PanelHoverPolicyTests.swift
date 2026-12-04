import XCTest
import UIModel

final class PanelHoverPolicyTests: XCTestCase {
    func testHoverCardsOnTheRailOnly() {
        let table: [(PanelPresentationMode, cards: Bool, highlight: Bool)] = [
            (.compact, true, true),
            (.board, false, false),
            (.usage, false, false),
        ]
        for (mode, cards, highlight) in table {
            XCTAssertEqual(PanelHoverPolicy.showsHoverCards(mode), cards, "\(mode) cards")
            XCTAssertEqual(PanelHoverPolicy.showsHoverHighlight(mode), highlight, "\(mode) highlight")
        }
    }

    func testChromeOverlayBlocksHoverTarget() {
        XCTAssertFalse(
            PanelHoverPolicy.hoverBlockedByChromeOverlay(
                hasNavigationFeedback: false, hasPendingReturn: false))
        XCTAssertTrue(
            PanelHoverPolicy.hoverBlockedByChromeOverlay(
                hasNavigationFeedback: true, hasPendingReturn: false))
        XCTAssertTrue(
            PanelHoverPolicy.hoverBlockedByChromeOverlay(
                hasNavigationFeedback: false, hasPendingReturn: true))
    }

    func testPresentationPolicyStaysAligned() {
        // Avoid two sources of truth drifting.
        XCTAssertEqual(
            PanelHoverPolicy.showsHoverCards(.compact),
            PanelPresentationPolicy.showsHoverCards(.compact))
        XCTAssertEqual(
            PanelHoverPolicy.showsHoverCards(.board),
            PanelPresentationPolicy.showsHoverCards(.board))
    }

    func testHoverTrackingRearmsAfterForeignAppInteraction() {
        for event in [
            HoverTrackingEvent.appDeactivated,
            .spaceChanged, .panelResized, .panelShown,
        ] {
            XCTAssertTrue(PanelHoverPolicy.shouldRearmTracking(after: event), "\(event)")
        }
    }
}
