import Foundation
import DomainCore
import LifecycleKit

public struct PredictionSample: Equatable, Sendable {
    public var at: TimeInterval
    public var truth: TrackingState
    public var predicted: TrackingState
    public var certainty: ObservationCertainty?

    public init(
        at: TimeInterval,
        truth: TrackingState,
        predicted: TrackingState,
        certainty: ObservationCertainty?
    ) {
        self.at = at
        self.truth = truth
        self.predicted = predicted
        self.certainty = certainty
    }
}

public struct ReplayOutput: Equatable, Sendable {
    public var samples: [PredictionSample]
    public var selectedObservations: Int
    public var selectedPayloadBytes: Int
    public var selectedBySource: [SensorKind: Int]
    public var duplicateObservations: Int
    public var staleObservations: Int

    public init(
        samples: [PredictionSample],
        selectedObservations: Int,
        selectedPayloadBytes: Int,
        selectedBySource: [SensorKind: Int],
        duplicateObservations: Int,
        staleObservations: Int
    ) {
        self.samples = samples
        self.selectedObservations = selectedObservations
        self.selectedPayloadBytes = selectedPayloadBytes
        self.selectedBySource = selectedBySource
        self.duplicateObservations = duplicateObservations
        self.staleObservations = staleObservations
    }
}

public enum ReplayEngine {
    public static func run(
        scenario: TrackingScenario,
        variant: TrackingVariant,
        sampleInterval: TimeInterval
    ) -> ReplayOutput {
        switch variant.engine {
        case .productionAISM:
            return ProductionAISMReplay.run(
                scenario: scenario, variant: variant, sampleInterval: sampleInterval)
        case .weightedFusion:
            return WeightedFusionReplay.run(
                scenario: scenario, variant: variant, sampleInterval: sampleInterval)
        }
    }
}

private enum WeightedFusionReplay {
    private static let epoch = Date(timeIntervalSince1970: 2_000_000_000)

    /// Sources that genuinely carry a session-end signal. A local artifact does
    /// not: its "gone" is roster absence, which production only turns into an
    /// end through the process-watching grace windows. Letting it end a session
    /// instantly here would hand the lab engine a capability the shipped path
    /// does not have and make the engine comparison meaningless.
    private static let endBearingSources: Set<SensorKind> = [
        .hook, .runtimeAPI, .openTelemetry, .acpBridge, .localProxy,
    ]

