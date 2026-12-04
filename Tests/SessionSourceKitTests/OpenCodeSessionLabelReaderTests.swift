import XCTest
import DomainCore
@testable import SessionSourceKit
import SQLite3

final class OpenCodeSessionLabelReaderTests: XCTestCase {
    private var directory: URL!

    /// The Swift SDK module does not expose `SQLITE_TRANSIENT`.
    private static let transientDestructor = unsafeBitCast(
        OpaquePointer(bitPattern: -1), to: sqlite3_destructor_type.self)

    override func setUpWithError() throws {
        try super.setUpWithError()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("opencode-label-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
        try super.tearDownWithError()
    }

    /// Creates a minimal database with the observed `session` columns the
    /// reader selects. Only the columns under test exist; the reader must not
    /// depend on the full observed schema.
    private func makeDatabase(
        rows: [(id: String, title: String?, timeUpdated: Int64?)]
    ) throws -> URL {
        let url = directory.appendingPathComponent("opencode.db")
        var db: OpaquePointer?
        guard sqlite3_open(url.path, &db) == SQLITE_OK, let db else {
            XCTFail("test database could not be created")
            throw XCTSkip("sqlite unavailable in test environment")
        }
        defer { sqlite3_close(db) }
        guard
            sqlite3_exec(
                db,
                "CREATE TABLE session (id TEXT PRIMARY KEY, title TEXT, time_updated INTEGER)",
                nil, nil, nil) == SQLITE_OK
        else {
            XCTFail("test schema could not be created")
            throw XCTSkip("sqlite unavailable in test environment")
        }
        for row in rows {
            var statement: OpaquePointer?
            guard
                sqlite3_prepare_v2(
                    db, "INSERT INTO session (id, title, time_updated) VALUES (?, ?, ?)",
                    -1, &statement, nil) == SQLITE_OK, let statement
            else {
                XCTFail("test insert could not be prepared")
                throw XCTSkip("sqlite unavailable in test environment")
            }
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_text(statement, 1, row.id, -1, Self.transientDestructor)
            if let title = row.title {
                sqlite3_bind_text(statement, 2, title, -1, Self.transientDestructor)
            } else {
                sqlite3_bind_null(statement, 2)
            }
            if let timeUpdated = row.timeUpdated {
                sqlite3_bind_int64(statement, 3, timeUpdated)
            } else {
                sqlite3_bind_null(statement, 3)
            }
            XCTAssertEqual(sqlite3_step(statement), SQLITE_DONE)
        }
        return url
    }

    func testResolvesSanitizedTitleAndObservationStamp() throws {
        let url = try makeDatabase(rows: [
            ("ses_abc123", "Fix the provider catalog", 1_787_923_493_667)
        ])
        let label = try XCTUnwrap(
            OpenCodeSessionLabelReader.read(databaseURL: url, sessionID: "ses_abc123"))
        XCTAssertEqual(label.text, "Fix the provider catalog")
        XCTAssertEqual(label.source, .opencodeSessionTitle)
        XCTAssertEqual(
            label.observedAt?.timeIntervalSince1970 ?? -1,
            1_787_923_493.667,
            accuracy: 0.001)
    }

    func testMissingSessionReturnsNil() throws {
        let url = try makeDatabase(rows: [
            ("ses_other", "Unrelated session", 1)
        ])
        XCTAssertNil(OpenCodeSessionLabelReader.read(databaseURL: url, sessionID: "ses_missing"))
    }

    func testOversizedTitleIsDroppedEntirely() throws {
        let long = String(repeating: "x", count: SessionDisplayLabelSanitizer.maxLength + 1)
        let url = try makeDatabase(rows: [("ses_long", long, 1)])
        XCTAssertNil(OpenCodeSessionLabelReader.read(databaseURL: url, sessionID: "ses_long"))
    }

    func testEmptyAndNullTitlesReturnNil() throws {
        let url = try makeDatabase(rows: [
            ("ses_empty", "   ", 1),
            ("ses_null", nil, 1),
        ])
        XCTAssertNil(OpenCodeSessionLabelReader.read(databaseURL: url, sessionID: "ses_empty"))
        XCTAssertNil(OpenCodeSessionLabelReader.read(databaseURL: url, sessionID: "ses_null"))
    }

    func testMissingDatabaseReturnsNil() throws {
        let url = directory.appendingPathComponent("does-not-exist.db")
        XCTAssertNil(OpenCodeSessionLabelReader.read(databaseURL: url, sessionID: "ses_abc"))
    }

    func testDatabaseURLOnHome() {
        let home = URL(fileURLWithPath: "/Users/dev")
        XCTAssertEqual(
            OpenCodeSessionLabelReader.databaseURL(home: home).path,
            "/Users/dev/.local/share/opencode/opencode.db")
        let mimo = try? XCTUnwrap(AIProviderCatalog.openCodeFamilyMember("mimo-code"))
        XCTAssertEqual(
            mimo.map { OpenCodeSessionLabelReader.databaseURL(home: home, member: $0).path },
            "/Users/dev/.local/share/mimocode/mimocode.db")
    }
}
