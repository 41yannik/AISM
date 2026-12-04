import DomainCore
import Foundation
import SQLite3
import XCTest
@testable import SessionSourceKit

final class OpenCodeLocalSourceTests: XCTestCase {

    private var tempHome: URL!
    private let now = Date(timeIntervalSince1970: 1_785_067_200)

    override func setUpWithError() throws {
        tempHome = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-opencode-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempHome, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempHome)
    }

    private func createDatabase(for member: OpenCodeFamilyMember, statements: [String]) throws {
        let url = OpenCodeSessionLabelReader.databaseURL(home: tempHome, member: member)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        for sql in statements {
            XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK, sql)
        }
    }

    func testScansOpenCodeAndMiMoSessionsFilteringChildrenAndArchivedRows() throws {
        let nowMs = Int64(now.timeIntervalSince1970 * 1_000)
        let recentMs = nowMs - 30_000
        let childMs = nowMs - 5_000
        let staleMs = nowMs - 3_600_000

        for member in AIProviderCatalog.openCodeFamily {
            try createDatabase(
                for: member,
                statements: [
                    """
                    CREATE TABLE session (
                        id TEXT PRIMARY KEY,
                        directory TEXT,
                        parent_id TEXT,
                        title TEXT,
                        time_created INTEGER,
                        time_updated INTEGER,
                        time_archived INTEGER
                    );
                    """,
                    """
                    CREATE TABLE message (
                        id TEXT PRIMARY KEY,
                        session_id TEXT,
                        time_created INTEGER,
                        time_updated INTEGER,
                        data TEXT
                    );
                    """,
                    "INSERT INTO session VALUES ('root-1', '/Users/dev/app', NULL, 'PRIVATE_TITLE', \(recentMs - 10_000), \(recentMs), NULL);",
                    "INSERT INTO session VALUES ('child-1', '/Users/dev/app', 'root-1', 'PRIVATE_CHILD', \(childMs - 1_000), \(childMs), NULL);",
                    "INSERT INTO session VALUES ('archived-1', '/Users/dev/app', NULL, 'OLD', \(recentMs), \(recentMs), \(recentMs));",
                    "INSERT INTO session VALUES ('stale-1', '/Users/dev/app', NULL, 'STALE', \(staleMs), \(staleMs), NULL);",
                    "INSERT INTO session VALUES ('../escape', '/Users/dev/app', NULL, 'BAD', \(recentMs), \(recentMs), NULL);",
                    """
                    INSERT INTO message VALUES (
                        'm1', 'root-1', \(recentMs), \(recentMs),
                        '{"role":"assistant","modelID":"glm-5.3","text":"PRIVATE_BODY_CANARY","tokens":{"input":1200,"output":300,"cache":{"read":150,"write":25}}}'
                    );
                    """,
                    """
                    INSERT INTO message VALUES (
                        'm2', 'root-1', \(recentMs + 1000), \(recentMs + 1000),
                        '{"role":"assistant","modelID":"glm-5.3","tokens":{"input":800,"output":200,"cache":{"read":50,"write":0}}}'
                    );
                    """,
                    """
                    INSERT INTO message VALUES (
                        'm3', 'root-1', \(recentMs + 2000), \(recentMs + 2000),
                        '{"role":"user","text":"PRIVATE_PROMPT_CANARY"}'
                    );
                    """,
                ])

            let source = OpenCodeLocalSource(member: member, home: tempHome)
            let scan = source.scan(now: now)
            XCTAssertTrue(scan.rosterReadable, member.providerID)
            XCTAssertEqual(scan.sessions.map(\.key.providerSessionID), ["root-1"], member.providerID)
            XCTAssertEqual(scan.sessions.first?.cwd, "/Users/dev/app")
            XCTAssertEqual(
                scan.sessions.first?.backgroundActivityAt,
                Date(timeIntervalSince1970: Double(childMs) / 1_000))
            XCTAssertEqual(
                scan.excludedSessions,
                [SessionKey(provider: member.providerID, providerSessionID: "child-1")])
            XCTAssertEqual(scan.diagnostics.subagentsExcluded, 1)

            let usage = source.scanUsage(now: now, previous: .empty)
            XCTAssertTrue(usage.sourceReadable)
            let sample = try XCTUnwrap(usage.samples["\(member.providerID)#root-1"])
            XCTAssertEqual(sample.scope, .providerSessionTotal)
            XCTAssertEqual(
                sample.totalsByModel["glm-5.3"],
                UsageTokenTotals(
                    inputTokens: 2_000, outputTokens: 500,
                    cacheReadTokens: 200, cacheWriteTokens: 25))

            let dumped = String(reflecting: scan) + String(reflecting: usage)
            for canary in ["PRIVATE_TITLE", "PRIVATE_CHILD", "PRIVATE_BODY_CANARY", "PRIVATE_PROMPT_CANARY"] {
                XCTAssertFalse(dumped.contains(canary), canary)
            }
        }
    }

    func testMissingDatabaseReportsUnreadable() {
        let source = OpenCodeLocalSource(home: tempHome)
        XCTAssertFalse(source.scan(now: now).rosterReadable)
        XCTAssertFalse(source.scanUsage(now: now, previous: .empty).sourceReadable)
    }
}
