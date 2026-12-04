import XCTest
import DomainCore
@testable import SessionSourceKit

/// Codex usage comes from cumulative `token_count` events, the model from
/// `turn_context`, and the account mode from `rate_limits`. These tests pin
/// the replacement (never summation) semantics and the derivation rules.
final class CodexUsageTests: XCTestCase {

    let home = URL(fileURLWithPath: "/fake/home")
    let now = Date(timeIntervalSince1970: 3_000_100)
    let sessionID = "019f88f9-1111-7000-8000-aaaaaaaaaaaa"
    var storageKey: String { "codex#" + sessionID }

    var fs: FakeFileSystem!
    var rolloutURL: URL!

    override func setUp() {
        fs = FakeFileSystem()
        fs.addDirectory(home.appendingPathComponent(".codex/sessions"))
        // now = Date(timeIntervalSince1970: 3_000_100) is 1970-02-04 17:21:40 UTC;
        // the source walks exactly this day directory (and yesterday's).
        let day = home.appendingPathComponent(".codex/sessions/1970/02/04")
        fs.addDirectory(day)
        rolloutURL = day.appendingPathComponent(
            "rollout-1970-02-04T17-21-40-\(sessionID).jsonl")
    }

    private func metaLine(parentThreadID: String? = nil, subagent: Bool = false) -> [String: Any] {
        var payload: [String: Any] = ["id": sessionID, "cwd": "/repo"]
        if let parentThreadID { payload["parent_thread_id"] = parentThreadID }
        if subagent { payload["source"] = ["subagent": true] }
        return ["timestamp": "1970-01-08T12:00:00.000Z", "type": "session_meta", "payload": payload]
    }

    private func turnContextLine(model: String) -> [String: Any] {
        [
            "timestamp": "1970-01-08T12:00:01.000Z", "type": "turn_context",
            "payload": ["type": "turn_context", "model": model],
        ]
    }

    private func tokenCountLine(
        input: Int, output: Int, cached: Int = 0, cacheWrite: Int = 0, reasoning: Int = 0,
        planType: String? = nil, hasCredits: Bool? = nil,
        windowUsedPercent: Double? = nil, windowMinutes: Int? = nil,
        windowResetsAt: Int? = nil,
        secondaryUsedPercent: Double? = nil, secondaryMinutes: Int? = nil,
        secondaryResetsAt: Int? = nil,
        timestamp: String = "1970-01-08T12:00:02.000Z"
    ) -> [String: Any] {
        var payload: [String: Any] = [
            "type": "token_count",
            "info": [
                "total_token_usage": [
                    "input_tokens": input, "output_tokens": output,
                    "cached_input_tokens": cached,
                    "cache_write_input_tokens": cacheWrite,
                    "reasoning_output_tokens": reasoning,
                    "total_tokens": input + output + cached + cacheWrite + reasoning,
                ]
            ],
        ]
        var rateLimits: [String: Any] = [:]
        if let planType { rateLimits["plan_type"] = planType }
        if let hasCredits { rateLimits["credits"] = ["has_credits": hasCredits] }
        var primary: [String: Any] = [:]
        if let windowUsedPercent { primary["used_percent"] = windowUsedPercent }
        if let windowMinutes { primary["window_minutes"] = windowMinutes }
        if let windowResetsAt { primary["resets_at"] = windowResetsAt }
        if !primary.isEmpty { rateLimits["primary"] = primary }
        var secondary: [String: Any] = [:]
        if let secondaryUsedPercent { secondary["used_percent"] = secondaryUsedPercent }
        if let secondaryMinutes { secondary["window_minutes"] = secondaryMinutes }
        if let secondaryResetsAt { secondary["resets_at"] = secondaryResetsAt }
        if !secondary.isEmpty { rateLimits["secondary"] = secondary }
        if !rateLimits.isEmpty { payload["rate_limits"] = rateLimits }
        return ["timestamp": timestamp, "type": "event_msg", "payload": payload]
    }

    private func addRollout(lines: [[String: Any]]) {
        fs.addJSONL(rolloutURL, lines: lines)
    }

    private func appendLines(_ lines: [[String: Any]]) {
        let existing = fs.contents(of: rolloutURL) ?? Data()
        var data = existing
        for line in lines {
            data.append(try! JSONSerialization.data(withJSONObject: line))
            data.append(0x0A)
        }
        fs.addFile(rolloutURL, data)
    }

