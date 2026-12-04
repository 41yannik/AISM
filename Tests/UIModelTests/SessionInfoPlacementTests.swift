import XCTest
import UIModel

final class SessionInfoPlacementTests: XCTestCase {
    private let visible = CGRect(x: 0, y: 0, width: 1440, height: 900)
    private let card = CGSize(width: 200, height: 100)

    func testPrefersBelowPointerWhenRoomExists() {
        let point = CGPoint(x: 100, y: 500)
        let tl = SessionInfoPlacement.topLeft(
            size: card, near: point, visibleFrame: visible, panelFrame: nil)
        XCTAssertEqual(tl.x, 88, accuracy: 0.001)
        XCTAssertEqual(tl.y, 484, accuracy: 0.001)
        XCTAssertGreaterThanOrEqual(tl.y - card.height, visible.minY)
    }

    func testFlipsAboveWhenNearBottomEdge() {
        let point = CGPoint(x: 100, y: 50)
        let tl = SessionInfoPlacement.topLeft(
            size: card, near: point, visibleFrame: visible, panelFrame: nil)
        // Below would leave the screen; top edge sits above the pointer.
        XCTAssertEqual(tl.x, 88, accuracy: 0.001)
        XCTAssertEqual(tl.y, 50 + card.height + 16, accuracy: 0.001)
        XCTAssertGreaterThan(tl.y, point.y)
    }

    func testPanelOwnedCardAlignsDirectlyBelowPanel() {
        let panel = CGRect(x: 200, y: 400, width: 300, height: 52)
        let point = CGPoint(x: 470, y: 430)
        let tl = SessionInfoPlacement.topLeft(
            size: CGSize(width: panel.width, height: 100),
            near: point, visibleFrame: visible, panelFrame: panel)
        XCTAssertEqual(tl.x, panel.minX, accuracy: 0.001)
        XCTAssertEqual(
            tl.y, panel.minY - SessionInfoPlacement.clearance, accuracy: 0.001)
    }

    func testPanelOwnedPlacementIgnoresPointerPosition() {
        let panel = CGRect(x: 200, y: 400, width: 300, height: 52)
        let size = CGSize(width: panel.width, height: 100)
        let inside = SessionInfoPlacement.topLeft(
            size: size, near: CGPoint(x: 470, y: 430),
            visibleFrame: visible, panelFrame: panel)
        let staleOutside = SessionInfoPlacement.topLeft(
            size: size, near: CGPoint(x: 1_200, y: 50),
            visibleFrame: visible, panelFrame: panel)
        XCTAssertEqual(inside.x, staleOutside.x, accuracy: 0.001)
        XCTAssertEqual(inside.y, staleOutside.y, accuracy: 0.001)
    }

    func testPanelOwnedCardKeepsExactLeadingEdgeAtScreenBoundary() {
        let panel = CGRect(x: visible.minX, y: 400, width: 199, height: 52)
        let tl = SessionInfoPlacement.topLeft(
            size: CGSize(width: panel.width, height: 100),
            near: CGPoint(x: panel.midX, y: panel.midY),
            visibleFrame: visible,
            panelFrame: panel)
        XCTAssertEqual(tl.x, panel.minX, accuracy: 0.001)
    }

    func testPanelOwnedCardFlipsImmediatelyAboveNearBottomEdge() {
        let panel = CGRect(x: 200, y: 40, width: 300, height: 52)
        let size = CGSize(width: panel.width, height: 100)
        let tl = SessionInfoPlacement.topLeft(
            size: size, near: CGPoint(x: 220, y: 60),
            visibleFrame: visible, panelFrame: panel)
        XCTAssertEqual(tl.x, panel.minX, accuracy: 0.001)
        XCTAssertEqual(
            tl.y,
            panel.maxY + SessionInfoPlacement.clearance + size.height,
            accuracy: 0.001)
        XCTAssertEqual(
            tl.y - size.height,
            panel.maxY + SessionInfoPlacement.clearance,
            accuracy: 0.001)
    }

