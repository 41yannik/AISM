import Foundation
import DomainCore

/// What a provider's own local files say about usage, as numbers and flags
/// only (ADR-021 addendum). Never a quota: it carries no remaining share and
/// no percentage, and the cost is the provider's own figure.
public struct UsageProviderFacts: Equatable, Sendable {
    /// Totals of the newest live session. Session totals as the provider
    /// wrote them; never summed across turns or sessions.
    public var totals: UsageTokenTotals
    public var totalsIncomplete: Bool
    /// The provider's own cost in US dollars, only when finite and not negative.
    public var costUSD: Double?
    /// When the provider last reported a rate limit that no later turn cleared.
    public var rateLimitedAt: Date?

    public init(
        totals: UsageTokenTotals = UsageTokenTotals(), totalsIncomplete: Bool = false,
        costUSD: Double? = nil, rateLimitedAt: Date? = nil
    ) {
        self.totals = totals
        self.totalsIncomplete = totalsIncomplete
        self.costUSD = costUSD
        self.rateLimitedAt = rateLimitedAt
    }

    public var hasContent: Bool { !totals.isEmpty || rateLimitedAt != nil }

    /// How long a rate-limit mark may read in the present tense: the same
    /// 15 minutes after which a quota value is stale (ADR-021 §6,
    /// `UsageOverviewPresenter.staleAfter`). Older marks read as past.
    public static let rateLimitCurrentWindow = UsageOverviewPresenter.staleAfter
}

public extension UsageValueFormatter {
    /// "Kosten (laut Grok)": the provider's figure, labelled as such. Nil for
    /// a missing, non-finite or negative value, so "Kosten" never appears
    /// without a trustworthy source.
    static func providerCostMetric(usd: Double?, providerName: String) -> SessionUsageMetric? {
        guard let usd, usd.isFinite, usd >= 0 else { return nil }
        let name = providerName.isEmpty ? "Anbieter" : providerName
        return SessionUsageMetric(
            id: "provider-cost",
            label: "Kosten (laut \(name))",
            value: UsageOverviewPresenter.moneyText(usd, currency: "USD"),
            detail: "Seit Sitzungsstart, inkl. übernommenem Verlauf")
    }

    /// Rate-limit row shared between the session hover card and the usage
    /// overview: present tense within the 15-minute freshness window, past
    /// tense afterwards.
    static func rateLimitMetric(
        limitedAt: Date?, timeZone: TimeZone, now: Date
    ) -> SessionUsageMetric? {
        guard let limitedAt else { return nil }
        let current = now.timeIntervalSince(limitedAt) <= UsageProviderFacts.rateLimitCurrentWindow
        return SessionUsageMetric(
            id: "rate-limit",
            label: "Rate-Limit",
            value: current ? "Erreicht" : "Zuletzt erreicht",
            detail: UsageOverviewPresenter.standText(limitedAt, now: now, timeZone: timeZone))
    }
}

public extension UsageOverviewPresenter {
    /// The rows an account without a documented quota may show from its own
    /// local files: the rate-limit state and the newest session's totals and
    /// cost. Never "übrig", never a percentage.
    static func providerFactMetrics(
        _ facts: UsageProviderFacts, providerName: String,
        timeZone: TimeZone, now: Date
    ) -> [UsageOverviewMetric] {
        var metrics: [UsageOverviewMetric] = []
        if let limitedAt = facts.rateLimitedAt {
            // Present tense only while the mark is as fresh as the hover card;
            // an older mark is history and keeps its time.
            let current = now.timeIntervalSince(limitedAt) <= UsageProviderFacts.rateLimitCurrentWindow
            metrics.append(
                UsageOverviewMetric(
                    id: "rate-limit", label: "Rate-Limit",
                    value: current ? "Erreicht" : "Zuletzt erreicht",
                    detail: standText(limitedAt, now: now, timeZone: timeZone)))
        }
        if !facts.totals.isEmpty {
            metrics.append(
                UsageOverviewMetric(
                    id: "session-tokens",
                    label: facts.totalsIncomplete ? "Erfasste Tokens" : "Tokens",
                    value: UsageValueFormatter.tokensText(["session": facts.totals]),
                    detail: "Neueste laufende Sitzung"))
        }
        if let cost = UsageValueFormatter.providerCostMetric(
            usd: facts.costUSD, providerName: providerName)
        {
            metrics.append(
                UsageOverviewMetric(
                    id: cost.id, label: cost.label, value: cost.value, detail: cost.detail))
        }
        return metrics
    }

    /// "Stand 12:31" for today, "Stand 30.09. um 18:02 Uhr" for an older day.
    static func standText(_ date: Date, now: Date, timeZone: TimeZone) -> String {
        "Stand " + UsageClockText.sameDayOrDate(date, now: now, timeZone: timeZone).text
    }
}
