import XCTest
@testable import SessionSourceKit

final class AntigravityUsageQuotaTests: XCTestCase {
    /// Shape agy 1.5.17 answered with on 2026-11-25, texts shortened.
    private func answer(_ buckets: String, status: String = "SUCCESS", name: String = "usage") -> Data {
        Data(
            #"{"conversation_id":"","status":"\#(status)","num_turns":0,"command":{"name":"\#(name)","data":{"groups":[{"name":"g","buckets":[\#(buckets)]}]}}}"#
                .utf8)
    }

    private func bucket(_ window: String, _ left: String, reset: String = #""2026-12-01T08:46:43Z""#) -> String {
        #"{"id":"x","window":"\#(window)","remaining_fraction":\#(left),"reset_time":\#(reset)}"#
    }

    func testTheGroupWithTheLeastLeftWinsPerWindow() throws {
        let windows = try XCTUnwrap(
            AntigravityUsageQuota.parse(
                output: answer(
                    [bucket("weekly", "0.75"), bucket("5h", "1"), bucket("weekly", "0.5"), bucket("5h", "0.9")]
                        .joined(separator: ","))))
        XCTAssertEqual(windows.map(\.windowMinutes), [300, 10_080])
        XCTAssertEqual(windows[0].usedPercent, 10, accuracy: 0.001)
        XCTAssertEqual(windows[1].usedPercent, 50, accuracy: 0.001)
        XCTAssertEqual(windows[1].resetsAt, ClaudeUsageQuota.parseDate("2026-12-01T08:46:43Z"))
    }

    func testAnythingDoubtfulIsNoValue() {
        for body in [
            answer(bucket("5h", "0.5"), status: "ERROR"),
            answer(bucket("5h", "0.5"), name: "help"),
            answer(bucket("monthly", "0.5")),
            answer(bucket("5h", "true")),
            answer(bucket("5h", "1.5")),
            answer(bucket("5h", "0.5", reset: #""soon""#)),
            answer(bucket("5h", "0.5") + "," + bucket("weekly", #""x""#)),
            answer(""),
            Data("Authentication required".utf8),
        ] {
            XCTAssertNil(AntigravityUsageQuota.parse(output: body), String(decoding: body, as: UTF8.self))
        }
    }

    /// The status line names its buckets `gemini-weekly`, `3p-5h`. Their
    /// length is in the id; a weekly limit close to its reset stays weekly.
    func testAStatusLineBucketKeepsTheLengthItsIdStates() throws {
        let now = Date(timeIntervalSince1970: 1_795_600_000)
        let soon = ISO8601DateFormatter().string(from: now.addingTimeInterval(3_600))
        let snapshot = try XCTUnwrap(
            AntigravityQuotaFile.snapshot(
                fromStatusLineJSON: [
                    "quota": [
                        "gemini-weekly": ["remaining_fraction": 0.5, "reset_time": soon],
                        "3p-5h": ["remaining_fraction": 0.9, "reset_time": soon],
                    ]
                ], now: now))
        XCTAssertEqual(snapshot.windows.map(\.minutes), [300, 10_080])
        XCTAssertEqual(snapshot.windows[0].usedPercent, 10, accuracy: 0.001)
    }
}
