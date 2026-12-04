import Foundation

public enum EventSource: String, Codable, Sendable, Equatable {
    case runtimeAPI
    case hook
    case openTelemetry
    case ax
    case ui
    case system
    /// A provider's own on-disk session state, read structurally. Always
    /// heuristic, never authoritative over a fresh hook, and structurally
    /// unable to express the states only a hook can know (permission,
    /// question, error).
    case localStore

    /// Unknown raw values decode as `.system` instead of failing. `EventSource`
    /// is persisted inside `MonitorState`; a strict decoder would make an older
    /// build treat a newer build's state file as corrupt, and
    /// `FileStateStore.loadForWriterChecked` would quarantine it — silently
    /// destroying every session on a downgrade. `.system` is the conservative
    /// fallback: it is never `exact` and never overrides hook evidence.
    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = EventSource(rawValue: raw) ?? .system
    }
}

public enum NotificationKind: String, Codable, Sendable, Equatable {
    case permissionPrompt = "permission_prompt"
    case agentNeedsInput = "agent_needs_input"
    case elicitationDialog = "elicitation_dialog"
    case idlePrompt = "idle_prompt"
    case agentCompleted = "agent_completed"
}

/// What a single source observed about a session. Sparse: nil fields mean
/// "no observation", never "value is gone".
public struct SessionObservation: Codable, Equatable, Sendable {
    public var key: SessionKey
    public var cwd: String?
    /// Stable project/worktree root. Unlike `cwd`, this does not change when
    /// the agent enters a nested directory during a turn.
    public var workspaceRoot: String?
    public var tty: String?
    public var parentPID: Int32?
    /// Ancestor chain starting at the agent (worker): `[agent, …ancestors]`.
    /// Correlation scores the full chain; liveness uses `first` when present.
    public var processTree: [Int32]
    /// Start time of the agent (liveness subject), Unix epoch microseconds.
    /// Maps from wire `parentStartTimeMicros` (hook parent == agent on the
    /// normal path). PID-reuse safe pairing with processTree.first / parentPID.
    public var processStartTimeMicros: Int64?
    /// Exact provider-reported parent session. Nil is never inferred from a
    /// similar cwd or nearby timestamp.
    public var parentSessionID: String?
    /// When the provider says this session began. Only the local source knows
    /// it; hooks never report it.
    public var startedAt: Date?
    /// Host classification captured at hook time, from a fixed vocabulary.
    public var hostProgram: String?
    /// Opaque per-window token captured at hook time. This is the one signal
    /// that can tell two windows of the same project apart, which no window
    /// title can.
    public var hostWindowToken: String?
    /// Structured model identity from a bounded provider field. Optional and
    /// content-free; adapters must run it through `ModelIdentityNormalizer`
    /// before it reaches here.
    public var modelIdentity: ModelIdentity?

    public init(
        key: SessionKey,
        cwd: String? = nil,
        workspaceRoot: String? = nil,
        tty: String? = nil,
        parentPID: Int32? = nil,
        processTree: [Int32] = [],
        processStartTimeMicros: Int64? = nil,
        startedAt: Date? = nil,
        parentSessionID: String? = nil,
        hostProgram: String? = nil,
        hostWindowToken: String? = nil,
        modelIdentity: ModelIdentity? = nil
    ) {
        self.key = key
        self.cwd = cwd
        self.workspaceRoot = workspaceRoot
        self.tty = tty
        self.parentPID = parentPID
        self.processTree = processTree
        self.processStartTimeMicros = processStartTimeMicros
        self.startedAt = startedAt
        self.parentSessionID = parentSessionID
        self.hostProgram = hostProgram
        self.hostWindowToken = hostWindowToken
        self.modelIdentity = modelIdentity
    }
}

public enum EventKind: Codable, Equatable, Sendable {
    case sessionStart
    case userPromptSubmit
    case notification(NotificationKind)
    case stop(windowFocused: Bool)
    case stopFailure
    /// OpenCode reports idle without a verified terminal outcome. Status only;
    /// this event is not persisted and carries no new liveness authority.
    case providerStatusUnknown
    /// User or provider interrupted the current turn without failing it.
    case turnInterrupted
    /// A pending provider permission was resolved and execution can continue.
    /// Only Kimi Code's hook contract fires this directly.
    case permissionResolved
    /// A provider-owned question or elicitation was answered. Kept separate
    /// from `userPromptSubmit`: resolving a runtime request is not a new turn.
    case inputResolved
    /// A tool call finished (successfully or not). For Claude Code, which has
    /// no dedicated resolution hook, this is what tells the reducer a pending
    /// permission prompt is no longer pending: see the matching rule where
    /// it's applied.
    case toolCompleted
    case sessionEnd
    /// Known event whose subtype we could not classify: updates metadata and
    /// liveness only, never the activity state.
    case metadataOnly
    /// UI confirmed a successful window switch. Changes attention only.
    case markSeen
    /// Reconciliation could not confirm the session is current.
    case markStale(reason: String)
    /// System lifecycle kinds (source .system), emitted by LifecycleCoordinator.
    /// Positive re-confirmation of liveness (process seen alive).
    case livenessConfirmed
    /// First failed process probe. Caps displayed confidence at heuristic.
    /// The session stays live until the grace TTL emits `processMissing`.
    case processUnconfirmed
    /// Process gone (PID+start time no longer present) beyond the grace TTL.
    case processMissing
    /// System woke from sleep; previously-live sessions become suspect.
    case wake
    /// Missing process persisted beyond the end TTL; session is closed.
    case endedByReconciliation

