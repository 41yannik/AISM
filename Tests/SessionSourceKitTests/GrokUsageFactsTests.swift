import XCTest
import DomainCore
@testable import SessionSourceKit

/// ADR-021 addendum: what Grok writes locally. Fixtures follow the measured
/// envelope: top-level `timestamp` in Unix SECONDS, `method`, and
/// `params {sessionId, update, _meta {agentTimestampMs}}`, with the usage and
/// the retry fields directly in `params.update`.
final class GrokUsageFactsTests: XCTestCase {

    let home = URL(fileURLWithPath: "/fake/home")
    let now = Date(timeIntervalSince1970: 1_787_384_000)
    let sessionID = "019fc87b-c11c-71a0-83ef-b235aa587894"
    let pid: Int32 = 26166
    let cwd = "/Users/redacted/project"
    let secret = "SECRET-REASON-DO-NOT-DECODE"

    var fs: FakeFileSystem!

    override func setUp() {
        fs = FakeFileSystem()
        fs.addDirectory(home.appendingPathComponent(".grok"))
        fs.addDirectory(home.appendingPathComponent(".grok/sessions"))
        fs.addFile(
            home.appendingPathComponent(".grok/active_sessions.json"),
            json: [
                [
                    "session_id": sessionID, "pid": pid, "cwd": cwd,
                    "opened_at": "2026-08-03T10:00:00.000Z",
                ]
            ])
        fs.addJSONL(eventsURL, lines: [["type": "turn_ended", "ts": "2026-08-03T10:01:00.000Z"]])
    }

    private var eventsURL: URL {
        GrokLocalSource.eventsURL(home: home, cwd: cwd, sessionID: sessionID)
    }

    private var updatesURL: URL {
        eventsURL.deletingLastPathComponent().appendingPathComponent("updates.jsonl")
    }

    private var key: String { "grok#\(sessionID)" }

    // MARK: Fixture lines

    private func envelope(
        _ update: [String: Any], seconds: Int = 1_787_383_935,
        millis: Int? = 1_787_383_935_794
    ) -> [String: Any] {
        var params: [String: Any] = ["sessionId": sessionID, "update": update]
        if let millis { params["_meta"] = ["agentTimestampMs": millis] }
        return ["timestamp": seconds, "method": "_x.ai/session/update", "params": params]
    }

    private func usage(
        input: Int = 1_000, output: Int = 200, cacheRead: Int = 50,
        cacheWrite: Int = 5, ticks: Any? = 4_200_000_000,
        models: [String: [String: Any]]? = nil
    ) -> [String: Any] {
        var usage: [String: Any] = [
            "inputTokens": input, "outputTokens": output,
            "totalTokens": input &+ output, "cachedReadTokens": cacheRead,
            "cacheCreationTokens": cacheWrite, "reasoningTokens": 7, "modelCalls": 3,
            "apiDurationMs": 1234, "numTurns": 2,
        ]
        if let ticks { usage["costUsdTicks"] = ticks }
        usage["modelUsage"] =
            models ?? [
                "grok-test-model": [
                    "inputTokens": input, "outputTokens": output,
                    "cachedReadTokens": cacheRead, "cacheCreationTokens": cacheWrite,
                ]
            ]
        return usage
    }

    private func turn(
        _ usage: [String: Any], seconds: Int = 1_787_383_935,
        millis: Int? = 1_787_383_935_794
    ) -> [String: Any] {
        envelope(
            ["sessionUpdate": "turn_completed", "usage": usage],
            seconds: seconds, millis: millis)
    }

    private func retrying() -> [String: Any] {
        envelope([
            "sessionUpdate": "retry_state", "type": "retrying", "attempt": 1,
            "max_retries": 3, "reason": secret,
        ])
    }

    private func failed(
        _ type: String = "failed", rateLimited: Bool? = true,
        seconds: Int = 1_787_383_950, millis: Int? = 1_787_383_950_250
    )
        -> [String: Any]
    {
        var update: [String: Any] = [
            "sessionUpdate": "retry_state", "type": type,
            "attempts": 3, "reason": secret,
        ]
        if let rateLimited { update["is_rate_limited"] = rateLimited }
        return envelope(update, seconds: seconds, millis: millis)
    }

