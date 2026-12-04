import XCTest
import AppKit
import SwiftUI
import AppCore
import Persistence
import InstallerKit
import DomainCore
import ServerKit
import SessionStoreKit
import UIModel
@testable import AppKitUI

/// State held only in memory: no state file, no socket, no provider home.
final class InMemoryStatePersistence: StatePersisting, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: MonitorState?
    func loadForWriter() -> MonitorState? { lock.lock(); defer { lock.unlock() }; return stored }
    func save(_ state: MonitorState) throws { lock.lock(); defer { lock.unlock() }; stored = state }
}

/// A persistence health a test can flip between refreshes.
final class MutablePersistenceHealth: @unchecked Sendable {
    var value: PersistenceHealth = .healthy(lastSuccessfulWrite: Date(timeIntervalSince1970: 500))
}

/// A clock a test can move forward between projections.
final class MutableClock: @unchecked Sendable {
    var now: Date
    init(_ now: Date) { self.now = now }
}

/// An app model with no sessions, no health inputs and no live services.
@MainActor
func makeFixtureAppModel() -> AppModel {
    AppModel(
        store: SessionStore(persistence: InMemoryStatePersistence(), flushInterval: 0),
        diagnostics: DiagnosticsInputs(
            socketPath: FileManager.default.temporaryDirectory
                .appendingPathComponent("aism-fixture-\(UUID().uuidString).sock").path,
            listening: { false },
            serverDiagnostics: { ServerDiagnostics() },
            accessibilityTrusted: { false },
            hooksInstalled: { false },
            hotkeyStatus: { .disabled }))
}

/// A position file nobody else reads; the caller removes it.
func temporaryPositionURL() -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("aism-panel-position-\(UUID().uuidString).json")
}

@MainActor
func makeFixturePanelController(positionURL: URL) -> PanelController {
    PanelController(
        model: makeFixtureAppModel(),
        accounts: makeOfflineAccountsModel(),
        positionURL: positionURL,
        actions: PanelActions(
            openSettings: {}, navigate: { _ in }, markSeen: { _ in },
            openAccessibilitySettings: {}))
}

