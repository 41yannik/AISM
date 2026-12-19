import Foundation

/// Fixed TTLs of the fusion rules. Injectable for tests, defaults are the
/// product decision (spec section 2).
public struct ProjectionPolicy: Equatable, Sendable {
    public var hookFreshness: TimeInterval = 10
    /// An exact event outranks a newer weaker witness only while both describe
    /// effectively the same moment.
    public var authoritativeFreshness: TimeInterval = 10
    /// Exact sources inside this window have no trustworthy cross-source
    /// causal order when they disagree.
    public var exactConflictWindow: TimeInterval = 2
    public var runtimeConfidenceDecay: TimeInterval = 120
    public var openTelemetryConfidenceDecay: TimeInterval = 90
    public var wakeReconciliationWindow: TimeInterval = 30
    /// Grace after process probe miss before stale(processMissing).
    public var processMissingToStale: TimeInterval = 60
    /// Age of stale(processMissing) before state end by reconciliation.
    public var staleToEndedByReconciliation: TimeInterval = 5 * 60
    /// Presentation hide for stale(processMissing); not state end.
    public var processMissingHideAfter: TimeInterval = 90
    /// How long a stale session that carries NO process identity may stay
    /// before state end.
    ///
    /// The reconciliation rules end a session by watching its process, so a
    /// session whose process was never reported cannot be ended by them at
    /// all: it stays stale forever and its record is never eligible for the
    /// closed-session retention sweep. That is a slow leak of state rather
    /// than a wrong display. A real session comes back the moment its
    /// provider sends another sessionStart.
    public var unverifiableStaleToEnded: TimeInterval = 4 * 60 * 60
    /// Presentation hide when stale and unverifiable; not state end.
    public var unverifiableStaleHideAfter: TimeInterval = 30 * 60
    public var activityConfidenceDecay: TimeInterval = 10 * 60
    /// A transcript-backed status is re-confirmed every 60 s, so a MISSING
    /// refresh is itself information and can be acted on quickly. Hook-only
    /// providers keep the generous window above, because for them silence
    /// means nothing.
    public var localStoreConfidenceDecay: TimeInterval = 90

    /// Presentation-only rest threshold for a known-finished session.
    ///
    /// Measured basis (2026-08-04, script
    /// `Experiments/SessionTracking/scripts/measure-interturn-pauses.py`):
    /// 1638 finish-to-next-user-turn gaps across real provider files
    /// (`~/.grok/sessions` 60 files, `~/.codex/sessions` 109,
    /// `~/.claude/projects` 179, `~/.kimi-code/sessions` 29). Definition: gap
    /// from a structural turn-end marker (grok `turn_ended`, codex
    /// `task_complete`, claude last assistant message, kimi `step.end`) to the
    /// next genuine user turn start in the same transcript.
    /// ALL: p50 = 2.9 min, p75 = 9.8 min, p90 = 58 min, p95 = 3.3 h;
    /// cumulative resumes: 75.5% within 10 min, 85.6% within 30 min,
    /// 90.4% within 60 min.
    ///
    /// `finishedRestAfter` = 10 min ≈ p75: after 10 min of silence three
    /// quarters of all real resumes have already happened, so the finish is no
    /// longer a fresh result. It also equals `activityConfidenceDecay`, the
    /// policy's existing notion of activity-evidence freshness. Clock base is
    /// `activityChangedAt` (the finish instant); reaffirmation deliberately
    /// does not move that stamp (measured rows showed 82 m / 127 m durations
    /// while being re-stamped).
    public var finishedRestAfter: TimeInterval = 10 * 60