    private func chunk() -> [String: Any] {
        envelope(["sessionUpdate": "agent_message_chunk", "text": String(repeating: "x", count: 900)])
    }

    private func write(_ lines: [[String: Any]]) {
        fs.addJSONL(updatesURL, lines: lines)
    }

    private func source(live: Bool = true, readCap: Int? = nil) -> GrokLocalSource {
        GrokLocalSource(
            home: home, fileSystem: fs.system,
            processStartTime: FakeProcessStartTime(startTimes: live ? [pid: 1_787_000_000_000_000] : [:]),
            processChildTable: EmptyChildTable(),
            backgroundReadBytesPerScan: readCap)
    }

    private func sample(_ lines: [[String: Any]], live: Bool = true) -> SessionUsageSample? {
        write(lines)
        return source(live: live).scanUsage(now: now, previous: .empty).samples[key]
    }

    // MARK: Totals and cost

    func testOnlyTheNewestTurnCountsAndTurnsAreNeverSummed() throws {
        let s = try XCTUnwrap(
            sample([
                turn(usage(input: 1_000, output: 100)),
                turn(usage(input: 2_500, output: 300), seconds: 1_787_383_960, millis: nil),
            ]))
        let total = s.totalsByModel.values.reduce(UsageTokenTotals(), +)
        XCTAssertEqual(total.inputTokens, 2_500)
        XCTAssertEqual(total.outputTokens, 300)
        XCTAssertEqual(s.scope, .providerSessionTotal)
    }

    /// A resumed session starts with the inherited history already in its
    /// totals: the first `turn_completed` after the resume is large, and it is
    /// still the session total, not a delta.
    func testResumedSessionShowsTheNewestSessionTotalNotADelta() throws {
        let s = try XCTUnwrap(
            sample([
                turn(usage(input: 90_000, output: 4_000, ticks: 31_000_000_000))
            ]))
        XCTAssertEqual(s.totalsByModel.values.reduce(UsageTokenTotals(), +).inputTokens, 90_000)
        XCTAssertEqual(try XCTUnwrap(s.providerReportedCostUSD), 3.1, accuracy: 1e-9)
    }

    func testCostTicksConvertAtOneUSDPerTenBillion() throws {
        XCTAssertEqual(
            try XCTUnwrap(sample([turn(usage(ticks: 10_000_000_000))]))
                .providerReportedCostUSD, 1.0)
        XCTAssertEqual(
            try XCTUnwrap(sample([turn(usage(ticks: 4_200_000_000))]))
                .providerReportedCostUSD ?? 0, 0.42, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(sample([turn(usage(ticks: 0))])).providerReportedCostUSD, 0)
    }

    func testNegativeNonNumericOrMissingCostMeansNoCostButKeepsTokens() throws {
        for ticks: Any? in [-1, "abc", true, nil] {
            let s = try XCTUnwrap(sample([turn(usage(ticks: ticks))]))
            XCTAssertNil(s.providerReportedCostUSD, "\(String(describing: ticks))")
            XCTAssertFalse(s.totalsByModel.isEmpty)
        }
    }

    func testNonFiniteCostNeverBecomesACost() {
        // 1e999 is not a finite number; whether the parser rejects the line or
        // yields infinity, no cost may appear.
        var data = Data()
        let raw =
            #"{"timestamp":1787383935,"method":"_x.ai/session/update","params":{"update":{"sessionUpdate":"turn_completed","usage":{"inputTokens":10,"outputTokens":2,"costUsdTicks":1e999}}}}"#
        data.append(Data(raw.utf8)); data.append(0x0A)
        fs.addFile(updatesURL, data)
        let s = source().scanUsage(now: now, previous: .empty).samples[key]
        XCTAssertNil(s?.providerReportedCostUSD)
    }

