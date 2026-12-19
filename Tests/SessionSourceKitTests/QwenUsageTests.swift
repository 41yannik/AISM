import XCTest
import DomainCore
@testable import SessionSourceKit

/// Qwen Code writes `usageMetadata` per assistant turn. The usage channel
/// sums the appended turns per model, never the history before the first
/// observation, and never touches the message parts (ADR-020, amendment
/// 2026-10-08).
final class QwenUsageTests: XCTestCase {

    let home = URL(fileURLWithPath: "/fake/home")
    let now = Date(timeIntervalSince1970: 3_000_000)
    let storageKey = "qwen-code#session_abc"
    var fs: FakeFileSystem!

    override func setUp() {
        fs = FakeFileSystem()
        fs.addDirectory(home.appendingPathComponent(".qwen/projects"))
        fs.addDirectory(home.appendingPathComponent(".qwen/projects/wd_x/chats"))
    }

    private var transcriptURL: URL {
        home.appendingPathComponent(".qwen/projects/wd_x/chats/session_abc.jsonl")
    }

    private func source() -> QwenCodeLocalSource {
        QwenCodeLocalSource(
            home: home, fileSystem: fs.system,
            processStartTime: FakeProcessStartTime(startTimes: [:]),
            processLocator: FakeRosterProcessLocator(startTimes: [:]))
    }

    private func assistantLine(
        model: Any = "deepseek-v4-pro",
        prompt: Any = 0, candidates: Any = 0, thoughts: Any = 0, cached: Any? = nil,
        answer: String = "SENSITIVE-ANSWER"
    ) -> String {
        var usage: [String: Any] = [
            "promptTokenCount": prompt, "candidatesTokenCount": candidates,
            "thoughtsTokenCount": thoughts, "totalTokenCount": 1,
        ]
        if let cached { usage["cachedContentTokenCount"] = cached }
        let line: [String: Any] = [
            "type": "assistant", "timestamp": "2026-10-08T10:01:00.000Z", "cwd": "/p",
            "model": model, "usageMetadata": usage,
            "message": ["role": "model", "parts": [["text": answer]]],
        ]
        return String(decoding: try! JSONSerialization.data(withJSONObject: line), as: UTF8.self)
    }

    private func write(_ raw: String, modifiedAt: Date? = nil) {
        fs.addFile(transcriptURL, Data(raw.utf8), modifiedAt: modifiedAt ?? now.addingTimeInterval(-10))
    }

    private func append(_ lines: [String], trailingNewline: Bool = true) {
        var data = fs.contents(of: transcriptURL) ?? Data()
        data.append(Data(lines.joined(separator: "\n").utf8))
        if trailingNewline { data.append(0x0A) }
        fs.addFile(transcriptURL, data, modifiedAt: now.addingTimeInterval(-5))
    }

    private func firstRound() -> UsageScanResult {
        source().scanUsage(now: now, previous: .empty)
    }

    private func nextRound(after previous: UsageScanResult) -> UsageScanResult {
        source().scanUsage(now: now, previous: UsageLedger(entries: previous.accumulators))
    }

    // MARK: Honesty rules

    func testHistoryBeforeTheFirstObservationIsNotBackfilled() {
        write(assistantLine(prompt: 5_000, candidates: 500) + "\n")

        let first = firstRound()

        XCTAssertNil(first.samples[storageKey])
        XCTAssertEqual(first.accumulators[storageKey]?.totalsByModel, [:])
        XCTAssertEqual(first.accumulators[storageKey]?.scope, .sinceObservationStart)
        XCTAssertGreaterThan(first.accumulators[storageKey]?.byteOffset ?? 0, 0)
    }

