import XCTest
import DomainCore
@testable import SessionSourceKit

/// The usage channel reads only appended bytes of Claude transcripts and
/// turns them into numeric per-model totals. These tests pin the honesty
/// rules: no backfill, no half-parsed lines, no synthetic models, no leak.
final class ClaudeUsageTests: XCTestCase {

    let home = URL(fileURLWithPath: "/fake/home")
    let now = Date(timeIntervalSince1970: 3_000_100)
    let sessionID = "6a6b50ea-24fa-400f-af89-499dc7bbf3ec"
    let storageKey = "claude-code#6a6b50ea-24fa-400f-af89-499dc7bbf3ec"
    let cwd = "/Users/tester/Projects/Example"
    let startTimeMicros: Int64 = 3_000_000_000_000

    var fs: FakeFileSystem!

    override func setUp() {
        fs = FakeFileSystem()
        fs.addDirectory(home.appendingPathComponent(".claude/sessions"))
        fs.addDirectory(home.appendingPathComponent(".claude/projects"))
    }

    private var rosterURL: URL { home.appendingPathComponent(".claude/sessions/7043.json") }
    private var transcriptURL: URL {
        home.appendingPathComponent(".claude/projects")
            .appendingPathComponent(ClaudeCodeLocalSource.slug(for: cwd))
            .appendingPathComponent("\(sessionID).jsonl")
    }

    private func addRoster() {
        fs.addFile(
            rosterURL,
            json: [
                "pid": 7043, "sessionId": sessionID, "cwd": cwd,
                "startedAt": 3_000_000_000.0,
            ])
    }

    private func assistantLine(
        model: String = "claude-sonnet-5",
        input: Int = 0, output: Int = 0, cacheRead: Int = 0, cacheWrite: Int = 0,
        sidechain: Bool = false,
        promptText: String = "SENSITIVE-PROMPT"
    ) -> [String: Any] {
        [
            "type": "assistant", "timestamp": "2026-07-26T13:52:34.661Z",
            "isSidechain": sidechain,
            "message": [
                "role": "assistant", "model": model,
                "content": [["type": "text", "text": promptText]],
                "usage": [
                    "input_tokens": input, "output_tokens": output,
                    "cache_read_input_tokens": cacheRead,
                    "cache_creation_input_tokens": cacheWrite,
                ],
            ],
        ]
    }

    private func addTranscript(lines: [[String: Any]]) {
        fs.addJSONL(transcriptURL, lines: lines)
    }

    /// Replaces the transcript with the concatenation of raw JSONL lines so a
    /// test can append mid-session, including lines without a trailing newline.
    private func appendRaw(_ rawLines: [String]) {
        let existing = fs.contents(of: transcriptURL) ?? Data()
        var data = existing
        for line in rawLines {
            data.append(Data(line.utf8))
            data.append(0x0A)
        }
        fs.addFile(transcriptURL, data)
    }