    func testHeightChangesKeepTheSameEdgeAdjacentToThePanel() {
        let belowPanel = CGRect(x: 200, y: 400, width: 300, height: 52)
        let belowShort = SessionInfoPlacement.topLeft(
            size: CGSize(width: 300, height: 100), near: .zero,
            visibleFrame: visible, panelFrame: belowPanel)
        let belowTall = SessionInfoPlacement.topLeft(
            size: CGSize(width: 300, height: 180), near: .zero,
            visibleFrame: visible, panelFrame: belowPanel)
        XCTAssertEqual(belowShort.y, belowTall.y, accuracy: 0.001)

        let abovePanel = CGRect(x: 200, y: 40, width: 300, height: 52)
        let aboveShort = SessionInfoPlacement.topLeft(
            size: CGSize(width: 300, height: 100), near: .zero,
            visibleFrame: visible, panelFrame: abovePanel)
        let aboveTall = SessionInfoPlacement.topLeft(
            size: CGSize(width: 300, height: 180), near: .zero,
            visibleFrame: visible, panelFrame: abovePanel)
        XCTAssertEqual(aboveShort.y - 100, aboveTall.y - 180, accuracy: 0.001)
        XCTAssertEqual(
            aboveTall.y - 180,
            abovePanel.maxY + SessionInfoPlacement.clearance,
            accuracy: 0.001)
    }

    func testScreenSelectionUsesLargestPanelOverlap() {
        let screens = [
            CGRect(x: 0, y: 0, width: 1_000, height: 900),
            CGRect(x: 1_000, y: 0, width: 1_000, height: 900),
        ]
        let mostlySecond = CGRect(x: 950, y: 300, width: 300, height: 52)

        XCTAssertEqual(
            SessionInfoPlacement.preferredScreenIndex(
                panelFrame: mostlySecond,
                near: CGPoint(x: 975, y: 320),
                screenFrames: screens),
            1)
    }

    func testScreenSelectionFallsBackToPointerWithoutPanelOverlap() {
        let screens = [
            CGRect(x: 0, y: 0, width: 1_000, height: 900),
            CGRect(x: 1_000, y: 0, width: 1_000, height: 900),
        ]

        XCTAssertEqual(
            SessionInfoPlacement.preferredScreenIndex(
                panelFrame: CGRect(x: 3_000, y: 0, width: 100, height: 50),
                near: CGPoint(x: 1_200, y: 400),
                screenFrames: screens),
            1)
    }

    func testNeitherSideFitsKeepsCardAdjacentBelowRail() {
        // User's real defect geometry: 1280x832 screen, Dock visible, tall card.
        let visible = CGRect(x: 0, y: 70, width: 1280, height: 762)
        let rail = CGRect(x: 222, y: 380, width: 199, height: 52)
        let card = CGSize(width: 199, height: 551)
        let tl = SessionInfoPlacement.topLeft(
            size: card, near: CGPoint(x: 300, y: rail.midY),
            visibleFrame: visible, panelFrame: rail)
        // Adjacency contract: top edge hangs from the rail, not from the screen bottom.
        XCTAssertEqual(tl.x, rail.minX, accuracy: 0.001)
        XCTAssertEqual(
            tl.y, rail.minY - SessionInfoPlacement.clearance, accuracy: 0.001)
    }

    func testNeitherSideFitsHangsFromRailEvenWhenBodyClips() {
        let visible = CGRect(x: 0, y: 70, width: 1280, height: 762)
        let rail = CGRect(x: 222, y: 120, width: 199, height: 52)
        // Tall enough that the card fits neither below nor above the low rail.
        let card = CGSize(width: 199, height: 700)
        let tl = SessionInfoPlacement.topLeft(
            size: card, near: CGPoint(x: 300, y: rail.midY),
            visibleFrame: visible, panelFrame: rail)
        // Adjacency wins: the top edge stays rail-adjacent below the rail even
        // though the card body clips below the visible frame. The low-rail
        // trade-off is intentional; placement never banishes the card to the
        // screen bottom.
        XCTAssertEqual(
            tl.y, rail.minY - SessionInfoPlacement.clearance, accuracy: 0.001)
    }

    func testClampsXIntoVisibleFrame() {
        let nearRight = CGPoint(x: 1400, y: 500)
        let right = SessionInfoPlacement.topLeft(
            size: card, near: nearRight, visibleFrame: visible, panelFrame: nil)
        XCTAssertEqual(right.x, visible.maxX - card.width - 8, accuracy: 0.001)
        XCTAssertLessThanOrEqual(right.x + card.width, visible.maxX)

        let nearLeft = CGPoint(x: 5, y: 500)
        let left = SessionInfoPlacement.topLeft(
            size: card, near: nearLeft, visibleFrame: visible, panelFrame: nil)
        XCTAssertEqual(left.x, visible.minX + 8, accuracy: 0.001)
        XCTAssertGreaterThanOrEqual(left.x, visible.minX)
    }
}
