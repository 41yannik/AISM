import CoreGraphics
import Foundation
import DomainCore

public extension AccountSignInState {
    /// The one wording for a connected state without a verified plan, shared
    /// by the settings rows and the usage overview. A credential file is not
    /// a verified login (ADR-021 §2): the wording says where it was found and
    /// claims no check. UI copy, so it lives in UIModel rather than in
    /// DomainCore.
    var connectedStatusText: String? {
        switch self {
        case .credentialFound: return "Angemeldet (lokal erkannt)"
        // A key that is only stored is never a verified login (ADR-021
        // amendment 2026-10-09, A1): the wording says so.
        case .keyStored: return "API-Schlüssel gespeichert, nicht geprüft"
        case .signedIn(nil): return "Angemeldet"
        default: return nil
        }
    }
}

/// One value on the right side of a usage overview row.
public struct UsageOverviewMetric: Equatable, Identifiable, Sendable {
    public let id: String
    public let label: String
    public let value: String
    public let detail: String?
    /// Provider-reported remaining share, 0...1, drawn as a bar. Nil for
    /// balances and status texts. Every quota window has one, so its bar
    /// never disappears.
    public let remainingFraction: Double?
    /// The value is older than `UsageOverviewPresenter.staleAfter` or its
    /// window has reset since: shown dimmed, never as a live number.
    public let isStale: Bool

    public init(
        id: String, label: String, value: String, detail: String? = nil,
        remainingFraction: Double? = nil, isStale: Bool = false
    ) {
        self.id = id
        self.label = label
        self.value = value
        self.detail = detail
        if let remainingFraction, remainingFraction.isFinite, (0...1).contains(remainingFraction) {
            self.remainingFraction = remainingFraction
        } else {
            self.remainingFraction = nil
        }
        self.isStale = isStale
    }
}

/// Pure mapping from account state to overview text. Values are shown as the
/// provider reported them; nothing is estimated.
public enum UsageOverviewPresenter {
    static func noValueHint(_ descriptor: UsageAccountDescriptor) -> String? {
        switch descriptor.quotaSource {
        // Also shown on the session hover card, which never refreshes: the
        // hint names where the provider is asked, never a session.
        case .claudeStatusLine:
            return "Noch kein Limit von Claude. „Aktualisieren“ in der Nutzungsübersicht fragt Claude"
        case .codexRollout:
            return "Noch kein Limit von Codex. „Aktualisieren“ in der Nutzungsübersicht fragt Codex"
        case .antigravityStatusLine:
            return "Noch kein Limit von Antigravity. „Aktualisieren“ in der Nutzungsübersicht fragt Antigravity"
        default: return nil
        }
    }

    /// A window value older than this is no longer live: it stays visible,
    /// dimmed, with the card's "Stand" line (owner decision 2026-10-06).
    public static let staleAfter: TimeInterval = 15 * 60

    /// Whether a value observed at `observedAt` is older than `staleAfter`.
    public static func isStale(observedAt: Date, now: Date) -> Bool {
        now.timeIntervalSince(observedAt) > staleAfter
    }

    /// The one hint for a subscription account whose windows are stale, nil
    /// for sources that are not session-fed. Both providers are asked
    /// directly during a usage refresh, at most once a minute unless forced:
    /// Claude through Claude Code's `get_usage` control request (ADR-021,
    /// amendment 2026-10-08), Codex through `codex app-server` (amendment
    /// 2026-10-07). A stale value can be a failed read or the session hover
    /// card (which never refreshes), so the hint claims neither and names
    /// where the provider is asked. It never claims a session or a terminal
    /// is needed: neither is. The single place for this wording, shared by
    /// the overview and the hover card.
    public static func staleSubscriptionHint(for source: UsageAccountQuotaSource) -> String? {
        switch source {
        case .claudeStatusLine:
            return "Älterer Stand. „Aktualisieren“ in der Nutzungsübersicht fragt Claude erneut."
        case .codexRollout:
            return "Älterer Stand. „Aktualisieren“ in der Nutzungsübersicht fragt Codex erneut."
        case .antigravityStatusLine:
            return "Älterer Stand. „Aktualisieren“ in der Nutzungsübersicht fragt Antigravity erneut."
        case .museUsage, .openRouterKey, .deepSeekBalance, .moonshotBalance, .openCodeGoUsage, .none:
            return nil
        }
    }

