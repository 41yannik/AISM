import AppKit
import SwiftUI
import UniformTypeIdentifiers
import AppCore
import UIModel

@MainActor
final class DiagnosticsWindowController: NSObject, NSWindowDelegate {
    private let model: AppModel
    private var window: NSWindow?
    private var presence = ReusableWindowPresence()
    private let present: @MainActor (NSWindow) -> Void

    init(
        model: AppModel,
        present: (@MainActor (NSWindow) -> Void)? = nil
    ) {
        self.model = model
        // Resolved here, not as a default argument: Swift 6.0 (macOS 14 CI)
        // evaluates default arguments outside the main actor.
        self.present = present ?? { ReusableWindow.bringToFront($0) }
    }

    func show() {
        if window == nil {
            let actions = DiagnosticsActions(
                copy: { text in
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                },
                save: { [weak self] text in self?.save(text) })
            let hosting = NSHostingController(
                rootView: DiagnosticsView(model: model, actions: actions))
            let win = NSWindow(contentViewController: hosting)
            win.title = "AISessionMonitor Diagnose"
            win.styleMask = [.titled, .closable]
            win.isReleasedWhenClosed = false
            // Dark glass like the settings and the panel.
            GlassWindow.configure(win)
            win.collectionBehavior = ReusableWindow.collectionBehavior
            win.delegate = self
            window = win
        }
        guard let window else { return }
        // Centred only when it opens fresh; shown again while open it stays
        // where the user put it (operator feedback 2026-10-03).
        if presence.show() == .fresh { window.center() }
        present(window)
    }

    func windowWillClose(_ notification: Notification) {
        presence.didClose()
    }

    /// Writes the already redacted report wherever the user chooses. Nothing
    /// is written without that choice.
    private func save(_ text: String) {
        guard let window else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "AISM-Diagnosebericht.txt"
        panel.allowedContentTypes = [.plainText]
        panel.canCreateDirectories = true
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try Data(text.utf8).write(to: url, options: .atomic)
            } catch {
                NSAlert(error: error).beginSheetModal(for: window)
            }
        }
    }
}
