import Foundation
import DomainCore

public enum LifecycleInput: Equatable {
    case bootstrapCompleted
    case willSleep
    case didWake
    case reconciliationTick
    case processCheckResult(key: SessionKey, alive: Bool)
    case confirmedProcessExit(key: SessionKey)
}

/// Minimal per-session facts the coordinator needs; derived from the store
/// snapshot by the driver.
public struct SessionSnapshot: Equatable {
    public var key: SessionKey
    public var assessment: LivenessAssessment
    public var processIdentity: ProcessIdentity?
    public var hasExactAntigravityProcessBinding: Bool
    public var hasConfirmedProcessLoss: Bool

    public init(
        key: SessionKey, assessment: LivenessAssessment, processIdentity: ProcessIdentity?,
        hasExactAntigravityProcessBinding: Bool = false, hasConfirmedProcessLoss: Bool = false
    ) {
        self.key = key
        self.assessment = assessment
        self.processIdentity = processIdentity
        self.hasExactAntigravityProcessBinding = hasExactAntigravityProcessBinding
        self.hasConfirmedProcessLoss = hasConfirmedProcessLoss
    }
}

/// Deterministic lifecycle state machine. No clock, no system access: inputs
/// carry `now`, outputs are normalized system SessionEvents that flow through
/// the same SessionStore.apply path as hook events. UUIDs for event IDs are
/// the only nondeterminism (idempotency IDs, never ordering-relevant).
public struct LifecycleCoordinator {
    private struct MissingObservation {
        var processIdentity: ProcessIdentity
        var since: Date
    }

    private let policy: ProjectionPolicy
    /// First miss belongs to a concrete PID-plus-start-time identity. Reusing
    /// a provider session key for a new process must start a new grace period.
    private var missingSince: [SessionKey: MissingObservation] = [:]

    public init(policy: ProjectionPolicy = ProjectionPolicy()) {
        self.policy = policy
    }

    public mutating func handle(
        _ input: LifecycleInput, sessions: [SessionSnapshot], now: Date
    ) -> [SessionEvent] {
        let activeProcesses: [SessionKey: ProcessIdentity] = Dictionary(
            uniqueKeysWithValues: sessions.compactMap { session -> (SessionKey, ProcessIdentity)? in
                guard let identity = session.processIdentity,
                    session.assessment.isNotEnded
                else { return nil }
                return (session.key, identity)
            }
        )
        missingSince = missingSince.filter { key, observation in
            activeProcesses[key] == observation.processIdentity
        }

        switch input {
        case .bootstrapCompleted, .willSleep:
            return []

        case .didWake:
            // Rule: every believed-live session becomes suspect BEFORE any UI
            // refresh; positive evidence re-confirms within the window.
            return
                sessions
                .filter { if case .live = $0.assessment { return true } else { return false } }
                .map { event(.wake, for: $0.key, at: now) }

        case .reconciliationTick:
            // Only processMissing suspects age into an end; wake/recovery
            // suspects stay stale until positive or negative process evidence.
            //
            // Except when there can never BE process evidence. A session that
            // arrived without a process identity is invisible to every rule
            // below, so it would stay stale forever and never become eligible
            // for the closed-session sweep. That is a state leak, so after a
            // much longer window it ends too. It is not a verdict about the
            // session: a live one reopens on its provider's next sessionStart.
            return sessions.compactMap { session in
                guard
                    let sensor = policy.expiredLifecycleSensor(
                        for: session.assessment, hasProcess: session.processIdentity != nil, at: now)
                else { return nil }
                return event(.endedByReconciliation, for: session.key, at: now, sensor: sensor)
            }

        case .confirmedProcessExit(let key):
            guard let session = sessions.first(where: { $0.key == key }),
                session.assessment.isNotEnded,
                session.hasExactAntigravityProcessBinding,
                !session.hasConfirmedProcessLoss,
                let process = session.processIdentity
            else { return [] }
            // Immediate presentation loss, with the usual reversible stale
            // state and reconciliation retention. The receiver checks the
            // generation again in case a hook rebound the key during the probe.
            var loss = event(.processMissing, for: key, at: now, sensor: .confirmedProcessExit)
            loss.observation.parentPID = process.pid
            loss.observation.processStartTimeMicros = process.startTimeMicros
            return [loss]

        case .processCheckResult(let key, let alive):
            guard let session = sessions.first(where: { $0.key == key }) else { return [] }
            if case .ended = session.assessment { return [] }
            if alive {
                missingSince[key] = nil
                return [
                    event(
                        .livenessConfirmed,
                        for: key,
                        at: now,
                        sensor: .processLifecycle)
                ]
            }
            // "Process not found" is never an immediate verdict: app updates
            // and brief outages must not kill a session (spec 9.4).
            guard let processIdentity = session.processIdentity else { return [] }
            guard let observation = missingSince[key],
                observation.processIdentity == processIdentity
            else {
                missingSince[key] = MissingObservation(processIdentity: processIdentity, since: now)
                // The grace still waits before stale. The display must not
                // keep calling the row exact once the probe has failed.
                return [
                    event(
                        .processUnconfirmed,
                        for: key,
                        at: now,
                        sensor: .processLifecycle)
                ]
            }
            guard now.timeIntervalSince(observation.since) > policy.processMissingToStale else { return [] }
            if case .staleSuspected(reason: .processMissing, _) = session.assessment { return [] }
            return [
                event(
                    .processMissing,
                    for: key,
                    at: now,
                    sensor: .processLifecycle)
            ]
        }
    }

    private func event(
        _ kind: EventKind,
        for key: SessionKey,
        at now: Date,
        sensor: SensorID = SensorID(kind: .system)
    ) -> SessionEvent {
        SessionEvent(
            eventID: UUID().uuidString,
            schemaVersion: 1,
            source: .system,
            sensorID: sensor,
            providerVersion: nil,
            observedAt: now, receivedAt: now,
            observation: SessionObservation(key: key), kind: kind)
    }
}

private extension LivenessAssessment {
    var isNotEnded: Bool {
        if case .ended = self { return false }
        return true
    }
}