    /// Presentation-only relabel threshold: a finished session older than this
    /// is shown as "inaktiv" instead of "fertig", so a chat window that is free
    /// but has had nothing to do for a while is tellable apart from one that
    /// just answered.
    ///
    /// Same measured corpus and script as `finishedRestAfter`, which reports
    /// the 15 min mark directly rather than by interpolation: re-running it on
    /// 2026-08-15 gave 80.6% of resumes within 15 min (N=1816, the corpus has
    /// grown since the 1638-gap snapshot above). So at 15 min four out of five
    /// real resumes are past: the finish has stopped being a current result,
    /// while the row is still far from looking abandoned. 15 min =
    /// 1.5× `finishedRestAfter` gives a two-stage ramp: reorder at 10 min,
    /// relabel at 15 min. (`finishedRestAfter` sets `isResting`, which today
    /// only lowers the sort rank: the flag reaches the row models but no view
    /// reads it, so there is no visual dimming stage.)
    ///
    /// The spread across providers is wide (claude p75 10.5 min vs kimi
    /// p75 59 min), so this is a mix-level number; a per-provider threshold is
    /// the likely refinement (see adr-017).
    ///
    /// Clock base is `activityChangedAt` (the finish instant); reaffirmation
    /// deliberately does not move that stamp, so a re-stamped idle heartbeat
    /// cannot reset the clock.
    ///
    /// This is the relabel threshold before the separate retirement clock.
    public var finishedInactiveAfter: TimeInterval = 15 * 60

    /// Presentation-only retirement threshold for a known-finished session.
    ///
    /// The same measured corpus reports p90 = 58 min and 90.4% of resumptions
    /// within 60 min. Rounding to 60 min gives a stable product boundary: the
    /// row spends 45 min visibly "inactive" before leaving the panel. This
    /// never mutates lifecycle and applies only to `.turnFinished`; working,
    /// actionable and error states remain visible regardless of age. Fresh
    /// background activity temporarily suspends retirement because it is
    /// stronger evidence that the session is still doing useful work.
    public var finishedHideAfter: TimeInterval = 60 * 60

    /// How long a sub-agent transcript append keeps the "arbeitet im
    /// Hintergrund" presentation alive. 1.5× the scanner's 60 s background
    /// re-emit cadence — the same one-missed-tick-tolerant ratio that
    /// `localStoreConfidenceDecay` applies to `heartbeatInterval`: one missed
    /// re-emit must not drop the state, two in a row must. An agent that stays
    /// quiet longer than this inside a single long tool call falls back to
    /// "fertig" until its next append — a coverage gap, never a false
    /// confident claim.
    public var backgroundActiveWindow: TimeInterval = 90

    /// How far a background stamp may sit ahead of the observing clock before
    /// it stops counting as evidence about the present. Filesystem mtimes have
    /// 1 s granularity and the scan tick is 1 Hz, so an honest stamp can lead
    /// the projector's clock by up to ~2 s; anything beyond that is a clock
    /// correction or a restored file, and treating it as fresh would hold the
    /// signal confidently active into the future (review finding 2026-08-15).
    /// Static because the reducer needs the same line without carrying a
    /// policy instance.
    public static let backgroundClockSkewTolerance: TimeInterval = 2

    public init() {}

    public func ttl(for kind: SensorKind) -> TimeInterval {
        switch kind {
        case .runtimeAPI: return runtimeConfidenceDecay
        case .nativeHook: return activityConfidenceDecay
        case .openTelemetry: return openTelemetryConfidenceDecay
        case .localArtifact: return localStoreConfidenceDecay
        case .process, .window: return 30
        case .userInterface, .system, .unknown: return localStoreConfidenceDecay
        }
    }

    /// The coordinator schedules an end and the reducer checks it again
    /// against the current stale interval after asynchronous delivery.
    public func expiredLifecycleSensor(
        for assessment: LivenessAssessment, hasProcess: Bool, at now: Date
    ) -> SensorID? {
        guard case .staleSuspected(let reason, let since) = assessment else { return nil }
        let age = now.timeIntervalSince(since)
        if hasProcess {
            return reason == .processMissing && age >= staleToEndedByReconciliation ? .processLifecycle : nil
        }
        return age >= unverifiableStaleToEnded ? .unboundLifecycle : nil
    }
}

/// Fixed history-kind identifiers shared between reducer (writer) and
/// projector diagnostics (reader). Never free text.
public enum HistoryKinds {
    public static let suppressedProviderOverride = "suppressedProviderOverride"
}

