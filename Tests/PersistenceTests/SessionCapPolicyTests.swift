import XCTest
import DomainCore
@testable import Persistence

/// The eviction policy is pure, so every claim about it is checked here on
/// small states with a small cap; the real cap is pinned separately.
final class SessionCapPolicyTests: XCTestCase {

    private let base = Date(timeIntervalSince1970: 3_000_000)

    private func record(
        _ id: String, _ assessment: LivenessAssessment, observedAt: Date
    ) -> (String, SessionRecordV3) {
        let key = SessionKey(provider: "claude-code", providerSessionID: id)
        let record = SessionRecordV3(
            identity: SessionIdentity(key: key, process: nil),
            evidence: SessionEvidence(
                providerStatus: nil,
                liveness: LivenessEvidence(assessment: assessment, source: .hook, observedAt: observedAt),
                attention: nil,
                windowBinding: nil,
                metadata: MetadataEvidence(
                    cwd: "/tmp/proj", tty: nil, parentPID: nil, processTree: [],
                    lastObservedAt: observedAt, closedAt: nil)),
            history: BoundedEventHistory(entries: []))
        return (key.storageKey, record)
    }

    private func state(_ records: [(String, SessionRecordV3)]) -> MonitorState {
        var state = MonitorState.empty
        for (key, record) in records { state.sessions[key] = record }
        return state
    }

    private func at(_ seconds: TimeInterval) -> Date { base.addingTimeInterval(seconds) }

    /// Ended before stale before live, oldest first inside every tier, and a
    /// newer ended session goes before an older stale one: the tier wins.
    func testEvictionOrderIsEndedThenStaleThenLiveOldestFirst() {
        let mixed = state([
            record("live-old", .live, observedAt: at(10)),
            record("live-new", .live, observedAt: at(90)),
            record("stale-old", .staleSuspected(reason: .processMissing, since: at(20)), observedAt: at(20)),
            record("stale-new", .staleSuspected(reason: .recovery, since: at(80)), observedAt: at(80)),
            record("ended-old", .ended(reason: .sessionEnd, at: at(30)), observedAt: at(30)),
            record("ended-new", .ended(reason: .reconciliation, at: at(95)), observedAt: at(95)),
        ])

        let one = SessionCapPolicy.bounding(mixed, cap: 5)
        XCTAssertEqual(one.eviction, SessionCapPolicy.Eviction(endedKeys: ["claude-code#ended-old"]))

        let two = SessionCapPolicy.bounding(mixed, cap: 4)
        XCTAssertEqual(two.eviction.endedKeys, ["claude-code#ended-new", "claude-code#ended-old"])
        XCTAssertTrue(two.eviction.staleKeys.isEmpty)

        let three = SessionCapPolicy.bounding(mixed, cap: 3)
        XCTAssertEqual(three.eviction.staleKeys, ["claude-code#stale-old"])

        let five = SessionCapPolicy.bounding(mixed, cap: 1)
        XCTAssertEqual(five.eviction.staleKeys, ["claude-code#stale-new", "claude-code#stale-old"])
        XCTAssertEqual(five.eviction.liveKeys, ["claude-code#live-old"])
        XCTAssertEqual(Array(five.state.sessions.keys), ["claude-code#live-new"])
        XCTAssertEqual(five.state.sessions.count, 1)
    }

    /// The in-memory variant stops at the live tier even when that leaves the
    /// state above the cap: a working session is never dropped from memory.
    func testExpendableEvictionNeverTouchesLiveSessions() {
        let allLive = state((0..<5).map { record("l\($0)", .live, observedAt: at(Double($0))) })

        let result = SessionCapPolicy.evictingExpendable(allLive, cap: 2)

        XCTAssertTrue(result.eviction.isEmpty)
        XCTAssertEqual(result.state, allLive)
        XCTAssertEqual(result.state.sessions.count, 5, "live sessions alone may exceed the cap in memory")
    }

    func testExpendableEvictionRemovesEndedAndStaleButKeepsEveryLiveSession() {
        let mixed = state([
            record("live", .live, observedAt: at(0)),
            record("stale", .staleSuspected(reason: .wake, since: at(1)), observedAt: at(1)),
            record("ended", .ended(reason: .sessionEnd, at: at(2)), observedAt: at(2)),
        ])

        let result = SessionCapPolicy.evictingExpendable(mixed, cap: 1)

        XCTAssertEqual(result.eviction.endedKeys, ["claude-code#ended"])
        XCTAssertEqual(result.eviction.staleKeys, ["claude-code#stale"])
        XCTAssertTrue(result.eviction.liveKeys.isEmpty)
        XCTAssertEqual(Array(result.state.sessions.keys), ["claude-code#live"])
    }

    /// When live sessions alone exceed the cap, the persisted set is the
    /// newest by evidence time, not by key or insertion.
    func testBoundingKeepsTheNewestLiveSessionsByLastEvidenceTime() {
        let allLive = state([
            record("a", .live, observedAt: at(50)),
            record("b", .live, observedAt: at(10)),
            record("c", .live, observedAt: at(90)),
            record("d", .live, observedAt: at(30)),
        ])

        let result = SessionCapPolicy.bounding(allLive, cap: 2)

        XCTAssertEqual(result.eviction.liveKeys, ["claude-code#b", "claude-code#d"])
        XCTAssertEqual(Set(result.state.sessions.keys), ["claude-code#a", "claude-code#c"])
    }

    /// Equal timestamps fall back to the storage key, so two machines (or two
    /// launches) evict the same sessions.
    func testTieBreakIsDeterministic() {
        let ties = state((0..<4).map { record("t\($0)", .live, observedAt: at(0)) })

        let first = SessionCapPolicy.bounding(ties, cap: 2)
        let second = SessionCapPolicy.bounding(ties, cap: 2)

        XCTAssertEqual(first.eviction.liveKeys, ["claude-code#t0", "claude-code#t1"])
        XCTAssertEqual(first.eviction, second.eviction)
        XCTAssertEqual(first.state, second.state)
    }

    func testWithinTheCapNothingChanges() {
        let small = state([record("only", .ended(reason: .sessionEnd, at: at(0)), observedAt: at(0))])

        XCTAssertEqual(SessionCapPolicy.bounding(small, cap: 1).state, small)
        XCTAssertTrue(SessionCapPolicy.bounding(small, cap: 1).eviction.isEmpty)
        XCTAssertEqual(SessionCapPolicy.evictingExpendable(small, cap: 1).state, small)
    }

    /// One source of truth: the loader's limit IS the policy's limit, and the
    /// value the owner fixed.
    func testWriterAndLoaderShareTheExactCap() {
        XCTAssertEqual(SessionCapPolicy.maxSessions, 2_048)
        XCTAssertEqual(StateMigrator.maxSessions, SessionCapPolicy.maxSessions)
    }

    func testEvictionReportsEveryKeySortedForTheRepairReport() {
        let eviction = SessionCapPolicy.Eviction(
            endedKeys: ["z#e"], staleKeys: ["a#s"], liveKeys: ["m#l"])

        XCTAssertEqual(eviction.allKeys, ["a#s", "m#l", "z#e"])
        XCTAssertEqual(eviction.count, 3)
    }
}
