import Foundation

/// Stable classes of local evidence. They are deliberately independent from a
/// provider so production behavior can be replayed by the offline benchmark.
public enum SensorKind: String, Codable, CaseIterable, Sendable {
    case runtimeAPI
    case nativeHook
    case openTelemetry
    case localArtifact
    case process
    case window
    case userInterface
    case system
    case unknown

    public var authority: Int {
        switch self {
        case .runtimeAPI: return 110
        case .nativeHook: return 100
        case .openTelemetry: return 85
        case .localArtifact: return 60
        case .process: return 40
        case .window: return 30
        case .userInterface: return 20
        case .system: return 10
        case .unknown: return 0
        }
    }
}

/// Identifies one sensor without retaining a socket, path, account or other
/// content-bearing value. `instance` is a fixed adapter identifier.
public struct SensorID: Hashable, Codable, Equatable, Sendable, Comparable {
    public var kind: SensorKind
    public var instance: String

    public init(kind: SensorKind, instance: String = "default") {
        self.kind = kind
        self.instance = instance
    }

    public static let processLifecycle = SensorID(kind: .process, instance: "lifecycle")
    public static let unboundLifecycle = SensorID(kind: .system, instance: "lifecycle")

    /// Kernel-confirmed loss of the exact bound AGY process generation.
    public static let confirmedProcessExit = SensorID(kind: .process, instance: "confirmed-exit")
    /// A Codex process was observed holding this exact rollout while the last
    /// structural turn marker still indicated work. Presence only, not status.
    public static let verifiedOpenRollout = SensorID(kind: .localArtifact, instance: "open-rollout")

    public var storageKey: String { "\(kind.rawValue):\(instance)" }

    public static func < (lhs: SensorID, rhs: SensorID) -> Bool {
        lhs.storageKey < rhs.storageKey
    }
}

public enum SensorCapability: String, Codable, CaseIterable, Hashable, Sendable {
    case activity
    case liveness
    case needsInput
    case terminal
    case heartbeat
    /// Projected into a parent's ledger by `SessionAggregation`. Never reaches
    /// disk: aggregation runs at read time and its output is not persisted.
    case subagentDerived
}

public extension ActivityState {
    /// States that block the session until the user acts. Only exact evidence
    /// may retract one: a heuristic witness that merely looks busier must not
    /// clear a pending prompt, because the cost of hiding it is a stalled
    /// session while the cost of showing it too long is a wasted glance.
    var blocksOnUser: Bool {
        switch self {
        case .needsInput, .error: return true
        case .working, .turnFinished, .idle, .unknown: return false
        }
    }

    /// How urgently a state needs the user. Used to arbitrate between a parent
    /// session and its subagents, where "newest" is the wrong answer: a busy
    /// child must never hide the parent's pending permission prompt.
    var attentionPriority: Int {
        switch self {
        case .needsInput: return 5
        case .error: return 4
        case .working: return 3
        case .turnFinished: return 2
        case .idle: return 1
        case .unknown: return 0
        }
    }
}

public enum SensorHealthReason: String, Codable, Equatable, Sendable {
    case noSignal
    case expired
    case malformedInput
    case configurationConflict
    case managedPolicy
    case unsupportedVersion
    case transportUnavailable
}

public enum SensorHealth: Codable, Equatable, Sendable {
    case healthy(lastEventAt: Date?)
    case degraded(reason: SensorHealthReason, lastEventAt: Date?)
    case blocked(reason: SensorHealthReason)
    case unsupported(reason: SensorHealthReason)
}

/// The latest status observation retained for one sensor. Prompt text, tool
/// arguments, transcript paths, account identifiers and credentials cannot be
/// represented by this type.
public struct SensorEvidence: Codable, Equatable, Sendable {
    public var sensor: SensorID
    public var activity: ActivityState
    public var confidence: EvidenceConfidence
    public var observedAt: Date
    public var activitySince: Date
    public var ingestSequence: UInt64
    public var terminal: Bool
    public var capabilities: Set<SensorCapability>
    /// Optional adapter-calibrated freshness. Nil uses ProjectionPolicy.
    public var validFor: TimeInterval?

