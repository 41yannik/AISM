import XCTest
import DomainCore
import SessionStoreKit
import ServerKit
import UIModel
import SessionSourceKit
@testable import AppCore

/// ADR-021 addendum: the overview shows the newest live session's totals and
/// the newest rate-limit mark. A sample that only carries a rate-limit flag
/// must not hide the totals another live session reported.
@MainActor
final class AppModelUsageFactsNewestTests: XCTestCase {
    let base = Date(timeIntervalSince1970: 1_787_384_000)

    /// Starts a model, yields one snapshot and waits until `readyProvider`
    /// reports facts, which proves the snapshot landed.
    private func model(
        _ samples: [String: SessionUsageSample], readyProvider: String = "grok"
    ) async -> (AppModel, AsyncStream<[String: SessionUsageSample]>.Continuation) {
        let (stream, continuation) = AsyncStream.makeStream(
            of: [String: SessionUsageSample].self)
        let model = AppModel(
            store: SessionStore(
                persistence: AppModelTests.MemoryStore(initial: .empty), now: { self.base }),
            diagnostics: DiagnosticsInputs(
                socketPath: "/tmp/s.sock", listening: { true },
                serverDiagnostics: { ServerDiagnostics() }, accessibilityTrusted: { false },
                hooksInstalled: { true }, hotkeyStatus: { .registered }),
            now: { self.base },
            usageStream: stream)
        await model.start()
        continuation.yield(samples)
        for _ in 0..<400 where model.liveUsageFacts(providerID: readyProvider) == nil {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        return (model, continuation)
    }

    private func totals(_ input: Int) -> [String: UsageTokenTotals] {
        ["grok-test-model": UsageTokenTotals(inputTokens: input, outputTokens: 10)]
    }

    func testRateLimitOnlySampleDoesNotHideOlderTotals() async {
        let withTotals = SessionUsageSample(
            totalsByModel: totals(1_000), scope: .providerSessionTotal,
            observedAt: base.addingTimeInterval(-600), providerReportedCostUSD: 0.42)
        let flagOnly = SessionUsageSample(
            totalsByModel: [:], scope: .providerSessionTotal,
            observedAt: base, rateLimitedAt: base.addingTimeInterval(-60))
        let (model, continuation) = await model(["grok#a": withTotals, "grok#b": flagOnly])
        defer { model.stop(); continuation.finish() }

        let facts = model.liveUsageFacts(providerID: "grok")
        XCTAssertEqual(
            facts?.totals, UsageTokenTotals(inputTokens: 1_000, outputTokens: 10),
            "totals come from the newest sample that has totals")
        XCTAssertEqual(facts?.costUSD, 0.42, "the cost travels with its totals")
        XCTAssertEqual(facts?.rateLimitedAt, base.addingTimeInterval(-60))
    }

    func testTotalsComeFromTheNewestSampleWithTotalsAndAreNeverSummed() async {
        let older = SessionUsageSample(
            totalsByModel: totals(1_000), scope: .providerSessionTotal,
            totalsIncomplete: true, observedAt: base.addingTimeInterval(-900),
            providerReportedCostUSD: 1.0, rateLimitedAt: base.addingTimeInterval(-300))
        let newer = SessionUsageSample(
            totalsByModel: totals(7), scope: .providerSessionTotal,
            observedAt: base.addingTimeInterval(-100),
            rateLimitedAt: base.addingTimeInterval(-800))
        let (model, continuation) = await model(["grok#a": older, "grok#b": newer])
        defer { model.stop(); continuation.finish() }

        let facts = model.liveUsageFacts(providerID: "grok")
        XCTAssertEqual(facts?.totals, UsageTokenTotals(inputTokens: 7, outputTokens: 10))
        XCTAssertEqual(facts?.totalsIncomplete, false)
        XCTAssertNil(facts?.costUSD, "the older sample's cost never joins newer totals")
        XCTAssertEqual(
            facts?.rateLimitedAt, base.addingTimeInterval(-300),
            "the rate limit stays the newest mark across samples")
    }

    func testOtherProvidersAndEmptySamplesGiveNil() async {
        let other = SessionUsageSample(
            totalsByModel: totals(5), scope: .providerSessionTotal, observedAt: base)
        let empty = SessionUsageSample(
            totalsByModel: [:], scope: .providerSessionTotal, observedAt: base)
        let (model, continuation) = await model(
            ["grokx#a": other, "grok#b": empty], readyProvider: "grokx")
        defer { model.stop(); continuation.finish() }
        XCTAssertNotNil(model.liveUsageFacts(providerID: "grokx"), "snapshot landed")

        XCTAssertNil(
            model.liveUsageFacts(providerID: "grok"),
            "prefix is providerID#, and a sample without content is nothing")
    }
}
