import Foundation
import InstallerKit
import UIModel

public struct OnboardingToolRow: Equatable, Identifiable, Sendable {
    public enum State: Equatable, Sendable {
        /// Installed or observed, and signed in or connected.
        case signedIn
        /// Installed or observed, no sign-in (or none needed).
        case detected
        case notInstalled
    }

    public let id: String
    public let name: String
    public let state: State
    public let detail: String
    public let version: String?
}

/// The tools page: which AI clients AISM actually found on this Mac, from the
/// same rows the Anbieter settings page shows, so the two cannot disagree.
/// Accounts without a client (API-key services) are not tools and stay in the
/// settings.
public struct OnboardingToolsOverview: Equatable, Sendable {
    public let rows: [OnboardingToolRow]
    /// What the status words on the detected rows mean, one entry per word
    /// that actually appears, in a fixed order.
    public var legend: [OnboardingToolsLegendEntry] = []
    public var detected: [OnboardingToolRow] { rows.filter { $0.state != .notInstalled } }
    public var notInstalled: [OnboardingToolRow] { rows.filter { $0.state == .notInstalled } }
    public var hasDetectedTool: Bool { !detected.isEmpty }
}

public enum OnboardingToolsProjection {
    public static func overview(
        accounts: [AccountsModel.Account],
        integrations: [ProviderIntegrationResult],
        integrationConsent: Bool = true
    ) -> OnboardingToolsOverview {
        // Only accounts that say something about the client. An unchecked or
        // unreadable account is not proof that a client is installed, so it
        // must not turn a provider into a found tool (rule 1); the catalog row
        // supplies that provider's state from the integration evidence instead.
        let rows = ProviderSettingsProjection.rows(
            accounts: accounts.filter(tellsAboutTheClient), integrations: integrations
        )
        .filter { $0.account == nil || $0.account?.descriptor.clientProviderID != nil }
        .map { row in
            // A missing client stays connectable by key in the settings
            // (plan F8), but it is no found tool.
            OnboardingToolRow(
                id: row.id, name: row.name,
                state: row.account?.signIn == .clientMissing ? .notInstalled : state(of: row.group),
                detail: row.statusText,
                version: row.integration?.detectedVersion.map(ProviderVersionText.display))
        }
        let shown = Set(rows.filter { $0.state != .notInstalled }.map(\.detail))
        let legend = OnboardingToolsLegendEntry.all(integrationConsent: integrationConsent)
            .filter { shown.contains($0.term) }
            .enumerated().map { $0.offset == 0 ? $0.element : $0.element.shortened() }
        return OnboardingToolsOverview(rows: rows, legend: legend)
    }

    /// Whether the account is evidence about its client: a checked sign-in, a
    /// found credential, or a confirmed missing client. "Not checked yet",
    /// "the check gave no answer" and "not checkable" are not evidence.
    ///
    /// `.signedOut` counts only when the account's sign-in capability has a
    /// check of its own. `.none` and `.oauthPKCE` answer `.signedOut` without
    /// looking at anything (`AccountsModel.checkSignIn`), which is why Cursor,
    /// Antigravity, DeepSeek and Z.ai must not turn into found tools after a
    /// refresh (rule 1).
    static func tellsAboutTheClient(_ account: AccountsModel.Account) -> Bool {
        switch account.signIn {
        case .signedIn, .credentialFound, .legacyCredentialFound, .clientMissing:
            return true
        case .signedOut:
            return account.descriptor.signInCapability.check != nil
        case .unknown, .checkFailed, .notCheckable, .keyStored, .keyInaccessible:
            return false
        }
    }

    static func state(of group: ProviderSettingsRow.Group) -> OnboardingToolRow.State {
        switch group {
        case .signedIn: return .signedIn
        // Installed, sign-in not confirmed: never `.signedIn` (plan F8).
        case .unverified: return .detected
        case .available, .observedOnly: return .detected
        case .notInstalled: return .notInstalled
        }
    }
}

/// One status word of the tools page and what it means. The word is the one
/// the row shows (and Settings › Anbieter shows); the explanation says only
/// what AISM knows: a written hook is not yet a received signal.
public struct OnboardingToolsLegendEntry: Equatable, Sendable {
    /// The status word exactly as the row shows it.
    public let term: String
    /// How the legend names it: the full word first, later words without the
    /// repeated "Statusquelle", so the legend stays one short paragraph.
    public let label: String
    public let explanation: String

    /// Every explanation describes the configuration, never reception: none of
    /// these states is observed from signals. "Missing" follows the consent
    /// toggle on the same page, because Weiter applies exactly that choice.
    static func all(integrationConsent: Bool) -> [OnboardingToolsLegendEntry] {
        [
            entry(.configured, "Hook eingetragen, Sessions melden darüber nur ihren Status."),
            entry(
                .missing,
                integrationConsent
                    ? "wird beim Weiter eingetragen."
                    : "ohne Einbindung nicht eingetragen."),
            entry(.degraded, "Konfiguration unvollständig, Status kann fehlen."),
            entry(.blocked, "AISM ändert nichts."),
        ]
    }

    private static let sharedPrefix = "Statusquelle "

    func shortened() -> OnboardingToolsLegendEntry {
        guard term.hasPrefix(Self.sharedPrefix) else { return self }
        let rest = term.dropFirst(Self.sharedPrefix.count)
        return OnboardingToolsLegendEntry(
            term: term, label: rest.prefix(1).uppercased() + rest.dropFirst(),
            explanation: explanation)
    }

    private static func entry(
        _ state: ProviderConfigurationState, _ explanation: String
    ) -> OnboardingToolsLegendEntry {
        let term = ProviderSettingsRow.integrationText(
            ProviderIntegrationResult(provider: "", state: state))
        return OnboardingToolsLegendEntry(term: term, label: term, explanation: explanation)
    }
}