    /// Metrics for one provider reading, shared by the overview and the hover
    /// card. Every window keeps its bar:
    /// - fresh and before its reset: the reported share, "0 % übrig" with an
    ///   empty bar when used up;
    /// - stale and before its reset: the same value, marked stale (dimmed);
    /// - past its reset: the old share is wrong and the new one unknown, so
    ///   "Unbekannt" over an empty dimmed bar, never 100 %.
    public static func readingMetrics(
        _ reading: AccountQuotaReading, observedAt: Date,
        timeZone: TimeZone, now: Date = Date()
    ) -> [UsageOverviewMetric] {
        switch reading {
        case .windows(let windows):
            let stale = isStale(observedAt: observedAt, now: now)
            return windows.map { window in
                if let reset = window.resetsAt, reset <= now {
                    return UsageOverviewMetric(
                        id: "window-\(window.windowMinutes)",
                        label: limitLabel(minutes: window.windowMinutes),
                        value: "Unbekannt",
                        detail: newWindowText(since: reset, now: now, timeZone: timeZone),
                        remainingFraction: 0,
                        isStale: true)
                }
                return UsageOverviewMetric(
                    id: "window-\(window.windowMinutes)",
                    label: limitLabel(minutes: window.windowMinutes),
                    value: UsageValueFormatter.remainingText(window),
                    detail: UsageValueFormatter.quotaDetailText(window, timeZone: timeZone),
                    remainingFraction: UsageValueFormatter.isExhausted(window)
                        ? 0 : window.remainingPercent / 100,
                    isStale: stale)
            }
        case .goPlanWindows(let rolling, let weekly, let monthlyUsedPercent, let monthlyResetsAt):
            let stale = isStale(observedAt: observedAt, now: now)
            var result = readingMetrics(
                .windows([rolling, weekly]), observedAt: observedAt, timeZone: timeZone, now: now)
            if monthlyResetsAt <= now {
                result.append(
                    UsageOverviewMetric(
                        id: "window-monthly",
                        label: "Monatslimit",
                        value: "Unbekannt",
                        detail: newWindowText(since: monthlyResetsAt, now: now, timeZone: timeZone),
                        remainingFraction: 0,
                        isStale: true))
            } else {
                let remaining = max(0, min(100, 100 - monthlyUsedPercent))
                let monthWindow = UsageWindow(
                    validatedPercent: Double(monthlyUsedPercent), windowMinutes: 43_200,
                    resetsAt: monthlyResetsAt)
                result.append(
                    UsageOverviewMetric(
                        id: "window-monthly",
                        label: "Monatslimit",
                        value: "\(remaining) % übrig",
                        detail: monthWindow.flatMap {
                            UsageValueFormatter.quotaDetailText($0, timeZone: timeZone)
                        },
                        remainingFraction: remaining == 0 ? 0 : Double(remaining) / 100,
                        isStale: stale))
            }
            return result
        case .balance(let amounts):
            guard !amounts.isEmpty else {
                return [UsageOverviewMetric(id: "balance", label: "Guthaben", value: "keines gemeldet")]
            }
            // Only funded currencies are shown; when every one is empty, the
            // first one's zero amount is (a balance is no share, so no bar).
            let funded = amounts.filter { $0.amount > 0 }
            guard !funded.isEmpty else {
                let first = amounts[0]
                return [
                    UsageOverviewMetric(
                        id: "balance", label: "Guthaben",
                        value: moneyText(0, currency: first.currency))
                ]
            }
            return funded.map { money in
                UsageOverviewMetric(
                    id: "balance-\(money.currency)", label: "Guthaben",
                    value: moneyText(money.amount, currency: money.currency))
            }
        case .creditLimit(let limit, let remaining, let used, let currency, let period):
            guard let limit else {
                guard let used else {
                    return [
                        UsageOverviewMetric(
                            id: "credit-used", label: "Limit", value: "keines gesetzt")
                    ]
                }
                return [
                    UsageOverviewMetric(
                        id: "credit-used", label: "Genutzt",
                        value: moneyText(used, currency: currency), detail: "Kein Limit gesetzt")
                ]
            }
            let label = period.map { "Limit " + periodText($0) } ?? "Limit"
            let usedDetail = used.map { moneyText($0, currency: currency) + " genutzt" }
            if let remaining, remaining <= 0 {
                return [
                    UsageOverviewMetric(
                        id: "credit-limit", label: label,
                        value: moneyText(0, currency: currency) + " von "
                            + moneyText(limit, currency: currency) + " übrig",
                        detail: usedDetail,
                        remainingFraction: 0)
                ]
            }
            guard let remaining else {
                guard let used else {
                    return [
                        UsageOverviewMetric(
                            id: "credit-limit", label: label,
                            value: moneyText(limit, currency: currency) + " Limit")
                    ]
                }
                return [
                    UsageOverviewMetric(
                        id: "credit-limit", label: label,
                        value: moneyText(used, currency: currency) + " von "
                            + moneyText(limit, currency: currency) + " genutzt")
                ]
            }
            return [
                UsageOverviewMetric(
                    id: "credit-limit", label: label,
                    value: moneyText(remaining, currency: currency) + " von "
                        + moneyText(limit, currency: currency) + " übrig",
                    detail: usedDetail,
                    remainingFraction: limit > 0 ? remaining / limit : nil)
            ]
        case .organizationSpend, .organizationCredits, .organizationPrepaidBalance:
            return organizationMetrics(reading, provider: nil, timeZone: timeZone, now: now)
        }
    }

