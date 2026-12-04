import XCTest
@testable import DomainCore

final class SensorFusionV3Tests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 10_000)

    func testFreshExactEvidenceCannotBeOverwrittenByNewerHeuristic() {
        let hook = evidence(
            sensor: SensorID(kind: .nativeHook),
            activity: .needsInput(.permission),
            confidence: .exact,
            age: 100)
        let artifact = evidence(
            sensor: SensorID(kind: .localArtifact),
            activity: .working,
            confidence: .heuristic,
            age: 1)

        let decision = decide([hook, artifact])

        XCTAssertEqual(decision.activity, .needsInput(.permission))
        XCTAssertEqual(decision.confidence, .exact)
        XCTAssertEqual(decision.reason, .authoritative)
    }

    func testMultipleHeuristicsNeverUpgradeToExact() {
        let artifact = evidence(
            sensor: SensorID(kind: .localArtifact),
            activity: .working,
            confidence: .heuristic,
            age: 1)
        let process = evidence(
            sensor: SensorID(kind: .process),
            activity: .working,
            confidence: .heuristic,
            age: 1)

        let decision = decide([artifact, process])

        XCTAssertEqual(decision.activity, .working)
        XCTAssertEqual(decision.confidence, .heuristic)
        XCTAssertEqual(decision.reason, .consensus)
    }

    func testSimultaneousExactDisagreementBecomesUnknownConflict() {
        let runtime = evidence(
            sensor: SensorID(kind: .runtimeAPI),
            activity: .working,
            confidence: .exact,
            age: 1)
        let hook = evidence(
            sensor: SensorID(kind: .nativeHook),
            activity: .turnFinished,
            confidence: .exact,
            age: 2)

        let decision = decide([runtime, hook])

        XCTAssertEqual(decision.activity, .unknown)
        XCTAssertEqual(decision.confidence, .unknown)
        XCTAssertEqual(decision.reason, .conflict)
        XCTAssertEqual(decision.conflicts.count, 1)
    }

    func testNewerReconciliationCanCloseOlderExactLiveness() {
        let status = evidence(
            sensor: SensorID(kind: .nativeHook),
            activity: .turnFinished,
            confidence: .exact,
            age: 30)
        let live = SensorLivenessEvidence(
            sensor: SensorID(kind: .nativeHook),
            assessment: .live,
            observedAt: now.addingTimeInterval(-30),
            ingestSequence: 1)
        let ended = SensorLivenessEvidence(
            sensor: SensorID(kind: .system),
            assessment: .ended(reason: .reconciliation, at: now),
            observedAt: now,
            ingestSequence: 2)

        let decision = FusionEngine.decide(
            statusLedger: [status.sensor.storageKey: status],
            liveness: LivenessEvidence(
                assessment: .ended(reason: .reconciliation, at: now),
                source: .system,
                observedAt: now),
            livenessLedger: [
                live.sensor.storageKey: live,
                ended.sensor.storageKey: ended,
            ],
            now: now)

        XCTAssertEqual(decision.lifecycle, .closed)
    }

    func testLaterIngestSequenceClearsRecoveryAtEqualTimestamp() {
        let status = evidence(
            sensor: SensorID(kind: .nativeHook),
            activity: .working,
            confidence: .exact,
            age: 0)
        let stamp = status.observedAt
        let recovery = SensorLivenessEvidence(
            sensor: SensorID(kind: .system),
            assessment: .staleSuspected(reason: .recovery, since: stamp),
            observedAt: stamp,
            ingestSequence: 0)
        let hook = SensorLivenessEvidence(
            sensor: SensorID(kind: .nativeHook),
            assessment: .live,
            observedAt: stamp,
            ingestSequence: 1)

        let decision = FusionEngine.decide(
            statusLedger: [status.sensor.storageKey: status],
            liveness: LivenessEvidence(
                assessment: .live, source: .hook, observedAt: stamp),
            livenessLedger: [
                recovery.sensor.storageKey: recovery,
                hook.sensor.storageKey: hook,
            ],
            now: now)

        XCTAssertEqual(decision.lifecycle, .live)
    }

    func testSubagentWithExactParentAggregatesWithoutDuplicateRow() {
        let root = record(sessionID: "root", parent: nil, activity: .idle, at: now)
        let child = record(
            sessionID: "child", parent: "root", activity: .working,
            at: now.addingTimeInterval(1))

        let effective = MonitorState(
            schemaVersion: 3,
            sessions: [
                root.identity.key.storageKey: root,
                child.identity.key.storageKey: child,
            ],
            recentEventIDs: []
        ).effectiveSessions(now: now.addingTimeInterval(2))

        XCTAssertEqual(effective.count, 1)
        XCTAssertEqual(effective.first?.key.providerSessionID, "root")
        XCTAssertEqual(effective.first?.activity, .working)
    }

    func testSubagentWithoutKnownParentRemainsSeparate() {
        let child = record(
            sessionID: "child", parent: "missing", activity: .working, at: now)
        let effective = MonitorState(
            schemaVersion: 3,
            sessions: [child.identity.key.storageKey: child],
            recentEventIDs: []
        ).effectiveSessions(now: now)

        XCTAssertEqual(effective.map(\.key.providerSessionID), ["child"])
    }

    /// Beyond 2x the hook TTL an exact terminal error must not keep painting
    /// error + live. Confidence, activity and lifecycle all demote together.
    func testExpiredTerminalErrorProjectsUnknownActivityAndStaleLifecycle() {
        let error = evidence(
            sensor: SensorID(kind: .nativeHook),
            activity: .error,
            confidence: .exact,
            age: 1_300)
        let finished = evidence(
            sensor: SensorID(kind: .localArtifact),
            activity: .turnFinished,
            confidence: .heuristic,
            age: 1_300)

        let decision = decide([error, finished])

        XCTAssertEqual(decision.activity, .unknown)
        XCTAssertEqual(decision.confidence, .unknown)
        XCTAssertEqual(decision.reason, .expired)
        XCTAssertEqual(decision.lifecycle, .stale)
    }

    // MARK: Stale exact evidence must not outrank fresh contradiction

    /// The lost-Stop-hook case: a hook said "working" long ago, every other
    /// sensor now says the turn finished. Granting the hook dominance for its
    /// whole TTL kept the row green for minutes.
    func testStaleExactEvidenceYieldsToNewerContradictingWitness() {
        let hook = evidence(
            sensor: SensorID(kind: .nativeHook),
            activity: .working,
            confidence: .exact,
            age: 200)
        let otel = evidence(
            sensor: SensorID(kind: .openTelemetry),
            activity: .turnFinished,
            confidence: .heuristic,
            age: 5)

        let decision = decide([hook, otel])

        XCTAssertEqual(decision.activity, .turnFinished)
        // The weaker source decided, so the label must follow it down.
        XCTAssertEqual(decision.confidence, .heuristic)
    }

    /// Inside `authoritativeFreshness` both describe the same moment, so the
    /// exact witness still wins and keeps its label.
    func testFreshExactEvidenceStillOutranksSimultaneousHeuristic() {
        let hook = evidence(
            sensor: SensorID(kind: .nativeHook),
            activity: .working,
            confidence: .exact,
            age: 5)
        let otel = evidence(
            sensor: SensorID(kind: .openTelemetry),
            activity: .turnFinished,
            confidence: .heuristic,
            age: 1)

        let decision = decide([hook, otel])

        XCTAssertEqual(decision.activity, .working)
        XCTAssertEqual(decision.confidence, .exact)
    }

    /// Once refuted, a witness stays refuted. When the refuting evidence ages
    /// out the row must admit `unknown` rather than resurrect the old status.
    func testRefutedWitnessIsNotResurrectedWhenItsRefutationExpires() {
        let hook = evidence(
            sensor: SensorID(kind: .nativeHook),
            activity: .working,
            confidence: .exact,
            age: 400)
        let otel = evidence(
            sensor: SensorID(kind: .openTelemetry),
            activity: .turnFinished,
            confidence: .heuristic,
            age: 300)

        let decision = decide([hook, otel])

        XCTAssertEqual(decision.confidence, .unknown)
        XCTAssertEqual(decision.activity, .unknown)
        XCTAssertNotEqual(decision.activity, .working)
    }

    /// Expired evidence must never outrank valid evidence just by being newer.
    func testExpiredNewerWitnessDoesNotBeatValidOlderOne() {
        let hook = evidence(
            sensor: SensorID(kind: .nativeHook),
            activity: .working,
            confidence: .exact,
            age: 120)
        let otel = evidence(
            sensor: SensorID(kind: .openTelemetry),
            activity: .working,
            confidence: .heuristic,
            age: 100)

        let decision = decide([hook, otel])

        XCTAssertEqual(decision.activity, .working)
        XCTAssertEqual(decision.confidence, .exact)
    }

    /// A pending prompt is only retracted by exact evidence: a heuristic
    /// witness that merely looks busier would hide a blocked session.
    func testHeuristicWitnessCannotClearAPendingPrompt() {
        let hook = evidence(
            sensor: SensorID(kind: .nativeHook),
            activity: .needsInput(.permission),
            confidence: .exact,
            age: 300)
        let artifact = evidence(
            sensor: SensorID(kind: .localArtifact),
            activity: .working,
            confidence: .heuristic,
            age: 1)

        let decision = decide([hook, artifact])

        XCTAssertEqual(decision.activity, .needsInput(.permission))
        XCTAssertEqual(decision.confidence, .exact)
    }

    func testExactWitnessClearsAPendingPrompt() {
        let hook = evidence(
            sensor: SensorID(kind: .nativeHook),
            activity: .needsInput(.permission),
            confidence: .exact,
            age: 300)
        let runtime = evidence(
            sensor: SensorID(kind: .runtimeAPI),
            activity: .working,
            confidence: .exact,
            age: 1)

        let decision = decide([hook, runtime])

        XCTAssertEqual(decision.activity, .working)
    }

    private func decide(_ evidence: [SensorEvidence]) -> FusionDecision {
        FusionEngine.decide(
            statusLedger: Dictionary(
                uniqueKeysWithValues: evidence.map { ($0.sensor.storageKey, $0) }),
            liveness: LivenessEvidence(
                assessment: .live, source: .hook, observedAt: now),
            now: now)
    }

    private func evidence(
        sensor: SensorID,
        activity: ActivityState,
        confidence: EvidenceConfidence,
        age: TimeInterval
    ) -> SensorEvidence {
        SensorEvidence(
            sensor: sensor,
            activity: activity,
            confidence: confidence,
            observedAt: now.addingTimeInterval(-age),
            activitySince: now.addingTimeInterval(-age),
            ingestSequence: 1,
            terminal: false)
    }

    private func record(
        sessionID: String,
        parent: String?,
        activity: ActivityState,
        at: Date
    ) -> SessionRecordV3 {
        let sensor = SensorID(kind: .nativeHook)
        let status = SensorEvidence(
            sensor: sensor,
            activity: activity,
            confidence: .exact,
            observedAt: at,
            activitySince: at,
            ingestSequence: 1,
            terminal: false)
        return SessionRecordV3(
            identity: SessionIdentity(
                key: SessionKey(
                    provider: "claude-code",
                    providerSessionID: sessionID),
                process: nil),
            evidence: SessionEvidence(
                providerStatus: ProviderStatusEvidence(
                    activity: activity,
                    source: .hook,
                    confidence: .exact,
                    observedAt: at,
                    activitySince: at,
                    ingestSequence: 1,
                    terminal: false),
                liveness: LivenessEvidence(
                    assessment: .live,
                    source: .hook,
                    observedAt: at),
                attention: nil,
                windowBinding: nil,
                metadata: MetadataEvidence(
                    cwd: "/tmp/project",
                    tty: nil,
                    parentPID: nil,
                    processTree: [],
                    lastObservedAt: at,
                    closedAt: nil,
                    providerVersion: nil,
                    parentSessionID: parent),
                statusLedger: [sensor.storageKey: status],
                livenessLedger: nil),
            history: BoundedEventHistory(entries: []))
    }
}