    func testUnknownModelKeysAreOpaqueAndMissingModelUsageFallsBackToOneBucket() throws {
        let named = try XCTUnwrap(
            sample([
                turn(
                    usage(models: [
                        "some-model-nobody-has-heard-of": ["inputTokens": 10, "outputTokens": 2]
                    ]))
            ]))
        XCTAssertEqual(Set(named.totalsByModel.keys), ["some-model-nobody-has-heard-of"])

        var bare = usage()
        bare.removeValue(forKey: "modelUsage")
        let fallback = try XCTUnwrap(sample([turn(bare)]))
        XCTAssertEqual(fallback.totalsByModel.count, 1)
        XCTAssertEqual(fallback.totalsByModel.values.first?.inputTokens, 1_000)
    }

    func testModelCapMarksTotalsIncompleteAndDropsTheCost() throws {
        var models: [String: [String: Any]] = [:]
        for index in 0..<(UsageLedger.maxModelsPerSession + 3) {
            models["m\(index)"] = ["inputTokens": 10, "outputTokens": 1]
        }
        let s = try XCTUnwrap(sample([turn(usage(ticks: 10_000_000_000, models: models))]))
        XCTAssertTrue(s.totalsIncomplete)
        XCTAssertEqual(s.totalsByModel.count, UsageLedger.maxModelsPerSession)
        XCTAssertNil(s.providerReportedCostUSD)
    }

    /// Counters above the plausibility cap are corrupt input: the snapshot is
    /// garbled (no evidence) and nothing downstream can overflow.
    func testImplausiblyLargeCountersGarbleTheSnapshot() {
        let half = Int.max / 2 + 1
        // Implausible PER-MODEL counters drop only the attribution; the
        // plausible session total stays the truth and nothing overflows.
        let bucket = sample([
            turn(
                usage(models: [
                    "a": ["inputTokens": half, "outputTokens": 1],
                    "b": ["inputTokens": half, "outputTokens": 1],
                ]))
        ])
        XCTAssertEqual(bucket.map { Set($0.totalsByModel.keys) }, ["unknown"])
        XCTAssertEqual(bucket?.totalsByModel["unknown"]?.inputTokens, 1_000)
        XCTAssertNil(sample([turn(usage(input: 1_000_000_000_000_001))]), "one counter above the cap")
        XCTAssertNil(
            sample([turn(usage(), seconds: 1_787_383_935), turn(usage(output: Int.max))]),
            "an older plausible turn must not stand in")
        XCTAssertNotNil(sample([turn(usage(input: 1_000_000_000_000_000))]), "the cap itself is allowed")
    }

    func testOverlongModelKeyAttributesToTheUnknownBucket() throws {
        let long = String(repeating: "m", count: 300)
        let s = try XCTUnwrap(
            sample([
                turn(
                    usage(models: [
                        long: ["inputTokens": 10, "outputTokens": 2],
                        "ok": ["inputTokens": 5, "outputTokens": 1],
                    ]))
            ]))
        XCTAssertEqual(Set(s.totalsByModel.keys), ["unknown", "ok"])
        XCTAssertFalse(String(reflecting: s).contains(long))
    }

    func testGarbledNewestTurnGivesNoSampleAndNeverTheOlderOne() {
        let garbled = turn(["inputTokens": "many", "outputTokens": 2])
        XCTAssertNil(sample([turn(usage()), garbled]))
        XCTAssertNil(sample([turn(usage()), envelope(["sessionUpdate": "turn_completed"])]))
        var negative = usage(); negative["inputTokens"] = -5
        XCTAssertNil(sample([turn(negative)]))
    }

    // MARK: Rate limit

    func testRetryStateMatrix() throws {
        func limited(_ lines: [[String: Any]], live: Bool = true) -> Date? {
            sample(lines, live: live)?.rateLimitedAt
        }
        let stamp = Date(timeIntervalSince1970: 1_787_383_950.25)

        XCTAssertNil(limited([retrying()]), "retrying is not a limit")
        XCTAssertEqual(limited([failed()]), stamp)
        XCTAssertEqual(limited([failed("exhausted")]), stamp)
        XCTAssertNil(limited([failed(rateLimited: false)]), "failed without the flag")
        XCTAssertNil(limited([failed(rateLimited: nil)]), "flag missing")
        XCTAssertNil(limited([failed(), retrying()]), "a later retry replaces it")
        XCTAssertNil(limited([failed(), turn(usage())]), "a later turn clears it")
        XCTAssertEqual(limited([turn(usage()), failed()]), stamp, "a turn BEFORE the limit does not")
        XCTAssertNil(limited([failed()], live: false), "a dead session reports nothing")
    }

