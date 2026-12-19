import Foundation

/// Pure state transition, v2: the reducer writes EVIDENCE, never display
/// state. Ordering guard: strictly older events never overwrite newer
/// evidence of the same kind; equal timestamps resolve in FIFO apply order.
public enum Reducer {

    /// Providers whose background work has no observable completion edge.
    /// Claude Code: neither the hook allowlist (no SubagentStart/Stop), the
    /// sub-agent transcript, nor the task-output holder carries a terminal
    /// marker (ADR-018, ADR-022), so silence after background work is
    /// recorded as "completion unverified", never as "finished". Grok is
    /// absent on purpose: its tracker reports exact running/completed edges.
    public static let providersWithoutBackgroundCompletionEdge: Set<String> = ["claude-code"]

    public static func reduce(
        _ state: MonitorState, _ event: SessionEvent,
        policy: ProjectionPolicy = ProjectionPolicy()
    ) -> MonitorState {
        guard !state.recentEventIDs.contains(event.eventID) else { return state }

        // Never let a future-stamped observation (clock skew or provider file
        // ahead of the receive/scan clock) outrank fresher hooks or block
        // subsequent sessionEnd / processMissing transitions. `.localBackgroundActive`
        // keeps its own stricter rejection guard below.
        var event = event
        if event.kind != .localBackgroundActive, event.observedAt > event.receivedAt {
            event.observedAt = event.receivedAt
        }

        var next = state
        next.recentEventIDs.insert(event.eventID, limit: MonitorState.maxRecentEventIDs)
        if next.appliedSequence < UInt64.max {
            next.appliedSequence += 1
        }

        let storageKey = event.observation.key.storageKey
        if event.kind == .endedByReconciliation, event.source == .system,
            event.sensorID == .processLifecycle || event.sensorID == .unboundLifecycle
        {
            guard let record = next.sessions[storageKey],
                policy.expiredLifecycleSensor(
                    for: record.evidence.liveness.assessment,
                    hasProcess: record.identity.process != nil, at: event.observedAt) == event.sensorID
            else { return state }
        }
        if event.kind == .endedByReconciliation,
            let liveness = next.sessions[storageKey]?.evidence.liveness
        {
            // Reject the whole claim before it can touch closedAt or the ledger.
            if event.observedAt < liveness.observedAt { return state }
            if event.source == .system, event.observedAt == liveness.observedAt,
                case .live = liveness.assessment
            {
                return state
            }
        }
        if event.kind == .processMissing, event.sensorID == .confirmedProcessExit {
            // The driver took its snapshot before the kernel call. A hook may
            // have rebound the key or supplied newer evidence in the meantime.
            guard event.source == .system,
                let record = next.sessions[storageKey],
                record.hasExactAntigravityProcessBinding,
                let process = record.identity.process,
                process.pid == event.observation.parentPID,
                process.startTimeMicros == event.observation.processStartTimeMicros,
                record.evidence.liveness.observedAt <= event.observedAt,
                let binding = record.identity.processEvidence,
                binding.observedAt <= event.observedAt
            else { return state }
            if record.evidence.livenessLedger.values.contains(where: { evidence in
                guard case .live = evidence.assessment else { return false }
                switch evidence.sensor.kind {
                case .nativeHook, .runtimeAPI, .openTelemetry:
                    return event.observedAt.timeIntervalSince(evidence.observedAt) <= policy.authoritativeFreshness
                default: return false
                }
            }) {
                // A fresh provider report contradicts the failed binding.
                // Retain the ordinary doubt signal until a later probe settles it.
                event.kind = .processUnconfirmed
            }
        }
        if event.sensorID == .verifiedOpenRollout {
            // The local scanner has verified this precise process/file pair.
            // A delayed scan must not qualify a new generation or revive lost
            // or ended sessions. Only presentation presence is refreshed.
            guard event.kind == .metadataOnly, event.source == .localStore,
                var record = next.sessions[storageKey],
                record.identity.key.provider == "codex",
                case .live = record.evidence.liveness.assessment,
                record.evidence.providerStatus?.activity == .working,
                let process = record.identity.process,
                process.pid == event.observation.parentPID,
                process.startTimeMicros == event.observation.processStartTimeMicros,
                let binding = record.identity.processEvidence,
                binding.observedAt <= event.observedAt,
                record.evidence.livenessLedger[event.sensorID.storageKey].map({
                    $0.observedAt <= event.observedAt
                }) ?? true
            else { return state }
            // Store only the independently clocked presence witness. Neither
            // process metadata nor status/liveness clocks are refreshed: a
            // delayed provider SessionEnd must still be able to close the row.
            record.evidence.livenessLedger[event.sensorID.storageKey] = SensorLivenessEvidence(
                sensor: event.sensorID, assessment: .live, observedAt: event.observedAt,
                ingestSequence: next.appliedSequence)
            next.sessions[storageKey] = record
            return next
        }
        var record = next.sessions[storageKey] ?? makeRecord(from: event)
        if event.kind == .sessionStart, case .ended = record.evidence.liveness.assessment {
            // A weak start must not advance the hook clock past a valid restart.
            guard event.source.defaultEvidenceConfidence == .exact,
                event.evidenceConfidence != .heuristic
            else { return state }
        }
        applyMetadata(
            &record, from: event, sequence: next.appliedSequence, policy: policy)
        applyKind(&record, event: event, sequence: next.appliedSequence, policy: policy)
        next.sessions[storageKey] = record
        return next
    }

    // MARK: Record bootstrap

    private static func makeRecord(from event: SessionEvent) -> SessionRecordV2 {
        SessionRecordV2(
            identity: SessionIdentity(key: event.observation.key, process: nil),
            evidence: SessionEvidence(
                providerStatus: nil,
                liveness: LivenessEvidence(
                    assessment: .live, source: event.source,
                    observedAt: event.observedAt),
                attention: nil,
                windowBinding: nil,
                metadata: MetadataEvidence(
                    cwd: event.observation.cwd ?? "",
                    workspaceRoot: event.observation.workspaceRoot,
                    tty: nil,
                    parentPID: nil,
                    processTree: [],
                    lastObservedAt: event.observedAt, closedAt: nil)),
            history: BoundedEventHistory(entries: []))
    }

