import Foundation
import Combine
import DomainCore
import InstallerKit
import UIModel

/// Pure settings logic for the settings window: hook management, hotkey
/// validation/persistence, login-start delegation. All system effects go
/// through injected boundaries (settingsURL file, KeyValueStore backing,
/// LoginItemControlling, onHotkeyChanged callback), so this is unit-testable.
@MainActor
public final class SettingsModel: ObservableObject {

    public enum ActionResult: Equatable {
        case none
        case success(String)
        case failure(String)
    }

    @Published public private(set) var hookStatus: HookInstaller.HookInstallationStatus
    @Published public private(set) var integrationStatus: IntegrationStatus
    @Published public private(set) var actionResult: ActionResult = .none
    /// A page another surface asked for. The settings view switches to it and
    /// clears it, which works on an already open window, unlike a value
    /// passed at construction.
    @Published public private(set) var requestedPane: SettingsPane?
    /// Whether the panel header shows the usage-limits button.
    @Published public private(set) var showsUsageButton: Bool

    public func setShowsUsageButton(_ shows: Bool) {
        settingsStore.hidesUsageButton = !shows
        showsUsageButton = shows
    }

    public func request(_ pane: SettingsPane) { requestedPane = pane }

    /// Called each time the window is shown. A closed window opens on
    /// Allgemein unless another surface asked for a page (operator decision
    /// 2026-10-01). A window that is still open keeps the page the user is on
    /// (operator feedback 2026-10-03); only an explicit request switches it.
    public func prepareForOpening(windowIsOpen: Bool) {
        if requestedPane == nil, !windowIsOpen { requestedPane = .general }
    }
    public func consumeRequestedPane() -> SettingsPane? {
        defer { requestedPane = nil }
        return requestedPane
    }
    @Published public private(set) var hotkeyDisplay: String
    @Published public private(set) var hotkeyDisabled: Bool
    @Published public private(set) var hotkeyError: String?
    /// Why the configured chord is not registered right now, or nil when it
    /// is live (or deliberately disabled). Unlike `hotkeyError` this is state,
    /// not feedback on the last action: it outlives closing the window.
    @Published public private(set) var hotkeyInactiveReason: String?
    /// Per-provider account mode for the hover-card usage section.
    @Published public private(set) var usageAccountModes: [String: UsageAccountMode] = [:]
    /// Current local integration facts for provider-specific settings rows.
    @Published public private(set) var providerIntegrations: [ProviderIntegrationResult] = []
    /// True while a standing opt-out ("Entfernen") keeps every unattended
    /// provider setup from running. Re-read on every refresh.
    @Published public private(set) var integrationPaused = false
    /// Newest first. Makes every unattended write to settings.json reviewable.
    @Published public private(set) var repairHistory: [RepairNotice] = []
    /// Dots or animated state symbols in the panel.
    @Published public private(set) var signalPresentation: SignalPresentation

    /// Providers always listed under "Nutzung in der Hoverkarte": their
    /// local files carry usage or exact quota data today.
    nonisolated public static let usageCapableProviders: [(id: String, displayName: String)] = [
        (id: "claude-code", displayName: "Claude Code"),
        (id: "codex", displayName: "Codex"),
    ]

    /// Catalog client ids without a session producer: a stored API key must not
    /// add a dead hover-card usage picker for them.
    nonisolated static let inertHoverProviderIDs: Set<String> = ["deepseek", "glm"]

    /// The hover-usage picker rows: the usage-capable providers, then every
    /// catalog provider with a live session or a stored API key (excluding
    /// clients without session producers), in catalog order. Ids are session
    /// provider ids, the key of the stored mode. Routers without a client
    /// (OpenRouter) have no sessions to show.
    nonisolated public static func hoverUsageProviders(
        sessionProviderIDs: Set<String>,
        keyStoredProviderIDs: Set<String>
    ) -> [(id: String, displayName: String)] {
        var rows = usageCapableProviders
        for descriptor in UsageAccountCatalog.all {
            guard let id = descriptor.clientProviderID,
                !Self.inertHoverProviderIDs.contains(id),
                !rows.contains(where: { $0.id == id }),
                sessionProviderIDs.contains(id) || keyStoredProviderIDs.contains(id)
            else { continue }
            rows.append((id: id, displayName: descriptor.displayName))
        }
        return rows
    }

