import XCTest
import DomainCore
@testable import UIModel

/// ADR-021 addendum: a rate-limit mark speaks in the present tense only while
/// it is as fresh as the hover-card window. Older marks stay visible with
/// their time, but read as past.
final class ProviderRateLimitAgeTests: XCTestCase {
    let utc = TimeZone(identifier: "UTC")!
    let now = Date(timeIntervalSince1970: 1_787_384_000)

    private func rateLimitRow(limitedAt: Date) -> UsageOverviewMetric? {
        UsageOverviewPresenter.providerFactMetrics(
            UsageProviderFacts(rateLimitedAt: limitedAt), providerName: "Grok",
            timeZone: utc, now: now
        ).first { $0.id == "rate-limit" }
    }

    func testFreshMarkReadsReached() {
        let limitedAt = now.addingTimeInterval(-60)
        let row = rateLimitRow(limitedAt: limitedAt)
        XCTAssertEqual(row?.value, "Erreicht")
        XCTAssertEqual(
            row?.detail,
            UsageOverviewPresenter.standText(limitedAt, now: now, timeZone: utc))
    }

    func testMarkAtTheWindowEdgeStillReadsReached() {
        let row = rateLimitRow(
            limitedAt: now.addingTimeInterval(-UsageProviderFacts.rateLimitCurrentWindow))
        XCTAssertEqual(row?.value, "Erreicht")
    }

    func testMarkOlderThanTheWindowReadsLastReached() {
        let limitedAt = now.addingTimeInterval(-UsageProviderFacts.rateLimitCurrentWindow - 1)
        let row = rateLimitRow(limitedAt: limitedAt)
        XCTAssertEqual(row?.value, "Zuletzt erreicht")
        XCTAssertEqual(
            row?.detail,
            UsageOverviewPresenter.standText(limitedAt, now: now, timeZone: utc))
    }

    func testDaysOldMarkNeverReadsAsCurrent() {
        let limitedAt = now.addingTimeInterval(-3 * 24 * 3600)
        let row = rateLimitRow(limitedAt: limitedAt)
        XCTAssertEqual(row?.value, "Zuletzt erreicht")
        XCTAssertEqual(row?.detail?.hasPrefix("Stand "), true)
    }

    func testWindowMatchesTheHoverCardFreshness() {
        XCTAssertEqual(UsageProviderFacts.rateLimitCurrentWindow, 15 * 60)
    }
}