    private static func applyMetadata(
        _ record: inout SessionRecordV2,
        from event: SessionEvent,
        sequence: UInt64,
        policy: ProjectionPolicy
    ) {
        if let cwd = event.observation.cwd, !cwd.isEmpty { record.evidence.metadata.cwd = cwd }
        if let workspaceRoot = event.observation.workspaceRoot, !workspaceRoot.isEmpty {
            record.evidence.metadata.workspaceRoot = workspaceRoot
        }
        let acceptsProcess = applyProcessIdentity(&record, from: event, sequence: sequence)
        if acceptsProcess, let tty = event.observation.tty { record.evidence.metadata.tty = tty }
        if acceptsProcess, let parentPID = event.observation.parentPID {
            record.evidence.metadata.parentPID = parentPID
        }
        if acceptsProcess, !event.observation.processTree.isEmpty {
            // A local roster knows the agent PID, but not necessarily its
            // complete ancestry. It used to overwrite the exact hook chain
            // `agent -> extension host -> editor` with `[agent]` on the next
            // polling tick. Window correlation therefore worked immediately
            // after a hook and became ambiguous again moments later.
            //
            // Exact/runtime observations may refresh the chain. Heuristic
            // local-store evidence may fill a gap or add strictly more
            // ancestry, but never reduce already known evidence.
            let current = record.evidence.metadata.processTree
            if event.source != .localStore
                || current.isEmpty
                || event.observation.processTree.count > current.count
            {
                record.evidence.metadata.processTree = event.observation.processTree
            }
        }
        if let providerVersion = event.providerVersion,
            !providerVersion.isEmpty
        {
            record.evidence.metadata.providerVersion = providerVersion
        }
        applyParentLink(
            &record.evidence.metadata, from: event, sequence: sequence, policy: policy)
        // Frozen at first sight: a session starts once.
        if record.evidence.metadata.startedAt == nil {
            record.evidence.metadata.startedAt = event.observation.startedAt
        }
        // Same rule for the host locator. It is captured at SessionStart, so
        // every later event carries nil, and nil must never erase it.
        if record.evidence.metadata.hostProgram == nil,
            let program = event.observation.hostProgram
        {
            record.evidence.metadata.hostProgram = program
        }
        if record.evidence.metadata.hostWindowToken == nil,
            let token = event.observation.hostWindowToken
        {
            record.evidence.metadata.hostWindowToken = token
        }
        applyModelIdentity(
            &record.evidence.metadata,
            from: event,
            sequence: sequence,
            policy: policy)
        // Hook clock only (late-guard is hook-scoped, same as v1).
        //
        // DO NOT add .localStore here. `isLateHook` compares against this
        // timestamp, and the local heartbeat runs continuously; letting it
        // advance the clock would park lastObservedAt at ~now forever and make
        // EVERY hook event look late, silently disabling the exact source.
        // Guarded by testLocalStoreDoesNotAdvanceLastObservedAtSoHooksStayLive.
        //
        // The one non-hook writer is the revival cap in `writeLiveness`: when
        // a doubted session comes back live, it pins this clock just past the
        // doubt point, once, so pre-doubt hooks delivered afterwards are late.
        if event.source == .hook {
            record.evidence.metadata.lastObservedAt =
                max(record.evidence.metadata.lastObservedAt, event.observedAt)
        }
    }

    /// Identity and its navigation ancestry share one admission decision.
    /// Activity timestamps cannot order metadata-only claims, and process
    /// probes must not keep advancing this clock and suppressing real hooks.
    private static func applyProcessIdentity(
        _ record: inout SessionRecordV3, from event: SessionEvent, sequence: UInt64
    ) -> Bool {
        // A process/window probe and UI actions can report presence, never
        // establish which provider session owns a PID (even if fields leak in).
        guard
            event.source == .hook || event.source == .runtimeAPI
                || event.source == .openTelemetry || event.source == .localStore
        else { return false }
        let confidence = min(
            event.source.defaultEvidenceConfidence,
            event.evidenceConfidence ?? event.source.defaultEvidenceConfidence)
        if case .ended = record.evidence.liveness.assessment {
            guard event.kind == .sessionStart, confidence == .exact,
                event.observedAt >= record.evidence.metadata.lastObservedAt,
                event.observedAt >= record.evidence.liveness.observedAt
            else { return false }
        }
        guard let start = event.observation.processStartTimeMicros,
            let pid = event.observation.processTree.first ?? event.observation.parentPID,
            start > 0, pid > 0
        else {
            // Sparse metadata must neither erase a binding nor swap its tree.
            return record.identity.process == nil
                && event.observedAt >= record.evidence.metadata.lastObservedAt
        }
        let candidate = ProcessIdentity(pid: pid, startTimeMicros: start)
        if let current = record.identity.processEvidence {
            guard event.observedAt >= current.observedAt,
                confidence >= current.confidence
            else { return false }
        } else if record.identity.process != nil {
            // Pre-V6 state has no ordering coordinates. Preserve the binding
            // until exactly corroborated. Weak corroboration must not turn an
            // unknown legacy authority into heuristic authority, which would
            // let the next weak conflicting claim replace it in two steps.
            guard event.observedAt >= record.evidence.metadata.lastObservedAt,
                confidence == .exact
            else { return false }
        }
        let changed = record.identity.process != nil && record.identity.process != candidate
        record.identity.process = candidate
        record.identity.processEvidence = ProcessIdentityEvidence(
            source: event.source,
            confidence: confidence, observedAt: event.observedAt, ingestSequence: sequence)
        if changed {
            // An old generation's ancestors/TTY are not facts about its successor.
            record.evidence.metadata.processTree = []
            record.evidence.metadata.parentPID = nil
            record.evidence.metadata.tty = nil
        }
        return true
    }

    /// Model identity is metadata about WHAT answered, never about status.
    /// Only fresh exact structured evidence may enter the persisted ledger.
    /// Older or weaker claims cannot replace or conflict-latch against it.
    private static func applyModelIdentity(
        _ metadata: inout MetadataEvidence,
        from event: SessionEvent,
        sequence: UInt64,
        policy: ProjectionPolicy
    ) {
        guard let identity = event.observation.modelIdentity else { return }
        // Local-store STATUS is heuristic (file growth, recency), but a model
        // identity on a local event can only come from an adapter that read a
        // structured, provider-written field (Qwen's per-turn `model`) and ran
        // it through `ModelIdentityNormalizer`. That fact is exact. Window,
        // UI and system sources keep their heuristic ceiling and never set it.
        let ceiling: EvidenceConfidence =
            event.source == .localStore
            ? .exact : event.source.defaultEvidenceConfidence
        let confidence = min(ceiling, event.evidenceConfidence ?? ceiling)
        let deliveryLag = event.receivedAt.timeIntervalSince(event.observedAt)
        guard confidence == .exact,
            deliveryLag <= policy.authoritativeFreshness
        else { return }
        let candidate = ModelIdentityEvidence(
            identity: identity,
            sensor: event.sensorID,
            confidence: confidence,
            observedAt: event.observedAt,
            ingestSequence: sequence)
        switch ModelIdentityLedger.reconcile(
            current: metadata.modelIdentityEvidence,
            conflict: metadata.modelIdentityConflict,
            candidate: candidate
        ) {
        case .keep:
            return
        case .adopt(let evidence):
            metadata.modelIdentityEvidence = evidence
        case .conflict(let conflict):
            metadata.modelIdentityEvidence = nil
            metadata.modelIdentityConflict = conflict
        }
    }

