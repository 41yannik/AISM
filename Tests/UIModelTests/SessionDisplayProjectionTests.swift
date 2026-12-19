import XCTest
@testable import UIModel
@testable import DomainCore

final class SessionDisplayProjectionTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 9_000_000)

    private func record(
        _ id: String,
        parent: String? = nil,
        activity: ActivityState
    ) -> SessionRecordV3 {
        let key = SessionKey(provider: "claude-code", providerSessionID: id)
        let sensor = SensorID(kind: .nativeHook)
        let status = SensorEvidence(
            sensor: sensor,
            activity: activity,
            confidence: .exact,
            observedAt: base,
            activitySince: base,
            ingestSequence: 1,
            terminal: false)
        return SessionRecordV3(
            identity: SessionIdentity(key: key, process: nil),
            evidence: SessionEvidence(
                providerStatus: ProviderStatusEvidence(
                    activity: activity,
                    source: .hook,
                    confidence: .exact,
                    observedAt: base,
                    activitySince: base,
                    ingestSequence: 1,
                    terminal: false),
                liveness: LivenessEvidence(
                    assessment: .live, source: .hook, observedAt: base),
                attention: nil,
                windowBinding: nil,
                metadata: MetadataEvidence(
                    cwd: "/tmp/\(id)",
                    tty: nil,
                    parentPID: nil,
                    processTree: [],
                    lastObservedAt: base,
                    closedAt: nil,
                    firstPromptAt: base,
                    providerVersion: nil,
                    parentSessionID: parent),
                statusLedger: [sensor.storageKey: status],
                livenessLedger: [:]),
            history: BoundedEventHistory(entries: []))
    }

    private func state() -> MonitorState {
        let root = record("root", activity: .idle)
        let child = record("child", parent: "root", activity: .working)
        return MonitorState(
            schemaVersion: MonitorState.currentSchemaVersion,
            sessions: [
                root.identity.key.storageKey: root,
                child.identity.key.storageKey: child,
            ],
            recentEventIDs: [],
            appliedSequence: 2)
    }

    func testShadowKeepsChildVisibleBecauseLegacyCannotProjectMergedLedger() {
        let projection = SessionDisplayProjectionPipeline().project(
            state(), mode: .shadow, now: base.addingTimeInterval(1))

        XCTAssertEqual(projection.records.count, 2)
        XCTAssertEqual(Set(projection.sessions.map(\.key.providerSessionID)), ["root", "child"])
        XCTAssertEqual(
            projection.sessions.first { $0.key.providerSessionID == "child" }?.activity,
            .working)
    }

    /// The shadow comparison and the panel must measure the same population.
    ///
    /// The comparison used to read the always-aggregated set while shadow mode
    /// renders the separate one, so the number gating the fusion rollout was
    /// computed over rows nobody sees. Binding both to one selection is what
    /// keeps them from drifting apart again.
    func testDisplayedRecordsMatchWhatTheProjectionRenders() {
        let pipeline = SessionDisplayProjectionPipeline()
        let state = state()

        for mode in [FusionRolloutMode.legacy, .shadow, .fusion] {
            let projection = pipeline.project(
                state, mode: mode, now: base.addingTimeInterval(1))
            let displayed = pipeline.displayedRecords(for: state, mode: mode)

            XCTAssertEqual(
                displayed.map(\.identity.key.storageKey).sorted(),
                projection.records.map(\.identity.key.storageKey).sorted(),
                "displayedRecords disagrees with the rendered set in \(mode)")
        }
    }

    func testShadowSeesTheChildRowAndFusionDoesNot() {
        let pipeline = SessionDisplayProjectionPipeline()
        let state = state()

        let shadow = pipeline.displayedRecords(for: state, mode: .shadow)
        let fusion = pipeline.displayedRecords(for: state, mode: .fusion)

        XCTAssertEqual(
            Set(shadow.map(\.identity.key.providerSessionID)), ["root", "child"])
        XCTAssertEqual(
            Set(fusion.map(\.identity.key.providerSessionID)), ["root"],
            "fusion aggregates the child into its root")
    }

    func testDiagnosticCountsFollowThePanelPopulationForEveryMode() {
        let pipeline = SessionDisplayProjectionPipeline()
        let input = state()
        let now = base.addingTimeInterval(1)
        for mode in [FusionRolloutMode.legacy, .shadow, .fusion] {
            let counts = pipeline.visibilityCounts(for: input, mode: mode, now: now)
            XCTAssertEqual(counts["claude-code"]?["visible"], mode == .fusion ? 1 : 2)
            XCTAssertEqual(counts["claude-code"]?["visible"], pipeline.project(input, mode: mode, now: now).rows.count)
        }
    }

    func testNondefaultPolicyKeepsProjectionAndVisibilityCountsInSync() {
        let pipeline = SessionDisplayProjectionPipeline()
        let input = state()
        var policy = ProjectionPolicy()
        policy.activityConfidenceDecay = 1
        policy.unverifiableStaleHideAfter = 3
        for mode in [FusionRolloutMode.legacy, .shadow, .fusion] {
            let expected = mode == .fusion ? 1 : 2
            for offset in [2.5, 4.0] {
                let now = base.addingTimeInterval(offset)
                let projection = pipeline.project(input, mode: mode, now: now, policy: policy)
                let counts = pipeline.visibilityCounts(for: input, mode: mode, now: now, policy: policy)
                let visible = offset < policy.unverifiableStaleHideAfter ? expected : 0
                XCTAssertTrue(projection.sessions.allSatisfy { $0.confidence == .unknown })
                XCTAssertEqual(counts["claude-code"]?["visible"] ?? 0, visible)
                XCTAssertEqual(counts["claude-code"]?["expired"] ?? 0, expected - visible)
                XCTAssertEqual(projection.rows.count, visible)
                XCTAssertEqual(projection.statusItem.badges.map(\.count).reduce(0, +), visible)
            }
        }
    }

    func testLegacyKeepsChildVisibleForTheSameReason() {
        let projection = SessionDisplayProjectionPipeline().project(
            state(), mode: .legacy, now: base.addingTimeInterval(1))

        XCTAssertEqual(projection.records.count, 2)
        XCTAssertEqual(Set(projection.rows.map(\.id)), ["claude-code#root", "claude-code#child"])
    }

    func testFusionAggregatesAndMatchesDomainProjection() {
        let snapshot = state()
        let now = base.addingTimeInterval(1)
        let projection = SessionDisplayProjectionPipeline().project(
            snapshot, mode: .fusion, now: now)

        XCTAssertEqual(projection.records.count, 1)
        XCTAssertEqual(projection.sessions.map(\.key.providerSessionID), ["root"])
        XCTAssertEqual(projection.sessions.first?.activity, .working)
        XCTAssertTrue(projection.sessions[0].statusIsSubagentDerived)
        XCTAssertFalse(projection.rows[0].canNavigate)
        XCTAssertTrue(projection.rows[0].isSubagentDerived)
        XCTAssertEqual(
            Dictionary(
                uniqueKeysWithValues: projection.rows[0].detail.lines.map {
                    ($0.label, $0.value)
                })["Quelle"],
            "Nebenagent")
        XCTAssertEqual(projection.sessions, snapshot.effectiveSessions(now: now))
    }
}