public enum FusionRolloutMode: String, Codable, Equatable, Sendable {
    case legacy
    /// Both projections run; the legacy projection remains user-visible.
    case shadow
    case fusion
}

public struct ShadowFusionDiagnostics: Codable, Equatable, Sendable {
    public var comparedSessions: Int
    public var activityDifferences: Int
    public var confidenceDifferences: Int
    public var lifecycleDifferences: Int
    public var conflictDifferences: Int

    public init(
        comparedSessions: Int = 0,
        activityDifferences: Int = 0,
        confidenceDifferences: Int = 0,
        lifecycleDifferences: Int = 0,
        conflictDifferences: Int = 0
    ) {
        self.comparedSessions = comparedSessions
        self.activityDifferences = activityDifferences
        self.confidenceDifferences = confidenceDifferences
        self.lifecycleDifferences = lifecycleDifferences
        self.conflictDifferences = conflictDifferences
    }

    public static func + (
        lhs: ShadowFusionDiagnostics,
        rhs: ShadowFusionDiagnostics
    ) -> ShadowFusionDiagnostics {
        ShadowFusionDiagnostics(
            comparedSessions: lhs.comparedSessions + rhs.comparedSessions,
            activityDifferences: lhs.activityDifferences + rhs.activityDifferences,
            confidenceDifferences: lhs.confidenceDifferences + rhs.confidenceDifferences,
            lifecycleDifferences: lhs.lifecycleDifferences + rhs.lifecycleDifferences,
            conflictDifferences: lhs.conflictDifferences + rhs.conflictDifferences)
    }
}

public struct FusionDiagnostics: Equatable, Sendable {
    public var suppressedOverrides: Int
    public var decayedStatuses: Int
    public var expiredBindings: Int
    public var activeConflicts: Int
    public var observedSensors: Int

    public init(
        suppressedOverrides: Int,
        decayedStatuses: Int,
        expiredBindings: Int,
        activeConflicts: Int = 0,
        observedSensors: Int = 0
    ) {
        self.suppressedOverrides = suppressedOverrides
        self.decayedStatuses = decayedStatuses
        self.expiredBindings = expiredBindings
        self.activeConflicts = activeConflicts
        self.observedSensors = observedSensors
    }

    public static func + (lhs: FusionDiagnostics, rhs: FusionDiagnostics) -> FusionDiagnostics {
        FusionDiagnostics(
            suppressedOverrides: lhs.suppressedOverrides + rhs.suppressedOverrides,
            decayedStatuses: lhs.decayedStatuses + rhs.decayedStatuses,
            expiredBindings: lhs.expiredBindings + rhs.expiredBindings,
            activeConflicts: lhs.activeConflicts + rhs.activeConflicts,
            observedSensors: lhs.observedSensors + rhs.observedSensors)
    }
}

/// Pure, deterministic projection. The only clock is the `now` parameter:
/// same evidence + same now = identical EffectiveSession, always.
public enum SessionProjector {