    static func run(
        scenario: TrackingScenario,
        variant: TrackingVariant,
        sampleInterval: TimeInterval
    ) -> ReplayOutput {
        let enabled = Set(variant.sources)
        let selected = scenario.observations
            .filter { enabled.contains($0.source) }
            .sorted {
                if $0.deliveredAt == $1.deliveredAt { return $0.id < $1.id }
                return $0.deliveredAt < $1.deliveredAt
            }
        var cursor = 0
        var ledger: [String: DomainCore.SensorEvidence] = [:]
        var liveness = LivenessEvidence(
            assessment: .live,
            source: .system,
            observedAt: epoch)
        var seenIDs = Set<String>()
        var duplicates = 0
        var stale = 0
        var samples: [PredictionSample] = []
        let policy = ProjectionPolicy()
        // Same reasoning as the production arm: not a sensor reading.
        let processGoneAt = scenario.observations
            .filter { $0.kind == .processExit }.map(\.observedAt).min()

        for time in stride(from: 0.0, through: scenario.duration, by: sampleInterval) {
            while cursor < selected.count, selected[cursor].deliveredAt <= time {
                let observation = selected[cursor]
                cursor += 1
                guard seenIDs.insert(observation.id).inserted else {
                    duplicates += 1
                    continue
                }
                let sensor = domainSensorID(observation.source)
                if let existing = ledger[sensor.storageKey],
                    observation.observedAt
                        < existing.observedAt.timeIntervalSince(epoch)
                {
                    stale += 1
                    continue
                }
                switch observation.kind {
                case .state:
                    guard let state = observation.state else { break }
                    if state == .closed {
                        guard endBearingSources.contains(observation.source) else { break }
                        liveness = LivenessEvidence(
                            assessment: .ended(
                                reason: .sessionEnd,
                                at: epoch.addingTimeInterval(observation.observedAt)),
                            source: eventSource(observation.source),
                            observedAt: epoch.addingTimeInterval(observation.observedAt))
                        break
                    }
                    guard let activity = activity(state) else { break }
                    ledger[sensor.storageKey] = DomainCore.SensorEvidence(
                        sensor: sensor,
                        activity: activity,
                        confidence: evidenceConfidence(observation.certainty),
                        observedAt: epoch.addingTimeInterval(observation.observedAt),
                        activitySince: epoch.addingTimeInterval(observation.observedAt),
                        ingestSequence: UInt64(cursor),
                        terminal: false,
                        capabilities: capabilities(state),
                        validFor: observation.validFor)
                case .heartbeat:
                    if var existing = ledger[sensor.storageKey],
                        existing.activity == .working
                    {
                        existing.observedAt = epoch.addingTimeInterval(observation.observedAt)
                        existing.validFor = observation.validFor
                        ledger[sensor.storageKey] = existing
                    } else if observation.state == .working {
                        ledger[sensor.storageKey] = DomainCore.SensorEvidence(
                            sensor: sensor,
                            activity: .working,
                            confidence: evidenceConfidence(observation.certainty),
                            observedAt: epoch.addingTimeInterval(observation.observedAt),
                            activitySince: epoch.addingTimeInterval(observation.observedAt),
                            ingestSequence: UInt64(cursor),
                            terminal: false,
                            capabilities: [.activity, .heartbeat],
                            validFor: observation.validFor)
                    }
                case .usage:
                    break
                case .processExit:
                    break
                }
            }

            // Mirrors LifecycleCoordinator's thresholds, which the production
            // arm reaches by running the coordinator itself.
            let alreadyEnded: Bool
            if case .ended = liveness.assessment { alreadyEnded = true } else { alreadyEnded = false }
            // Only a variant that has actually seen this session may end it.
            // The production arm gets this from `state.sessions[key]` being
            // empty; without the same guard a sensor set that observed nothing
            // would report the end of a session it never knew about.
            if let goneAt = processGoneAt, !alreadyEnded, !ledger.isEmpty {
                let staleAt = goneAt + policy.processMissingToStale
                let endAt = staleAt + policy.staleToEndedByReconciliation
                if time >= endAt {
                    liveness = LivenessEvidence(
                        assessment: .ended(
                            reason: .reconciliation, at: epoch.addingTimeInterval(endAt)),
                        source: .system,
                        observedAt: epoch.addingTimeInterval(endAt))
                } else if time >= staleAt {
                    liveness = LivenessEvidence(
                        assessment: .staleSuspected(
                            reason: .processMissing, since: epoch.addingTimeInterval(staleAt)),
                        source: .system,
                        observedAt: epoch.addingTimeInterval(staleAt))
                }
            }

            let prediction = FusionEngine.decide(
                statusLedger: ledger,
                liveness: liveness,
                now: epoch.addingTimeInterval(time))
            samples.append(
                PredictionSample(
                    at: time,
                    truth: truthState(in: scenario, at: time),
                    predicted: trackingState(prediction),
                    certainty: certainty(prediction.confidence)))
        }

        return ReplayOutput(
            samples: samples,
            selectedObservations: selected.count,
            selectedPayloadBytes: selected.reduce(0) { $0 + $1.payloadBytes },
            selectedBySource: countsBySource(selected),
            duplicateObservations: duplicates,
            staleObservations: stale)
    }

    private static func domainSensorID(_ source: SensorKind) -> DomainCore.SensorID {
        let kind: DomainCore.SensorKind
        switch source {
        case .runtimeAPI: kind = .runtimeAPI
        case .hook: kind = .nativeHook
        case .openTelemetry: kind = .openTelemetry
        case .localArtifact: kind = .localArtifact
        case .mcpHeartbeat: kind = .unknown
        case .acpBridge: kind = .runtimeAPI
        case .localProxy: kind = .unknown
        case .accountUsage: kind = .unknown
        }
        return DomainCore.SensorID(kind: kind, instance: source.rawValue)
    }