    // MARK: localStore kinds
    //
    // Never persisted (MonitorState stores SessionRecordV2, and WireEvent is a
    // separate type), so adding them carries no schema risk.

    /// A local source saw a session that no hook announced. This is what makes
    /// sessions started before the app, or during an outage, visible at all.
    case localSessionObserved
    /// The transcript shows a tool call or a model call in flight.
    case localTurnActive
    /// The transcript shows the turn ended.
    case localTurnIdle
    /// The turn is still running. Refreshes FRESHNESS only: it can neither
    /// create a session nor change a status value nor resurrect an ended one.
    /// Without it a long turn decays into "uncertain" while demonstrably
    /// working, which was the central complaint about the old behaviour.
    case localHeartbeat
    /// The local transcript structurally reports that the provider's turn or
    /// session budget was exhausted. This is actionable, but not a successful
    /// completion, so it must never project as ready.
    case localTurnLimitReached
    /// The local transcript shows that the user stopped the turn.
    case localTurnInterrupted
    /// The local transcript shows a permission request that nothing has
    /// answered, and it has stood there long enough that a person, not an
    /// auto-approval, is the reason. The dwell decision is made before this
    /// kind is emitted; by the time it exists the wait is established fact.
    case localTurnAwaitingPermission
    /// A sub-agent transcript of this session advanced: background agent work
    /// is running while the main turn may already be finished. Metadata only —
    /// it never changes the activity claim, because the main turn IS finished;
    /// what it changes is whether "fertig" is presented as the whole truth.
    case localBackgroundActive
}

public struct SessionEvent: Codable, Equatable, Sendable {
    public var eventID: String
    public var schemaVersion: Int
    public var source: EventSource
    public var sensorID: SensorID
    /// Set by an adapter that knows this particular observation is weaker than
    /// its source normally is: a backfilled or long-batched telemetry record
    /// describes a past moment, not the present one. Nil keeps the source
    /// default, so no existing adapter changes behaviour.
    public var evidenceConfidence: EvidenceConfidence?
    /// Detected client version, when an adapter can provide it without reading
    /// conversation content. Nil means unverified, never "latest".
    public var providerVersion: String?
    public var observedAt: Date
    public var receivedAt: Date
    public var observation: SessionObservation
    public var kind: EventKind
    /// Fixed tool-name label (see `WireEvent.toolName`); nil for kinds that
    /// don't carry one. Never the tool's arguments.
    public var toolName: String?

    public init(
        eventID: String,
        schemaVersion: Int,
        source: EventSource,
        sensorID: SensorID,
        providerVersion: String?,
        observedAt: Date,
        receivedAt: Date,
        observation: SessionObservation,
        kind: EventKind,
        evidenceConfidence: EvidenceConfidence? = nil,
        toolName: String? = nil
    ) {
        self.eventID = eventID
        self.schemaVersion = schemaVersion
        self.source = source
        self.sensorID = sensorID
        self.evidenceConfidence = evidenceConfidence
        self.providerVersion = providerVersion
        self.observedAt = observedAt
        self.receivedAt = receivedAt
        self.observation = observation
        self.kind = kind
        self.toolName = toolName
    }

    public init(
        eventID: String,
        schemaVersion: Int,
        source: EventSource,
        observedAt: Date,
        receivedAt: Date,
        observation: SessionObservation,
        kind: EventKind,
        toolName: String? = nil
    ) {
        self.init(
            eventID: eventID,
            schemaVersion: schemaVersion,
            source: source,
            sensorID: source.defaultSensorID,
            providerVersion: nil,
            observedAt: observedAt,
            receivedAt: receivedAt,
            observation: observation,
            kind: kind,
            toolName: toolName)
    }

    private enum CodingKeys: String, CodingKey {
        case eventID, schemaVersion, source, sensorID, providerVersion
        case evidenceConfidence
        case observedAt, receivedAt, observation, kind, toolName
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        eventID = try values.decode(String.self, forKey: .eventID)
        schemaVersion = try values.decode(Int.self, forKey: .schemaVersion)
        source = try values.decode(EventSource.self, forKey: .source)
        sensorID =
            try values.decodeIfPresent(SensorID.self, forKey: .sensorID)
            ?? source.defaultSensorID
        evidenceConfidence = try values.decodeIfPresent(
            EvidenceConfidence.self, forKey: .evidenceConfidence)
        providerVersion = try values.decodeIfPresent(String.self, forKey: .providerVersion)
        observedAt = try values.decode(Date.self, forKey: .observedAt)
        receivedAt = try values.decode(Date.self, forKey: .receivedAt)
        observation = try values.decode(SessionObservation.self, forKey: .observation)
        kind = try values.decode(EventKind.self, forKey: .kind)
        toolName = try values.decodeIfPresent(String.self, forKey: .toolName)
    }
}
