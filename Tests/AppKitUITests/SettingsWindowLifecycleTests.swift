import AppKit
import XCTest
import AccountKit
import AppCore
import InstallerKit
import UIModel
@testable import AppKitUI

/// The settings window is reused while the app runs, so its lifecycle
/// notifications carry the refresh and cleanup the window needs.
@MainActor
final class SettingsWindowLifecycleTests: XCTestCase {

    private final class MemoryStore: KeyValueStore {
        var strings: [String: String] = [:]
        var bools: [String: Bool] = [:]
        func string(forKey key: String) -> String? { strings[key] }
        func setString(_ value: String?, forKey key: String) { strings[key] = value }
        func bool(forKey key: String) -> Bool { bools[key] ?? false }
        func setBool(_ value: Bool, forKey key: String) { bools[key] = value }
    }

    private final class LoginItem: LoginItemControlling {
        var state: LoginStartState = .enabled
        func currentState() -> LoginStartState { state }
        func setEnabled(_ on: Bool) throws { state = on ? .enabled : .disabled }
    }

    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-settings-window-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    private func makeController(
        loginItem: LoginItem, screenRecordingGranted: @escaping () -> Bool,
        accounts: AccountsModel? = nil,
        present: @escaping (NSWindow) -> Void = { _ in }
    )
        -> (SettingsWindowController, SettingsModel, ScreenRecordingSettingsModel)
    {
        let model = SettingsModel(
            settingsURL: directory.appendingPathComponent("settings.json"),
            providerHomeURL: directory,
            relayInvocation: RelayInvocation(
                executable: directory.appendingPathComponent("aism").path),
            settingsStore: SettingsStore(backing: MemoryStore()),
            loginStart: LoginStartModel(control: loginItem),
            onHotkeyChanged: { _ in .success })
        let screenRecording = ScreenRecordingSettingsModel(preflight: screenRecordingGranted)
        let controller = SettingsWindowController(
            model: model,
            accounts: accounts ?? makeOfflineAccountsModel(),
            ax: AXSettingsModel(isTrusted: { true }, onTrustChanged: {}),
            screenRecording: screenRecording,
            product: ProductIdentity(
                version: "0.1.0", build: "1",
                bundleIdentifier: "de.yannik.AISessionMonitor",
                releaseChannel: "Direct Beta"),
            stateURL: directory.appendingPathComponent("state.json"),
            actions: SettingsActions(clearSessionData: { true }),
            present: present)
        return (controller, model, screenRecording)
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
            styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        return window
    }

    func testBecomingKeyReReadsLoginStartAndScreenRecording() {
        let loginItem = LoginItem()
        var granted = false
        let (controller, model, screenRecording) = makeController(
            loginItem: loginItem, screenRecordingGranted: { granted })
        let window = makeWindow()
        controller.attachLifecycle(to: window)
        XCTAssertEqual(model.loginStart.state, .enabled)

        // Changed in System Settings while the window stayed open.
        loginItem.state = .disabled
        granted = true
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)

