import AppKit
import SwiftUI
import CoreGraphics
import Foundation
import Combine
import AppCore
import UIModel

/// Actions the panel can trigger; injected so the view stays free of window
/// and installer knowledge.
struct PanelActions {
    var openSettings: () -> Void
    /// Settings on the provider page (usage overview footer).
    var openProviderSettings: () -> Void = {}
    var navigate: (String) -> Void
    var markSeen: (String) -> Void
    var performNavigationRemedy: (NavigationRemedy) -> Void = { _ in }
    var openAccessibilitySettings: () -> Void
    /// Brings the app the user came from back to the front after a jump.
    var returnToOrigin: () -> Void = {}
}

@MainActor
final class PanelChromeModel: ObservableObject {
    @Published private(set) var presentationMode: PanelPresentationMode = .compact
    /// Gates the signal buttons' breathing animation.
    ///
    /// SwiftUI keeps driving a `repeatForever` animation in a hosting view
    /// whose window is merely hidden. Measured on the reference machine, that
    /// cost 11.3 % of a core around the clock; with the animation gated it is
    /// 0.29 %. Nobody can see a hidden panel breathe, so this costs nothing
    /// visually.
    @Published fileprivate(set) var isVisible = false
    /// The only published hover truth. Card highlight and detail-window
    /// ownership are both derived from this row identifier.
    @Published private(set) var hoveredRowID: String?
    /// Settings › Allgemein › "Nutzungslimits im Panel".
    @Published fileprivate(set) var showsUsageButton = true
    /// Mirrors the user's setting; the root view hands it to every signal.
    @Published private(set) var signalPresentation: SignalPresentation = .dot
    /// Installed by `PanelController`; the control inventory tests install
    /// spies instead, so a header button's effect on the mode is observable
    /// without a real panel.
    var onHide: (() -> Void)?
    var onSetMode: ((PanelPresentationMode) -> Void)?

    func hide() { onHide?() }
    func expand() { onSetMode?(.board) }
    func showUsage() { onSetMode?(.usage) }
    func collapse() { onSetMode?(.compact) }
    func setVisible(_ visible: Bool) {
        hoveredRowID = nil
        isVisible = visible
    }
    func setPresentationMode(_ mode: PanelPresentationMode) {
        hoveredRowID = nil
        presentationMode = mode
    }
    func setHoveredRowID(_ rowID: String?) { hoveredRowID = rowID }
    func setSignalPresentation(_ presentation: SignalPresentation) {
        signalPresentation = presentation
    }
}

/// Owns the non-activating panel. Compact width matches the signal count;
/// board mode uses a fixed size. Always floats above other windows.
@MainActor
final class PanelController {
    private let model: AppModel
    private let positionURL: URL
    let panel: NSPanel
    private let accessoryPanel: NSPanel
    let chrome: PanelChromeModel
    private let actions: PanelActions
    private var localEscapeMonitor: Any?
    private var hoverRearmObservers: [NSObjectProtocol] = []
    private var moveObserver: NSObjectProtocol?
    private var resizeObserver: NSObjectProtocol?
    private var screenObserver: NSObjectProtocol?
    private var refreshTimer: Timer?
    private var railGeometryCancellable: AnyCancellable?
    private var railResizeScheduled = false
    /// Compact-rail resizes that actually changed the frame. Read by tests to
    /// prove one model update moves the window once, not through a detour.
    private(set) var railResizeCount = 0
    private var accountsCancellable: AnyCancellable?
    private let accounts: AccountsModel
    /// Live detail refresh for the open hover card (row content changes at 1 Hz).
    private var hoverRowsCancellable: AnyCancellable?
    /// Re-evaluate card vs toast/return overlay without waiting for a rows tick.
    private var hoverOverlayCancellables = Set<AnyCancellable>()
    private var signalPresentationCancellable: AnyCancellable?
    private var hoverCoordinator: HoverCardCoordinator?
    private var currentAccessoryContent: PanelAccessoryContent?
    private(set) var isShown = false
    /// Where the compact rail sat before it expanded, so collapsing puts it
    /// back exactly there.
    ///
    /// The board's own frame cannot answer that. Expanding moves both of the
    /// window's edges, so the screen edge `PanelPlacement` anchors to can flip
    /// (a rail just right of centre expands into a board whose left edge is now
    /// the nearer one), and a board that had to be clamped to stay on screen has
    /// lost the original position outright. Measured against the real placement
    /// math, those two drift the rail 670 pt left and 482 pt up — the "jumps to
    /// the top left" this remembers its way out of.
    ///
    /// Dropped as soon as the position stops being the user's last word on it:
    /// on hide, and when the board is dragged somewhere new.
    private var frameBeforeExpand: NSRect?
    /// Depth of nested `setFrameProgrammatically` calls. An animated
    /// `setFrame` pumps the run loop, so a session-count resize can start
    /// while a mode change is still folding; a plain Bool would be reset by
    /// the inner call while the outer animation still runs.
    private var programmaticMoveDepth = 0
    /// True while any `setFrameProgrammatically` is inside `NSWindow.setFrame`,
    /// so the move observer can tell our own resize from a drag by the user.
    private var isMovingProgrammatically: Bool { programmaticMoveDepth > 0 }