    /// "Abo" needs a subscription quota source (Claude status line, Codex
    /// rollouts); every other provider offers Automatisch and API only.
    nonisolated public static func allowedUsageModes(for providerID: String) -> [UsageAccountMode] {
        switch UsageAccountCatalog.account(forClientProvider: providerID)?.quotaSource {
        case .claudeStatusLine?, .codexRollout?: return UsageAccountMode.allCases
        default: return [.auto, .api]
        }
    }

    /// A stored mode the provider does not offer reads as `.auto`.
    nonisolated public static func normalizedUsageMode(
        _ mode: UsageAccountMode, for providerID: String
    ) -> UsageAccountMode {
        allowedUsageModes(for: providerID).contains(mode) ? mode : .auto
    }

    public let loginStart: LoginStartModel

    private let settingsURL: URL
    /// Root of the provider configuration directories, so removal can reach
    /// every provider instead of only Claude.
    private let providerHomeURL: URL
    private let relayInvocationSource: () -> RelayInvocation
    private let settingsStore: SettingsStore
    private let onHotkeyChanged: (HotkeyConfig?) -> HotkeyRegistrationResult
    private let onHealthChanged: () -> Void
    private let repairHistorySource: () -> [RepairNotice]
    private let providerIntegrationSource: () -> [ProviderIntegrationResult]

    public convenience init(
        settingsURL: URL,
        providerHomeURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        relayInvocation: RelayInvocation,
        settingsStore: SettingsStore,
        loginStart: LoginStartModel,
        onHotkeyChanged: @escaping (HotkeyConfig?) -> HotkeyRegistrationResult,
        onHealthChanged: @escaping () -> Void = {},
        repairHistory repairHistorySource: @escaping () -> [RepairNotice] = { [] },
        providerIntegrations providerIntegrationSource:
            @escaping () -> [ProviderIntegrationResult] = { [] }
    ) {
        self.init(
            settingsURL: settingsURL,
            providerHomeURL: providerHomeURL,
            relayInvocationSource: { relayInvocation },
            settingsStore: settingsStore,
            loginStart: loginStart,
            onHotkeyChanged: onHotkeyChanged,
            onHealthChanged: onHealthChanged,
            repairHistory: repairHistorySource,
            providerIntegrations: providerIntegrationSource)
    }

    public init(
        settingsURL: URL,
        providerHomeURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        relayInvocationSource: @escaping () -> RelayInvocation,
        settingsStore: SettingsStore,
        loginStart: LoginStartModel,
        onHotkeyChanged: @escaping (HotkeyConfig?) -> HotkeyRegistrationResult,
        onHealthChanged: @escaping () -> Void = {},
        repairHistory repairHistorySource: @escaping () -> [RepairNotice] = { [] },
        providerIntegrations providerIntegrationSource:
            @escaping () -> [ProviderIntegrationResult] = { [] }
    ) {
        let relayInvocation = relayInvocationSource()
        self.settingsURL = settingsURL
        self.providerHomeURL = providerHomeURL
        self.relayInvocationSource = relayInvocationSource
        self.settingsStore = settingsStore
        self.loginStart = loginStart
        self.onHotkeyChanged = onHotkeyChanged
        self.onHealthChanged = onHealthChanged
        self.repairHistorySource = repairHistorySource
        self.providerIntegrationSource = providerIntegrationSource
        self.repairHistory = repairHistorySource().reversed()
        self.providerIntegrations = providerIntegrationSource()
        self.integrationPaused = settingsStore.providerSetupOptedOut
        let snapshot = HookInstaller.snapshot(
            settingsURL: settingsURL, relayInvocation: relayInvocation)
        self.hookStatus = snapshot.status
        self.integrationStatus = RelayPathCheck.live(
            installedRelayCommands: snapshot.installedRelayCommands,
            expected: relayInvocation.displayCommand)
        self.hotkeyDisabled = settingsStore.hotkeyDisabled
        self.showsUsageButton = !settingsStore.hidesUsageButton
        self.signalPresentation = settingsStore.signalPresentation
        let stored = settingsStore.hotkeySpec.flatMap { try? HotkeyConfig.parse($0) }
        self.hotkeyDisplay = (stored ?? .defaultToggle).display
        var modes: [String: UsageAccountMode] = [:]
        let providerIDs =
            Self.usageCapableProviders.map(\.id)
            + UsageAccountCatalog.all.compactMap(\.clientProviderID)
        for providerID in providerIDs where modes[providerID] == nil {
            let stored = settingsStore.usageAccountMode(for: providerID)
            let normalized = Self.normalizedUsageMode(stored, for: providerID)
            if normalized != stored {
                settingsStore.setUsageAccountMode(normalized, for: providerID)
            }
            modes[providerID] = normalized
        }
        self.usageAccountModes = modes
        // A chord stored before the reserved-chord policy existed is not
        // registered: launch falls back to the default, like any other stored
        // value that no longer parses, and the stored value stays untouched.
        if let spec = settingsStore.hotkeySpec, !settingsStore.hotkeyDisabled,
            Self.isReservedSpec(spec)
        {
            self.hotkeyError =
                "Die gespeicherte Kombination ist reserviert. "
                + "\(HotkeyConfig.defaultToggle.display) wird verwendet."
        }
    }