/// Drives the real panel and window controllers through their lifecycle.
/// Windows are ordered front for real, then closed again in tearDown.
@MainActor
final class PanelControllerLifecycleTests: XCTestCase {
    private var positionURL: URL!
    private var panel: PanelController!
    private var windows: [NSWindow] = []

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        positionURL = temporaryPositionURL()
        panel = makeFixturePanelController(positionURL: positionURL)
    }

    override func tearDown() {
        panel?.hide()
        panel = nil
        for window in windows { window.close() }
        windows.removeAll()
        try? FileManager.default.removeItem(at: positionURL)
        super.tearDown()
    }

    // MARK: Panel

    func testStartsHiddenInCompactMode() {
        XCTAssertFalse(panel.isShown)
        XCTAssertFalse(panel.panel.isVisible)
        XCTAssertFalse(panel.chrome.isVisible)
        XCTAssertEqual(panel.chrome.presentationMode, .compact)
    }

    func testToggleShowsThenHides() {
        panel.toggle()
        XCTAssertTrue(panel.isShown)
        XCTAssertTrue(panel.panel.isVisible)
        XCTAssertTrue(panel.chrome.isVisible)
        XCTAssertEqual(panel.chrome.presentationMode, .compact)

        panel.toggle()
        XCTAssertFalse(panel.isShown)
        XCTAssertFalse(panel.panel.isVisible)
        XCTAssertFalse(panel.chrome.isVisible)
    }

    func testShowPlacesTheCompactRailAtItsLockedSize() {
        panel.show()
        XCTAssertTrue(panel.isShown)
        XCTAssertEqual(panel.panel.frame.size, panel.panel.minSize)
        XCTAssertEqual(panel.panel.minSize, panel.panel.maxSize)
        XCTAssertTrue(panel.panel.isFloatingPanel)
        XCTAssertEqual(panel.panel.level, .floating)
    }

    func testHideResetsTheModeForTheNextShow() {
        panel.show()
        panel.setPresentationMode(.board)
        XCTAssertEqual(panel.chrome.presentationMode, .board)
        panel.hide()
        XCTAssertEqual(panel.chrome.presentationMode, PanelPresentationPolicy.modeAfterHide)
        panel.show()
        XCTAssertEqual(panel.chrome.presentationMode, .compact)
    }

    func testUsageModeResizesAndHidingTheButtonLeavesIt() {
        panel.show()
        let compactSize = panel.panel.frame.size
        panel.setPresentationMode(.usage)
        XCTAssertEqual(panel.chrome.presentationMode, .usage)
        XCTAssertEqual(panel.panel.frame.size, panel.panel.minSize)
        XCTAssertNotEqual(panel.panel.frame.size, compactSize)

        panel.setShowsUsageButton(false)
        XCTAssertFalse(panel.chrome.showsUsageButton)
        XCTAssertEqual(panel.chrome.presentationMode, .compact)
        XCTAssertEqual(panel.panel.frame.size, compactSize)
    }

    // MARK: Empty-state geometry

    private func healthModel(
        store: SessionStore,
        persistence: MutablePersistenceHealth,
        hookStatus: HookInstaller.HookInstallationStatus,
        now: @escaping () -> Date = { Date() }
    ) -> AppModel {
        AppModel(
            store: store,
            diagnostics: DiagnosticsInputs(
                socketPath: FileManager.default.temporaryDirectory
                    .appendingPathComponent("aism-fixture-\(UUID().uuidString).sock").path,
                listening: { false },
                serverDiagnostics: { ServerDiagnostics() },
                accessibilityTrusted: { false },
                hooksInstalled: { false },
                hotkeyStatus: { .disabled }),
            health: HealthInputs(
                persistenceHealth: { persistence.value },
                hookStatus: { hookStatus },
                integrationStatus: { .matches },
                loginStartState: { .disabled }),
            now: now)
    }

    private func controller(for model: AppModel) -> PanelController {
        PanelController(
            model: model, accounts: makeOfflineAccountsModel(), positionURL: positionURL,
            actions: PanelActions(
                openSettings: {}, navigate: { _ in }, markSeen: { _ in },
                openAccessibilitySettings: {}))
    }

    /// The rail resizes on the next main-queue turn, so the test yields to it.
    private func waitUntil(
        _ what: String, timeout: TimeInterval = 5, _ predicate: () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !predicate() {
            guard Date() < deadline else { return XCTFail("timed out waiting for \(what)") }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    /// The finished resize: the frame has reached `size` and holds it.
    ///
    /// Only the frame is checked. The min == max lock `lockSize` writes is
    /// asserted synchronously in `testShowPlacesTheCompactRailAtItsLockedSize`;
    /// read back a run-loop turn later it is already 0 / .greatestFiniteMagnitude
    /// even straight after `show()`, before any resize from this path, so it
    /// cannot be asserted after an asynchronous wait.
    private func waitForSize(_ size: CGSize, _ what: String) async throws {
        try await waitUntil(what) { panel.panel.frame.size == size }
    }

    /// Lets any pending coalesced resize run, so "exactly one" is not just
    /// "the second one has not happened yet".
    private func settle() async throws {
        try await Task.sleep(nanoseconds: 200_000_000)
    }

    /// With no sessions the empty state picks the box: "Keine Sessions" sits
    /// in the rail's own size, a problem state needs the card. A health change
    /// that leaves the count at zero must therefore resize the window, and
    /// back again.
    func testAnEmptyStateChangeWithoutSessionsResizesThePanel() async throws {
        let health = MutablePersistenceHealth()
        let model = healthModel(
            store: SessionStore(persistence: InMemoryStatePersistence(), flushInterval: 0),
            persistence: health, hookStatus: .complete)
        panel = controller(for: model)
        await model.refreshHealth(force: true)
        XCTAssertEqual(model.emptyState, .noSessions)
        panel.show()
        let idle = HorizontalPanelLayout.emptyStateSize(for: .noSessions)
        XCTAssertEqual(panel.panel.frame.size, idle)

        health.value = .unavailable(issue: .permissionDenied)
        await model.refreshHealth(force: true)
        XCTAssertEqual(model.emptyState, .hostDegraded)
        XCTAssertTrue(model.rows.isEmpty)
        let card = HorizontalPanelLayout.emptyStateSize(for: .hostDegraded)
        XCTAssertNotEqual(card, idle)
        try await waitForSize(card, "the card")

        health.value = .healthy(lastSuccessfulWrite: Date(timeIntervalSince1970: 500))
        await model.refreshHealth(force: true)
        XCTAssertEqual(model.emptyState, .noSessions)
        try await waitForSize(idle, "the idle rail")
    }

    /// AppModel publishes `rows` before it recomputes `emptyState`. Six
    /// finished sessions retiring at once with hooks missing used to move the
    /// window twice, 172 -> 154 (rail, no cause yet) -> 270 x 96 (card). One
    /// model update must produce one resize, straight to the final box.
    func testSessionsLeavingIntoAProblemStateResizeOnceToTheCard() async throws {
        let base = Date(timeIntervalSince1970: 1_000)
        let clock = MutableClock(base)
        let store = SessionStore(
            persistence: InMemoryStatePersistence(), flushInterval: 0, now: { clock.now })
        let model = healthModel(
            store: store, persistence: MutablePersistenceHealth(), hookStatus: .missing,
            now: { clock.now })
        await model.start()
        addTeardownBlock { @MainActor in model.stop() }
        await model.refreshHealth(force: true)
        XCTAssertEqual(model.emptyState, .hooksMissing)

        for index in 0..<6 {
            let key = SessionKey(provider: "claude-code", providerSessionID: "s\(index)")
            await store.apply(sessionEvent(key, .userPromptSubmit, at: base))
            await store.apply(sessionEvent(key, .stop(windowFocused: false), at: base))
        }
        try await waitUntil("six rows") { model.rows.count == 6 }
        XCTAssertNil(model.emptyState, "hooksMissing stays quiet while rows are listed")

        panel = controller(for: model)
        panel.show()
        let six = HorizontalPanelLayout.size(sessionCount: 6, maximumWidth: 2_000)
        XCTAssertEqual(panel.panel.frame.size, six)
        try await settle()
        let before = panel.railResizeCount

        // One model update: every finished row passes its hide limit at once.
        clock.now = base.addingTimeInterval(61 * 60)
        model.refresh()
        XCTAssertTrue(model.rows.isEmpty)
        XCTAssertEqual(model.emptyState, .hooksMissing)

        let card = HorizontalPanelLayout.emptyStateSize(for: .hooksMissing)
        XCTAssertEqual(card, CGSize(width: 270, height: 96))
        try await waitForSize(card, "the card")
        try await settle()
        XCTAssertEqual(panel.railResizeCount - before, 1, "one update, one resize")
        XCTAssertEqual(panel.panel.frame.size, card)
    }

    private func sessionEvent(_ key: SessionKey, _ kind: EventKind, at time: Date) -> SessionEvent {
        SessionEvent(
            eventID: UUID().uuidString, schemaVersion: 1, source: .hook,
            observedAt: time, receivedAt: time,
            observation: SessionObservation(key: key, cwd: "/tmp/proj-\(key.providerSessionID)"),
            kind: kind)
    }

    func testChromeRequestsReachTheController() {
        panel.show()
        panel.chrome.showUsage()
        XCTAssertEqual(panel.chrome.presentationMode, .usage)
        panel.chrome.expand()
        XCTAssertEqual(panel.chrome.presentationMode, .board)
        panel.chrome.collapse()
        XCTAssertEqual(panel.chrome.presentationMode, .compact)
        panel.chrome.hide()
        XCTAssertFalse(panel.isShown)
    }

    func testResetPositionForgetsTheDraggedPositionAndStaysOnScreen() throws {
        let screen = try XCTUnwrap(NSScreen.screens.first, "panel placement needs a screen")
        panel.show()
        let placed = panel.panel.frame
        // The user drags the rail somewhere else; the move is saved.
        let dragged = NSPoint(
            x: screen.visibleFrame.minX + 37,
            y: screen.visibleFrame.minY + 41)
        XCTAssertNotEqual(placed.origin, dragged)
        panel.panel.setFrameOrigin(dragged)
        XCTAssertEqual(try savedPosition()?.frame.origin, dragged)

        panel.resetPosition()
        let frame = panel.panel.frame
        XCTAssertNotEqual(frame.origin, dragged)
        XCTAssertTrue(
            NSScreen.screens.contains { $0.visibleFrame.contains(frame) },
            "reset frame \(frame) lies outside every visible frame")
        // The dragged position is gone from disk: the file is either removed
        // or, because the shown panel moved, holds the reset frame.
        if let saved = try savedPosition() {
            XCTAssertEqual(saved.frame, frame)
        }
    }

    private func savedPosition() throws -> PanelPosition? {
        guard FileManager.default.fileExists(atPath: positionURL.path) else { return nil }
        return try JSONDecoder().decode(PanelPosition.self, from: Data(contentsOf: positionURL))
    }

    func testHiddenPanelWritesNoPosition() {
        panel.setPresentationMode(.board)
        panel.resetPosition()
        XCTAssertFalse(FileManager.default.fileExists(atPath: positionURL.path))
        XCTAssertFalse(panel.isShown)
        XCTAssertFalse(panel.panel.isVisible)
    }

    // MARK: Onboarding window

    func testOnboardingShowCreatesOneWindowAndIsIdempotent() throws {
        let fixture = OnboardingFixture(step: .welcome)
        let controller = OnboardingWindowController(
            model: fixture.model, accounts: fixture.accounts, ax: fixture.ax,
            screenRecording: fixture.screenRecording,
            settingsStore: fixture.store,
            selfTestService: OnboardingFixture.SelfTest(passed: true),
            integration: fixture.integration,
            actions: OnboardingActions(),
            onComplete: {})
        XCTAssertNil(controller.window)
        let before = visibleWindows { $0.contentViewController is NSHostingController<OnboardingView> }

        controller.show()
        let window = try XCTUnwrap(controller.window)
        windows.append(window)
        XCTAssertTrue(window.isVisible)
        XCTAssertEqual(window.title, L10n.text("onboarding.window.title", default: "AISM einrichten"))
        XCTAssertFalse(window.isReleasedWhenClosed)

        controller.show()
        XCTAssertTrue(controller.window === window)
        let after = visibleWindows { $0.contentViewController is NSHostingController<OnboardingView> }
        XCTAssertEqual(after - before, 1)
    }

    // MARK: Diagnostics window

    func testDiagnosticsShowCreatesOneWindowAndIsIdempotent() {
        let controller = DiagnosticsWindowController(model: makeFixtureAppModel())
        let isDiagnostics: (NSWindow) -> Bool = {
            $0.contentViewController is NSHostingController<DiagnosticsView>
        }
        let before = visibleWindows(where: isDiagnostics)

        controller.show()
        controller.show()

        let shown = NSApp.windows.filter { $0.isVisible && isDiagnostics($0) }
        windows.append(contentsOf: shown)
        XCTAssertEqual(shown.count - before, 1)
    }

    private func visibleWindows(where match: (NSWindow) -> Bool) -> Int {
        NSApp.windows.filter { $0.isVisible && match($0) }.count
    }
}