    public init(
        sensor: SensorID,
        activity: ActivityState,
        confidence: EvidenceConfidence,
        observedAt: Date,
        activitySince: Date,
        ingestSequence: UInt64,
        terminal: Bool,
        capabilities: Set<SensorCapability> = [.activity],
        validFor: TimeInterval? = nil
    ) {
        self.sensor = sensor
        self.activity = activity
        self.confidence = confidence
        self.observedAt = observedAt
        self.activitySince = activitySince
        self.ingestSequence = ingestSequence
        self.terminal = terminal
        self.capabilities = capabilities
        self.validFor = validFor
    }
}

public struct SensorLivenessEvidence: Codable, Equatable, Sendable {
    public var sensor: SensorID
    public var assessment: LivenessAssessment
    public var observedAt: Date
    public var ingestSequence: UInt64

    public init(
        sensor: SensorID,
        assessment: LivenessAssessment,
        observedAt: Date,
        ingestSequence: UInt64
    ) {
        self.sensor = sensor
        self.assessment = assessment
        self.observedAt = observedAt
        self.ingestSequence = ingestSequence
    }
}

public enum FusionConflictReason: String, Codable, Equatable, Sendable {
    case simultaneousExactDisagreement
}

public struct FusionConflict: Codable, Equatable, Sendable {
    public var left: SensorID
    public var right: SensorID
    public var reason: FusionConflictReason

    public init(left: SensorID, right: SensorID, reason: FusionConflictReason) {
        self.left = left
        self.right = right
        self.reason = reason
    }
}

public enum FusionReason: String, Codable, Equatable, Sendable {
    case noEvidence
    case authoritative
    case consensus
    case heuristic
    case expired
    case conflict
}

/// Content-free explanation of the state selected by `FusionEngine`.
public struct FusionDecision: Codable, Equatable, Sendable {
    public var activity: ActivityState
    public var lifecycle: Lifecycle
    public var confidence: Confidence
    public var score: Double
    public var supportingSensors: [SensorID]
    public var conflicts: [FusionConflict]
    public var reason: FusionReason
    public var observedAt: Date?
    public var activitySince: Date?
    public var age: TimeInterval?

    public init(
        activity: ActivityState,
        lifecycle: Lifecycle,
        confidence: Confidence,
        score: Double,
        supportingSensors: [SensorID],
        conflicts: [FusionConflict],
        reason: FusionReason,
        observedAt: Date?,
        activitySince: Date?,
        age: TimeInterval?
    ) {
        self.activity = activity
        self.lifecycle = lifecycle
        self.confidence = confidence
        self.score = min(1, max(0, score))
        self.supportingSensors = supportingSensors.sorted()
        self.conflicts = conflicts
        self.reason = reason
        self.observedAt = observedAt
        self.activitySince = activitySince
        self.age = age
    }
}

public extension EventSource {
    var sensorKind: SensorKind {
        switch self {
        case .runtimeAPI: return .runtimeAPI
        case .hook: return .nativeHook
        case .openTelemetry: return .openTelemetry
        case .localStore: return .localArtifact
        case .ax: return .window
        case .ui: return .userInterface
        case .system: return .system
        }
    }

    var defaultSensorID: SensorID {
        SensorID(kind: sensorKind)
    }

    var defaultEvidenceConfidence: EvidenceConfidence {
        switch self {
        case .runtimeAPI, .hook, .openTelemetry: return .exact
        case .localStore, .ax, .ui, .system: return .heuristic
        }
    }
}

public extension ProviderStatusEvidence {
    var sensorEvidence: SensorEvidence {
        sensorEvidence(sensor: source.defaultSensorID)
    }

    func sensorEvidence(sensor: SensorID) -> SensorEvidence {
        SensorEvidence(
            sensor: sensor,
            activity: activity,
            confidence: confidence,
            observedAt: observedAt,
            activitySince: activitySince,
            ingestSequence: ingestSequence,
            terminal: terminal,
            capabilities: capabilities(for: activity, terminal: terminal))
    }

