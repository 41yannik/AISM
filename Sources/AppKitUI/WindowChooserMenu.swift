import AppKit
import AppCore
import DomainCore

/// The manual window chooser for a match that stayed ambiguous.
///
/// A native menu, popped up where the user just clicked "Fenster auswählen":
/// it is keyboard-operable, closes itself, and needs no window state of its
/// own. Items show folder labels only, never window titles or paths. Nothing
/// is raised until an item is chosen, and then only that window.
@MainActor
enum WindowChooserMenu {

    /// Builds the menu. Pure, so the item inventory is testable without
    /// showing anything.
    static func make(
        options: [WindowChooserOption],
        onPick: @escaping (WindowToken) -> Void
    ) -> NSMenu {
        let menu = NSMenu(title: "Fenster auswählen")
        menu.autoenablesItems = false
        let header = NSMenuItem(title: "Fenster auswählen", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        for option in options {
            let item = PickItem(title: option.title, token: option.token, onPick: onPick)
            item.setAccessibilityIdentifier("panel.windowChooser.\(option.token.rawValue)")
            menu.addItem(item)
        }
        return menu
    }

    /// Shows the menu at the pointer, which is on the toast button the user
    /// just clicked.
    static func show(
        options: [WindowChooserOption],
        onPick: @escaping (WindowToken) -> Void
    ) {
        let menu = make(options: options, onPick: onPick)
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    /// Carries its own target so the menu needs no responder-chain action.
    final class PickItem: NSMenuItem {
        let token: WindowToken
        private let onPick: (WindowToken) -> Void

        init(title: String, token: WindowToken, onPick: @escaping (WindowToken) -> Void) {
            self.token = token
            self.onPick = onPick
            super.init(title: title, action: #selector(pick), keyEquivalent: "")
            target = self
            isEnabled = true
        }

        @available(*, unavailable)
        required init(coder: NSCoder) {
            fatalError("init(coder:) is not supported")
        }

        @objc private func pick() {
            onPick(token)
        }
    }
}
