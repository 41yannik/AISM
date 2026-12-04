import Foundation
import DomainCore
import InstallerKit
import UIModel

/// One provider on the settings' provider page: its account (if AISM can sign
/// in to it) and its status-source integration (if AISM can observe it).
/// Built here rather than in the view, which used to merge two catalogs
/// itself.
public struct ProviderSettingsRow: Equatable, Identifiable, Sendable {
    public enum Group: Int, CaseIterable, Sendable {
        /// Signed in, with a key or a verified or found login.
        case signedIn
        /// A sign-in AISM cannot check, or whose check failed: neither
        /// signed in nor signed out (plan F8).
        case unverified
        /// Can sign in now: the CLI is installed or the account takes a key.
        case available
        /// No sign-in, but AISM observes the tool's sessions.
        case observedOnly
        /// Neither installed nor observed.
        case notInstalled

        public var title: String {
            switch self {
            case .signedIn: return "Angemeldet"
            case .unverified: return "Anmeldung unklar"
            case .available: return "Nicht angemeldet"
            case .observedOnly: return "Weitere erkannte Tools"
            case .notInstalled: return "Nicht installiert"
            }
        }
    }

    public let id: String
    public let name: String
    public let group: Group
    public let account: AccountsModel.Account?
    public let integration: ProviderIntegrationResult?
    /// A client AISM keeps no usage account for (plan F7), or nil.
    public let unsupportedAccount: UnsupportedUsageAccount?
    /// Whether a key stored under that client's id is still in the
    /// Keychain; only then the row offers to remove it.
    public let hasStoredKey: Bool

    public init(
        id: String, name: String, group: Group,
        account: AccountsModel.Account?, integration: ProviderIntegrationResult?,
        unsupportedAccount: UnsupportedUsageAccount? = nil, hasStoredKey: Bool = false
    ) {
        self.id = id
        self.name = name
        self.group = group
        self.account = account
        self.integration = integration
        self.unsupportedAccount = unsupportedAccount
        self.hasStoredKey = hasStoredKey
    }

    /// "Nutzungskonto nicht unterstützt: <reason>" for a client without a
    /// usage account (plan F7), nil otherwise. A caption, not the status.
    public var unsupportedText: String? {
        unsupportedAccount.map { "Nutzungskonto nicht unterstützt: \($0.reason)" }
    }

    /// Short status under the name.
    public var statusText: String {
        if let account {
            switch account.signIn {
            case .signedIn(let plan?):
                return UsageOverviewPresenter.isAuthModeLabel(account.descriptor, plan)
                    ? "Angemeldet über \(plan)" : "Angemeldet · \(plan)"
            // Only a key that is sent can be rejected (ADR-021).
            case .keyStored
            where account.descriptor.quotaSource != .none
                && account.quota == .unauthorized:
                return "Schlüssel abgelehnt"
            case .keyStored where account.isVerified:
                return "Angemeldet · API-Schlüssel"
            case .signedIn(nil), .credentialFound, .keyStored:
                return account.signIn.connectedStatusText ?? "Angemeldet"
            case .unknown: return "Wird geprüft …"
            case .checkFailed: return "Status nicht ermittelbar"
            // The key is there; only the user's explicit action may ask.
            case .keyInaccessible: return "Zugriff nicht erlaubt"
            case .clientMissing: return "Programm nicht installiert"
            // The client signs in only inside its own TUI and documents no
            // status command or credential file.
            case .notCheckable: return "Anmeldung nicht prüfbar"
            // Named, never counted: the provider discontinued this login.
            case .legacyCredentialFound:
                return "Alte \(account.descriptor.displayName)-OAuth-Anmeldung erkannt"
            // Only a key the provider verifies connects the account; a
            // stored-only or handed-over key offers nothing to connect
            // (plan F9, S-10).
            case .signedOut:
                guard !account.descriptor.signInCapability.runsInBackground,
                    case .verifiedBy = account.descriptor.keyCapability
                else { return "Nicht angemeldet" }
                return "Mit API-Schlüssel verbinden"
            }
        }
        return integration.map(Self.integrationText) ?? "Nicht erkannt"
    }

    /// Secondary line when the CLI sign-in is connected while the separate
    /// API-key slot is inaccessible (P7b dual-method visibility).
    public var keyAccessText: String? {
        guard let account, account.cliSignIn.isConnected, account.key == .inaccessible else {
            return nil
        }
        return "API-Schlüssel: Zugriff nicht erlaubt"
    }