    private static func isReservedSpec(_ spec: String) -> Bool {
        do {
            _ = try HotkeyConfig.parse(spec)
            return false
        } catch HotkeyParseError.reserved {
            return true
        } catch {
            return false
        }
    }

    public func usageAccountMode(for providerID: String) -> UsageAccountMode {
        usageAccountModes[providerID] ?? .auto
    }

    /// Persists first, then publishes: a write that fails must never look
    /// applied in the UI.
    public func setUsageAccountMode(_ mode: UsageAccountMode, for providerID: String) {
        let normalized = Self.normalizedUsageMode(mode, for: providerID)
        settingsStore.setUsageAccountMode(normalized, for: providerID)
        usageAccountModes[providerID] = normalized
    }

    /// Persists first, then publishes, like the account mode above.
    public func setSignalPresentation(_ presentation: SignalPresentation) {
        settingsStore.signalPresentation = presentation
        signalPresentation = presentation
    }

    public convenience init(
        settingsURL: URL,
        relayCommand: String,
        settingsStore: SettingsStore,
        loginStart: LoginStartModel,
        onHotkeyChanged: @escaping (HotkeyConfig?) -> HotkeyRegistrationResult
    ) {
        let invocation =
            RelayInvocation.parsingLegacyCommand(relayCommand)
            ?? RelayInvocation(executable: relayCommand, arguments: [])
        self.init(
            settingsURL: settingsURL,
            relayInvocation: invocation,
            settingsStore: settingsStore,
            loginStart: loginStart,
            onHotkeyChanged: onHotkeyChanged,
            onHealthChanged: {})
    }

    public func refresh() {
        let relayInvocation = relayInvocationSource()
        let snapshot = HookInstaller.snapshot(
            settingsURL: settingsURL, relayInvocation: relayInvocation)
        hookStatus = snapshot.status
        integrationStatus = RelayPathCheck.live(
            installedRelayCommands: snapshot.installedRelayCommands,
            expected: relayInvocation.displayCommand)
        repairHistory = repairHistorySource().reversed()
        providerIntegrations = providerIntegrationSource()
        integrationPaused = settingsStore.providerSetupOptedOut
        loginStart.refresh()
    }

    /// Anbieter-pane notice while automatic setup is paused, nil otherwise.
    public var integrationPausedText: String? {
        guard integrationPaused else { return nil }
        return "Automatische Einrichtung pausiert: Du hast die Integration entfernt. "
            + "AISessionMonitor richtet nichts von selbst ein, bis du „Installieren“ wählst."
    }

    // MARK: Hook actions

    /// An explicit install is a new decision by the same user, so it clears
    /// an earlier opt-out and lets unattended maintenance run again.
    public func installHooks() {
        runHookAction("Hooks installiert") {
            // Refuse before touching provider settings if the attended action
            // cannot safely withdraw every readable representation afterwards.
            try self.settingsStore.validateProviderSetupOptOutRevocation()
            // Install first: clearing the opt-out before it succeeds would
            // re-enable unattended writes after an install the user was just
            // told had failed.
            let outcome = try HookInstaller.install(
                settingsURL: self.settingsURL,
                relayInvocation: self.relayInvocationSource())
            try self.settingsStore.revokeProviderSetupOptOut()
            self.settingsStore.providerSetupReofferDeclined = false
            AutomaticWriteGuard.shared.resumeAfterInstall()
            return outcome
        }
    }

    /// First-run repair path: install missing entries and replace stale AISM
    /// relay paths while preserving unrelated user hooks.
    public func ensureHooksReady() {
        refresh()
        if case .complete = hookStatus, case .matches = integrationStatus { return }
        repairHooks()
    }

    public func repairHooks() {
        runHookAction("Hooks repariert") {
            try HookInstaller.repair(
                settingsURL: settingsURL,
                relayInvocation: relayInvocationSource())
        }
    }

