import XCTest
@testable import DomainCore

final class OTLPFutureTimestampTests: XCTestCase {
    func testClampedOTLPEventDoesNotBlockSubsequentHookStop() {
        let received = Date(timeIntervalSince1970: 10_000)
        let key = SessionKey(provider: "codex", providerSessionID: "otlp-1")
        let otlpWorking = SessionEvent(
            eventID: "otlp-work",
            schemaVersion: 2,
            source: .openTelemetry,
            sensorID: SensorID(kind: .openTelemetry, instance: "otlp-http"),
            providerVersion: nil,
            observedAt: received,
            receivedAt: received,
            observation: SessionObservation(key: key, cwd: "/tmp/p"),
            kind: .userPromptSubmit)

        var state = Reducer.reduce(.empty, otlpWorking)
        let immediateStop = SessionEvent(
            eventID: "hook-stop-immediate",
            schemaVersion: 2,
            source: .hook,
            observedAt: received.addingTimeInterval(1),
            receivedAt: received.addingTimeInterval(1),
            observation: SessionObservation(key: key, cwd: "/tmp/p"),
            kind: .stop(windowFocused: false))
        let immediateState = Reducer.reduce(state, immediateStop)
        XCTAssertEqual(
            immediateState.sessions[key.storageKey]?.evidence.providerStatus?.activity,
            .turnFinished)

        let hookStop = SessionEvent(
            eventID: "hook-stop",
            schemaVersion: 2,
            source: .hook,
            observedAt: received.addingTimeInterval(3),
            receivedAt: received.addingTimeInterval(3),
            observation: SessionObservation(key: key, cwd: "/tmp/p"),
            kind: .stop(windowFocused: false))
        state = Reducer.reduce(state, hookStop)

        let projected = SessionProjector.project(
            state.sessions[key.storageKey]!,
            now: received.addingTimeInterval(4))
        XCTAssertEqual(projected.activity, .turnFinished)
        XCTAssertEqual(projected.confidence, .exact)
    }