    func testAppendedTurnsAreSummedPerModelWithTheCacheSplitOff() throws {
        write("")
        let first = firstRound()
        append([
            assistantLine(prompt: 1_000, candidates: 100, thoughts: 40, cached: 600),
            assistantLine(prompt: 2_000, candidates: 200, cached: 0),
            assistantLine(model: "qwen3.8-max", prompt: 300, candidates: 30),
        ])

        let sample = try XCTUnwrap(nextRound(after: first).samples[storageKey])

        XCTAssertEqual(sample.scope, .sinceObservationStart)
        XCTAssertEqual(
            sample.totalsByModel["deepseek-v4-pro"],
            UsageTokenTotals(
                inputTokens: 400 + 2_000, outputTokens: 300, cacheReadTokens: 600))
        XCTAssertEqual(
            sample.totalsByModel["qwen3.8-max"],
            UsageTokenTotals(inputTokens: 300, outputTokens: 30))
    }

    func testTotalsAccumulateAcrossRounds() throws {
        write("")
        let first = firstRound()
        append([assistantLine(prompt: 100, candidates: 10)])
        let second = nextRound(after: first)
        append([assistantLine(prompt: 50, candidates: 5, cached: 20)])
        let third = nextRound(after: second)

        XCTAssertEqual(
            third.samples[storageKey]?.totalsByModel["deepseek-v4-pro"],
            UsageTokenTotals(inputTokens: 130, outputTokens: 15, cacheReadTokens: 20))
    }

    /// A cache count above the prompt count is corrupt; input never goes
    /// negative.
    func testInputNeverGoesNegative() throws {
        write("")
        let first = firstRound()
        append([assistantLine(prompt: 100, candidates: 10, cached: 150)])

        let totals = try XCTUnwrap(
            nextRound(after: first).samples[storageKey]?
                .totalsByModel["deepseek-v4-pro"])
        XCTAssertEqual(totals.inputTokens, 0)
        XCTAssertEqual(totals.cacheReadTokens, 150)
        XCTAssertEqual(totals.outputTokens, 10)
    }

    func testPartialTrailingLineWaitsForTheNextRound() throws {
        write("")
        let first = firstRound()
        append([assistantLine(prompt: 777, candidates: 77)], trailingNewline: false)
        let second = nextRound(after: first)
        XCTAssertNil(second.samples[storageKey], "a half-written line is not counted")

        append([""])
        let third = nextRound(after: second)
        XCTAssertEqual(
            third.samples[storageKey]?.totalsByModel["deepseek-v4-pro"],
            UsageTokenTotals(inputTokens: 777, outputTokens: 77))
    }

    /// Non-numeric counters, a missing model, other record types and broken
    /// JSON yield nothing; the valid turn beside them still counts.
    func testGarbageYieldsNothing() throws {
        write("")
        let first = firstRound()
        append([
            "{not json",
            assistantLine(prompt: "many", candidates: 10),
            assistantLine(prompt: 10, candidates: ["x": 1]),
            assistantLine(model: 42, prompt: 10, candidates: 10),
            assistantLine(model: "", prompt: 10, candidates: 10),
            assistantLine(prompt: Int.max, candidates: 10),
            #"{"type":"user","model":"deepseek-v4-pro","usageMetadata":{"promptTokenCount":9}}"#,
            #"{"type":"assistant","model":"deepseek-v4-pro"}"#,
            assistantLine(prompt: 0, candidates: 0),
            assistantLine(prompt: 11, candidates: 1),
        ])

        let sample = try XCTUnwrap(nextRound(after: first).samples[storageKey])
        XCTAssertEqual(
            sample.totalsByModel,
            ["deepseek-v4-pro": UsageTokenTotals(inputTokens: 11, outputTokens: 1)])
    }

    func testOverlongModelIdentifierIsNotCarried() throws {
        write("")
        let first = firstRound()
        append([assistantLine(model: String(repeating: "m", count: 300), prompt: 10, candidates: 1)])

        let sample = try XCTUnwrap(nextRound(after: first).samples[storageKey])
        XCTAssertEqual(Array(sample.totalsByModel.keys), [QwenCodeLocalSource.unknownUsageModel])
    }

    func testRotationRestartsAtTheNewEnd() throws {
        write("")
        let first = firstRound()
        append([assistantLine(prompt: 100, candidates: 10)])
        let second = nextRound(after: first)
        XCTAssertNotNil(second.samples[storageKey])

        write("")
        let third = nextRound(after: second)
        XCTAssertEqual(third.accumulators[storageKey]?.totalsByModel, [:])
    }

