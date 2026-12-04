import Darwin
import XCTest
import DomainCore
@testable import SessionSourceKit

/// Claude Code's stream-json `get_usage` control request (ADR-021 amendment
/// 2026-10-08). The parser runs on fixture JSON; the launcher runs against a
/// small shell script that stands in for Claude Code. The real `claude`
/// binary is never started here.
final class ClaudeUsageQuotaTests: XCTestCase {
    /// Shape of the Claude Code 2.x answer, with every field AISM ignores.
    private static let answer =
        #"{"type":"control_response","response":{"subtype":"success","request_id":"aism-usage","response":{"rate_limits_available":true,"rate_limits":{"five_hour":{"utilization":12.0,"resets_at":"2026-10-08T10:59:59.553644+00:00"},"seven_day":{"utilization":63.0,"resets_at":"2026-10-12T07:00:00+00:00"},"seven_day_opus":{"utilization":99.0},"extra_usage":{"monthly_limit":"SECRET-SPEND"}},"cost_usd":"SECRET-COST"}}}"#

    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-claude-usage-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    private static func line(_ limits: String, available: String = "true") -> String {
        #"{"type":"control_response","response":{"subtype":"success","request_id":"aism-usage","response":{"rate_limits_available":\#(available),"rate_limits":\#(limits)}}}"#
    }

    // MARK: Parser

    func testValidAnswerKeepsOnlyTheTwoWindows() throws {
        let reading = try XCTUnwrap(ClaudeUsageQuota.parse(responseLine: Self.answer))
        XCTAssertEqual(reading.windows.map(\.windowMinutes), [300, 10_080])
        XCTAssertEqual(reading.windows.map(\.usedPercent), [12, 63])
        let fiveHourReset = try XCTUnwrap(reading.windows[0].resetsAt).timeIntervalSince1970
        XCTAssertEqual(fiveHourReset, 1_791_457_199.553644, accuracy: 0.001)
        XCTAssertEqual(reading.windows[1].resetsAt?.timeIntervalSince1970, 1_791_788_400)
        let dump = String(reflecting: reading)
        for secret in ["SECRET-SPEND", "SECRET-COST", "SECRET"] {
            XCTAssertFalse(dump.contains(secret), "\(secret) leaked into \(dump)")
        }
        XCTAssertFalse(
            reading.windows.contains { $0.usedPercent == 99 },
            "model-scoped limits are not a window source")
    }