    private func capabilities(
        for activity: ActivityState,
        terminal: Bool
    ) -> Set<SensorCapability> {
        var result: Set<SensorCapability> = [.activity]
        if case .needsInput = activity { result.insert(.needsInput) }
        if terminal { result.insert(.terminal) }
        return result
    }
}

public extension LivenessEvidence {
    var sensorEvidence: SensorLivenessEvidence {
        SensorLivenessEvidence(
            sensor: source.defaultSensorID,
            assessment: assessment,
            observedAt: observedAt,
            ingestSequence: 0)
    }
}

/// Pure deterministic sensor fusion. It has no I/O and no hidden clock.
public enum FusionEngine {
    private struct Candidate {
        var evidence: SensorEvidence
        var displayConfidence: Confidence
        var age: TimeInterval
        var authoritativeNow: Bool
        /// Whether this witness may outrank a NEWER one. Exactness alone is not
        /// enough: it must also still describe roughly the present moment.
        var dominantNow: Bool
    }

    public static func decide(
        statusLedger: [String: SensorEvidence],
        liveness: LivenessEvidence,
        livenessLedger: [String: SensorLivenessEvidence] = [:],
        now: Date,
        policy: ProjectionPolicy = ProjectionPolicy()
    ) -> FusionDecision {
        let lifecycleDecision = projectedLifecycle(
            legacy: liveness,
            ledger: livenessLedger,
            now: now,
            policy: policy)
        let lifecycle = lifecycleDecision.lifecycle
        let witnesses = Array(statusLedger.values)
        let candidates =
            witnesses
            .filter { !isSuperseded($0, by: witnesses, now: now, policy: policy) }
            .map { candidate($0, now: now, policy: policy) }
        guard !candidates.isEmpty else {
            return FusionDecision(
                activity: .unknown, lifecycle: lifecycle, confidence: .unknown,
                score: 0, supportingSensors: [],
                conflicts: lifecycleDecision.conflicts,
                reason: lifecycleDecision.conflicts.isEmpty ? .noEvidence : .conflict,
                observedAt: nil, activitySince: nil, age: nil)
        }

        let ordered = candidates.sorted(by: sensorPrecedes)
        // Within one origin the newest exact witness wins, as it always has.
        // Across origins (a parent session and its aggregated subagents) that
        // rule is wrong: a busy child would hide the parent's pending
        // permission prompt. There, urgency decides and the root breaks ties.
        // For a ledger without subagent evidence there is exactly one origin,
        // so this is provably a no-op.
        var seenOrigins: Set<String> = []
        let originWinners = ordered.filter { seenOrigins.insert(originKey($0.evidence)).inserted }
        let selected = originWinners.dropFirst().reduce(originWinners[0]) { best, candidate in
            originPrecedes(candidate, best) ? candidate : best
        }
        let sameOrigin = ordered.filter {
            originKey($0.evidence) == originKey(selected.evidence)
        }

        if let competing = sameOrigin.first(where: {
            $0.evidence.sensor != selected.evidence.sensor
                && $0.authoritativeNow
                && $0.evidence.activity != selected.evidence.activity
                && abs(
                    $0.evidence.observedAt.timeIntervalSince(
                        selected.evidence.observedAt)) <= policy.exactConflictWindow
        }), selected.authoritativeNow {
            let conflict = FusionConflict(
                left: selected.evidence.sensor,
                right: competing.evidence.sensor,
                reason: .simultaneousExactDisagreement)
            var conflicts = lifecycleDecision.conflicts
            conflicts.append(conflict)
            return FusionDecision(
                activity: .unknown, lifecycle: lifecycle, confidence: .unknown,
                score: 0, supportingSensors: [], conflicts: conflicts, reason: .conflict,
                observedAt: max(selected.evidence.observedAt, competing.evidence.observedAt),
                activitySince: nil, age: min(selected.age, competing.age))
        }

        if !lifecycleDecision.conflicts.isEmpty {
            return FusionDecision(
                activity: .unknown, lifecycle: lifecycle, confidence: .unknown,
                score: 0, supportingSensors: [],
                conflicts: lifecycleDecision.conflicts, reason: .conflict,
                observedAt: selected.evidence.observedAt,
                activitySince: nil, age: selected.age)
        }

        // Only witnesses of the SAME session corroborate each other. A
        // subagent agreeing with its parent is a second session, not a second
        // sensor, and must not inflate the confidence of the parent's status.
        let supporters = sameOrigin.filter {
            $0.evidence.activity == selected.evidence.activity
                && $0.displayConfidence != .unknown
        }.map(\.evidence.sensor)
        var confidence = selected.displayConfidence
        if lifecycle == .stale, confidence == .exact { confidence = .heuristic }
        // A failed process probe has not yet earned stale, but it has earned
        // the right to stop saying "exact".
        if liveness.processUnconfirmedSince != nil, confidence == .exact {
            confidence = .heuristic
        }
        if lifecycle == .closed, selected.evidence.activity == .working {
            confidence = .unknown
        }
        let reason: FusionReason
        if confidence == .unknown {
            reason = .expired
        } else if supporters.count > 1 {
            reason = .consensus
        } else if confidence == .exact {
            reason = .authoritative
        } else {
            reason = .heuristic
        }
        // Expired evidence must not keep painting a concrete activity. A stale
        // terminal error with confidence=unknown looked like a live fault even
        // though every sensor TTL had elapsed (correctness over coverage).
        let activity: ActivityState =
            confidence == .unknown ? .unknown : selected.evidence.activity
        // A process that is still alive is not enough to claim "live status"
        // once every status witness has expired. Demote to stale so the row
        // cannot masquerade as an active session.
        var resolvedLifecycle = lifecycle
        if reason == .expired, resolvedLifecycle == .live {
            resolvedLifecycle = .stale
        }
        let baseScore: Double
        switch confidence {
        case .exact: baseScore = 1
        case .heuristic: baseScore = 0.65
        case .unknown: baseScore = 0
        }
        let consensusBonus =
            confidence == .exact
            ? 0 : min(0.1, Double(max(0, supporters.count - 1)) * 0.05)
        return FusionDecision(
            activity: activity,
            lifecycle: resolvedLifecycle,
            confidence: confidence,
            score: baseScore + consensusBonus,
            supportingSensors: supporters,
            conflicts: lifecycleDecision.conflicts,
            reason: reason,
            observedAt: selected.evidence.observedAt,
            activitySince: confidence == .unknown ? nil : selected.evidence.activitySince,
            age: selected.age)
    }

