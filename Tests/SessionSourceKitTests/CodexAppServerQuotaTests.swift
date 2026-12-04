import Darwin
import XCTest
import DomainCore
@testable import SessionSourceKit

/// `codex app-server` `account/rateLimits/read` (ADR-021 amendment
/// 2026-10-07). The parser runs on fixture JSON; the launcher runs against
/// small shell scripts that stand in for Codex. The real `codex` binary is
/// never started here.
final class CodexAppServerQuotaTests: XCTestCase {
    /// Shape of the codex-cli 0.160.0 answer, with every field AISM ignores.
    private static let answer =
        #"{"id":1,"result":{"accountId":"acct-SECRET-123","rateLimits":{"planType":"plus","limitId":"codex","primary":{"usedPercent":12,"windowDurationMins":300,"resetsAt":1800003600},"secondary":{"usedPercent":40,"windowDurationMins":10080,"resetsAt":1800086400},"credits":{"hasCredits":false}},"rateLimitsByLimitId":{"codex":{"primary":{"usedPercent":99}}},"rateLimitResetCredits":3,"rateLimitUpsell":{"text":"SECRET-UPSELL"},"ordinaryUsageAllowed":true}}"#

    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-codex-app-server-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: Parser

    func testValidAnswerKeepsBothWindowsAndThePlan() throws {
        let reading = try XCTUnwrap(CodexAppServerQuota.parse(responseLine: Self.answer))
        XCTAssertEqual(
            reading.windows,
            [
                UsageWindow(validatedPercent: 12, windowMinutes: 300, resetsAtEpochSeconds: 1_800_003_600)!,
                UsageWindow(validatedPercent: 40, windowMinutes: 10080, resetsAtEpochSeconds: 1_800_086_400)!,
            ])
        XCTAssertEqual(reading.plan, .plus)
    }

    /// Nothing but numbers and the plan token leaves the parser: the result
    /// is exactly the expected reading, and no ignored value appears in it.
    func testIgnoredFieldsNeverSurface() throws {
        let reading = try XCTUnwrap(CodexAppServerQuota.parse(responseLine: Self.answer))
        XCTAssertEqual(
            reading,
            CodexAppServerQuota.Reading(
                windows: [
                    UsageWindow(validatedPercent: 12, windowMinutes: 300, resetsAtEpochSeconds: 1_800_003_600)!,
                    UsageWindow(validatedPercent: 40, windowMinutes: 10080, resetsAtEpochSeconds: 1_800_086_400)!,
                ],
                plan: .plus))
        let dump = String(reflecting: reading)
        for secret in ["acct-SECRET-123", "SECRET-UPSELL", "SECRET"] {
            XCTAssertFalse(dump.contains(secret), "\(secret) leaked into \(dump)")
        }
        XCTAssertFalse(
            reading.windows.contains { $0.usedPercent == 99 },
            "rateLimitsByLimitId is not a window source")
    }

    /// Two windows of the same length are not a 5-hour and a weekly window.
    func testDuplicateWindowLengthsInvalidateTheAnswer() {
        let line =
            #"{"id":1,"result":{"rateLimits":{"primary":{"usedPercent":12,"windowDurationMins":300},"secondary":{"usedPercent":40,"windowDurationMins":300}}}}"#
        XCTAssertNil(CodexAppServerQuota.parse(responseLine: line))
        XCTAssertEqual(CodexAppServerQuota.classify(Data(line.utf8)), .answer(nil))
    }

    func testWindowsArriveSortedWhateverTheOrder() throws {
        let line =
            #"{"id":1,"result":{"rateLimits":{"primary":{"usedPercent":40,"windowDurationMins":10080,"resetsAt":null},"secondary":{"usedPercent":12,"windowDurationMins":300}}}}"#
        let reading = try XCTUnwrap(CodexAppServerQuota.parse(responseLine: line))
        XCTAssertEqual(reading.windows.map(\.windowMinutes), [300, 10080])
        XCTAssertNil(reading.windows[0].resetsAt, "a missing reset stays unknown")
        XCTAssertNil(reading.windows[1].resetsAt, "a null reset stays unknown")
        XCTAssertNil(reading.plan)
    }

