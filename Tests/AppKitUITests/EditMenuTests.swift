import XCTest
import AppKit
@testable import AppKitUI

/// Pins the editing shortcuts an accessory app only gets through its main
/// menu. Losing one of these silently brings back "⌘V does nothing" in the
/// API key field.
@MainActor
final class EditMenuTests: XCTestCase {

    private func editItems() throws -> [NSMenuItem] {
        let main = EditMenu.makeMainMenu()
        let edit = try XCTUnwrap(main.items.first { $0.submenu?.title == "Bearbeiten" }?.submenu)
        return edit.items.filter { !$0.isSeparatorItem }
    }

    func testEditMenuCarriesTheStandardShortcutsForTheFirstResponder() throws {
        let shortcuts = try editItems().map { item in
            "\(item.keyEquivalentModifierMask.contains(.shift) ? "⇧" : "")⌘\(item.keyEquivalent) "
                + NSStringFromSelector(try XCTUnwrap(item.action))
        }
        XCTAssertEqual(
            shortcuts,
            [
                "⌘z undo:", "⇧⌘z redo:", "⌘x cut:", "⌘c copy:", "⌘v paste:", "⌘a selectAll:",
            ])
        // nil target: AppKit routes each item to whichever field has focus.
        XCTAssertTrue(try editItems().allSatisfy { $0.target == nil })
    }

    func testEditMenuIsNotTheApplicationMenuSlot() {
        // AppKit swallows the first top-level item as the app menu, so the
        // Edit submenu must never sit there.
        let main = EditMenu.makeMainMenu()
        XCTAssertGreaterThanOrEqual(main.items.count, 2)
        XCTAssertNil(main.items.first?.submenu)
    }

    func testInstallSetsTheMainMenu() {
        let app = NSApplication.shared
        let previous = app.mainMenu
        defer { app.mainMenu = previous }
        EditMenu.install(on: app)
        XCTAssertNotNil(app.mainMenu?.items.first { $0.submenu?.title == "Bearbeiten" })
    }

    func testKeyEquivalentResolvesToPasteInTheMenu() throws {
        let main = EditMenu.makeMainMenu()
        let edit = try XCTUnwrap(main.items.last?.submenu)
        let paste = try XCTUnwrap(edit.items.first { $0.keyEquivalent == "v" })
        XCTAssertEqual(paste.keyEquivalentModifierMask, [.command])
        XCTAssertEqual(paste.action, #selector(NSText.paste(_:)))
    }
}