    /// A transcript past the liveness window without a live owner is no live
    /// session: it reports no usage.
    func testStaleTranscriptReportsNoUsage() {
        write(
            assistantLine(prompt: 1, candidates: 1) + "\n",
            modifiedAt: now.addingTimeInterval(-7 * 24 * 60 * 60))

        let result = firstRound()

        XCTAssertTrue(result.samples.isEmpty)
        XCTAssertTrue(result.accumulators.isEmpty)
    }

    func testUnreadableRootReportsSourceUnreadable() {
        fs.markDirectoryUnreadable(home.appendingPathComponent(".qwen/projects"))
        XCTAssertFalse(firstRound().sourceReadable)
    }

    /// The answer text sits in the same record as the counters. Not one byte
    /// of it may reach the usage channel.
    func testUsageScanLeaksNothingFromTheTranscript() {
        write("")
        let first = firstRound()
        append([
            assistantLine(prompt: 10, candidates: 1, answer: "LEAK-ANSWER"),
            #"{"type":"user","message":{"parts":[{"text":"LEAK-PROMPT"}]}}"#,
        ])

        let second = nextRound(after: first)

        XCTAssertNotNil(second.samples[storageKey])
        for needle in ["LEAK-ANSWER", "LEAK-PROMPT"] {
            XCTAssertFalse(String(describing: second.samples).contains(needle), needle)
            XCTAssertFalse(String(describing: second.accumulators).contains(needle), needle)
        }
    }
}

extension QwenUsageTests {
    private final class CountingLocator: RosterSessionProcessLocating, @unchecked Sendable {
        private let lock = NSLock()
        private var calls = 0
        private var startTimes: [Int32: Int64] = [41: 900]
        var count: Int { lock.withLock { calls } }

        func forgetProcesses() { lock.withLock { startTimes = [:] } }

        func locate(candidates: [RosterProcessCandidate], now: Date) -> [String: ProcessIdentity] {
            lock.withLock {
                calls += 1
                return FakeRosterProcessLocator(startTimes: startTimes).locate(candidates: candidates, now: now)
            }
        }
    }

    func testSharedPollHolderAndUsageParity() throws {
        let locator = CountingLocator()
        let source = QwenCodeLocalSource(home: home, fileSystem: fs.system, processLocator: locator)
        let stale = now.addingTimeInterval(-3600)
        write("", modifiedAt: stale)
        fs.addFile(QwenCodeLocalSource.runtimeURL(for: transcriptURL), json: ["pid": 41])
        let prior = source.scanUsage(now: now, previous: .empty)
        let ledger = UsageLedger(entries: prior.accumulators)
        write(assistantLine(prompt: 100, candidates: 10) + "\n", modifiedAt: stale)
        let facts = [storageKey: try XCTUnwrap(fs.system.attributes(transcriptURL))]
        let before = locator.count
        let status = source.scan(now: now, previous: facts)
        let usage = source.scanUsage(now: now, previous: ledger)
        XCTAssertEqual(locator.count - before, 2)
        let shared = source.scanForPoll(now: now, previous: facts)
        let sharedUsage = shared.usage(ledger)
        XCTAssertEqual(locator.count - before, 3)
        XCTAssertEqual(shared.status, status)
        XCTAssertEqual(shared.status.sessions.first?.basis, .unchanged)
        XCTAssertEqual(shared.status.sessions.first?.pid, 41)
        XCTAssertEqual(sharedUsage.samples, usage.samples)
        XCTAssertEqual(sharedUsage.accumulators, usage.accumulators)
        XCTAssertEqual(sharedUsage.samples[storageKey]?.totalsByModel["deepseek-v4-pro"]?.inputTokens, 100)
        locator.forgetProcesses()
        let next = source.scanForPoll(now: now.addingTimeInterval(1), previous: facts)
        XCTAssertTrue(next.status.sessions.isEmpty)
        XCTAssertTrue(next.usage(ledger).accumulators.isEmpty)
        XCTAssertEqual(locator.count - before, 4)
    }
}