    private static func eventSource(_ source: SensorKind) -> EventSource {
        switch source {
        case .runtimeAPI, .acpBridge: return .runtimeAPI
        case .hook: return .hook
        case .openTelemetry: return .openTelemetry
        case .localArtifact: return .localStore
        case .mcpHeartbeat, .localProxy, .accountUsage: return .system
        }
    }

    private static func evidenceConfidence(
        _ certainty: ObservationCertainty
    ) -> EvidenceConfidence {
        certainty == .exact ? .exact : .heuristic
    }

    private static func capabilities(
        _ state: TrackingState
    ) -> Set<SensorCapability> {
        var result: Set<SensorCapability> = [.activity]
        if state == .needsPermission || state == .needsInput {
            result.insert(.needsInput)
        }
        if state == .closed { result.insert(.terminal) }
        return result
    }

    private static func activity(_ state: TrackingState) -> ActivityState? {
        switch state {
        case .unknown: return .unknown
        case .idle: return .idle
        case .working: return .working
        case .needsPermission: return .needsInput(.permission)
        case .needsInput: return .needsInput(.question)
        case .finished: return .turnFinished
        case .error: return .error
        case .closed: return nil
        }
    }

    private static func trackingState(_ decision: FusionDecision) -> TrackingState {
        if decision.lifecycle == .closed { return .closed }
        if decision.lifecycle == .stale { return .unknown }
        switch decision.activity {
        case .working: return .working
        case .needsInput(.permission): return .needsPermission
        case .needsInput: return .needsInput
        case .turnFinished: return .finished
        case .idle: return .idle
        case .error: return .error
        case .unknown: return .unknown
        }
    }

    private static func certainty(
        _ confidence: Confidence
    ) -> ObservationCertainty? {
        switch confidence {
        case .exact: return .exact
        case .heuristic: return .heuristic
        case .unknown: return nil
        }
    }
}

private enum ProductionAISMReplay {
    /// Matches `LifecycleDriver`'s default tick so the measured end latency is
    /// the product's cadence rather than the sample resolution.
    private static let lifecycleTick: TimeInterval = 30

    private static let epoch = Date(timeIntervalSince1970: 2_000_000_000)

    /// What each provider's local source can actually state, mirroring
    /// `SessionSourceKit`. The harness may not credit a variant with an answer
    /// the shipping adapter cannot produce, and it may not withhold one it can.
    ///
    /// - `claude-code`, `codex`: local artifacts expose turn phases only.
    ///   Native hook and controlled-runtime approval events are separate,
    ///   stronger sensors and are not credited to the artifact adapter.
    /// - `kimi-code`: no turn end is provable from `wire.jsonl` (`step.end` is
    ///   followed by another `step.begin` far more often than by a new prompt),
    ///   so it may say a session exists and is working, nothing more.
    /// - `grok`: the only one that can report a pending approval from a file,
    ///   because its hook contract has no event for one.
    private static let localStoreStates: [String: Set<TrackingState>] = [
        "claude-code": [.idle, .working, .finished],
        "codex": [.idle, .working, .finished],
        "kimi-code": [.idle, .working],
        "grok": [.idle, .working, .finished, .needsPermission],
    ]