    func testRateLimitStampPrefersMillisecondsThenSecondsThenNothing() {
        XCTAssertEqual(
            sample([failed(seconds: 1_787_383_900, millis: 1_787_383_950_250)])?
                .rateLimitedAt, Date(timeIntervalSince1970: 1_787_383_950.25))
        XCTAssertEqual(
            sample([failed(seconds: 1_787_383_900, millis: nil)])?.rateLimitedAt,
            Date(timeIntervalSince1970: 1_787_383_900))
        // ISO text, a negative or an implausible number: unparsable, so no row.
        var iso = failed(millis: nil); iso["timestamp"] = "2026-10-02T10:00:00Z"
        XCTAssertNil(sample([iso])?.rateLimitedAt)
        XCTAssertNil(sample([failed(seconds: -5, millis: nil)])?.rateLimitedAt)
        XCTAssertNil(sample([failed(seconds: 12, millis: nil)])?.rateLimitedAt)
        XCTAssertNil(sample([failed(seconds: 1_787_383_950, millis: 5)])?.rateLimitedAt)
    }

    func testRateLimitedSessionWithoutAnyTurnStillProducesASample() throws {
        let s = try XCTUnwrap(sample([failed()]))
        XCTAssertTrue(s.totalsByModel.isEmpty)
        XCTAssertNotNil(s.rateLimitedAt)
        XCTAssertNil(s.providerReportedCostUSD)
    }

    // MARK: Canary, bounds, persistence

    func testReasonAndOtherContentNeverLeaveTheParser() throws {
        var update = usage()
        update["reason"] = secret
        let s = try XCTUnwrap(sample([retrying(), failed(), turn(update), failed()]))
        let dump = String(reflecting: s)
        XCTAssertFalse(dump.contains(secret))
        XCTAssertFalse(dump.contains("xxxxxxxx"))
        let view = GrokBackgroundTaskTracker().view(
            sessionKey: key, updates: updatesURL, fileSystem: fs.system)
        XCTAssertFalse(String(reflecting: view as Any).contains(secret))
    }

    func testSnapshotBeyondTheOldTailWindowIsFoundIncrementally() throws {
        var lines: [[String: Any]] = [turn(usage(input: 777))]
        lines += (0..<400).map { _ in chunk() }
        write(lines)
        XCTAssertGreaterThan(fs.contents(of: updatesURL)!.count, 300 * 1024)
        let s = try XCTUnwrap(source().scanUsage(now: now, previous: .empty).samples[key])
        XCTAssertEqual(s.totalsByModel.values.reduce(UsageTokenTotals(), +).inputTokens, 777)

        // With a tiny per-scan cap it converges over several rounds instead.
        let capped = source(readCap: 64 * 1024)
        var found: SessionUsageSample?
        for _ in 0..<12 {
            found = capped.scanUsage(now: now, previous: .empty).samples[key]
            if found != nil { break }
        }
        XCTAssertEqual(found?.totalsByModel.values.reduce(UsageTokenTotals(), +).inputTokens, 777)
    }

    func testStatusScanAndUsageShareOnePassOverTheFile() throws {
        write([turn(usage())])
        let src = source()
        XCTAssertNotNil(src.scanUsage(now: now, previous: .empty).samples[key])
        XCTAssertEqual(src.scan(now: now).sessions.count, 1, "status scan unaffected")
    }

    // MARK: Roster ids