    private func serialize(_ line: [String: Any]) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: line), as: UTF8.self)
    }

    private func source() -> ClaudeCodeLocalSource {
        ClaudeCodeLocalSource(
            home: home, fileSystem: fs.system,
            processStartTime: FakeProcessStartTime(startTimes: [7043: startTimeMicros]))
    }

    // MARK: Status-line quota

    private var quotaURL: URL { ClaudeQuotaFile.url(home: home) }

    private func addQuota(observedAt: TimeInterval, windows: [ClaudeQuotaSnapshot.Window]) {
        let snapshot = ClaudeQuotaSnapshot(observedAt: observedAt, windows: windows)
        fs.addFile(quotaURL, try! ClaudeQuotaFile.encode(snapshot))
    }

    /// The bridge file belongs to the account: every live session carries
    /// the same windows, stamped with the snapshot's own time, and the
    /// presence of windows is the subscription evidence `auto` needs.
    func testQuotaFileAttachesWindowsToEveryLiveSessionEvenWithoutTokens() throws {
        addRoster()
        addTranscript(lines: [])
        addQuota(
            observedAt: now.timeIntervalSince1970 - 30,
            windows: [
                .init(minutes: 300, usedPercent: 23.5, resetsAt: Int(now.timeIntervalSince1970) + 3_600),
                .init(minutes: 10_080, usedPercent: 41, resetsAt: Int(now.timeIntervalSince1970) + 400_000),
            ])

        let sample = try XCTUnwrap(source().scanUsage(now: now, previous: .empty).samples[storageKey])

        XCTAssertEqual(sample.windows.map(\.windowMinutes), [300, 10_080])
        XCTAssertEqual(sample.windows.first?.remainingPercent, 76.5)
        XCTAssertEqual(sample.derivedAccountMode, .subscription)
        XCTAssertEqual(sample.quotaObservedAt, now.addingTimeInterval(-30))
        XCTAssertEqual(sample.observedAt, now.addingTimeInterval(-30))
        XCTAssertEqual(sample.totalsByModel, [:], "no backfill: tokens still start at the current end")
    }

    func testMalformedQuotaFileYieldsNoWindows() {
        addRoster()
        addTranscript(lines: [])
        fs.addFile(quotaURL, Data("{\"version\":1,\"observedAt\":1,\"windows\":[{\"minutes\":300,\"usedPercent\":\"x\"}]}".utf8))

        let result = source().scanUsage(now: now, previous: .empty)

        XCTAssertNil(result.samples[storageKey], "a broken quota file must not conjure a sample")
    }

    // MARK: Honesty rules

    /// The transcript already contained usage before AISM looked at it. That
    /// history is not ours to claim: the first round takes no backfill.
    func testFirstObservationStartsAtTheCurrentEndWithoutBackfill() {
        addRoster()
        addTranscript(lines: [assistantLine(input: 1_000, output: 500)])

        let result = source().scanUsage(now: now, previous: .empty)

        XCTAssertNil(result.samples[storageKey])
        let accumulator = result.accumulators[storageKey]
        XCTAssertNotNil(accumulator)
        XCTAssertEqual(accumulator?.totalsByModel, [:])
        XCTAssertGreaterThan(accumulator?.byteOffset ?? 0, 0)
    }

    func testAppendedUsageLinesAreCountedFromTheSecondRoundOn() throws {
        addRoster()
        addTranscript(lines: [])

        let first = source().scanUsage(now: now, previous: .empty)
        appendRaw([serialize(assistantLine(input: 1_000, output: 500, cacheRead: 200))])
        let second = source().scanUsage(now: now, previous: UsageLedger(entries: first.accumulators))

        let sample = try XCTUnwrap(second.samples[storageKey])
        XCTAssertEqual(sample.scope, .sinceObservationStart)
        XCTAssertEqual(
            sample.totalsByModel["claude-sonnet-5"],
            UsageTokenTotals(inputTokens: 1_000, outputTokens: 500, cacheReadTokens: 200))
    }

    /// A counter beyond the plausibility cap is corrupt input: that record is
    /// ignored, the plausible ones around it still count, and nothing traps.
    func testImplausibleCountersAreIgnoredAndNeverOverflow() throws {
        addRoster()
        addTranscript(lines: [])
        let first = source().scanUsage(now: now, previous: .empty)
        appendRaw([
            serialize(assistantLine(input: 1_000, output: 100)),
            serialize(assistantLine(input: Int.max / 2 + 1, output: 1)),
            serialize(assistantLine(input: Int.max / 2 + 1, output: 1)),
            serialize(assistantLine(input: 500, output: Int.max)),
        ])
        let second = source().scanUsage(now: now, previous: UsageLedger(entries: first.accumulators))
        let totals = try XCTUnwrap(second.samples[storageKey]?.totalsByModel["claude-sonnet-5"])
        XCTAssertEqual(totals.inputTokens, 1_000)
        XCTAssertEqual(totals.outputTokens, 100)
    }

    func testTotalsAccumulateAcrossRounds() throws {
        addRoster()
        addTranscript(lines: [])

        let first = source().scanUsage(now: now, previous: .empty)
        appendRaw([serialize(assistantLine(input: 1_000, output: 100))])
        let second = source().scanUsage(now: now, previous: UsageLedger(entries: first.accumulators))
        appendRaw([serialize(assistantLine(input: 500, output: 50, cacheWrite: 25))])
        let third = source().scanUsage(now: now, previous: UsageLedger(entries: second.accumulators))

        let totals = try XCTUnwrap(third.samples[storageKey]?.totalsByModel["claude-sonnet-5"])
        XCTAssertEqual(totals.inputTokens, 1_500)
        XCTAssertEqual(totals.outputTokens, 150)
        XCTAssertEqual(totals.cacheWriteTokens, 25)
    }

    /// Subagent rows live in the same transcript and are billed to the same
    /// session, so their usage is counted — attributed to their own model.
    func testSidechainUsageIsCountedUnderItsOwnModel() throws {
        addRoster()
        addTranscript(lines: [])

        let first = source().scanUsage(now: now, previous: .empty)
        appendRaw([
            serialize(assistantLine(input: 1_000, output: 100)),
            serialize(
                assistantLine(
                    model: "claude-haiku-4-5-20251001",
                    input: 300, output: 30, sidechain: true)),
        ])
        let second = source().scanUsage(now: now, previous: UsageLedger(entries: first.accumulators))

        let sample = try XCTUnwrap(second.samples[storageKey])
        XCTAssertEqual(sample.totalsByModel.count, 2)
        XCTAssertEqual(sample.totalsByModel["claude-haiku-4-5-20251001"]?.inputTokens, 300)
    }

    /// A line the provider has not finished writing must not be parsed half:
    /// the offset stays ahead of it and the next round reads it whole.
    func testPartialTrailingLineIsLeftForTheNextRound() throws {
        addRoster()
        addTranscript(lines: [])

        let first = source().scanUsage(now: now, previous: .empty)
        let line = serialize(assistantLine(input: 777, output: 77))
        // Append without the trailing newline: the provider is mid-write.
        let existing = fs.contents(of: transcriptURL) ?? Data()
        fs.addFile(transcriptURL, existing + Data(line.utf8))
        let second = source().scanUsage(now: now, previous: UsageLedger(entries: first.accumulators))
        XCTAssertNil(second.samples[storageKey], "a partial line must not be counted yet")

        // The provider finishes the line.
        fs.addFile(transcriptURL, existing + Data(line.utf8) + Data([0x0A]))
        let third = source().scanUsage(now: now, previous: UsageLedger(entries: second.accumulators))
        XCTAssertEqual(third.samples[storageKey]?.totalsByModel["claude-sonnet-5"]?.inputTokens, 777)
        XCTAssertEqual(third.samples[storageKey]?.totalsByModel["claude-sonnet-5"]?.outputTokens, 77)
    }

    /// `<synthetic>` rows are bookkeeping without a price; carrying them
    /// would poison every cost with "unknown", so they are dropped.
    func testSyntheticModelRowsAreDropped() {
        addRoster()
        addTranscript(lines: [])

        let first = source().scanUsage(now: now, previous: .empty)
        appendRaw([serialize(assistantLine(model: "<synthetic>", input: 100, output: 100))])
        let second = source().scanUsage(now: now, previous: UsageLedger(entries: first.accumulators))

        XCTAssertNil(second.samples[storageKey])
        XCTAssertEqual(second.accumulators[storageKey]?.totalsByModel, [:])
    }

    func testRotationResetsTheOffsetInsteadOfReadingNothingForever() throws {
        addRoster()
        addTranscript(lines: [])

        let first = source().scanUsage(now: now, previous: .empty)
        appendRaw([serialize(assistantLine(input: 100, output: 10))])
        let second = source().scanUsage(now: now, previous: UsageLedger(entries: first.accumulators))
        XCTAssertNotNil(second.samples[storageKey])

        // The file is replaced by a shorter one (rotation): the offset must
        // move to the new end, and later appends count again.
        addTranscript(lines: [])
        let third = source().scanUsage(now: now, previous: UsageLedger(entries: second.accumulators))
        XCTAssertEqual(third.accumulators[storageKey]?.totalsByModel, [:])
        appendRaw([serialize(assistantLine(input: 5, output: 5))])
        let fourth = source().scanUsage(now: now, previous: UsageLedger(entries: third.accumulators))
        XCTAssertEqual(fourth.samples[storageKey]?.totalsByModel["claude-sonnet-5"]?.inputTokens, 5)
    }

    /// A roster entry whose process is gone yields no usage: the same proof
    /// that gates the session roster gates the usage channel.
    func testDeadProcessYieldsNoUsage() {
        addRoster()
        addTranscript(lines: [assistantLine(input: 1_000, output: 500)])

        let dead = ClaudeCodeLocalSource(
            home: home, fileSystem: fs.system,
            processStartTime: FakeProcessStartTime(startTimes: [:]))
        let result = dead.scanUsage(now: now, previous: .empty)

        XCTAssertTrue(result.samples.isEmpty)
        XCTAssertTrue(result.accumulators.isEmpty)
    }

    /// Whatever the parser touches internally: not one token of prompt text
    /// may surface in the usage channel.
    func testUsageScanLeaksNothingFromTheTranscript() {
        addRoster()
        addTranscript(lines: [])

        let first = source().scanUsage(now: now, previous: .empty)
        appendRaw([
            serialize(assistantLine(input: 10, output: 10, promptText: "LEAK-ONE")),
            serialize([
                "type": "user",
                "message": [
                    "role": "user",
                    "content": [["type": "text", "text": "LEAK-TWO"]],
                ],
            ]),
        ])
        let second = source().scanUsage(now: now, previous: UsageLedger(entries: first.accumulators))

        for needle in ["LEAK-ONE", "LEAK-TWO"] {
            XCTAssertFalse(String(describing: second.samples).contains(needle), needle)
            XCTAssertFalse(String(describing: second.accumulators).contains(needle), needle)
        }
        XCTAssertNotNil(second.samples[storageKey], "usage itself must still be counted")
    }

    // MARK: Driver channel

    func testDriverPublishesUsageSamplesOnItsOwnChannel() async throws {
        addRoster()
        addTranscript(lines: [])

        let box = SampleBox()
        let driver = LocalSourceDriver(
            sources: [source()],
            snapshot: { LocalSourceDriver.Snapshot(known: [], ended: []) },
            apply: { _ in },
            publishUsage: { samples in box.put(samples) })

        await driver.poll()
        appendRaw([serialize(assistantLine(input: 1_000, output: 500))])
        await driver.poll()

        let published = box.latest()
        let sample = try XCTUnwrap(published?[storageKey])
        XCTAssertEqual(
            sample.totalsByModel["claude-sonnet-5"],
            UsageTokenTotals(inputTokens: 1_000, outputTokens: 500))
    }

    func testUnreadableRosterKeepsPreviousTotalsInsteadOfResetting() async throws {
        addRoster()
        addTranscript(lines: [])

        let box = SampleBox()
        let driver = LocalSourceDriver(
            sources: [source()],
            snapshot: { LocalSourceDriver.Snapshot(known: [], ended: []) },
            apply: { _ in },
            publishUsage: { samples in box.put(samples) })

        await driver.poll()
        appendRaw([serialize(assistantLine(input: 1_000, output: 500))])
        await driver.poll()
        XCTAssertEqual(box.latest()?[storageKey]?.totalsByModel["claude-sonnet-5"]?.inputTokens, 1_000)

        fs.markDirectoryUnreadable(home.appendingPathComponent(".claude/sessions"))
        await driver.poll()
        XCTAssertEqual(
            box.latest()?[storageKey]?.totalsByModel["claude-sonnet-5"]?.inputTokens, 1_000,
            "a blip must not wipe the ledger")

        fs.addDirectory(home.appendingPathComponent(".claude/sessions"))
        appendRaw([serialize(assistantLine(input: 200, output: 20))])
        await driver.poll()
        XCTAssertEqual(
            box.latest()?[storageKey]?.totalsByModel["claude-sonnet-5"]?.inputTokens, 1_200,
            "after recovery, new usage must add, not replace from the file end")
    }

    func testUnreadableRosterScanReportsSourceUnreadable() {
        addRoster()
        fs.markDirectoryUnreadable(home.appendingPathComponent(".claude/sessions"))
        let result = source().scanUsage(now: now, previous: .empty)
        XCTAssertFalse(result.sourceReadable)
        XCTAssertTrue(result.samples.isEmpty)
        XCTAssertTrue(result.accumulators.isEmpty)
    }

    func testOversizeLineIsSkippedSoLaterUsageIsRead() throws {
        addRoster()
        addTranscript(lines: [])
        let first = source().scanUsage(now: now, previous: .empty)

        var data = fs.contents(of: transcriptURL) ?? Data()
        data.append(Data(repeating: 0x41, count: ClaudeCodeLocalSource.usageReadMaxBytesPerRound))
        data.append(0x0A)
        data.append(Data(serialize(assistantLine(input: 7, output: 3)).utf8))
        data.append(0x0A)
        fs.addFile(transcriptURL, data)

        var ledger = UsageLedger(entries: first.accumulators)
        var result = UsageScanResult()
        for _ in 0..<4 {
            result = source().scanUsage(now: now, previous: ledger)
            ledger = UsageLedger(entries: result.accumulators)
            if result.samples[storageKey] != nil { break }
        }
        XCTAssertEqual(result.samples[storageKey]?.totalsByModel["claude-sonnet-5"]?.inputTokens, 7)
        XCTAssertEqual(result.samples[storageKey]?.totalsByModel["claude-sonnet-5"]?.outputTokens, 3)
    }

    func testNinthModelMarksTotalsIncomplete() throws {
        addRoster()
        addTranscript(lines: [])
        let first = source().scanUsage(now: now, previous: .empty)
        var lines: [String] = []
        for i in 1...9 {
            lines.append(
                serialize(
                    assistantLine(
                        model: "claude-sonnet-5-extra-\(i)", input: 10 * i, output: 1)))
        }
        appendRaw(lines)
        let second = source().scanUsage(now: now, previous: UsageLedger(entries: first.accumulators))
        let sample = try XCTUnwrap(second.samples[storageKey])
        XCTAssertTrue(sample.totalsIncomplete)
        XCTAssertEqual(sample.totalsByModel.count, UsageLedger.maxModelsPerSession)
    }

    private final class SampleBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value: [String: SessionUsageSample]?
        func put(_ samples: [String: SessionUsageSample]) {
            lock.lock(); value = samples; lock.unlock()
        }
        func latest() -> [String: SessionUsageSample]? {
            lock.lock(); defer { lock.unlock() }
            return value
        }
    }
}