    /// The second line of a row with a stored organization key (ADR-021
    /// amendment 2026-10-08): what the admin or management key reported.
    /// Nil without such a key. Never part of `statusText`, which belongs to
    /// the default method.
    public var organizationText: String? {
        guard let organization = account?.organization else { return nil }
        switch organization {
        case .loading: return "Organisation: Admin-Schlüssel wird geprüft …"
        case .current: return "Organisation: Admin-Schlüssel geprüft"
        case .unauthorized: return "Organisation: Admin-Schlüssel abgelehnt"
        case .forbidden: return "Organisation: Schlüssel ohne Berechtigung"
        case .failed: return "Organisation: Abruf fehlgeschlagen"
        case .inaccessible: return "Organisation: Zugriff nicht erlaubt"
        }
    }

    /// Whether AISM can show this provider's limit in the usage overview.
    public var limitText: String? {
        guard let account else { return nil }
        return account.descriptor.quotaSource == .none
            ? "Der Anbieter stellt kein Nutzungslimit bereit"
            : "Nutzungslimit in der Übersicht im Panel"
    }

    public static func integrationText(_ result: ProviderIntegrationResult) -> String {
        switch result.state {
        case .configured, .unchanged: return "Statusquelle verbunden"
        case .missing: return "Statusquelle nicht eingerichtet"
        case .degraded: return "Statusquelle eingeschränkt"
        case .blocked: return "Statusquelle blockiert"
        case .notDetected: return "Nicht erkannt"
        }
    }
}

public enum ProviderSettingsProjection {
    /// Accounts in catalog order, then the clients AISM only observes. A
    /// client in `UsageAccountCatalog.unsupported` carries that entry, and
    /// `hasStoredKey` when its id is in `storedUnsupportedKeys` (plan F7).
    public static func rows(
        accounts: [AccountsModel.Account],
        integrations: [ProviderIntegrationResult],
        storedUnsupportedKeys: Set<String> = []
    ) -> [ProviderSettingsRow] {
        func integration(_ providerID: String?) -> ProviderIntegrationResult? {
            providerID.flatMap { id in integrations.first { $0.provider == id } }
        }
        var rows = accounts.map { account in
            let providerID = account.descriptor.clientProviderID
            let baseName =
                providerID
                .flatMap { id in AIProviderCatalog.all.first { $0.id == id }?.displayName }
                ?? account.descriptor.displayName
            let name =
                account.label.flatMap { $0.isEmpty ? nil : "\(baseName) · \($0)" } ?? baseName
            return ProviderSettingsRow(
                id: account.id, name: name, group: group(for: account),
                account: account, integration: integration(providerID))
        }
        let linked = Set(accounts.compactMap(\.descriptor.clientProviderID))
        rows += AIProviderCatalog.all.filter { !linked.contains($0.id) }.compactMap { provider in
            let result = integration(provider.id)
            let observed = result.map { $0.state != .notDetected } ?? false
            let unsupported = UsageAccountCatalog.unsupported.first {
                $0.clientProviderID == provider.id
            }
            let hasStoredKey = unsupported.map { storedUnsupportedKeys.contains($0.id) } ?? false
            // Dropped accounts (e.g. Gemini CLI) stay out of Settings unless a
            // leftover Keychain key still needs to be removable (2026-11-25).
            if unsupported != nil && !hasStoredKey { return nil }
            return ProviderSettingsRow(
                id: provider.id, name: provider.displayName,
                group: (observed || hasStoredKey) ? .observedOnly : .notInstalled,
                account: nil, integration: result,
                unsupportedAccount: unsupported,
                hasStoredKey: hasStoredKey)
        }
        return rows
    }

    static func group(for account: AccountsModel.Account) -> ProviderSettingsRow.Group {
        if account.cliSignIn.isConnected { return .signedIn }
        // P7b: a stored-only or un-handed-over key on a CLI-first account
        // (`claude#key`, `codex#key`) does not mean the client is signed in.
        if account.key == .stored {
            return account.descriptor.usesDedicatedKeyItem ? .unverified : .signedIn
        }
        // All catalog accounts stay directly reachable under "Nicht angemeldet"
        // so the user can inspect prerequisites, sign in, or store API/Admin
        // keys without expanding a collapsed list (owner decision 2026-11-25).
        if account.signIn == .clientMissing {
            return .available
        }
        // An unreadable key is still a stored key, never "nicht angemeldet".
        switch account.signIn {
        case .notCheckable, .checkFailed, .keyInaccessible: return .unverified
        default: break
        }
        return .available
    }
}