    /// Removes AISM's entries from every provider, not only Claude, and stops
    /// the unattended reconcile for the rest of the process. Without that stop
    /// the 60-second tick would restore what the user just removed, within a
    /// minute, and the uninstall would look broken rather than overruled.
    ///
    /// Ordering: the opt-out is recorded before any provider file is touched
    /// and stays recorded when a provider cannot be cleaned. A partial removal
    /// therefore never re-enables unattended writes; instead the result is a
    /// failure that names every provider whose entries may still be active.
    public func removeHooks() {
        runHookAction("Hooks entfernt") {
            let relayInvocation = self.relayInvocationSource()
            // Persisted, not just held in memory: an uninstall that the next
            // launch undoes is not an uninstall. The launch path offers to set
            // things up again rather than doing it silently.
            try self.settingsStore.recordProviderSetupOptOut()
            self.settingsStore.providerSetupReofferDeclined = false
            AutomaticWriteGuard.shared.suspendForUninstall()
            let results = ProviderIntegrationManager.uninstallAll(
                paths: ProviderConfigurationPaths(
                    root: self.providerHomeURL, claude: self.settingsURL),
                relayInvocation: relayInvocation)
            if let failure = Self.partialRemovalFailure(results) {
                throw PartialRemoval(message: failure)
            }
            let claude = results.first { $0.provider == "claude-code" }
            let changed = results.contains { $0.state == .configured }
            return HookInstaller.Outcome(
                changed: changed,
                backupURL: claude?.backupFileName.map {
                    self.settingsURL.deletingLastPathComponent().appendingPathComponent($0)
                })
        }
    }

    /// "No" to the integration consent in setup: the same removal and standing
    /// opt-out as "Entfernen", and the launch offer counts as answered, so the
    /// app does not ask again on the next start. Returns whether the opt-out is
    /// recorded; only then is it safe to carry on without integration.
    @discardableResult
    public func declineIntegration() -> Bool {
        removeHooks()
        guard settingsStore.providerSetupOptedOut else { return false }
        settingsStore.providerSetupReofferDeclined = true
        return true
    }

    /// Every provider "Entfernen" reaches, in the order `uninstallAll` visits
    /// them. The confirmation names exactly these.
    public static let removalProviderIDs = [
        "claude-code", "codex", "gemini-cli", "grok", "kimi-code", "qwen-code", "opencode",
        "mimo-code", "muse-code", "cursor", "antigravity",
        "cline", "droid", "mistral-vibe",
    ]

    public static var removalConfirmationTitle: String {
        "Integration für alle Anbieter entfernen?"
    }

    public static var removalConfirmationMessage: String {
        let names = removalProviderIDs.map { AIProviderCatalog.displayName(for: $0) }
        return "AISessionMonitor entfernt seine Einträge aus "
            + names.joined(separator: ", ")
            + ". Diese Anbieter melden danach keinen Status mehr. Die automatische "
            + "Einrichtung bleibt aus, bis du „Installieren“ wählst."
    }

    /// German failure text naming every provider whose removal was blocked or
    /// degraded, or nil when every provider was cleaned or not present.
    static func partialRemovalFailure(_ results: [ProviderIntegrationResult]) -> String? {
        let failed = results.filter { $0.state == .blocked || $0.state == .degraded }
        guard !failed.isEmpty else { return nil }
        let parts = failed.map { result in
            "\(AIProviderCatalog.displayName(for: result.provider)) "
                + "(\(removalReasonText(result.reason)))"
        }
        return "Entfernen unvollständig. Nicht bereinigt: "
            + parts.joined(separator: ", ")
            + ". Deren Einträge können noch aktiv sein. Die automatische Einrichtung "
            + "bleibt pausiert."
    }

    private static func removalReasonText(_ reason: ProviderConfigurationReason) -> String {
        switch reason {
        case .malformedConfiguration: return "Konfiguration fehlerhaft"
        case .unreadableConfiguration: return "Konfiguration nicht lesbar"
        case .managedPolicy: return "durch Richtlinie verwaltet"
        case .configurationConflict: return "Konfigurationskonflikt"
        default: return "nicht bereinigt"
        }
    }

    private struct PartialRemoval: Error {
        let message: String
    }

    private func runHookAction(_ successText: String, _ action: () throws -> HookInstaller.Outcome) {
        do {
            let outcome = try action()
            var text = outcome.changed ? successText : "Keine Änderung nötig"
            if let backup = outcome.backupURL { text += " (Backup: \(backup.lastPathComponent))" }
            actionResult = .success(text)
        } catch let partial as PartialRemoval {
            actionResult = .failure(partial.message)
        } catch {
            actionResult = .failure("Aktion fehlgeschlagen: \(error.localizedDescription)")
        }
        refresh()
        onHealthChanged()
    }

