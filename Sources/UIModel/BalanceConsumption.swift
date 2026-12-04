import Foundation
import DomainCore

/// What this app run saw being consumed on a balance account, without a
/// price table (ADR-020, amendment 2026-10-08). Tokens are counted from the
/// provider's model rows in live local sessions; money is only ever the
/// difference of two balances the provider itself reported.
public struct BalanceConsumption: Equatable, Sendable {
    /// Summed over live sessions whose model belongs to this provider,
    /// each counted since AISM first observed it.
    public var sessionTokens: UsageTokenTotals
    /// A session dropped some model rows (model cap), so the sum is what
    /// was captured, not necessarily everything.
    public var sessionTokensIncomplete: Bool
    /// Balance decrease since the first reading in this app run, per
    /// currency. Empty without a baseline, after a top-up or a currency
    /// change.
    public var spentSinceAppStart: [AccountMoney]

    public init(
        sessionTokens: UsageTokenTotals = UsageTokenTotals(),
        sessionTokensIncomplete: Bool = false,
        spentSinceAppStart: [AccountMoney] = []
    ) {
        self.sessionTokens = sessionTokens
        self.sessionTokensIncomplete = sessionTokensIncomplete
        self.spentSinceAppStart = spentSinceAppStart
    }

    public var hasContent: Bool { !sessionTokens.isEmpty || !spentSinceAppStart.isEmpty }
}

/// The first balance reading per account in this app run, in memory only.
/// It is never persisted: a new run starts without a baseline.
public struct BalanceBaselines: Equatable, Sendable {
    private struct Entry: Equatable, Sendable {
        var first: [String: Double]
        var last: [String: Double]
        /// Set by a top-up or a currency change. The difference then no longer
        /// says what was used, for the rest of the run.
        var invalid: Bool
    }

    private var entries: [String: Entry] = [:]

    public init() {}

    /// Records a `.current` balance reading of one account.
    public mutating func record(_ amounts: [AccountMoney], for id: String) {
        var byCurrency: [String: Double] = [:]
        var duplicate = false
        for money in amounts {
            if byCurrency[money.currency] != nil { duplicate = true }
            byCurrency[money.currency] = money.amount
        }
        guard var entry = entries[id] else {
            entries[id] = Entry(first: byCurrency, last: byCurrency, invalid: duplicate)
            return
        }
        if duplicate || Set(byCurrency.keys) != Set(entry.first.keys) {
            entry.invalid = true
        }
        for (currency, amount) in byCurrency {
            if let previous = entry.last[currency], amount > previous { entry.invalid = true }
        }
        entry.last = byCurrency
        entries[id] = entry
    }

    /// Forgets the account's baseline, for a replaced or removed key.
    public mutating func reset(_ id: String) {
        entries[id] = nil
    }

    /// The decrease since the first reading, per currency, sorted by code.
    /// Only amounts that round to at least one cent are returned.
    public func spent(for id: String) -> [AccountMoney] {
        guard let entry = entries[id], !entry.invalid else { return [] }
        return entry.first.keys.sorted().compactMap { currency in
            guard let first = entry.first[currency], let last = entry.last[currency] else { return nil }
            let difference = first - last
            guard (difference * 100).rounded() >= 1 else { return nil }
            return AccountMoney(amount: difference, currency: currency)
        }
    }
}

public extension UsageOverviewPresenter {
    /// The consumption rows under a balance: the difference since app start
    /// (only beside a current balance) and the tokens of live sessions on
    /// the provider's models. Never a computed cost.
    static func consumptionMetrics(
        _ consumption: BalanceConsumption, providerName: String,
        quota: AccountQuotaState
    ) -> [UsageOverviewMetric] {
        var metrics: [UsageOverviewMetric] = []
        if case .current(.balance, _) = quota {
            for money in consumption.spentSinceAppStart {
                metrics.append(
                    UsageOverviewMetric(
                        id: "spent-\(money.currency)",
                        label: "Verbrauch seit App-Start",
                        value: moneyText(money.amount, currency: money.currency),
                        detail: "Gemeldetes Guthaben, alle Clients mit diesem Schlüssel"))
            }
        }
        if !consumption.sessionTokens.isEmpty {
            metrics.append(
                UsageOverviewMetric(
                    id: "session-model-tokens",
                    label: consumption.sessionTokensIncomplete
                        ? "Erfasste Tokens seit Beobachtungsstart" : "Tokens seit Beobachtungsstart",
                    value: UsageValueFormatter.tokensText([providerName: consumption.sessionTokens]),
                    detail: "Laufende Sitzungen mit \(providerName)-Modellen"))
        }
        return metrics
    }
}