    /// The opt-in organization method's figures (ADR-021 amendment, P4):
    /// whole-organization numbers as the provider reported them, never a
    /// share, so no bar. `provider` names who reported ("laut Anthropic").
    public static func organizationMetrics(
        _ reading: AccountQuotaReading, provider: String?,
        timeZone: TimeZone, now: Date = Date()
    ) -> [UsageOverviewMetric] {
        organizationMetrics(reading, provider: provider, observedAt: nil, timeZone: timeZone, now: now)
    }

    /// Same, with the reading's age: the organization figures sit on a card
    /// whose "Stand" line belongs to the default method, so an organization
    /// reading older than five minutes carries its own "Stand: …" in the
    /// detail of its first row (the same rule as every other reading).
    public static func organizationMetrics(
        _ reading: AccountQuotaReading, provider: String?, observedAt: Date?,
        timeZone: TimeZone, now: Date = Date()
    ) -> [UsageOverviewMetric] {
        var metrics = organizationMetricsWithoutAge(reading, provider: provider, timeZone: timeZone, now: now)
        if let observedAt, let age = ageText(observedAt: observedAt, now: now, timeZone: timeZone),
            let first = metrics.first
        {
            metrics[0] = UsageOverviewMetric(
                id: first.id, label: first.label, value: first.value,
                detail: [first.detail, age].compactMap { $0 }.joined(separator: ", "),
                remainingFraction: first.remainingFraction, isStale: first.isStale)
        }
        return metrics
    }

    /// Who reported the organization figure: the provider behind the
    /// account, not the account's own name (Claude's cost report comes from
    /// Anthropic, Codex's from OpenAI, Grok's balance from xAI).
    public static func organizationProviderName(_ descriptor: UsageAccountDescriptor) -> String? {
        switch descriptor.organizationSource {
        case .anthropicCostReport: return "Anthropic"
        case .openAICosts: return "OpenAI"
        case .openRouterCredits: return "OpenRouter"
        case .xaiPrepaidBalance: return "xAI"
        case .cursorTeamSpend: return "Cursor"
        case nil: return nil
        }
    }

    private static func organizationMetricsWithoutAge(
        _ reading: AccountQuotaReading, provider: String?,
        timeZone: TimeZone, now: Date
    ) -> [UsageOverviewMetric] {
        let source = provider.map { "laut " + $0 }
        switch reading {
        case .organizationSpend(let amount, let from, let to):
            // The period is bounded in UTC days (the providers' buckets);
            // "heute" only while the reading's end is still today here.
            let period =
                UsageClockText.dayAndMonth(from, timeZone: .gmt) + " bis "
                + (UsageClockText.isSameDay(to, now, timeZone: timeZone)
                    ? "heute" : UsageClockText.dayAndMonth(to, timeZone: timeZone))
            let detail = ["Kosten" + (source.map { " " + $0 } ?? ""), period, "gesamte Organisation"]
                .joined(separator: ", ")
            return [
                UsageOverviewMetric(
                    id: "organization-spend", label: "Organisation (API)",
                    value: moneyText(amount.amount, currency: amount.currency),
                    detail: detail)
            ]
        case .organizationCredits(let purchased, let used):
            let detail = [source, "gesamtes Konto"].compactMap { $0 }.joined(separator: ", ")
            var metrics = [
                UsageOverviewMetric(
                    id: "organization-purchased", label: "Guthaben gekauft",
                    value: moneyText(purchased.amount, currency: purchased.currency), detail: detail),
                UsageOverviewMetric(
                    id: "organization-used", label: "Guthaben genutzt",
                    value: moneyText(used.amount, currency: used.currency), detail: detail),
            ]
            if purchased.currency == used.currency {
                metrics.append(
                    UsageOverviewMetric(
                        id: "organization-difference", label: "Differenz",
                        value: moneyText(purchased.amount - used.amount, currency: purchased.currency),
                        detail: "Gekauft minus genutzt"))
            }
            return metrics
        case .organizationPrepaidBalance(let balance):
            return [
                UsageOverviewMetric(
                    id: "organization-prepaid", label: "Organisation (API)",
                    value: moneyText(balance.amount, currency: balance.currency),
                    detail: ["Prepaid-Guthaben" + (source.map { " \($0)" } ?? ""), "gesamtes Team"].joined(separator: ", "))
            ]
        case .windows, .goPlanWindows, .balance, .creditLimit:
            return []
        }
    }