    static func run(
        scenario: TrackingScenario,
        variant: TrackingVariant,
        sampleInterval: TimeInterval
    ) -> ReplayOutput {
        let enabled = Set(variant.sources)
        let selected = scenario.observations
            .filter { enabled.contains($0.source) && supports($0, provider: scenario.provider) }
            .sorted {
                if $0.deliveredAt == $1.deliveredAt { return $0.id < $1.id }
                return $0.deliveredAt < $1.deliveredAt
            }
        let key = SessionKey(provider: scenario.provider, providerSessionID: scenario.id)
        var cursor = 0
        var state = MonitorState.empty
        var samples: [PredictionSample] = []
        var duplicates = 0
        var stale = 0
        // The real end-detection state machine, driven exactly as the app drives
        // it. Without this a delayed or lost provider end event could never
        // reach `closed` in the recovery scenario.
        var lifecycle = LifecycleCoordinator()
        var lastTick = 0.0
        // Process death is a fact about the world, not a sensor reading, so it
        // bypasses the per-variant sensor filter: every variant observes the
        // same process exiting.
        let processExitAt = scenario.observations
            .filter { $0.kind == .processExit }.map(\.deliveredAt).min()

        for time in stride(from: 0.0, through: scenario.duration, by: sampleInterval) {
            while cursor < selected.count, selected[cursor].deliveredAt <= time {
                let observation = selected[cursor]
                cursor += 1
                let beforeCount = state.recentEventIDs.count
                guard let event = sessionEvent(from: observation, key: key) else { continue }
                let previousEvidenceAt = state.sessions[key.storageKey]?
                    .evidence.providerStatus?.observedAt
                state = Reducer.reduce(state, event)
                if state.recentEventIDs.count == beforeCount {
                    duplicates += 1
                } else if let previousEvidenceAt,
                    event.observedAt < previousEvidenceAt,
                    state.sessions[key.storageKey]?.evidence.providerStatus?.observedAt
                        == previousEvidenceAt
                {
                    stale += 1
                }
            }

            // Same cadence as the shipped driver (LifecycleDriver, 30 s), so the
            // measured end latency is the product's, not the lab's.
            if let record = state.sessions[key.storageKey], time - lastTick >= lifecycleTick {
                lastTick = time
                let now = epoch.addingTimeInterval(time)
                let snapshot = SessionSnapshot(
                    key: key,
                    assessment: record.evidence.liveness.assessment,
                    processIdentity: record.identity.process)
                for input in [
                    LifecycleInput.processCheckResult(
                        key: key, alive: !(processExitAt.map { time >= $0 } ?? false)),
                    .reconciliationTick,
                ] {
                    for event in lifecycle.handle(input, sessions: [snapshot], now: now) {
                        state = Reducer.reduce(state, event)
                    }
                }
            }

            let effective = state.sessions[key.storageKey].map {
                SessionProjector.project($0, now: epoch.addingTimeInterval(time))
            }
            samples.append(
                PredictionSample(
                    at: time,
                    truth: truthState(in: scenario, at: time),
                    predicted: trackingState(from: effective),
                    certainty: certainty(from: effective?.confidence)))
        }

        return ReplayOutput(
            samples: samples,
            selectedObservations: selected.count,
            selectedPayloadBytes: selected.reduce(0) { $0 + $1.payloadBytes },
            selectedBySource: countsBySource(selected),
            duplicateObservations: duplicates,
            staleObservations: stale)
    }

    /// The real support matrix, mirroring `ProviderIntegrationManager`:
    /// hooks everywhere, a controlled runtime bridge for Codex and Kimi via
    /// `aism launch`, OTLP for the providers AISM can configure, and local
    /// artifacts only where a verified adapter exists.
    private static let runtimeProviders = Set(["codex", "kimi-code"])
    private static let openTelemetryProviders = Set(
        ["codex", "gemini-cli", "claude-code"])

    private static func supports(
        _ observation: SensorObservation,
        provider: String
    ) -> Bool {
        switch observation.source {
        case .hook:
            return true
        case .runtimeAPI:
            // Production runtime bridges observe JSON-RPC lifecycle methods;
            // they never emit a freshness-only heartbeat.
            return runtimeProviders.contains(provider) && observation.kind == .state
        case .openTelemetry:
            return openTelemetryProviders.contains(provider) && observation.kind == .state
        case .localArtifact:
            guard let states = localStoreStates[provider] else { return false }
            // A heartbeat carries no value, only freshness, so it needs no
            // entry in the capability set.
            if observation.kind == .heartbeat { return true }
            guard let state = observation.state else { return false }
            // `closed` is never claimed by a file: end detection is the
            // lifecycle coordinator's job, not an artifact's.
            return states.contains(state)
        default:
            return false
        }
    }