    /// Parent topology changes which records are grouped, so it follows the
    /// same monotone evidence rules as status instead of behaving like a last
    /// writer wins metadata string. Only exact source evidence is eligible.
    private static func applyParentLink(
        _ metadata: inout MetadataEvidence,
        from event: SessionEvent,
        sequence: UInt64,
        policy: ProjectionPolicy
    ) {
        guard !metadata.parentLinkConflicted,
            let parentSessionID = event.observation.parentSessionID,
            !parentSessionID.isEmpty,
            parentSessionID != event.observation.key.providerSessionID
        else { return }
        let confidence = min(
            event.source.defaultEvidenceConfidence,
            event.evidenceConfidence ?? event.source.defaultEvidenceConfidence)
        let deliveryLag = event.receivedAt.timeIntervalSince(event.observedAt)
        guard confidence == .exact,
            deliveryLag <= policy.authoritativeFreshness
        else { return }

        let candidate = ParentLinkEvidence(
            parentSessionID: parentSessionID,
            sensor: event.sensorID,
            confidence: confidence,
            observedAt: event.observedAt,
            ingestSequence: sequence)
        guard let current = metadata.parentLink else {
            metadata.parentLink = candidate
            return
        }
        if current.confidence != .exact {
            metadata.parentLink = candidate
            return
        }

        let candidateIsNewer = parentLinkPrecedes(candidate, current)
        guard candidateIsNewer else { return }
        if current.parentSessionID == candidate.parentSessionID {
            metadata.parentLink = candidate
        } else {
            // Two ordered exact claims disagree. Choosing the latest would let
            // delivery order move a child between roots; fail closed instead.
            metadata.parentLink = nil
            metadata.parentLinkConflicted = true
        }
    }

    private static func parentLinkPrecedes(
        _ lhs: ParentLinkEvidence,
        _ rhs: ParentLinkEvidence
    ) -> Bool {
        if lhs.observedAt != rhs.observedAt { return lhs.observedAt > rhs.observedAt }
        if lhs.ingestSequence != rhs.ingestSequence {
            return lhs.ingestSequence > rhs.ingestSequence
        }
        if lhs.sensor.kind.authority != rhs.sensor.kind.authority {
            return lhs.sensor.kind.authority > rhs.sensor.kind.authority
        }
        return lhs.sensor < rhs.sensor
    }

    // MARK: Evidence writers