    /// "Neues Fenster seit 14:00, Stand folgt"; a reset before today names
    /// the day, so the time is never ambiguous.
    static func newWindowText(since reset: Date, now: Date, timeZone: TimeZone) -> String {
        "Neues Fenster seit "
            + UsageClockText.sameDayOrDate(reset, now: now, timeZone: timeZone).text
            + ", Stand folgt"
    }

    /// "5-Stunden-Limit" and "Wochenlimit" for the two windows providers
    /// report today; any other length keeps the compact formatter label.
    public static func limitLabel(minutes: Int) -> String {
        switch minutes {
        case 300: return "5-Stunden-Limit"
        case 10_080: return "Wochenlimit"
        default: return "Limit " + UsageValueFormatter.windowLabel(minutes: minutes)
        }
    }

    static func usedText(_ percent: Double) -> String {
        let rounded = (percent * 10).rounded() / 10
        if rounded == rounded.rounded() { return "\(Int(rounded)) % genutzt" }
        return String(format: "%.1f", rounded).replacingOccurrences(of: ".", with: ",")
            + " % genutzt"
    }

    static func periodText(_ period: CreditResetPeriod) -> String {
        switch period {
        case .daily: return "täglich"
        case .weekly: return "wöchentlich"
        case .monthly: return "monatlich"
        }
    }

    public static func moneyText(_ amount: Double, currency: String) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "de_DE")
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        let number =
            formatter.string(from: NSNumber(value: amount))
            ?? String(format: "%.2f", amount)
        return number + "\u{00A0}" + currency
    }
}

/// One provider in the usage overview: name, plan, then its limits one
/// below the other (operator design, 2026-10-01).
public struct UsageOverviewCard: Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    /// "Plan: Pro"; nil when the provider names no plan.
    public let planText: String?
    public let metrics: [UsageOverviewMetric]
    /// Shown instead of limits while none can be shown (loading, no recent
    /// value, rejected key, failed request).
    public let note: String?
    /// "Stand: heute 12:31" when the shown value is older than five minutes.
    public let ageText: String?

    public var accessibilityLabel: String {
        ([name, planText, note, ageText].compactMap { $0 }
            + metrics.map { metric in
                [metric.label, metric.value, metric.detail].compactMap { $0 }
                    .filter { !$0.isEmpty }.joined(separator: ", ")
            }).joined(separator: "; ")
    }
}

/// Everything the overview shows.
public struct UsageOverviewContent: Equatable, Sendable {
    public let cards: [UsageOverviewCard]
    /// Accounts left out because they are not signed in or report no limit.
    public let hiddenCount: Int
    /// Accounts shown with „Zugriff nicht erlaubt“: a stored key the
    /// Keychain does not hand over without asking (plan P2). They have a
    /// card and are never counted as signed out.
    public let inaccessibleCount: Int

    public init(cards: [UsageOverviewCard], hiddenCount: Int, inaccessibleCount: Int = 0) {
        self.cards = cards
        self.hiddenCount = hiddenCount
        self.inaccessibleCount = inaccessibleCount
    }

    public var emptyText: String? {
        cards.isEmpty ? "Noch kein Anbieter mit Nutzungslimit angemeldet." : nil
    }

