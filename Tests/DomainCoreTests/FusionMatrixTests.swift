import XCTest
@testable import DomainCore

/// MOD-01: the fresh exact hook status must win over any AX claim within
/// hookFreshness, and AX-sourced status can never project as exact. Plus a
/// truth table for the system-lifecycle event kinds against each starting
/// liveness, proving terminal is never resurrected.
final class FusionMatrixTests: XCTestCase {

    func testAXCannotOverrideFreshHookStatus() {
        let base = Date(timeIntervalSince1970: 5000)
        let key = SessionKey(provider: "claude-code", providerSessionID: "s1")
        var state = MonitorState.empty
        state = Reducer.reduce(
            state,
            SessionEvent(
                eventID: "h1", schemaVersion: 1, source: .hook, observedAt: base, receivedAt: base,
                observation: SessionObservation(key: key, cwd: "/tmp/p"), kind: .userPromptSubmit))
        // AX claims turnFinished 3 s later: inside hookFreshness, must be suppressed.
        state = Reducer.reduce(
            state,
            SessionEvent(
                eventID: "a1", schemaVersion: 1, source: .ax,
                observedAt: base.addingTimeInterval(3), receivedAt: base.addingTimeInterval(3),
                observation: SessionObservation(key: key), kind: .stop(windowFocused: false)))
        let effective = SessionProjector.project(state.sessions[key.storageKey]!, now: base.addingTimeInterval(4))
        XCTAssertEqual(effective.activity, .working, "AX must not override a fresh exact hook")
        XCTAssertEqual(effective.confidence, .exact)
        let d = SessionProjector.diagnostics(state.sessions[key.storageKey]!, now: base.addingTimeInterval(4))
        XCTAssertEqual(d.suppressedOverrides, 1)
    }

    func testAXMayFillInAfterExactHookTTLExpiresButOnlyHeuristic() {
        let base = Date(timeIntervalSince1970: 5000)
        let key = SessionKey(provider: "claude-code", providerSessionID: "s1")
        var state = MonitorState.empty
        state = Reducer.reduce(
            state,
            SessionEvent(
                eventID: "h1", schemaVersion: 1, source: .hook, observedAt: base, receivedAt: base,
                observation: SessionObservation(key: key, cwd: "/tmp/p"), kind: .userPromptSubmit))
        state = Reducer.reduce(
            state,
            SessionEvent(
                eventID: "a2", schemaVersion: 1, source: .ax,
                observedAt: base.addingTimeInterval(601), receivedAt: base.addingTimeInterval(601),
                observation: SessionObservation(key: key), kind: .stop(windowFocused: false)))
        let effective = SessionProjector.project(
            state.sessions[key.storageKey]!, now: base.addingTimeInterval(602))
        XCTAssertEqual(effective.activity, .turnFinished)
        XCTAssertEqual(effective.confidence, .heuristic, "AX-sourced status is never exact")
    }

    // MARK: System-kind × starting-liveness truth table

    private let tableKey = SessionKey(provider: "claude-code", providerSessionID: "sys")

    /// Seeds a record with a defined provider status and the given liveness so
    /// the projected lifecycle can be asserted after a system event.
    private func seed(_ liveness: LivenessAssessment) -> MonitorState {
        // 500 s before the system event: inside the 600 s hook TTL even after
        // A10 caps a probe-revived status to heuristic, so every row asserts
        // the liveness transition and not an expired status witness.
        let at = Date(timeIntervalSince1970: 4500)
        var state = MonitorState.empty
        state.sessions[tableKey.storageKey] = SessionRecordV2(
            identity: SessionIdentity(key: tableKey, process: nil),
            evidence: SessionEvidence(
                providerStatus: ProviderStatusEvidence(
                    activity: .working, source: .hook, confidence: .exact,
                    observedAt: at, activitySince: at, ingestSequence: 1, terminal: false),
                liveness: LivenessEvidence(assessment: liveness, source: .hook, observedAt: at),
                attention: nil, windowBinding: nil,
                metadata: MetadataEvidence(
                    cwd: "/tmp/p", tty: nil, parentPID: nil,
                    processTree: [], lastObservedAt: at, closedAt: nil)),
            history: BoundedEventHistory(entries: []))
        return state
    }

    private func systemEvent(_ kind: EventKind, at: Date) -> SessionEvent {
        SessionEvent(
            eventID: UUID().uuidString, schemaVersion: 1, source: .system,
            observedAt: at, receivedAt: at,
            observation: SessionObservation(key: tableKey), kind: kind)
    }