    private static func applyKind(
        _ record: inout SessionRecordV2, event: SessionEvent,
        sequence: UInt64, policy: ProjectionPolicy
    ) {
        func history(_ kind: String) {
            record.history.append(HistoryEntry(at: event.observedAt, kind: kind, source: event.source))
        }

        /// A genuine new turn start retires the background stamp left by the
        /// previous turn (T1): after Claude Code's wake-up turn for a finished
        /// background command, the old stamp must not keep "Hintergrundarbeit"
        /// for its remaining window. Runs only after `writeProviderStatus`
        /// accepted THIS event's working claim and only when the session came
        /// from a finished or idle state, so a replayed, late or in-turn
        /// event never clears anything. A stamp NEWER than the turn start
        /// (a sub-agent append during the turn) survives to the turn's end.
        func retireBackgroundStampOnNewTurn(previous: ActivityState?) {
            guard let status = record.evidence.providerStatus,
                status.ingestSequence == sequence, status.activity == .working
            else { return }
            switch previous {
            case nil, .turnFinished?, .idle?: break
            default: return
            }
            if let stamp = record.evidence.metadata.backgroundActivityAt,
                stamp <= event.observedAt
            {
                record.evidence.metadata.backgroundActivityAt = nil
            }
            // Same ordering rule for the unverified-completion fact: the new
            // turn supersedes background evidence it follows, never evidence
            // observed after it.
            if let unverified = record.evidence.metadata.backgroundCompletionUnverifiedAt,
                unverified <= event.observedAt
            {
                record.evidence.metadata.backgroundCompletionUnverifiedAt = nil
            }
        }

        /// Remembers that background work was observed while the main turn
        /// had ENDED, for providers that expose no background completion edge
        /// (`Reducer.providersWithoutBackgroundCompletionEdge`). Called only
        /// after the ended-session and future-stamp guards of
        /// `.localBackgroundActive`. Evidence observed at or before the turn's
        /// own end is not recorded: a foreground sub-agent appends while the
        /// main turn waits for it, and the turn's end already proves that
        /// work finished. A dead root (process missing) records nothing.
        /// Monotonic, with the same future-stamp heal as the activity stamp.
        func recordUnverifiedBackgroundCompletion() {
            guard let provider = AIProviderCatalog.canonicalID(event.observation.key.provider),
                Reducer.providersWithoutBackgroundCompletionEdge.contains(provider)
            else { return }
            if case .staleSuspected(reason: .processMissing, _) =
                record.evidence.liveness.assessment
            {
                return
            }
            guard let status = record.evidence.providerStatus,
                event.observedAt > status.activitySince
            else { return }
            switch status.activity {
            case .turnFinished, .idle, .error: break
            case .working, .needsInput, .unknown: return
            }
            let skewLimit = event.receivedAt
                .addingTimeInterval(ProjectionPolicy.backgroundClockSkewTolerance)
            if let current = record.evidence.metadata.backgroundCompletionUnverifiedAt,
                current >= event.observedAt, current <= skewLimit
            {
                return
            }
            record.evidence.metadata.backgroundCompletionUnverifiedAt = event.observedAt
        }

        /// Write-gate for the single provider-status slot.
        /// - G1: strictly older observations never overwrite (v1 late-guard)
        /// - G2: AX may replace a hook status only once it is older than
        ///   hookFreshness; suppressed attempts leave a breadcrumb.
        /// - G3: localStore obeys the same freshness gate as AX. Inside the
        ///   window the hook is the better witness of the same moment.
        /// - G4: localStore may override TERMINAL evidence when strictly newer.
        ///   Safe because its observedAt is the transcript LINE's timestamp,
        ///   so a stale line can never outrank the Stop that followed it. This
        ///   is what recovers the display when hooks are broken.
        func writeProviderStatus(
            _ activity: ActivityState, terminal: Bool, pendingToolNames: Set<String> = []
        ) {
            // First evidence that this session carries work, set once. Anchored
            // here rather than on `userPromptSubmit` alone: Gemini has no such
            // hook at all and a session recovered mid-turn never replays one,
            // so a prompt-only rule would hide live sessions forever. The rule
            // is "hidden while the ONLY evidence is SessionStart".
            switch activity {
            case .working, .needsInput, .turnFinished, .error:
                if record.evidence.metadata.firstPromptAt == nil {
                    record.evidence.metadata.firstPromptAt = event.observedAt
                }
            case .idle, .unknown:
                break
            }
            // An adapter may downgrade a single observation below its source's
            // usual grade; it may never upgrade one, so a heuristic source
            // cannot claim exactness.
            let confidence = min(
                event.evidenceConfidence ?? event.source.defaultEvidenceConfidence,
                event.source.defaultEvidenceConfidence)
            let sensor = event.sensorID
            let existingSensor = record.evidence.statusLedger[sensor.storageKey]
            if existingSensor == nil || event.observedAt >= existingSensor!.observedAt {
                let since =
                    existingSensor?.activity == activity
                    ? existingSensor!.activitySince : event.observedAt
                let candidate = SensorEvidence(
                    sensor: sensor,
                    activity: activity,
                    confidence: confidence,
                    observedAt: event.observedAt,
                    activitySince: since,
                    ingestSequence: sequence,
                    terminal: terminal,
                    capabilities: sensorCapabilities(activity: activity, terminal: terminal))
                record.evidence.statusLedger[sensor.storageKey] = candidate
            }
            if let existing = record.evidence.providerStatus {
                if event.observedAt < existing.observedAt { return }
                if event.source == .ax || event.source == .localStore,
                    existing.source == .hook,
                    event.observedAt.timeIntervalSince(existing.observedAt) <= policy.hookFreshness
                {
                    history(HistoryKinds.suppressedProviderOverride)
                    return
                }
                let since = existing.activity == activity ? existing.activitySince : event.observedAt
                record.evidence.providerStatus = ProviderStatusEvidence(
                    activity: activity, source: event.source, confidence: confidence,
                    observedAt: event.observedAt, activitySince: since,
                    ingestSequence: sequence, terminal: terminal,
                    pendingToolNames: pendingToolNames)
            } else {
                record.evidence.providerStatus = ProviderStatusEvidence(
                    activity: activity, source: event.source, confidence: confidence,
                    observedAt: event.observedAt, activitySince: event.observedAt,
                    ingestSequence: sequence, terminal: terminal,
                    pendingToolNames: pendingToolNames)
            }
        }

        /// The instant from which the session's status stopped being
        /// corroborated: the stale suspicion, the first failed probe, or the
        /// earlier of both. Nil while the session is live and confirmed.
        func uncertaintyStart() -> Date? {
            var start: Date?
            if case .staleSuspected(_, let since) = record.evidence.liveness.assessment {
                start = since
            }
            if let unconfirmed = record.evidence.liveness.processUnconfirmedSince {
                start = start.map { min($0, unconfirmed) } ?? unconfirmed
            }
            return start
        }

        /// Downgrades exact status claims observed at or before `cutoff` to
        /// heuristic, in the single slot and in the fusion ledger, so both
        /// projections agree. A claim newer than the cutoff is a fresh hook
        /// and keeps its grade. Mutates existing fields only; no new state.
        func capExactStatus(observedNoLaterThan cutoff: Date) {
            // The ledger is never re-stamped by weaker sensors, so it is the
            // truthful record of when an exact witness last spoke. The single
            // slot, by contrast, lets a local heartbeat move `observedAt` of
            // a hook status (rollback semantics), which must not count as a
            // fresh hook here. Pre-V3 records have no ledger and fall back to
            // the slot's own timestamp.
            let ledger = record.evidence.statusLedger
            let freshExactWitness = ledger.values.contains {
                $0.confidence == .exact && $0.observedAt > cutoff
            }
            if var status = record.evidence.providerStatus,
                status.confidence == .exact,
                status.observedAt <= cutoff || (!ledger.isEmpty && !freshExactWitness)
            {
                status.confidence = .heuristic
                record.evidence.providerStatus = status
            }
            for (storageKey, entry) in ledger
            where entry.confidence == .exact && entry.observedAt <= cutoff {
                var capped = entry
                capped.confidence = .heuristic
                record.evidence.statusLedger[storageKey] = capped
            }
        }

        func writeLiveness(
            _ assessment: LivenessAssessment,
            allowsExplicitReopen: Bool = false,
            supersedesWeakerLiveness: Bool = false
        ) {
            // A readable local artifact can refresh its status, but cannot
            // refute established loss of its bound PID/start-time identity.
            // Guard both the legacy assessment and the fusion ledger: a newer
            // local live slot would otherwise hide the process-missing clock.
            if event.source == .localStore, case .live = assessment,
                record.identity.process != nil,
                case .staleSuspected(reason: .processMissing, _) = record.evidence.liveness.assessment
            {
                return
            }
            let sensor = event.sensorID
            let candidate = SensorLivenessEvidence(
                sensor: sensor,
                assessment: assessment,
                observedAt: event.observedAt,
                ingestSequence: sequence)
            if let existing = record.evidence.livenessLedger[sensor.storageKey],
                existing.observedAt > candidate.observedAt
            {
                return
            }
            record.evidence.livenessLedger[sensor.storageKey] = candidate
            if supersedesWeakerLiveness {
                // The caller has ruled out newer authoritative liveness. A
                // later file reaffirmation or process probe cannot contradict
                // an explicit provider session end, in either projector.
                record.evidence.livenessLedger = record.evidence.livenessLedger.filter {
                    $0.value.observedAt <= event.observedAt
                }
            } else if event.observedAt < record.evidence.liveness.observedAt {
                return
            }
            if case .ended = record.evidence.liveness.assessment,
                !allowsExplicitReopen
            {
                if case .ended = assessment {
                    // A later explicit/reconciled end may refine the timestamp.
                } else {
                    return
                }
            }
            var unconfirmed = record.evidence.liveness.processUnconfirmedSince
            switch event.kind {
            case .livenessConfirmed, .processMissing,
                .wake, .markStale, .endedByReconciliation, .sessionEnd:
                // Only evidence at least as new as the failed probe clears
                // it; a delayed older confirmation must not (core rule 4).
                if !supersedesWeakerLiveness, let since = unconfirmed, event.observedAt < since { break }
                unconfirmed = nil
            default:
                break
            }
            // Captured before the overwrite: the doubt this write clears.
            let doubtSince = uncertaintyStart()
            record.evidence.liveness = LivenessEvidence(
                assessment: assessment, source: event.source, observedAt: event.observedAt,
                processUnconfirmedSince: unconfirmed)
            // Every doubt-clearing revival, whatever revived the session (a
            // probe, a status-less hook, a local artifact), proves that the
            // process spoke, not what state the session is in. An exact
            // status claim observed at or before the doubt point is capped
            // at heuristic (core rule 1); only a status newer than the doubt
            // stays exact, including one written by the clearing event itself
            // when it is newer than the doubt; a claim AT the doubt point is
            // pre-doubt (tie convention shared with `isLateHook` below).
            if case .live = assessment, let doubtSince, unconfirmed == nil {
                capExactStatus(observedNoLaterThan: doubtSince)
                // Make the doubt point durable without a new field: pin the
                // hook clock just past it. `isLateHook` then treats a status
                // hook observed at or before the doubt but delivered after
                // this revival (a relay buffer across a sleep) as late, so it
                // refreshes metadata only and cannot restore exact. One tie
                // convention with the cap: a claim AT the doubt point is
                // pre-doubt on both sides. A hook observed after the doubt is
                // not late and keeps its grade. No status timestamp moves, so
                // TTL, decay and the AX/local suppression window are
                // unchanged. A routine confirmation has no doubt point and
                // never reaches this line.
                let justPastDoubt = Date(
                    timeIntervalSinceReferenceDate:
                        doubtSince.timeIntervalSinceReferenceDate.nextUp)
                record.evidence.metadata.lastObservedAt =
                    max(record.evidence.metadata.lastObservedAt, justPastDoubt)
            }
            // Root end clears the unverified-completion fact: a session that
            // ended, or whose process is gone, has nothing left to verify,
            // and the fact must never outlive (or later revive) a dead root.
            // A wake or recovery suspicion is not a root end and keeps it.
            switch assessment {
            case .ended, .staleSuspected(reason: .processMissing, _):
                record.evidence.metadata.backgroundCompletionUnverifiedAt = nil
            case .live, .staleSuspected:
                break
            }
        }

        func reviveIfNotEnded() {
            if case .ended = record.evidence.liveness.assessment { return }
            writeLiveness(.live)
        }

        func writeAttention(_ state: AttentionState) {
            record.evidence.attention = AttentionEvidence(
                state: state, source: event.source, observedAt: event.observedAt)
        }

        /// Late-guard for status-bearing hook kinds, matching v1 semantics:
        /// an older hook event may refresh metadata but not status/attention.
        let isLateHook =
            event.source == .hook
            && event.observedAt < record.evidence.metadata.lastObservedAt

        switch event.kind {
        case .sessionStart:
            history("sessionStart")
            guard !isLateHook else { return }
            let wasEnded: Bool
            if case .ended = record.evidence.liveness.assessment {
                // A late start can enrich metadata, but cannot clear the close
                // stamp or replace status if reconciliation ended the session.
                guard event.observedAt >= record.evidence.liveness.observedAt,
                    event.observedAt >= record.evidence.metadata.lastObservedAt
                else { return }
                wasEnded = true
            } else {
                wasEnded = false
            }
            record.evidence.metadata.closedAt = nil
            writeLiveness(.live, allowsExplicitReopen: true)
            if wasEnded || record.evidence.providerStatus == nil {
                let status = ProviderStatusEvidence(
                    activity: .idle, source: event.source,
                    // Only a hook is exact; a system or file-derived start is not.
                    confidence: event.source.defaultEvidenceConfidence,
                    observedAt: event.observedAt, activitySince: event.observedAt,
                    ingestSequence: sequence, terminal: false)
                record.evidence.providerStatus = status
                let candidate = status.sensorEvidence(sensor: event.sensorID)
                record.evidence.statusLedger[candidate.sensor.storageKey] = candidate
                writeAttention(.seen)
            }

        case .providerStatusUnknown:
            // Restrict the producer contract even for directly injected events.
            guard AIProviderCatalog.isOpenCodeFamily(event.observation.key.provider),
                !isLateHook
            else { return }
            if let status = record.evidence.providerStatus, status.terminal,
                status.activity == .error || status.activity == .needsInput(.interrupted)
            {
                // Producer maps may have been evicted or restarted. Uncertain
                // idle/busy cannot retract a known negative terminal outcome.
                return
            }
            history("providerStatusUnknown")
            writeProviderStatus(.unknown, terminal: false)

        case .userPromptSubmit:
            history("userPromptSubmit")
            guard !isLateHook else { return }
            let previousActivity = record.evidence.providerStatus?.activity
            writeProviderStatus(.working, terminal: false)
            retireBackgroundStampOnNewTurn(previous: previousActivity)
            writeAttention(.seen)
            reviveIfNotEnded()

        case .notification(let kind):
            history("notification.\(kind.rawValue)")
            guard !isLateHook else { return }
            switch kind {
            case .permissionPrompt:
                // Claude Code can run tool calls in parallel batches, so more
                // than one prompt can be open for this session at once: add
                // to whatever is already pending rather than replacing it, or
                // a second, unrelated prompt would erase the first one's name
                // and make it unretirable by the matching rule below.
                var pending: Set<String> = []
                if case .needsInput(.permission) = record.evidence.providerStatus?.activity {
                    pending = record.evidence.providerStatus?.pendingToolNames ?? []
                }
                if let toolName = event.toolName { pending.insert(toolName) }
                writeProviderStatus(
                    .needsInput(.permission), terminal: false, pendingToolNames: pending)
                writeAttention(.unseen)
                reviveIfNotEnded()
            case .agentNeedsInput:
                writeProviderStatus(.needsInput(.question), terminal: false)
                writeAttention(.unseen)
                reviveIfNotEnded()
            case .elicitationDialog:
                writeProviderStatus(.needsInput(.elicitation), terminal: false)
                writeAttention(.unseen)
                reviveIfNotEnded()
            case .idlePrompt:
                // v1 semantics: a pending needsInput/turnFinished survives an
                // idle prompt, but fresh hook traffic still revives liveness.
                reviveIfNotEnded()
                if let current = record.evidence.providerStatus {
                    if case .needsInput = current.activity { break }
                    if current.activity == .turnFinished { break }
                }
                writeProviderStatus(.turnFinished, terminal: false)
                writeAttention(.unseen)
            case .agentCompleted:
                writeProviderStatus(.turnFinished, terminal: false)
                writeAttention(.unseen)
                reviveIfNotEnded()
            }

        case .stop(let windowFocused):
            history("stop")
            guard !isLateHook else { return }
            writeProviderStatus(.turnFinished, terminal: true)
            writeAttention(windowFocused ? .seen : .unseen)
            reviveIfNotEnded()

        case .stopFailure:
            history("stopFailure")
            guard !isLateHook else { return }
            writeProviderStatus(.error, terminal: true)
            writeAttention(.unseen)
            reviveIfNotEnded()

        case .turnInterrupted:
            history("turnInterrupted")
            guard !isLateHook else { return }
            // An interrupted turn is not a completed task. It needs an
            // explicit next step from the user, so it shares the actionable
            // status family with questions and permission prompts.
            writeProviderStatus(.needsInput(.interrupted), terminal: true)
            writeAttention(.unseen)
            reviveIfNotEnded()

        case .permissionResolved:
            history("permissionResolved")
            guard !isLateHook else { return }
            writeProviderStatus(.working, terminal: false)
            writeAttention(.seen)
            reviveIfNotEnded()

        case .inputResolved:
            history("inputResolved")
            guard !isLateHook else { return }
            if case .needsInput(let reason) = record.evidence.providerStatus?.activity,
                reason == .question || reason == .elicitation
            {
                writeProviderStatus(.working, terminal: false)
                writeAttention(.seen)
            }
            reviveIfNotEnded()

        case .toolCompleted:
            // Claude Code fires no event when a permission dialog is answered
            // (the resolution is a keypress inside its own terminal UI, never
            // a hook); PermissionRequest would otherwise stay painted through
            // the rest of the turn. A completed tool call is the nearest
            // hook-native evidence that a block is over, gated on the tool
            // name so a DIFFERENT, unrelated tool call finishing elsewhere in
            // a parallel batch cannot clear a permission prompt that is still
            // genuinely open for another one — and retiring only the matched
            // name from the pending set (not the whole status) so a second,
            // still-open prompt for a different tool keeps the session
            // yellow. Never creates or changes a status by itself: absent a
            // matching pending prompt, this is liveness evidence only, same
            // as `.metadataOnly`.
            history("toolCompleted")
            guard !isLateHook else { return }
            if case .needsInput(.permission) = record.evidence.providerStatus?.activity,
                let toolName = event.toolName
            {
                var pending = record.evidence.providerStatus?.pendingToolNames ?? []
                if pending.remove(toolName) != nil {
                    if pending.isEmpty {
                        writeProviderStatus(.working, terminal: false)
                        writeAttention(.seen)
                    } else {
                        writeProviderStatus(
                            .needsInput(.permission), terminal: false, pendingToolNames: pending)
                    }
                }
            }
            reviveIfNotEnded()

        case .sessionEnd:
            history("sessionEnd")
            guard !isLateHook else { return }
            // The provider may end its session while its host process is
            // alive. Exact end evidence supersedes weaker liveness reports.
            let exactEnd =
                event.source.defaultEvidenceConfidence == .exact
                && event.evidenceConfidence != .heuristic
            if case .ended(_, let at) = record.evidence.liveness.assessment,
                max(at, record.evidence.liveness.observedAt) > event.observedAt
            {
                return
            }
            if let closedAt = record.evidence.metadata.closedAt, closedAt > event.observedAt {
                return
            }
            if exactEnd {
                guard
                    !(record.evidence.liveness.observedAt > event.observedAt
                        && record.evidence.liveness.source.defaultEvidenceConfidence == .exact),
                    !record.evidence.livenessLedger.values.contains(where: { evidence in
                        switch evidence.sensor.kind {
                        case .nativeHook, .runtimeAPI, .openTelemetry:
                            return evidence.observedAt > event.observedAt
                        default: return false
                        }
                    })
                else { return }
            }
            let ended = LivenessAssessment.ended(reason: .sessionEnd, at: event.observedAt)
            writeLiveness(ended, supersedesWeakerLiveness: exactEnd)
            if record.evidence.liveness.assessment == ended {
                record.evidence.metadata.closedAt = event.observedAt
            }

        case .metadataOnly:
            history("metadataOnly")
            guard !isLateHook else { return }
            reviveIfNotEnded()

        case .markSeen:
            history("markSeen")
            writeAttention(.seen)

        case .markStale(let reason):
            history("markStale")
            if case .live = record.evidence.liveness.assessment {
                let mapped: StaleReason = reason == "wake" ? .wake : .recovery
                writeLiveness(.staleSuspected(reason: mapped, since: event.observedAt))
            }

        case .livenessConfirmed:
            history("livenessConfirmed")
            // A live process proves that the process exists, not what state
            // the session is in. The cap on pre-doubt exact claims lives in
            // `writeLiveness` so that every reviver applies it.
            reviveIfNotEnded()

        case .processUnconfirmed:
            history("processUnconfirmed")
            if case .ended = record.evidence.liveness.assessment { break }
            if case .staleSuspected = record.evidence.liveness.assessment { break }
            // A failed probe older than the newest liveness evidence was
            // already superseded by it and must not mark the session.
            if event.observedAt < record.evidence.liveness.observedAt { break }
            if record.evidence.liveness.processUnconfirmedSince == nil {
                record.evidence.liveness.processUnconfirmedSince = event.observedAt
            }

        case .processMissing:
            history("processMissing")
            if case .ended = record.evidence.liveness.assessment { break }
            // A later miss confirms the established loss. Moving the since
            // forward would restart the hide and end clocks (core rule 4):
            // the roster drops an exited entry minutes after the failed
            // probe, and its grace-delayed miss must not reset them.
            var since = event.observedAt
            if case .staleSuspected(reason: .processMissing, let established) = record.evidence.liveness.assessment {
                since = min(since, established)
            }
            writeLiveness(.staleSuspected(reason: .processMissing, since: since))

        case .wake:
            history("wake")
            if case .live = record.evidence.liveness.assessment {
                writeLiveness(.staleSuspected(reason: .wake, since: event.observedAt))
            }

        case .endedByReconciliation:
            history("endedByReconciliation")
            if case .ended = record.evidence.liveness.assessment { break }
            writeLiveness(.ended(reason: .reconciliation, at: event.observedAt))
            record.evidence.metadata.closedAt = event.observedAt

        // MARK: localStore
        //
        // G5: local files may write .working, .turnFinished, and the three
        //     blockers they expose: a session-limit hit, Claude Code's fixed
        //     interruption marker (ADR-026), and a permission request that nothing answered. The permission
        //     case is narrow by construction: the transcript must show an
        //     unresolved request as its newest classifiable line AND that
        //     request must have outlived the dwell threshold. The threshold is
        //     not caution, it is the measured line between an auto-approval and
        //     a person (Grok, 2958 resolutions: p99 = 1452 ms). Some providers
        //     have no other channel for it at all: Grok's hook contract knows
        //     PermissionDenied but no PermissionRequest, so a file is the only
        //     place the wait is ever written down. Questions, elicitations and
        //     generic errors remain exclusive to hooks or runtime APIs.
        // G6: they never write attention evidence. A file-derived "finished"
        //     must not raise an unseen badge the user then has to dismiss.
        // G7: their confidence is always heuristic (enforced by the
        //     writeProviderStatus source check and again at projection time).

        case .localSessionObserved:
            history("localSessionObserved")
            // Never resurrect: a session the user ended stays ended even if a
            // file still mentions it.
            if case .ended = record.evidence.liveness.assessment { break }
            record.evidence.metadata.closedAt = nil
            writeLiveness(.live)
            if record.evidence.providerStatus == nil {
                let status = ProviderStatusEvidence(
                    activity: .idle, source: .localStore, confidence: .heuristic,
                    observedAt: event.observedAt, activitySince: event.observedAt,
                    ingestSequence: sequence, terminal: false)
                record.evidence.providerStatus = status
                let candidate = status.sensorEvidence(sensor: event.sensorID)
                record.evidence.statusLedger[candidate.sensor.storageKey] = candidate
            }

        case .localTurnActive:
            history("localTurnActive")
            let previousActivity = record.evidence.providerStatus?.activity
            writeProviderStatus(.working, terminal: false)
            retireBackgroundStampOnNewTurn(previous: previousActivity)
            reviveIfNotEnded()

        case .localTurnIdle:
            history("localTurnIdle")
            writeProviderStatus(.turnFinished, terminal: false)
            reviveIfNotEnded()

        case .localTurnLimitReached:
            history("localTurnLimitReached")
            writeProviderStatus(.needsInput(.sessionLimit), terminal: false)
            reviveIfNotEnded()

        case .localTurnInterrupted:
            history("localTurnInterrupted")
            writeProviderStatus(.needsInput(.interrupted), terminal: false)
            reviveIfNotEnded()

        case .localTurnAwaitingPermission:
            history("localTurnAwaitingPermission")
            writeProviderStatus(.needsInput(.permission), terminal: false)
            reviveIfNotEnded()

        case .localBackgroundActive:
            // Metadata only, strictly: the main turn's claim (typically
            // .turnFinished) stays untouched, G5–G7 are not widened, and —
            // review finding 2026-08-15 — it does NOT touch liveness either.
            // A file mtime is weaker evidence than the process probe that
            // raised a stale suspicion, so it must not revive it; reviving is
            // the job of the regular liveness paths. It also never resurrects
            // an ended session, never changes attention, and never raises
            // activity to .working.
            history("localBackgroundActive")
            if case .ended = record.evidence.liveness.assessment { break }
            // A stamp beyond the arrival clock is a bogus filesystem time
            // (clock correction, restore), not evidence about the present.
            guard
                event.observedAt
                    <= event.receivedAt
                    .addingTimeInterval(ProjectionPolicy.backgroundClockSkewTolerance)
            else { break }
            // Monotonic, with one heal: a persisted stamp that is itself
            // impossibly far in the future must not block real appends until
            // the wall clock catches up with it.
            recordUnverifiedBackgroundCompletion()
            if let current = record.evidence.metadata.backgroundActivityAt,
                current >= event.observedAt,
                current
                    <= event.receivedAt
                    .addingTimeInterval(ProjectionPolicy.backgroundClockSkewTolerance)
            {
                break
            }
            record.evidence.metadata.backgroundActivityAt = event.observedAt

        case .localHeartbeat:
            // Freshness only. Deliberately weaker than a status write: it can
            // neither create a session, nor change a value, nor resurrect an
            // ended one.
            //
            // The two models treat it differently, on purpose:
            //
            // - Legacy slot (v1 semantics, rollback path): the heartbeat moves
            //   `observedAt` of the CURRENT status, so a hook-sourced `working`
            //   keeps source .hook and confidence .exact. `activitySince` stays
            //   put so the visible "since" duration remains truthful.
            // - V3 ledger: the heartbeat writes ONLY its own sensor slot, as
            //   heuristic evidence. It must never re-stamp another sensor's
            //   entry: that would let a file watcher keep exact hook evidence
            //   "exact" forever (freshness laundering), and writing to
            //   `source.defaultSensorID` would even fabricate a slot for a
            //   sensor instance that never emitted anything (an OTLP status
            //   lives under "otlp-http", not "default"). Exact slots age out
            //   via their own TTL; FusionEngine handles the display decay.
            history("localHeartbeat")
            guard var current = record.evidence.providerStatus,
                !current.terminal,
                current.activity == .working,
                event.observedAt > current.observedAt
            else { break }
            current.observedAt = event.observedAt
            record.evidence.providerStatus = current
            let heartbeat = SensorEvidence(
                sensor: event.sensorID,
                activity: .working,
                confidence: .heuristic,
                observedAt: event.observedAt,
                activitySince: current.activitySince,
                ingestSequence: sequence,
                terminal: false,
                capabilities: [.activity, .heartbeat])
            record.evidence.statusLedger[heartbeat.sensor.storageKey] = heartbeat
            reviveIfNotEnded()
        }
    }

