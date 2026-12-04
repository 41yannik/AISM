import DomainCore
import Foundation
import XCTest
@testable import SessionSourceKit

final class KimiUsageTests: XCTestCase {

    private let home = URL(fileURLWithPath: "/fake/home")
    private let now = Date(timeIntervalSince1970: 1_785_067_200)
    private var fs: FakeFileSystem!

    override func setUp() {
        fs = FakeFileSystem()
        fs.addDirectory(home.appendingPathComponent(".kimi-code"))
    }

    func testKimiCodeLocalSourceConformsToUsageReportingAndFoldsUsageRecords() throws {
        let sessionDir = "/fake/home/.kimi-code/sessions/wd_1/session_abc"
        let stateURL = URL(fileURLWithPath: sessionDir).appendingPathComponent("state.json")
        let wireURL = KimiCodeLocalSource.wireURL(sessionDir: sessionDir)

        fs.addJSONL(
            home.appendingPathComponent(".kimi-code/session_index.jsonl"),
            lines: [
                ["sessionId": "session_abc", "sessionDir": sessionDir, "workDir": "/Users/dev/app"]
            ])
        fs.addFile(stateURL, json: ["status": "running"], modifiedAt: now.addingTimeInterval(-10))
        fs.addJSONL(
            wireURL,
            lines: [
                ["type": "turn.prompt", "time": 1_785_067_100_000, "action": "PRIVATE_ACTION"]
            ],
            modifiedAt: now.addingTimeInterval(-10))

        let source = KimiCodeLocalSource(
            home: home,
            fileSystem: fs.system,
            processLocator: FakeOpenSessionProcessLocator(locations: [:]))

        // First scan establishes byte offset (no backfill).
        let first = source.scanUsage(now: now, previous: .empty)
        XCTAssertTrue(first.sourceReadable)
        XCTAssertTrue(first.samples.isEmpty)
        let ledger = UsageLedger(entries: first.accumulators)

        // Append two usage.record lines.
        let initialData = fs.contents(of: wireURL) ?? Data()
        let appendedLines: [[String: Any]] = [
            [
                "type": "usage.record",
                "time": 1_785_067_180_000,
                "model": "kimi-k2.5",
                "usage": [
                    "input_tokens": 1_000,
                    "output_tokens": 250,
                    "cache_read_input_tokens": 100,
                    "cache_creation_input_tokens": 20,
                ],
                "action": "PRIVATE_CANARY",
            ],
            [
                "type": "usage.record",
                "time": 1_785_067_190_000,
                "model": "kimi-k2.5",
                "usage": [
                    "input_tokens": 500,
                    "output_tokens": 100,
                ],
            ],
        ]
        var updated = initialData
        for line in appendedLines {
            updated.append(try JSONSerialization.data(withJSONObject: line))
            updated.append(0x0A)
        }
        fs.addFile(wireURL, updated, modifiedAt: now)

        let second = source.scanUsage(now: now, previous: ledger)
        let sample = try XCTUnwrap(second.samples["kimi-code#session_abc"])
        XCTAssertEqual(sample.scope, .sinceObservationStart)
        XCTAssertEqual(
            sample.totalsByModel["kimi-k2.5"],
            UsageTokenTotals(
                inputTokens: 1_500, outputTokens: 350,
                cacheReadTokens: 100, cacheWriteTokens: 20))
        XCTAssertFalse(String(reflecting: second).contains("PRIVATE_CANARY"))
        XCTAssertFalse(String(reflecting: second).contains("PRIVATE_ACTION"))
    }
}