    /// Ordering inside one session: freshest exact witness first.
    private static func sensorPrecedes(_ lhs: Candidate, _ rhs: Candidate) -> Bool {
        if lhs.dominantNow != rhs.dominantNow {
            return lhs.dominantNow && !rhs.dominantNow
        }
        // Expired evidence never outranks valid evidence, however recent it is.
        // Without this an aged-out witness would win on `observedAt` alone and
        // turn a still-valid exact status into `unknown`.
        let lhsKnown = lhs.displayConfidence != .unknown
        let rhsKnown = rhs.displayConfidence != .unknown
        if lhsKnown != rhsKnown { return lhsKnown }
        if lhs.evidence.observedAt != rhs.evidence.observedAt {
            return lhs.evidence.observedAt > rhs.evidence.observedAt
        }
        if lhs.evidence.sensor.kind.authority != rhs.evidence.sensor.kind.authority {
            return lhs.evidence.sensor.kind.authority > rhs.evidence.sensor.kind.authority
        }
        return lhs.evidence.sensor < rhs.evidence.sensor
    }

    /// Ordering between the winners of different sessions on one visible row.
    /// Live evidence beats expired evidence, then urgency decides, then the
    /// root session, then the intra-session order for full determinism.
    private static func originPrecedes(_ lhs: Candidate, _ rhs: Candidate) -> Bool {
        let lhsKnown = lhs.displayConfidence != .unknown
        let rhsKnown = rhs.displayConfidence != .unknown
        if lhsKnown != rhsKnown { return lhsKnown }
        let lhsPriority = lhs.evidence.activity.attentionPriority
        let rhsPriority = rhs.evidence.activity.attentionPriority
        if lhsPriority != rhsPriority { return lhsPriority > rhsPriority }
        let lhsKey = originKey(lhs.evidence)
        let rhsKey = originKey(rhs.evidence)
        if lhsKey.isEmpty != rhsKey.isEmpty { return lhsKey.isEmpty }
        if lhsKey != rhsKey { return lhsKey < rhsKey }
        return sensorPrecedes(lhs, rhs)
    }

