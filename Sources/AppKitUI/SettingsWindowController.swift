import AppKit
import SwiftUI
import AppCore
import UIModel

@MainActor
final class SettingsWindowController {
    private let model: SettingsModel
    private let accounts: AccountsModel
    private let ax: AXSettingsModel
    private let screenRecording: ScreenRecordingSettingsModel
    private let product: ProductIdentity
    private let stateURL: URL
    private let actions: SettingsActions
    private var window: NSWindow?
    private var lifecycleObservers: [NSObjectProtocol] = []
    private var handoff = SettingsVisibilityHandoff()
    private var presence = ReusableWindowPresence()
    /// Activates AISM and brings the window to the front; tests record it
    /// instead, so they never put a window on screen.
    private let present: @MainActor (NSWindow) -> Void
    /// The one settings window, for tests.
    var presentedWindow: NSWindow? { window }

    init(
        model: SettingsModel,
        accounts: AccountsModel,
        ax: AXSettingsModel,
        screenRecording: ScreenRecordingSettingsModel,
        product: ProductIdentity,
        stateURL: URL,
        actions: SettingsActions,
        present: (@MainActor (NSWindow) -> Void)? = nil
    ) {
        self.model = model
        self.accounts = accounts
        self.ax = ax
        self.screenRecording = screenRecording
        self.product = product
        self.stateURL = stateURL
        self.actions = actions
        // Resolved here, not as a default argument: Swift 6.0 (macOS 14 CI)
        // evaluates default arguments outside the main actor.
        self.present = present ?? { ReusableWindow.bringToFront($0) }
    }

    /// An ordinary window, never floating: a browser sign-in opened from here
    /// must be able to cover it.
    static let windowLevel: NSWindow.Level = .normal

    /// Normal level, and moved to the current Space when shown instead of
    /// pulling the user to the Space it was left on.
    static func configureLayering(of window: NSWindow) {
        window.level = windowLevel
        window.hidesOnDeactivate = false
        window.collectionBehavior = ReusableWindow.collectionBehavior
    }

    func show() {
        if window == nil {
            let hosting = NSHostingController(
                rootView: SettingsView(
                    model: model, accounts: accounts, loginStart: model.loginStart,
                    ax: ax, screenRecording: screenRecording, product: product,
                    stateURL: stateURL, actions: actions))
            // The page title becomes the window title and the page's toolbar
            // items join the window toolbar, as in System Settings.
            hosting.sceneBridgingOptions = [.title, .toolbars]
            let win = NSWindow(contentViewController: hosting)
            win.title = "Einstellungen"
            win.styleMask = [
                .titled, .closable, .miniaturizable, .resizable,
                .fullSizeContentView,
            ]
            win.toolbarStyle = .unified
            win.isReleasedWhenClosed = false
            GlassWindow.configure(win)
            Self.configureLayering(of: win)
            win.setContentSize(
                NSSize(
                    width: SettingsWindowLayout.windowWidth,
                    height: SettingsWindowLayout.windowHeight))
            win.contentMinSize = NSSize(
                width: SettingsWindowLayout.minimumWidth,
                height: SettingsWindowLayout.minimumHeight)
            win.setFrameAutosaveName("AISMSettingsWindow.v2")
            attachLifecycle(to: win)
            window = win
            win.center()
        }
        // Exactly one window. Shown again while open (behind other windows,
        // minimised, on another Space or hidden for a browser hand-off) it
        // comes back on the page the user left; only an explicit request
        // switches the page (operator feedback 2026-10-03).
        let opening = presence.show()
        handoff.userChoseVisibility()
        model.prepareForOpening(windowIsOpen: opening == .alreadyOpen)
        if model.requestedPane == .providers {
            accounts.surfaceDidOpen("settings.providers")
        }
        model.refresh()
        screenRecording.refresh()
        if let window { present(window) }
    }

    /// Orders the window out for a browser hand-off. Not a close: the window,
    /// its sheet and the running sign-in state stay alive.
    func hideForBrowserHandoff() {
        guard let window, handoff.hide(isVisible: window.isVisible) else { return }
        window.orderOut(nil)
    }

    /// Brings the window back after the hand-off ended, without activating
    /// AISM and without taking key focus.
    func restoreAfterBrowserHandoff() {
        guard let window, handoff.restore() else { return }
        window.orderFront(nil)
    }

    /// The window is reused, not rebuilt, so it has to follow the world while
    /// it stays open: a change made in System Settings or by a background
    /// repair shows up when the user comes back to the window, and feedback
    /// from this visit does not survive into the next one.
    func attachLifecycle(to window: NSWindow) {
        lifecycleObservers.forEach(NotificationCenter.default.removeObserver)
        let center = NotificationCenter.default
        lifecycleObservers = [
            center.addObserver(
                forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.model.refresh()
                    self?.screenRecording.refresh()
                    self?.accounts.refreshIfOpen()
                }
            },
            // A login that opens no browser page would otherwise keep the
            // window hidden until it ends: coming back to AISM brings it back,
            // with the running sign-in and its Abbrechen button. Also refreshes
            // open provider surfaces immediately after Terminal sign-ins.
            center.addObserver(
                forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.restoreAfterBrowserHandoff()
                    self?.accounts.refreshIfOpen()
                }
            },
            center.addObserver(
                forName: NSWindow.willCloseNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.presence.didClose()
                    self?.handoff.userChoseVisibility()
                    self?.model.clearTransientFeedback()
                    // Reused NSWindow (`isReleasedWhenClosed = false`) does not
                    // always fire SwiftUI `onDisappear`; release the providers
                    // surface explicitly so polling stops on close (ADR-021 §4).
                    self?.accounts.surfaceDidClose("settings.providers")
                    if self?.accounts.hasOpenSurface == false {
                        self?.accounts.clearTransientFeedback()
                    }
                }
            },
        ]
    }
}
