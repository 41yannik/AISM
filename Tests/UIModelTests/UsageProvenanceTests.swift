import XCTest
@testable import UIModel

/// Usage has two origins: provider-account quota and session-local counters.
/// The hover card must keep them visibly distinct and never invent a bar.
final class UsageProvenanceTests: XCTestCase {

    func testAccountQuotaAndSessionCountersNameTheirScope() {
        let quota = SessionUsagePresentation(
            kind: .subscription,
            contextText: "Codex-Konto · Anbieter-Kontingent",
            metrics: [
                SessionUsageMetric(
                    id: "week", label: "7 Tage", value: "61 % übrig",
                    remainingFraction: 0.61)
            ])
        let tokens = SessionUsagePresentation(
            kind: .tokens,
            contextText: "Claude Code · diese Session",
            metrics: [
                SessionUsageMetric(
                    id: "tokens", label: "Session-Tokens", value: "1.0k in · 200 out")
            ])

        XCTAssertNotEqual(quota.contextText, tokens.contextText)
        XCTAssertEqual(quota.metrics.first?.remainingFraction, 0.61)
        XCTAssertNil(tokens.metrics.first?.remainingFraction)
    }

    func testInvalidQuotaFractionFailsClosedWithoutABar() {
        XCTAssertNil(
            SessionUsageMetric(
                id: "negative", label: "5 Std.", value: "unbekannt",
                remainingFraction: -0.1
            ).remainingFraction)
        XCTAssertNil(
            SessionUsageMetric(
                id: "overflow", label: "5 Std.", value: "unbekannt",
                remainingFraction: 1.1
            ).remainingFraction)
        XCTAssertNil(
            SessionUsageMetric(
                id: "nan", label: "5 Std.", value: "unbekannt",
                remainingFraction: .nan
            ).remainingFraction)
    }

    func testUsagePresentationCarriesOnlyProjectedMetadataFields() {
        let value = SessionUsagePresentation(kind: .unavailable, metrics: [])
        let mirrored = Mirror(reflecting: value).children.compactMap(\.label).sorted()
        // ageText and note are the overview's "Stand" line and refresh hint
        // (2026-10-06), display text only.
        XCTAssertEqual(
            mirrored, ["ageText", "contextText", "kind", "metrics", "note"],
            "no provenance or price facts ride along with the card")
    }
}
