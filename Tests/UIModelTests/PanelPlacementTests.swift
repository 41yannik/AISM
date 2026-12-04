import XCTest
@testable import UIModel

final class PanelPlacementTests: XCTestCase {
    let screenA = ScreenFrame(id: "UUID-A", visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 900))
    let screenB = ScreenFrame(id: "UUID-B", visibleFrame: CGRect(x: 1440, y: 0, width: 1920, height: 1080))
    let size = CGSize(width: 320, height: 480)

    func testSavedFrameOnPresentScreenIsKept() {
        let saved = PanelPosition(screenUUID: "UUID-A", frame: CGRect(x: 100, y: 100, width: 320, height: 480))
        let frame = PanelPlacement.resolve(saved: saved, screens: [screenA, screenB], fallback: screenA, panelSize: size)
        XCTAssertEqual(frame, CGRect(x: 100, y: 100, width: 320, height: 480))
    }

    func testSavedFramePartlyOffscreenIsClampedInside() {
        // x pushed past the right edge of screen A.
        let saved = PanelPosition(screenUUID: "UUID-A", frame: CGRect(x: 1300, y: 800, width: 320, height: 480))
        let frame = PanelPlacement.resolve(saved: saved, screens: [screenA], fallback: screenA, panelSize: size)
        XCTAssertEqual(frame.maxX, 1440, accuracy: 0.001)  // fully inside
        XCTAssertEqual(frame.maxY, 900, accuracy: 0.001)
        XCTAssertEqual(frame.width, 320)
        XCTAssertEqual(frame.height, 480)
    }

    func testSavedScreenGoneRecentersOnFallback() {
        let saved = PanelPosition(screenUUID: "UUID-GONE", frame: CGRect(x: 5000, y: 5000, width: 320, height: 480))
        let frame = PanelPlacement.resolve(saved: saved, screens: [screenA], fallback: screenA, panelSize: size)
        XCTAssertEqual(frame.midX, 720, accuracy: 0.001)  // centered on screen A
        XCTAssertEqual(frame.midY, 450, accuracy: 0.001)
    }

    func testNoSavedPositionCentersOnFallback() {
        let frame = PanelPlacement.resolve(saved: nil, screens: [screenA, screenB], fallback: screenB, panelSize: size)
        XCTAssertEqual(frame.midX, 1440 + 960, accuracy: 0.001)
        XCTAssertEqual(frame.midY, 540, accuracy: 0.001)
    }

    func testResizeKeepsNearestLeftEdgeAndTopEdge() {
        let current = CGRect(x: 40, y: 500, width: 320, height: 200)
        let resized = PanelPlacement.resizedFrame(
            current: current, targetSize: CGSize(width: 644, height: 216),
            visibleFrame: screenA.visibleFrame)
        XCTAssertEqual(resized.minX, 40, accuracy: 0.001)
        XCTAssertEqual(resized.maxY, 700, accuracy: 0.001)
    }

    func testResizeKeepsNearestRightEdge() {
        let current = CGRect(x: 1080, y: 500, width: 320, height: 200)
        let resized = PanelPlacement.resizedFrame(
            current: current, targetSize: CGSize(width: 644, height: 216),
            visibleFrame: screenA.visibleFrame)
        XCTAssertEqual(resized.maxX, 1400, accuracy: 0.001)
        XCTAssertEqual(resized.maxY, 700, accuracy: 0.001)
    }
}

