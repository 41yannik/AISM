import XCTest
import DomainCore
import SessionSourceKit
@testable import AppCore

/// The join behind the DeepSeek card's token row (ADR-020, amendment
/// 2026-10-08): model rows of every live session whose model id starts with
/// the provider's prefix, whatever client ran the session.
final class LiveModelTokensTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)

    private func sample(
        _ totals: [String: UsageTokenTotals], scope: UsageCounterScope = .sinceObservationStart,
        incomplete: Bool = false
    ) -> SessionUsageSample {
        SessionUsageSample(
            totalsByModel: totals, scope: scope,
            totalsIncomplete: incomplete, observedAt: base)
    }

    private func tokens(_ input: Int, _ output: Int = 0) -> UsageTokenTotals {
        UsageTokenTotals(inputTokens: input, outputTokens: output)
    }

    func testSumsMatchingModelsAcrossClients() throws {
        let result = try XCTUnwrap(
            AppModel.modelTokens(
                samples: [
                    "qwen-code#a": sample(["deepseek-v4-pro": tokens(100, 10), "qwen3.8-max": tokens(7)]),
                    "opencode#b": sample(["DeepSeek-Chat": tokens(50, 5)]),
                    "claude#c": sample(["claude-opus": tokens(999)]),
                ], modelPrefix: "deepseek-"))
        XCTAssertEqual(result.totals, tokens(150, 15))
        XCTAssertFalse(result.incomplete)
    }

    /// An OpenRouter-style id is billed by OpenRouter, not the DeepSeek key.
    func testRoutedModelIdsDoNotMatch() {
        XCTAssertNil(
            AppModel.modelTokens(
                samples: ["opencode#a": sample(["deepseek/deepseek-chat": tokens(10)])],
                modelPrefix: "deepseek-"))
    }

    /// A provider session total holds history from before AISM looked, so
    /// it would make "seit Beobachtungsstart" untrue.
    func testProviderSessionTotalsAreNotSummed() {
        XCTAssertNil(
            AppModel.modelTokens(
                samples: ["codex#a": sample(["deepseek-chat": tokens(10)], scope: .providerSessionTotal)],
                modelPrefix: "deepseek-"))
    }

    func testDroppedModelRowsMarkTheSumIncomplete() throws {
        let result = try XCTUnwrap(
            AppModel.modelTokens(
                samples: [
                    "qwen-code#a": sample(["deepseek-chat": tokens(10)]),
                    "qwen-code#b": sample(["qwen3.8-max": tokens(1)], incomplete: true),
                ], modelPrefix: "deepseek-"))
        XCTAssertEqual(result.totals, tokens(10))
        XCTAssertTrue(result.incomplete)
    }

    func testNoMatchingSessionsGiveNil() {
        XCTAssertNil(AppModel.modelTokens(samples: [:], modelPrefix: "deepseek-"))
        XCTAssertNil(
            AppModel.modelTokens(
                samples: ["qwen-code#a": sample(["deepseek-chat": UsageTokenTotals()])],
                modelPrefix: "deepseek-"))
        XCTAssertNil(
            AppModel.modelTokens(
                samples: ["qwen-code#a": sample(["deepseek-chat": tokens(1)])], modelPrefix: ""))
    }
}