    init(
        model: AppModel, accounts: AccountsModel, positionURL: URL, actions: PanelActions,
        settings: SettingsModel? = nil
    ) {
        self.model = model
        self.accounts = accounts
        self.positionURL = positionURL
        self.actions = actions
        let chromeModel = PanelChromeModel()
        self.chrome = chromeModel
        panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: Self.initialSize),
            styleMask: [.nonactivatingPanel],
            backing: .buffered, defer: true)
        accessoryPanel = Self.makeAccessoryPanel()
        configurePanel()
        applyAlwaysOnTop()
        panel.addChildWindow(accessoryPanel, ordered: .above)
        let hoverCoordinator = HoverCardCoordinator(
            environment: .init(
                railFrame: { [panel] in panel.frame },
                rows: { [weak self] in self?.model.rows ?? [] },
                presentationMode: { [chrome] in chrome.presentationMode },
                isPanelShown: { [weak self] in self?.isShown ?? false },
                overlayBlocksCard: { [weak self] in
                    guard let self else { return true }
                    return PanelHoverPolicy.hoverBlockedByChromeOverlay(
                        hasNavigationFeedback: self.model.navigationFeedback != nil,
                        hasPendingReturn: self.model.pendingReturn != nil)
                },
                isRailAnimating: { [weak self] in self?.isMovingProgrammatically ?? false }))
        hoverCoordinator.onHoveredRowIDChanged = { [chrome, weak self] rowID in
            chrome.setHoveredRowID(rowID)
            // A dot must not move under the cursor: the rail order freezes
            // while a dot (or its card) owns the hover.
            self?.model.setPointerOverRailDot(rowID != nil)
        }
        self.hoverCoordinator = hoverCoordinator
        let hosting = NSHostingView(
            rootView: PanelRootView(
                model: model, accounts: accounts, chrome: chrome, actions: actions,
                onHoverChanged: { [weak self] row, sourceID, isInside in
                    MainActor.assumeIsolated {
                        self?.hoverCoordinator?.handleHover(
                            row: row, sourceID: sourceID, isInside: isInside)
                    }
                }))
        PanelController.configureAsPanelContent(hosting)
        panel.contentView = hosting
        signalPresentationCancellable = settings?.$signalPresentation
            .removeDuplicates()
            .sink { [chrome, hoverCoordinator] presentation in
                chrome.setSignalPresentation(presentation)
                hoverCoordinator.infoWindow.signalPresentation = presentation
            }

        chrome.onHide = { [weak self] in self?.hide() }
        chrome.onSetMode = { [weak self] mode in self?.setPresentationMode(mode) }
        moveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification, object: panel, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.savePosition()
                self.positionAccessoryPanel()
                // A board the user dragged somewhere is a deliberate new
                // position. Collapsing must leave it there rather than
                // teleport the rail back to where it happened to start.
                if !self.isMovingProgrammatically { self.frameBeforeExpand = nil }
                // An open card follows the rail within the same turn; a
                // programmatic move is re-presented when its call returns.
                if !self.isMovingProgrammatically {
                    self.hoverCoordinator?.railFrameDidChange(trigger: "railMoved")
                }
            }
        }
        resizeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResizeNotification, object: panel, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isMovingProgrammatically else { return }
                self.hoverCoordinator?.railFrameDidChange(trigger: "railResized")
            }
        }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.hoverCoordinator?.railFrameDidChange(trigger: "screenParametersChanged")
            }
        }
        // Principal geometry follows the session count and, with no sessions,
        // the empty state: "Keine Sessions" sits in the rail's own box, a
        // problem state needs the card. AppModel publishes `rows` and only
        // then recomputes `emptyState`, so reacting to each publisher would
        // resize twice for one update (6 sessions -> 0 with hooks missing:
        // 172 -> 154 -> 270). Either change only marks the geometry dirty;
        // `scheduleRailResize` resizes once, on the next main-queue turn, from
        // the model's settled values.
        let countChanged: AnyPublisher<Void, Never> = model.$rows
            .map { (rows: [SessionRowModel]) -> Int in rows.count }
            .removeDuplicates()
            .map { (_: Int) -> Void in () }
            .eraseToAnyPublisher()
        let emptyStateChanged: AnyPublisher<Void, Never> = model.$emptyState
            .removeDuplicates()
            .map { (_: EmptyStateKind?) -> Void in () }
            .eraseToAnyPublisher()
        railGeometryCancellable =
            countChanged
            .merge(with: emptyStateChanged)
            .sink { [weak self] in
                MainActor.assumeIsolated { self?.scheduleRailResize() }
            }
        // The usage overview is sized to its cards, and accounts arrive after
        // the window opened (sign-in checks and quotas are asynchronous).
        accountsCancellable = accounts.$accounts
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.isShown,
                        self.chrome.presentationMode == .usage
                    else { return }
                    self.resizeUsageOverview()
                }
            }
        // While a chip is hovered, push fresh projected detail into the open
        // card without re-placing it (duration and status tick every second).
        hoverRowsCancellable = model.$rows
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.hoverCoordinator?.refresh(trigger: "rowsRefresh")
                    self?.updateAccessoryPanel()
                }
            }
        // Toast/return clear without a rows change: re-show or keep suppressed.
        model.$navigationFeedback
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.hoverCoordinator?.refresh(trigger: "overlayChanged")
                    self.updateAccessoryPanel()
                }
            }
            .store(in: &hoverOverlayCancellables)
        model.$pendingReturn
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.hoverCoordinator?.refresh(trigger: "overlayChanged")
                    self.updateAccessoryPanel()
                }
            }
            .store(in: &hoverOverlayCancellables)
        model.$emptyState
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.updateAccessoryPanel() }
            }
            .store(in: &hoverOverlayCancellables)
    }

    deinit {
        if let moveObserver { NotificationCenter.default.removeObserver(moveObserver) }
        if let resizeObserver { NotificationCenter.default.removeObserver(resizeObserver) }
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        if let localEscapeMonitor { NSEvent.removeMonitor(localEscapeMonitor) }
        uninstallHoverRearmObservers(&hoverRearmObservers)
        refreshTimer?.invalidate()
    }

    private func configurePanel() {
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.hasShadow = true
        panel.backgroundColor = .clear
        panel.animationBehavior = .utilityWindow
        lockSize(to: Self.initialSize)
    }

    /// The window exists before the model has delivered anything, so it
    /// starts as the empty rail (`noSessions`); `placePanel` sizes it for the
    /// real count and empty state on the first show.
    static let initialSize = HorizontalPanelLayout.emptyStateSize(for: .noSessions)

    /// Coalesces every geometry trigger of one model update into one resize.
    /// By the time the block runs, `@Published` willSet timing no longer
    /// matters: `rows` and `emptyState` both hold their final values.
    private func scheduleRailResize() {
        guard !railResizeScheduled else { return }
        railResizeScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.railResizeScheduled = false
                guard self.isShown,
                    self.chrome.presentationMode == .compact
                else { return }
                // With sessions the empty state is geometry-neutral (health is
                // drawn in the accessory panel); `size` ignores it then.
                self.resizePanel(
                    sessionCount: self.model.rows.count, emptyState: self.model.emptyState)
            }
        }
    }

    static func makeAccessoryPanel() -> NSPanel {
        let accessory = NSPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true)
        accessory.hidesOnDeactivate = false
        accessory.becomesKeyOnlyIfNeeded = false
        accessory.isMovable = false
        accessory.isReleasedWhenClosed = false
        accessory.isOpaque = false
        accessory.hasShadow = false
        accessory.backgroundColor = .clear
        accessory.animationBehavior = .utilityWindow
        return accessory
    }

    func toggle() {
        isShown ? hide() : show()
    }

    func show() {
        clearHoverSession()
        Task { await model.refreshHealth(force: true) }
        chrome.setPresentationMode(PanelPresentationPolicy.modeAfterHide)
        placePanel()
        panel.orderFrontRegardless()
        isShown = true
        chrome.setVisible(true)
        updateAccessoryPanel()
        startRefreshTimer()
        installEscapeMonitors()
        installHoverRearmObservers()
        if PanelHoverPolicy.shouldRearmTracking(after: .panelShown) {
            rearmHoverTracking()
        }
    }

    func hide() {
        clearHoverSession()
        hoverCoordinator?.close()
        accessoryPanel.orderOut(nil)
        panel.orderOut(nil)
        isShown = false
        // Hiding drops the board, and the next show places the panel from the
        // position on disk. A remembered pre-expand frame would outlive the
        // session it belonged to.
        frameBeforeExpand = nil
        chrome.setVisible(false)
        chrome.setPresentationMode(PanelPresentationPolicy.modeAfterHide)
        stopRefreshTimer()
        removeEscapeMonitors()
        removeHoverRearmObservers()
    }

    func setPresentationMode(_ mode: PanelPresentationMode) {
        guard mode != chrome.presentationMode else { return }
        clearHoverSession()
        // Remember the rail only when leaving it; switching between board
        // and overview keeps the original anchor.
        if chrome.presentationMode == .compact {
            frameBeforeExpand = panel.frame
        }
        chrome.setPresentationMode(mode)
        applyPresentationSize(animate: isShown)
        updateAccessoryPanel()
        savePosition()
    }

    private func clearHoverSession() {
        hoverCoordinator?.clear()
        chrome.setHoveredRowID(nil)
    }

    /// Always above other windows and on every Space; no user toggle.
    private func applyAlwaysOnTop() {
        panel.level = Self.windowLevel(for: .overlay)
        panel.collectionBehavior = Self.collectionBehavior(for: .overlay)
        panel.isFloatingPanel = true
        accessoryPanel.level = Self.windowLevel(for: .overlay)
        accessoryPanel.collectionBehavior = Self.collectionBehavior(for: .overlay)
        accessoryPanel.isFloatingPanel = true
    }

    static func windowLevel(for mode: PanelLayerMode) -> NSWindow.Level {
        mode == .overlay ? .floating : .normal
    }

    static func collectionBehavior(for mode: PanelLayerMode) -> NSWindow.CollectionBehavior {
        switch mode {
        case .overlay: return [.canJoinAllSpaces, .fullScreenAuxiliary]
        case .currentDesktop: return [.managed]
        }
    }

    static var dismissesOnOutsideClick: Bool { false }

    private func selectedAccessoryContent() -> PanelAccessoryContent? {
        let health = HorizontalPanelLayout.healthBanner(
            sessionCount: model.rows.count,
            emptyState: model.emptyState,
            otherProvidersDeliverEvidence: model.otherProvidersDeliverEvidence)
        return PanelAccessoryContent.select(
            feedback: model.navigationFeedback,
            returnOrigin: model.pendingReturn,
            health: health)
    }

    private func updateAccessoryPanel() {
        guard isShown, let content = selectedAccessoryContent() else {
            currentAccessoryContent = nil
            accessoryPanel.orderOut(nil)
            return
        }
        if currentAccessoryContent != content {
            currentAccessoryContent = content
            let hosting = NSHostingView(
                rootView: PanelAccessoryView(content: content, actions: actions))
            Self.configureAsPanelContent(hosting)
            accessoryPanel.contentView = hosting
        }
        positionAccessoryPanel()
        accessoryPanel.orderFrontRegardless()
    }

    private func positionAccessoryPanel() {
        guard isShown, let content = currentAccessoryContent else { return }
        let screens = currentScreenFrames()
        let fallback = fallbackScreen(screens)
        let center = NSPoint(x: panel.frame.midX, y: panel.frame.midY)
        let targetScreen =
            screens.first {
                NSMouseInRect(center, $0.visibleFrame, false)
            } ?? fallback
        var size = content.preferredSize
        size.width = min(size.width, targetScreen.visibleFrame.width)
        let frame = PanelAccessoryLayout.frame(
            principalFrame: panel.frame,
            accessorySize: size,
            visibleFrame: targetScreen.visibleFrame)
        accessoryPanel.setFrame(frame, display: isShown)
    }

    /// Settings › Allgemein › "Nutzungslimits im Panel". Leaving the overview
    /// when its button disappears, so no state is left without a way back.
    func setShowsUsageButton(_ shows: Bool) {
        chrome.showsUsageButton = shows
        if !shows, chrome.presentationMode == .usage { setPresentationMode(.compact) }
    }

    /// Settings › Allgemein › "Panelposition zurücksetzen": forgets the
    /// saved position and places the panel where a first launch would.
    func resetPosition() {
        try? FileManager.default.removeItem(at: positionURL)
        frameBeforeExpand = nil
        let screens = currentScreenFrames()
        let fallback = fallbackScreen(screens)
        let size = panel.frame.size
        let frame = PanelPlacement.resolve(
            saved: nil, screens: screens, fallback: fallback, panelSize: size)
        setFrameProgrammatically(frame, animate: isShown)
    }

    // MARK: Placement and sizing

    private func placePanel() {
        let screens = currentScreenFrames()
        let fallback = fallbackScreen(screens)
        let saved = loadPosition()
        let availableWidth = fallback.visibleFrame.width
        let availableHeight = fallback.visibleFrame.height
        let sessionCount = model.rows.count
        let targetSize = sizeForCurrentMode(
            sessionCount: sessionCount, availableWidth: availableWidth,
            availableHeight: availableHeight)
        lockSize(to: targetSize)
        let frame = PanelPlacement.resolve(
            saved: saved, screens: screens, fallback: fallback, panelSize: targetSize)
        setFrameProgrammatically(frame, animate: false)
    }

    private func applyPresentationSize(animate: Bool) {
        // Collapsing measures from where the rail was, not from wherever the
        // board ended up; see `frameBeforeExpand`. The screen is chosen from
        // that same anchor, so a board dragged onto another display does not
        // decide which screen the restored rail belongs to.
        let anchor =
            chrome.presentationMode == .compact
            ? (frameBeforeExpand ?? panel.frame)
            : panel.frame
        let screens = currentScreenFrames()
        let fallback = fallbackScreen(screens)
        let center = NSPoint(x: anchor.midX, y: anchor.midY)
        let targetScreen = screens.first { NSMouseInRect(center, $0.visibleFrame, false) } ?? fallback
        let availableWidth = targetScreen.visibleFrame.width
        let size = sizeForCurrentMode(
            sessionCount: model.rows.count, availableWidth: availableWidth,
            availableHeight: targetScreen.visibleFrame.height)
        lockSize(to: size)
        // Trailing edge pinned, so the controls the user just clicked stay put:
        // the board unfolds to the left and folds back to the right.
        let frame = PanelPlacement.modeChangeFrame(
            current: anchor, targetSize: size, visibleFrame: targetScreen.visibleFrame)
        setFrameProgrammatically(frame, animate: animate)
        if chrome.presentationMode == .compact { frameBeforeExpand = nil }
    }

    private func resizePanel(sessionCount count: Int, emptyState: EmptyStateKind?) {
        let screens = currentScreenFrames()
        let fallback = fallbackScreen(screens)
        let center = NSPoint(x: panel.frame.midX, y: panel.frame.midY)
        let targetScreen = screens.first { NSMouseInRect(center, $0.visibleFrame, false) } ?? fallback
        let size = PanelPresentationPolicy.size(
            for: .compact, sessionCount: count,
            availableWidth: targetScreen.visibleFrame.width, emptyState: emptyState)
        lockSize(to: size)
        guard panel.frame.size != size else { return }
        let frame = PanelPlacement.resizedFrame(
            current: panel.frame, targetSize: size, visibleFrame: targetScreen.visibleFrame)
        railResizeCount += 1
        setFrameProgrammatically(frame, animate: isShown)
        savePosition()
    }

    private func sizeForCurrentMode(
        sessionCount: Int, availableWidth: CGFloat,
        availableHeight: CGFloat = .greatestFiniteMagnitude
    ) -> NSSize {
        if chrome.presentationMode == .usage { return usageOverviewSize() }
        return PanelPresentationPolicy.size(
            for: chrome.presentationMode,
            sessionCount: sessionCount,
            availableWidth: availableWidth,
            availableHeight: availableHeight,
            emptyState: model.emptyState)
    }

    /// Height of the cards the overview will show, measured with the same
    /// view it renders, capped by `UsageOverviewLayout` at a screen share.
    private func usageOverviewSize() -> NSSize {
        let content = UsageOverviewContent.from(accounts.accounts)
        let measuring = NSHostingView(
            rootView: UsageOverviewBody(
                content: content, onSignInSettings: {}))
        let contentHeight = measuring.fittingSize.height
        let center = NSPoint(x: panel.frame.midX, y: panel.frame.midY)
        let screen =
            NSScreen.screens.first { NSMouseInRect(center, $0.visibleFrame, false) }
            ?? NSScreen.main
        return UsageOverviewLayout.size(
            contentHeight: contentHeight,
            availableHeight: screen?.visibleFrame.height ?? 800)
    }

    private func resizeUsageOverview() {
        let size = usageOverviewSize()
        guard panel.frame.size != size else { return }
        let screens = currentScreenFrames()
        let center = NSPoint(x: panel.frame.midX, y: panel.frame.midY)
        let targetScreen =
            screens.first { NSMouseInRect(center, $0.visibleFrame, false) }
            ?? fallbackScreen(screens)
        lockSize(to: size)
        let frame = PanelPlacement.resizedFrame(
            current: panel.frame, targetSize: size, visibleFrame: targetScreen.visibleFrame)
        setFrameProgrammatically(frame, animate: isShown)
    }

    private func lockSize(to size: NSSize) {
        panel.minSize = size
        panel.maxSize = size
        panel.contentMinSize = size
        panel.contentMaxSize = size
    }

    /// `setFrame` posts `didMoveNotification` synchronously (also while
    /// animating), so the flag is still set when the observer reads it and our
    /// own resizes are not mistaken for the user dragging the window.
    private func setFrameProgrammatically(_ frame: NSRect, animate: Bool) {
        programmaticMoveDepth += 1
        panel.setFrame(frame, display: isShown, animate: animate)
        positionAccessoryPanel()
        if isShown, PanelHoverPolicy.shouldRearmTracking(after: .panelResized) {
            rearmHoverTracking()
        }
        programmaticMoveDepth -= 1
        // `setFrame(animate: true)` returns only after the animation; hover
        // events processed meanwhile were deferred and are presented now
        // against the final frame. A nested call leaves that to the
        // outermost one, which knows the frame that actually stands.
        if programmaticMoveDepth == 0 {
            hoverCoordinator?.railFrameDidChange(
                trigger: animate ? "railAnimationEnded" : "railResized")
        }
    }

    func rearmHoverTracking() {
        guard isShown else { return }
        rearmTrackingViews(in: panel.contentView)
    }

    private func rearmTrackingViews(in view: NSView?) {
        guard let view else { return }
        if let tracking = view as? SessionChipHoverView.TrackingView {
            tracking.rearm()
        }
        for child in view.subviews { rearmTrackingViews(in: child) }
    }

    private func installHoverRearmObservers() {
        guard hoverRearmObservers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        hoverRearmObservers.append(
            center.addObserver(
                forName: NSWorkspace.didDeactivateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    guard PanelHoverPolicy.shouldRearmTracking(after: .appDeactivated) else { return }
                    self.rearmHoverTracking()
                }
            })
        hoverRearmObservers.append(
            center.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    guard PanelHoverPolicy.shouldRearmTracking(after: .spaceChanged) else { return }
                    self.rearmHoverTracking()
                }
            })
    }

    private func removeHoverRearmObservers() {
        uninstallHoverRearmObservers(&hoverRearmObservers)
    }

    private func currentScreenFrames() -> [ScreenFrame] {
        NSScreen.screens.compactMap { screen in
            guard let uuid = Self.uuid(for: screen) else { return nil }
            return ScreenFrame(id: uuid, visibleFrame: screen.visibleFrame)
        }
    }

    private func fallbackScreen(_ screens: [ScreenFrame]) -> ScreenFrame {
        let mouse = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }),
            let uuid = Self.uuid(for: screen)
        {
            return ScreenFrame(id: uuid, visibleFrame: screen.visibleFrame)
        }
        if let main = NSScreen.main, let uuid = Self.uuid(for: main) {
            return ScreenFrame(id: uuid, visibleFrame: main.visibleFrame)
        }
        return screens.first
            ?? ScreenFrame(
                id: "none", visibleFrame: NSRect(x: 0, y: 0, width: 1440, height: 900))
    }

    private static func uuid(for screen: NSScreen) -> String? {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        else { return nil }
        let displayID = CGDirectDisplayID(number.uint32Value)
        guard let cfUUID = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue()
        else { return nil }
        return CFUUIDCreateString(nil, cfUUID) as String
    }

    // MARK: Position persistence

    private func savePosition() {
        guard isShown else { return }
        let center = NSPoint(x: panel.frame.midX, y: panel.frame.midY)
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(center, $0.frame, false) }),
            let uuid = Self.uuid(for: screen)
        else { return }
        let position = PanelPosition(screenUUID: uuid, frame: panel.frame, userSized: false)
        if let data = try? JSONEncoder().encode(position) {
            try? data.write(to: positionURL, options: .atomic)
        }
    }

    /// Stops the hosting view from deriving its size from the SwiftUI content.
    static func configureAsPanelContent<Content: View>(_ hosting: NSHostingView<Content>) {
        hosting.sizingOptions = []
        hosting.autoresizingMask = [.width, .height]
    }

    private func loadPosition() -> PanelPosition? {
        guard let data = try? Data(contentsOf: positionURL) else { return nil }
        return try? JSONDecoder().decode(PanelPosition.self, from: data)
    }

    // MARK: Timer and explicit dismissal

    private func startRefreshTimer() {
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.model.refresh() }
        }
    }

    private func stopRefreshTimer() {
        refreshTimer?.invalidate()
        refreshTimer = nil
    }

    private func installEscapeMonitors() {
        guard localEscapeMonitor == nil else { return }
        localEscapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) {
            [weak self] event in
            guard Self.isEscape(keyCode: event.keyCode) else { return event }
            guard PanelChromePolicy.shouldHideOnEscape(eventIsLocal: true) else {
                return event
            }
            self?.hide()
            return nil
        }
    }

    private func removeEscapeMonitors() {
        if let localEscapeMonitor { NSEvent.removeMonitor(localEscapeMonitor) }
        localEscapeMonitor = nil
    }

    static func isEscape(keyCode: UInt16) -> Bool { keyCode == 53 }
}

/// Nonisolated so `deinit` can drop workspace observers without a MainActor hop.
private func uninstallHoverRearmObservers(_ observers: inout [NSObjectProtocol]) {
    let center = NSWorkspace.shared.notificationCenter
    for observer in observers {
        center.removeObserver(observer)
    }
    observers.removeAll()
}