    public var footerText: String? {
        var parts: [String] = []
        if inaccessibleCount > 0 { parts.append(Self.authorizationText) }
        if hiddenCount > 0 {
            parts.append(
                cards.isEmpty
                    ? "Melde dich bei einem Anbieter an, damit sein Nutzungslimit hier erscheint."
                    : "Weitere Anbieter erscheinen hier, sobald du dort angemeldet bist.")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// The footer link's title: it opens the provider settings, where a
    /// sign-in starts and where „Zugriff erlauben …“ sits. It asks for a
    /// sign-in only when no key is waiting for authorization.
    public var linkTitle: String {
        inaccessibleCount > 0 ? Self.authorizationLinkTitle : Self.settingsLinkTitle
    }

    public static let settingsLinkTitle = "In den Einstellungen anmelden"
    public static let authorizationLinkTitle = "In den Einstellungen erlauben"
    static let authorizationText =
        "AISM darf gespeicherte Schlüssel erst lesen, wenn du den Zugriff erlaubst."
    /// The card note of an account whose key reads „Zugriff nicht erlaubt“.
    static let inaccessibleNote =
        "Zugriff nicht erlaubt. In den Einstellungen „Zugriff erlauben …“ wählen."
}

/// One account instance handed to `UsageOverviewPresenter.content(entries:...)`.
/// Keeps per-instance id (`claude@2`), display name (`Claude · Arbeit`), and
/// dual-method Keychain inaccessibility without breaking tuple callers.
public struct UsageOverviewAccountInput: Equatable, Sendable {
    public let id: String
    public let displayName: String
    public let descriptor: UsageAccountDescriptor
    public let signIn: AccountSignInState
    public let quota: AccountQuotaState
    /// True when the account's key slot is `.inaccessible` alongside a
    /// connected CLI sign-in (P7b dual-method visibility).
    public let hasInaccessibleKey: Bool

    public init(
        id: String? = nil,
        displayName: String? = nil,
        descriptor: UsageAccountDescriptor,
        signIn: AccountSignInState,
        quota: AccountQuotaState,
        hasInaccessibleKey: Bool = false
    ) {
        self.id = id ?? descriptor.id
        self.displayName = displayName ?? descriptor.displayName
        self.descriptor = descriptor
        self.signIn = signIn
        self.quota = quota
        self.hasInaccessibleKey = hasInaccessibleKey
    }
}

public extension UsageOverviewPresenter {
    /// Every connected account is shown. One that reports a limit shows it; one
    /// without a documented source (Grok, Qwen, Mistral, Z.ai, MiMo,
    /// Kilo) shows that the provider gives no quota (ADR-021 §5); one whose
    /// value is missing right now keeps a note, because disappearing would
    /// read as signed out. Only accounts that are not connected (signed out,
    /// no client, unfinished or failed sign-in check) are hidden and counted
    /// for the footer, so the footer never asks for a sign-in that exists.
    /// Cards that show numbers come first; a card that only says the provider
    /// gives no quota moves below them, catalog order kept within each group
    /// (operator request, 2026-10-08). Loading or failed reads stay on top so
    /// a card does not jump while its value is fetched.
    static func content(
        accounts: [(
            descriptor: UsageAccountDescriptor, signIn: AccountSignInState,
            quota: AccountQuotaState
        )],
        providerFacts: [String: UsageProviderFacts] = [:],
        consumption: [String: BalanceConsumption] = [:],
        organization: [String: AccountOrganizationState] = [:],
        timeZone: TimeZone = .current,
        now: Date = Date()
    ) -> UsageOverviewContent {
        content(
            entries: accounts.map {
                UsageOverviewAccountInput(
                    descriptor: $0.descriptor, signIn: $0.signIn, quota: $0.quota)
            },
            providerFacts: providerFacts,
            consumption: consumption,
            organization: organization,
            timeZone: timeZone,
            now: now)
    }

    static func content(
        entries: [UsageOverviewAccountInput],
        providerFacts: [String: UsageProviderFacts] = [:],
        consumption: [String: BalanceConsumption] = [:],
        organization: [String: AccountOrganizationState] = [:],
        timeZone: TimeZone = .current,
        now: Date = Date()
    ) -> UsageOverviewContent {
        var cards: [UsageOverviewCard] = []
        var quotaless: [UsageOverviewCard] = []
        var hidden = 0
        var inaccessible = 0
        for account in entries {
            let accountID = account.id
            // A provider without a documented quota still earns a card when
            // its own local files say something (rate limit, session totals,
            // its own cost); the card keeps saying that no quota exists.
            var factMetrics: [UsageOverviewMetric] = []
            if case .notProvided = account.quota,
                let facts = providerFacts[accountID], facts.hasContent
            {
                factMetrics = providerFactMetrics(
                    facts, providerName: account.descriptor.displayName,
                    timeZone: timeZone, now: now)
            }
            // A stored key the Keychain would not hand over without asking
            // (plan P2): the account is still there. Its card says so and
            // shows no number and no status it could not read.
            if account.signIn == .keyInaccessible {
                inaccessible += 1
                cards.append(
                    UsageOverviewCard(
                        id: accountID, name: account.displayName,
                        planText: nil, metrics: [], note: UsageOverviewContent.inaccessibleNote, ageText: nil))
                continue
            }
            // A sign-in AISM cannot check, or whose check failed (plan F8):
            // neither hidden as signed out nor shown with a number. The card
            // says so, plus that no quota exists where none is documented.
            // Exception: a reading AISM already has stays visible with its own
            // time next to the honest note; a check that gave no answer is no
            // sign-out (owner decision 2026-11-25).
            if let unverified = unverifiedNote(account.signIn) {
                if account.hasInaccessibleKey || organization[accountID] == .inaccessible {
                    inaccessible += 1
                }
                var metrics: [UsageOverviewMetric] = []
                var age: String?
                if account.signIn == .notCheckable || account.signIn == .checkFailed,
                    case .current(let reading, let observedAt) = account.quota
                {
                    metrics = readingMetrics(
                        reading, observedAt: observedAt, timeZone: timeZone, now: now)
                    age = ageText(observedAt: observedAt, now: now, timeZone: timeZone)
                }
                // The organization key is its own method; a failed check of
                // the client's login takes nothing from it.
                if case .current(let reading, let observedAt)? = organization[accountID] {
                    metrics += Self.organizationMetrics(
                        reading, provider: organizationProviderName(account.descriptor),
                        observedAt: observedAt, timeZone: timeZone, now: now)
                }
                if !metrics.isEmpty {
                    cards.append(
                        UsageOverviewCard(
                            id: accountID, name: account.displayName,
                            planText: nil, metrics: metrics, note: unverified, ageText: age))
                    continue
                }
                // An uncheckable CLI without any reading does not prove a
                // sign-in: keep the usage overview to accounts that are
                // actually signed in (owner feedback 2026-11-25).
                if account.signIn == .notCheckable {
                    hidden += 1
                    continue
                }
                var parts = [unverified]
                if case .none = account.descriptor.quotaSource {
                    parts.append("Der Anbieter stellt kein Kontingent bereit.")
                }
                quotaless.append(
                    UsageOverviewCard(
                        id: accountID, name: account.displayName,
                        planText: nil, metrics: [], note: parts.joined(separator: " "),
                        ageText: nil))
                continue
            }
            guard account.signIn.isConnected else {
                if organization[accountID] == .inaccessible || account.hasInaccessibleKey {
                    inaccessible += 1
                    cards.append(
                        UsageOverviewCard(
                            id: accountID, name: account.displayName,
                            planText: nil, metrics: [],
                            note: UsageOverviewContent.inaccessibleNote, ageText: nil))
                    continue
                }
                hidden += 1
                continue
            }
            // P7b: never hide an inaccessible key or organization slot behind a
            // connected CLI sign-in. Count it for the footer authorization prompt.
            if account.hasInaccessibleKey || organization[accountID] == .inaccessible {
                inaccessible += 1
            }
            // A connected account always has a card: a missing value never
            // reads as signed out (ADR-021 §5). Right after the sign-in check
            // its quota is not read yet, which reads as loading.
            let hasOrganization: Bool
            if case .current? = organization[accountID] {
                hasOrganization = true
            } else {
                hasOrganization = false
            }
            let note: String
            if case .notProvided = account.quota {
                note = notProvidedNote(
                    account.descriptor, account.signIn, hasFacts: !factMetrics.isEmpty,
                    hasOrganization: hasOrganization)
            } else if case .notConnected = account.quota {
                if account.descriptor.quotaSource == .openCodeGoUsage {
                    note = Self.openCodeNoKeyHint
                } else {
                    // A key stored next to a signed-out client is never fetched:
                    // the client's own sign-in feeds the quota (plan F5, S-08).
                    note = Self.clientSignInHint(account.descriptor, account.signIn) ?? "Wird abgerufen …"
                }
            } else {
                note = Self.note(account.quota, account.descriptor) ?? ""
            }
            var metrics: [UsageOverviewMetric] = factMetrics
            var age: String?
            var cardNote = note
            if case .current(let reading, let observedAt) = account.quota {
                metrics = readingMetrics(
                    reading, observedAt: observedAt, timeZone: timeZone, now: now)
                age = ageText(observedAt: observedAt, now: now, timeZone: timeZone)
                // Subscription windows only arrive with a running session of
                // that provider; a stale card says so once.
                if metrics.contains(where: \.isStale),
                    let hint = staleSubscriptionHint(for: account.descriptor.quotaSource)
                {
                    cardNote = hint
                }
            }
            // A balance account adds what this run saw consumed: the balance
            // difference and its models' tokens in live sessions.
            if let consumption = consumption[accountID] {
                metrics += consumptionMetrics(
                    consumption, providerName: account.descriptor.displayName,
                    quota: account.quota)
            }
            // The opt-in organization method (ADR-021 amendment 2026-10-08)
            // adds its whole-organization figures under the user's own
            // metrics. Only a current reading is shown; a rejected key, a
            // missing permission or a failed read shows nothing here (the
            // settings row says why).
            var organizationMetrics: [UsageOverviewMetric] = []
            if case .current(let reading, let observedAt)? = organization[accountID] {
                organizationMetrics = Self.organizationMetrics(
                    reading, provider: organizationProviderName(account.descriptor),
                    observedAt: observedAt, timeZone: timeZone, now: now)
                metrics += organizationMetrics
            }
            let card = UsageOverviewCard(
                id: accountID,
                name: account.displayName,
                planText: planText(account.descriptor, account.signIn),
                metrics: metrics,
                note: cardNote.isEmpty ? nil : cardNote,
                ageText: age)
            if case .notProvided = account.quota, factMetrics.isEmpty, organizationMetrics.isEmpty {
                quotaless.append(card)
            } else {
                cards.append(card)
            }
        }
        return UsageOverviewContent(
            cards: cards + quotaless, hiddenCount: hidden, inaccessibleCount: inaccessible)
    }

    /// "Für das Nutzungslimit bei Claude anmelden." for an account connected
    /// only through a stored key whose quota comes from the client's sign-in.
    static func clientSignInHint(
        _ descriptor: UsageAccountDescriptor, _ signIn: AccountSignInState
    ) -> String? {
        guard signIn == .keyStored else { return nil }
        switch descriptor.quotaSource {
        case .claudeStatusLine, .codexRollout, .antigravityStatusLine, .museUsage:
            return "Für das Nutzungslimit bei \(descriptor.displayName) anmelden."
        case .openRouterKey, .deepSeekBalance, .moonshotBalance, .openCodeGoUsage, .none:
            return nil
        }
    }

    /// Honest OpenCode no-key copy shared by Usage Overview and Settings (Rule 3).
    static let openCodeNoKeyHint =
        "AISM zeigt noch kein OpenCode-Go-Kontingent an. Hinterlege deinen OpenCode-API-Schlüssel in den Einstellungen."

    /// The card note of a sign-in that is neither confirmed nor refuted, or
    /// nil for every other state.
    static func unverifiedNote(_ signIn: AccountSignInState) -> String? {
        switch signIn {
        case .notCheckable: return "Anmeldung nicht prüfbar."
        case .checkFailed: return "Anmeldung konnte nicht geprüft werden."
        default: return nil
        }
    }

    /// Honest Grok Build explanation shared by the Usage Overview and the
    /// Provider Detail Sheet (Rule 3: single source of truth in UIModel).
    /// `grok usage --json` is not yet enabled by xAI (verified 1.0.92), so
    /// AISM never spawns `grok usage` or `grok leader`.
    static func grokQuotaNote(hasFacts: Bool, hasOrganization: Bool) -> String {
        if hasFacts || hasOrganization {
            return "Abo-Kontingent nur direkt über /usage in Grok."
        }
        return
            "Grok Build zeigt sein Abo-Kontingent nur direkt über /usage in Grok. Laufende Grok-Sitzungen zeigen lokale Verbrauchswerte; xAI-Teams können unter Details ein Organisationskonto verbinden."
    }

    /// "Angemeldet (lokal erkannt). Der Anbieter stellt kein Kontingent
    /// bereit." The first part is the settings wording for that state.
    static func notProvidedNote(
        _ descriptor: UsageAccountDescriptor, _ signIn: AccountSignInState,
        hasFacts: Bool, hasOrganization: Bool = false
    ) -> String {
        let quotaLine: String
        switch descriptor.id {
        // Claude Code said so for this sign-in (plan F4); the provider itself
        // has subscription limits.
        case "claude":
            quotaLine = "Claude Code meldet für diese Anmeldung kein Abo-Limit."
        // Muse Code answered `allowance: null, reason: "no_allowance"` (D-02).
        case "muse":
            quotaLine = "Muse meldet für dieses Konto kein Abo-Kontingent."
        case "grok":
            quotaLine = grokQuotaNote(hasFacts: hasFacts, hasOrganization: hasOrganization)
        default:
            quotaLine = "Der Anbieter stellt kein Kontingent bereit."
        }
        return [(signIn.connectedStatusText ?? "Angemeldet") + ".", quotaLine].joined(separator: " ")
    }

    /// "Gerade kein aktueller Wert. Erscheint nach der nächsten Antwort in
    /// Claude Code." The overview's note for a signed-in account without a
    /// value, shared with the hover card.
    static func noRecentValueNote(_ descriptor: UsageAccountDescriptor) -> String {
        ["Gerade kein aktueller Wert.", noValueHint(descriptor).map { $0 + "." }]
            .compactMap { $0 }.joined(separator: " ")
    }

    /// Nil for states without a note; "" shows the card without one.
    internal static func note(
        _ quota: AccountQuotaState, _ descriptor: UsageAccountDescriptor
    ) -> String? {
        switch quota {
        case .notConnected, .notProvided: return nil
        case .current: return ""
        case .loading: return "Wird abgerufen …"
        case .noRecentValue:
            return noRecentValueNote(descriptor)
        case .unauthorized: return "Schlüssel abgelehnt. In den Einstellungen erneuern."
        case .forbidden:
            return descriptor.quotaSource == .openCodeGoUsage
                ? "Mit diesem Schlüssel kannst du kein Go-Kontingent abrufen."
                : "Schlüssel ohne Berechtigung."
        case .unavailable: return "Kontingent derzeit nicht verfügbar."
        case .failed: return "Abruf fehlgeschlagen. Wird beim nächsten Öffnen erneut versucht."
        }
    }

    /// When the value is older than five minutes: "Stand: heute 12:31" or
    /// "Stand: 30.09. um 18:02 Uhr". A recent value needs no label.
    static func ageText(observedAt: Date, now: Date, timeZone: TimeZone) -> String? {
        guard now.timeIntervalSince(observedAt) > 5 * 60 else { return nil }
        let stamp = UsageClockText.sameDayOrDate(observedAt, now: now, timeZone: timeZone)
        return (stamp.isToday ? "Stand: heute " : "Stand: ") + stamp.text
    }

    /// "Plan: Pro" from the provider's own status. Codex reports how it is
    /// signed in, not a plan, so it says "Konto". A stored-only or un-handed-over
    /// key never claims "Mit API-Schlüssel" as if signed in.
    static func planText(
        _ descriptor: UsageAccountDescriptor, _ signIn: AccountSignInState
    ) -> String? {
        switch signIn {
        case .signedIn(let plan?):
            return isAuthModeLabel(descriptor, plan) ? "Konto: \(plan)" : "Plan: \(plan)"
        case .keyStored:
            if case .verifiedBy = descriptor.keyCapability {
                return "Mit API-Schlüssel"
            }
            return "API-Schlüssel gespeichert, nicht geprüft"
        default: return nil
        }
    }

    /// Codex names how it is signed in ("ChatGPT", "API-Schlüssel") where
    /// other providers name a plan; a Codex plan from its logs is a plan.
    static func isAuthModeLabel(_ descriptor: UsageAccountDescriptor, _ label: String) -> Bool {
        descriptor.signInCheck == .codexLoginStatus
            && ["ChatGPT", "API-Schlüssel"].contains(label)
    }
}

/// Geometry of the usage overview inside the panel. The height follows the
/// content (measured by the panel controller) up to a share of the screen.
public enum UsageOverviewLayout {
    public static let width: CGFloat = 340
    /// Used before the first measurement and by tests. It holds the tallest
    /// single card: a stale subscription card with two windows, the refresh
    /// hint (three lines at the panel width) and the "Stand" line, which
    /// measures 269 pt plus `chromeHeight` (2026-10-06; 240 before the hint).
    public static let height: CGFloat = 300
    public static let horizontalPadding: CGFloat = 12
    public static let cardPadding: CGFloat = 12
    public static let cardSpacing: CGFloat = 8
    public static let cornerRadius: CGFloat = 10
    /// Header (title row) plus its divider.
    public static var chromeHeight: CGFloat { HorizontalPanelLayout.headerHeight + 1 }
    /// The overview never takes more than this share of the visible screen;
    /// beyond it the cards scroll.
    public static let maximumScreenShare: CGFloat = 0.7
    public static var size: CGSize { CGSize(width: width, height: height) }

    /// Window size for content of `contentHeight` on a screen with
    /// `availableHeight` of visible space.
    public static func size(contentHeight: CGFloat, availableHeight: CGFloat) -> CGSize {
        let wanted = chromeHeight + max(0, contentHeight)
        let cap = max(chromeHeight + 80, availableHeight * maximumScreenShare)
        return CGSize(width: width, height: min(wanted, cap).rounded(.up))
    }
}