    func testAbsentOrNullWindowsAreSkippedButNoWindowFailsClosed() throws {
        let only = try XCTUnwrap(
            ClaudeUsageQuota.parse(
                responseLine: Self.line(
                    #"{"five_hour":null,"seven_day":{"utilization":40,"resets_at":null}}"#)))
        XCTAssertEqual(only.windows.map(\.windowMinutes), [10_080])
        XCTAssertNil(only.windows[0].resetsAt, "a null reset stays unknown")
        for limits in [#"{"five_hour":null,"seven_day":null}"#, "{}"] {
            XCTAssertNil(ClaudeUsageQuota.parse(responseLine: Self.line(limits)), limits)
        }
    }

    func testOneInvalidWindowInvalidatesTheWholeAnswer() {
        for window in [
            #"{"utilization":true,"resets_at":null}"#,
            #"{"utilization":"12","resets_at":null}"#,
            #"{"utilization":-1}"#,
            #"{"utilization":100.5}"#,
            #"{"resets_at":"2026-10-12T07:00:00Z"}"#,
            #"{"utilization":12,"resets_at":"tomorrow"}"#,
            #"{"utilization":12,"resets_at":1791788400}"#,
            #""high""#,
        ] {
            let line = Self.line(#"{"five_hour":\#(window),"seven_day":{"utilization":40}}"#)
            XCTAssertNil(ClaudeUsageQuota.parse(responseLine: line), window)
            XCTAssertEqual(ClaudeUsageQuota.classify(Data(line.utf8)), .answer(nil), window)
        }
    }

    func testErrorsAndUnavailableLimitsFailClosed() {
        for line in [
            #"{"type":"control_response","response":{"subtype":"error","request_id":"aism-usage","error":"not supported"}}"#,
            Self.line("null"),
            #"{"type":"control_response","response":{"subtype":"success","request_id":"aism-usage"}}"#,
        ] {
            XCTAssertNil(ClaudeUsageQuota.parse(responseLine: line), line)
            XCTAssertEqual(ClaudeUsageQuota.classify(Data(line.utf8)), .answer(nil), line)
        }
    }

    /// The JSON boolean `false` is Claude Code's statement that this sign-in
    /// has no subscription limit (plan F4): an empty reading that says so,
    /// whatever windows the answer carries.
    func testAnExplicitlyUnavailableLimitIsAStatement() {
        let expected = ClaudeUsageQuota.Reading(windows: [], limitsProvided: false)
        for limits in [#"{"seven_day":{"utilization":40}}"#, "null"] {
            let line = Self.line(limits, available: "false")
            XCTAssertEqual(ClaudeUsageQuota.parse(responseLine: line), expected, line)
            XCTAssertEqual(ClaudeUsageQuota.classify(Data(line.utf8)), .answer(expected), line)
        }
    }

    /// Only the JSON boolean `true` means the limits are available. The
    /// integer 1 and other mistyped shares of it are not flags (core rule 1).
    func testRateLimitsAvailableMustBeAJSONBoolean() {
        for available in ["1", "0", "1.0", "2", #""true""#, "null"] {
            let line = Self.line(#"{"seven_day":{"utilization":40}}"#, available: available)
            XCTAssertEqual(
                ClaudeUsageQuota.classify(Data(line.utf8)), .answer(nil),
                "rate_limits_available \(available) is not true")
        }
    }

    func testOtherLinesAreUnrelated() {
        for line in [
            #"{"type":"control_response","response":{"subtype":"success","request_id":"aism-init","response":{}}}"#,
            #"{"type":"control_response","response":{"subtype":"success","request_id":"other","response":{"rate_limits_available":true}}}"#,
            #"{"type":"system","subtype":"init"}"#,
            "not json",
            "",
        ] {
            XCTAssertEqual(ClaudeUsageQuota.classify(Data(line.utf8)), .unrelated, line)
        }
    }

    /// The probe must never look like a session: no hooks (AISM's relay is
    /// one), no MCP servers, and only the two control requests.
    func testArgumentsAndRequestsAreTheVerifiedHandshake() {
        XCTAssertEqual(
            ClaudeUsageQuota.arguments,
            [
                "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                "--settings", #"{"disableAllHooks":true}"#, "--strict-mcp-config",
            ])
        XCTAssertEqual(
            String(decoding: ClaudeUsageQuota.requestLines(), as: UTF8.self),
            """
            {"type":"control_request","request_id":"aism-init","request":{"subtype":"initialize"}}
            {"type":"control_request","request_id":"aism-usage","request":{"subtype":"get_usage"}}

            """)
        XCTAssertFalse(ClaudeUsageQuota.arguments.contains("-p"), "no prompt, no model turn")
    }

    func testProbeDirectoryLivesBelowTheAppConfig() {
        let home = URL(fileURLWithPath: "/Users/test", isDirectory: true)
        XCTAssertEqual(
            ClaudeUsageQuota.probeDirectory(home: home).path,
            "/Users/test/.config/ai-session-monitor/claude-usage")
    }

    // MARK: Launcher

    private func fake(_ body: String) throws -> String {
        let script = directory.appendingPathComponent("claude")
        try ("#!/bin/sh\n" + body + "\n").write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        return script.path
    }

    private func processIsGone(_ pidFile: URL) throws -> Bool {
        let text = try String(contentsOf: pidFile, encoding: .utf8)
        let pid = try XCTUnwrap(pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)))
        return kill(pid, 0) != 0 && errno == ESRCH
    }

    /// For a launch that is cut off by the timeout: under load the child may be
    /// killed before it wrote its pid. A missing or empty pid file means the
    /// child never got that far, which counts as gone. A written pid must be dead.
    private func processIsGoneOrNeverStarted(_ pidFile: URL) -> Bool {
        guard let text = try? String(contentsOf: pidFile, encoding: .utf8),
            let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines))
        else {
            return true
        }
        return kill(pid, 0) != 0 && errno == ESRCH
    }

    func testLauncherReadsTheAnswerAndEndsTheProcess() async throws {
        let pidFile = directory.appendingPathComponent("pid")
        let received = directory.appendingPathComponent("stdin")
        let argumentsFile = directory.appendingPathComponent("args")
        let path = try fake(
            """
            echo $$ > '\(pidFile.path)'
            printf '%s\\n' "$@" > '\(argumentsFile.path)'
            read a; read b
            printf '%s\\n%s\\n' "$a" "$b" > '\(received.path)'
            echo '{"type":"control_response","response":{"subtype":"success","request_id":"aism-init","response":{}}}'
            echo '\(Self.answer)'
            exec sleep 30
            """)
        let started = Date()
        let reading = await ClaudeUsageQuota.read(
            executablePath: path, environment: ["PATH": "/usr/bin:/bin"],
            workingDirectory: directory, timeout: 5)
        XCTAssertEqual(reading?.windows.map(\.usedPercent), [12, 63])
        XCTAssertLessThan(Date().timeIntervalSince(started), 4.5, "no wait for the child's own end")
        XCTAssertTrue(try processIsGone(pidFile), "Claude Code is always ended")
        XCTAssertEqual(
            try String(contentsOf: received, encoding: .utf8),
            String(decoding: ClaudeUsageQuota.requestLines(), as: UTF8.self))
        XCTAssertEqual(
            try String(contentsOf: argumentsFile, encoding: .utf8),
            ClaudeUsageQuota.arguments.joined(separator: "\n") + "\n")
    }

    func testLauncherTimesOutAndFailsClosed() async throws {
        let pidFile = directory.appendingPathComponent("pid")
        let path = try fake(
            """
            echo $$ > '\(pidFile.path)'
            exec sleep 30
            """)
        let started = Date()
        let reading = await ClaudeUsageQuota.read(
            executablePath: path, environment: ["PATH": "/usr/bin:/bin"],
            workingDirectory: directory, timeout: 0.5)
        XCTAssertNil(reading)
        XCTAssertLessThan(Date().timeIntervalSince(started), 4)
        XCTAssertTrue(processIsGoneOrNeverStarted(pidFile))
    }

    /// A probe that ends without answering fails closed, and the wait ends
    /// with its EOF instead of running into the full timeout.
    func testLauncherFailsClosedWhenTheProcessExitsWithoutAnAnswer() async throws {
        let path = try fake("exit 0")
        let started = Date()
        let reading = await ClaudeUsageQuota.read(
            executablePath: path, environment: ["PATH": "/usr/bin:/bin"],
            workingDirectory: directory, timeout: 5)
        XCTAssertNil(reading)
        XCTAssertLessThan(Date().timeIntervalSince(started), 4.5, "EOF ends the wait early")
    }

    /// Only unrelated lines before the answer: garbage, a notification and
    /// another request's response are skipped, a malformed answer line ends
    /// the read without a reading.
    func testLauncherSkipsUnrelatedLinesAndFailsClosedOnMalformedAnswers() async throws {
        let garbage = try fake(
            """
            read a; read b
            echo 'not json'
            echo '{"type":"system","subtype":"init"}'
            echo '\(Self.answer)'
            exec sleep 30
            """)
        let reading = await ClaudeUsageQuota.read(
            executablePath: garbage, environment: ["PATH": "/usr/bin:/bin"],
            workingDirectory: directory, timeout: 5)
        XCTAssertEqual(reading?.windows.map(\.usedPercent), [12, 63])

        let malformed = try fake(
            """
            read a; read b
            echo '{"type":"control_response","response":{"subtype":"success","request_id":"aism-usage","response":{"rate_limits_available":true,"rate_limits":{"five_hour":"broken"}}}}'
            exec sleep 30
            """)
        let started = Date()
        let nothing = await ClaudeUsageQuota.read(
            executablePath: malformed, environment: ["PATH": "/usr/bin:/bin"],
            workingDirectory: directory, timeout: 5)
        XCTAssertNil(nothing)
        // The malformed answer itself ends the read. Running into the 5 s
        // timeout would also yield nil, so only the elapsed time proves it.
        XCTAssertLessThan(Date().timeIntervalSince(started), 2, "the parser rejects the answer, no timeout")
    }
}
