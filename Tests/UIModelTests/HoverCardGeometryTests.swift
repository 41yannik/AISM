import XCTest
import CoreGraphics
@testable import UIModel

/// The hover card has one fixed width and centres on the hovered dot, kept
/// inside the visible frame. Neither depends on how many dots the rail has.
final class HoverCardGeometryTests: XCTestCase {

    private let inset = SessionInfoPlacement.screenInset
    private let width = HorizontalPanelLayout.hoverCardWidth
    private let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)

    private func rail(sessions: Int, on visible: CGRect) -> CGRect {
        let size = HorizontalPanelLayout.size(sessionCount: sessions, maximumWidth: visible.width)
        return CGRect(
            x: visible.midX - size.width / 2, y: visible.maxY - 80,
            width: size.width, height: size.height)
    }

    private func frame(
        anchorX: CGFloat?, rail: CGRect, visible: CGRect, height: CGFloat = 200
    ) -> CGRect {
        let cardWidth = SessionInfoPlacement.cardWidth(visibleWidth: visible.width)
        return SessionInfoPlacement.frame(
            naturalSize: CGSize(width: cardWidth, height: height), near: .zero,
            visibleFrame: visible, panelFrame: rail, anchorX: anchorX)
    }

    func testTheWidthIsFixedWhateverTheRailLooksLike() {
        for sessions in [1, 3, 12, 40] {
            let railFrame = rail(sessions: sessions, on: screen)
            let card = frame(anchorX: railFrame.midX, rail: railFrame, visible: screen)
            XCTAssertEqual(card.width, 230, "\(sessions) sessions")
        }
        XCTAssertEqual(
            HorizontalPanelLayout.size(sessionCount: 1, maximumWidth: 1440).width, 154,
            "the one-dot rail the card used to hang from")
    }

    func testTheCardCentresOnTheDot() {
        let railFrame = rail(sessions: 3, on: screen)
        let card = frame(anchorX: 700, rail: railFrame, visible: screen)
        XCTAssertEqual(card.midX, 700, accuracy: 0.5)
        XCTAssertEqual(card.minX, 700 - 115, accuracy: 0.5)
    }

    func testDotsNearBothScreenEdgesKeepTheCardInsideTheInset() {
        let railFrame = rail(sessions: 12, on: screen)
        let left = frame(anchorX: 12, rail: railFrame, visible: screen)
        XCTAssertEqual(left.minX, screen.minX + inset)
        let right = frame(anchorX: screen.maxX - 12, rail: railFrame, visible: screen)
        XCTAssertEqual(right.maxX, screen.maxX - inset)
        XCTAssertEqual(right.width, 230)
    }

    func testSecondAndNegativeOriginDisplays() {
        for visible in [
            CGRect(x: 1440, y: 0, width: 1920, height: 1080),
            CGRect(x: -1920, y: 100, width: 1920, height: 1080),
        ] {
            let railFrame = rail(sessions: 3, on: visible)
            for anchor in [visible.minX + 4, visible.midX, visible.maxX - 4] {
                let card = frame(anchorX: anchor, rail: railFrame, visible: visible)
                XCTAssertGreaterThanOrEqual(card.minX, visible.minX + inset, "\(visible) @ \(anchor)")
                XCTAssertLessThanOrEqual(card.maxX, visible.maxX - inset, "\(visible) @ \(anchor)")
                XCTAssertEqual(card.width, 230)
            }
        }
    }

    func testSmallScreensShrinkTheCardButKeepTheInset() {
        XCTAssertEqual(SessionInfoPlacement.cardWidth(visibleWidth: 1440), 230)
        XCTAssertEqual(SessionInfoPlacement.cardWidth(visibleWidth: 246), 230)
        XCTAssertEqual(SessionInfoPlacement.cardWidth(visibleWidth: 240), 224)
        XCTAssertEqual(SessionInfoPlacement.cardWidth(visibleWidth: 10), 1, "never zero")

        let small = CGRect(x: 0, y: 0, width: 240, height: 700)
        let railFrame = CGRect(x: 60, y: 620, width: 154, height: 52)
        let card = frame(anchorX: 137, rail: railFrame, visible: small)
        XCTAssertEqual(card.width, 224)
        XCTAssertGreaterThanOrEqual(card.minX, small.minX + inset)
        XCTAssertLessThanOrEqual(card.maxX, small.maxX - inset)
    }

    func testWithoutADotTheCardStartsAtTheRailsLeftEdgeAsBefore() {
        let railFrame = rail(sessions: 12, on: screen)
        let card = frame(anchorX: nil, rail: railFrame, visible: screen)
        XCTAssertEqual(card.minX, railFrame.minX)
    }

    func testVerticalPlacementIsUnchangedByTheAnchor() {
        let railFrame = rail(sessions: 3, on: screen)
        let anchored = frame(anchorX: 400, rail: railFrame, visible: screen)
        let plain = frame(anchorX: nil, rail: railFrame, visible: screen)
        XCTAssertEqual(anchored.minY, plain.minY)
        XCTAssertEqual(anchored.height, plain.height)
    }
}
