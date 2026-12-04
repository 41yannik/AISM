import AppKit
import Combine
import AppCore
import UIModel

/// Owns the NSStatusItem: primary click toggles the panel, right/control click
/// shows a menu (Alle als gesehen markieren, Einstellungen, Diagnose, Quit).
/// The visual identity is deliberately constant: session signals live only in
/// the opened monitor panel. VoiceOver still receives the live summary.
@MainActor
public final class StatusItemController: NSObject {
    let statusItem: NSStatusItem
    private let onToggle: () -> Void
    let menu: NSMenu
    /// How the secondary-click menu opens. `NSMenu.popUp` runs a modal
    /// tracking loop, so tests replace it with a spy.
    var presentMenu: (NSMenu, NSStatusBarButton) -> Void = { menu, button in
        menu.popUp(
            positioning: nil,
            at: NSPoint(x: 0, y: button.bounds.height + 4),
            in: button)
    }
    private var cancellable: AnyCancellable?

    public init(
        model: AppModel,
        onToggle: @escaping () -> Void,
        onQuit: @escaping () -> Void,
        onDiagnostics: @escaping () -> Void,
        onMarkAllSeen: @escaping () -> Void,
        onSettings: @escaping () -> Void,
        onCheckForUpdates: @escaping () -> Void = {},
        statusBar: NSStatusBar = .system
    ) {
        self.onToggle = onToggle
        // Variable, not square: the item takes exactly the glyph's width
        // (`glyphSize`) instead of a fixed square slot, which once cut off the
        // monitor's sides. A variable item takes the width of whichever image
        // the button shows, the monitor or the narrower blind-state symbol.
        self.statusItem = statusBar.statusItem(withLength: NSStatusItem.variableLength)
        self.menu = NSMenu()
        super.init()

        let markSeenItem = NSMenuItem(
            title: "Alle als gesehen markieren",
            action: #selector(markAllSeenClicked), keyEquivalent: "")
        markSeenItem.target = self
        menu.addItem(markSeenItem)
        menu.addItem(.separator())
        let settingsItem = NSMenuItem(title: "Einstellungen…", action: #selector(settingsClicked), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)
        // The read-only diagnostics report is a support tool, not something a
        // user is asked to act on (operator decision 2026-10-01): it appears
        // in place of "Einstellungen…" only while Option is held.
        let diagnosticsItem = NSMenuItem(
            title: "Diagnosebericht (Support)…",
            action: #selector(diagnosticsClicked), keyEquivalent: ",")
        diagnosticsItem.keyEquivalentModifierMask = [.command, .option]
        diagnosticsItem.isAlternate = true
        diagnosticsItem.target = self
        menu.addItem(diagnosticsItem)
        let updateItem = NSMenuItem(
            title: "Nach Updates suchen …",
            action: #selector(checkForUpdatesClicked), keyEquivalent: "")
        updateItem.target = self
        menu.addItem(updateItem)
        menu.addItem(.separator())
        let quitItem = NSMenuItem(title: "AISessionMonitor beenden", action: #selector(quitClicked), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        self.onDiagnostics = onDiagnostics
        self.onQuit = onQuit
        self.onMarkAllSeen = onMarkAllSeen
        self.onSettings = onSettings
        self.onCheckForUpdates = onCheckForUpdates

        if let button = statusItem.button {
            button.target = self
            button.action = #selector(buttonClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            // Proportional and never up: should the bar ever be shorter than
            // the glyph, the monitor shrinks as a whole instead of being
            // cropped (`.scaleNone`, the button's default) or stretched.
            button.imageScaling = .scaleProportionallyDown
        }
        render(model.statusItem)
        cancellable = model.$statusItem
            .removeDuplicates()  // StatusItemModel is Equatable: skip no-op renders
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.render($0) }

    }

    private var onDiagnostics: (() -> Void)?
    private var onQuit: (() -> Void)?
    private var onMarkAllSeen: (() -> Void)?
    private var onSettings: (() -> Void)?
    private var onCheckForUpdates: (() -> Void)?

    func render(_ model: StatusItemModel) {
        guard let button = statusItem.button else { return }
        button.title = ""
        button.image = SessionMonitorIconRenderer.image(trackingIsDead: model.trackingIsDead)
        button.imagePosition = .imageOnly
        button.contentTintColor = model.trackingIsDead ? .systemOrange : nil
        button.toolTip =
            model.trackingIsDead
            ? "AI Session Monitor: Tracking gestört, im Panel prüfen"
            : "AI Session Monitor: \(model.accessibleLabel)"
        button.setAccessibilityLabel("AI Session Monitor, \(model.accessibleLabel)")
    }

    @objc private func buttonClicked() {
        handleClick(NSApp.currentEvent)
    }

    func handleClick(_ event: NSEvent?) {
        let isSecondary =
            event?.type == .rightMouseUp
            || (event?.modifierFlags.contains(.control) ?? false)
        if isSecondary, let button = statusItem.button {
            presentMenu(menu, button)
        } else {
            onToggle()
        }
    }

    @objc private func diagnosticsClicked() { onDiagnostics?() }
    @objc private func quitClicked() { onQuit?() }
    @objc private func markAllSeenClicked() { onMarkAllSeen?() }
    @objc private func settingsClicked() { onSettings?() }
    @objc private func checkForUpdatesClicked() { onCheckForUpdates?() }
}
