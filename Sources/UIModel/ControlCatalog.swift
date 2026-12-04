import DomainCore

/// Which window a control lives in.
public enum ControlSurface: String, CaseIterable, Sendable {
    case settings
    case onboarding
    /// The compact rail, its header, its empty states and its toasts.
    case panel
    /// The expanded session board.
    case board
    /// The usage overview.
    case usage
    /// The support diagnostics window (Option menu).
    case diagnostics
}

/// The catalog's classification of a control; the UI layer maps its richer
/// kinds (a presented sheet's name, a link's URL) onto this.
public enum ControlCatalogKind: String, Sendable {
    case action
    case toggle
    case picker
    case presents
    case link
}

/// Where the suffixes of a dynamic id come from.
public enum ControlIDSuffixSource: Equatable, Sendable {
    /// Every usage account (`UsageAccountCatalog.all`). Since the
    /// browser-first sign-in (ADR-021 amendment 2026-10-24) every row starts
    /// its catalog route directly, so no sign-in family is narrower.
    case accounts
    /// The providers with a hover-usage mode setting.
    case usageCapableProviders
    /// Clients AISM keeps no usage account for
    /// (`UsageAccountCatalog.unsupported`, plan F7).
    case unsupportedAccounts
    /// Session storage keys: runtime data, no catalog can list them.
    case sessions
}

/// One control, or one family of controls that share a prefix.
public struct ControlID: Equatable, Sendable {
    /// The full id, or for a dynamic entry the prefix up to and including
    /// the dot before the suffix.
    public let id: String
    public let surface: ControlSurface
    public let kind: ControlCatalogKind
    /// Nil for a fixed id; otherwise where the suffixes come from.
    public let dynamic: ControlIDSuffixSource?

    public init(
        _ id: String, surface: ControlSurface, kind: ControlCatalogKind = .action,
        dynamic: ControlIDSuffixSource? = nil
    ) {
        self.id = id
        self.surface = surface
        self.kind = kind
        self.dynamic = dynamic
    }

    public var isDynamic: Bool { dynamic != nil }

    /// Whether a recorded id is this entry or one of its expansions. The
    /// prefix rule also admits an account instance (`providers.details.claude@2`,
    /// plan P8): the suffix sources below list instance 1 only, the rendered
    /// controls of further instances still belong to the same family.
    public func matches(_ recorded: String) -> Bool {
        isDynamic ? recorded.hasPrefix(id) && recorded.count > id.count : recorded == id
    }
}

/// Every control a user can operate, by surface. A control the inventory
/// tests record that is missing here fails them; an entry here that no view
/// renders is caught by the exact-set assertions of the same tests.
public enum ControlCatalog {
    /// The providers whose hover-usage mode the settings offer. Mirrors
    /// `SettingsModel.usageCapableProviders` (AppCore), which the settings
    /// rules test compares against this list.
    public static let usageCapableProviderIDs = ["claude-code", "codex"]

    public static let all: [ControlID] = settings + onboarding + panel + board + usage + diagnostics