    /// Empty for the row's own session; otherwise the stable `subagent-<index>`
    /// prefix that `SessionAggregation` writes into the projected instance.
    private static func originKey(_ evidence: SensorEvidence) -> String {
        guard evidence.capabilities.contains(.subagentDerived) else { return "" }
        let parts = evidence.sensor.instance.split(
            separator: "-", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return evidence.sensor.instance }
        return "\(parts[0])-\(parts[1])"
    }

    /// A witness that a clearly newer one contradicts has been refuted, and a
    /// refuted witness must not come back to life once its refutation ages out.
    /// Otherwise a finished turn reverts to "working" the moment the evidence
    /// that ended it expires, which is worse than admitting `unknown`.
    ///
    /// "Clearly newer" is `authoritativeFreshness`: inside that window the two
    /// describe effectively the same moment, and the simultaneous-disagreement
    /// conflict rule below is what must decide instead.
    private static func isSuperseded(
        _ evidence: SensorEvidence,
        by witnesses: [SensorEvidence],
        now: Date,
        policy: ProjectionPolicy
    ) -> Bool {
        witnesses.contains { supersedes($0, evidence, now: now, policy: policy) }
    }

    /// `later` refutes `earlier` when it is clearly newer, says something else,
    /// sits within the honest clock bound, and is allowed to retract it: a
    /// blocking state only ever yields to exact evidence.
    private static func supersedes(
        _ later: SensorEvidence,
        _ earlier: SensorEvidence,
        now: Date,
        policy: ProjectionPolicy
    ) -> Bool {
        guard later.sensor != earlier.sensor,
            originKey(later) == originKey(earlier),
            later.activity != earlier.activity,
            now.timeIntervalSince(later.observedAt)
                >= -ProjectionPolicy.backgroundClockSkewTolerance,
            later.observedAt.timeIntervalSince(earlier.observedAt)
                > policy.authoritativeFreshness
        else { return false }
        return !earlier.activity.blocksOnUser || later.confidence == .exact
    }

    private static func candidate(
        _ evidence: SensorEvidence,
        now: Date,
        policy: ProjectionPolicy
    ) -> Candidate {
        let rawAge = now.timeIntervalSince(evidence.observedAt)
        if rawAge < -ProjectionPolicy.backgroundClockSkewTolerance {
            return Candidate(
                evidence: evidence,
                displayConfidence: .unknown,
                age: 0,
                authoritativeNow: false,
                dominantNow: false)
        }
        let age = max(0, rawAge)
        let ttl = evidence.validFor ?? policy.ttl(for: evidence.sensor.kind)
        let display: Confidence
        switch evidence.confidence {
        case .exact:
            if age <= ttl { display = .exact } else if age <= 2 * ttl { display = .heuristic } else { display = .unknown }
        case .heuristic:
            display = age <= ttl ? .heuristic : .unknown
        }
        return Candidate(
            evidence: evidence,
            displayConfidence: display,
            age: age,
            // Whether this witness is shown as exact. Decoupled from ranking on
            // purpose: a newer weak witness still cannot steal the "exact"
            // label, it can only take the activity when it is clearly newer.
            authoritativeNow: display == .exact,
            // `authoritativeFreshness`, applied at last. Granting dominance for
            // the whole TTL let a hook witness from minutes ago outrank fresh
            // contradicting evidence from every other sensor, which is how a
            // finished turn kept rendering as "working" until the hook TTL ran
            // out. Beyond this window the newest witness decides the activity
            // and the confidence honestly follows that witness.
            //
            // A blocking state is the exception and keeps its full TTL: only
            // exact evidence may retract a pending prompt, and the supersession
            // rule above already refuses to let anything weaker do it.
            dominantNow: display == .exact
                && (age <= policy.authoritativeFreshness || evidence.activity.blocksOnUser))
    }

