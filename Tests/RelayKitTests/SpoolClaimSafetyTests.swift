import XCTest
@testable import RelayKit

/// The spool is the last line of defence for events that arrived while the app
/// could not take them. It is therefore the one place that must not lose data
/// quietly.
///
/// `claimForDraining` recovers a `.draining` file left behind by a crash by
/// merging it with the current spool. The delete of the current spool sat
/// *outside* the branch that did the merging, so a merge that never happened
/// still deleted the source.
final class SpoolClaimSafetyTests: XCTestCase {

    private var directory: URL!
    private var config: EventSpool.Config!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-spool-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        config = EventSpool.Config(
            url: directory.appendingPathComponent("spool.ndjson"))
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    private func writeSpool(_ lines: [String]) throws {
        try Data(lines.map { $0 + "\n" }.joined().utf8).write(to: config.url)
    }

    func testClaimKeepsTheSpoolWhenTheOrphanCannotBeRead() throws {
        try writeSpool(["{\"eventID\":\"a\"}", "{\"eventID\":\"b\"}"])
        let before = try Data(contentsOf: config.url)
        // A `.draining` path that exists but yields no data. A directory is the
        // deterministic way to produce that: it exists, so the recovery branch
        // is taken, and reading it as Data fails.
        try FileManager.default.createDirectory(
            at: config.drainingURL, withIntermediateDirectories: false)

        _ = EventSpool.claimForDraining(config)

        XCTAssertTrue(
            FileManager.default.fileExists(atPath: config.url.path),
            "the spool was deleted although nothing was merged into the orphan")
        XCTAssertEqual(
            try Data(contentsOf: config.url), before,
            "the spool must be untouched when the merge could not happen")
    }

    func testSuccessfulRecoveryStillMergesAndConsumesTheSpool() throws {
        try writeSpool(["{\"eventID\":\"new\"}"])
        try Data("{\"eventID\":\"orphan\"}\n".utf8).write(to: config.drainingURL)

        let claimed = try XCTUnwrap(EventSpool.claimForDraining(config))
        let text = String(decoding: claimed, as: UTF8.self)

        XCTAssertTrue(text.contains("orphan"), "the crashed run's events survive")
        XCTAssertTrue(text.contains("new"), "the current spool's events survive")
        XCTAssertLessThan(
            text.range(of: "orphan")!.lowerBound,
            text.range(of: "new")!.lowerBound,
            "the older events stay first")
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: config.url.path),
            "a successful merge does consume the spool")
    }

    func testPlainClaimWithoutAnOrphanIsUnchanged() throws {
        try writeSpool(["{\"eventID\":\"a\"}"])

        let claimed = try XCTUnwrap(EventSpool.claimForDraining(config))

        XCTAssertTrue(String(decoding: claimed, as: UTF8.self).contains("a"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: config.url.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: config.drainingURL.path))
    }

    func testClaimOnAnEmptyDirectoryReturnsNil() {
        XCTAssertNil(EventSpool.claimForDraining(config))
    }

    /// After a successful recovery the merged file must still be owner-only:
    /// it holds the same event metadata the spool did.
    func testRecoveredFileStaysOwnerOnly() throws {
        try writeSpool(["{\"eventID\":\"new\"}"])
        try Data("{\"eventID\":\"orphan\"}\n".utf8).write(to: config.drainingURL)

        _ = EventSpool.claimForDraining(config)

        let mode =
            try FileManager.default
            .attributesOfItem(atPath: config.drainingURL.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.int16Value, 0o600)
    }
}