    private func source() -> CodexLocalSource {
        CodexLocalSource(
            home: home, fileSystem: fs.system,
            processLocator: FakeOpenSessionProcessLocator(locations: [:]))
    }

    // MARK: Cumulative semantics

    /// First contact reads the provider's own cumulative total from byte zero
    /// — that is not backfill, that is the exact session figure.
    func testFirstContactCarriesTheExactProviderSessionTotal() throws {
        addRollout(lines: [
            metaLine(),
            turnContextLine(model: "gpt-5.6-sol"),
            tokenCountLine(input: 1_000, output: 500, cached: 100),
        ])

        let result = source().scanUsage(now: now, previous: .empty)

        let sample = try XCTUnwrap(result.samples[storageKey])
        XCTAssertEqual(sample.scope, .providerSessionTotal)
        XCTAssertEqual(
            sample.totalsByModel["gpt-5.6-sol"],
            UsageTokenTotals(inputTokens: 1_000, outputTokens: 500, cacheReadTokens: 100))
    }

    /// Later events REPLACE the figure; summing them would double every turn.
    func testLaterTokenCountsReplaceRatherThanSum() throws {
        addRollout(lines: [
            metaLine(),
            turnContextLine(model: "gpt-5.6-sol"),
            tokenCountLine(input: 1_000, output: 500),
        ])
        let first = source().scanUsage(now: now, previous: .empty)

        appendLines([tokenCountLine(input: 3_000, output: 900)])
        let second = source().scanUsage(now: now, previous: UsageLedger(entries: first.accumulators))

        let totals = try XCTUnwrap(second.samples[storageKey]?.totalsByModel["gpt-5.6-sol"])
        XCTAssertEqual(totals.inputTokens, 3_000)
        XCTAssertEqual(totals.outputTokens, 900)
    }

    /// An implausible cumulative total is corrupt input: the previous total
    /// stays, and the reasoning sum cannot overflow.
    func testImplausibleTotalsKeepThePreviousFigureAndNeverOverflow() throws {
        addRollout(lines: [
            metaLine(),
            turnContextLine(model: "gpt-5.6-sol"),
            tokenCountLine(input: 1_000, output: 500),
        ])
        let first = source().scanUsage(now: now, previous: .empty)
        appendLines([
            tokenCountLine(input: Int.max / 2 + 1, output: 1),
            tokenCountLine(input: 10, output: Int.max / 4, reasoning: Int.max / 4),
        ])
        let second = source().scanUsage(now: now, previous: UsageLedger(entries: first.accumulators))
        let totals = try XCTUnwrap(second.samples[storageKey]?.totalsByModel["gpt-5.6-sol"])
        XCTAssertEqual(totals.inputTokens, 1_000)
        XCTAssertEqual(totals.outputTokens, 500)
    }

    func testReasoningTokensFoldIntoOutput() throws {
        addRollout(lines: [
            metaLine(),
            turnContextLine(model: "gpt-5.3-codex"),
            tokenCountLine(input: 10, output: 20, reasoning: 30),
        ])
        let result = source().scanUsage(now: now, previous: .empty)
        let totals = try XCTUnwrap(result.samples[storageKey]?.totalsByModel["gpt-5.3-codex"])
        XCTAssertEqual(totals.outputTokens, 50)
    }

    func testModelComesFromTurnContext() throws {
        addRollout(lines: [metaLine(), tokenCountLine(input: 5, output: 5)])
        let result = source().scanUsage(now: now, previous: .empty)
        let sample = try XCTUnwrap(result.samples[storageKey])
        XCTAssertEqual(
            Array(sample.totalsByModel.keys),
            [CodexLocalSource.unknownModelID])
    }

    // MARK: Account mode derivation

    func testPlanTypeDerivesSubscriptionWithoutKeepingTheString() throws {
        addRollout(lines: [
            metaLine(),
            turnContextLine(model: "gpt-5.5"),
            tokenCountLine(input: 10, output: 10, planType: "plus"),
        ])
        let result = source().scanUsage(now: now, previous: .empty)
        let sample = try XCTUnwrap(result.samples[storageKey])
        XCTAssertEqual(sample.derivedAccountMode, .subscription)
        XCTAssertFalse(
            String(describing: sample).contains("plus"),
            "the raw plan string must be dropped at parse time")
    }

