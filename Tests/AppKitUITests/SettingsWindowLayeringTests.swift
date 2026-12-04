import XCTest
import AppKit
@testable import AppKitUI

/// A browser sign-in started from the settings must be able to cover them:
/// the window is an ordinary one, never floating, and does not join every
/// Space. Opening it moves the one window to the current Space instead of
/// switching Spaces (operator feedback 2026-10-03: opening must not jump
/// Spaces).
@MainActor
final class SettingsWindowLayeringTests: XCTestCase {

    func testSettingsWindowIsOrdinaryAndNeverFloating() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
            styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.level = .floating
        window.hidesOnDeactivate = true
        SettingsWindowController.configureLayering(of: window)
        XCTAssertEqual(SettingsWindowController.windowLevel, .normal)
        XCTAssertEqual(window.level, .normal)
        XCTAssertFalse(window.hidesOnDeactivate)
        XCTAssertEqual(window.collectionBehavior, [.managed, .moveToActiveSpace])
        XCTAssertFalse(window.collectionBehavior.contains(.canJoinAllSpaces))
        XCTAssertFalse(
            window.collectionBehavior.contains(.fullScreenAuxiliary),
            "an auxiliary window would float over a full-screen browser")
    }

    /// The always-on-top panel is the one deliberate floating window; the
    /// settings must not share its layer.
    func testSettingsLevelIsBelowThePanelOverlayLevel() {
        XCTAssertLessThan(
            SettingsWindowController.windowLevel.rawValue,
            PanelController.windowLevel(for: .overlay).rawValue)
    }
}