    public static let settings: [ControlID] = [
        // Allgemein
        ControlID("general.startAtLogin", surface: .settings, kind: .toggle),
        ControlID("general.approveLoginItem", surface: .settings),
        ControlID("general.recordShortcut", surface: .settings),
        ControlID("general.cancelRecording", surface: .settings),
        ControlID("general.removeShortcut", surface: .settings),
        ControlID("general.usageButton", surface: .settings, kind: .toggle),
        ControlID("general.signalPresentation", surface: .settings, kind: .picker),
        ControlID("general.resetPanelPosition", surface: .settings),
        ControlID(
            "general.hoverUsage.", surface: .settings, kind: .picker,
            dynamic: .usageCapableProviders),
        // Anbieter
        ControlID("providers.refresh", surface: .settings),
        ControlID("providers.cancelSignIn.", surface: .settings, dynamic: .accounts),
        ControlID("providers.details.", surface: .settings, kind: .presents, dynamic: .accounts),
        ControlID("providers.signIn.", surface: .settings, dynamic: .accounts),
        ControlID("providers.authorize.", surface: .settings, dynamic: .accounts),
        ControlID(
            "providers.removeStoredKey.", surface: .settings, kind: .presents,
            dynamic: .unsupportedAccounts),
        // Anbieterdetails (sheet)
        ControlID("detail.done", surface: .settings),
        ControlID("detail.cancelSignIn", surface: .settings),
        ControlID("detail.signIn", surface: .settings),
        // OpenRouter's browser sign-in (OAuth PKCE, ADR-021 amended decision 4).
        ControlID("detail.browserSignIn", surface: .settings),
        ControlID("detail.cancelBrowserSignIn", surface: .settings),
        // Claude's API-billing variant of the same background login (P7).
        ControlID("detail.consoleSignIn", surface: .settings),
        // A client that signs in only inside its own TUI (P7): a visible
        // Terminal runs it, the user types the documented instruction.
        ControlID("detail.terminalSignIn", surface: .settings),
        // A Terminal route whose login is a command line (`muse login`):
        // copies the command the sheet shows, nothing else.
        ControlID("detail.copyTerminalCommand", surface: .settings),
        // The key-page route (ADR-021 amendment 2026-10-24, route c): opens
        // the provider's official key page; the key is pasted below.
        ControlID("detail.keyPageSignIn", surface: .settings),
        ControlID("detail.signOut", surface: .settings, kind: .presents),
        ControlID("detail.keyPage", surface: .settings, kind: .link),
        ControlID("detail.removeKey", surface: .settings, kind: .presents),
        ControlID("detail.saveKey", surface: .settings),
        ControlID("detail.replaceKey", surface: .settings),
        ControlID("detail.cancelReplaceKey", surface: .settings),
        ControlID("detail.authorizeKey", surface: .settings),
        // The stored key goes to the client on stdin (Codex, ADR-021 A1),
        // behind a confirmation that it replaces the client's own sign-in.
        ControlID("detail.handKeyToClient", surface: .settings, kind: .presents),
        // Organisation (ADR-021 amendment 2026-10-08): the admin key's own section
        ControlID("detail.organization.add", surface: .settings),
        ControlID("detail.organization.keyPage", surface: .settings, kind: .link),
        ControlID("detail.organization.cancel", surface: .settings),
        ControlID("detail.organization.save", surface: .settings),
        ControlID("detail.organization.remove", surface: .settings, kind: .presents),
        ControlID("detail.organization.replace", surface: .settings),
        ControlID("detail.organization.authorize", surface: .settings),
        // Konten (plan P8b): further account instances per provider
        ControlID("detail.instances.add", surface: .settings),
        ControlID("detail.instances.cancel", surface: .settings),
        ControlID("detail.instances.save", surface: .settings),
        ControlID("detail.instances.remove", surface: .settings, kind: .presents),
        // Berechtigungen
        ControlID("permissions.requestAccessibility", surface: .settings),
        ControlID("permissions.openAccessibility", surface: .settings),
        ControlID("permissions.requestScreenRecording", surface: .settings),
        ControlID("permissions.openScreenRecording", surface: .settings),
        ControlID("permissions.openAutomation", surface: .settings),
        ControlID("permissions.openLoginItems", surface: .settings),
        // Datenschutz
        ControlID("privacy.revealInFinder", surface: .settings),
        ControlID("privacy.deleteSessionData", surface: .settings, kind: .presents),
        ControlID("privacy.reintegrate", surface: .settings),
        ControlID("privacy.removeFromTools", surface: .settings, kind: .presents),
        // Über AISM
        ControlID("about.copyRevision", surface: .settings),
        ControlID("about.checkForUpdates", surface: .settings),
        ControlID("about.openOnboarding", surface: .settings),
        ControlID("about.openSupport", surface: .settings),
    ]