    func testCreditsWithoutPlanDeriveApiCredits() throws {
        addRollout(lines: [
            metaLine(),
            turnContextLine(model: "gpt-5.5"),
            tokenCountLine(input: 10, output: 10, hasCredits: true),
        ])
        let result = source().scanUsage(now: now, previous: .empty)
        XCTAssertEqual(result.samples[storageKey]?.derivedAccountMode, .apiCredits)
    }

    // MARK: Topology and honesty

    func testUnreadableSessionsDirectoryReportsSourceUnreadable() {
        fs.markDirectoryUnreadable(home.appendingPathComponent(".codex/sessions"))
        let result = source().scanUsage(now: now, previous: .empty)
        XCTAssertFalse(result.sourceReadable)
        XCTAssertTrue(result.samples.isEmpty)
        XCTAssertTrue(result.accumulators.isEmpty)
    }

    func testSubagentRolloutsYieldNoUsage() {
        addRollout(lines: [
            metaLine(parentThreadID: "different-parent", subagent: true),
            turnContextLine(model: "gpt-5.5"),
            tokenCountLine(input: 1_000, output: 1_000),
        ])
        let result = source().scanUsage(now: now, previous: .empty)
        XCTAssertTrue(result.samples.isEmpty)
        XCTAssertTrue(result.accumulators.isEmpty)
    }

    func testPartialTrailingLineIsLeftForTheNextRound() throws {
        addRollout(lines: [metaLine(), turnContextLine(model: "gpt-5.5")])
        let first = source().scanUsage(now: now, previous: .empty)

        let existing = fs.contents(of: rolloutURL) ?? Data()
        let partial = try! JSONSerialization.data(
            withJSONObject: tokenCountLine(input: 123, output: 45))
        fs.addFile(rolloutURL, existing + partial)  // no trailing newline
        let second = source().scanUsage(now: now, previous: UsageLedger(entries: first.accumulators))
        XCTAssertNil(second.samples[storageKey], "a partial line must not be counted yet")

        fs.addFile(rolloutURL, existing + partial + Data([0x0A]))
        let third = source().scanUsage(now: now, previous: UsageLedger(entries: second.accumulators))
        XCTAssertEqual(third.samples[storageKey]?.totalsByModel["gpt-5.5"]?.inputTokens, 123)
    }

    /// Agent message text exists in the same file and must never surface.
    func testUsageScanLeaksNothingFromTheRollout() {
        addRollout(lines: [
            metaLine(),
            turnContextLine(model: "gpt-5.6-terra"),
            [
                "timestamp": "1970-01-08T12:00:03.000Z", "type": "event_msg",
                "payload": ["type": "agent_message", "message": "LEAK-AGENT-TEXT"],
            ],
            tokenCountLine(input: 10, output: 10),
        ])
        let result = source().scanUsage(now: now, previous: .empty)
        XCTAssertFalse(String(describing: result.samples).contains("LEAK-AGENT-TEXT"))
        XCTAssertFalse(String(describing: result.accumulators).contains("LEAK-AGENT-TEXT"))
        XCTAssertNotNil(result.samples[storageKey], "usage itself must still be counted")
    }

    // MARK: Subscription window (rate_limits.primary)

    /// Window state is the provider's own figure, passed through uncomputed:
    /// percent, window length and reset instant as written into the rollout.
    func testPrimaryWindowIsPassedThroughAsReported() throws {
        addRollout(lines: [
            metaLine(),
            turnContextLine(model: "gpt-5.6-sol"),
            tokenCountLine(
                input: 100, output: 50, planType: "plus",
                windowUsedPercent: 83.0, windowMinutes: 10_080,
                windowResetsAt: 1_787_301_745),
        ])

        let result = source().scanUsage(now: now, previous: .empty)

        let sample = try XCTUnwrap(result.samples[storageKey])
        let window = try XCTUnwrap(sample.windows.first)
        XCTAssertEqual(window.usedPercent, 83.0)
        XCTAssertEqual(window.windowMinutes, 10_080)
        XCTAssertEqual(window.resetsAt, Date(timeIntervalSince1970: 1_787_301_745))
        XCTAssertEqual(sample.derivedAccountMode, .subscription)
    }

