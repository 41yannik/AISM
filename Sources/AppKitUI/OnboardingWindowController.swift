import AppKit
import SwiftUI
import AppCore
import UIModel

enum OnboardingWindowLayout {
    static let preferredContentSize = NSSize(width: 780, height: 640)
    /// 574, not 560: the tools page with all four status words explained and
    /// the consent declined needs a 460.5 pt form. Measured in the product's
    /// window (OnboardingFitTests): the view's minimum frame sits inside the
    /// safe area below the transparent 32 pt title bar, so at this minimum the
    /// window is 606 pt tall and the form viewport is 574 - 113 = 461 pt.
    static let minimumContentSize = NSSize(width: 720, height: 574)

    static func maximumContentSize(in visibleFrame: NSRect) -> NSSize {
        NSSize(
            width: floor(visibleFrame.width * 0.9),
            height: floor(visibleFrame.height * 0.9))
    }

    static func initialContentSize(in visibleFrame: NSRect) -> NSSize {
        let maximum = maximumContentSize(in: visibleFrame)
        return NSSize(
            width: min(preferredContentSize.width, maximum.width),
            height: min(preferredContentSize.height, maximum.height))
    }

    static func centeredOrigin(windowSize: NSSize, in visibleFrame: NSRect) -> NSPoint {
        NSPoint(
            x: visibleFrame.midX - windowSize.width / 2,
            y: visibleFrame.midY - windowSize.height / 2)
    }
}

@MainActor
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    private let model: SettingsModel
    private let accounts: AccountsModel
    private let ax: AXSettingsModel
    private let screenRecording: ScreenRecordingSettingsModel
    private let setup: OnboardingSetupModel
    private let signingStatus: AppSigningStatus
    private let actions: OnboardingActions
    private let onComplete: () -> Void
    private(set) var window: NSWindow?
    private var presence = ReusableWindowPresence()
    /// Activates AISM and brings the window to the front; tests record it
    /// instead, so they never put a window on screen.
    private let present: @MainActor (NSWindow) -> Void
    /// The one onboarding window, for tests.
    var presentedWindow: NSWindow? { window }

    init(
        model: SettingsModel,
        accounts: AccountsModel,
        ax: AXSettingsModel,
        screenRecording: ScreenRecordingSettingsModel,
        settingsStore: SettingsStore,
        selfTestService: any OnboardingSelfTesting,
        integration: any OnboardingIntegrationControlling,
        actions: OnboardingActions,
        onComplete: @escaping () -> Void,
        present: (@MainActor (NSWindow) -> Void)? = nil
    ) {
        // Resolved here, not as a default argument: Swift 6.0 (macOS 14 CI)
        // evaluates default arguments outside the main actor.
        self.present = present ?? { ReusableWindow.bringToFront($0) }
        self.model = model
        self.accounts = accounts
        self.ax = ax
        self.screenRecording = screenRecording
        self.setup = OnboardingSetupModel(
            settingsStore: settingsStore,
            selfTestService: selfTestService,
            integration: integration)
        self.signingStatus = AppSigningInspector.inspect()
        self.actions = actions
        self.onComplete = onComplete
    }

    func show() {
        if window == nil {
            let hosting = NSHostingController(
                rootView: OnboardingView(
                    setup: setup,
                    model: model,
                    loginStart: model.loginStart,
                    accounts: accounts,
                    ax: ax,
                    screenRecording: screenRecording,
                    signingStatus: signingStatus,
                    actions: actions,
                    onComplete: { [weak self] in
                        self?.onComplete()
                        self?.window?.close()
                    }))
            // Same dark glass window as the settings (operator decision 2026-10-03).
            let win = NSWindow(contentViewController: hosting)
            win.title = L10n.text("onboarding.window.title", default: "AISM einrichten")
            win.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            win.isReleasedWhenClosed = false
            GlassWindow.configure(win)
            win.collectionBehavior = ReusableWindow.collectionBehavior
            win.delegate = self
            window = win
        }

        guard let window else { return }
        // Sized and centred only when it opens fresh. Shown again while open,
        // it comes back where the user left it (operator feedback 2026-10-03).
        if presence.show() == .fresh { layOut(window) }

        model.refresh()
        ax.poll(notify: false)
        screenRecording.refresh()
        present(window)
    }

    func windowWillClose(_ notification: Notification) {
        presence.didClose()
    }

    private func layOut(_ window: NSWindow) {
        let screen = presentationScreen()
        let visible = screen.visibleFrame
        let maximum = OnboardingWindowLayout.maximumContentSize(in: visible)
        window.contentMaxSize = maximum
        window.contentMinSize = NSSize(
            width: min(OnboardingWindowLayout.minimumContentSize.width, maximum.width),
            height: min(OnboardingWindowLayout.minimumContentSize.height, maximum.height))
        window.setContentSize(OnboardingWindowLayout.initialContentSize(in: visible))
        let origin = OnboardingWindowLayout.centeredOrigin(
            windowSize: window.frame.size, in: visible)
        window.setFrameOrigin(origin)
    }

    private func presentationScreen() -> NSScreen {
        let pointer = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { NSMouseInRect(pointer, $0.frame, false) })
            ?? NSApp.keyWindow?.screen
            ?? NSApp.mainWindow?.screen
            ?? NSScreen.main
            ?? NSScreen.screens[0]
    }
}
