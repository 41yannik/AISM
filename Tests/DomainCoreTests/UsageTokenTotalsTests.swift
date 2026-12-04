import XCTest
@testable import DomainCore

/// Usage numbers come from files the product does not control: sums must clamp
/// instead of trapping, and implausible counters are recognisable.
final class UsageTokenTotalsTests: XCTestCase {
    func testSumsClampInsteadOfTrapping() {
        let half = Int.max / 2 + 1
        let sum =
            UsageTokenTotals(
                inputTokens: half, outputTokens: half,
                cacheReadTokens: half, cacheWriteTokens: half)
            + UsageTokenTotals(
                inputTokens: half, outputTokens: half,
                cacheReadTokens: half, cacheWriteTokens: half)
        XCTAssertEqual(sum.inputTokens, Int.max)
        XCTAssertEqual(sum.outputTokens, Int.max)
        XCTAssertEqual(sum.cacheReadTokens, Int.max)
        XCTAssertEqual(sum.cacheWriteTokens, Int.max)
        XCTAssertEqual(UsageTokenTotals.saturatingAdd(Int.min, -1), Int.min)
        XCTAssertEqual(UsageTokenTotals.saturatingAdd(2, 3), 5)
    }

    func testPlausibilityCapIsOneQuadrillion() {
        XCTAssertEqual(UsageTokenTotals.plausibleCounterMaximum, 1_000_000_000_000_000)
        XCTAssertTrue(UsageTokenTotals(inputTokens: 1_000_000_000_000_000).isPlausible)
        XCTAssertFalse(UsageTokenTotals(outputTokens: 1_000_000_000_000_001).isPlausible)
        XCTAssertFalse(UsageTokenTotals(cacheReadTokens: Int.max).isPlausible)
        XCTAssertFalse(UsageTokenTotals(cacheWriteTokens: -1).isPlausible)
        XCTAssertTrue(UsageTokenTotals().isPlausible)
    }
}