/// Expanding to the board and collapsing back has to land the rail where it
/// started. `PanelController` gets that by remembering the rail's frame across
/// the expansion; these pin the placement math that makes remembering necessary
/// in the first place, since no test here can build the controller.
final class PanelCollapseReturnsToOriginTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
    /// The real sizes, not copies of them: this suite once carried the board's
    /// dimensions as literals and went stale the moment the board was resized.
    private let rail = HorizontalPanelLayout.emptyStateSize(for: .noSessions)
    private let board = SessionBoardLayout.size

    private func expand(_ frame: CGRect) -> CGRect {
        PanelPlacement.modeChangeFrame(
            current: frame, targetSize: board, visibleFrame: screen)
    }

    private func collapse(_ frame: CGRect) -> CGRect {
        PanelPlacement.modeChangeFrame(
            current: frame, targetSize: rail, visibleFrame: screen)
    }

    /// The point of the trailing anchor: the collapse, settings and close
    /// controls live in the panel's top right, so that corner may not move when
    /// the board unfolds. The board grows leftwards and downwards instead.
    func testExpandingKeepsTheControlCornerInPlace() {
        let start = CGRect(x: 1000, y: 600, width: rail.width, height: rail.height)
        let expanded = expand(start)
        XCTAssertEqual(expanded.maxX, start.maxX, accuracy: 0.001, "controls moved sideways")
        XCTAssertEqual(expanded.maxY, start.maxY, accuracy: 0.001, "controls moved vertically")
        XCTAssertLessThan(expanded.minX, start.minX, "the board unfolds to the left")
    }

    /// And back: collapsing pins the same corner, so the controls stay under the
    /// pointer that just clicked one of them.
    func testCollapsingKeepsTheControlCornerInPlace() {
        let board = CGRect(x: 400, y: 300, width: self.board.width, height: self.board.height)
        let collapsed = collapse(board)
        XCTAssertEqual(collapsed.maxX, board.maxX, accuracy: 0.001)
        XCTAssertEqual(collapsed.maxY, board.maxY, accuracy: 0.001)
        XCTAssertGreaterThan(collapsed.minX, board.minX, "the rail folds back to the right")
    }

    /// The corner is pinned, not forced: a board that cannot fit to the left of
    /// it still has to stay on screen. The clamp is the only thing allowed to
    /// move it, and only as far as the screen edge demands.
    func testTheCornerYieldsOnlyToTheScreenEdge() {
        let nearLeft = CGRect(x: 20, y: 500, width: rail.width, height: rail.height)
        let expanded = expand(nearLeft)
        XCTAssertEqual(expanded.minX, screen.minX, accuracy: 0.001, "clamped to the screen edge")
        XCTAssertEqual(expanded.maxY, nearLeft.maxY, accuracy: 0.001, "vertical stays pinned")

        let nearBottom = CGRect(x: 900, y: 10, width: rail.width, height: rail.height)
        let lifted = expand(nearBottom)
        XCTAssertEqual(lifted.minY, screen.minY, accuracy: 0.001, "clamped to the screen edge")
        XCTAssertEqual(lifted.maxX, nearBottom.maxX, accuracy: 0.001, "horizontal stays pinned")
    }

    /// Where the screen did force the board to move, the remembered rail frame
    /// is what puts the panel back: a board clamped up from a rail near the
    /// bottom would otherwise leave the rail 362 points higher than it started.
    func testTheRememberedFrameRepairsWhatTheClampMoved() {
        let start = CGRect(x: 900, y: 10, width: rail.width, height: rail.height)
        let expanded = expand(start)
        XCTAssertEqual(expanded.minY, screen.minY, accuracy: 0.001, "the board had to be clamped")
        // Derived, not a magic number: the clamp lifted the board's top edge,
        // and a collapse measured from there inherits exactly that lift.
        let lift = expanded.maxY - start.maxY
        XCTAssertGreaterThan(lift, 0)
        XCTAssertEqual(
            collapse(expanded).minY - start.minY, lift, accuracy: 0.001,
            "collapsing from the board alone drifts")
        XCTAssertEqual(collapse(start), start, "collapsing from the remembered rail does not")
    }

    /// The fix, as a pure statement: collapse from the remembered rail frame and
    /// every one of those cases returns exactly where it started.
    func testCollapsingFromTheRememberedFrameNeverDrifts() {
        let starts = [
            CGRect(x: 700, y: 500, width: rail.width, height: rail.height),
            CGRect(x: 1170, y: 10, width: rail.width, height: rail.height),
            CGRect(x: 1170, y: 800, width: rail.width, height: rail.height),
            CGRect(x: 20, y: 20, width: rail.width, height: rail.height),
            CGRect(x: 595, y: 450, width: rail.width, height: rail.height),
        ]
        for start in starts {
            _ = expand(start)
            XCTAssertEqual(collapse(start), start, "rail at \(start.origin) moved")
        }
    }

    /// The rail may come back a different width (sessions arrived while the
    /// board was open). Only the width changes then: the remembered nearer edge
    /// and the top edge both stay put.
    func testARailThatGrewWhileExpandedKeepsItsAnchoredEdge() {
        let start = CGRect(x: 1170, y: 400, width: rail.width, height: rail.height)
        let wider = PanelPlacement.resizedFrame(
            current: start, targetSize: CGSize(width: 360, height: rail.height),
            visibleFrame: screen)
        XCTAssertEqual(wider.maxX, start.maxX, accuracy: 0.001, "right-anchored")
        XCTAssertEqual(wider.maxY, start.maxY, accuracy: 0.001, "top edge fixed")
    }

    /// A remembered frame from a display that is gone must still be forced onto
    /// the current screen rather than restored off-screen.
    func testARememberedFrameOffTheCurrentScreenIsClampedBackIn() {
        let offScreen = CGRect(x: 3000, y: 2000, width: rail.width, height: rail.height)
        let restored = collapse(offScreen)
        XCTAssertTrue(screen.contains(restored), "\(restored) is outside \(screen)")
    }
}
