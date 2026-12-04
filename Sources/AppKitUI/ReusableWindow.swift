import AppKit

/// The shared AppKit side of the single-instance windows (settings,
/// onboarding, diagnostics). Whether a show opens fresh or brings back the
/// open window is decided by `ReusableWindowPresence` in UIModel.
enum ReusableWindow {
    /// Managed by Mission Control like any document window, and moved to the
    /// current Space when shown, so opening never switches Spaces (operator
    /// feedback 2026-10-03). Not `.canJoinAllSpaces` and not
    /// `.fullScreenAuxiliary`: a browser sign-in must be able to cover it.
    static let collectionBehavior: NSWindow.CollectionBehavior = [.managed, .moveToActiveSpace]

    /// Brings the window to the front of the current Space and makes it key.
    /// An accessory app must activate to bring a normal window to the front.
    @MainActor
    static func bringToFront(_ window: NSWindow) {
        NSApp.activate(ignoringOtherApps: true)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }
}
