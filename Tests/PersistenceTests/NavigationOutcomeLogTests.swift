import XCTest
@testable import Persistence

final class NavigationOutcomeLogTests: XCTestCase {
    private var directory: URL!
    private var log: NavigationOutcomeLog!
    private let base = Date(timeIntervalSince1970: 1_900_000_000)

    override func setUpWithError() throws {
        directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("aism-nav-log-\(UUID().uuidString)")
        log = NavigationOutcomeLog(
            url: directory.appendingPathComponent("navigation-outcomes.json"))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func record(
        _ outcome: NavigationOutcomeKind,
        _ failure: NavigationFailureClass = .noFailure,
        latency: Int = 120,
        offset: TimeInterval = 0
    ) -> NavigationOutcomeRecord {
        NavigationOutcomeRecord(
            at: base.addingTimeInterval(offset),
            host: "com.apple.Terminal",
            channel: "accessibility",
            outcome: outcome,
            failureClass: failure,
            latencyMillis: latency)
    }

    func testAppendAndReadRoundTrips() {
        XCTAssertTrue(log.append(record(.verified)))
        XCTAssertTrue(log.append(record(.failed, .wrongWindowInFront)))

        let records = log.read()
        XCTAssertEqual(records.count, 2)
        XCTAssertEqual(records[1].failureClass, .wrongWindowInFront)
    }

    /// Refusals are the case users complain about, so they must not be the case
    /// the log is silent about.
    func testRefusalsAreRetainedNotDropped() {
        log.append(record(.refused, .ambiguous))

        XCTAssertEqual(log.read().count, 1)
        XCTAssertEqual(log.summary().refused, 1)
    }

    func testStaysBounded() {
        for index in 0..<(NavigationOutcomeLog.maxRecords + 50) {
            log.append(record(.verified, offset: Double(index)))
        }

        let records = log.read()
        XCTAssertEqual(records.count, NavigationOutcomeLog.maxRecords)
        XCTAssertEqual(
            records.last?.at,
            base.addingTimeInterval(
                Double(NavigationOutcomeLog.maxRecords + 49)), "the newest survive")
    }

    func testFileIsOwnerReadableOnly() throws {
        log.append(record(.verified))

        let attributes = try FileManager.default.attributesOfItem(atPath: log.url.path)
        XCTAssertEqual(attributes[.posixPermissions] as? NSNumber, 0o600)
        let directoryAttributes = try FileManager.default
            .attributesOfItem(atPath: directory.path)
        XCTAssertEqual(directoryAttributes[.posixPermissions] as? NSNumber, 0o700)
    }

    /// The record type must be structurally unable to carry content. Every
    /// String it has is either a bundle identifier or a fixed channel name.
    func testRecordHasNoFieldThatCouldCarryContent() {
        let mirror = Mirror(reflecting: record(.verified))
        let stringProperties = mirror.children.compactMap { child -> String? in
            child.value is String ? child.label : nil
        }

        XCTAssertEqual(
            Set(stringProperties), ["host", "channel"],
            "a new free-text field would let a window title leak in")
    }

    func testWrittenFileContainsNoPathsOrTitles() throws {
        log.append(record(.failed, .wrongWindowInFront))

        let text = try String(contentsOf: log.url, encoding: .utf8)
        XCTAssertFalse(text.contains("/"), "no path separator may ever appear")
        XCTAssertFalse(text.lowercased().contains("session"))
    }

    // MARK: Summary

    func testSummaryCountsAndRanksCauses() {
        log.append(record(.verified, latency: 100))
        log.append(record(.verified, latency: 300, offset: 1))
        log.append(record(.failed, .wrongWindowInFront, latency: 500, offset: 2))
        log.append(record(.refused, .ambiguous, latency: 0, offset: 3))
        log.append(record(.refused, .ambiguous, latency: 0, offset: 4))

        let summary = log.summary()

        XCTAssertEqual(summary.attempts, 5)
        XCTAssertEqual(summary.verified, 2)
        XCTAssertEqual(summary.failed, 1)
        XCTAssertEqual(summary.refused, 2)
        XCTAssertEqual(summary.byFailureClass[.ambiguous], 2)
        XCTAssertEqual(summary.byFailureClass[.noFailure], nil, "success is not a cause")
        XCTAssertEqual(summary.lastAttemptAt, base.addingTimeInterval(4))
        // Refusals never started, so their zero latency must not drag the median.
        XCTAssertEqual(summary.medianLatencyMillis, 300)
    }

    func testEmptyLogSummarisesToZero() {
        let summary = log.summary()

        XCTAssertEqual(summary.attempts, 0)
        XCTAssertEqual(summary.verifiedShare, 0)
        XCTAssertNil(summary.medianLatencyMillis)
    }

    func testFailureClassesSplitRefusalsFromFailures() {
        XCTAssertTrue(NavigationFailureClass.ambiguous.isRefusal)
        XCTAssertTrue(NavigationFailureClass.accessibilityDenied.isRefusal)
        XCTAssertFalse(NavigationFailureClass.wrongWindowInFront.isRefusal)
        XCTAssertFalse(NavigationFailureClass.noFailure.isRefusal)
    }
}
