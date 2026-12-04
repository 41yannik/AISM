import XCTest
@testable import UIModel

/// The spec's expand/collapse/hide cases, in the only form this suite can prove
/// them: no test here ever builds a `PanelController`, because an `NSPanel`
/// needs a window server and a run loop. The rules therefore live in a pure
/// policy, and this is what pins them.
final class PanelPresentationPolicyTests: XCTestCase {

    private func boardSize(sessions: Int, width: CGFloat = 2_000) -> CGSize {
        PanelPresentationPolicy.size(
            for: .board, sessionCount: sessions, availableWidth: width,
            availableHeight: .greatestFiniteMagnitude)
    }

    private func compactSize(sessions: Int, width: CGFloat = 2_000) -> CGSize {
        PanelPresentationPolicy.size(
            for: .compact, sessionCount: sessions, availableWidth: width,
            availableHeight: .greatestFiniteMagnitude)
    }

    func testBoardAndUsageSizesAreUnchangedByAvailableHeight() {
        XCTAssertEqual(
            PanelPresentationPolicy.size(
                for: .board, sessionCount: 3, availableWidth: 900, availableHeight: 500),
            SessionBoardLayout.size)
        XCTAssertEqual(
            PanelPresentationPolicy.size(
                for: .usage, sessionCount: 3, availableWidth: 900, availableHeight: 500),
            UsageOverviewLayout.size)
    }

    /// A board that grew with the session count would stop being the fixed
    /// surface the layout constants describe.
    func testBoardSizeIsFixedRegardlessOfSessionsOrScreen() {
        for sessions in [0, 1, 7, 40] {
            for width in [CGFloat(600), 1_440, 6_016] {
                XCTAssertEqual(
                    boardSize(sessions: sessions, width: width),
                    SessionBoardLayout.size,
                    "\(sessions) sessions on a \(width) pt screen must not move the board")
            }
        }
    }

    func testCompactSizeIsExactlyTheRailLayout() {
        for sessions in [0, 1, 3, 12, 30] {
            XCTAssertEqual(
                compactSize(sessions: sessions),
                HorizontalPanelLayout.size(sessionCount: sessions, maximumWidth: 2_000))
        }
    }

    func testBoardIsLargerThanTheRailInBothDimensions() {
        let compact = compactSize(sessions: 8)
        XCTAssertGreaterThan(SessionBoardLayout.size.width, compact.width)
        XCTAssertGreaterThan(SessionBoardLayout.size.height, compact.height)
    }

    /// Reopening into a 920x560 window the user last saw minutes ago would be a
    /// surprise, so hiding always drops back to the rail.
    func testHidingAlwaysReturnsToCompact() {
        XCTAssertEqual(PanelPresentationPolicy.modeAfterHide, .compact)
    }

    /// One direction per mode. A header offering both would claim it can grow
    /// and shrink the same window at once.
    func testExactlyOneSizeControlPerMode() {
        XCTAssertTrue(PanelPresentationPolicy.showsExpand(.compact))
        XCTAssertFalse(PanelPresentationPolicy.showsCollapse(.compact))

        XCTAssertTrue(PanelPresentationPolicy.showsCollapse(.board))
        XCTAssertFalse(PanelPresentationPolicy.showsExpand(.board))
    }

    /// The board already shows in columns what the card says on hover, so a
    /// card over the board would only cover the table it duplicates.
    func testHoverCardsBelongToTheRailOnly() {
        XCTAssertTrue(PanelPresentationPolicy.showsHoverCards(.compact))
        XCTAssertFalse(PanelPresentationPolicy.showsHoverCards(.board))
    }
}

/// What is left of `PanelLayerMode` after the user-facing layer switch went:
/// the two levels `PanelController` still maps a window onto.
final class PanelLayerModeTests: XCTestCase {

    func testExactlyTwoLevelsRemain() {
        XCTAssertEqual(PanelLayerMode.allCases, [.overlay, .currentDesktop])
    }

    /// It is still `Codable` because a stored settings file may hold one.
    func testStillDecodesAStoredRawValue() throws {
        let decoded = try JSONDecoder().decode(
            PanelLayerMode.self, from: Data("\"overlay\"".utf8))
        XCTAssertEqual(decoded, .overlay)
    }
}