    private static func sensorCapabilities(
        activity: ActivityState,
        terminal: Bool
    ) -> Set<SensorCapability> {
        var capabilities: Set<SensorCapability> = [.activity]
        if case .needsInput = activity { capabilities.insert(.needsInput) }
        if terminal { capabilities.insert(.terminal) }
        return capabilities
    }

    // MARK: Bulk transitions

    /// Removes ended sessions whose end lies before the cutoff. Live and
    /// suspect sessions are never purged by age.
    public static func purgingClosed(_ state: MonitorState, before cutoff: Date) -> MonitorState {
        // Runs on every applied event, so the common case — nothing has
        // expired — must not allocate. `filter` always builds a new dictionary
        // and, with it, copies every record; the check below only walks the
        // liveness assessments and returns the state untouched when there is
        // nothing to drop. Measured on the load lab, this is the difference
        // between a per-event cost that tracks the session count and one that
        // barely moves.
        let hasExpired = state.sessions.values.contains { record in
            guard case .ended(_, let at) = record.evidence.liveness.assessment else { return false }
            return at < cutoff
        }
        guard hasExpired else { return state }

        var next = state
        next.sessions = next.sessions.filter { _, record in
            guard case .ended(_, let at) = record.evidence.liveness.assessment else { return true }
            return at >= cutoff
        }
        return next
    }

