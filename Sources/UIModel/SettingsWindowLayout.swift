import CoreGraphics

/// Fixed geometry of the settings window. The window is not resizable, so
/// these constants are the window; they live in UIModel so the proportions
/// are testable without AppKit.
public enum SettingsWindowLayout {
    /// 620 rather than 560: the value column has to hold a relay path and a
    /// backup file name, and at the old width those truncated in the middle of
    /// the very string the row exists to show.
    public static let width: CGFloat = 620
    public static let height: CGFloat = 540
    /// Padding around a page's cards, and horizontal padding of the tab strip.
    public static let contentPadding: CGFloat = 20
    public static let cardCornerRadius: CGFloat = 10
    /// Padding inside a card.
    public static let cardPadding: CGFloat = 16
    /// Vertical gap between cards on a page.
    public static let cardSpacing: CGFloat = 12
    /// Leading label column of a labeled row.
    public static let labelColumnWidth: CGFloat = 150
    public static let rowMinHeight: CGFloat = 26
    /// Height of one chip in the tab strip.
    public static let tabChipHeight: CGFloat = 28

    // The System Settings-style window (2026-10-01, tightened 2026-11-25):
    // sidebar about a quarter (~172 pt of 680 pt), the page the rest (~508 pt).
    // Resizable from the minimum up. `width`/`height` above remain the card
    // geometry the diagnostics window shares.
    public static let windowWidth: CGFloat = 680
    public static let windowHeight: CGFloat = 500
    public static let minimumWidth: CGFloat = 640
    public static let minimumHeight: CGFloat = 460
    /// The scrolling part of a detail sheet, so the whole sheet (form plus
    /// its button bar) fits the smallest window. Two methods per account
    /// (ADR-021 A1) do not fit at the smallest height without scrolling.
    public static let sheetFormMaximumHeight: CGFloat = minimumHeight - 2 * 16 - 28
    public static let sidebarMinimumWidth: CGFloat = 160
    public static let sidebarIdealWidth: CGFloat = 172
    public static let sidebarMaximumWidth: CGFloat = 190

    /// One type scale for the whole window, a step up from the panel's.
    ///
    /// The panel is glanced at and its text is sized for a strip a few points
    /// tall; this window is read, and inherited those sizes anyway. 13/12/11
    /// became 14/13/12, which is the difference between scanning a status row
    /// and squinting at it.
    public enum FontSize {
        public static let sectionTitle: CGFloat = 14
        public static let row: CGFloat = 13
        public static let explanation: CGFloat = 12
    }

    /// Width left for card content once page and card padding are spent.
    public static var usableCardWidth: CGFloat {
        width - 2 * contentPadding - 2 * cardPadding
    }
}
