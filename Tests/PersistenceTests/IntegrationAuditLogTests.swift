import XCTest
@testable import Persistence

final class IntegrationAuditLogTests: XCTestCase {

    var directory: URL!
    var log: IntegrationAuditLog!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-audit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        log = IntegrationAuditLog(url: directory.appendingPathComponent("integration-audit.json"))
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    private func record(_ offset: TimeInterval, outcome: String = "repaired")
        -> IntegrationRepairRecord
    {
        IntegrationRepairRecord(
            at: Date(timeIntervalSince1970: 1_000_000 + offset),
            previous: "brokenTarget.missing", outcome: outcome,
            backupFileName: "settings.backup-1.json", trigger: "launch")
    }

    func testEmptyForMissingFile() {
        XCTAssertEqual(log.read(), [])
    }

    func testAppendRoundTripsAndPreservesOrder() {
        XCTAssertTrue(log.append(record(0)))
        XCTAssertTrue(log.append(record(60, outcome: "unchanged")))
        let records = log.read()
        XCTAssertEqual(records.count, 2)
        XCTAssertEqual(records.map(\.outcome), ["repaired", "unchanged"])
        XCTAssertEqual(records[0].previous, "brokenTarget.missing")
    }

    func testFileIsOwnerOnly() throws {
        XCTAssertTrue(log.append(record(0)))
        let attributes = try FileManager.default.attributesOfItem(atPath: log.url.path)
        XCTAssertEqual(attributes[.posixPermissions] as? NSNumber, 0o600)
    }

    func testKeepsOnlyTheNewestRecords() {
        for index in 0..<(IntegrationAuditLog.maxRecords + 5) {
            XCTAssertTrue(log.append(record(TimeInterval(index))))
        }
        let records = log.read()
        XCTAssertEqual(records.count, IntegrationAuditLog.maxRecords)
        XCTAssertEqual(records.first?.at, Date(timeIntervalSince1970: 1_000_005))
    }

    func testUnreadableFileReadsAsEmptyInsteadOfThrowing() throws {
        try Data("not json".utf8).write(to: log.url)
        XCTAssertEqual(log.read(), [])
        // and appending still succeeds by replacing the unusable content
        XCTAssertTrue(log.append(record(0)))
        XCTAssertEqual(log.read().count, 1)
    }

    func testRemoveAllIsIdempotent() throws {
        XCTAssertTrue(log.append(record(0)))
        try log.removeAll()
        XCTAssertFalse(FileManager.default.fileExists(atPath: log.url.path))
        try log.removeAll()
    }
}