    /// Clamps persisted timestamps that sit ahead of the restore clock so a
    /// pre-fix or clock-stepped state file cannot suppress fresher live events.
    public static func clampingFutureEvidence(
        _ state: MonitorState, to loadTime: Date
    ) -> MonitorState {
        var next = state
        for (storageKey, var record) in next.sessions {
            if var status = record.evidence.providerStatus {
                status.observedAt = min(status.observedAt, loadTime)
                status.activitySince = min(min(status.activitySince, loadTime), status.observedAt)
                record.evidence.providerStatus = status
            }
            for (sensorKey, var entry) in record.evidence.statusLedger {
                entry.observedAt = min(entry.observedAt, loadTime)
                entry.activitySince = min(min(entry.activitySince, loadTime), entry.observedAt)
                record.evidence.statusLedger[sensorKey] = entry
            }
            record.evidence.liveness.observedAt = min(
                record.evidence.liveness.observedAt, loadTime)
            record.evidence.liveness.processUnconfirmedSince =
                record.evidence.liveness.processUnconfirmedSince.map { min($0, loadTime) }
            record.evidence.liveness.assessment = clampedAssessment(
                record.evidence.liveness.assessment, to: loadTime)
            for (sensorKey, var entry) in record.evidence.livenessLedger {
                entry.observedAt = min(entry.observedAt, loadTime)
                entry.assessment = clampedAssessment(entry.assessment, to: loadTime)
                record.evidence.livenessLedger[sensorKey] = entry
            }
            if var attention = record.evidence.attention {
                attention.observedAt = min(attention.observedAt, loadTime)
                record.evidence.attention = attention
            }
            if var processEvidence = record.identity.processEvidence {
                processEvidence.observedAt = min(processEvidence.observedAt, loadTime)
                record.identity.processEvidence = processEvidence
            }
            record.evidence.metadata.lastObservedAt = min(
                record.evidence.metadata.lastObservedAt, loadTime)
            record.evidence.metadata.closedAt =
                record.evidence.metadata.closedAt.map { min($0, loadTime) }
            record.evidence.metadata.startedAt =
                record.evidence.metadata.startedAt.map { min($0, loadTime) }
            record.evidence.metadata.firstPromptAt =
                record.evidence.metadata.firstPromptAt.map { min($0, loadTime) }
            record.evidence.metadata.backgroundActivityAt =
                record.evidence.metadata.backgroundActivityAt.map { min($0, loadTime) }
            record.evidence.metadata.backgroundCompletionUnverifiedAt =
                record.evidence.metadata.backgroundCompletionUnverifiedAt.map { min($0, loadTime) }
            if var parentLink = record.evidence.metadata.parentLink {
                parentLink.observedAt = min(parentLink.observedAt, loadTime)
                record.evidence.metadata.parentLink = parentLink
            }
            if var modelEvidence = record.evidence.metadata.modelIdentityEvidence {
                modelEvidence.observedAt = min(modelEvidence.observedAt, loadTime)
                record.evidence.metadata.modelIdentityEvidence = modelEvidence
            }
            if var modelConflict = record.evidence.metadata.modelIdentityConflict {
                modelConflict.first.observedAt = min(modelConflict.first.observedAt, loadTime)
                modelConflict.second.observedAt = min(modelConflict.second.observedAt, loadTime)
                record.evidence.metadata.modelIdentityConflict = modelConflict
            }
            record.history.entries = record.history.entries.map { entry in
                HistoryEntry(
                    at: min(entry.at, loadTime),
                    kind: entry.kind,
                    source: entry.source)
            }
            next.sessions[storageKey] = record
        }
        return next
    }