    func testRosterSessionIdsThatCouldLeaveTheSessionsTreeAreRejected() throws {
        for bad in [
            "../../etc", "a/b", "..", ".", "", "a\\b", "x%2Fy", "a b",
            String(repeating: "a", count: 129), "id\u{0}x", "é",
        ] {
            XCTAssertFalse(GrokLocalSource.isSafeSessionID(bad), "\(bad.debugDescription)")
        }
        for good in [
            "019fc87b-c11c-71a0-83ef-b235aa587894", "a.b_c-d", "A1",
            String(repeating: "a", count: 128),
        ] {
            XCTAssertTrue(GrokLocalSource.isSafeSessionID(good), good)
        }
        // Through the source: such a roster entry is no evidence at all.
        fs.addFile(
            home.appendingPathComponent(".grok/active_sessions.json"),
            json: [
                [
                    "session_id": "../../outside", "pid": pid, "cwd": cwd,
                    "opened_at": "2026-08-03T10:00:00.000Z",
                ]
            ])
        fs.addJSONL(home.appendingPathComponent(".grok/outside/events.jsonl"), lines: [["type": "turn_ended"]])
        let src = source()
        XCTAssertTrue(src.scan(now: now).sessions.isEmpty)
        XCTAssertTrue(src.scanUsage(now: now, previous: .empty).samples.isEmpty)
    }

    // MARK: Oversize records

    /// An oversize record is skipped whole. Its remainder must not be parsed
    /// as if it started a line: a record whose second half happens to be a
    /// valid snapshot object would otherwise count.
    func testOversizeRecordRemainderIsNotParsedAsALine() {
        let cap = 256
        let snapshot =
            #"{"timestamp":1787383935,"method":"_x.ai/session/update","params":{"update":{"sessionUpdate":"background_tasks","tasks":[{"status":"running","started_at":"2026-08-03T10:00:05Z"}]}}}"#
        var data = Data(String(repeating: "x", count: cap).utf8)
        data.append(Data(snapshot.utf8)); data.append(0x0A)
        fs.addFile(updatesURL, data)
        let tracker = GrokBackgroundTaskTracker(readBytesPerScan: cap)
        var view: GrokBackgroundTaskTracker.View?
        for _ in 0..<6 {
            view = tracker.view(sessionKey: key, updates: updatesURL, fileSystem: fs.system)
            if view != nil { break }
        }
        XCTAssertNil(view?.background, "the record's tail is not a line of its own")
    }

    func testTheSampleIsNotPersistable() {
        XCTAssertFalse((SessionUsageSample.self as Any) is Encodable.Type)
        XCTAssertFalse((SessionUsageSample.self as Any) is Decodable.Type)
    }

    func testDeadSessionAndUnreadableRosterReportNothing() {
        write([turn(usage())])
        XCTAssertTrue(source(live: false).scanUsage(now: now, previous: .empty).samples.isEmpty)
        let missing = FakeFileSystem()
        let empty = GrokLocalSource(
            home: home, fileSystem: missing.system,
            processStartTime: FakeProcessStartTime(startTimes: [:]),
            processChildTable: EmptyChildTable())
        XCTAssertFalse(empty.scanUsage(now: now, previous: .empty).sourceReadable)
    }

    // MARK: P2.9, GROK_HOME, and open-file discovery

    func testFutureRateLimitAndUsageStampsBeyondToleranceAreRejected() throws {
        let futureSec = Int(now.addingTimeInterval(QuotaClock.futureTolerance + 3_600).timeIntervalSince1970)
        let futureMs = futureSec * 1_000

        // Future rate-limit mark must not produce a current sample.
        XCTAssertNil(sample([failed(seconds: futureSec, millis: futureMs)]))
        // Future turn_completed usage must be dropped.
        XCTAssertNil(sample([turn(usage(), seconds: futureSec, millis: futureMs)]))
    }

    func testUnstampedUsageNeverBeatsStampedUsageOrStampsNow() throws {
        var unstamped = envelope(["sessionUpdate": "turn_completed", "usage": usage(input: 9_999)], millis: nil)
        unstamped.removeValue(forKey: "timestamp")

        // Stamped line followed by unstamped line keeps the stamped line.
        let kept = try XCTUnwrap(sample([turn(usage(input: 1_234)), unstamped]))
        XCTAssertEqual(kept.totalsByModel.values.reduce(UsageTokenTotals(), +).inputTokens, 1_234)
        XCTAssertEqual(kept.observedAt, Date(timeIntervalSince1970: 1_787_383_935.794))

        // Only an unstamped line stays at distantPast, never claiming `now`.
        let onlyUnstamped = try XCTUnwrap(sample([unstamped]))
        XCTAssertEqual(onlyUnstamped.observedAt, .distantPast)
    }