    /// Out-of-range figures fail closed: a window nobody can trust is no
    /// window at all.
    func testInvalidWindowValuesAreDropped() throws {
        addRollout(lines: [
            metaLine(),
            turnContextLine(model: "gpt-5.6-sol"),
            tokenCountLine(
                input: 100, output: 50, planType: "plus",
                windowUsedPercent: 150.0, windowMinutes: 10_080,
                windowResetsAt: 1_787_301_745),
        ])
        let overHundred = source().scanUsage(now: now, previous: .empty)
        XCTAssertEqual(overHundred.samples[storageKey]?.windows, [])

        addRollout(lines: [
            metaLine(),
            turnContextLine(model: "gpt-5.6-sol"),
            tokenCountLine(
                input: 100, output: 50, planType: "plus",
                windowUsedPercent: 10.0, windowMinutes: 0),
        ])
        let zeroWindow = source().scanUsage(now: now, previous: .empty)
        XCTAssertEqual(zeroWindow.samples[storageKey]?.windows, [])
    }

    /// A missing reset instant shows the percent alone; a later event without
    /// window data never blanks an earlier valid report.
    func testWindowWithoutResetAndPersistenceAcrossEvents() throws {
        addRollout(lines: [
            metaLine(),
            turnContextLine(model: "gpt-5.6-sol"),
            tokenCountLine(
                input: 100, output: 50, planType: "plus",
                windowUsedPercent: 41.0, windowMinutes: 300),
        ])
        let first = source().scanUsage(now: now, previous: .empty)
        let window = try XCTUnwrap(first.samples[storageKey]?.windows.first)
        let quotaObservedAt = first.samples[storageKey]?.quotaObservedAt
        XCTAssertEqual(window.usedPercent, 41.0)
        XCTAssertNil(window.resetsAt)

        appendLines([
            tokenCountLine(
                input: 200, output: 80,
                timestamp: "1970-01-08T13:00:02.000Z")
        ])
        let second = source().scanUsage(now: now, previous: UsageLedger(entries: first.accumulators))
        XCTAssertEqual(
            second.samples[storageKey]?.windows.first?.usedPercent, 41.0,
            "the last valid report wins; absence is not a reset")
        XCTAssertEqual(
            second.samples[storageKey]?.quotaObservedAt, quotaObservedAt,
            "token activity must not refresh an older quota snapshot")
        XCTAssertNotEqual(second.samples[storageKey]?.observedAt, quotaObservedAt)
    }

    func testPrimaryAndSecondaryWindowsAreBothRetainedAndSorted() throws {
        addRollout(lines: [
            metaLine(),
            turnContextLine(model: "gpt-5.6-sol"),
            tokenCountLine(
                input: 100, output: 50, planType: "plus",
                windowUsedPercent: 10, windowMinutes: 10_080,
                windowResetsAt: 1_787_301_745,
                secondaryUsedPercent: 25, secondaryMinutes: 300,
                secondaryResetsAt: 1_787_001_745),
        ])

        let sample = try XCTUnwrap(
            source().scanUsage(
                now: now, previous: .empty
            ).samples[storageKey])

        XCTAssertEqual(sample.windows.map(\.windowMinutes), [300, 10_080])
        XCTAssertEqual(sample.windows.map(\.usedPercent), [25, 10])
    }

    /// Lead 13 (P2.10): a Codex `token_count` line without a parseable
    /// timestamp or with a future timestamp beyond tolerance must never stamp
    /// `lastQuotaAt` with `now` or overwrite an earlier stamped window.
    func testUnstampedOrFutureTokenCountNeverStampsQuotaWindowsWithNow() throws {
        let stampedAt = try XCTUnwrap(
            ISO8601DateFormatter().date(from: "1970-02-04T17:00:00Z"))
        var unstamped = tokenCountLine(
            input: 200, output: 80,
            windowUsedPercent: 99, windowMinutes: 300, windowResetsAt: 3_010_000)
        unstamped.removeValue(forKey: "timestamp")

        let futureStamped = tokenCountLine(
            input: 300, output: 90,
            windowUsedPercent: 88, windowMinutes: 300, windowResetsAt: 3_010_000,
            timestamp: "1970-02-04T19:00:00.000Z")

        addRollout(lines: [
            metaLine(),
            turnContextLine(model: "gpt-5.6-sol"),
            tokenCountLine(
                input: 100, output: 50,
                windowUsedPercent: 25, windowMinutes: 300, windowResetsAt: 3_010_000,
                timestamp: "1970-02-04T17:00:00.000Z"),
            unstamped,
            futureStamped,
        ])

        let sample = try XCTUnwrap(
            source().scanUsage(now: now, previous: .empty).samples[storageKey])
        XCTAssertEqual(sample.windows.first?.usedPercent, 25)
        XCTAssertEqual(sample.quotaObservedAt, stampedAt)
    }
}