    func testClampingFutureEvidenceRewindsEveryPersistedTimestampChannel() throws {
        let loadTime = Date(timeIntervalSince1970: 5_000)
        let future = loadTime.addingTimeInterval(3_600)
        let key = SessionKey(provider: "codex", providerSessionID: "future-1")
        let sensor = SensorID(kind: .openTelemetry, instance: "otlp-http")
        let hookSensor = SensorID(kind: .nativeHook)

        var metadata = MetadataEvidence(
            cwd: "/tmp/p",
            workspaceRoot: "/tmp/p",
            tty: nil,
            parentPID: 42,
            processTree: [42],
            lastObservedAt: future,
            closedAt: future,
            startedAt: future,
            firstPromptAt: future,
            providerVersion: "1.0",
            parentSessionID: nil)
        metadata.parentLink = ParentLinkEvidence(
            parentSessionID: "root-1",
            sensor: sensor,
            confidence: .exact,
            observedAt: future,
            ingestSequence: 1)
        metadata.backgroundActivityAt = future
        metadata.backgroundCompletionUnverifiedAt = future
        if let model = ModelIdentityNormalizer.normalize(vendor: "openai", model: "gpt-5").identity {
            metadata.modelIdentityEvidence = ModelIdentityEvidence(
                identity: model,
                sensor: hookSensor,
                confidence: .exact,
                observedAt: future,
                ingestSequence: 2)
        }

        var identity = SessionIdentity(
            key: key,
            process: ProcessIdentity(pid: 42, startTimeMicros: 100))
        identity.processEvidence = ProcessIdentityEvidence(
            source: .hook,
            confidence: .exact,
            observedAt: future,
            ingestSequence: 1)

        let status = ProviderStatusEvidence(
            activity: .working,
            source: .openTelemetry,
            confidence: .exact,
            observedAt: future,
            activitySince: future,
            ingestSequence: 1,
            terminal: false)
        let sensorEntry = SensorEvidence(
            sensor: sensor,
            activity: .working,
            confidence: .exact,
            observedAt: future,
            activitySince: future,
            ingestSequence: 1,
            terminal: false)
        let liveness = LivenessEvidence(
            assessment: .staleSuspected(reason: .recovery, since: future),
            source: .openTelemetry,
            observedAt: future,
            processUnconfirmedSince: future)
        let livenessEntry = SensorLivenessEvidence(
            sensor: sensor,
            assessment: .live,
            observedAt: future,
            ingestSequence: 1)

        let record = SessionRecordV3(
            identity: identity,
            evidence: SessionEvidence(
                providerStatus: status,
                liveness: liveness,
                attention: AttentionEvidence(state: .unseen, source: .hook, observedAt: future),
                windowBinding: nil,
                metadata: metadata,
                statusLedger: [sensor.storageKey: sensorEntry],
                livenessLedger: [sensor.storageKey: livenessEntry]),
            history: BoundedEventHistory(
                entries: [HistoryEntry(at: future, kind: "userPromptSubmit", source: .hook)]))

        var state = MonitorState.empty
        state.sessions[key.storageKey] = record
        let clamped = Reducer.clampingFutureEvidence(state, to: loadTime)
        let restored = try XCTUnwrap(clamped.sessions[key.storageKey])

        XCTAssertEqual(restored.evidence.providerStatus?.observedAt, loadTime)
        XCTAssertEqual(restored.evidence.providerStatus?.activitySince, loadTime)
        XCTAssertEqual(restored.evidence.statusLedger[sensor.storageKey]?.observedAt, loadTime)
        XCTAssertEqual(restored.evidence.statusLedger[sensor.storageKey]?.activitySince, loadTime)
        XCTAssertEqual(restored.evidence.liveness.observedAt, loadTime)
        XCTAssertEqual(restored.evidence.liveness.processUnconfirmedSince, loadTime)
        XCTAssertEqual(
            restored.evidence.liveness.assessment,
            .staleSuspected(reason: .recovery, since: loadTime))
        XCTAssertEqual(restored.evidence.livenessLedger[sensor.storageKey]?.observedAt, loadTime)
        XCTAssertEqual(restored.evidence.attention?.observedAt, loadTime)
        XCTAssertEqual(restored.identity.processEvidence?.observedAt, loadTime)
        XCTAssertEqual(restored.evidence.metadata.lastObservedAt, loadTime)
        XCTAssertEqual(restored.evidence.metadata.closedAt, loadTime)
        XCTAssertEqual(restored.evidence.metadata.startedAt, loadTime)
        XCTAssertEqual(restored.evidence.metadata.firstPromptAt, loadTime)
        XCTAssertEqual(restored.evidence.metadata.backgroundActivityAt, loadTime)
        XCTAssertEqual(restored.evidence.metadata.backgroundCompletionUnverifiedAt, loadTime)
        XCTAssertEqual(restored.evidence.metadata.parentLink?.observedAt, loadTime)
        XCTAssertEqual(restored.evidence.metadata.modelIdentityEvidence?.observedAt, loadTime)
    }

    /// Lead 10: a future-stamped local event (+1 h) received after a hook Stop
    /// must not override the hook status and must not keep the session live
    /// after `sessionEnd` or `processMissing` in either legacy or fusion mode.
    func testFutureLocalEventNeverOverridesHookStopOrBlocksEndInBothProjections() throws {
        let base = Date(timeIntervalSince1970: 20_000)
        let key = SessionKey(provider: "claude-code", providerSessionID: "lead10-1")

        var state = MonitorState.empty
        state = Reducer.reduce(
            state,
            SessionEvent(
                eventID: "hook-stop",
                schemaVersion: 2,
                source: .hook,
                observedAt: base,
                receivedAt: base,
                observation: SessionObservation(key: key, cwd: "/tmp/p"),
                kind: .stop(windowFocused: false)))

        // Future-stamped local event (+1 h) arriving 1 s after hook Stop.
        state = Reducer.reduce(
            state,
            SessionEvent(
                eventID: "local-future-active",
                schemaVersion: 2,
                source: .localStore,
                observedAt: base.addingTimeInterval(3_600),
                receivedAt: base.addingTimeInterval(1),
                observation: SessionObservation(key: key, cwd: "/tmp/p"),
                kind: .localTurnActive))

        let midRecord = try XCTUnwrap(state.sessions[key.storageKey])
        let midLegacy = SessionProjector.projectLegacy(midRecord, now: base.addingTimeInterval(2))
        let midFusion = SessionProjector.project(midRecord, now: base.addingTimeInterval(2))
        XCTAssertEqual(midLegacy.activity, .turnFinished)
        XCTAssertEqual(midLegacy.confidence, .exact)
        XCTAssertEqual(midFusion.activity, .turnFinished)
        XCTAssertEqual(midFusion.confidence, .exact)

        // Branch A: sessionEnd at T+5 must close the row in both projections.
        let endedState = Reducer.reduce(
            state,
            SessionEvent(
                eventID: "hook-end",
                schemaVersion: 2,
                source: .hook,
                observedAt: base.addingTimeInterval(5),
                receivedAt: base.addingTimeInterval(5),
                observation: SessionObservation(key: key, cwd: "/tmp/p"),
                kind: .sessionEnd))
        let endedRecord = try XCTUnwrap(endedState.sessions[key.storageKey])
        XCTAssertEqual(
            SessionProjector.projectLegacy(endedRecord, now: base.addingTimeInterval(6)).lifecycle,
            .closed)
        XCTAssertEqual(
            SessionProjector.project(endedRecord, now: base.addingTimeInterval(6)).lifecycle,
            .closed)

        // Branch B: processMissing at T+5 must mark the row stale in both projections.
        let missingState = Reducer.reduce(
            state,
            SessionEvent(
                eventID: "local-missing",
                schemaVersion: 2,
                source: .localStore,
                observedAt: base.addingTimeInterval(5),
                receivedAt: base.addingTimeInterval(5),
                observation: SessionObservation(key: key, cwd: "/tmp/p"),
                kind: .processMissing))
        let missingRecord = try XCTUnwrap(missingState.sessions[key.storageKey])
        XCTAssertEqual(
            SessionProjector.projectLegacy(missingRecord, now: base.addingTimeInterval(6)).lifecycle,
            .stale)
        XCTAssertEqual(
            SessionProjector.project(missingRecord, now: base.addingTimeInterval(6)).lifecycle,
            .stale)
    }