    /// Lifecycle sources all describe the same transitions; only the sensor
    /// identity and the source differ, exactly as in production.
    private static func lifecycleKind(_ state: TrackingState) -> EventKind {
        switch state {
        case .unknown: return .metadataOnly
        case .idle: return .sessionStart
        case .working: return .userPromptSubmit
        case .needsPermission: return .notification(.permissionPrompt)
        case .needsInput: return .notification(.agentNeedsInput)
        case .finished: return .stop(windowFocused: false)
        case .error: return .stopFailure
        case .closed: return .sessionEnd
        }
    }

    private static func sessionEvent(
        from observation: SensorObservation,
        key: SessionKey
    ) -> SessionEvent? {
        let source: EventSource
        let sensorID: SensorID
        let kind: EventKind
        switch observation.source {
        case .hook:
            source = .hook
            sensorID = SensorID(kind: .nativeHook)
            guard let state = observation.state else { return nil }
            kind = lifecycleKind(state)
        case .runtimeAPI:
            source = .runtimeAPI
            sensorID = SensorID(kind: .runtimeAPI, instance: "controlled-runtime")
            guard let state = observation.state else { return nil }
            kind = lifecycleKind(state)
        case .openTelemetry:
            source = .openTelemetry
            sensorID = SensorID(kind: .openTelemetry, instance: "otlp-http")
            guard let state = observation.state else { return nil }
            kind = lifecycleKind(state)
        case .localArtifact:
            source = .localStore
            sensorID = SensorID(kind: .localArtifact)
            if observation.kind == .heartbeat {
                kind = .localHeartbeat
            } else {
                guard let state = observation.state else { return nil }
                switch state {
                case .idle:
                    kind = .localSessionObserved
                case .working:
                    kind = .localTurnActive
                case .finished:
                    kind = .localTurnIdle
                case .needsPermission:
                    // A local artifact CAN report a pending approval, for the
                    // providers whose hook contract has no event for it. The
                    // harness has no notion of the dwell threshold that guards
                    // this in production; it measures what the fusion and the
                    // reducer do with the wait once it is reported.
                    kind = .localTurnAwaitingPermission
                default:
                    return nil
                }
            }
        default:
            return nil
        }
        return SessionEvent(
            eventID: observation.id,
            schemaVersion: 2,
            source: source,
            sensorID: sensorID,
            providerVersion: nil,
            observedAt: epoch.addingTimeInterval(observation.observedAt),
            receivedAt: epoch.addingTimeInterval(observation.deliveredAt),
            // A liveness subject is required for end-by-reconciliation: without
            // a process identity the coordinator can only use the 4 h
            // unverifiable path, which no scenario is long enough to reach.
            observation: SessionObservation(
                key: key,
                cwd: "/fixture/\(key.provider)",
                parentPID: 4242,
                processTree: [4242],
                processStartTimeMicros: 1_000_000),
            kind: kind,
            // The fixture states how strong each observation is. Passing it
            // through is what makes both engines comparable: otherwise the
            // production arm silently upgrades recovery-grade telemetry to
            // exact and looks more confident than the evidence allows.
            evidenceConfidence: observation.certainty == .exact ? .exact : .heuristic)
    }

    private static func trackingState(from session: EffectiveSession?) -> TrackingState {
        guard let session else { return .unknown }
        if session.lifecycle == .closed { return .closed }
        if session.lifecycle == .stale { return .unknown }
        switch session.activity {
        case .working:
            return .working
        case .needsInput(.permission):
            return .needsPermission
        case .needsInput:
            return .needsInput
        case .turnFinished:
            return .finished
        case .idle:
            return .idle
        case .error:
            return .error
        case .unknown:
            return .unknown
        }
    }

    private static func certainty(from confidence: Confidence?) -> ObservationCertainty? {
        switch confidence {
        case .exact:
            return .exact
        case .heuristic:
            return .heuristic
        case .unknown, nil:
            return nil
        }
    }
}

func truthState(in scenario: TrackingScenario, at time: TimeInterval) -> TrackingState {
    scenario.truth.last(where: { $0.at <= time })?.state ?? .unknown
}

private func countsBySource(_ observations: [SensorObservation]) -> [SensorKind: Int] {
    observations.reduce(into: [:]) { counts, observation in
        counts[observation.source, default: 0] += 1
    }
}