    func testMissingOrNullWindowsFailClosed() {
        for line in [
            #"{"id":1,"result":{"rateLimits":{"planType":"plus","primary":null,"secondary":null}}}"#,
            #"{"id":1,"result":{"rateLimits":{"planType":"plus"}}}"#,
            #"{"id":1,"result":{"rateLimits":null}}"#,
            #"{"id":1,"result":{}}"#,
            #"{"id":1}"#,
        ] {
            XCTAssertNil(CodexAppServerQuota.parse(responseLine: line), line)
            XCTAssertEqual(
                CodexAppServerQuota.classify(Data(line.utf8)), .answer(nil),
                "an answer without a window ends the read: \(line)")
        }
    }

    /// Policy 2026-10-07: a window that is present but invalid makes the
    /// whole answer doubtful, even next to a valid one.
    func testOneInvalidWindowInvalidatesTheWholeAnswer() {
        let line =
            #"{"id":1,"result":{"rateLimits":{"primary":{"usedPercent":101,"windowDurationMins":300},"secondary":{"usedPercent":40,"windowDurationMins":10080}}}}"#
        XCTAssertNil(CodexAppServerQuota.parse(responseLine: line))
        XCTAssertEqual(CodexAppServerQuota.classify(Data(line.utf8)), .answer(nil))
    }

    /// Some plans report one window: an absent or null second window is fine.
    func testAnAbsentOrNullSecondWindowIsAllowed() throws {
        for secondary in [#""#, #","secondary":null"#] {
            let line = #"{"id":1,"result":{"rateLimits":{"primary":{"usedPercent":7,"windowDurationMins":300}"# + secondary + "}}}"
            let reading = try XCTUnwrap(CodexAppServerQuota.parse(responseLine: line), line)
            XCTAssertEqual(reading.windows.map(\.windowMinutes), [300])
        }
    }

    /// A reset at or before the epoch is not "no reset": the window would
    /// otherwise skip the expired-window guard with a fresh percentage.
    func testANonPositiveResetOrDurationInvalidatesTheAnswer() {
        for primary in [
            #"{"usedPercent":12,"windowDurationMins":300,"resetsAt":0}"#,
            #"{"usedPercent":12,"windowDurationMins":300,"resetsAt":-60}"#,
            #"{"usedPercent":12,"windowDurationMins":-300,"resetsAt":1800003600}"#,
            #"{"usedPercent":12,"windowDurationMins":0}"#,
        ] {
            let line =
                #"{"id":1,"result":{"rateLimits":{"primary":"# + primary
                + #","secondary":{"usedPercent":40,"windowDurationMins":10080,"resetsAt":1800086400}}}}"#
            XCTAssertNil(CodexAppServerQuota.parse(responseLine: line), primary)
        }
    }

    func testOutOfRangeAndMistypedValuesFailClosed() {
        for primary in [
            #""soon""#,
            #"[]"#,
            #"{}"#,
            #"{"usedPercent":101,"windowDurationMins":300}"#,
            #"{"usedPercent":-1,"windowDurationMins":300}"#,
            #"{"usedPercent":"12","windowDurationMins":300}"#,
            #"{"usedPercent":true,"windowDurationMins":300}"#,
            #"{"usedPercent":12,"windowDurationMins":null}"#,
            #"{"usedPercent":12,"windowDurationMins":0}"#,
            #"{"usedPercent":12,"windowDurationMins":300.5}"#,
            #"{"usedPercent":12,"windowDurationMins":300,"resetsAt":"soon"}"#,
            #"{"usedPercent":null,"windowDurationMins":300}"#,
        ] {
            let line =
                #"{"id":1,"result":{"rateLimits":{"primary":"# + primary
                + #","secondary":{"usedPercent":40,"windowDurationMins":10080}}}}"#
            XCTAssertNil(CodexAppServerQuota.parse(responseLine: line), primary)
        }
    }

    func testErrorAnswerFailsClosed() {
        let line = #"{"id":1,"error":{"code":-32600,"message":"not logged in"}}"#
        XCTAssertNil(CodexAppServerQuota.parse(responseLine: line))
        XCTAssertEqual(CodexAppServerQuota.classify(Data(line.utf8)), .answer(nil))
    }

    func testNotificationsAndOtherIDsAreUnrelated() {
        for line in [
            #"{"id":0,"result":{"userAgent":"codex"}}"#,
            #"{"method":"account/rateLimits/updated","params":{"rateLimits":{"primary":{"usedPercent":1,"windowDurationMins":300}}}}"#,
            #"{"id":"1","result":{"rateLimits":{"primary":{"usedPercent":1,"windowDurationMins":300}}}}"#,
            #"{"id":2,"result":{"rateLimits":{"primary":{"usedPercent":1,"windowDurationMins":300}}}}"#,
            "not json",
            "",
        ] {
            XCTAssertEqual(CodexAppServerQuota.classify(Data(line.utf8)), .unrelated, line)
            XCTAssertNil(CodexAppServerQuota.parse(responseLine: line))
        }
    }

