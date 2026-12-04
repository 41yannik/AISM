import AppKit

/// The invisible main menu that carries the standard editing shortcuts.
///
/// An accessory app shows no menu bar of its own, but AppKit still resolves
/// ⌘V, ⌘C, ⌘X, ⌘A and ⌘Z through `NSApp.mainMenu`. Without one, a text field
/// in Settings accepts typing only: pasting an API key with ⌘V did nothing.
/// The items target the first responder (nil target), so each field decides
/// for itself; a secure field still refuses copy and cut.
@MainActor
enum EditMenu {

    /// Builds the main menu with one Edit submenu. Pure, so the shortcut
    /// inventory is testable without installing anything.
    static func makeMainMenu() -> NSMenu {
        let edit = NSMenu(title: "Bearbeiten")
        edit.addItem(item("Widerrufen", Selector(("undo:")), "z"))
        let redo = item("Wiederholen", Selector(("redo:")), "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(redo)
        edit.addItem(.separator())
        edit.addItem(item("Ausschneiden", #selector(NSText.cut(_:)), "x"))
        edit.addItem(item("Kopieren", #selector(NSText.copy(_:)), "c"))
        edit.addItem(item("Einsetzen", #selector(NSText.paste(_:)), "v"))
        edit.addItem(item("Alles auswählen", #selector(NSText.selectAll(_:)), "a"))

        let editItem = NSMenuItem(title: "Bearbeiten", action: nil, keyEquivalent: "")
        editItem.submenu = edit
        let main = NSMenu(title: "")
        // AppKit treats the first top-level item as the application menu.
        main.addItem(NSMenuItem(title: "AISessionMonitor", action: nil, keyEquivalent: ""))
        main.addItem(editItem)
        return main
    }

    /// Installs the menu once, before the run loop starts.
    static func install(on app: NSApplication) {
        app.mainMenu = makeMainMenu()
    }

    private static func item(_ title: String, _ action: Selector, _ key: String) -> NSMenuItem {
        NSMenuItem(title: title, action: action, keyEquivalent: key)
    }
}