        XCTAssertEqual(model.loginStart.state, .disabled)
        XCTAssertTrue(screenRecording.isGranted)
    }

    func testClosingTheWindowClearsTransientFeedback() {
        let (controller, model, _) = makeController(
            loginItem: LoginItem(), screenRecordingGranted: { false })
        let window = makeWindow()
        controller.attachLifecycle(to: window)
        model.installHooks()
        model.applyHotkeySpec("m")
        XCTAssertNotEqual(model.actionResult, .none)
        XCTAssertNotNil(model.hotkeyError)

        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: window)

        XCTAssertEqual(model.actionResult, .none)
        XCTAssertNil(model.hotkeyError)
    }

    func testRecorderCancelsWhenTheWindowResignsKey() {
        let recorder = HotkeyRecorder()
        let window = makeWindow()
        var cancelled = 0
        var captured: [String] = []
        recorder.begin(
            in: window,
            onCapture: { captured.append($0) },
            onCancel: { cancelled += 1 })
        XCTAssertTrue(recorder.isRecording)

        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)

        XCTAssertFalse(recorder.isRecording)
        XCTAssertEqual(cancelled, 1)
        XCTAssertTrue(captured.isEmpty)
    }

    // MARK: - Reopening (operator feedback 2026-10-03)

    /// The real presentation (activate, bring to front) is replaced by a
    /// recorder, so these tests never put a window on screen.
    private func makePresentingController()
        -> (SettingsWindowController, SettingsModel, () -> [NSWindow])
    {
        var presented: [NSWindow] = []
        let (controller, model, _) = makeController(
            loginItem: LoginItem(), screenRecordingGranted: { false },
            present: { presented.append($0) })
        return (controller, model, { presented })
    }

    func testSecondShowReusesTheWindowAndKeepsThePage() throws {
        let (controller, model, presented) = makePresentingController()
        controller.show()
        let first = try XCTUnwrap(controller.presentedWindow)
        XCTAssertEqual(model.consumeRequestedPane(), .general, "a fresh window opens on Allgemein")

        controller.show()

        XCTAssertTrue(controller.presentedWindow === first, "exactly one settings window")
        XCTAssertNil(model.requestedPane, "no page switch for a window that is already open")
        XCTAssertEqual(presented().count, 2)
        XCTAssertTrue(presented().allSatisfy { $0 === first })
    }

    func testPaneRequestSwitchesAnOpenWindow() {
        let (controller, model, _) = makePresentingController()
        controller.show()
        _ = model.consumeRequestedPane()

        model.request(.providers)
        controller.show()

        XCTAssertEqual(model.consumeRequestedPane(), .providers)
    }

    func testReopeningAClosedWindowStartsOnAllgemein() throws {
        let (controller, model, _) = makePresentingController()
        controller.show()
        let first = try XCTUnwrap(controller.presentedWindow)
        _ = model.consumeRequestedPane()
        first.close()

        controller.show()

        XCTAssertTrue(controller.presentedWindow === first, "the closed window is reused, not rebuilt")
        XCTAssertEqual(model.consumeRequestedPane(), .general)
    }

    /// The browser hand-off still orders the same window out and back.
    func testBrowserHandoffStillHidesAndRestoresTheOpenWindow() throws {
        let (controller, _, _) = makePresentingController()
        controller.show()
        let window = try XCTUnwrap(controller.presentedWindow)
        window.orderFront(nil)
        XCTAssertTrue(window.isVisible)

        controller.hideForBrowserHandoff()
        XCTAssertFalse(window.isVisible)
        controller.restoreAfterBrowserHandoff()
        XCTAssertTrue(window.isVisible)
        XCTAssertEqual(window.level, .normal)
        window.orderOut(nil)
    }

    /// Task 3: `willCloseNotification` always releases the `"settings.providers"`
    /// surface (stopping polling even when `isReleasedWhenClosed = false`) and
    /// clears `lastActionMessage`, while `hideForBrowserHandoff()` leaves the
    /// open surface intact.
    func testClosingWindowStopsAccountsSurfacePollingAndClearsActionMessage() async {
        let accounts = makeOfflineAccountsModel()
        let (controller, _, _) = makeController(
            loginItem: LoginItem(), screenRecordingGranted: { false }, accounts: accounts)
        let window = makeWindow()
        controller.attachLifecycle(to: window)

        accounts.surfaceDidOpen("settings.providers")
        _ = await accounts.saveAPIKey("sk-test-1234567890", for: "zai")
        XCTAssertTrue(accounts.hasOpenSurface)
        XCTAssertNotNil(accounts.lastActionMessage)

        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: window)

        XCTAssertFalse(accounts.hasOpenSurface, "closing settings must stop background polling")
        XCTAssertNil(accounts.lastActionMessage, "action feedback must not survive window close")
    }

    /// Task 3: `didBecomeKey` and `didBecomeActive` trigger an immediate refresh
    /// while a provider surface is open (returning from Terminal sign-in), and
    /// do nothing after the window closes (ADR-021 §4).
    func testActivationRefreshesOnlyWhenSurfaceIsOpen() async {
        var statusChecks = 0
        let accounts = AccountsModel(
            environment: .init(
                secrets: InMemorySecretStore(),
                fetcher: AccountBalanceFetcher(),
                executablePath: { $0 == "claude" ? "/usr/local/bin/claude" : nil },
                runStatus: { _, _ in
                    statusChecks += 1
                    return (0, #"{"loggedIn":false}"#, "")
                },
                homeFileExists: { _ in false },
                claudeSnapshot: { nil },
                codexWindows: { nil },
                runLogin: { _, _, _, _ in .exited(1) },
                autoRefreshInterval: 0))
        let (controller, _, _) = makeController(
            loginItem: LoginItem(), screenRecordingGranted: { false }, accounts: accounts)
        let window = makeWindow()
        controller.attachLifecycle(to: window)

        // Closed: activation must not trigger a refresh.
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(statusChecks, 0)

        // Open: becoming active refreshes immediately.
        accounts.surfaceDidOpen("settings.providers")
        let baseline = statusChecks
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        for _ in 0..<40 where statusChecks <= baseline {
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertGreaterThan(statusChecks, baseline)

        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: window)
        XCTAssertFalse(accounts.hasOpenSurface)
    }
}
