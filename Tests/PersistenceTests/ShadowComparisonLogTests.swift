import XCTest
import DomainCore
@testable import Persistence

final class ShadowComparisonLogTests: XCTestCase {
    private var directory: URL!
    private var log: ShadowComparisonLog!
    private let day: TimeInterval = 86_400

    override func setUpWithError() throws {
        directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("aism-shadow-\(UUID().uuidString)")
        log = ShadowComparisonLog(
            url: directory.appendingPathComponent("fusion-shadow.json"))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func clean(_ sessions: Int = 3) -> ShadowFusionDiagnostics {
        ShadowFusionDiagnostics(comparedSessions: sessions)
    }

    private func differing(activity: Int = 1) -> ShadowFusionDiagnostics {
        ShadowFusionDiagnostics(comparedSessions: 3, activityDifferences: activity)
    }

    /// Without a marker for a clean day an empty log is indistinguishable from
    /// "the app never ran", and conflict-free days cannot be counted at all.
    func testCleanDayLeavesExactlyOneMarker() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        for minute in 0..<5 {
            log.append(clean(), at: start.addingTimeInterval(TimeInterval(minute) * 60))
        }

        let records = log.read()
        XCTAssertEqual(records.count, 1)
        XCTAssertFalse(records[0].hasDifference)
    }

    func testCleanSamplesKeepFirstMarkerAndPreserveLaterConflict() throws {
        let start = Calendar.current.startOfDay(for: Date()).addingTimeInterval(3600)
        XCTAssertTrue(log.append(clean(), at: start))
        let original = try Data(contentsOf: log.url)
        XCTAssertTrue(log.append(clean(8), at: start.addingTimeInterval(30)))
        XCTAssertEqual(try Data(contentsOf: log.url), original)
        XCTAssertTrue(log.append(differing(), at: start.addingTimeInterval(60)))
        XCTAssertTrue(log.append(clean(), at: start.addingTimeInterval(90)))
        XCTAssertEqual(log.read().map(\.hasDifference), [false, true])
        let tomorrow = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 1, to: start))
        XCTAssertTrue(log.append(clean(), at: tomorrow))
        XCTAssertEqual(log.read().map(\.hasDifference), [false, true, false])
    }

    func testNothingComparedIsNotACleanDay() {
        log.append(ShadowFusionDiagnostics(comparedSessions: 0))

        XCTAssertTrue(log.read().isEmpty)
    }

    func testDifferencesAreStillRecordedAndDeduplicated() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        log.append(differing(), at: start)
        log.append(differing(), at: start.addingTimeInterval(60))
        log.append(differing(activity: 2), at: start.addingTimeInterval(120))

        XCTAssertEqual(log.read().count, 2)
    }

    func testStaysBounded() {
        var stamp = Date(timeIntervalSince1970: 1_800_000_000)
        for index in 0..<(ShadowComparisonLog.maxRecords + 40) {
            log.append(differing(activity: index % 7 + 1), at: stamp)
            stamp = stamp.addingTimeInterval(60)
        }

        XCTAssertEqual(log.read().count, ShadowComparisonLog.maxRecords)
    }

    // MARK: Rollout summary

    func testConsecutiveCleanDaysMeetTheRequirement() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        for back in 0..<7 {
            log.append(clean(), at: now.addingTimeInterval(-Double(back) * day))
        }

        let summary = log.summary(now: now)

        XCTAssertEqual(summary.conflictFreeDays, 7)
        XCTAssertTrue(summary.meetsRequirement)
        XCTAssertNil(summary.lastDifferenceAt)
    }

    func testAnActivityDifferenceBreaksTheStreak() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        for back in 0..<7 {
            log.append(
                back == 3 ? differing() : clean(),
                at: now.addingTimeInterval(-Double(back) * day))
        }

        let summary = log.summary(now: now)

        XCTAssertEqual(summary.conflictFreeDays, 3)
        XCTAssertFalse(summary.meetsRequirement)
        XCTAssertNotNil(summary.lastDifferenceAt)
    }

    /// After the V3 heartbeat fix the projections differ in confidence during
    /// long turns BY DESIGN. Letting that block the rollout would make the gate
    /// permanently unreachable.
    func testConfidenceOnlyDifferencesDoNotBlockTheRollout() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        for back in 0..<7 {
            log.append(
                ShadowFusionDiagnostics(comparedSessions: 3, confidenceDifferences: 2),
                at: now.addingTimeInterval(-Double(back) * day))
        }

        let summary = log.summary(now: now)

        XCTAssertEqual(summary.conflictFreeDays, 7)
        XCTAssertTrue(summary.meetsRequirement)
        XCTAssertEqual(summary.confidenceDifferences, 14)
    }

    func testAnUnobservedDayIsNotCountedAsClean() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        for back in [0, 1, 3, 4] {
            log.append(clean(), at: now.addingTimeInterval(-Double(back) * day))
        }

        XCTAssertEqual(log.summary(now: now).conflictFreeDays, 2)
    }

    func testEmptyLogReportsZeroDays() {
        let summary = log.summary(now: Date(timeIntervalSince1970: 1_800_000_000))

        XCTAssertEqual(summary.records, 0)
        XCTAssertEqual(summary.conflictFreeDays, 0)
        XCTAssertFalse(summary.meetsRequirement)
    }
}