    public static func project(
        _ record: SessionRecordV2, now: Date,
        policy: ProjectionPolicy = ProjectionPolicy()
    ) -> EffectiveSession {
        let meta = record.evidence.metadata

        let decision = FusionEngine.decide(
            statusLedger: record.evidence.statusLedger,
            liveness: record.evidence.liveness,
            livenessLedger: record.evidence.livenessLedger,
            now: now,
            policy: policy)

        // Liveness remains an independent facet and is included in the
        // decision rather than inferred from activity.
        let lifecycle = decision.lifecycle
        var closedAt = meta.closedAt
        switch record.evidence.liveness.assessment {
        case .live, .staleSuspected:
            break
        case .ended(_, let at):
            closedAt = at
        }

        let activity = decision.activity
        let confidence = decision.confidence
        let activityChangedAt = decision.activitySince ?? meta.lastObservedAt
        let lastObservedAt = max(meta.lastObservedAt, decision.observedAt ?? meta.lastObservedAt)

        // Rule 6: attention comes only from attention evidence.
        let attention = record.evidence.attention?.state ?? .seen
        let (staleReason, staleSince) = projectedStaleFields(
            from: record.evidence.liveness.assessment)

        return EffectiveSession(
            key: record.identity.key, cwd: meta.cwd, workspaceRoot: meta.workspaceRoot,
            tty: meta.tty,
            parentPID: meta.parentPID, processTree: meta.processTree,
            activity: activity, attention: attention, confidence: confidence,
            lifecycle: lifecycle, activityChangedAt: activityChangedAt,
            lastObservedAt: lastObservedAt, closedAt: closedAt,
            startedAt: meta.startedAt,
            firstPromptAt: meta.firstPromptAt,
            hostProgram: meta.hostProgram,
            fusionDecision: decision,
            staleReason: staleReason, staleSince: staleSince,
            hasProcessIdentity: record.identity.process != nil,
            backgroundActivityAt: meta.backgroundActivityAt,
            modelIdentity: meta.modelIdentity,
            backgroundCompletionUnverifiedAt: meta.backgroundCompletionUnverifiedAt,
            hasConfirmedProcessLoss: record.hasConfirmedProcessLoss,
            verifiedOpenRolloutAt: record.verifiedOpenRolloutAt)
    }

    /// One-release rollback projection. Shadow mode compares this materialized
    /// single slot with V3 without changing the user-visible status.
    public static func projectLegacy(
        _ record: SessionRecordV2,
        now: Date,
        policy: ProjectionPolicy = ProjectionPolicy()
    ) -> EffectiveSession {
        let meta = record.evidence.metadata
        let lifecycle: Lifecycle
        switch record.evidence.liveness.assessment {
        case .live: lifecycle = .live
        case .staleSuspected: lifecycle = .stale
        case .ended: lifecycle = .closed
        }
        let status = record.evidence.providerStatus
        let rawActivity = status?.activity ?? .unknown
        var confidence =
            status.map {
                displayConfidence(of: $0, now: now, policy: policy)
            } ?? .unknown
        if lifecycle == .stale, confidence == .exact { confidence = .heuristic }
        if record.evidence.liveness.processUnconfirmedSince != nil, confidence == .exact {
            confidence = .heuristic
        }
        if lifecycle == .closed, rawActivity == .working { confidence = .unknown }
        // Mirror FusionEngine: expired confidence never keeps a concrete
        // activity, and a process that is still alive does not keep the row
        // "live" once every status witness has aged out.
        let activity: ActivityState = confidence == .unknown ? .unknown : rawActivity
        var resolvedLifecycle = lifecycle
        if confidence == .unknown, status != nil, resolvedLifecycle == .live {
            resolvedLifecycle = .stale
        }
        let supporting = status.map { [$0.source.defaultSensorID] } ?? []
        let reason: FusionReason
        switch confidence {
        case .exact: reason = .authoritative
        case .heuristic: reason = .heuristic
        case .unknown: reason = status == nil ? .noEvidence : .expired
        }
        let decision = FusionDecision(
            activity: activity,
            lifecycle: resolvedLifecycle,
            confidence: confidence,
            score: confidence == .exact ? 1 : (confidence == .heuristic ? 0.65 : 0),
            supportingSensors: supporting,
            conflicts: [],
            reason: reason,
            observedAt: status?.observedAt,
            activitySince: confidence == .unknown ? nil : status?.activitySince,
            age: status.map { max(0, now.timeIntervalSince($0.observedAt)) })
        let closedAt: Date?
        if case .ended(_, let at) = record.evidence.liveness.assessment {
            closedAt = at
        } else {
            closedAt = meta.closedAt
        }
        let (staleReason, staleSince) = projectedStaleFields(
            from: record.evidence.liveness.assessment)
        return EffectiveSession(
            key: record.identity.key,
            cwd: meta.cwd,
            workspaceRoot: meta.workspaceRoot,
            tty: meta.tty,
            parentPID: meta.parentPID,
            processTree: meta.processTree,
            activity: activity,
            attention: record.evidence.attention?.state ?? .seen,
            confidence: confidence,
            lifecycle: resolvedLifecycle,
            activityChangedAt: (confidence == .unknown
                ? nil : status?.activitySince) ?? meta.lastObservedAt,
            lastObservedAt: max(meta.lastObservedAt, status?.observedAt ?? meta.lastObservedAt),
            closedAt: closedAt,
            startedAt: meta.startedAt,
            firstPromptAt: meta.firstPromptAt,
            hostProgram: meta.hostProgram,
            fusionDecision: decision,
            staleReason: staleReason,
            staleSince: staleSince,
            hasProcessIdentity: record.identity.process != nil,
            backgroundActivityAt: meta.backgroundActivityAt,
            modelIdentity: meta.modelIdentity,
            backgroundCompletionUnverifiedAt: meta.backgroundCompletionUnverifiedAt,
            hasConfirmedProcessLoss: record.hasConfirmedProcessLoss,
            verifiedOpenRolloutAt: record.verifiedOpenRolloutAt)
    }