    public static let onboarding: [ControlID] = [
        ControlID("onboarding.back", surface: .onboarding),
        ControlID("onboarding.next", surface: .onboarding),
        ControlID("onboarding.finish", surface: .onboarding),
        ControlID("onboarding.openProviders", surface: .onboarding),
        ControlID("onboarding.integrationConsent", surface: .onboarding, kind: .toggle),
        ControlID("onboarding.requestAccessibility", surface: .onboarding),
        ControlID("onboarding.openAccessibility", surface: .onboarding),
        ControlID("onboarding.openAutomation", surface: .onboarding),
        ControlID("onboarding.requestScreenRecording", surface: .onboarding),
        ControlID("onboarding.openScreenRecording", surface: .onboarding),
        ControlID("onboarding.approveLoginItem", surface: .onboarding),
        ControlID("onboarding.startAtLogin", surface: .onboarding, kind: .toggle),
        ControlID("onboarding.signalPresentation", surface: .onboarding, kind: .picker),
        ControlID("onboarding.rerunSelfTest", surface: .onboarding),
        ControlID("onboarding.openSettingsAfterFailure", surface: .onboarding),
        ControlID("onboarding.openSettingsAfterDecline", surface: .onboarding),
    ]

    public static let panel: [ControlID] = [
        // Header
        ControlID("panel.usage", surface: .panel),
        ControlID("panel.expand", surface: .panel),
        ControlID("panel.settings", surface: .panel),
        ControlID("panel.close", surface: .panel),
        // Rail
        ControlID("panel.session.", surface: .panel, dynamic: .sessions),
        ControlID("panel.markSeen.", surface: .panel, dynamic: .sessions),
        ControlID("panel.emptyState.openSettings", surface: .panel),
        // Accessory toasts
        ControlID("panel.toast.primary", surface: .panel),
        ControlID("panel.toast.secondary", surface: .panel),
        ControlID("panel.toast.return", surface: .panel),
        ControlID("panel.health.openSettings", surface: .panel),
    ]

    public static let board: [ControlID] = [
        ControlID("board.collapse", surface: .board),
        ControlID("board.settings", surface: .board),
        ControlID("board.close", surface: .board),
        ControlID("board.row.", surface: .board, dynamic: .sessions),
        ControlID("board.open.", surface: .board, dynamic: .sessions),
        ControlID("board.markSeen.", surface: .board, dynamic: .sessions),
        ControlID("board.emptyState.openSettings", surface: .board),
    ]

    public static let usage: [ControlID] = [
        ControlID("usage.refresh", surface: .usage),
        ControlID("usage.collapse", surface: .usage),
        ControlID("usage.settings", surface: .usage),
        ControlID("usage.close", surface: .usage),
        ControlID("usage.signInSettings", surface: .usage),
    ]

    public static let diagnostics: [ControlID] = [
        ControlID("diagnostics.refresh", surface: .diagnostics),
        ControlID("diagnostics.copy", surface: .diagnostics),
        ControlID("diagnostics.save", surface: .diagnostics, kind: .presents),
    ]

    /// The catalog entry a recorded id belongs to, on the given surface.
    public static func entry(for recorded: String, surface: ControlSurface) -> ControlID? {
        all.first { $0.surface == surface && $0.matches(recorded) }
    }

    public static func contains(_ recorded: String, surface: ControlSurface) -> Bool {
        entry(for: recorded, surface: surface) != nil
    }

    /// The suffixes a dynamic source produces today, or nil for runtime data.
    public static func suffixes(for source: ControlIDSuffixSource) -> [String]? {
        switch source {
        case .accounts:
            return UsageAccountCatalog.all.map(\.id)
        case .usageCapableProviders:
            return usageCapableProviderIDs
        case .unsupportedAccounts:
            return UsageAccountCatalog.unsupported.map(\.clientProviderID)
        case .sessions:
            return nil
        }
    }

    /// Every id an entry stands for today; a runtime-dynamic entry expands
    /// to its prefix alone.
    public static func expand(_ entry: ControlID) -> [String] {
        guard let source = entry.dynamic, let suffixes = suffixes(for: source) else {
            return [entry.id]
        }
        return suffixes.map { entry.id + $0 }
    }
}
