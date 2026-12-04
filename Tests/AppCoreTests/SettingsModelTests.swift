import XCTest
import DomainCore
import InstallerKit
import UIModel
@testable import AppCore

/// Provider-hook and relay-path behavior owned by `SettingsModel`.
/// Hotkey behavior lives in `HotkeySettingsModelTests.swift`.
@MainActor
final class SettingsModelTests: XCTestCase {

    final class InvocationSource {
        var value: RelayInvocation
        init(_ value: RelayInvocation) { self.value = value }
    }

    final class MemoryKeyValueStore: KeyValueStore {
        var strings: [String: String] = [:]
        var bools: [String: Bool] = [:]
        func string(forKey key: String) -> String? { strings[key] }
        func setString(_ value: String?, forKey key: String) { strings[key] = value }
        func bool(forKey key: String) -> Bool { bools[key] ?? false }
        func setBool(_ value: Bool, forKey key: String) { bools[key] = value }
    }

    final class FakeLoginItem: LoginItemControlling {
        var state: LoginStartState = .disabled
        func currentState() -> LoginStartState { state }
        func setEnabled(_ on: Bool) throws { state = on ? .enabled : .disabled }
    }

    var directory: URL!
    var settingsURL: URL!
    var relayExecutableURL: URL!
    var relayCommand: String { "\(relayExecutableURL.path) relay" }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-settingsmodel-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        settingsURL = directory.appendingPathComponent("settings.json")
        relayExecutableURL = directory.appendingPathComponent("AISessionMonitor")
        try Data("#!/bin/sh\n".utf8).write(to: relayExecutableURL)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: relayExecutableURL.path)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    func makeModel(backing: MemoryKeyValueStore = MemoryKeyValueStore()) -> SettingsModel {
        SettingsModel(
            settingsURL: settingsURL,
            providerHomeURL: directory,
            relayInvocation: RelayInvocation.parsingLegacyCommand(relayCommand)
                ?? RelayInvocation(executable: relayCommand),
            settingsStore: SettingsStore(backing: backing),
            loginStart: LoginStartModel(control: FakeLoginItem()),
            onHotkeyChanged: { _ in .success })
    }

    func testInitialStatusIsMissingAndNotInstalled() {
        let model = makeModel()
        XCTAssertEqual(model.hookStatus, .missing)
        XCTAssertEqual(model.integrationStatus, .notInstalled)
    }

    func testSignalPresentationIsReadFromAndPersistedToTheStore() {
        let backing = MemoryKeyValueStore()
        XCTAssertEqual(makeModel(backing: backing).signalPresentation, .dot)

        let model = makeModel(backing: backing)
        model.setSignalPresentation(.symbol)
        XCTAssertEqual(model.signalPresentation, .symbol)
        XCTAssertEqual(SettingsStore(backing: backing).signalPresentation, .symbol)
        XCTAssertEqual(makeModel(backing: backing).signalPresentation, .symbol)
    }

    /// The Session Deck was dropped on 2026-10-23. Preferences written by a
    /// build that shipped it still carry its flag, layout and salt keys; the
    /// model loads every other setting from them and leaves those keys alone.
    func testPreferencesWithRetiredDeckKeysLoadTheOtherSettings() {
        let prefix = "de.yannik.AISessionMonitor."
        let retiredFlagKey = prefix + "showsSession" + "Deck"
        let retiredLayout = "{\"version\":1,\"frames\":{},\"cards\":{}}"
        let backing = MemoryKeyValueStore()
        backing.bools[retiredFlagKey] = true
        backing.strings[prefix + "deckLayout"] = retiredLayout
        backing.strings[prefix + "deckLayoutSalt"] = "BwcHBwcHBwcHBwcHBwcHBw=="
        backing.bools[prefix + "hidesUsageButton"] = true
        backing.strings[prefix + "signalPresentation"] = "symbol"

        let model = makeModel(backing: backing)

        XCTAssertFalse(model.showsUsageButton)
        XCTAssertEqual(model.signalPresentation, .symbol)
        XCTAssertEqual(backing.bools[retiredFlagKey], true)
        XCTAssertEqual(backing.strings[prefix + "deckLayout"], retiredLayout)
        XCTAssertEqual(backing.strings[prefix + "deckLayoutSalt"], "BwcHBwcHBwcHBwcHBwcHBw==")
    }

    func testStoredClaudeSubscriptionModeIsKept() {
        let backing = MemoryKeyValueStore()
        let store = SettingsStore(backing: backing)
        store.setUsageAccountMode(.subscription, for: "claude-code")

        let model = makeModel(backing: backing)

        XCTAssertEqual(
            model.usageAccountMode(for: "claude-code"), .subscription,
            "a stored subscription mode survives the load since the status-line bridge")
        XCTAssertEqual(store.usageAccountMode(for: "claude-code"), .subscription)
    }

    func testClaudeAcceptsSubscriptionModeSinceTheStatusLineBridge() {
        let backing = MemoryKeyValueStore()
        let store = SettingsStore(backing: backing)
        let model = makeModel(backing: backing)

        model.setUsageAccountMode(.subscription, for: "claude-code")

        XCTAssertEqual(model.usageAccountMode(for: "claude-code"), .subscription)
        XCTAssertEqual(store.usageAccountMode(for: "claude-code"), .subscription)
        XCTAssertEqual(SettingsModel.allowedUsageModes(for: "claude-code"), UsageAccountMode.allCases)
    }

    func testOnlyProvidersWithVerifiedUsageEvidenceGetUsageSettings() {
        XCTAssertEqual(
            SettingsModel.usageCapableProviders.map(\.id),
            ["claude-code", "codex"])
    }

    func testHoverUsagePickerListsProvidersWithSessionsOrAStoredKey() {
        XCTAssertEqual(
            SettingsModel.hoverUsageProviders(sessionProviderIDs: [], keyStoredProviderIDs: [])
                .map(\.id),
            ["claude-code", "codex"], "Claude Code and Codex are always listed")
        let rows = SettingsModel.hoverUsageProviders(
            sessionProviderIDs: ["grok", "codex", "not-a-provider"],
            keyStoredProviderIDs: ["kimi-code"])
        XCTAssertEqual(
            rows.map(\.id), ["claude-code", "codex", "grok", "kimi-code"],
            "catalog order, no duplicates, unknown ids left out")
        XCTAssertEqual(rows.first { $0.id == "kimi-code" }?.displayName, "Kimi")
    }

    func testInertProvidersWithoutSessionProducersNeverGetAHoverPickerRow() {
        let rows = SettingsModel.hoverUsageProviders(
            sessionProviderIDs: ["deepseek", "glm"],
            keyStoredProviderIDs: ["deepseek", "glm"])
        XCTAssertEqual(rows.map(\.id), ["claude-code", "codex"])
    }

    func testRoutersWithoutAClientNeverGetAPickerRow() {
        let rows = SettingsModel.hoverUsageProviders(
            sessionProviderIDs: [], keyStoredProviderIDs: ["openrouter"])
        XCTAssertEqual(rows.map(\.id), ["claude-code", "codex"])
    }

    /// Cursor and Antigravity are both in the account catalog and earn picker
    /// rows when live.
    func testDroppedAccountsGetNoPickerRowForALiveSession() {
        let rows = SettingsModel.hoverUsageProviders(
            sessionProviderIDs: ["cursor", "antigravity"], keyStoredProviderIDs: [])
        XCTAssertEqual(rows.map(\.id), ["claude-code", "codex", "antigravity", "cursor"])
    }

    func testProvidersWithoutSubscriptionQuotaOfferAutoAndAPIOnly() {
        XCTAssertEqual(SettingsModel.allowedUsageModes(for: "codex"), UsageAccountMode.allCases)
        XCTAssertEqual(SettingsModel.allowedUsageModes(for: "deepseek"), [.auto, .api])
        XCTAssertEqual(SettingsModel.allowedUsageModes(for: "grok"), [.auto, .api])
        XCTAssertEqual(SettingsModel.allowedUsageModes(for: "unknown"), [.auto, .api])
        XCTAssertEqual(SettingsModel.normalizedUsageMode(.subscription, for: "deepseek"), .auto)
        XCTAssertEqual(SettingsModel.normalizedUsageMode(.api, for: "deepseek"), .api)
    }

    func testStoredSubscriptionModeForANonSubscriptionProviderIsNormalisedToAuto() {
        let backing = MemoryKeyValueStore()
        let store = SettingsStore(backing: backing)
        store.setUsageAccountMode(.subscription, for: "deepseek")
        store.setUsageAccountMode(.api, for: "grok")

        let model = makeModel(backing: backing)

        XCTAssertEqual(model.usageAccountMode(for: "deepseek"), .auto)
        XCTAssertEqual(store.usageAccountMode(for: "deepseek"), .auto, "the fix is persisted")
        XCTAssertEqual(model.usageAccountMode(for: "grok"), .api, "an allowed mode is kept")
        model.setUsageAccountMode(.subscription, for: "deepseek")
        XCTAssertEqual(store.usageAccountMode(for: "deepseek"), .auto)
    }

    func testProviderRowsRefreshFromLiveIntegrationSource() {
        final class Source {
            var values = [
                ProviderIntegrationResult(
                    provider: "opencode", state: .notDetected)
            ]
        }
        let source = Source()
        let model = SettingsModel(
            settingsURL: settingsURL,
            providerHomeURL: directory,
            relayInvocation: RelayInvocation(executable: relayExecutableURL.path),
            settingsStore: SettingsStore(backing: MemoryKeyValueStore()),
            loginStart: LoginStartModel(control: FakeLoginItem()),
            onHotkeyChanged: { _ in .success },
            providerIntegrations: { source.values })
        XCTAssertEqual(model.providerIntegrations.first?.provider, "opencode")
        XCTAssertEqual(model.providerIntegrations.first?.state, .notDetected)

        source.values = [
            ProviderIntegrationResult(
                provider: "opencode", state: .configured,
                detectedVersion: "1.2.3", capabilities: ["plugin"])
        ]
        model.refresh()

        XCTAssertEqual(model.providerIntegrations.first?.state, .configured)
        XCTAssertEqual(model.providerIntegrations.first?.detectedVersion, "1.2.3")
    }

    func testInstallHooksReachesCompleteAndMatches() {
        let model = makeModel()
        model.installHooks()
        XCTAssertEqual(model.hookStatus, .complete)
        XCTAssertEqual(model.integrationStatus, .matches)
        guard case .success = model.actionResult else { return XCTFail("expected success") }
    }

    func testEnsureHooksReadyAutomaticallyInstallsMissingIntegration() {
        let model = makeModel()
        model.ensureHooksReady()
        XCTAssertEqual(model.hookStatus, .complete)
        XCTAssertEqual(model.integrationStatus, .matches)
    }

    func testRepairHooksRestoresPartialInstall() throws {
        let model = makeModel()
        model.installHooks()
        var root =
            try JSONSerialization.jsonObject(
                with: Data(contentsOf: settingsURL)) as! [String: Any]
        var hooks = root["hooks"] as! [String: Any]
        hooks["Stop"] = nil
        root["hooks"] = hooks
        try JSONSerialization.data(withJSONObject: root).write(to: settingsURL)
        model.refresh()
        guard case .partial = model.hookStatus else { return XCTFail("expected partial") }
        model.repairHooks()
        XCTAssertEqual(model.hookStatus, .complete)
    }

    func testRemoveHooksReturnsToMissing() {
        let model = makeModel()
        model.installHooks()
        model.removeHooks()
        XCTAssertEqual(model.hookStatus, .missing)
        XCTAssertEqual(model.integrationStatus, .notInstalled)
    }

    func testStalePathReportsPointsElsewhere() throws {
        let stale = "/old/path/aism relay"
        let existing: [String: Any] = [
            "hooks": ["Stop": [["hooks": [["type": "command", "command": stale]]]]]
        ]
        try JSONSerialization.data(withJSONObject: existing).write(to: settingsURL)
        let model = makeModel()
        XCTAssertEqual(model.integrationStatus, .pointsElsewhere(installed: stale))
    }

    func testDeletedRelayTargetReportsBrokenTarget() throws {
        let model = makeModel()
        model.installHooks()
        XCTAssertEqual(model.integrationStatus, .matches)

        try FileManager.default.removeItem(at: relayExecutableURL)
        model.refresh()

        XCTAssertEqual(
            model.integrationStatus,
            .brokenTarget(installed: relayCommand, reason: .missing))
    }

    func testEnsureHooksReadyRepairsBrokenTarget() throws {
        let model = makeModel()
        model.installHooks()
        try FileManager.default.removeItem(at: relayExecutableURL)
        model.refresh()
        guard case .brokenTarget = model.integrationStatus else {
            return XCTFail("precondition: expected brokenTarget")
        }

        try Data("#!/bin/sh\n".utf8).write(to: relayExecutableURL)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: relayExecutableURL.path)
        model.ensureHooksReady()
        XCTAssertEqual(model.integrationStatus, .matches)
    }

    func testRepairUsesLatestRelayInvocationAfterBundleMove() throws {
        let movedRelay = directory.appendingPathComponent("moved/aism-relay")
        try FileManager.default.createDirectory(
            at: movedRelay.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\n".utf8).write(to: movedRelay)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: movedRelay.path)

        let source = InvocationSource(
            RelayInvocation(
                executable: relayExecutableURL.path,
                arguments: ["relay", "--socket", "/tmp/aism.sock"]))
        let model = SettingsModel(
            settingsURL: settingsURL,
            providerHomeURL: directory,
            relayInvocationSource: { source.value },
            settingsStore: SettingsStore(backing: MemoryKeyValueStore()),
            loginStart: LoginStartModel(control: FakeLoginItem()),
            onHotkeyChanged: { _ in .success })
        model.installHooks()
        XCTAssertEqual(model.integrationStatus, .matches)

        source.value = RelayInvocation(
            executable: movedRelay.path, arguments: ["--socket", "/tmp/aism.sock"])
        model.refresh()
        XCTAssertEqual(
            model.integrationStatus,
            .pointsElsewhere(
                installed: RelayInvocation(
                    executable: relayExecutableURL.path,
                    arguments: ["relay", "--socket", "/tmp/aism.sock"]
                ).displayCommand))

        model.repairHooks()
        XCTAssertEqual(model.integrationStatus, .matches)
        XCTAssertEqual(
            HookInstaller.installedRelayCommands(settingsURL: settingsURL),
            [source.value.displayCommand])
    }

    func testRemoveWithMalformedClaudeSettingsReportsFailureNamingClaude() throws {
        try Data("not json".utf8).write(to: settingsURL)
        let backing = MemoryKeyValueStore()
        let model = makeModel(backing: backing)

        model.removeHooks()

        guard case .failure(let text) = model.actionResult else {
            return XCTFail("a blocked provider must not read as success: \(model.actionResult)")
        }
        XCTAssertTrue(text.contains("Claude Code"), text)
        XCTAssertTrue(text.contains("unvollständig"), text)
        // The opt-out stays: a partial removal must not re-enable unattended
        // writes that would restore the providers that were cleaned.
        XCTAssertTrue(SettingsStore(backing: backing).providerSetupOptedOut)
    }

    func testRemoveRecordsTheOptOutAndInstallRevokesIt() {
        let backing = MemoryKeyValueStore()
        let model = makeModel(backing: backing)
        model.installHooks()

        model.removeHooks()
        guard case .success = model.actionResult else {
            return XCTFail("clean removal should succeed: \(model.actionResult)")
        }
        XCTAssertTrue(SettingsStore(backing: backing).providerSetupOptedOut)

        model.installHooks()
        XCTAssertFalse(SettingsStore(backing: backing).providerSetupOptedOut)
    }

    func testDecliningTheIntegrationOnAFreshMacRecordsTheOptOutAndCountsTheOfferAnswered() {
        let backing = MemoryKeyValueStore()
        let model = makeModel(backing: backing)
        XCTAssertTrue(model.declineIntegration(), "nothing installed is not an error")
        let store = SettingsStore(backing: backing)
        XCTAssertTrue(store.providerSetupOptedOut)
        XCTAssertTrue(
            store.providerSetupReofferDeclined,
            "the launch offer must not ask again right after a conscious no")
        XCTAssertNotNil(model.integrationPausedText)
        XCTAssertEqual(model.hookStatus, .missing)
    }

    func testOnboardingAdapterInstallsAndDeclinesThroughTheGlobalControl() {
        let backing = MemoryKeyValueStore()
        let model = makeModel(backing: backing)
        var reconciled = 0
        let adapter = SettingsModelOnboardingIntegration(
            model: model, reconcileProviders: { reconciled += 1 })

        let installed = adapter.install()
        XCTAssertTrue(installed.canContinue)
        XCTAssertNil(installed.warning)
        XCTAssertEqual(reconciled, 1)
        XCTAssertEqual(model.hookStatus, .complete)
        XCTAssertFalse(SettingsStore(backing: backing).providerSetupOptedOut)

        let declined = adapter.decline()
        XCTAssertTrue(declined.canContinue)
        XCTAssertEqual(model.hookStatus, .missing)
        XCTAssertTrue(SettingsStore(backing: backing).providerSetupOptedOut)
    }

    func testPartialRemovalFailureNamesEveryBlockedOrDegradedProvider() {
        let text = SettingsModel.partialRemovalFailure([
            ProviderIntegrationResult(provider: "claude-code", state: .configured),
            ProviderIntegrationResult(
                provider: "codex", state: .blocked, reason: .unreadableConfiguration),
            ProviderIntegrationResult(
                provider: "kimi-code", state: .degraded, reason: .malformedConfiguration),
            ProviderIntegrationResult(provider: "grok", state: .notDetected),
        ])
        XCTAssertEqual(
            text,
            "Entfernen unvollständig. Nicht bereinigt: Codex (Konfiguration nicht lesbar), "
                + "Kimi Code (Konfiguration fehlerhaft). Deren Einträge können noch aktiv "
                + "sein. Die automatische Einrichtung bleibt pausiert.")
        XCTAssertNil(
            SettingsModel.partialRemovalFailure([
                ProviderIntegrationResult(provider: "claude-code", state: .unchanged)
            ]))
    }

    func testRemovalConfirmationNamesEveryProviderRemoveReaches() {
        let reached = ProviderIntegrationManager.uninstallAll(
            paths: ProviderConfigurationPaths(root: directory, claude: settingsURL),
            relayInvocation: RelayInvocation(executable: relayExecutableURL.path)
        )
        .map(\.provider)
        XCTAssertEqual(SettingsModel.removalProviderIDs, reached)
        for id in reached {
            XCTAssertTrue(
                SettingsModel.removalConfirmationMessage.contains(
                    AIProviderCatalog.displayName(for: id)), id)
        }
    }

    func testRemoveShowsAutomaticSetupAsPausedAndInstallResumesIt() {
        let backing = MemoryKeyValueStore()
        let model = makeModel(backing: backing)
        XCTAssertFalse(model.integrationPaused)
        XCTAssertNil(model.integrationPausedText)

        model.removeHooks()
        XCTAssertTrue(model.integrationPaused)
        XCTAssertEqual(
            model.integrationPausedText,
            "Automatische Einrichtung pausiert: Du hast die Integration entfernt. "
                + "AISessionMonitor richtet nichts von selbst ein, bis du „Installieren“ wählst.")

        model.installHooks()
        XCTAssertFalse(model.integrationPaused)
        XCTAssertNil(model.integrationPausedText)
    }

    func testAPersistedOptOutIsVisibleOnOpen() throws {
        let backing = MemoryKeyValueStore()
        try SettingsStore(backing: backing).recordProviderSetupOptOut()
        XCTAssertTrue(makeModel(backing: backing).integrationPaused)
    }

    func testClearTransientFeedbackDropsTheActionResultAndHotkeyMessage() {
        let model = makeModel()
        model.installHooks()
        model.applyHotkeySpec("m")
        XCTAssertNotEqual(model.actionResult, .none)
        XCTAssertNotNil(model.hotkeyError)

        model.clearTransientFeedback()

        XCTAssertEqual(model.actionResult, .none)
        XCTAssertNil(model.hotkeyError)
    }

    func testClearTransientFeedbackKeepsTheInactiveHotkeyState() {
        let model = makeModel()
        model.reportRegistration(.conflict)
        model.clearTransientFeedback()
        XCTAssertNotNil(model.hotkeyInactiveReason)
    }

    func testFailedActionSurfacesFailureResult() throws {
        try Data("not json".utf8).write(to: settingsURL)
        let model = makeModel()
        model.installHooks()
        guard case .failure = model.actionResult else { return XCTFail("expected failure") }
    }

    /// Settings › Allgemein › "Nutzungslimits im Panel": on by default,
    /// persisted when switched off.
    func testUsageButtonIsShownByDefaultAndRemembered() {
        let backing = MemoryKeyValueStore()
        let model = makeModel(backing: backing)
        XCTAssertTrue(model.showsUsageButton)
        model.setShowsUsageButton(false)
        XCTAssertFalse(model.showsUsageButton)
        XCTAssertFalse(makeModel(backing: backing).showsUsageButton, "survives a restart")
    }

    /// A closed window opens on Allgemein (operator decision 2026-10-01); a
    /// page another surface asked for (the usage overview's sign-in link) wins.
    func testSettingsOpenOnAllgemeinUnlessAPageWasRequested() {
        let model = makeModel()
        model.prepareForOpening(windowIsOpen: false)
        XCTAssertEqual(model.consumeRequestedPane(), .general)
        model.request(.providers)
        model.prepareForOpening(windowIsOpen: false)
        XCTAssertEqual(model.consumeRequestedPane(), .providers)
    }

    /// Showing the window while it is open keeps the page the user is on
    /// (operator feedback 2026-10-03): no request, so the view does not switch.
    func testShowingAnOpenWindowKeepsTheCurrentPage() {
        let model = makeModel()
        model.prepareForOpening(windowIsOpen: true)
        XCTAssertNil(model.requestedPane)
        XCTAssertNil(model.consumeRequestedPane())
    }

    /// An explicit page request switches even when the window is open.
    func testExplicitRequestSwitchesAnOpenWindow() {
        let model = makeModel()
        model.request(.permissions)
        model.prepareForOpening(windowIsOpen: true)
        XCTAssertEqual(model.consumeRequestedPane(), .permissions)
    }

    /// A requested page is handed out once, so it also reaches an already
    /// open window and does not stick.
    func testRequestedPageIsConsumedOnce() {
        let model = makeModel()
        model.request(.providers)
        XCTAssertEqual(model.consumeRequestedPane(), .providers)
        XCTAssertNil(model.consumeRequestedPane())
    }
}
