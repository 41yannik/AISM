import XCTest
@testable import DomainCore

/// What a parent session and its subagents show on ONE visible row.
///
/// The rule under test: a subagent may raise the urgency of the row, never
/// lower it. A busy child must not hide the parent's pending permission.
final class SessionAggregationTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 5_000_000)
    private let provider = "claude-code"

    // MARK: Fixtures

    private func key(_ id: String) -> SessionKey {
        SessionKey(provider: provider, providerSessionID: id)
    }

    private func record(
        _ id: String,
        parent: String? = nil,
        activity: ActivityState,
        offset: TimeInterval,
        sensor: SensorID = SensorID(kind: .nativeHook),
        confidence: EvidenceConfidence = .exact,
        liveness: LivenessAssessment = .live
    ) -> SessionRecordV3 {
        let at = base.addingTimeInterval(offset)
        let evidence = SensorEvidence(
            sensor: sensor,
            activity: activity,
            confidence: confidence,
            observedAt: at,
            activitySince: at,
            ingestSequence: 1,
            terminal: false)
        return SessionRecordV3(
            identity: SessionIdentity(key: key(id), process: nil),
            evidence: SessionEvidence(
                providerStatus: nil,
                liveness: LivenessEvidence(
                    assessment: liveness, source: .hook, observedAt: at),
                attention: nil,
                windowBinding: nil,
                metadata: MetadataEvidence(
                    cwd: "/repo", tty: nil, parentPID: nil, processTree: [],
                    lastObservedAt: at, closedAt: nil,
                    providerVersion: nil, parentSessionID: parent),
                statusLedger: [sensor.storageKey: evidence],
                livenessLedger: [:]),
            history: BoundedEventHistory(entries: []))
    }

    private func rows(
        _ records: [SessionRecordV3],
        at offset: TimeInterval = 120
    ) -> [EffectiveSession] {
        let indexed = Dictionary(
            uniqueKeysWithValues: records.map { ($0.identity.key.storageKey, $0) })
        return SessionAggregation.records(indexed).map {
            SessionProjector.project($0, now: base.addingTimeInterval(offset))
        }
    }

    // MARK: The defect this file exists for

    func testParentPermissionSurvivesBusyChild() {
        let parent = record("root", activity: .needsInput(.permission), offset: 90)
        let child = record("child", parent: "root", activity: .working, offset: 100)

        let visible = rows([parent, child])

        XCTAssertEqual(visible.count, 1)
        XCTAssertEqual(
            visible.first?.activity, .needsInput(.permission),
            "a working subagent must not hide the parent's prompt")
        XCTAssertEqual(visible.first?.confidence, .exact)
    }

    func testParentPermissionSurvivesClearlyNewerBusyChild() {
        let parent = record("root", activity: .needsInput(.permission), offset: 89)
        let child = record("child", parent: "root", activity: .working, offset: 100)

        let visible = rows([parent, child])

        XCTAssertEqual(
            visible.first?.activity, .needsInput(.permission),
            "cross-session work must never refute the parent's prompt")
        XCTAssertEqual(visible.first?.confidence, .exact)
    }

    func testChildPermissionSurvivesClearlyNewerBusyParent() {
        let parent = record("root", activity: .working, offset: 100)
        let child = record(
            "child", parent: "root", activity: .needsInput(.permission), offset: 89)

        let visible = rows([parent, child])

        XCTAssertEqual(
            visible.first?.activity, .needsInput(.permission),
            "root work must never refute a child session's prompt")
        XCTAssertEqual(visible.first?.confidence, .exact)
    }

    func testChildEvidenceNeverRemovesRootSlots() {
        let parent = record("root", activity: .needsInput(.permission), offset: 90)
        let child = record("child", parent: "root", activity: .working, offset: 100)
        let indexed = Dictionary(uniqueKeysWithValues: [parent, child].map { ($0.identity.key.storageKey, $0) })

        let merged = SessionAggregation.records(indexed)

        XCTAssertEqual(merged.count, 1)
        let keys = Set(merged[0].evidence.statusLedger.keys)
        XCTAssertTrue(
            keys.isSuperset(of: parent.evidence.statusLedger.keys),
            "no root slot may be dropped by a merge")
        XCTAssertTrue(keys.contains { $0.contains("subagent-0") })
    }

    func testChildErrorOutranksWorkingParent() {
        let parent = record("root", activity: .working, offset: 100)
        let child = record("child", parent: "root", activity: .error, offset: 90)

        XCTAssertEqual(rows([parent, child]).first?.activity, .error)
    }

    func testBusyChildStillRaisesAnIdleParent() {
        let parent = record("root", activity: .idle, offset: 90)
        let child = record("child", parent: "root", activity: .working, offset: 100)

        XCTAssertEqual(rows([parent, child]).first?.activity, .working)
    }

    func testExpiredParentEvidenceLosesToLiveChild() {
        // Hook TTL is 600 s; at t=1400 the parent slot is beyond 2x TTL.
        let parent = record("root", activity: .needsInput(.permission), offset: 0)
        let child = record("child", parent: "root", activity: .working, offset: 1_300)

        let visible = rows([parent, child], at: 1_400)

        XCTAssertEqual(
            visible.first?.activity, .working,
            "a long-expired prompt must not outrank live evidence")
    }

    func testClosedRootAndLiveChildRemainSeparate() {
        let parent = record(
            "root", activity: .turnFinished, offset: 90,
            liveness: .ended(reason: .sessionEnd, at: base.addingTimeInterval(90)))
        let child = record("child", parent: "root", activity: .working, offset: 100)

        let visible = rows([parent, child])

        XCTAssertEqual(visible.count, 2)
        XCTAssertEqual(
            visible.first { $0.key.providerSessionID == "child" }?.lifecycle, .live)
        XCTAssertEqual(
            visible.first { $0.key.providerSessionID == "child" }?.activity, .working)
    }

    func testClosedChildIsHiddenEvenWhileItsParentRemainsLive() {
        let parent = record("root", activity: .working, offset: 100)
        let child = record(
            "child", parent: "root", activity: .turnFinished, offset: 110,
            liveness: .ended(reason: .sessionEnd, at: base.addingTimeInterval(110)))

        let projected = rows([parent, child], at: 120)
        XCTAssertEqual(
            projected.count, 2,
            "different liveness must prevent unsafe aggregation")
        let presented = SessionSort.visibleSorted(
            projected, now: base.addingTimeInterval(120))
        XCTAssertEqual(
            presented.map(\.key.providerSessionID), ["root"],
            "an ended child must not linger behind a live parent")
    }

    func testLiveRootAndStaleChildRemainSeparate() {
        let parent = record("root", activity: .working, offset: 90)
        let child = record(
            "child", parent: "root", activity: .working, offset: 100,
            liveness: .staleSuspected(
                reason: .processMissing, since: base.addingTimeInterval(100)))

        let visible = rows([parent, child])

        XCTAssertEqual(visible.count, 2)
        XCTAssertEqual(
            visible.first { $0.key.providerSessionID == "child" }?.lifecycle, .stale)
        XCTAssertEqual(
            visible.first { $0.key.providerSessionID == "root" }?.lifecycle, .live)
    }

    // MARK: Topology

    func testMultiLevelNestingAggregatesToRoot() {
        let root = record("root", activity: .idle, offset: 0)
        let child = record("child", parent: "root", activity: .idle, offset: 10)
        let grandchild = record("grand", parent: "child", activity: .working, offset: 20)

        let visible = rows([root, child, grandchild])

        XCTAssertEqual(visible.map(\.key.providerSessionID), ["root"])
        XCTAssertEqual(visible.first?.activity, .working)
    }

    func testParentChildCycleLeavesSeparateRows() {
        let first = record("a", parent: "b", activity: .working, offset: 0)
        let second = record("b", parent: "a", activity: .working, offset: 10)

        XCTAssertEqual(
            rows([first, second]).map(\.key.providerSessionID).sorted(),
            ["a", "b"])
    }

    func testUnknownParentKeepsChildAsItsOwnRow() {
        let child = record("child", parent: "missing", activity: .working, offset: 0)

        XCTAssertEqual(rows([child]).map(\.key.providerSessionID), ["child"])
    }

    func testParentDepthBeyondLimitStaysVisibleAsSeparateRow() {
        var records = [record("root", activity: .idle, offset: 0)]
        for depth in 1...SessionAggregation.maximumParentDepth + 1 {
            records.append(
                record(
                    "child-\(String(format: "%02d", depth))",
                    parent: depth == 1
                        ? "root"
                        : "child-\(String(format: "%02d", depth - 1))",
                    activity: .working,
                    offset: TimeInterval(depth)))
        }

        let visible = rows(records)

        XCTAssertEqual(visible.count, 2)
        XCTAssertTrue(
            visible.contains {
                $0.key.providerSessionID
                    == "child-\(SessionAggregation.maximumParentDepth + 1)"
            })
    }

    func testChildrenBeyondGroupLimitStayVisibleDeterministically() {
        var records = [record("root", activity: .idle, offset: 0)]
        for index in 0...SessionAggregation.maximumChildrenPerRoot {
            records.append(
                record(
                    "child-\(String(format: "%02d", index))",
                    parent: "root",
                    activity: .working,
                    offset: TimeInterval(index + 1)))
        }

        let visible = rows(records)

        XCTAssertEqual(visible.count, 2)
        XCTAssertEqual(
            visible.first { $0.key.providerSessionID.hasPrefix("child-") }?
                .key.providerSessionID,
            "child-\(SessionAggregation.maximumChildrenPerRoot)")
    }

    // MARK: Determinism

    func testEqualTimestampsPreferRootAndReportNoConflict() {
        let parent = record("root", activity: .needsInput(.permission), offset: 100)
        let child = record("child", parent: "root", activity: .working, offset: 100)

        let visible = rows([parent, child])

        XCTAssertEqual(visible.first?.activity, .needsInput(.permission))
        XCTAssertTrue(
            visible.first?.fusionDecision.conflicts.isEmpty ?? false,
            "two sessions disagreeing is not a sensor conflict")
    }

    func testAggregationIsIndependentOfInsertionOrder() {
        let all = [
            record("root", activity: .needsInput(.question), offset: 50),
            record("c1", parent: "root", activity: .working, offset: 60),
            record("c2", parent: "root", activity: .working, offset: 70),
            record("c3", parent: "root", activity: .error, offset: 80),
        ]
        let reference = rows(all)

        for permutation in [[3, 1, 0, 2], [2, 3, 1, 0], [1, 0, 3, 2]] {
            let shuffled = rows(permutation.map { all[$0] })
            XCTAssertEqual(shuffled.map(\.key.storageKey), reference.map(\.key.storageKey))
            XCTAssertEqual(shuffled.first?.fusionDecision, reference.first?.fusionDecision)
        }
    }

    func testSubagentEvidenceDoesNotInflateParentConsensus() {
        let parent = record("root", activity: .working, offset: 100)
        let child = record("child", parent: "root", activity: .working, offset: 100)

        let decision = rows([parent, child]).first?.fusionDecision

        XCTAssertEqual(
            decision?.reason, .authoritative,
            "a subagent is a second session, not a second sensor")
        XCTAssertEqual(decision?.supportingSensors.count, 1)
    }
}