    private static func projectedLifecycle(
        legacy: LivenessEvidence,
        ledger: [String: SensorLivenessEvidence],
        now: Date,
        policy: ProjectionPolicy
    ) -> (lifecycle: Lifecycle, conflicts: [FusionConflict]) {
        func legacyLifecycle() -> Lifecycle {
            if case .ended = legacy.assessment { return .closed }
            if case .live = legacy.assessment,
                legacy.source != .hook,
                now.timeIntervalSince(legacy.observedAt)
                    < -ProjectionPolicy.backgroundClockSkewTolerance
            {
                return .stale
            }
            return projectedLifecycle(legacy.assessment)
        }
        guard !ledger.isEmpty else {
            return (legacyLifecycle(), [])
        }
        let exactKinds: Set<SensorKind> = [.runtimeAPI, .nativeHook, .openTelemetry]
        let honest = ledger.values.filter { entry in
            // Holding a rollout preserves presentation of an uncertain row,
            // but says nothing about whether the provider ended its session.
            if entry.sensor == .verifiedOpenRollout { return false }
            if case .live = entry.assessment, entry.sensor.kind != .nativeHook {
                return now.timeIntervalSince(entry.observedAt)
                    >= -ProjectionPolicy.backgroundClockSkewTolerance
            }
            return true
        }
        let ordered = honest.sorted { lhs, rhs in
            if lhs.observedAt != rhs.observedAt { return lhs.observedAt > rhs.observedAt }
            // Equal provider timestamps are common after ISO-8601 round trips.
            // The reducer sequence is the causal tie-breaker: a fresh hook
            // received after restart must be able to clear recovery-stale,
            // while a later session-end still wins over an earlier live event.
            if lhs.ingestSequence != rhs.ingestSequence {
                return lhs.ingestSequence > rhs.ingestSequence
            }
            let lhsSeverity = lifecycleSeverity(lhs.assessment)
            let rhsSeverity = lifecycleSeverity(rhs.assessment)
            if lhsSeverity != rhsSeverity { return lhsSeverity > rhsSeverity }
            let lhsExact = exactKinds.contains(lhs.sensor.kind)
            let rhsExact = exactKinds.contains(rhs.sensor.kind)
            if lhsExact != rhsExact { return lhsExact && !rhsExact }
            if lhs.sensor.kind.authority != rhs.sensor.kind.authority {
                return lhs.sensor.kind.authority > rhs.sensor.kind.authority
            }
            return lhs.sensor < rhs.sensor
        }
        guard let selected = ordered.first else {
            return (legacyLifecycle(), [])
        }
        let selectedExact = exactKinds.contains(selected.sensor.kind)
        if selectedExact,
            let competing = ordered.dropFirst().first(where: {
                exactKinds.contains($0.sensor.kind)
                    && projectedLifecycle($0.assessment)
                        != projectedLifecycle(selected.assessment)
                    && abs($0.observedAt.timeIntervalSince(selected.observedAt))
                        <= policy.exactConflictWindow
            })
        {
            return (
                .stale,
                [
                    FusionConflict(
                        left: selected.sensor,
                        right: competing.sensor,
                        reason: .simultaneousExactDisagreement)
                ]
            )
        }
        return (projectedLifecycle(selected.assessment), [])
    }

    private static func projectedLifecycle(_ assessment: LivenessAssessment) -> Lifecycle {
        switch assessment {
        case .live: return .live
        case .staleSuspected: return .stale
        case .ended: return .closed
        }
    }

    private static func lifecycleSeverity(_ assessment: LivenessAssessment) -> Int {
        switch assessment {
        case .ended: return 2
        case .staleSuspected: return 1
        case .live: return 0
        }
    }
}