    private static func clampedAssessment(
        _ assessment: LivenessAssessment, to loadTime: Date
    ) -> LivenessAssessment {
        switch assessment {
        case .live:
            return .live
        case .staleSuspected(let reason, let since):
            return .staleSuspected(reason: reason, since: min(since, loadTime))
        case .ended(let reason, let at):
            return .ended(reason: reason, at: min(at, loadTime))
        }
    }

    /// Recovery rule: after restart, unconfirmed live sessions become suspect.
    public static func markingAllLiveStale(_ state: MonitorState, at date: Date) -> MonitorState {
        var next = state
        for (storageKey, var record) in next.sessions {
            if case .live = record.evidence.liveness.assessment {
                record.evidence.liveness = LivenessEvidence(
                    assessment: .staleSuspected(reason: .recovery, since: date),
                    source: .system, observedAt: date)
                let candidate = record.evidence.liveness.sensorEvidence
                var marker = candidate
                // A restored ledger can still hold a hook witness whose time
                // was clamped to this very instant. Stamping the marker above
                // every stored sequence makes the recovery marker win that tie,
                // so a restored session never reads as exact live from disk.
                let floor = max(
                    next.appliedSequence,
                    record.evidence.livenessLedger.values.map(\.ingestSequence).max() ?? 0)
                let nextSequence = floor < UInt64.max ? floor + 1 : UInt64.max
                next.appliedSequence = nextSequence
                marker.ingestSequence = nextSequence
                record.evidence.livenessLedger[marker.sensor.storageKey] = marker
                next.sessions[storageKey] = record
            }
        }
        return next
    }
}
