import DomainCore
import XCTest

@testable import SessionSourceKit

/// A window never outlives the line that carried it: a later line holding only
/// one window must not drag an older line's other window forward with its
/// fresher time (a primary window from before a sign-in would pass the
/// post-sign-in freshness gate).
final class CodexQuotaSingleLineWindowsTests: XCTestCase {
    func testASecondaryOnlyLineNeverCarriesAnOlderPrimaryWindow() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-codex-fold-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let directory = home.appendingPathComponent(".codex/sessions/2026/10/01")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        func line(_ time: String, primary: String, secondary: String) -> String {
            #"{"timestamp":"\#(time)","type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":{"limit_id":"codex","primary":\#(primary),"secondary":\#(secondary),"credits":{"has_credits":false},"plan_type":"pro"}}}"#
        }
        let lines = [
            line(
                "2026-10-01T10:30:00.000Z",
                primary: #"{"used_percent":86.0,"window_minutes":300,"resets_at":1790859052}"#,
                secondary: "null"),
            line(
                "2026-10-01T10:50:00.000Z",
                primary: "null",
                secondary: #"{"used_percent":60.0,"window_minutes":10080,"resets_at":1791289826}"#),
        ]
        let url = directory.appendingPathComponent("rollout-a.jsonl")
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: url)

        let now = Date(timeIntervalSince1970: 1_790_852_000)
        let latest = try XCTUnwrap(CodexQuotaFile.report(home: home, now: now).windows)
        XCTAssertEqual(latest.windows.map(\.windowMinutes), [10_080])
        let written = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-01T10:50:00Z"))
        XCTAssertEqual(
            latest.observedAt.timeIntervalSince1970, written.timeIntervalSince1970, accuracy: 1)
    }
}