    func testGrokHomeEnvironmentOverridesDefaultDotGrokWhenValidUserDirectory() throws {
        let customRoot = URL(fileURLWithPath: "/custom/grok-home")
        let customFS = FakeFileSystem()
        customFS.addDirectory(customRoot)
        customFS.addDirectory(customRoot.appendingPathComponent("sessions"))
        customFS.addFile(
            customRoot.appendingPathComponent("active_sessions.json"),
            json: [
                [
                    "session_id": sessionID, "pid": pid, "cwd": cwd,
                    "opened_at": "2026-08-03T10:00:00.000Z",
                ]
            ])
        let customEvents = GrokLocalSource.eventsURL(grokHome: customRoot, cwd: cwd, sessionID: sessionID)
        customFS.addJSONL(customEvents, lines: [["type": "turn_ended", "ts": "2026-08-03T10:01:00.000Z"]])

        let src = GrokLocalSource(
            home: home,
            fileSystem: customFS.system,
            processStartTime: FakeProcessStartTime(startTimes: [pid: 1_787_000_000_000_000]),
            processChildTable: EmptyChildTable(),
            environment: ["GROK_HOME": customRoot.path],
            grokRootIsValid: { $0.path == customRoot.path })
        let result = src.scan(now: now)
        XCTAssertTrue(result.rosterReadable)
        XCTAssertEqual(result.sessions.map(\.key.providerSessionID), [sessionID])

        // Relative or invalid GROK_HOME falls back to `<home>/.grok`.
        XCTAssertEqual(
            GrokLocalSource.resolvedGrokHome(
                home: home,
                environment: ["GROK_HOME": "relative/path"],
                isUserOwnedAbsoluteDirectory: { _ in true }),
            home.appendingPathComponent(".grok", isDirectory: true))
    }

    func testOpenFileDiscoveryFindsGrokStdioSessionsOmittedFromActiveSessions() throws {
        let stdioID = "stdio-session-42"
        let stdioPID: Int32 = 88001
        let stdioEvents = GrokLocalSource.eventsURL(home: home, cwd: cwd, sessionID: stdioID)
        fs.addJSONL(
            stdioEvents,
            lines: [["type": "tool_started", "ts": "2026-08-03T10:05:00.000Z"]],
            modifiedAt: now.addingTimeInterval(-5))
        let lsofOutput = """
            p\(stdioPID)
            n\(stdioEvents.path)
            p99999
            n/tmp/unrelated.jsonl
            """
        let locator = GrokOpenSessionProcessLocator(
            processStartTime: FakeProcessStartTime(startTimes: [stdioPID: 555_000]),
            processAncestry: FakeProcessAncestry(trees: [stdioPID: [stdioPID, 100]]),
            cacheLifetime: 0,
            commandRunner: { _, _, _ in lsofOutput })

        let src = GrokLocalSource(
            home: home,
            fileSystem: fs.system,
            processStartTime: FakeProcessStartTime(startTimes: [pid: 1_787_000_000_000_000, stdioPID: 555_000]),
            openSessionDiscoverer: locator,
            processChildTable: EmptyChildTable())
        let result = src.scan(now: now)
        let stdio = try XCTUnwrap(result.sessions.first { $0.key.providerSessionID == stdioID })
        XCTAssertEqual(stdio.pid, stdioPID)
        XCTAssertEqual(stdio.processStartTimeMicros, 555_000)
        XCTAssertEqual(stdio.cwd, cwd)
        XCTAssertEqual(stdio.phase, .toolRunning)
    }
}

private struct EmptyChildTable: ProcessChildTableProviding {
    func childTable() -> [Int32: [Int32]] { [:] }
}