    /// The plan goes through the same allowlist as the session logs.
    func testOnlyAnAllowlistedPlanIsKept() throws {
        for (plan, expected) in [
            ("pro", CodexPlan.pro), ("Plus", .plus), ("a b", nil),
            ("premium", nil),
        ] as [(String, CodexPlan?)] {
            let line = #"{"id":1,"result":{"rateLimits":{"planType":"\#(plan)","primary":{"usedPercent":1,"windowDurationMins":300}}}}"#
            XCTAssertEqual(try XCTUnwrap(CodexAppServerQuota.parse(responseLine: line)).plan, expected, plan)
        }
    }

    func testRequestLinesAreTheVerifiedHandshake() {
        let text = String(decoding: CodexAppServerQuota.requestLines(clientVersion: "1.2.3\"x"), as: UTF8.self)
        XCTAssertEqual(
            text,
            """
            {"id":0,"method":"initialize","params":{"clientInfo":{"name":"aism","version":"1.2.3x"}}}
            {"method":"initialized"}
            {"id":1,"method":"account/rateLimits/read"}

            """)
    }

    // MARK: Launcher (fake executables only)

    /// `/bin/sh app-server` in the test directory runs the script saved as
    /// `app-server` there, so no new executable file has to be launched.
    private func fake(_ body: String) throws -> String {
        try (body + "\n").write(
            to: directory.appendingPathComponent("app-server"), atomically: true, encoding: .utf8)
        return "/bin/sh"
    }

    private func read(_ path: String, timeout: TimeInterval = 5) async -> CodexAppServerQuota.Reading? {
        await CodexAppServerQuota.read(
            executablePath: path, environment: ["PATH": "/usr/bin:/bin"],
            workingDirectory: directory, clientVersion: "test", timeout: timeout)
    }

