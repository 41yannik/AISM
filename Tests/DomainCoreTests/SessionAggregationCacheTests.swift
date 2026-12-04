import XCTest
@testable import DomainCore

/// A cache that returns a stale answer is worse than no cache: it makes the
/// UI show something that is no longer true. These tests pin every way the
/// session table can change.
final class SessionAggregationCacheTests: XCTestCase {

    private let base = Date(timeIntervalSince1970: 1_000_000)

    private func record(_ id: String, parent: String? = nil) -> SessionRecordV3 {
        let key = SessionKey(provider: "claude-code", providerSessionID: id)
        var metadata = MetadataEvidence(
            cwd: "/tmp/p", tty: nil, parentPID: nil, processTree: [],
            lastObservedAt: base, closedAt: nil)
        metadata.parentSessionID = parent
        return SessionRecordV2(
            identity: SessionIdentity(key: key, process: nil),
            evidence: SessionEvidence(
                providerStatus: nil,
                liveness: LivenessEvidence(assessment: .live, source: .hook, observedAt: base),
                attention: nil, windowBinding: nil, metadata: metadata),
            history: BoundedEventHistory(entries: []))
    }

    private func state(_ ids: [String], sequence: UInt64) -> MonitorState {
        var state = MonitorState.empty
        for id in ids {
            state.sessions["claude-code#\(id)"] = record(id)
        }
        state.appliedSequence = sequence
        return state
    }

    func testFirstReadIsAMiss() {
        let cache = SessionAggregationCache()

        _ = cache.records(for: state(["a"], sequence: 1))

        XCTAssertEqual(cache.misses, 1)
        XCTAssertEqual(cache.hits, 0)
    }

    /// The idle display tick: same state, once a second, forever.
    func testRepeatedReadsOfTheSameStateHit() {
        let cache = SessionAggregationCache()
        let snapshot = state(["a", "b"], sequence: 4)

        for _ in 0..<10 { _ = cache.records(for: snapshot) }

        XCTAssertEqual(cache.misses, 1)
        XCTAssertEqual(cache.hits, 9)
        XCTAssertEqual(cache.hitRate, 0.9, accuracy: 0.0001)
    }

    func testANewEventInvalidates() {
        let cache = SessionAggregationCache()
        _ = cache.records(for: state(["a"], sequence: 1))

        let updated = cache.records(for: state(["a", "b"], sequence: 2))

        XCTAssertEqual(updated.count, 2)
        XCTAssertEqual(cache.misses, 2)
    }

    /// Retention removes records WITHOUT applying an event, so the apply
    /// counter alone would hand out a record that no longer exists. This is
    /// the case the session count is in the key for.
    func testAPurgeWithoutANewEventInvalidates() {
        let cache = SessionAggregationCache()
        _ = cache.records(for: state(["a", "b"], sequence: 7))

        let afterPurge = cache.records(for: state(["a"], sequence: 7))

        XCTAssertEqual(afterPurge.count, 1)
        XCTAssertEqual(cache.misses, 2)
    }

    func testInvalidateForcesTheNextReadToRecompute() {
        let cache = SessionAggregationCache()
        let snapshot = state(["a"], sequence: 1)
        _ = cache.records(for: snapshot)

        cache.invalidate()
        _ = cache.records(for: snapshot)

        XCTAssertEqual(cache.misses, 2)
    }

    /// A cached answer must be the same answer, including the subagent
    /// grouping that makes aggregation worth caching in the first place.
    func testCachedResultEqualsTheUncachedOne() {
        var snapshot = MonitorState.empty
        snapshot.sessions["claude-code#root"] = record("root")
        snapshot.sessions["claude-code#child"] = record("child", parent: "root")
        snapshot.appliedSequence = 3
        let cache = SessionAggregationCache()

        let first = cache.records(for: snapshot)
        let second = cache.records(for: snapshot)

        XCTAssertEqual(first, SessionAggregation.records(snapshot.sessions))
        XCTAssertEqual(first, second)
        XCTAssertEqual(first.count, 1, "the child must be merged into its root")
    }

    func testSeparateRecordsKeepChildVisibleAndCacheIndependently() {
        var snapshot = MonitorState.empty
        snapshot.sessions["claude-code#root"] = record("root")
        snapshot.sessions["claude-code#child"] = record("child", parent: "root")
        snapshot.appliedSequence = 3
        let cache = SessionAggregationCache()

        let separate = cache.separateRecords(for: snapshot)
        let aggregated = cache.records(for: snapshot)
        let repeatedSeparate = cache.separateRecords(for: snapshot)

        XCTAssertEqual(separate.map(\.identity.key.providerSessionID), ["child", "root"])
        XCTAssertEqual(aggregated.map(\.identity.key.providerSessionID), ["root"])
        XCTAssertEqual(repeatedSeparate, separate)
        XCTAssertEqual(cache.misses, 2, "each projection shape is computed once")
        XCTAssertEqual(cache.hits, 1)
    }

    func testHitRateOfAnUnusedCacheIsZeroRatherThanUndefined() {
        XCTAssertEqual(SessionAggregationCache().hitRate, 0)
    }
}
