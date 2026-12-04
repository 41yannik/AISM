import XCTest
import DomainCore
@testable import UIModel

/// ADR-021 addendum: a provider without a documented quota shows only what
/// its own local files say, labelled as such, never as a remaining share.
final class ProviderUsageFactsTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!
    private let now = Date(timeIntervalSince1970: 1_787_384_000)

    private var grok: UsageAccountDescriptor { UsageAccountCatalog.descriptor(id: "grok")! }

    private func card(
        facts: UsageProviderFacts?, signIn: AccountSignInState = .credentialFound
    ) -> UsageOverviewContent {
        UsageOverviewPresenter.content(
            accounts: [(grok, signIn, .notProvided)],
            providerFacts: facts.map { ["grok": $0] } ?? [:],
            timeZone: utc, now: now)
    }

    private let totals = UsageTokenTotals(inputTokens: 12_400, outputTokens: 3_100)

    func testCardKeepsSayingNoQuotaAndShowsRateLimitTokensAndCostLabelledLautGrok() throws {
        let limitedAt = Date(timeIntervalSince1970: 1_787_383_950)
        let content = card(
            facts: UsageProviderFacts(
                totals: totals, costUSD: 0.42, rateLimitedAt: limitedAt))
        let card = try XCTUnwrap(content.cards.first)
        XCTAssertEqual(
            card.note,
            "Angemeldet (lokal erkannt). "
                + UsageOverviewPresenter.grokQuotaNote(hasFacts: true, hasOrganization: false))
        XCTAssertEqual(card.metrics.map(\.label), ["Rate-Limit", "Tokens", "Kosten (laut Grok)"])
        XCTAssertEqual(card.metrics[0].value, "Erreicht")
        XCTAssertEqual(card.metrics[0].detail, "Stand 07:32")
        XCTAssertEqual(card.metrics[1].value, "12.4k in · 3.1k out")
        XCTAssertEqual(card.metrics[2].value, "0,42\u{00A0}USD")
        XCTAssertEqual(card.metrics[2].detail, "Seit Sitzungsstart, inkl. übernommenem Verlauf")
        XCTAssertEqual(content.hiddenCount, 0)
    }

    func testNothingEverReadsAsRemainingOrAPercentageOrCostWithoutTheSource() throws {
        let content = card(
            facts: UsageProviderFacts(
                totals: totals, costUSD: 1, rateLimitedAt: now))
        let card = try XCTUnwrap(content.cards.first)
        let text =
            ([card.note] + card.metrics.flatMap { [$0.label, $0.value, $0.detail] }
            + [card.accessibilityLabel]).compactMap { $0 }.joined(separator: " | ")
        XCTAssertFalse(text.contains("übrig"))
        XCTAssertFalse(text.contains("%"))
        XCTAssertTrue(card.metrics.allSatisfy { $0.remainingFraction == nil })
        for metric in card.metrics where metric.label.hasPrefix("Kosten") {
            XCTAssertTrue(metric.label.contains("laut Grok"))
        }
    }

    func testRateLimitStampOfAnOtherDayNamesTheDate() throws {
        let yesterday = now.addingTimeInterval(-26 * 3_600)
        let card = try XCTUnwrap(card(facts: UsageProviderFacts(rateLimitedAt: yesterday)).cards.first)
        XCTAssertEqual(card.metrics.first?.detail, "Stand 21.08. um 05:33 Uhr")
        XCTAssertEqual(card.metrics.count, 1, "no totals, no cost row")
    }

    func testIncompleteTotalsSayErfassteTokensAndCarryNoCost() throws {
        let card = try XCTUnwrap(
            card(
                facts: UsageProviderFacts(
                    totals: totals, totalsIncomplete: true, costUSD: nil)
            ).cards.first)
        XCTAssertEqual(card.metrics.map(\.label), ["Erfasste Tokens"])
    }

    /// Flipped deliberately (2026-10-02): a connected account without facts
    /// used to be hidden; it now shows that no quota exists (ADR-021 §5) and
    /// still no rows, because a cost alone is not content.
    func testWithoutFactsOrWithoutContentTheCardShowsNoQuotaAndNoRows() throws {
        for facts in [nil, UsageProviderFacts(), UsageProviderFacts(costUSD: 3)] {
            let content = card(facts: facts)
            let shown = try XCTUnwrap(content.cards.first)
            XCTAssertTrue(shown.metrics.isEmpty, "a cost alone, without totals or a limit, is no row")
            XCTAssertEqual(content.hiddenCount, 0)
            XCTAssertTrue(
                shown.note?.hasSuffix(
                    UsageOverviewPresenter.grokQuotaNote(hasFacts: false, hasOrganization: false))
                    == true)
        }
    }

    func testNotSignedInStaysHiddenEvenWithFacts() {
        let content = card(facts: UsageProviderFacts(totals: totals), signIn: .signedOut)
        XCTAssertEqual(content.cards.count, 0)
        XCTAssertEqual(content.hiddenCount, 1)
    }

    func testFactsNeverTouchAccountsThatHaveADocumentedQuota() throws {
        let claude = UsageAccountCatalog.descriptor(id: "claude")!
        let content = UsageOverviewPresenter.content(
            accounts: [(claude, .signedIn(plan: "Max"), .loading)],
            providerFacts: ["claude": UsageProviderFacts(totals: totals, costUSD: 5)],
            timeZone: utc, now: now)
        XCTAssertEqual(content.cards.first?.metrics.count, 0)
        XCTAssertEqual(content.cards.first?.note, "Wird abgerufen …")
    }

    func testCostMetricRequiresAFiniteNonNegativeValue() {
        XCTAssertEqual(
            UsageValueFormatter.providerCostMetric(usd: 0.42, providerName: "Grok")?.value,
            "0,42\u{00A0}USD")
        XCTAssertEqual(
            UsageValueFormatter.providerCostMetric(usd: 1.0, providerName: "Grok")?.value,
            "1,00\u{00A0}USD")
        XCTAssertEqual(
            UsageValueFormatter.providerCostMetric(usd: 0, providerName: "Grok")?.value,
            "0,00\u{00A0}USD")
        for bad: Double? in [nil, -0.01, .nan, .infinity, -.infinity] {
            XCTAssertNil(UsageValueFormatter.providerCostMetric(usd: bad, providerName: "Grok"))
        }
        XCTAssertEqual(
            UsageValueFormatter.providerCostMetric(usd: 1, providerName: "")?.label,
            "Kosten (laut Anbieter)")
    }

    func testHasContentNeedsTotalsOrALimit() {
        XCTAssertFalse(UsageProviderFacts().hasContent)
        XCTAssertFalse(UsageProviderFacts(costUSD: 2).hasContent)
        XCTAssertTrue(UsageProviderFacts(totals: totals).hasContent)
        XCTAssertTrue(UsageProviderFacts(rateLimitedAt: now).hasContent)
    }

    /// Two models whose counters add up past Int.max must not crash the
    /// hover text.
    func testTokenTextSurvivesCountersThatOverflowWhenAdded() {
        let half = Int.max / 2 + 1
        let text = UsageValueFormatter.tokensText([
            "a": UsageTokenTotals(inputTokens: half, outputTokens: half),
            "b": UsageTokenTotals(inputTokens: half, outputTokens: half),
        ])
        XCTAssertTrue(text.contains(" in · "))
        XCTAssertTrue(text.hasSuffix(" out"))
    }
}
