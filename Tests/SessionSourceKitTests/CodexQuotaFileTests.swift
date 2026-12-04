import XCTest
import DomainCore
@testable import SessionSourceKit

/// Shapes copied from codex-cli 0.159.2 logs on the reference machine
/// (2026-10-01), numbers changed: the newest file had no rate limits at all,
/// and "premium" entries carry no windows.
final class CodexQuotaFileTests: XCTestCase {
    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-codex-quota-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

    private func write(_ lines: [String], day: String, name: String, modified: Date) throws {
        let directory = home.appendingPathComponent(".codex/sessions/2026/10/\(day)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(name)
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
    }

    private func tokenCount(at time: String, primary: String, secondary: String) -> String {
        #"{"timestamp":"\#(time)","type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":{"limit_id":"codex","primary":\#(primary),"secondary":\#(secondary),"credits":{"has_credits":false},"plan_type":"pro"}}}"#
    }

    private let premium =
        #"{"timestamp":"2026-10-01T10:40:00.000Z","type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":{"limit_id":"premium","primary":null,"secondary":null,"credits":{"has_credits":false},"plan_type":"pro"}}}"#

    func testLatestWindowsComeFromTheNewestLogThatHasThem() throws {
        // 2026-10-01 10:53 UTC, after every event in the fixture.
        let now = Date(timeIntervalSince1970: 1_790_852_000)
        try write(
            [
                tokenCount(
                    at: "2026-10-01T10:30:00.000Z",
                    primary: #"{"used_percent":86.0,"window_minutes":300,"resets_at":1790859052}"#,
                    secondary: #"{"used_percent":60.0,"window_minutes":10080,"resets_at":1791289826}"#),
                premium,
                #"{"timestamp":"2026-10-01T10:41:00.000Z","type":"response_item","payload":{"type":"message","content":"never read"}}"#,
            ], day: "01", name: "rollout-a.jsonl", modified: now.addingTimeInterval(-3_600))
        try write(
            [
                #"{"timestamp":"2026-10-01T11:26:00.000Z","type":"session_meta","payload":{}}"#
            ], day: "01", name: "rollout-b.jsonl", modified: now.addingTimeInterval(-60))

        let latest = try XCTUnwrap(CodexQuotaFile.report(home: home, now: now).windows)
        XCTAssertEqual(latest.windows.map(\.windowMinutes), [300, 10_080])
        XCTAssertEqual(latest.windows.map(\.usedPercent), [86, 60])
        let written = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-01T10:30:00Z"))
        XCTAssertEqual(
            latest.observedAt.timeIntervalSince1970, written.timeIntervalSince1970,
            accuracy: 1, "the windows' own event time, not the premium entry's")
    }

    func testNewerValuesWinAcrossDays() throws {
        let now = Date(timeIntervalSince1970: 1_790_950_000)
        try write(
            [
                tokenCount(
                    at: "2026-09-30T08:00:00.000Z",
                    primary: #"{"used_percent":10.0,"window_minutes":300,"resets_at":1790800000}"#,
                    secondary: "null")
            ],
            day: "01", name: "rollout-old.jsonl", modified: now.addingTimeInterval(-90_000))
        try write(
            [
                tokenCount(
                    at: "2026-10-02T09:00:00.000Z",
                    primary: #"{"used_percent":42.0,"window_minutes":300,"resets_at":1790960000}"#,
                    secondary: "null")
            ],
            day: "02", name: "rollout-new.jsonl", modified: now.addingTimeInterval(-600))
        let latest = try XCTUnwrap(CodexQuotaFile.report(home: home, now: now).windows)
        XCTAssertEqual(latest.windows.first?.usedPercent, 42)
    }

    private let sessionMeta = #"{"timestamp":"2026-10-01T11:00:00.000Z","type":"session_meta","payload":{}}"#

    private func fivePercent(_ used: String, at time: String) -> String {
        tokenCount(
            at: time,
            primary: #"{"used_percent":\#(used),"window_minutes":300,"resets_at":1790960000}"#,
            secondary: "null")
    }

    /// `codex exec` runs write no rate limits; limit-less rollouts newer than
    /// the real one must not hide the last real value.
    func testLimitLessRolloutsDoNotHideAnOlderValue() throws {
        let now = Date(timeIntervalSince1970: 1_790_952_000)
        try write(
            [fivePercent("33.0", at: "2026-10-01T09:00:00.000Z")],
            day: "01", name: "rollout-real.jsonl", modified: now.addingTimeInterval(-7_200))
        for index in 0..<8 {
            try write(
                index.isMultiple(of: 2) ? [sessionMeta] : [premium], day: "02",
                name: "rollout-exec-\(index).jsonl",
                modified: now.addingTimeInterval(-Double(60 * (index + 1))))
        }
        let latest = try XCTUnwrap(CodexQuotaFile.report(home: home, now: now).windows)
        XCTAssertEqual(latest.windows.first?.usedPercent, 33)
    }

    /// A long-running session stays in its start-date folder; its fresh mtime
    /// must beat a newer folder's older file.
    func testModificationTimeBeatsTheStartDateFolder() throws {
        let now = Date(timeIntervalSince1970: 1_790_952_000)
        try write(
            [fivePercent("70.0", at: "2026-10-02T10:50:00.000Z")],
            day: "01", name: "rollout-long.jsonl", modified: now.addingTimeInterval(-60))
        try write(
            [fivePercent("20.0", at: "2026-10-02T08:00:00.000Z")],
            day: "02", name: "rollout-short.jsonl", modified: now.addingTimeInterval(-3_600))
        for index in 0..<6 {
            try write(
                [sessionMeta], day: "03", name: "rollout-exec-\(index).jsonl",
                modified: now.addingTimeInterval(-7_200))
        }
        let latest = try XCTUnwrap(CodexQuotaFile.report(home: home, now: now).windows)
        XCTAssertEqual(latest.windows.first?.usedPercent, 70)
    }

    /// At most 30 files are read: a value ranked 31st by mtime is out of reach.
    func testScanStopsAtThirtyFiles() throws {
        let now = Date(timeIntervalSince1970: 1_790_952_000)
        for index in 0..<30 {
            try write(
                [sessionMeta], day: "02", name: "rollout-exec-\(index).jsonl",
                modified: now.addingTimeInterval(-Double(60 * (index + 1))))
        }
        try write(
            [fivePercent("33.0", at: "2026-10-01T09:00:00.000Z")],
            day: "01", name: "rollout-real.jsonl", modified: now.addingTimeInterval(-86_400))
        XCTAssertNil(CodexQuotaFile.report(home: home, now: now).windows)

        let exec = home.appendingPathComponent(".codex/sessions/2026/10/02/rollout-exec-29.jsonl")
        try FileManager.default.removeItem(at: exec)
        let latest = try XCTUnwrap(CodexQuotaFile.report(home: home, now: now).windows)
        XCTAssertEqual(latest.windows.first?.usedPercent, 33, "30th by mtime is still read")
    }

    /// Only the newest 14 start-date folders are listed.
    func testOnlyTheNewestFourteenDayFoldersAreListed() throws {
        let now = Date(timeIntervalSince1970: 1_790_952_000)
        try write(
            [fivePercent("33.0", at: "2026-10-01T09:00:00.000Z")],
            day: "01", name: "rollout-real.jsonl", modified: now.addingTimeInterval(-60))
        for day in 2...15 {
            try write(
                [sessionMeta], day: String(format: "%02d", day), name: "rollout-x.jsonl",
                modified: now.addingTimeInterval(-3_600))
        }
        XCTAssertNil(CodexQuotaFile.report(home: home, now: now).windows, "day 01 is the 15th folder")

        try FileManager.default.removeItem(
            at: home.appendingPathComponent(".codex/sessions/2026/10/15"))
        XCTAssertEqual(CodexQuotaFile.report(home: home, now: now).windows?.windows.first?.usedPercent, 33)
    }

    /// An mtime does not bound the sample inside the file (clock rollback,
    /// restored metadata): a file modified before, or exactly at, the best
    /// sample so far is still read, and its newer sample wins.
    func testANewerSampleWinsEvenWhenItsFileMtimeIsAtOrBelowTheBestSample() throws {
        let now = Date(timeIntervalSince1970: 1_790_952_000)
        let bestSoFar = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-02T10:00:00Z"))
        for (offset, label) in [(-60.0, "below"), (0.0, "equal")] {
            try? FileManager.default.removeItem(at: home)
            try write(
                [fivePercent("10.0", at: "2026-10-02T10:00:00.000Z")],
                day: "02", name: "rollout-a.jsonl", modified: bestSoFar.addingTimeInterval(120))
            try write(
                [fivePercent("55.0", at: "2026-10-02T10:01:00.000Z")],
                day: "02", name: "rollout-b.jsonl", modified: bestSoFar.addingTimeInterval(offset))
            let latest = try XCTUnwrap(CodexQuotaFile.report(home: home, now: now).windows, label)
            XCTAssertEqual(latest.windows.first?.usedPercent, 55, "mtime \(label) the best sample")
        }
    }

    /// Entries that are not numeric year/month/day directories use no part
    /// of the 14-folder budget.
    func testUnrelatedEntriesDoNotUseTheDayFolderBudget() throws {
        let now = Date(timeIntervalSince1970: 1_790_952_000)
        try write(
            [fivePercent("33.0", at: "2026-10-01T09:00:00.000Z")],
            day: "01", name: "rollout-real.jsonl", modified: now.addingTimeInterval(-60))
        for day in 2...14 {
            try write(
                [sessionMeta], day: String(format: "%02d", day), name: "rollout-x.jsonl",
                modified: now.addingTimeInterval(-3_600))
        }
        let month = home.appendingPathComponent(".codex/sessions/2026/10")
        try Data("x".utf8).write(to: month.appendingPathComponent("z-note"))
        try FileManager.default.createDirectory(
            at: month.appendingPathComponent("zz-folder"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: home.appendingPathComponent(".codex/sessions/2026/z-note"))
        XCTAssertEqual(CodexQuotaFile.report(home: home, now: now).windows?.windows.first?.usedPercent, 33)
    }

    private func planLine(at time: String, _ planType: String) -> String {
        #"{"timestamp":"\#(time)","type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":{"limit_id":"codex","primary":null,"secondary":null,"credits":{"has_credits":false},"plan_type":"\#(planType)"}}}"#
    }

    /// The plan comes from the newest report across logs, with that line's
    /// own instant; only the allowlisted label survives.
    func testLatestPlanIsTheNewestReportedAllowlistedPlan() throws {
        let now = Date(timeIntervalSince1970: 1_790_950_000)
        try write(
            [planLine(at: "2026-09-30T08:00:00.000Z", "plus")],
            day: "01", name: "rollout-old.jsonl", modified: now.addingTimeInterval(-90_000))
        try write(
            [
                planLine(at: "2026-10-02T09:00:00.000Z", "pro"),
                #"{"timestamp":"2026-10-02T09:05:00.000Z","type":"response_item","payload":{"type":"message","content":"never read"}}"#,
            ],
            day: "02", name: "rollout-new.jsonl", modified: now.addingTimeInterval(-600))
        let latest = try XCTUnwrap(CodexQuotaFile.report(home: home, now: now).plan)
        XCTAssertEqual(latest.plan, .pro)
        let written = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-02T09:00:00Z"))
        XCTAssertEqual(
            latest.observedAt.timeIntervalSince1970, written.timeIntervalSince1970,
            accuracy: 1)
    }

    /// A newest report with a value outside the allowlist shows no plan,
    /// never the older known one and never the raw text.
    func testUnknownNewestPlanMeansNoPlan() throws {
        let now = Date(timeIntervalSince1970: 1_790_950_000)
        try write(
            [
                planLine(at: "2026-10-02T08:00:00.000Z", "pro"),
                planLine(at: "2026-10-02T09:00:00.000Z", "galaxy-brain"),
            ],
            day: "02", name: "rollout-a.jsonl", modified: now.addingTimeInterval(-600))
        let latest = try XCTUnwrap(CodexQuotaFile.report(home: home, now: now).plan)
        XCTAssertNil(latest.plan)
    }

    /// A report without its own timestamp gives no instant, so no plan: a
    /// fallback "now" would always look newer than the sign-in.
    func testPlanWithoutTimestampIsIgnored() throws {
        let now = Date(timeIntervalSince1970: 1_790_950_000)
        try write(
            [#"{"type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":{"plan_type":"pro"}}}"#],
            day: "02", name: "rollout-a.jsonl", modified: now.addingTimeInterval(-600))
        XCTAssertNil(CodexQuotaFile.report(home: home, now: now).plan)
        XCTAssertNil(CodexQuotaFile.report(home: home.appendingPathComponent("none"), now: now).plan)
    }

    /// One pass yields both: windows and plan can come from different logs,
    /// each the newest of its kind.
    func testOneReportCarriesWindowsAndPlan() throws {
        let now = Date(timeIntervalSince1970: 1_790_950_000)
        try write(
            [
                tokenCount(
                    at: "2026-10-02T08:00:00.000Z",
                    primary: #"{"used_percent":42.0,"window_minutes":300,"resets_at":1790960000}"#,
                    secondary: "null")
            ],
            day: "02", name: "rollout-a.jsonl", modified: now.addingTimeInterval(-900))
        try write(
            [planLine(at: "2026-10-02T09:00:00.000Z", "plus")],
            day: "02", name: "rollout-b.jsonl", modified: now.addingTimeInterval(-600))
        let report = CodexQuotaFile.report(home: home, now: now)
        XCTAssertEqual(report.windows?.windows.first?.usedPercent, 42)
        XCTAssertEqual(report.plan?.plan, .plus)
        XCTAssertEqual(
            CodexQuotaFile.report(home: home, now: now).windows?.windows,
            report.windows?.windows)
    }

    func testCodexPlanAllowlist() {
        XCTAssertEqual(
            CodexPlan.allCases.map(\.label),
            ["Free", "Plus", "Pro", "Team", "Business", "Enterprise", "Edu"])
        XCTAssertEqual(CodexPlan(planType: "PRO"), .pro)
        XCTAssertEqual(CodexPlan(planType: " edu "), .edu)
        XCTAssertNil(CodexPlan(planType: "unknown"))
        XCTAssertNil(CodexPlan(planType: ""))
        XCTAssertNil(CodexPlan(planType: nil))
    }

    func testNoLogsMeansNoValue() {
        XCTAssertNil(CodexQuotaFile.report(home: home, now: Date()).windows)
    }

    /// Only the end of a long log is read, starting at a whole line.
    func testTailStartsAtALineBoundary() throws {
        try write(
            ["first line that is cut", "second", "third"], day: "01",
            name: "rollout-t.jsonl", modified: Date())
        let url = home.appendingPathComponent(".codex/sessions/2026/10/01/rollout-t.jsonl")
        // The last 10 bytes start inside "second"; that fragment is dropped.
        let tail = try XCTUnwrap(CodexQuotaFile.tail(of: url, bytes: 10))
        XCTAssertEqual(String(decoding: tail, as: UTF8.self), "third\n")
    }

    /// One future tolerance for every quota reader (rollouts, the account
    /// model and the hover card): five minutes of clock difference.
    func testQuotaFutureToleranceIsFiveMinutes() {
        XCTAssertEqual(QuotaClock.futureTolerance, 5 * 60)
    }

    /// P2.10: quota windows without a parsed line timestamp are ignored rather
    /// than stamped with `now` (a synthetic `now` would bypass sign-in gates).
    func testWindowsWithoutLineTimestampAreIgnoredNeverStampedWithNow() throws {
        let now = Date(timeIntervalSince1970: 1_790_950_000)
        let missingTimestamp =
            #"{"type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":{"limit_id":"codex","primary":{"used_percent":42.0,"window_minutes":300,"resets_at":1790960000},"secondary":null,"plan_type":"pro"}}}"#
        let malformedTimestamp =
            #"{"timestamp":"not-a-date","type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":{"limit_id":"codex","primary":{"used_percent":55.0,"window_minutes":300,"resets_at":1790960000},"secondary":null,"plan_type":"pro"}}}"#
        try write(
            [missingTimestamp, malformedTimestamp], day: "02",
            name: "rollout-no-ts.jsonl", modified: now.addingTimeInterval(-60))
        let report = CodexQuotaFile.report(home: home, now: now)
        XCTAssertNil(report.windows, "windows without a valid timestamp must never fall back to now")
        XCTAssertNil(report.plan)
    }

    /// P2.4: symlinks are refused (`O_NOFOLLOW`) so a rollout link cannot read
    /// outside the rollout directory.
    func testSymlinkRolloutIsRefused() throws {
        let now = Date(timeIntervalSince1970: 1_790_950_000)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let target = home.appendingPathComponent("outside.jsonl")
        try Data((fivePercent("77.0", at: "2026-10-02T09:00:00.000Z") + "\n").utf8).write(to: target)
        let dayDir = home.appendingPathComponent(".codex/sessions/2026/10/02")
        try FileManager.default.createDirectory(at: dayDir, withIntermediateDirectories: true)
        let link = dayDir.appendingPathComponent("rollout-link.jsonl")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        XCTAssertNil(CodexQuotaFile.tail(of: link, bytes: 4096))
        XCTAssertNil(CodexQuotaFile.report(home: home, now: now).windows)
    }

    /// P2.4: a named pipe (FIFO) is refused via `O_NONBLOCK` + `S_IFREG` check
    /// without blocking the reader.
    func testFIFORolloutIsRefusedWithoutBlocking() throws {
        let now = Date(timeIntervalSince1970: 1_790_950_000)
        let dayDir = home.appendingPathComponent(".codex/sessions/2026/10/02")
        try FileManager.default.createDirectory(at: dayDir, withIntermediateDirectories: true)
        let fifo = dayDir.appendingPathComponent("rollout-fifo.jsonl")
        XCTAssertEqual(mkfifo(fifo.path, 0o600), 0, "mkfifo failed")

        XCTAssertNil(CodexQuotaFile.tail(of: fifo, bytes: 4096))
        XCTAssertNil(CodexQuotaFile.report(home: home, now: now).windows)
    }

    /// P2.4: tail reads are capped at 256 KiB and day-folder scans at 256 entries.
    func testTailAndDayFolderCapsMatchP24Limits() throws {
        XCTAssertEqual(CodexQuotaFile.maxTailBytes, 256 * 1024)
        XCTAssertEqual(CodexQuotaFile.maxEntriesPerDayFolder, 256)
        let now = Date(timeIntervalSince1970: 1_790_950_000)
        let codexRoot = home.appendingPathComponent("isolated-codex")
        let dayDir = codexRoot.appendingPathComponent("sessions/2026/10/02")
        try FileManager.default.createDirectory(at: dayDir, withIntermediateDirectories: true)
        let url = dayDir.appendingPathComponent("rollout-root.jsonl")
        try Data((fivePercent("61.0", at: "2026-10-02T09:00:00.000Z") + "\n").utf8).write(to: url)
        let report = CodexQuotaFile.report(codexHome: codexRoot, now: now)
        XCTAssertEqual(report.windows?.windows.first?.usedPercent, 61)
    }
}