    func testSystemKindTableAgainstStartingLiveness() {
        let at = Date(timeIntervalSince1970: 4000)
        let base = Date(timeIntervalSince1970: 5000)
        let live: LivenessAssessment = .live
        let stale: LivenessAssessment = .staleSuspected(reason: .recovery, since: at)
        let ended: LivenessAssessment = .ended(reason: .sessionEnd, at: at)

        struct Row { let name: String; let kind: EventKind; let start: LivenessAssessment; let expected: Lifecycle }
        let rows: [Row] = [
            Row(name: "wake on live suspects it", kind: .wake, start: live, expected: .stale),
            Row(name: "wake on stale stays stale", kind: .wake, start: stale, expected: .stale),
            Row(name: "processMissing on live suspects it", kind: .processMissing, start: live, expected: .stale),
            Row(name: "processMissing never resurrects end", kind: .processMissing, start: ended, expected: .closed),
            Row(name: "livenessConfirmed revives stale", kind: .livenessConfirmed, start: stale, expected: .live),
            Row(name: "livenessConfirmed keeps live", kind: .livenessConfirmed, start: live, expected: .live),
            Row(name: "livenessConfirmed never revives end", kind: .livenessConfirmed, start: ended, expected: .closed),
            Row(name: "reconciliation ends a stale session", kind: .endedByReconciliation, start: stale, expected: .closed),
            Row(name: "reconciliation ends a live session", kind: .endedByReconciliation, start: live, expected: .closed),
        ]

        for row in rows {
            var state = seed(row.start)
            state = Reducer.reduce(state, systemEvent(row.kind, at: base))
            let effective = SessionProjector.project(state.sessions[tableKey.storageKey]!, now: base)
            XCTAssertEqual(effective.lifecycle, row.expected, row.name)
        }
    }

    /// A10: the seeded status (t=4500) predates a doubt raised at t=4600, so
    /// the probe revival at t=5000 restores the lifecycle but caps the grade.
    /// Control: a confirmation of a never-doubted session keeps exact.
    func testProbeRevivalCapsAStatusThatPredatesTheDoubt() {
        let base = Date(timeIntervalSince1970: 5000)
        let doubt = Date(timeIntervalSince1970: 4600)
        for reason in [StaleReason.wake, .recovery, .processMissing] {
            var state = seed(.staleSuspected(reason: reason, since: doubt))
            state = Reducer.reduce(state, systemEvent(.livenessConfirmed, at: base))
            let record = state.sessions[tableKey.storageKey]!
            let fused = SessionProjector.project(record, now: base)
            let legacy = SessionProjector.projectLegacy(record, now: base)
            XCTAssertEqual(fused.lifecycle, .live, "\(reason)")
            XCTAssertEqual(fused.confidence, .heuristic, "\(reason)")
            XCTAssertEqual(fused.activity, .working, "\(reason)")
            XCTAssertEqual(legacy.lifecycle, .live, "\(reason)")
            XCTAssertEqual(legacy.confidence, .heuristic, "\(reason)")
        }
        var control = seed(.live)
        control = Reducer.reduce(control, systemEvent(.livenessConfirmed, at: base))
        let record = control.sessions[tableKey.storageKey]!
        XCTAssertEqual(SessionProjector.project(record, now: base).confidence, .exact)
        XCTAssertEqual(SessionProjector.projectLegacy(record, now: base).confidence, .exact)
    }

    func testFutureSkewedSlotBeyondToleranceIsNonAuthoritativeAndHookStopWins() {
        let now = Date(timeIntervalSince1970: 5_000)
        let future = now.addingTimeInterval(3_600)
        let otlpSensor = SensorID(kind: .openTelemetry, instance: "otlp-http")
        let hookSensor = SensorID(kind: .nativeHook)

        let futureSlot = SensorEvidence(
            sensor: otlpSensor,
            activity: .working,
            confidence: .exact,
            observedAt: future,
            activitySince: future,
            ingestSequence: 1,
            terminal: false)
        let liveness = LivenessEvidence(assessment: .live, source: .openTelemetry, observedAt: now)

        let aloneDecision = FusionEngine.decide(
            statusLedger: [otlpSensor.storageKey: futureSlot],
            liveness: liveness,
            now: now)
        XCTAssertEqual(aloneDecision.confidence, .unknown)
        XCTAssertEqual(aloneDecision.activity, .unknown)
        XCTAssertEqual(aloneDecision.lifecycle, .stale)

        let stopAtPlusOne = now.addingTimeInterval(1)
        let hookStopSlot = SensorEvidence(
            sensor: hookSensor,
            activity: .turnFinished,
            confidence: .exact,
            observedAt: stopAtPlusOne,
            activitySince: stopAtPlusOne,
            ingestSequence: 2,
            terminal: true,
            capabilities: [.activity, .terminal])
        let pairedDecision = FusionEngine.decide(
            statusLedger: [
                otlpSensor.storageKey: futureSlot,
                hookSensor.storageKey: hookStopSlot,
            ],
            liveness: LivenessEvidence(assessment: .live, source: .hook, observedAt: stopAtPlusOne),
            now: stopAtPlusOne)
        XCTAssertEqual(pairedDecision.activity, .turnFinished)
        XCTAssertEqual(pairedDecision.confidence, .exact)
        XCTAssertEqual(pairedDecision.lifecycle, .live)
    }
}