    // MARK: Hotkey

    /// What the settings row shows. A chord that is not registered never
    /// reads as the live binding.
    public var hotkeyStatusText: String {
        if hotkeyDisabled { return "deaktiviert" }
        guard let reason = hotkeyInactiveReason else { return hotkeyDisplay }
        return "\(hotkeyDisplay), nicht aktiv: \(reason)"
    }

    /// Records the outcome of a registration that happened outside this
    /// model: the launch registration, or restoring the chord after a
    /// capture. A disabled hotkey has nothing to report.
    public func reportRegistration(_ result: HotkeyRegistrationResult) {
        guard !hotkeyDisabled else {
            hotkeyInactiveReason = nil
            return
        }
        hotkeyInactiveReason = result.message
    }

    public func applyHotkeySpec(_ spec: String) {
        do {
            let config = try HotkeyConfig.parse(spec)
            if !hotkeyDisabled {
                let result = onHotkeyChanged(config)
                guard result == .success else {
                    // A failed registration must not become the stored value:
                    // otherwise the settings claim a binding that is not live.
                    hotkeyError = result.message
                    return
                }
            }
            settingsStore.hotkeySpec = spec
            hotkeyDisplay = config.display
            if !hotkeyDisabled { hotkeyInactiveReason = nil }
            // Stored while disabled means unvalidated. Enabling validates it,
            // and an occupied chord surfaces there instead of failing silently.
            hotkeyError = hotkeyDisabled ? "Wird beim Aktivieren geprüft" : nil
        } catch {
            // Invalid input never touches the stored value or registration.
            hotkeyError = Self.describeHotkeyError(error)
        }
    }

    /// While the recorder listens, the registered chord must not swallow the
    /// very keypress being recorded, so the registration is released for the
    /// duration of the capture. A disabled hotkey has no registration to
    /// release.
    public func suspendHotkeyForCapture() {
        guard !hotkeyDisabled else { return }
        _ = onHotkeyChanged(nil)
    }

    /// Restores the stored chord (or the default) after a cancelled capture,
    /// or after a captured chord failed to register.
    public func resumeHotkeyAfterCapture() {
        guard !hotkeyDisabled else { return }
        let configured =
            settingsStore.hotkeySpec
            .flatMap { try? HotkeyConfig.parse($0) } ?? .defaultToggle
        reportRegistration(onHotkeyChanged(configured))
    }

    /// A cancelled capture restores the chord and drops the hint of the
    /// abandoned attempt; a failed registration during the restore is kept
    /// as inactive state, not as a message.
    public func cancelHotkeyCapture() {
        hotkeyError = nil
        resumeHotkeyAfterCapture()
    }

    /// Feedback on the last action belongs to the session that caused it.
    /// Called when the settings window closes, so a later open never shows
    /// an old or foreign result (for example a repair started from the panel)
    /// as if it had just happened. State such as `hotkeyInactiveReason` stays.
    public func clearTransientFeedback() {
        actionResult = .none
        hotkeyError = nil
    }

    public func setHotkeyDisabled(_ disabled: Bool) {
        if disabled {
            _ = onHotkeyChanged(nil)
            settingsStore.hotkeyDisabled = true
            hotkeyDisabled = true
            hotkeyInactiveReason = nil
            hotkeyError = nil
            return
        }
        let configuredHotkey =
            settingsStore.hotkeySpec
            .flatMap { try? HotkeyConfig.parse($0) } ?? .defaultToggle
        let result = onHotkeyChanged(configuredHotkey)
        guard result == .success else {
            hotkeyError = result.message
            return
        }
        settingsStore.hotkeyDisabled = false
        hotkeyDisabled = false
        hotkeyInactiveReason = nil
        hotkeyError = nil
    }

    static func describeHotkeyError(_ error: Error) -> String {
        switch error {
        case HotkeyParseError.empty:
            return "Eingabe leer oder unvollständig"
        case HotkeyParseError.malformedSeparator:
            return "Tastenkombination enthält einen leeren Teil"
        case HotkeyParseError.noModifier:
            return "Mindestens eine Modifikatortaste angeben (cmd, opt, ctrl, shift)"
        case HotkeyParseError.multipleKeys:
            return "Genau eine Buchstabentaste angeben"
        case HotkeyParseError.unknownKey(let token):
            return "Unbekannte Taste: \(token)"
        case HotkeyParseError.reserved:
            return HotkeyConfig.reservedMessage
        default:
            return "Ungültige Eingabe"
        }
    }
}
