import XCTest
import UIModel

final class ReadinessHoverEvidenceTests: XCTestCase {
    private let visible = CGRect(x: 0, y: 70, width: 1280, height: 762)
    private let rail = CGRect(x: 222, y: 380, width: 199, height: 52)

    private func placed(height: CGFloat) -> CGRect {
        let size = CGSize(width: rail.width, height: height)
        return SessionInfoPlacement.frame(
            naturalSize: size, near: .zero,
            visibleFrame: visible, panelFrame: rail)
    }

    func testRF03NeitherSideFitsMustKeepAllDetailsInsideTheVisibleScreen() {
        let frame = placed(height: 551)
        XCTAssertEqual(frame.maxY, rail.minY - SessionInfoPlacement.clearance)
        XCTAssertEqual(visible.intersection(frame).height, 302, accuracy: 0.001)
        XCTAssertTrue(visible.contains(frame))
        XCTAssertEqual(frame.height, 302)
        XCTAssertLessThan(frame.height, 551, "natural document height must be scrolled, not clipped")
    }

    func testRF03ShortCardFitsBelowWithoutChangingTheAnchor() {
        let frame = placed(height: 100)
        XCTAssertTrue(visible.contains(frame))
        XCTAssertEqual(frame.maxY, rail.minY - SessionInfoPlacement.clearance)
    }

    func testRF03CardFlipsAboveWhenThatSideHasEnoughRoom() {
        let lowRail = CGRect(x: 222, y: 80, width: 199, height: 52)
        let size = CGSize(width: 199, height: 300)
        let frame = SessionInfoPlacement.frame(
            naturalSize: size, near: .zero,
            visibleFrame: visible, panelFrame: lowRail)
        XCTAssertTrue(visible.contains(frame))
        XCTAssertEqual(frame.minY, lowRail.maxY + SessionInfoPlacement.clearance)
    }
    func testRF03ViewportStaysInsideSmallAndDisconnectedDisplays() {
        for visible in [
            CGRect(x: 0, y: 0, width: 100, height: 100),
            CGRect(x: -1280, y: 70, width: 1280, height: 762),
        ] {
            for y in [-1000.0, 0, 80, 380, 2000] {
                let rail = CGRect(x: 200, y: y, width: 199, height: 52)
                let frame = SessionInfoPlacement.frame(
                    naturalSize: CGSize(width: 199, height: 900),
                    near: .zero, visibleFrame: visible, panelFrame: rail)
                XCTAssertTrue(visible.contains(frame), "\(visible) / \(rail) / \(frame)")
                XCTAssertGreaterThan(frame.height, 0)
            }
        }
    }

}
