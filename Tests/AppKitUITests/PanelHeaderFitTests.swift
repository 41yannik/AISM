import AppKit
import XCTest
@testable import UIModel

/// The compact header is intentionally content-sized. These measurements pin
/// the real system-font title and control geometry so a font change cannot
/// silently reintroduce truncation or move the controls off the trailing edge.
final class PanelHeaderFitTests: XCTestCase {
    private let fullTitle = "AISM"

    private var titleWidth: CGFloat {
        let font = NSFont.systemFont(
            ofSize: HorizontalPanelLayout.headerTitleFontSize,
            weight: .medium)
        return (fullTitle as NSString).size(withAttributes: [.font: font]).width
    }

    private var packedWidth: CGFloat {
        2 * HorizontalPanelLayout.headerHorizontalPadding
            + titleWidth
            + 16 + 16 + 16 + 15
            + 4 * HorizontalPanelLayout.headerItemSpacing
    }

    func testFullTitleAndFourControlsFitThePackedHeader() {
        XCTAssertLessThanOrEqual(
            packedWidth,
            HorizontalPanelLayout.headerMinimumWidth,
            "full title and controls need \(Int(ceil(packedWidth))) pt")
    }

    func testMinimumHeaderKeepsSmallFontDriftMargin() {
        let slack = HorizontalPanelLayout.headerMinimumWidth - packedWidth
        XCTAssertGreaterThanOrEqual(slack, 8)
        XCTAssertLessThanOrEqual(slack, 12, "minimum header has become wider than its content")
    }

    func testSessionGrowthBecomesMiddleSpaceWhileActionsStayTrailing() {
        let narrowWidth = HorizontalPanelLayout.headerMinimumWidth
        let wideWidth = HorizontalPanelLayout.width(forVisibleSlots: 12)
        let trailingControlsWidth =
            16 + 16 + 16 + 15
            + 3 * HorizontalPanelLayout.headerItemSpacing

        func middleSpace(at width: CGFloat) -> CGFloat {
            let titleTrailingEdge = HorizontalPanelLayout.headerHorizontalPadding + titleWidth
            let controlsLeadingEdge =
                width
                - HorizontalPanelLayout.headerHorizontalPadding - trailingControlsWidth
            return controlsLeadingEdge - titleTrailingEdge
        }

        XCTAssertGreaterThanOrEqual(
            middleSpace(at: narrowWidth), HorizontalPanelLayout.headerItemSpacing)
        XCTAssertEqual(
            middleSpace(at: wideWidth) - middleSpace(at: narrowWidth),
            wideWidth - narrowWidth,
            accuracy: 0.001,
            "every point added for more signals must be absorbed by the middle")
    }

    func testSignalRowFillsHeaderBeforeWindowGrows() {
        XCTAssertLessThanOrEqual(
            HorizontalPanelLayout.width(forVisibleSlots: 5),
            HorizontalPanelLayout.headerMinimumWidth)
        XCTAssertGreaterThan(
            HorizontalPanelLayout.width(forVisibleSlots: 6),
            HorizontalPanelLayout.headerMinimumWidth)
    }

    /// Four sessions used to sit in a 223 pt rail because of the long title.
    func testFourSessionsKeepTheRailShort() {
        XCTAssertEqual(
            HorizontalPanelLayout.size(sessionCount: 4, maximumWidth: 2_000).width,
            HorizontalPanelLayout.headerMinimumWidth)
        XCTAssertLessThan(HorizontalPanelLayout.headerMinimumWidth, 160)
    }
}
