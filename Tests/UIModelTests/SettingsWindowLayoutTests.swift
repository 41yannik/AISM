import XCTest
@testable import UIModel

final class SettingsWindowLayoutTests: XCTestCase {

    /// The gear in the panel header opens this window; a settings window
    /// narrower than the widest rail would read as the lesser surface.
    func testWindowIsAtLeastAsWideAsTheRailCap() {
        XCTAssertGreaterThanOrEqual(
            SettingsWindowLayout.width,
            HorizontalPanelLayout.overviewMaxWidth)
    }

    /// The label column must leave the value the larger share of the row,
    /// or every status value truncates before the label does.
    func testLabelColumnLeavesTheValueTheLargerShare() {
        XCTAssertLessThanOrEqual(
            SettingsWindowLayout.labelColumnWidth,
            SettingsWindowLayout.usableCardWidth / 3)
    }

    /// Cards inherit their width from the window; if padding ever eats more
    /// than a quarter of it the pages are cramped again, which is the state
    /// this layout replaced.
    func testPaddingStaysSmallAgainstTheContent() {
        let padding = SettingsWindowLayout.width - SettingsWindowLayout.usableCardWidth
        XCTAssertLessThanOrEqual(padding, SettingsWindowLayout.width / 4)
        XCTAssertGreaterThan(SettingsWindowLayout.usableCardWidth, 400)
    }

    /// This window is read, not glanced at, so its scale sits a step above the
    /// panel's. The panel's sizes are tuned for a strip a few points tall and
    /// were inherited here unchanged, which is what made the settings hard to
    /// read.
    func testTypeScaleIsLargerThanThePanelStrip() {
        XCTAssertGreaterThan(
            SettingsWindowLayout.FontSize.explanation,
            HorizontalPanelLayout.emptyStateActionFontSize)
        XCTAssertGreaterThanOrEqual(
            SettingsWindowLayout.FontSize.row,
            HorizontalPanelLayout.emptyStateTitleFontSize)
    }

    /// The three roles have to stay ordered and distinguishable: a title that
    /// matched its rows would stop separating the topics on a page.
    func testTypeScaleIsOrderedAndDistinct() {
        let sizes = [
            SettingsWindowLayout.FontSize.explanation,
            SettingsWindowLayout.FontSize.row,
            SettingsWindowLayout.FontSize.sectionTitle,
        ]
        XCTAssertEqual(sizes, sizes.sorted(), "explanation < row < title")
        XCTAssertEqual(Set(sizes).count, sizes.count, "the roles must stay distinguishable")
    }

    /// A row's minimum height has to clear its own text, or ascenders and
    /// descenders collide with the hairline between rows.
    func testRowHeightClearsItsText() {
        XCTAssertGreaterThan(
            SettingsWindowLayout.rowMinHeight,
            SettingsWindowLayout.FontSize.row * 1.6)
    }

    /// The settings window opens compact by default and gives the detail pane
    /// roughly three quarters of the width while keeping sidebar labels uncut.
    func testDefaultWindowIsCompactAndSidebarRatioFits() {
        XCTAssertLessThanOrEqual(SettingsWindowLayout.windowWidth, 700)
        XCTAssertLessThanOrEqual(SettingsWindowLayout.windowHeight, 520)
        XCTAssertGreaterThanOrEqual(SettingsWindowLayout.sidebarMinimumWidth, 150)
        XCTAssertLessThanOrEqual(SettingsWindowLayout.sidebarMaximumWidth, 200)
        XCTAssertLessThanOrEqual(
            SettingsWindowLayout.sidebarIdealWidth,
            SettingsWindowLayout.windowWidth / 3)
        XCTAssertGreaterThanOrEqual(
            SettingsWindowLayout.windowWidth - SettingsWindowLayout.sidebarIdealWidth, 480)
    }
}