    public static func shadowDiagnostics(
        _ record: SessionRecordV2,
        now: Date,
        policy: ProjectionPolicy = ProjectionPolicy()
    ) -> ShadowFusionDiagnostics {
        let legacy = projectLegacy(record, now: now, policy: policy)
        let fusion = project(record, now: now, policy: policy)
        return ShadowFusionDiagnostics(
            comparedSessions: 1,
            activityDifferences: legacy.activity == fusion.activity ? 0 : 1,
            confidenceDifferences: legacy.confidence == fusion.confidence ? 0 : 1,
            lifecycleDifferences: legacy.lifecycle == fusion.lifecycle ? 0 : 1,
            conflictDifferences: fusion.fusionDecision.conflicts.isEmpty ? 0 : 1)
    }

    /// Rule 7: conflicts stay visible. Aggregated by the app layer.
    public static func diagnostics(
        _ record: SessionRecordV2, now: Date,
        policy: ProjectionPolicy = ProjectionPolicy()
    ) -> FusionDiagnostics {
        let suppressed = record.history.entries
            .filter { $0.kind == HistoryKinds.suppressedProviderOverride }.count
        var decayed = 0
        if let status = record.evidence.providerStatus,
            displayConfidence(of: status, now: now, policy: policy) != baseConfidence(of: status)
        {
            decayed = 1
        }
        var expired = 0
        if let binding = record.evidence.windowBinding, binding.expiresAt <= now {
            expired = 1
        }
        let decision = FusionEngine.decide(
            statusLedger: record.evidence.statusLedger,
            liveness: record.evidence.liveness,
            livenessLedger: record.evidence.livenessLedger,
            now: now,
            policy: policy)
        return FusionDiagnostics(
            suppressedOverrides: suppressed,
            decayedStatuses: decayed,
            expiredBindings: expired,
            activeConflicts: decision.conflicts.count,
            observedSensors: record.evidence.statusLedger.count)
    }

    // MARK: Helpers

    /// Surfaces stale suspicion details for hide clocks (presentation only).
    private static func projectedStaleFields(
        from assessment: LivenessAssessment
    ) -> (StaleReason?, Date?) {
        if case .staleSuspected(let reason, let since) = assessment {
            return (reason, since)
        }
        return (nil, nil)
    }

    private static func baseConfidence(of status: ProviderStatusEvidence) -> Confidence {
        // Rule: heuristic classification is never exact; only hook-sourced
        // exact evidence projects as exact.
        (status.confidence == .exact && status.source == .hook) ? .exact : .heuristic
    }

    private static func displayConfidence(
        of status: ProviderStatusEvidence, now: Date, policy: ProjectionPolicy
    ) -> Confidence {
        let age = now.timeIntervalSince(status.observedAt)
        if status.source != .hook, age < -ProjectionPolicy.backgroundClockSkewTolerance {
            return .unknown
        }
        let base = baseConfidence(of: status)
        let window =
            status.source == .localStore
            ? policy.localStoreConfidenceDecay
            : policy.activityConfidenceDecay
        if age > 2 * window { return .unknown }
        if age > window { return base == .exact ? .heuristic : .unknown }
        return base
    }
}
