import Foundation
import XCTest

@testable import SessionSourceKit

/// Review follow-ups for the Antigravity local source and quota bridge: a
/// pending question never reads as a running tool, and a model-family quota
/// bucket never gets an invented window length.
final class AntigravityPendingQuestionTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_785_067_200)  // 2026-07-26T12:00:00Z

    func testAPendingQuestionToolCallClaimsNoRunningTool() {
        for tool in ["ask_question", "notify_user", "swarm_wait"] {
            let line =
                #"{"step_index":3,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-07-26T11:59:00Z","tool_calls":[{"name":"\#(tool)","args":{}}]}"#
                + "\n"
            let result = AntigravityLocalSource.classify(
                tail: Data(line.utf8), startsAtFileStart: true, now: now)
            XCTAssertEqual(result.outcome.signal?.phase, .indeterminate, tool)
        }
        let running =
            #"{"step_index":4,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-07-26T11:59:00Z","tool_calls":[{"name":"run_command","args":{}}]}"#
            + "\n"
        let result = AntigravityLocalSource.classify(
            tail: Data(running.utf8), startsAtFileStart: true, now: now)
        XCTAssertEqual(result.outcome.signal?.phase, .toolRunning)
    }

    func testAModelBucketTakesItsWindowOnlyFromTheStatedResetTime() throws {
        let json: [String: Any] = [
            "quota": [
                // Resets in 3 hours: the 5-hour period contains it.
                "gemini_pro": [
                    "remaining_fraction": 0.5, "reset_time": "2026-07-26T15:00:00Z",
                ],
                // Resets in 6 days: it cannot be a 5-hour window.
                "claude": [
                    "remaining_fraction": 0.2, "reset_time": "2026-08-01T12:00:00Z",
                ],
                // No reset time: nothing states a length, so no window.
                "gemini_flash": ["remaining_fraction": 0.1],
            ]
        ]
        let snapshot = try XCTUnwrap(
            AntigravityQuotaFile.snapshot(fromStatusLineJSON: json, now: now))
        let minutes = snapshot.windows.map(\.minutes).sorted()
        XCTAssertEqual(minutes, [300, 10_080])
        XCTAssertEqual(snapshot.windows.first { $0.minutes == 300 }?.usedPercent ?? -1, 50, accuracy: 0.001)
        XCTAssertEqual(snapshot.windows.first { $0.minutes == 10_080 }?.usedPercent ?? -1, 80, accuracy: 0.001)

        let noReset: [String: Any] = ["quota": ["claude": ["remaining_fraction": 0.3]]]
        XCTAssertNil(AntigravityQuotaFile.snapshot(fromStatusLineJSON: noReset, now: now))
    }
}