    /// Lead 10 defense in depth: even if a record already holds future-stamped
    /// slots (e.g. backward clock step), legacy projection degrades confidence
    /// to `.unknown` and fusion ignores future `.live` liveness slots.
    func testFutureStampedSlotsProjectUnknownAndClosedInBothProjections() {
        let now = Date(timeIntervalSince1970: 30_000)
        let future = now.addingTimeInterval(3_600)
        let key = SessionKey(provider: "codex", providerSessionID: "lead10-slot")
        let localSensor = SensorID(kind: .localArtifact)
        let hookSensor = SensorID(kind: .nativeHook)

        let record = SessionRecordV3(
            identity: SessionIdentity(key: key, process: nil),
            evidence: SessionEvidence(
                providerStatus: ProviderStatusEvidence(
                    activity: .working,
                    source: .localStore,
                    confidence: .heuristic,
                    observedAt: future,
                    activitySince: future,
                    ingestSequence: 1,
                    terminal: false),
                liveness: LivenessEvidence(
                    assessment: .ended(reason: .sessionEnd, at: now.addingTimeInterval(-5)),
                    source: .hook,
                    observedAt: now.addingTimeInterval(-5)),
                attention: nil,
                windowBinding: nil,
                metadata: MetadataEvidence(
                    cwd: "/tmp/p",
                    workspaceRoot: "/tmp/p",
                    tty: nil,
                    parentPID: nil,
                    processTree: [],
                    lastObservedAt: now.addingTimeInterval(-5),
                    closedAt: now.addingTimeInterval(-5)),
                statusLedger: [
                    localSensor.storageKey: SensorEvidence(
                        sensor: localSensor,
                        activity: .working,
                        confidence: .heuristic,
                        observedAt: future,
                        activitySince: future,
                        ingestSequence: 1,
                        terminal: false)
                ],
                livenessLedger: [
                    localSensor.storageKey: SensorLivenessEvidence(
                        sensor: localSensor,
                        assessment: .live,
                        observedAt: future,
                        ingestSequence: 2),
                    hookSensor.storageKey: SensorLivenessEvidence(
                        sensor: hookSensor,
                        assessment: .ended(reason: .sessionEnd, at: now.addingTimeInterval(-5)),
                        observedAt: now.addingTimeInterval(-5),
                        ingestSequence: 1),
                ]),
            history: BoundedEventHistory(entries: []))

        let legacy = SessionProjector.projectLegacy(record, now: now)
        XCTAssertEqual(legacy.confidence, .unknown)
        XCTAssertEqual(legacy.lifecycle, .closed)

        let fusion = SessionProjector.project(record, now: now)
        XCTAssertEqual(fusion.confidence, .unknown)
        XCTAssertEqual(fusion.lifecycle, .closed)
    }
}