    private func processIsGone(_ pidFile: URL) throws -> Bool {
        let text = try String(contentsOf: pidFile, encoding: .utf8)
        let pid = try XCTUnwrap(pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)))
        return kill(pid, 0) != 0 && errno == ESRCH
    }

    /// Answers after a notification and an unrelated id, then would stay up:
    /// the reader takes the answer and ends the process.
    func testLauncherReadsTheAnswerAndEndsTheProcess() async throws {
        let pidFile = directory.appendingPathComponent("pid")
        let received = directory.appendingPathComponent("stdin")
        let path = try fake(
            """
            echo $$ > '\(pidFile.path)'
            read a; read b; read c
            printf '%s\\n%s\\n%s\\n' "$a" "$b" "$c" > '\(received.path)'
            echo 'progress on stderr' >&2
            echo '{"id":0,"result":{}}'
            echo '{"method":"account/rateLimits/updated","params":{}}'
            echo '\(Self.answer)'
            exec sleep 30
            """)
        let started = Date()
        let reading = await read(path)
        XCTAssertEqual(reading?.windows.map(\.windowMinutes), [300, 10080])
        XCTAssertLessThan(Date().timeIntervalSince(started), 4.5, "no wait for the child's own end")
        XCTAssertTrue(try processIsGone(pidFile), "the app-server is always ended")
        XCTAssertEqual(
            try String(contentsOf: received, encoding: .utf8),
            String(decoding: CodexAppServerQuota.requestLines(clientVersion: "test"), as: UTF8.self))
    }

    func testLauncherTimesOutAndEndsASilentProcess() async throws {
        let pidFile = directory.appendingPathComponent("pid")
        let path = try fake(
            """
            echo $$ > '\(pidFile.path)'
            exec sleep 30
            """)
        let started = Date()
        let reading = await read(path, timeout: 1)
        XCTAssertNil(reading)
        XCTAssertLessThan(Date().timeIntervalSince(started), 4.5)
        XCTAssertTrue(try processIsGone(pidFile))
    }

    /// A child that ignores SIGTERM is killed after the grace period.
    func testLauncherKillsAProcessThatIgnoresSIGTERM() async throws {
        let pidFile = directory.appendingPathComponent("pid")
        let path = try fake(
            """
            trap '' TERM
            echo $$ > '\(pidFile.path)'
            while :; do sleep 1; done
            """)
        let reading = await read(path, timeout: 1)
        XCTAssertNil(reading)
        XCTAssertTrue(try processIsGone(pidFile))
    }

    private static func openDescriptorCount() -> Int {
        (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? -1
    }

    /// The npm wrapper of `codex` starts the native binary; a descendant that
    /// inherits stdout and ignores SIGTERM must neither hold the read past
    /// the deadline nor survive it, and no pipe may leak.
    func testLauncherEndsTheWholeTreeWhenADescendantHoldsStdout() async throws {
        let leaderFile = directory.appendingPathComponent("pid")
        let grandchildFile = directory.appendingPathComponent("grandchild")
        let path = try fake(
            """
            echo $$ > '\(leaderFile.path)'
            /bin/sh -c 'trap "" TERM; echo $$ > "\(grandchildFile.path)"; while :; do sleep 1; done' &
            while [ ! -s '\(grandchildFile.path)' ]; do sleep 0.05; done
            exec sleep 30
            """)
        let descriptorsBefore = Self.openDescriptorCount()
        let started = Date()
        let reading = await read(path, timeout: 0.5)
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertNil(reading)
        XCTAssertLessThan(
            elapsed, 0.5 + CodexAppServerQuota.terminationGrace + 1.5,
            "the read ends on time although a descendant keeps stdout open")
        XCTAssertTrue(try processIsGone(leaderFile), "the wrapper is ended")
        let gone = await eventually { (try? self.processIsGone(grandchildFile)) == true }
        XCTAssertTrue(gone, "the descendant that ignored SIGTERM is killed with the group")
        XCTAssertEqual(Self.openDescriptorCount(), descriptorsBefore, "every pipe is closed")
    }

    /// The answer arrives although a descendant holds stdout open; the tree
    /// is still ended afterwards.
    func testLauncherReturnsTheAnswerWhileADescendantHoldsStdout() async throws {
        let grandchildFile = directory.appendingPathComponent("grandchild")
        let path = try fake(
            """
            /bin/sh -c 'trap "" TERM; echo $$ > "\(grandchildFile.path)"; while :; do sleep 1; done' &
            while [ ! -s '\(grandchildFile.path)' ]; do sleep 0.05; done
            read a; read b; read c
            echo '\(Self.answer)'
            exec sleep 30
            """)
        let descriptorsBefore = Self.openDescriptorCount()
        let reading = await read(path, timeout: 5)
        XCTAssertEqual(reading?.windows.map(\.windowMinutes), [300, 10080])
        let gone = await eventually { (try? self.processIsGone(grandchildFile)) == true }
        XCTAssertTrue(gone)
        XCTAssertEqual(Self.openDescriptorCount(), descriptorsBefore)
    }

    /// A child that floods stderr without end never holds the read past
    /// its deadline.
    func testLauncherEndsOnTimeAgainstAFloodingWriter() async throws {
        let pidFile = directory.appendingPathComponent("pid")
        let path = try fake(
            """
            echo $$ > '\(pidFile.path)'
            exec yes flood >&2
            """)
        let descriptorsBefore = Self.openDescriptorCount()
        let started = Date()
        let reading = await read(path, timeout: 0.5)
        XCTAssertNil(reading)
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.5 + CodexAppServerQuota.terminationGrace + 1.5)
        XCTAssertTrue(try processIsGone(pidFile))
        XCTAssertEqual(Self.openDescriptorCount(), descriptorsBefore)
    }

    /// Polls a condition for up to two seconds (a killed orphan is reaped by
    /// launchd shortly after).
    private func eventually(_ condition: @escaping () -> Bool) async -> Bool {
        for _ in 0..<100 {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return condition()
    }

    func testLauncherFailsClosedOnAnErrorAnswer() async throws {
        let path = try fake(
            """
            read a; read b; read c
            echo '{"id":1,"error":{"code":-1,"message":"not signed in"}}'
            exec sleep 30
            """)
        let reading = await read(path)
        XCTAssertNil(reading)
    }

    func testLauncherFailsClosedWhenTheProcessExitsWithoutAnAnswer() async throws {
        let path = try fake("exit 0")
        let started = Date()
        let reading = await read(path)
        XCTAssertNil(reading)
        XCTAssertLessThan(Date().timeIntervalSince(started), 4.5, "EOF ends the wait early")
    }

    func testLauncherFailsClosedWhenNothingCanBeStarted() async {
        let reading = await read(directory.appendingPathComponent("missing").path)
        XCTAssertNil(reading)
    }
}
