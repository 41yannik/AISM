import XCTest
@testable import UIModel
import DomainCore

/// The DeepSeek card shows what is consumed without a price table: tokens
/// of live sessions on DeepSeek models and the difference of two balances
/// the provider reported in this app run (ADR-020, amendment 2026-10-08).
final class BalanceConsumptionTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!

    private func usd(_ amount: Double) -> AccountMoney { AccountMoney(amount: amount, currency: "USD")! }
    private func cny(_ amount: Double) -> AccountMoney { AccountMoney(amount: amount, currency: "CNY")! }

    // MARK: Baselines

    func testNoBaselineMeansNoDifference() {
        XCTAssertEqual(BalanceBaselines().spent(for: "deepseek"), [])
    }

    func testFirstReadingIsTheBaselineAndShowsNothingYet() {
        var baselines = BalanceBaselines()
        baselines.record([usd(9.53)], for: "deepseek")
        XCTAssertEqual(baselines.spent(for: "deepseek"), [])
    }

    func testDecreaseWithTheSameCurrencyIsTheDifference() throws {
        var baselines = BalanceBaselines()
        baselines.record([usd(9.53)], for: "deepseek")
        baselines.record([usd(9.30)], for: "deepseek")
        baselines.record([usd(9.11)], for: "deepseek")
        let spent = try XCTUnwrap(baselines.spent(for: "deepseek").first)
        XCTAssertEqual(spent.currency, "USD")
        XCTAssertEqual(spent.amount, 0.42, accuracy: 0.000_001)
    }

    func testUnchangedBalanceShowsNothing() {
        var baselines = BalanceBaselines()
        baselines.record([usd(9.11)], for: "deepseek")
        baselines.record([usd(9.11)], for: "deepseek")
        XCTAssertEqual(baselines.spent(for: "deepseek"), [])
    }

    /// After a top-up the difference no longer says what was used, also not
    /// after the balance later drops below the baseline again.
    func testTopUpHidesTheDifferenceForTheRestOfTheRun() {
        var baselines = BalanceBaselines()
        baselines.record([usd(10)], for: "deepseek")
        baselines.record([usd(9)], for: "deepseek")
        baselines.record([usd(14)], for: "deepseek")
        XCTAssertEqual(baselines.spent(for: "deepseek"), [])
        baselines.record([usd(8)], for: "deepseek")
        XCTAssertEqual(baselines.spent(for: "deepseek"), [])
    }

    func testCurrencyChangeHidesTheDifference() {
        var baselines = BalanceBaselines()
        baselines.record([usd(10)], for: "deepseek")
        baselines.record([cny(9)], for: "deepseek")
        XCTAssertEqual(baselines.spent(for: "deepseek"), [])
    }

    func testResetStartsANewBaseline() {
        var baselines = BalanceBaselines()
        baselines.record([usd(10)], for: "deepseek")
        baselines.reset("deepseek")
        baselines.record([usd(4)], for: "deepseek")
        baselines.record([usd(3)], for: "deepseek")
        XCTAssertEqual(baselines.spent(for: "deepseek").map(\.amount), [1])
    }

    func testAccountsAreKeptApart() {
        var baselines = BalanceBaselines()
        baselines.record([usd(10)], for: "deepseek")
        baselines.record([usd(5)], for: "kimi")
        baselines.record([usd(9)], for: "deepseek")
        XCTAssertEqual(baselines.spent(for: "kimi"), [])
        XCTAssertEqual(baselines.spent(for: "deepseek").map(\.amount), [1])
    }

    // MARK: Card rows

    private func deepSeekCard(
        quota: AccountQuotaState = .current(
            .balance([AccountMoney(amount: 9.11, currency: "USD")!]),
            observedAt: Date()),
        consumption: BalanceConsumption?
    ) throws -> UsageOverviewCard {
        let descriptor = try XCTUnwrap(UsageAccountCatalog.descriptor(id: "deepseek"))
        let content = UsageOverviewPresenter.content(
            accounts: [(descriptor, .keyStored, quota)],
            consumption: consumption.map { ["deepseek": $0] } ?? [:],
            timeZone: utc)
        return try XCTUnwrap(content.cards.first)
    }

    func testCardWithoutConsumptionShowsOnlyTheBalance() throws {
        let card = try deepSeekCard(consumption: nil)
        XCTAssertEqual(card.metrics.map(\.label), ["Guthaben"])
    }

    func testCardShowsTokensOfDeepSeekSessions() throws {
        let totals = UsageTokenTotals(inputTokens: 12_000, outputTokens: 800, cacheReadTokens: 5_000)
        let card = try deepSeekCard(consumption: BalanceConsumption(sessionTokens: totals))
        let row = try XCTUnwrap(card.metrics.first { $0.id == "session-model-tokens" })
        XCTAssertEqual(row.label, "Tokens seit Beobachtungsstart")
        XCTAssertEqual(row.value, UsageValueFormatter.tokensText(["deepseek": totals]))
        XCTAssertEqual(row.detail, "Laufende Sitzungen mit DeepSeek-Modellen")
        XCTAssertNil(row.remainingFraction)
        XCTAssertEqual(card.metrics.map(\.label), ["Guthaben", "Tokens seit Beobachtungsstart"])
    }

    func testIncompleteTokensSayTheyAreWhatWasCaptured() throws {
        let card = try deepSeekCard(
            consumption: BalanceConsumption(
                sessionTokens: UsageTokenTotals(inputTokens: 1), sessionTokensIncomplete: true))
        XCTAssertEqual(card.metrics.last?.label, "Erfasste Tokens seit Beobachtungsstart")
    }

    func testCardShowsTheBalanceDifferenceSinceAppStart() throws {
        let card = try deepSeekCard(
            consumption: BalanceConsumption(
                spentSinceAppStart: [AccountMoney(amount: 0.42, currency: "USD")!]))
        let row = try XCTUnwrap(card.metrics.first { $0.id == "spent-USD" })
        XCTAssertEqual(row.label, "Verbrauch seit App-Start")
        XCTAssertEqual(row.value, "0,42\u{00A0}USD")
        XCTAssertEqual(row.detail, "Gemeldetes Guthaben, alle Clients mit diesem Schlüssel")
        XCTAssertNil(row.remainingFraction)
        XCTAssertFalse(card.metrics.contains { $0.value.contains("Kosten") || $0.label.contains("Kosten") })
    }

    /// Without a current balance the difference would describe an old
    /// reading next to a failure note, so it is not shown.
    func testDifferenceNeedsACurrentBalance() throws {
        let card = try deepSeekCard(
            quota: .failed,
            consumption: BalanceConsumption(
                spentSinceAppStart: [AccountMoney(amount: 0.42, currency: "USD")!]))
        XCTAssertFalse(card.metrics.contains { $0.id.hasPrefix("spent-") })
    }

    func testEmptyConsumptionAddsNoRow() throws {
        let card = try deepSeekCard(consumption: BalanceConsumption())
        XCTAssertEqual(card.metrics.map(\.label), ["Guthaben"])
    }
}
