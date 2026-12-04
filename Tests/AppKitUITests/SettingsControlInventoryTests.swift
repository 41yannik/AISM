import AppKit
import SwiftUI
import XCTest
import AccountKit
@testable import AppCore
@testable import AppKitUI
import DomainCore
import InstallerKit
import UIModel

/// Operator rule (2026-10-01): every control in the settings has a function
/// and visibly changes something. Each page is rendered in a real window
/// with a recorder; the controls it shows must match the expected list
/// exactly (a new control without an entry here fails), and every control is
/// performed and its effect checked. Effects that would leave the test (open
/// System Settings, Finder, the clipboard) go through `SettingsActions` and
/// are checked on a spy instead.
@MainActor
final class SettingsControlInventoryTests: XCTestCase {

    // MARK: Harness

    private var windows: [NSWindow] = []
    /// The recorder of the page rendered last. It keeps every control that
    /// appeared since, so a state change shows up as new ids.
    private var lastRecorder: SettingsControlRecorder?

    private func controls<V: View>(_ view: V, bridgesToolbar: Bool = false)
        -> [String: SettingsControlRecord]
    {
        let recorder = SettingsControlRecorder()
        let size = NSSize(width: 640, height: 1_600)
        let host = NSHostingView(
            rootView:
                view
                .environment(\.settingsControlRecorder, recorder)
                .frame(width: size.width, height: size.height))
        // The settings window bridges toolbar items into its NSToolbar
        // (SettingsWindowController); without that a ToolbarItem never renders.
        if bridgesToolbar { host.sceneBridgingOptions = [.toolbars] }
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled], backing: .buffered, defer: false)
        // The test owns the window; AppKit must not release it again on close.
        window.isReleasedWhenClosed = false
        window.contentView = host
        windows.append(window)
        lastRecorder = recorder
        settle()
        return recorder.records
    }

    /// Lets SwiftUI apply a state change and fire the new controls' onAppear.
    private func settle(_ seconds: TimeInterval = 0.3) {
        for window in windows {
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
        }
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private var lastWindow: NSWindow { windows[windows.count - 1] }

    override func tearDown() {
        windows.forEach { window in
            window.attachedSheet.map { window.endSheet($0) }
            window.close()
        }
        windows = []
        lastRecorder = nil
        super.tearDown()
    }

    private final class ActionSpy {
        var calls: [String] = []
        var revealed: [URL] = []
        var copied: [String] = []

        func actions() -> SettingsActions {
            SettingsActions(
                requestAccessibility: { self.calls.append("requestAccessibility") },
                openAccessibilitySettings: { self.calls.append("openAccessibilitySettings") },
                requestScreenRecording: { self.calls.append("requestScreenRecording") },
                openScreenRecordingSettings: { self.calls.append("openScreenRecordingSettings") },
                openAutomationSettings: { self.calls.append("openAutomationSettings") },
                openLoginItemSettings: { self.calls.append("openLoginItemSettings") },
                revealInFinder: { self.revealed.append($0) },
                copyToPasteboard: { self.copied.append($0) },
                openSupport: { self.calls.append("openSupport") },
                openOnboarding: { self.calls.append("openOnboarding") },
                checkForUpdates: { self.calls.append("checkForUpdates") },
                resetPanelPosition: { self.calls.append("resetPanelPosition") },
                clearSessionData: {
                    self.calls.append("clearSessionData"); return true
                })
        }
    }

    private func assertExactly(
        _ records: [String: SettingsControlRecord], _ expected: Set<String>,
        optional: Set<String> = [], file: StaticString = #filePath, line: UInt = #line
    ) {
        let found = Set(records.keys)
        let missing = expected.subtracting(found)
        let unknown = found.subtracting(expected).subtracting(optional)
        XCTAssertTrue(missing.isEmpty, "controls missing: \(missing.sorted())", file: file, line: line)
        XCTAssertTrue(
            unknown.isEmpty,
            "controls without an inventory entry: \(unknown.sorted())", file: file, line: line)
    }

    private func perform(
        _ records: [String: SettingsControlRecord], _ id: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        guard let record = records[id] else {
            return XCTFail("\(id) not shown", file: file, line: line)
        }
        record.perform()
    }

    private func assertPresents(
        _ records: [String: SettingsControlRecord], _ id: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        guard case .presents(let what)? = records[id]?.kind else {
            return XCTFail("\(id) must present a sheet or confirmation", file: file, line: line)
        }
        XCTAssertFalse(what.isEmpty, file: file, line: line)
    }

    private func accounts(
        secrets: InMemorySecretStore = InMemorySecretStore(["openrouter": "sk-or"]),
        transport: AccountHTTPTransport = RejectingTransport(),
        executables: Set<String> = ["claude", "codex", "grok", "mimo"],
        statusCalls: CallLog? = nil,
        runLogin:
            @escaping (String, [String], String, CLILoginRunner.Handle) async
            -> CLILoginRunner.Outcome = { _, _, _, _ in .exited(0) },
        runLogout: @escaping (String, [String], String) async -> CLILoginRunner.Outcome = { _, _, _ in .launchFailed },
        runKeyHandOver: @escaping (String, [String], Data) async -> CLILoginRunner.Outcome = { _, _, _ in .launchFailed },
        openTerminal: @escaping (String, String, Bool) async -> Bool = { _, _, _ in false },
        startOAuthListener: @escaping (String) async -> OAuthLoopbackHandle? = { _ in nil },
        openOpenRouterSignIn: @escaping (UInt16, String, String) -> Bool = { _, _, _ in false }
    ) async -> AccountsModel {
        let model = AccountsModel(
            environment: .init(
                secrets: secrets,
                fetcher: AccountBalanceFetcher(transport: transport),
                executablePath: { executables.contains($0) ? "/bin/\($0)" : nil },
                runStatus: { path, _ in
                    statusCalls?.append(path)
                    return path.hasSuffix("claude")
                        ? (0, #"{"loggedIn":true,"subscriptionType":"max"}"#, "")
                        : (1, "", "Not logged in")
                },
                homeFileExists: { _ in false },
                claudeSnapshot: { nil },
                codexWindows: { nil },
                runLogin: runLogin,
                runLogout: runLogout,
                runKeyHandOver: runKeyHandOver,
                openTerminal: openTerminal,
                startOAuthListener: startOAuthListener,
                openOpenRouterSignIn: openOpenRouterSignIn))
        await model.performRefresh(force: true)
        return model
    }

    /// A login that waits for a cancel: the real runner around `/bin/sleep`
    /// (no provider CLI, no network), so only the handle the settings cancel
    /// through can end it early. Records the outcome it returned.
    private func cancellableLogin(_ outcomes: OutcomeLog)
        -> (String, [String], String, CLILoginRunner.Handle) async -> CLILoginRunner.Outcome
    {
        { _, _, _, handle in
            let outcome = await CLILoginRunner.run(
                executablePath: "/bin/sleep", arguments: ["30"], environment: [:],
                timeout: 30, terminationGrace: 1, handle: handle)
            outcomes.append(outcome)
            return outcome
        }
    }

    private func waitUntil(_ timeout: TimeInterval = 5, _ predicate: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !predicate(), Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    /// Spinners on the page: the sign-in and sign-out progress rows are the
    /// only ones a detail sheet shows.
    private func spinnerCount(in window: NSWindow) -> Int {
        func count(_ view: NSView) -> Int {
            (view is NSProgressIndicator ? 1 : 0) + view.subviews.map(count).reduce(0, +)
        }
        return window.contentView.map(count) ?? 0
    }

    private func waitUntilNoSignIn(_ accounts: AccountsModel) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !accounts.signingIn.isEmpty, Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    // MARK: Allgemein

    func testGeneralPageControlsAllAct() {
        var hotkeyCalls: [HotkeyConfig?] = []
        let loginItem = FixtureLoginItem(state: .disabled)
        let model = makeIsolatedSettingsModel(
            loginItem: loginItem,
            onHotkeyChanged: {
                hotkeyCalls.append($0); return .success
            })
        let spy = ActionSpy()
        let records = controls(
            GeneralSettingsPage(
                model: model, loginStart: model.loginStart, actions: spy.actions()))
        assertExactly(
            records,
            [
                "general.startAtLogin", "general.recordShortcut", "general.removeShortcut",
                "general.usageButton", "general.signalPresentation",
                "general.resetPanelPosition",
                "general.hoverUsage.claude-code", "general.hoverUsage.codex",
            ])

        perform(records, "general.startAtLogin")
        XCTAssertEqual(loginItem.setCalls, [true], "start at login is switched on")

        hotkeyCalls.removeAll()
        perform(records, "general.recordShortcut")
        XCTAssertEqual(hotkeyCalls.count, 1, "recording pauses the global shortcut")
        XCTAssertTrue(hotkeyCalls.first.map { $0 == nil } ?? false)
        model.cancelHotkeyCapture()

        perform(records, "general.removeShortcut")
        XCTAssertTrue(model.hotkeyDisabled, "the shortcut is removed")

        perform(records, "general.usageButton")
        XCTAssertFalse(model.showsUsageButton, "the usage gauge is hidden")

        let presentation = model.signalPresentation
        perform(records, "general.signalPresentation")
        XCTAssertNotEqual(
            model.signalPresentation, presentation,
            "the signal presentation changes")

        perform(records, "general.resetPanelPosition")
        XCTAssertEqual(spy.calls, ["resetPanelPosition"])

        for provider in ["claude-code", "codex"] {
            let before = model.usageAccountMode(for: provider)
            perform(records, "general.hoverUsage.\(provider)")
            XCTAssertNotEqual(
                model.usageAccountMode(for: provider), before,
                "the hover usage mode for \(provider) changes")
        }
    }

    func testLoginItemAwaitingApprovalOffersSystemSettings() {
        let model = makeIsolatedSettingsModel(loginState: .requiresApproval)
        let spy = ActionSpy()
        let records = controls(
            GeneralSettingsPage(
                model: model, loginStart: model.loginStart, actions: spy.actions()))
        perform(records, "general.approveLoginItem")
        XCTAssertEqual(spy.calls, ["openLoginItemSettings"])
    }

    // MARK: Anbieter

    /// The PKCE opener's literal (kept for the network pin) is the catalog's
    /// page, so the sign-in host allowlist covers what the browser opens.
    func testTheOpenRouterOpenerUsesTheCatalogPage() {
        XCTAssertEqual(
            OpenRouterSignInOpener.authorizationBase,
            UsageAccountCatalog.openRouterAuthorizationPage.absoluteString)
    }

    func testProviderPageControlsAllAct() async throws {
        let accounts = await accounts()
        let model = makeIsolatedSettingsModel()
        let records = controls(ProvidersSettingsPage(model: model, accounts: accounts))
        assertExactly(
            records,
            [
                "providers.details.claude", "providers.details.openrouter",
                "providers.signIn.codex", "providers.details.codex",
                "providers.signIn.grok", "providers.details.grok",
                "providers.signIn.mimo", "providers.details.mimo",
                // Key-page route (c): "Anmelden" opens the page and the sheet;
                // "Details" also keeps manual/admin key paste directly reachable.
                "providers.signIn.deepseek", "providers.details.deepseek",
                "providers.signIn.zai", "providers.details.zai",
                // CLI routes without the program installed stay directly
                // reachable in "Nicht angemeldet" via "Details" (owner
                // decision 2026-11-25).
                "providers.details.antigravity", "providers.details.cursor",
                "providers.details.kilo", "providers.details.kimi",
                "providers.details.mistral", "providers.details.muse",
                "providers.details.opencode", "providers.details.qwen",
            ], optional: ["providers.refresh"])

        assertPresents(records, "providers.details.claude")
        assertPresents(records, "providers.details.openrouter")
        for id in ["antigravity", "cursor", "kilo", "kimi", "mistral", "muse", "opencode", "qwen"] {
            assertPresents(records, "providers.details.\(id)")
        }
        perform(records, "providers.signIn.codex")
        XCTAssertTrue(accounts.signingIn.contains("codex"), "sign-in starts in the background")
        try await waitUntilNoSignIn(accounts)
    }

    /// Cursor and OpenCode are now catalog accounts with sign-in controls
    /// (`cursor-agent login`, `opencode auth login`) rather than unsupported rows.
    func testALeftoverKeyOffersAConfirmedRemoval() async throws {
        let accounts = await accounts(
            secrets: InMemorySecretStore(["openrouter": "sk-or"]),
            executables: ["claude", "codex", "cursor-agent", "opencode"])
        XCTAssertEqual(accounts.storedUnsupportedKeys, [])
        let model = makeIsolatedSettingsModel(providerIntegrations: [
            ProviderIntegrationResult(provider: "cursor", state: .configured),
            ProviderIntegrationResult(provider: "opencode", state: .configured),
        ])
        let records = controls(ProvidersSettingsPage(model: model, accounts: accounts))
        XCTAssertNotNil(records["providers.signIn.cursor"])
        XCTAssertNotNil(records["providers.signIn.opencode"])
        XCTAssertNil(records["providers.removeStoredKey.cursor"])
    }

    func testProviderDetailSheetControlsAllAct() async throws {
        let accounts = await accounts()
        let model = makeIsolatedSettingsModel()
        let rows = ProviderSettingsProjection.rows(
            accounts: accounts.accounts, integrations: model.providerIntegrations)

        var done = 0
        let claude = try XCTUnwrap(rows.first { $0.id == "claude" })
        let cli = controls(ProviderDetailSheet(row: claude, accounts: accounts) { done += 1 })
        // Claude is signed in and documents `claude auth logout` and the
        // Console variant; its key section offers the field (no stored
        // key). The organization method (ADR-021 amendment 2026-10-08)
        // sits behind one button until it is opened.
        assertExactly(
            cli,
            [
                "detail.signIn", "detail.consoleSignIn", "detail.signOut", "detail.saveKey",
                "detail.done", "detail.organization.add",
            ])
        assertPresents(cli, "detail.signOut")
        perform(cli, "detail.signIn")
        XCTAssertTrue(accounts.signingIn.contains("claude"), "re-login starts in the background")
        perform(cli, "detail.done")
        XCTAssertEqual(done, 1)
        try await waitUntilNoSignIn(accounts)

        let openRouter = try XCTUnwrap(rows.first { $0.id == "openrouter" })
        let key = controls(ProviderDetailSheet(row: openRouter, accounts: accounts) {})
        // A stored key shows as a state with its two actions, no empty field.
        assertExactly(
            key,
            [
                "detail.removeKey", "detail.replaceKey", "detail.done",
                "detail.organization.add", "detail.instances.add",
            ])
        assertPresents(key, "detail.removeKey")
        perform(key, "detail.replaceKey")
        settle()
        let replacing = try XCTUnwrap(lastRecorder?.records)
        XCTAssertEqual(
            replacing["detail.keyPage"]?.kind,
            .link(try XCTUnwrap(UsageAccountCatalog.descriptor(id: "openrouter")?.keyPageURL)))
        XCTAssertNotNil(replacing["detail.saveKey"], "Ersetzen opens the field with a save button")
        // With an empty field the stored key stays; saving typed text is
        // testSavingATypedKeyStoresItAndFetchesTheBalanceWithIt.
        perform(replacing, "detail.saveKey")
        XCTAssertEqual(accounts.account(id: "openrouter")?.signIn, .keyStored)
        perform(replacing, "detail.cancelReplaceKey")
        XCTAssertEqual(accounts.account(id: "openrouter")?.signIn, .keyStored)

        // Multi-account controls (P8b): open, cancel, add, and present removal on instance 2.
        perform(key, "detail.instances.add")
        settle()
        let adding = try XCTUnwrap(lastRecorder?.records)
        XCTAssertNotNil(adding["detail.instances.cancel"])
        XCTAssertNotNil(adding["detail.instances.save"])
        perform(adding, "detail.instances.cancel")
        settle()

        let instance2 = try XCTUnwrap(
            accounts.addAccountInstance(provider: "openrouter", label: "Team"))
        let rowsWithInstance = ProviderSettingsProjection.rows(
            accounts: accounts.accounts, integrations: model.providerIntegrations)
        let openRouter2 = try XCTUnwrap(rowsWithInstance.first { $0.id == instance2.id })
        let instanceSheet = controls(ProviderDetailSheet(row: openRouter2, accounts: accounts) {})
        assertPresents(instanceSheet, "detail.instances.remove")
    }

    /// OpenRouter without a key offers the browser sign-in; while it waits
    /// for the callback the sheet shows only its progress and "Abbrechen",
    /// which ends the flow without storing anything.
    func testTheBrowserSignInShowsItsPendingStateAndCancels() async throws {
        let secrets = InMemorySecretStore()
        let callback = PendingCallback()
        var opened: [(UInt16, String)] = []
        let accounts = await accounts(
            secrets: secrets,
            startOAuthListener: { _ in
                OAuthLoopbackHandle(
                    port: 49_152, result: { await callback.result() }, cancel: { callback.cancel() })
            },
            openOpenRouterSignIn: { port, _, state in
                opened.append((port, state)); return true
            })
        let model = makeIsolatedSettingsModel()
        let row = try XCTUnwrap(
            ProviderSettingsProjection.rows(
                accounts: accounts.accounts, integrations: model.providerIntegrations
            ).first { $0.id == "openrouter" })
        let signedOut = controls(ProviderDetailSheet(row: row, accounts: accounts) {})
        XCTAssertNotNil(signedOut["detail.browserSignIn"])
        XCTAssertNil(signedOut["detail.cancelBrowserSignIn"])

        perform(signedOut, "detail.browserSignIn")
        try await waitUntil { accounts.browserSigningIn.contains("openrouter") && !opened.isEmpty }
        let pending = controls(ProviderDetailSheet(row: row, accounts: accounts) {})
        // The browser button turns into the pending row with its
        // "Abbrechen"; the busy account offers no organization key.
        assertExactly(
            pending,
            ["detail.cancelBrowserSignIn", "detail.keyPage", "detail.saveKey", "detail.done"])
        XCTAssertEqual(opened.first?.0, 49_152)

        perform(pending, "detail.cancelBrowserSignIn")
        try await waitUntil { accounts.browserSigningIn.isEmpty }
        XCTAssertTrue(accounts.browserSigningIn.isEmpty)
        XCTAssertEqual(accounts.actionMessage(for: "openrouter"), "OpenRouter: Anmeldung abgebrochen.")
        XCTAssertNil(try secrets.secret(for: "openrouter"))

        // A further OpenRouter account enters its key by hand.
        let descriptor = try XCTUnwrap(UsageAccountCatalog.descriptor(id: "openrouter"))
        let second = AccountsModel.Account(
            descriptor: descriptor, signIn: .signedOut, quota: .notConnected,
            instance: try XCTUnwrap(AccountInstanceID(provider: "openrouter", number: 2)))
        let secondRow = try XCTUnwrap(
            ProviderSettingsProjection.rows(accounts: [second], integrations: [])
                .first { $0.id == "openrouter@2" })
        let further = controls(ProviderDetailSheet(row: secondRow, accounts: accounts) {})
        XCTAssertNil(further["detail.browserSignIn"])
        XCTAssertNil(further["detail.cancelBrowserSignIn"])
    }

    /// A stored key is a read-only row with a fixed mask: no field, nothing
    /// read back. "Ersetzen" opens the field, "Abbrechen" closes it again,
    /// and saving overwrites the one key of that provider.
    func testStoredKeyRowReplacesAndCancelsWithoutReadingTheKey() async throws {
        let secrets = InMemorySecretStore(["openrouter": "sk-or-stored"])
        let transport = OpenRouterTransport()
        let accounts = await accounts(secrets: secrets, transport: transport)
        let model = makeIsolatedSettingsModel()
        let row = try XCTUnwrap(
            ProviderSettingsProjection.rows(
                accounts: accounts.accounts, integrations: model.providerIntegrations
            )
            .first { $0.id == "openrouter" })
        let records = controls(ProviderDetailSheet(row: row, accounts: accounts) {})
        assertExactly(
            records,
            [
                "detail.removeKey", "detail.replaceKey", "detail.done",
                "detail.organization.add", "detail.instances.add",
            ])
        XCTAssertEqual(secureFields(in: lastWindow).count, 0, "a stored key shows no empty field")
        XCTAssertEqual(
            ProviderDetailSheet.maskedKey, String(repeating: "\u{2022}", count: 12),
            "the mask is fixed bullets, never derived from the key")
        XCTAssertTrue(ProviderDetailSheet.keyPerAccountNote.contains("Ein Schlüssel pro Konto"))

        perform(records, "detail.replaceKey")
        settle()
        XCTAssertEqual(secureFields(in: lastWindow).count, 1, "Ersetzen opens the field")
        perform(try XCTUnwrap(lastRecorder?.records), "detail.cancelReplaceKey")
        settle()
        XCTAssertEqual(secureFields(in: lastWindow).count, 0, "Abbrechen returns to the stored row")
        XCTAssertEqual(try secrets.secret(for: "openrouter"), "sk-or-stored")

        perform(records, "detail.replaceKey")
        settle()
        try type("sk-or-replaced-key-0002", intoSecureFieldOf: lastWindow)
        perform(try XCTUnwrap(lastRecorder?.records), "detail.saveKey")
        try await waitUntil { accounts.actionMessage(for: "openrouter") != nil }
        XCTAssertEqual(
            try secrets.secret(for: "openrouter"), "sk-or-replaced-key-0002",
            "saving overwrites the provider's one key")
        settle()
        XCTAssertEqual(secureFields(in: lastWindow).count, 0, "the stored row comes back")
    }

    private func secureFields(in window: NSWindow) -> [NSSecureTextField] {
        func fields(in view: NSView?) -> [NSSecureTextField] {
            guard let view else { return [] }
            return ((view as? NSSecureTextField).map { [$0] } ?? [])
                + view.subviews.flatMap { fields(in: $0) }
        }
        return fields(in: window.contentView)
    }

    // MARK: Berechtigungen

    /// Two methods per account (P7, ADR-021 A1): every catalog provider's
    /// sheet renders a sign-in section and a key section. A documented
    /// "none" shows no sign-in button, a Terminal login its button, a
    /// background login "Anmelden"; the key section always offers the
    /// field or the stored key.
    func testEveryProviderSheetShowsBothMethodSections() async throws {
        let accounts = await accounts(
            secrets: InMemorySecretStore(["openrouter": "sk-or", "kimi": "sk-kimi"]),
            executables: ["claude", "codex", "grok", "mimo", "qwen", "kilo", "muse"])
        let model = makeIsolatedSettingsModel()
        let rows = ProviderSettingsProjection.rows(
            accounts: accounts.accounts, integrations: model.providerIntegrations)
        for descriptor in UsageAccountCatalog.all {
            let row = try XCTUnwrap(rows.first { $0.id == descriptor.id }, descriptor.id)
            let records = controls(ProviderDetailSheet(row: row, accounts: accounts) {})
            let ids = Set(records.keys)
            for id in ids {
                XCTAssertTrue(ControlCatalog.contains(id, surface: .settings), "\(descriptor.id): \(id)")
            }
            switch descriptor.signInCapability {
            case .backgroundCLI:
                XCTAssertTrue(ids.contains("detail.signIn"), descriptor.id)
                XCTAssertFalse(ids.contains("detail.terminalSignIn"), descriptor.id)
                XCTAssertEqual(
                    ids.contains("detail.consoleSignIn"),
                    descriptor.consoleSignInArguments != nil, descriptor.id)
            case .terminalCLI:
                XCTAssertTrue(ids.contains("detail.terminalSignIn"), descriptor.id)
                XCTAssertFalse(ids.contains("detail.signIn"), descriptor.id)
            case .apiKeyPage, .oauthPKCE:
                XCTAssertFalse(ids.contains("detail.signIn"), descriptor.id)
                XCTAssertFalse(ids.contains("detail.terminalSignIn"), descriptor.id)
                XCTAssertFalse(ids.contains("detail.consoleSignIn"), descriptor.id)
            }
            // The key-page route has its own sign-in button, and no second
            // link to the same page in the key section.
            XCTAssertEqual(
                ids.contains("detail.keyPageSignIn"),
                descriptor.signInCapability.route == .apiKeyPage, descriptor.id)
            let stored = ["openrouter", "kimi"].contains(descriptor.id)
            // The browser sign-in issues a key, so it is offered exactly
            // where a PKCE row has none yet; no flow is pending here.
            XCTAssertEqual(
                ids.contains("detail.browserSignIn"),
                descriptor.signInCapability == .oauthPKCE && !stored, descriptor.id)
            XCTAssertFalse(ids.contains("detail.cancelBrowserSignIn"), descriptor.id)
            XCTAssertEqual(ids.contains("detail.saveKey"), !stored, descriptor.id)
            XCTAssertEqual(ids.contains("detail.removeKey"), stored, descriptor.id)
            XCTAssertEqual(ids.contains("detail.replaceKey"), stored, descriptor.id)
            XCTAssertEqual(
                ids.contains("detail.keyPage"),
                !stored && descriptor.signInCapability.route != .apiKeyPage && descriptor.keyPageURL != nil,
                descriptor.id)
            // Only Codex documents a hand-over, and only with a stored key.
            XCTAssertFalse(ids.contains("detail.handKeyToClient"), descriptor.id)
            XCTAssertEqual(
                ids.contains("detail.organization.add"),
                descriptor.organizationSource != nil, descriptor.id)
        }
    }

    /// The key footer says what happens with the key by its capability: a
    /// key the user can hand to the client never claims "nie gesendet", and
    /// only a balance-verified key names a network request.
    func testTheKeyNoteFollowsTheKeyCapability() {
        for descriptor in UsageAccountCatalog.all {
            let note = ProviderDetailSheet.keyNote(descriptor)
            switch descriptor.keyCapability {
            case .verifiedBy:
                XCTAssertTrue(note.contains("gesendet, um dein Kontingent abzufragen"), descriptor.id)
            case .handedToClient(let command, _):
                XCTAssertFalse(note.contains("nie gesendet"), descriptor.id)
                XCTAssertTrue(note.contains("Übergabe bestätigst"), descriptor.id)
                XCTAssertTrue(note.contains(command), descriptor.id)
            case .storedOnly:
                XCTAssertTrue(note.contains("nie gesendet"), descriptor.id)
            }
        }
        XCTAssertFalse(
            ProviderDetailSheet.keyNote(
                UsageAccountCatalog.descriptor(id: "codex")!
            ).contains("nie gesendet"))
    }

    /// Plan F2 (S-09): a stored-only key next to a client quota source
    /// (Claude) never claims the provider has no usage limit; every
    /// stored-only row without a quota source keeps saying so.
    func testAStoredOnlyKeyNoteClaimsNoLimitOnlyWithoutAQuotaSource() {
        let claude = ProviderDetailSheet.keyNote(UsageAccountCatalog.descriptor(id: "claude")!)
        XCTAssertFalse(claude.contains("stellt kein Nutzungslimit bereit"), claude)
        XCTAssertEqual(
            claude,
            "Nur im macOS-Schlüsselbund gespeichert und nie gesendet. Das Nutzungslimit kommt über Claude Code.")
        for descriptor in UsageAccountCatalog.all where descriptor.keyCapability == .storedOnly {
            let note = ProviderDetailSheet.keyNote(descriptor)
            XCTAssertEqual(
                note.contains("stellt kein Nutzungslimit bereit"), descriptor.quotaSource == .none,
                descriptor.id)
        }
    }

    /// „Im Terminal anmelden“ opens the client alone in Terminal: the
    /// closure gets the executable path, no argument and no key, and the
    /// sheet names the instruction to type there.
    func testTheTerminalSignInButtonOpensOnlyTheClient() async throws {
        let opened = CallLog()
        let accounts = await accounts(
            secrets: InMemorySecretStore(["qwen": "sk-qwen-stored"]),
            executables: ["qwen"],
            openTerminal: { path, _, runsProgram in
                opened.append(runsProgram ? path : "window:\(path)"); return true
            })
        let model = makeIsolatedSettingsModel()
        let row = try XCTUnwrap(
            ProviderSettingsProjection.rows(
                accounts: accounts.accounts, integrations: model.providerIntegrations
            )
            .first { $0.id == "qwen" })
        XCTAssertEqual(row.statusText, "API-Schlüssel gespeichert, nicht geprüft")
        XCTAssertFalse(row.account!.isVerified, "a storedOnly key never verifies")
        let records = controls(ProviderDetailSheet(row: row, accounts: accounts) {})
        assertExactly(
            records,
            [
                "detail.terminalSignIn", "detail.removeKey", "detail.replaceKey",
                "detail.done", "detail.instances.add",
            ])
        perform(records, "detail.terminalSignIn")
        try await waitUntil { accounts.actionMessage(for: "qwen") != nil }
        XCTAssertEqual(opened.all, ["/bin/qwen"])
        XCTAssertEqual(
            accounts.actionMessage(for: "qwen"),
            "Qwen: Im Terminal läuft „qwen“. Dort anmelden: /auth")
        XCTAssertEqual(
            accounts.account(id: "qwen")?.cliSignIn, .notCheckable,
            "opening the Terminal proves nothing")
        XCTAssertTrue(accounts.signingIn.isEmpty)

        // A missing program: the button is there but disabled, nothing opens.
        let missing = await self.accounts(
            executables: [],
            openTerminal: { path, _, _ in
                opened.append(path); return true
            })
        let kimi = try XCTUnwrap(
            ProviderSettingsProjection.rows(
                accounts: missing.accounts, integrations: model.providerIntegrations
            )
            .first { $0.id == "kimi" })
        let kimiRecords = controls(ProviderDetailSheet(row: kimi, accounts: missing) {})
        assertExactly(
            kimiRecords,
            [
                "detail.terminalSignIn", "detail.keyPage", "detail.saveKey",
                "detail.done",
            ])
        XCTAssertFalse(missing.canSignIn("kimi"))
        XCTAssertEqual(opened.all, ["/bin/qwen"], "nothing else opened")
    }

    /// The Terminal instruction is in view when the Terminal opens: the
    /// row's "Anmelden" opens the sheet for Terminal and key-page routes,
    /// and the sheet names the in-TUI command (qwen `/auth`) or, for a
    /// command line Terminal cannot be handed (`muse login`), opens the
    /// window alone and offers the command to copy. Old code started
    /// `muse` bare and kept the sheet closed.
    func testTheTerminalSheetShowsTheCommandToTypeAndOpensWithTheRow() async throws {
        for descriptor in UsageAccountCatalog.all {
            switch descriptor.signInCapability {
            case .terminalCLI, .apiKeyPage:
                XCTAssertTrue(ProviderDetailSheet.signInOpensDetails(descriptor), descriptor.id)
            case .backgroundCLI, .oauthPKCE:
                XCTAssertFalse(ProviderDetailSheet.signInOpensDetails(descriptor), descriptor.id)
            }
        }
        XCTAssertEqual(
            ProviderDetailSheet.terminalInstruction(command: "qwen", instruction: "/auth", checkable: false),
            "Im Terminal läuft „qwen“. Dort anmelden: /auth. AISM erfährt nicht, ob die Anmeldung gelungen ist.")
        XCTAssertEqual(
            ProviderDetailSheet.terminalInstruction(
                command: "muse", instruction: "muse login", checkable: true, runsProgram: false),
            "AISM öffnet nur das Terminal-Fenster. Dort „muse login“ eingeben. AISM prüft danach nur, ob eine Anmeldung angekommen ist.")

        let opened = CallLog()
        let accounts = await accounts(
            executables: ["muse", "qwen"],
            openTerminal: { path, _, runsProgram in
                opened.append(runsProgram ? path : "window:\(path)"); return true
            })
        let model = makeIsolatedSettingsModel()
        let rows = ProviderSettingsProjection.rows(
            accounts: accounts.accounts, integrations: model.providerIntegrations)
        let muse = try XCTUnwrap(rows.first { $0.id == "muse" })
        let museRecords = controls(ProviderDetailSheet(row: muse, accounts: accounts) {})
        XCTAssertNotNil(museRecords["detail.copyTerminalCommand"], "the command line is offered to copy")
        XCTAssertNotNil(museRecords["detail.terminalSignIn"])
        perform(museRecords, "detail.terminalSignIn")
        try await waitUntil { accounts.actionMessage(for: "muse") != nil }
        XCTAssertEqual(opened.all, ["window:/bin/muse"], "the window opens, the program does not start bare")
        XCTAssertEqual(
            accounts.actionMessage(for: "muse"), "Meta Muse: Terminal ist offen. Dort eingeben: muse login")

        let qwen = try XCTUnwrap(rows.first { $0.id == "qwen" })
        let qwenRecords = controls(ProviderDetailSheet(row: qwen, accounts: accounts) {})
        XCTAssertNil(qwenRecords["detail.copyTerminalCommand"], "a TUI command is typed inside the running program")
    }

    /// The key-page route's words match what opens: DeepSeek's "Anmelden"
    /// opens a key page; Z.ai has no verified key page, so its row says
    /// "Anleitung öffnen" and the sheet says the guide names where the key
    /// is created. Old code promised Z.ai a key page.
    func testZaiIsLabelledAsAGuideNotAKeyPage() throws {
        let zai = try XCTUnwrap(UsageAccountCatalog.descriptor(id: "zai"))
        let deepseek = try XCTUnwrap(UsageAccountCatalog.descriptor(id: "deepseek"))
        XCTAssertEqual(zai.signInCapability.keyPageKind, .guide)
        XCTAssertEqual(deepseek.signInCapability.keyPageKind, .keyPage)
        XCTAssertEqual(ProviderDetailSheet.keyPageRowLabel(.guide), "Anleitung öffnen")
        XCTAssertEqual(ProviderDetailSheet.keyPageRowLabel(.keyPage), "Anmelden")
        XCTAssertEqual(
            ProviderDetailSheet.keyPageSheetLabel("Z.ai (GLM)", kind: .guide, hasStoredKey: false),
            "Anleitung von Z.ai (GLM) öffnen")
        XCTAssertEqual(
            ProviderDetailSheet.keyPageSheetLabel("DeepSeek", kind: .keyPage, hasStoredKey: false),
            "Im Browser bei DeepSeek anmelden")
        XCTAssertTrue(ProviderDetailSheet.keyPageCaption(.guide).contains("Keine direkte Schlüsselseite ist verifiziert"))
        XCTAssertTrue(ProviderDetailSheet.keyPageHelp("Z.ai (GLM)", kind: .guide).contains("Anleitung"))
        XCTAssertFalse(ProviderDetailSheet.keyPageHelp("Z.ai (GLM)", kind: .guide).contains("Schlüsselseite"))
        let note = try XCTUnwrap(ProviderDetailSheet.signInNote(zai))
        XCTAssertTrue(note.contains("keine direkte Schlüsselseite ist verifiziert"), note)
        XCTAssertFalse(note.contains("offizielle Schlüsselseite"), note)
        XCTAssertTrue(try XCTUnwrap(ProviderDetailSheet.signInNote(deepseek)).contains("offizielle Schlüsselseite"))
    }

    /// Muse login and logout go through the same environment helper as every
    /// other catalog command. The overlay is `MUSE_NO_AUTO_UPDATE` for `muse`
    /// and empty for Claude and Codex, so their launch arguments stay as they
    /// were. Hover usage stays Claude Code and Codex.
    func testMuseProcessesDisableAutoUpdateAndHoverUsageStaysClaudeAndCodex() {
        let path = "/usr/bin/true"
        let museEnvironment = AppDelegate.providerProcessEnvironment(
            executablePath: path, command: "muse")
        let claudeEnvironment = AppDelegate.providerProcessEnvironment(
            executablePath: path, command: "claude")
        let codexEnvironment = AppDelegate.providerProcessEnvironment(
            executablePath: path, command: "codex")
        XCTAssertEqual(museEnvironment["MUSE_NO_AUTO_UPDATE"], "1")
        XCTAssertNil(claudeEnvironment["MUSE_NO_AUTO_UPDATE"])
        XCTAssertNil(codexEnvironment["MUSE_NO_AUTO_UPDATE"])

        let museLaunch = AppDelegate.terminalLaunch(executablePath: path, command: "muse")
        XCTAssertEqual(
            museLaunch.arguments,
            [
                "-n", "-a", "Terminal", "--env", "MUSE_NO_AUTO_UPDATE=1", path,
            ])
        XCTAssertEqual(museLaunch.environment?["MUSE_NO_AUTO_UPDATE"], "1")
        // The typed-command route: a fresh Terminal instance (`-n`) with no
        // program, so the user gets a shell to type into even while another
        // Terminal window runs an interactive program; the overlay stays.
        let museWindow = AppDelegate.terminalLaunch(executablePath: path, command: "muse", runsProgram: false)
        XCTAssertEqual(museWindow.arguments, ["-n", "-a", "Terminal", "--env", "MUSE_NO_AUTO_UPDATE=1"])
        XCTAssertEqual(museWindow.environment?["MUSE_NO_AUTO_UPDATE"], "1")
        let vibeWindow = AppDelegate.terminalLaunch(executablePath: path, command: "vibe", runsProgram: false)
        XCTAssertEqual(vibeWindow.arguments, ["-n", "-a", "Terminal"])
        XCTAssertNil(vibeWindow.environment)
        for descriptor in UsageAccountCatalog.all where !descriptor.terminalSignInCommand.isEmpty {
            let window = AppDelegate.terminalLaunch(
                executablePath: path, command: descriptor.signInCapability.command!, runsProgram: false)
            XCTAssertEqual(window.arguments.first, "-n", "\(descriptor.id): typed command needs a fresh window")
            XCTAssertFalse(window.arguments.contains(path), "\(descriptor.id): the program does not start bare")
        }
        let kiloLaunch = AppDelegate.terminalLaunch(executablePath: path, command: "kilo")
        XCTAssertEqual(kiloLaunch.arguments, ["-a", "Terminal", path])
        XCTAssertNil(kiloLaunch.environment)

        XCTAssertEqual(
            ProviderDetailSheet.museQuotaExplanation,
            "Muse Code zeigt das Kontingent in der eigenen Sitzung über /usage.")
        XCTAssertEqual(SettingsModel.usageCapableProviders.map(\.id), ["claude-code", "codex"])
    }

    /// Subcommand Terminal logins (`muse login`, `agy acp --login`,
    /// `opencode auth login`, `vibe --setup`) build a single-quoted command
    /// line with provider env overlays so Terminal runs them directly.
    func testTerminalAutoRunCommandBuildsSafeCatalogCommandLines() {
        XCTAssertEqual(
            AppDelegate.terminalAutoRunCommand(executablePath: "/opt/bin/muse", command: "muse"),
            "'/usr/bin/env' 'MUSE_NO_AUTO_UPDATE=1' '/opt/bin/muse' 'login'")
        XCTAssertEqual(
            AppDelegate.terminalAutoRunCommand(executablePath: "/opt/bin/agy", command: "agy"),
            "'/opt/bin/agy' 'acp' '--login'")
        XCTAssertEqual(
            AppDelegate.terminalAutoRunCommand(
                executablePath: "/opt/my's/opencode", command: "opencode"),
            "'/opt/my'\\''s/opencode' 'auth' 'login'")
        XCTAssertEqual(
            AppDelegate.terminalAutoRunCommand(executablePath: "/opt/bin/vibe", command: "vibe"),
            "'/opt/bin/vibe' '--setup'")
        XCTAssertNil(
            AppDelegate.terminalAutoRunCommand(executablePath: "/opt/bin/muse\nrm -rf /", command: "muse"))
        XCTAssertNil(
            AppDelegate.terminalAutoRunCommand(executablePath: "/opt/bin/qwen", command: "qwen"))
        XCTAssertNil(
            AppDelegate.terminalAutoRunCommand(executablePath: "/opt/bin/kimi", command: "kimi"))
    }

    /// „Schlüssel an codex übergeben“ asks first; the confirmation runs the
    /// documented command with the key on stdin only, and the sheet shows
    /// the hand-over running without a cancel.
    func testTheKeyHandOverAsksThenHandsTheKeyOnStdin() async throws {
        let gate = HandOverGate()
        let accounts = await accounts(
            secrets: InMemorySecretStore(["codex#key": "sk-oai-stored"]),
            runKeyHandOver: gate.run)
        let model = makeIsolatedSettingsModel()
        let row = try XCTUnwrap(
            ProviderSettingsProjection.rows(
                accounts: accounts.accounts, integrations: model.providerIntegrations
            )
            .first { $0.id == "codex" })
        let records = controls(ProviderDetailSheet(row: row, accounts: accounts) {})
        assertExactly(
            records,
            [
                "detail.signIn", "detail.handKeyToClient", "detail.removeKey",
                "detail.replaceKey", "detail.done", "detail.organization.add",
            ])
        assertPresents(records, "detail.handKeyToClient")
        perform(records, "detail.handKeyToClient")
        XCTAssertEqual(gate.calls.count, 0, "the button only asks")
        guard clickAlertButton("Übergeben", in: lastWindow) else { return }
        try await waitUntil { accounts.handingOverKey.contains("codex") }
        settle()
        let running = try XCTUnwrap(lastRecorder?.records)
        XCTAssertNil(running["detail.cancelSignIn"], "a hand-over has no cancel")
        XCTAssertEqual(spinnerCount(in: lastWindow), 1, "the sheet shows the hand-over running")
        XCTAssertEqual(accounts.actionMessage(for: "codex"), "Codex: Schlüssel wird an codex übergeben …")

        gate.release()
        try await waitUntil { accounts.handingOverKey.isEmpty }
        XCTAssertEqual(gate.calls.count, 1)
        XCTAssertEqual(gate.calls.first?.path, "/bin/codex")
        XCTAssertEqual(gate.calls.first?.arguments, ["login", "--with-api-key"])
        XCTAssertEqual(gate.calls.first?.payload, Data("sk-oai-stored\n".utf8))
        XCTAssertFalse(gate.calls.first!.arguments.joined().contains("sk-oai"), "never an argument")
        // Codex still reports "Not logged in" in this fixture: no check.
        XCTAssertFalse(accounts.account(id: "codex")!.isVerified)
        XCTAssertEqual(
            accounts.actionMessage(for: "codex"),
            "Codex: Schlüssel übergeben, Anmeldung nicht bestätigt.")
    }

    func testCancellingTheHandOverConfirmationHandsNothingOver() async throws {
        let gate = HandOverGate()
        let accounts = await accounts(
            secrets: InMemorySecretStore(["codex#key": "sk-oai-stored"]),
            runKeyHandOver: gate.run)
        let model = makeIsolatedSettingsModel()
        let row = try XCTUnwrap(
            ProviderSettingsProjection.rows(
                accounts: accounts.accounts, integrations: model.providerIntegrations
            )
            .first { $0.id == "codex" })
        let records = controls(ProviderDetailSheet(row: row, accounts: accounts) {})
        perform(records, "detail.handKeyToClient")
        guard clickAlertButton("Abbrechen", in: lastWindow) else { return }
        settle()
        XCTAssertEqual(gate.calls.count, 0)
        XCTAssertTrue(accounts.handingOverKey.isEmpty)
        XCTAssertEqual(accounts.account(id: "codex")?.key, .stored, "the key stays")
    }

    /// The Claude Console button runs the documented API-billing variant of
    /// the same background login.
    func testTheConsoleSignInRunsTheConsoleVariant() async throws {
        let arguments = CallLog()
        let accounts = await accounts(runLogin: { _, args, _, _ in
            arguments.append(args.joined(separator: " "))
            return .exited(0)
        })
        let model = makeIsolatedSettingsModel()
        let row = try XCTUnwrap(
            ProviderSettingsProjection.rows(
                accounts: accounts.accounts, integrations: model.providerIntegrations
            )
            .first { $0.id == "claude" })
        let records = controls(ProviderDetailSheet(row: row, accounts: accounts) {})
        perform(records, "detail.consoleSignIn")
        XCTAssertTrue(accounts.signingIn.contains("claude"))
        try await waitUntilNoSignIn(accounts)
        XCTAssertEqual(arguments.all, ["auth login --console"])
    }

    func testPermissionPageControlsAllAct() {
        let model = makeIsolatedSettingsModel()
        let spy = ActionSpy()
        let records = controls(
            PermissionsSettingsPage(
                ax: AXSettingsModel(isTrusted: { false }, onTrustChanged: {}),
                screenRecording: ScreenRecordingSettingsModel(preflight: { false }),
                loginStart: model.loginStart, actions: spy.actions()))
        let expected: [String: String] = [
            "permissions.requestAccessibility": "requestAccessibility",
            "permissions.openAccessibility": "openAccessibilitySettings",
            "permissions.requestScreenRecording": "requestScreenRecording",
            "permissions.openScreenRecording": "openScreenRecordingSettings",
            "permissions.openAutomation": "openAutomationSettings",
            "permissions.openLoginItems": "openLoginItemSettings",
        ]
        assertExactly(records, Set(expected.keys))
        for (id, call) in expected {
            spy.calls.removeAll()
            perform(records, id)
            XCTAssertEqual(spy.calls, [call], "\(id) acts")
        }
    }

    // MARK: Datenschutz

    func testPrivacyPageControlsAllAct() {
        let model = makeIsolatedSettingsModel()
        let spy = ActionSpy()
        let stateURL = FileManager.default.temporaryDirectory.appendingPathComponent("state.json")
        let records = controls(PrivacySettingsPage(model: model, stateURL: stateURL, actions: spy.actions()))
        assertExactly(
            records,
            [
                "privacy.revealInFinder", "privacy.deleteSessionData", "privacy.removeFromTools",
            ])
        perform(records, "privacy.revealInFinder")
        XCTAssertEqual(spy.revealed, [stateURL])
        assertPresents(records, "privacy.deleteSessionData")
        assertPresents(records, "privacy.removeFromTools")
    }

    func testPrivacyPageOffersToReintegrateAfterRemoval() {
        let model = makeIsolatedSettingsModel(optedOut: true)
        let records = controls(
            PrivacySettingsPage(
                model: model,
                stateURL: FileManager.default.temporaryDirectory.appendingPathComponent("state.json"),
                actions: SettingsActions()))
        assertExactly(
            records,
            [
                "privacy.revealInFinder", "privacy.deleteSessionData",
                "privacy.reintegrate",
            ])
        perform(records, "privacy.reintegrate")
        XCTAssertNotEqual(model.actionResult, .none, "re-integration reports its result")
    }

    // MARK: Über AISM

    func testAboutPageControlsAllAct() {
        let spy = ActionSpy()
        let product = ProductIdentity(
            version: "0.1.0", build: "1", bundleIdentifier: "de.yannik.AISessionMonitor",
            releaseChannel: "Direct Beta", sourceRevision: "274819b66f83", sourceState: .clean)
        let records = controls(AboutSettingsPage(product: product, actions: spy.actions()))
        assertExactly(
            records,
            ["about.copyRevision", "about.checkForUpdates", "about.openOnboarding", "about.openSupport"])
        perform(records, "about.copyRevision")
        XCTAssertEqual(spy.copied, [product.sourceDescription])
        perform(records, "about.checkForUpdates")
        perform(records, "about.openOnboarding")
        perform(records, "about.openSupport")
        XCTAssertEqual(spy.calls, ["checkForUpdates", "openOnboarding", "openSupport"])
    }

    // MARK: Transient states and confirmations

    /// The confirmation SwiftUI shows for an alert hangs off the page's
    /// window as a sheet with real buttons. Clicking one runs the alert's own
    /// action, so the confirm path is driven end to end, not re-implemented.
    private func clickAlertButton(
        _ title: String, in window: NSWindow,
        file: StaticString = #filePath, line: UInt = #line
    ) -> Bool {
        func buttons(in view: NSView?) -> [NSButton] {
            guard let view else { return [] }
            return ((view as? NSButton).map { [$0] } ?? []) + view.subviews.flatMap { buttons(in: $0) }
        }
        for _ in 0..<30 {
            settle(0.1)
            let sheet = window.attachedSheet ?? NSApp.windows.first { $0.sheetParent === window }
            if let button = buttons(in: sheet?.contentView).first(where: { $0.title == title }) {
                button.performClick(nil)
                settle(0.1)
                return true
            }
        }
        XCTFail("no confirmation with „\(title)“ was presented", file: file, line: line)
        return false
    }

    func testRecordingShowsCancelAndCancelRestoresTheShortcut() throws {
        var hotkeyCalls: [HotkeyConfig?] = []
        let model = makeIsolatedSettingsModel(onHotkeyChanged: {
            hotkeyCalls.append($0); return .success
        })
        let before = Set(
            controls(
                GeneralSettingsPage(
                    model: model, loginStart: model.loginStart, actions: SettingsActions())
            ).keys)
        XCTAssertFalse(before.contains("general.cancelRecording"), "only while recording")
        let recorder = try XCTUnwrap(lastRecorder)

        for round in 1...2 {
            perform(recorder.records, "general.recordShortcut")
            settle()
            // The recorder keeps every control it ever saw, so the armed
            // state shows as exactly one new control.
            XCTAssertEqual(
                Set(recorder.records.keys).subtracting(before), ["general.cancelRecording"],
                "round \(round): recording adds exactly the cancel control")
            XCTAssertEqual(hotkeyCalls.count, 2 * round - 1)
            XCTAssertTrue(
                hotkeyCalls.last.map { $0 == nil } ?? false,
                "round \(round): the global shortcut is paused while recording")

            perform(recorder.records, "general.cancelRecording")
            settle()
            XCTAssertEqual(hotkeyCalls.count, 2 * round, "round \(round): cancelling acts")
            XCTAssertEqual(
                hotkeyCalls.last ?? nil, .defaultToggle,
                "round \(round): cancelling restores the shortcut")
            // A second cancel finds no armed recorder: nothing changes.
            perform(recorder.records, "general.cancelRecording")
            XCTAssertEqual(hotkeyCalls.count, 2 * round, "round \(round): the recorder is disarmed")
        }
        XCTAssertFalse(model.hotkeyDisabled)
        XCTAssertNil(model.hotkeyError)
    }

    func testSignInInFlightOffersCancelInTheRowAndCancelEndsTheLogin() async throws {
        let outcomes = OutcomeLog()
        let accounts = await accounts(runLogin: cancellableLogin(outcomes))
        accounts.startCLISignIn("codex")
        XCTAssertTrue(accounts.signingIn.contains("codex"))
        let model = makeIsolatedSettingsModel()
        let records = controls(ProvidersSettingsPage(model: model, accounts: accounts))
        assertExactly(
            records,
            [
                "providers.details.claude", "providers.details.openrouter",
                "providers.cancelSignIn.codex",
                "providers.signIn.grok", "providers.details.grok",
                "providers.signIn.mimo", "providers.details.mimo",
                "providers.signIn.deepseek", "providers.details.deepseek",
                "providers.signIn.zai", "providers.details.zai",
                "providers.details.antigravity", "providers.details.cursor",
                "providers.details.kilo", "providers.details.kimi",
                "providers.details.mistral", "providers.details.muse",
                "providers.details.opencode", "providers.details.qwen",
            ], optional: ["providers.refresh"])

        perform(records, "providers.cancelSignIn.codex")
        try await waitUntil {
            accounts.signingIn.isEmpty && accounts.actionMessage(for: "codex") != nil
                && accounts.actionMessage(for: "codex") != "Codex: Anmeldung im Browser abschließen."
        }
        XCTAssertEqual(outcomes.all, [.cancelled], "the cancel reached the running login")
        XCTAssertEqual(accounts.actionMessage(for: "codex"), "Codex: Anmeldung abgebrochen.")
    }

    func testDetailSheetDuringSignInOffersOnlyCancelAndCancelEndsTheLogin() async throws {
        let outcomes = OutcomeLog()
        let accounts = await accounts(runLogin: cancellableLogin(outcomes))
        let model = makeIsolatedSettingsModel()
        let row = try XCTUnwrap(
            ProviderSettingsProjection.rows(
                accounts: accounts.accounts, integrations: model.providerIntegrations
            )
            .first { $0.id == "claude" })
        accounts.startCLISignIn("claude")
        let records = controls(ProviderDetailSheet(row: row, accounts: accounts) {})
        assertExactly(records, ["detail.cancelSignIn", "detail.done"])
        XCTAssertEqual(spinnerCount(in: lastWindow), 1, "the sheet shows the sign-in running")

        perform(records, "detail.cancelSignIn")
        try await waitUntil { accounts.signingIn.isEmpty && !outcomes.all.isEmpty }
        XCTAssertEqual(outcomes.all, [.cancelled], "the cancel reached the running login")
    }

    func testSignOutInFlightShowsProgressInsteadOfTheButton() async throws {
        let gate = LogoutGate()
        let accounts = await accounts(runLogout: gate.run)
        let model = makeIsolatedSettingsModel()
        let row = try XCTUnwrap(
            ProviderSettingsProjection.rows(
                accounts: accounts.accounts, integrations: model.providerIntegrations
            )
            .first { $0.id == "claude" })
        accounts.startCLISignOut("claude")
        let records = controls(ProviderDetailSheet(row: row, accounts: accounts) {})
        // „Neu anmelden“ stays visible but disabled; no second „Abmelden“,
        // and the key section waits for the logout.
        assertExactly(records, ["detail.signIn", "detail.consoleSignIn", "detail.done"])
        XCTAssertEqual(spinnerCount(in: lastWindow), 1, "the „Abmelden läuft …“ row is shown")
        XCTAssertEqual(
            accounts.actionMessage(for: "claude"), "Claude: Abmelden läuft …",
            "the sheet's message line names the running action")
        perform(records, "detail.signIn")
        XCTAssertTrue(accounts.signingIn.isEmpty, "no sign-in while the logout runs")

        gate.release()
        try await waitUntil { accounts.signingOut.isEmpty }
        XCTAssertEqual(gate.arguments, [["/bin/claude", "auth", "logout"]])
        settle()
        XCTAssertEqual(spinnerCount(in: lastWindow), 0, "the progress row goes away")
    }

    func testConfirmedSignOutRunsTheProvidersOwnLogout() async throws {
        let gate = LogoutGate()
        gate.release()
        let accounts = await accounts(runLogout: gate.run)
        let model = makeIsolatedSettingsModel()
        let row = try XCTUnwrap(
            ProviderSettingsProjection.rows(
                accounts: accounts.accounts, integrations: model.providerIntegrations
            )
            .first { $0.id == "claude" })
        let records = controls(ProviderDetailSheet(row: row, accounts: accounts) {})
        assertPresents(records, "detail.signOut")
        perform(records, "detail.signOut")
        XCTAssertEqual(gate.arguments, [], "the button only asks")
        guard clickAlertButton("Abmelden", in: lastWindow) else { return }
        try await waitUntil { !gate.arguments.isEmpty && accounts.signingOut.isEmpty }
        XCTAssertEqual(
            gate.arguments, [["/bin/claude", "auth", "logout"]],
            "the confirmation runs the provider's documented logout")
        XCTAssertEqual(
            gate.commands, ["claude"],
            "logout passes the account command, not a Muse special case")
        XCTAssertNotNil(accounts.actionMessage(for: "claude"))
    }

    func testCancellingTheSignOutConfirmationRunsNothing() async throws {
        let gate = LogoutGate()
        gate.release()
        let accounts = await accounts(runLogout: gate.run)
        let model = makeIsolatedSettingsModel()
        let row = try XCTUnwrap(
            ProviderSettingsProjection.rows(
                accounts: accounts.accounts, integrations: model.providerIntegrations
            )
            .first { $0.id == "claude" })
        let records = controls(ProviderDetailSheet(row: row, accounts: accounts) {})
        perform(records, "detail.signOut")
        guard clickAlertButton("Abbrechen", in: lastWindow) else { return }
        settle()
        XCTAssertEqual(gate.arguments, [])
        XCTAssertTrue(accounts.signingOut.isEmpty)
    }

    func testProvidersRefreshInTheToolbarRechecksAccountsAndIntegrations() async throws {
        let statusCalls = CallLog()
        let accounts = await accounts(statusCalls: statusCalls)
        let loginItem = FixtureLoginItem(state: .disabled)
        let model = makeIsolatedSettingsModel(loginItem: loginItem)
        let records = controls(
            ProvidersSettingsPage(model: model, accounts: accounts),
            bridgesToolbar: true)
        XCTAssertNotNil(records["providers.refresh"], "the toolbar button renders in the settings window")
        // The page's own refresh on appear has run; count from here.
        try await waitUntil { statusCalls.all.count >= 4 }
        try await Task.sleep(nanoseconds: 200_000_000)
        let checked = statusCalls.all.count
        loginItem.state = .enabled

        perform(records, "providers.refresh")
        XCTAssertEqual(model.loginStart.state, .enabled, "the settings model re-reads its sources")
        try await waitUntil { statusCalls.all.count > checked }
        XCTAssertGreaterThan(statusCalls.all.count, checked, "the sign-in status is checked again")
    }

    func testSavingATypedKeyStoresItAndFetchesTheBalanceWithIt() async throws {
        let secrets = InMemorySecretStore()
        let transport = OpenRouterTransport()
        let accounts = await accounts(secrets: secrets, transport: transport)
        let model = makeIsolatedSettingsModel()
        let row = try XCTUnwrap(
            ProviderSettingsProjection.rows(
                accounts: accounts.accounts, integrations: model.providerIntegrations
            )
            .first { $0.id == "openrouter" })
        let records = controls(ProviderDetailSheet(row: row, accounts: accounts) {})
        assertExactly(
            records,
            [
                "detail.browserSignIn", "detail.keyPage", "detail.saveKey", "detail.done",
                "detail.organization.add", "detail.instances.add",
            ])

        try type("sk-or-typed-key-0001", intoSecureFieldOf: lastWindow)
        perform(records, "detail.saveKey")
        try await waitUntil { accounts.actionMessage(for: "openrouter") != nil }
        XCTAssertEqual(
            try secrets.secret(for: "openrouter"), "sk-or-typed-key-0001",
            "the typed key reaches the secret store")
        XCTAssertEqual(
            transport.bearerTokens, ["sk-or-typed-key-0001"],
            "the balance is fetched with exactly that key")
        XCTAssertEqual(accounts.account(id: "openrouter")?.signIn, .keyStored)
        XCTAssertEqual(accounts.actionMessage(for: "openrouter"), "OpenRouter: Schlüssel gespeichert.")
        settle()
        XCTAssertNotNil(lastRecorder?.records["detail.removeKey"], "a stored key can be removed")
    }

    /// The organization method (ADR-021 amendment 2026-10-08): the key is
    /// typed behind its own button after the disclosure, fetched once with
    /// the documented management endpoint, shown only as a fixed mask with
    /// the row's second line, and removed on its own without touching the
    /// default key.
    func testOrganizationKeyIsSavedBehindItsDisclosureAndRemovedOnItsOwn() async throws {
        let secrets = InMemorySecretStore(["openrouter": "sk-or-stored"])
        let transport = OrganizationRoutingTransport()
        let accounts = await accounts(secrets: secrets, transport: transport)
        let model = makeIsolatedSettingsModel()
        let row = try XCTUnwrap(
            ProviderSettingsProjection.rows(
                accounts: accounts.accounts, integrations: model.providerIntegrations
            )
            .first { $0.id == "openrouter" })
        XCTAssertNil(row.organizationText, "no second line without a stored admin key")
        let records = controls(ProviderDetailSheet(row: row, accounts: accounts) {})
        XCTAssertNil(records["detail.organization.save"], "the form opens only on request")

        perform(records, "detail.organization.add")
        settle()
        let form = try XCTUnwrap(lastRecorder?.records)
        XCTAssertEqual(
            form["detail.organization.keyPage"]?.kind,
            .link(try XCTUnwrap(ProviderDetailSheet.organizationKeyPage["openrouter"])))
        XCTAssertNotNil(form["detail.organization.cancel"])
        XCTAssertNotNil(form["detail.organization.save"])
        XCTAssertEqual(secureFields(in: lastWindow).count, 1, "one field for the admin key")
        XCTAssertTrue(
            ProviderDetailSheet.organizationDisclosure(provider: "OpenRouter")
                .hasPrefix("Ein Admin- oder Management-Schlüssel kann in deiner Organisation Schlüssel anlegen"))
        XCTAssertTrue(
            ProviderDetailSheet.organizationDisclosure(provider: "OpenRouter")
                .contains("sendet ihn nur an OpenRouter"))

        try type("sk-or-v1-management-0001", intoSecureFieldOf: lastWindow)
        perform(form, "detail.organization.save")
        try await waitUntil { accounts.actionMessage(for: "openrouter")?.contains("Admin") == true }
        XCTAssertEqual(
            try secrets.secret(for: "openrouter#admin"), "sk-or-v1-management-0001",
            "the key lands in its own slot")
        XCTAssertEqual(
            try secrets.secret(for: "openrouter"), "sk-or-stored",
            "the default key is untouched")
        XCTAssertEqual(
            transport.creditsTokens, ["sk-or-v1-management-0001"],
            "the management endpoint is asked with exactly that key")
        XCTAssertEqual(accounts.actionMessage(for: "openrouter"), "OpenRouter: Admin-Schlüssel geprüft.")
        XCTAssertEqual(
            accounts.account(id: "openrouter")?.signIn, .keyStored,
            "the default method keeps its state")
        settle()
        let stored = try XCTUnwrap(lastRecorder?.records)
        assertPresents(stored, "detail.organization.remove")
        XCTAssertNotNil(stored["detail.organization.replace"])
        XCTAssertEqual(secureFields(in: lastWindow).count, 0, "the stored admin key is never read back")
        let after = try XCTUnwrap(
            ProviderSettingsProjection.rows(
                accounts: accounts.accounts, integrations: model.providerIntegrations
            )
            .first { $0.id == "openrouter" })
        XCTAssertEqual(after.organizationText, "Organisation: Admin-Schlüssel geprüft")

        perform(stored, "detail.organization.remove")
        XCTAssertEqual(
            try secrets.secret(for: "openrouter#admin"), "sk-or-v1-management-0001",
            "the button only asks")
        guard clickAlertButton("Entfernen", in: lastWindow) else { return }
        XCTAssertNil(try secrets.secret(for: "openrouter#admin"), "the confirmation deletes the admin key")
        XCTAssertEqual(try secrets.secret(for: "openrouter"), "sk-or-stored", "and only that one")
        XCTAssertNil(accounts.account(id: "openrouter")?.organization)
        XCTAssertEqual(accounts.actionMessage(for: "openrouter"), "OpenRouter: Admin-Schlüssel entfernt.")
    }

    /// xAI's balance path needs the team id beside the key; the save button
    /// stays off until both are acceptable (1 to 64 path-safe characters).
    func testOrganizationSaveNeedsAValidTeamIDOnlyWhereThePathNeedsOne() {
        let xai = UsageAccountOrganizationSource.xaiPrepaidBalance
        XCTAssertFalse(ProviderDetailSheet.canSaveOrganizationKey("xai-key-1", teamID: "", source: xai))
        XCTAssertFalse(ProviderDetailSheet.canSaveOrganizationKey("xai-key-1", teamID: "team/1", source: xai))
        XCTAssertTrue(ProviderDetailSheet.canSaveOrganizationKey("xai-key-1", teamID: " team_1-a ", source: xai))
        XCTAssertFalse(ProviderDetailSheet.canSaveOrganizationKey(" ", teamID: "team", source: xai))
        let openRouter = UsageAccountOrganizationSource.openRouterCredits
        XCTAssertTrue(ProviderDetailSheet.canSaveOrganizationKey("sk-or-1", teamID: "", source: openRouter))
        XCTAssertFalse(ProviderDetailSheet.canSaveOrganizationKey("", teamID: "", source: openRouter))
        XCTAssertEqual(
            Set(ProviderDetailSheet.organizationKeyPage.keys),
            Set(UsageAccountCatalog.all.filter { $0.organizationSource != nil }.map(\.id)),
            "every account with an organization source links its admin-key page")
    }

    /// Types into the sheet's SecureField the way AppKit delivers typing to
    /// SwiftUI: through the field editor, which reports each change.
    private func type(_ text: String, intoSecureFieldOf window: NSWindow) throws {
        func fields(in view: NSView?) -> [NSSecureTextField] {
            guard let view else { return [] }
            return ((view as? NSSecureTextField).map { [$0] } ?? [])
                + view.subviews.flatMap { fields(in: $0) }
        }
        let field = try XCTUnwrap(fields(in: window.contentView).first, "no SecureField shown")
        XCTAssertTrue(window.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.insertText(text, replacementRange: NSRange(location: 0, length: 0))
        settle()
    }

    /// Plan P2: a stored key AISM may not read without asking shows
    /// "Zugriff erlauben …" in the row and the sheet, for the default and
    /// the organization slot. Only that action reads with the system prompt;
    /// it keeps the key and offers no empty field.
    func testInaccessibleKeysOfferAuthorizationInTheRowAndTheSheet() async throws {
        let secrets = InMemorySecretStore(
            ["openrouter": "sk-or-stored", "openrouter#admin": "sk-or-admin"],
            inaccessible: ["openrouter", "openrouter#admin"])
        let accounts = await accounts(secrets: secrets, transport: OrganizationRoutingTransport())
        XCTAssertEqual(accounts.account(id: "openrouter")?.signIn, .keyInaccessible)
        XCTAssertEqual(accounts.account(id: "openrouter")?.organization, .inaccessible)
        let model = makeIsolatedSettingsModel()

        let page = controls(ProvidersSettingsPage(model: model, accounts: accounts))
        XCTAssertNotNil(page["providers.authorize.openrouter"])
        // The sheet with „Entfernen“ and „Ersetzen“ stays reachable.
        XCTAssertNotNil(page["providers.details.openrouter"])
        XCTAssertNil(page["providers.signIn.openrouter"], "a stored key is not offered again")

        let row = try XCTUnwrap(
            ProviderSettingsProjection.rows(
                accounts: accounts.accounts, integrations: model.providerIntegrations
            )
            .first { $0.id == "openrouter" })
        let sheet = controls(ProviderDetailSheet(row: row, accounts: accounts) {})
        assertExactly(
            sheet,
            [
                "detail.authorizeKey", "detail.removeKey", "detail.replaceKey",
                "detail.done", "detail.organization.authorize",
                "detail.organization.remove", "detail.organization.replace",
                "detail.instances.add",
            ])

        perform(sheet, "detail.authorizeKey")
        // The message is the action's last step; the sign-in flips earlier,
        // while the admin slot's figure may still be read.
        try await waitUntil { accounts.actionMessage(for: "openrouter") != nil }
        XCTAssertEqual(accounts.account(id: "openrouter")?.signIn, .keyStored)
        if case .current = accounts.account(id: "openrouter")?.organization {
        } else {
            XCTFail("the same action authorizes the admin slot of the account")
        }
        XCTAssertEqual(accounts.actionMessage(for: "openrouter"), "OpenRouter: Zugriff erlaubt.")
        XCTAssertEqual(
            secrets.read("openrouter", policy: .interactive), .value("sk-or-stored"),
            "the key is unchanged")
    }

    func testTheOrganizationAuthorizeButtonReadsTheAdminSlot() async throws {
        let secrets = InMemorySecretStore(
            ["openrouter": "sk-or-stored", "openrouter#admin": "sk-or-admin"],
            inaccessible: ["openrouter#admin"])
        let accounts = await accounts(secrets: secrets, transport: OrganizationRoutingTransport())
        let model = makeIsolatedSettingsModel()
        let row = try XCTUnwrap(
            ProviderSettingsProjection.rows(
                accounts: accounts.accounts, integrations: model.providerIntegrations
            )
            .first { $0.id == "openrouter" })
        let sheet = controls(ProviderDetailSheet(row: row, accounts: accounts) {})
        XCTAssertNil(sheet["detail.authorizeKey"], "the default key reads without asking")
        perform(sheet, "detail.organization.authorize")
        try await waitUntil {
            if case .current = accounts.account(id: "openrouter")?.organization { return true }
            return false
        }
        XCTAssertEqual(accounts.account(id: "openrouter")?.signIn, .keyStored)
    }

    func testConfirmedKeyRemovalDeletesTheStoredKey() async throws {
        let secrets = InMemorySecretStore(["openrouter": "sk-or-stored"])
        let accounts = await accounts(secrets: secrets)
        let model = makeIsolatedSettingsModel()
        let row = try XCTUnwrap(
            ProviderSettingsProjection.rows(
                accounts: accounts.accounts, integrations: model.providerIntegrations
            )
            .first { $0.id == "openrouter" })
        let records = controls(ProviderDetailSheet(row: row, accounts: accounts) {})
        perform(records, "detail.removeKey")
        XCTAssertEqual(try secrets.secret(for: "openrouter"), "sk-or-stored", "the button only asks")
        guard clickAlertButton("Entfernen", in: lastWindow) else { return }
        XCTAssertNil(try secrets.secret(for: "openrouter"), "the confirmation deletes the key")
        XCTAssertEqual(accounts.account(id: "openrouter")?.signIn, .signedOut)
        XCTAssertEqual(accounts.actionMessage(for: "openrouter"), "OpenRouter: Schlüssel entfernt.")
    }

    func testConfirmedRemovalFromToolsRecordsTheOptOut() throws {
        // `removeHooks` pauses the process-wide automatic writes; give them
        // back so no later test inherits the pause.
        defer { AutomaticWriteGuard.shared.resumeAfterInstall() }
        let model = makeIsolatedSettingsModel()
        let records = controls(
            PrivacySettingsPage(
                model: model,
                stateURL: FileManager.default.temporaryDirectory.appendingPathComponent("state.json"),
                actions: SettingsActions()))
        XCTAssertNil(model.integrationPausedText)
        perform(records, "privacy.removeFromTools")
        XCTAssertEqual(model.actionResult, .none, "the button only asks")
        guard clickAlertButton("Entfernen", in: lastWindow) else { return }
        XCTAssertNotNil(model.integrationPausedText, "the removal is recorded as a standing opt-out")
        XCTAssertNotEqual(model.actionResult, .none, "the removal reports its result")
        settle()
        XCTAssertNotNil(lastRecorder?.records["privacy.reintegrate"], "the page offers to re-integrate")
    }

    func testConfirmedDeletionClearsSessionDataWhileShowingProgress() async throws {
        let gate = ClearGate()
        let model = makeIsolatedSettingsModel()
        let records = controls(
            PrivacySettingsPage(
                model: model,
                stateURL: FileManager.default.temporaryDirectory.appendingPathComponent("state.json"),
                actions: SettingsActions(clearSessionData: { await gate.run() })))
        XCTAssertEqual(spinnerCount(in: lastWindow), 0)
        perform(records, "privacy.deleteSessionData")
        settle()
        XCTAssertEqual(gate.calls, 0, "the button only asks")
        guard clickAlertButton("Daten löschen", in: lastWindow) else { return }
        try await waitUntil { gate.calls == 1 }
        XCTAssertEqual(gate.calls, 1, "the confirmation clears the session data")
        settle()
        XCTAssertEqual(spinnerCount(in: lastWindow), 1, "the page shows the deletion running")

        gate.release(true)
        try await waitUntil {
            self.settle(0.05); return self.spinnerCount(in: self.lastWindow) == 0
        }
        XCTAssertEqual(spinnerCount(in: lastWindow), 0, "the progress goes away when it is done")
        XCTAssertEqual(gate.calls, 1, "exactly one deletion")
    }
}

private final class RejectingTransport: AccountHTTPTransport, @unchecked Sendable {
    func get(_ url: URL, bearerToken: String) async throws -> (status: Int, body: Data) {
        (401, Data("{}".utf8))
    }
}

/// Answers every balance request with an OpenRouter key reading and keeps the
/// bearer tokens it was sent: the stubbed fetch after a saved key.
private final class OpenRouterTransport: AccountHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [String] = []
    var bearerTokens: [String] { lock.lock(); defer { lock.unlock() }; return tokens }

    func get(_ url: URL, bearerToken: String) async throws -> (status: Int, body: Data) {
        record(bearerToken)
        return (200, Data(#"{"data":{"limit":20,"limit_remaining":7.15,"usage":12.85}}"#.utf8))
    }

    private func record(_ token: String) { lock.lock(); tokens.append(token); lock.unlock() }
}

/// Answers the default key's balance path with a key reading and the
/// management path `/api/v1/credits` with the documented credits body;
/// keeps the bearer tokens the management path was sent.
private final class OrganizationRoutingTransport: AccountHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [String] = []
    var creditsTokens: [String] { lock.lock(); defer { lock.unlock() }; return tokens }

    func get(_ url: URL, bearerToken: String) async throws -> (status: Int, body: Data) {
        if url.path == "/api/v1/credits" {
            lock.withLock { tokens.append(bearerToken) }
            return (200, Data(#"{"data":{"total_credits":50,"total_usage":12.25}}"#.utf8))
        }
        return (200, Data(#"{"data":{"limit":20,"limit_remaining":7.15,"usage":12.85}}"#.utf8))
    }
}

private final class CallLog: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String] = []
    var all: [String] { lock.lock(); defer { lock.unlock() }; return entries }
    func append(_ entry: String) { lock.lock(); entries.append(entry); lock.unlock() }
}

private final class OutcomeLog: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [CLILoginRunner.Outcome] = []
    var all: [CLILoginRunner.Outcome] { lock.lock(); defer { lock.unlock() }; return entries }
    func append(_ entry: CLILoginRunner.Outcome) { lock.lock(); entries.append(entry); lock.unlock() }
}

/// Holds a key hand-over until the test releases it and records what it was
/// given: path, arguments and the stdin payload.
private final class HandOverGate: @unchecked Sendable {
    private let lock = NSLock()
    private var waiter: CheckedContinuation<Void, Never>?
    private var released = false
    private var log: [(path: String, arguments: [String], payload: Data)] = []
    var calls: [(path: String, arguments: [String], payload: Data)] {
        lock.lock(); defer { lock.unlock() }; return log
    }

    func run(_ path: String, _ arguments: [String], _ payload: Data) async -> CLILoginRunner.Outcome {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            log.append((path, arguments, payload))
            if released {
                lock.unlock()
                continuation.resume()
            } else {
                waiter = continuation
                lock.unlock()
            }
        }
        return .exited(0)
    }

    func release() {
        lock.lock()
        released = true
        let pending = waiter
        waiter = nil
        lock.unlock()
        pending?.resume()
    }
}

/// Holds a logout until the test releases it, so "Abmelden läuft …" stays on
/// screen long enough to be checked.
private final class LogoutGate: @unchecked Sendable {
    private let lock = NSLock()
    private var waiter: CheckedContinuation<Void, Never>?
    private var released = false
    private var calls: [[String]] = []
    private var recordedCommands: [String] = []
    var arguments: [[String]] { lock.lock(); defer { lock.unlock() }; return calls }
    var commands: [String] { lock.lock(); defer { lock.unlock() }; return recordedCommands }

    func run(_ path: String, _ arguments: [String], _ command: String) async -> CLILoginRunner.Outcome {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            if park(continuation, call: [path] + arguments, command: command) { continuation.resume() }
        }
        return .exited(0)
    }

    /// True when the gate is already open and the caller must go on.
    private func park(
        _ continuation: CheckedContinuation<Void, Never>, call: [String], command: String
    ) -> Bool {
        lock.lock(); defer { lock.unlock() }
        calls.append(call)
        recordedCommands.append(command)
        if released { return true }
        waiter = continuation
        return false
    }

    func release() {
        lock.lock()
        released = true
        let next = waiter
        waiter = nil
        lock.unlock()
        next?.resume()
    }
}

/// Holds the session-data deletion until the test releases it.
private final class ClearGate: @unchecked Sendable {
    private let lock = NSLock()
    private var waiter: CheckedContinuation<Bool, Never>?
    private var count = 0
    var calls: Int { lock.lock(); defer { lock.unlock() }; return count }

    func run() async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            park(continuation)
        }
    }

    private func park(_ continuation: CheckedContinuation<Bool, Never>) {
        lock.lock(); defer { lock.unlock() }
        count += 1
        waiter = continuation
    }

    func release(_ result: Bool) {
        lock.lock()
        let next = waiter
        waiter = nil
        lock.unlock()
        next?.resume(returning: result)
    }
}

/// Stands in for the loopback listener: the browser callback never arrives,
/// so only `cancel` ends the wait, with `.cancelled` as the real one does.
private final class PendingCallback: @unchecked Sendable {
    private let lock = NSLock()
    private var waiter: CheckedContinuation<OAuthLoopbackResult, Never>?
    private var cancelled = false

    func result() async -> OAuthLoopbackResult {
        await withCheckedContinuation { (continuation: CheckedContinuation<OAuthLoopbackResult, Never>) in
            lock.lock()
            if cancelled {
                lock.unlock()
                continuation.resume(returning: .cancelled)
            } else {
                waiter = continuation
                lock.unlock()
            }
        }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let pending = waiter
        waiter = nil
        lock.unlock()
        pending?.resume(returning: .cancelled)
    }
}
