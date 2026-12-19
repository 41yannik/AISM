import Foundation

/// Sources that can contribute evidence. Identical to the event sources.
public typealias EvidenceSource = EventSource

/// Deliberately has no `unknown`: missing evidence is nil, never "unknown
/// evidence". The UI-level Confidence.unknown only arises in projection.
public enum EvidenceConfidence: String, Codable, Equatable, Sendable, Comparable {
    case exact
    case heuristic

    /// Ordered by strength so `min` always yields the weaker claim. That is the
    /// only direction evidence may ever be adjusted: an adapter can say "this
    /// one observation is weaker than my source usually is", never the reverse.
    private var rank: Int { self == .exact ? 1 : 0 }

    public static func < (lhs: EvidenceConfidence, rhs: EvidenceConfidence) -> Bool {
        lhs.rank < rhs.rank
    }
}

/// Agent (worker) process used as the session liveness subject.
/// PID alone never identifies a process on macOS (PID reuse); the start time
/// makes the identity stable for the process lifetime.
/// Window correlation still uses the full ancestor chain in metadata.processTree.
public struct ProcessIdentity: Codable, Equatable, Sendable {
    public var pid: Int32
    public var startTimeMicros: Int64

    public init(pid: Int32, startTimeMicros: Int64) {
        self.pid = pid
        self.startTimeMicros = startTimeMicros
    }
}

/// Ordering coordinates for the process binding, independent of activity and
/// process-probe clocks. Probes establish liveness, never session ownership.
public struct ProcessIdentityEvidence: Codable, Equatable, Sendable {
    public var source: EvidenceSource
    public var confidence: EvidenceConfidence
    public var observedAt: Date
    public var ingestSequence: UInt64

    public init(
        source: EvidenceSource, confidence: EvidenceConfidence,
        observedAt: Date, ingestSequence: UInt64
    ) {
        self.source = source
        self.confidence = confidence
        self.observedAt = observedAt
        self.ingestSequence = ingestSequence
    }
}

public struct SessionIdentity: Codable, Equatable, Sendable {
    public var key: SessionKey
    /// Agent process for liveness probes; nil when no PID+start evidence exists.
    public var process: ProcessIdentity?
    /// V6 ordering evidence. Older state keeps its process but has no invented
    /// provenance; only a fresh exact claim may replace that legacy binding.
    public var processEvidence: ProcessIdentityEvidence?

    public init(key: SessionKey, process: ProcessIdentity?) {
        self.key = key
        self.process = process
        self.processEvidence = nil
    }
}

public enum StaleReason: String, Codable, Equatable, Sendable {
    case wake
    case processMissing
    case recovery
}

public enum EndReason: String, Codable, Equatable, Sendable {
    case sessionEnd
    case reconciliation
}

public enum LivenessAssessment: Codable, Equatable, Sendable {
    case live
    case staleSuspected(reason: StaleReason, since: Date)
    case ended(reason: EndReason, at: Date)
}

public struct LivenessEvidence: Codable, Equatable, Sendable {
    public var assessment: LivenessAssessment
    public var source: EvidenceSource
    public var observedAt: Date
    /// Set on the first failed process probe. Cleared when the process is
    /// confirmed or the session leaves `.live`. Absent in state written
    /// before this field existed.
    public var processUnconfirmedSince: Date?

    public init(
        assessment: LivenessAssessment,
        source: EvidenceSource,
        observedAt: Date,
        processUnconfirmedSince: Date? = nil
    ) {
        self.assessment = assessment
        self.source = source
        self.observedAt = observedAt
        self.processUnconfirmedSince = processUnconfirmedSince
    }

    private enum CodingKeys: String, CodingKey {
        case assessment, source, observedAt, processUnconfirmedSince
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        assessment = try values.decode(LivenessAssessment.self, forKey: .assessment)
        source = try values.decode(EvidenceSource.self, forKey: .source)
        observedAt = try values.decode(Date.self, forKey: .observedAt)
        processUnconfirmedSince = try values.decodeIfPresent(
            Date.self, forKey: .processUnconfirmedSince)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(assessment, forKey: .assessment)
        try container.encode(source, forKey: .source)
        try container.encode(observedAt, forKey: .observedAt)
        try container.encodeIfPresent(processUnconfirmedSince, forKey: .processUnconfirmedSince)
    }
}

public struct ProviderStatusEvidence: Codable, Equatable, Sendable {
    public var activity: ActivityState
    public var source: EvidenceSource
    public var confidence: EvidenceConfidence
    public var observedAt: Date
    /// When the activity VALUE last changed (v1's activityChangedAt semantics).
    public var activitySince: Date
    /// Reducer-managed apply sequence (MonitorState.appliedSequence at write
    /// time). Diagnostic breadcrumb; ordering is by observedAt + FIFO.
    public var ingestSequence: UInt64
    /// Terminal provider events (stop, stopFailure, sessionEnd) are never
    /// resurrected to `working` by mere process or window presence.
    public var terminal: Bool
    /// Non-empty only while `activity == .needsInput(.permission)`: the tool
    /// names of every open permission prompt, so a later `.toolCompleted` can
    /// retire the one it matches. A set, not a single name, because Claude
    /// Code can run tool calls in parallel batches: two different tools can
    /// each have an open prompt at once, and one resolving must not clear the
    /// other. `needsInput` only clears once the set is empty. Every other
    /// write goes through the same constructor with this left empty, which is
    /// what retires it once the status moves on for any other reason.
    public var pendingToolNames: Set<String>

    public init(
        activity: ActivityState, source: EvidenceSource, confidence: EvidenceConfidence,
        observedAt: Date, activitySince: Date, ingestSequence: UInt64, terminal: Bool,
        pendingToolNames: Set<String> = []
    ) {
        self.activity = activity
        self.source = source
        self.confidence = confidence
        self.observedAt = observedAt
        self.activitySince = activitySince
        self.ingestSequence = ingestSequence
        self.terminal = terminal
        self.pendingToolNames = pendingToolNames
    }

    private enum CodingKeys: String, CodingKey {
        case activity, source, confidence, observedAt, activitySince, ingestSequence, terminal
        case pendingToolNames
    }

    /// A field added after files were already on disk needs a decoder that
    /// tolerates its absence, or every one of those files stops loading at
    /// all — not degraded, gone. `pendingToolNames` shipped with the
    /// synthesized `Decodable` conformance instead, which requires every
    /// non-optional stored property to be present. Every persisted session
    /// from before this field existed (2026-08-06) failed the *entire*
    /// top-level `MonitorState` decode over one missing key in one session,
    /// which is how "the file has an old session in it" became "the whole
    /// file is corrupt" for real users. `hostWindowToken` was cited as the
    /// precedent this was supposed to follow, but it is `String?` — Optional
    /// properties get "decode if present, else nil" from the synthesized
    /// conformance for free. A non-optional property does not, and needs
    /// exactly the `decodeIfPresent(...) ?? default` this initializer does.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        activity = try values.decode(ActivityState.self, forKey: .activity)
        source = try values.decode(EvidenceSource.self, forKey: .source)
        confidence = try values.decode(EvidenceConfidence.self, forKey: .confidence)
        observedAt = try values.decode(Date.self, forKey: .observedAt)
        activitySince = try values.decode(Date.self, forKey: .activitySince)
        ingestSequence = try values.decode(UInt64.self, forKey: .ingestSequence)
        terminal = try values.decode(Bool.self, forKey: .terminal)
        pendingToolNames =
            try values.decodeIfPresent(
                Set<String>.self, forKey: .pendingToolNames) ?? []
    }
}

public struct AttentionEvidence: Codable, Equatable, Sendable {
    public var state: AttentionState
    public var source: EvidenceSource
    public var observedAt: Date

    public init(state: AttentionState, source: EvidenceSource, observedAt: Date) {
        self.state = state
        self.source = source
        self.observedAt = observedAt
    }
}

public struct WindowBindingEvidence: Codable, Equatable, Sendable {
    public var resolution: WindowResolution
    public var source: EvidenceSource
    public var evaluatedAt: Date
    public var expiresAt: Date

    public init(
        resolution: WindowResolution, source: EvidenceSource,
        evaluatedAt: Date, expiresAt: Date
    ) {
        self.resolution = resolution
        self.source = source
        self.evaluatedAt = evaluatedAt
        self.expiresAt = expiresAt
    }
}

/// Provider-reported child-to-parent relationship. Unlike ordinary metadata,
/// this link participates in evidence ordering and conflict handling because
/// it changes which rows are grouped and which status the user sees.
public struct ParentLinkEvidence: Codable, Equatable, Sendable {
    public var parentSessionID: String
    public var sensor: SensorID
    public var confidence: EvidenceConfidence
    public var observedAt: Date
    public var ingestSequence: UInt64

    public init(
        parentSessionID: String,
        sensor: SensorID,
        confidence: EvidenceConfidence,
        observedAt: Date,
        ingestSequence: UInt64
    ) {
        self.parentSessionID = parentSessionID
        self.sensor = sensor
        self.confidence = confidence
        self.observedAt = observedAt
        self.ingestSequence = ingestSequence
    }
}

/// Structured client-reported model identity with the evidence coordinates
/// required for monotone reconciliation. A bare model string is not enough:
/// without source strength and time, a delayed weaker observation could erase
/// a fresher exact one.
public struct ModelIdentityEvidence: Codable, Equatable, Sendable {
    public var identity: ModelIdentity
    public var sensor: SensorID
    public var confidence: EvidenceConfidence
    public var observedAt: Date
    public var ingestSequence: UInt64

    public init(
        identity: ModelIdentity,
        sensor: SensorID,
        confidence: EvidenceConfidence,
        observedAt: Date,
        ingestSequence: UInt64
    ) {
        self.identity = identity
        self.sensor = sensor
        self.confidence = confidence
        self.observedAt = observedAt
        self.ingestSequence = ingestSequence
    }
}

/// The two ordered exact claims that forced model identity to fail closed.
/// Keeping both claims makes the persisted conflict auditable and prevents a
/// future event from silently resolving it without a dedicated contract.
public struct ModelIdentityConflictEvidence: Codable, Equatable, Sendable {
    public var first: ModelIdentityEvidence
    public var second: ModelIdentityEvidence

    public init(first: ModelIdentityEvidence, second: ModelIdentityEvidence) {
        self.first = first
        self.second = second
    }
}

public struct MetadataEvidence: Codable, Equatable, Sendable {
    public var cwd: String
    public var workspaceRoot: String?
    public var tty: String?
    public var parentPID: Int32?
    public var processTree: [Int32]
    public var lastObservedAt: Date
    public var closedAt: Date?
    /// When the session began, as its provider records it. Optional because
    /// hook traffic alone cannot know.
    public var startedAt: Date?
    /// When this session first carried actual work, set once and never moved.
    ///
    /// A session that only ever emitted `SessionStart` is an open prompt nobody
    /// has typed into yet. Counting it would make the rail claim work that does
    /// not exist, so the presentation filter hides it until this is set.
    public var firstPromptAt: Date?
    public var providerVersion: String?
    public var parentLink: ParentLinkEvidence?
    /// Sticky fail-closed state: two fresh exact providers disagreed about the
    /// parent. No later event may silently choose one without a new explicit
    /// conflict-resolution contract.
    public var parentLinkConflicted: Bool
    /// Host classification and per-window token, frozen at first sight. They
    /// describe where this session LIVES, which does not change for its life.
    public var hostProgram: String?
    public var hostWindowToken: String?
    /// Newest observed append instant of a sub-agent transcript belonging to
    /// this session. Evidence that background agent work is running after the
    /// main turn finished. Optional and additive: absent in every state file
    /// written before it existed, and unknown keys are ignored on the way
    /// back, so no schema bump is required.
    public var backgroundActivityAt: Date?
    /// Content-free fact: background work was observed behind an ENDED main
    /// turn and nothing has verified its completion since. Holds the newest
    /// such observation instant. Unlike `backgroundActivityAt` it does not
    /// expire after `backgroundActiveWindow`: Claude Code exposes no
    /// background lifecycle end (ADR-018, ADR-022), so silence is not proof
    /// that the work finished. It is no job identity and no "still running"
    /// claim. Cleared by a new main turn that is not older than it, and by
    /// root end (session ended or its process missing). Optional and
    /// additive like `backgroundActivityAt`: absent in older state files,
    /// so no schema bump is required.
    public var backgroundCompletionUnverifiedAt: Date?
    /// Structured model identity reported by the client, including the
    /// evidence coordinates that decide whether a later claim may affect it.
    /// This is a schema-V5 field; V4 migration initializes it as absent.
    public var modelIdentityEvidence: ModelIdentityEvidence?
    /// Sticky fail-closed record of two fresh exact claims that disagreed.
    public var modelIdentityConflict: ModelIdentityConflictEvidence?

    /// Presentation-facing value. Conflicted or absent evidence is unknown.
    public var modelIdentity: ModelIdentity? {
        guard modelIdentityConflict == nil else { return nil }
        return modelIdentityEvidence?.identity
    }

    public var modelIdentityConflicted: Bool { modelIdentityConflict != nil }

    /// Only a non-conflicting exact relationship may affect aggregation.
    /// Legacy V3 parent IDs decode as heuristic evidence and therefore return
    /// nil here until a fresh exact Hook/OTLP event re-establishes the link.
    public var parentSessionID: String? {
        get {
            guard !parentLinkConflicted,
                parentLink?.confidence == .exact
            else { return nil }
            return parentLink?.parentSessionID
        }
        set {
            parentLinkConflicted = false
            parentLink = newValue.map {
                ParentLinkEvidence(
                    parentSessionID: $0,
                    sensor: SensorID(kind: .unknown),
                    confidence: .exact,
                    observedAt: lastObservedAt,
                    ingestSequence: 0)
            }
        }
    }

    public init(
        cwd: String, workspaceRoot: String? = nil, tty: String?, parentPID: Int32?, processTree: [Int32],
        lastObservedAt: Date, closedAt: Date?, startedAt: Date? = nil
    ) {
        self.init(
            cwd: cwd,
            workspaceRoot: workspaceRoot,
            tty: tty,
            parentPID: parentPID,
            processTree: processTree,
            lastObservedAt: lastObservedAt,
            closedAt: closedAt,
            startedAt: startedAt,
            providerVersion: nil,
            parentSessionID: nil)
    }

    public init(
        cwd: String, workspaceRoot: String? = nil, tty: String?, parentPID: Int32?, processTree: [Int32],
        lastObservedAt: Date, closedAt: Date?, startedAt: Date? = nil,
        firstPromptAt: Date? = nil,
        providerVersion: String?,
        parentSessionID: String? = nil,
        hostProgram: String? = nil,
        hostWindowToken: String? = nil
    ) {
        self.cwd = cwd
        self.workspaceRoot = workspaceRoot
        self.tty = tty
        self.parentPID = parentPID
        self.processTree = processTree
        self.lastObservedAt = lastObservedAt
        self.closedAt = closedAt
        self.startedAt = startedAt
        self.firstPromptAt = firstPromptAt
        self.providerVersion = providerVersion
        self.parentLink = parentSessionID.map {
            ParentLinkEvidence(
                parentSessionID: $0,
                sensor: SensorID(kind: .unknown),
                confidence: .exact,
                observedAt: lastObservedAt,
                ingestSequence: 0)
        }
        self.parentLinkConflicted = false
        self.hostProgram = hostProgram
        self.hostWindowToken = hostWindowToken
        self.backgroundActivityAt = nil
        self.backgroundCompletionUnverifiedAt = nil
        self.modelIdentityEvidence = nil
        self.modelIdentityConflict = nil
    }

    private enum CodingKeys: String, CodingKey {
        case cwd, workspaceRoot, tty, parentPID, processTree
        case lastObservedAt, closedAt, startedAt, firstPromptAt, providerVersion
        case parentLink, parentLinkConflicted
        // V3 compatibility only. V4 never writes this unqualified field.
        case parentSessionID
        case hostProgram, hostWindowToken
        case backgroundActivityAt, backgroundCompletionUnverifiedAt
        case modelIdentityEvidence, modelIdentityConflict
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        cwd = try values.decode(String.self, forKey: .cwd)
        workspaceRoot = try values.decodeIfPresent(String.self, forKey: .workspaceRoot)
        tty = try values.decodeIfPresent(String.self, forKey: .tty)
        parentPID = try values.decodeIfPresent(Int32.self, forKey: .parentPID)
        processTree = try values.decode([Int32].self, forKey: .processTree)
        lastObservedAt = try values.decode(Date.self, forKey: .lastObservedAt)
        closedAt = try values.decodeIfPresent(Date.self, forKey: .closedAt)
        startedAt = try values.decodeIfPresent(Date.self, forKey: .startedAt)
        firstPromptAt = try values.decodeIfPresent(Date.self, forKey: .firstPromptAt)
        providerVersion = try values.decodeIfPresent(String.self, forKey: .providerVersion)
        hostProgram = try values.decodeIfPresent(String.self, forKey: .hostProgram)
        hostWindowToken = try values.decodeIfPresent(String.self, forKey: .hostWindowToken)
        backgroundActivityAt = try values.decodeIfPresent(Date.self, forKey: .backgroundActivityAt)
        backgroundCompletionUnverifiedAt = try values.decodeIfPresent(
            Date.self, forKey: .backgroundCompletionUnverifiedAt)
        modelIdentityEvidence = try values.decodeIfPresent(
            ModelIdentityEvidence.self, forKey: .modelIdentityEvidence)
        modelIdentityConflict = try values.decodeIfPresent(
            ModelIdentityConflictEvidence.self, forKey: .modelIdentityConflict)
        parentLinkConflicted =
            try values.decodeIfPresent(
                Bool.self, forKey: .parentLinkConflicted) ?? false
        parentLink = try values.decodeIfPresent(ParentLinkEvidence.self, forKey: .parentLink)
        if parentLink == nil,
            let legacyID = try values.decodeIfPresent(String.self, forKey: .parentSessionID)
        {
            parentLink = ParentLinkEvidence(
                parentSessionID: legacyID,
                sensor: SensorID(kind: .unknown),
                confidence: .heuristic,
                observedAt: lastObservedAt,
                ingestSequence: 0)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(cwd, forKey: .cwd)
        try values.encodeIfPresent(workspaceRoot, forKey: .workspaceRoot)
        try values.encodeIfPresent(tty, forKey: .tty)
        try values.encodeIfPresent(parentPID, forKey: .parentPID)
        try values.encode(processTree, forKey: .processTree)
        try values.encode(lastObservedAt, forKey: .lastObservedAt)
        try values.encodeIfPresent(closedAt, forKey: .closedAt)
        try values.encodeIfPresent(startedAt, forKey: .startedAt)
        try values.encodeIfPresent(firstPromptAt, forKey: .firstPromptAt)
        try values.encodeIfPresent(providerVersion, forKey: .providerVersion)
        try values.encodeIfPresent(parentLink, forKey: .parentLink)
        if parentLinkConflicted {
            try values.encode(true, forKey: .parentLinkConflicted)
        }
        try values.encodeIfPresent(hostProgram, forKey: .hostProgram)
        try values.encodeIfPresent(hostWindowToken, forKey: .hostWindowToken)
        try values.encodeIfPresent(backgroundActivityAt, forKey: .backgroundActivityAt)
        try values.encodeIfPresent(
            backgroundCompletionUnverifiedAt, forKey: .backgroundCompletionUnverifiedAt)
        try values.encodeIfPresent(modelIdentityEvidence, forKey: .modelIdentityEvidence)
        try values.encodeIfPresent(modelIdentityConflict, forKey: .modelIdentityConflict)
    }
}

public struct SessionEvidence: Codable, Equatable, Sendable {
    /// V3 source of truth: one latest observation per sensor. The legacy
    /// `providerStatus` remains as a materialized rollback projection for one
    /// release and is never used to erase a conflicting ledger entry.
    public var statusLedger: [String: SensorEvidence]
    public var livenessLedger: [String: SensorLivenessEvidence]
    public var providerStatus: ProviderStatusEvidence?
    public var liveness: LivenessEvidence
    public var attention: AttentionEvidence?
    public var windowBinding: WindowBindingEvidence?
    public var metadata: MetadataEvidence

    public init(
        providerStatus: ProviderStatusEvidence?, liveness: LivenessEvidence,
        attention: AttentionEvidence?, windowBinding: WindowBindingEvidence?,
        metadata: MetadataEvidence
    ) {
        self.init(
            providerStatus: providerStatus,
            liveness: liveness,
            attention: attention,
            windowBinding: windowBinding,
            metadata: metadata,
            statusLedger: nil,
            livenessLedger: nil)
    }

    public init(
        providerStatus: ProviderStatusEvidence?, liveness: LivenessEvidence,
        attention: AttentionEvidence?, windowBinding: WindowBindingEvidence?,
        metadata: MetadataEvidence,
        statusLedger: [String: SensorEvidence]?,
        livenessLedger: [String: SensorLivenessEvidence]?
    ) {
        self.providerStatus = providerStatus
        self.liveness = liveness
        self.attention = attention
        self.windowBinding = windowBinding
        self.metadata = metadata
        if let statusLedger {
            self.statusLedger = statusLedger
        } else if let providerStatus {
            let candidate = providerStatus.sensorEvidence
            self.statusLedger = [candidate.sensor.storageKey: candidate]
        } else {
            self.statusLedger = [:]
        }
        if let livenessLedger {
            self.livenessLedger = livenessLedger
        } else {
            let candidate = liveness.sensorEvidence
            self.livenessLedger = [candidate.sensor.storageKey: candidate]
        }
    }

    private enum CodingKeys: String, CodingKey {
        case statusLedger, livenessLedger
        case providerStatus, liveness, attention, metadata
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        providerStatus = try values.decodeIfPresent(
            ProviderStatusEvidence.self, forKey: .providerStatus)
        liveness = try values.decode(LivenessEvidence.self, forKey: .liveness)
        attention = try values.decodeIfPresent(AttentionEvidence.self, forKey: .attention)
        metadata = try values.decode(MetadataEvidence.self, forKey: .metadata)
        statusLedger =
            try values.decodeIfPresent(
                [String: SensorEvidence].self, forKey: .statusLedger) ?? [:]
        livenessLedger =
            try values.decodeIfPresent(
                [String: SensorLivenessEvidence].self, forKey: .livenessLedger) ?? [:]
        if statusLedger.isEmpty, let providerStatus {
            let candidate = providerStatus.sensorEvidence
            statusLedger[candidate.sensor.storageKey] = candidate
        }
        if livenessLedger.isEmpty {
            let candidate = liveness.sensorEvidence
            livenessLedger[candidate.sensor.storageKey] = candidate
        }
        // Live AX bindings and WindowTokens are intentionally never restored.
        windowBinding = nil
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encodeIfPresent(providerStatus, forKey: .providerStatus)
        try values.encode(liveness, forKey: .liveness)
        try values.encodeIfPresent(attention, forKey: .attention)
        try values.encode(metadata, forKey: .metadata)
        try values.encode(statusLedger, forKey: .statusLedger)
        try values.encode(livenessLedger, forKey: .livenessLedger)
        // windowBinding is process-local live state and must not reach disk.
    }
}

/// Normalized, content-free breadcrumb. `kind` is always one of the fixed
/// identifiers written by the reducer, never free text.
public struct HistoryEntry: Codable, Equatable, Sendable {
    public var at: Date
    public var kind: String
    public var source: EvidenceSource

    public init(at: Date, kind: String, source: EvidenceSource) {
        self.at = at
        self.kind = kind
        self.source = source
    }
}

public struct BoundedEventHistory: Codable, Equatable, Sendable {
    public static let maxEntries = 32

    public var entries: [HistoryEntry]

    public init(entries: [HistoryEntry]) {
        self.entries = entries
    }

    public mutating func append(_ entry: HistoryEntry) {
        entries.append(entry)
        if entries.count > Self.maxEntries {
            entries.removeFirst(entries.count - Self.maxEntries)
        }
    }
}

public struct SessionRecordV3: Codable, Equatable, Sendable {
    public var identity: SessionIdentity
    public var evidence: SessionEvidence
    public var history: BoundedEventHistory

    /// The hook parent, with a matching recorded generation, is the session's
    /// worker per the relay contract. Recency-only or legacy bindings do not
    /// qualify for the shorter Antigravity presentation clock.
    public var hasExactAntigravityProcessBinding: Bool {
        identity.key.provider == "antigravity"
            && identity.process != nil
            && identity.processEvidence?.source == .hook
            && identity.processEvidence?.confidence == .exact
            && evidence.metadata.parentPID == identity.process?.pid
            && evidence.metadata.processTree.first == identity.process?.pid
    }

    public var hasConfirmedProcessLoss: Bool {
        guard hasExactAntigravityProcessBinding,
            case .staleSuspected(reason: .processMissing, _) = evidence.liveness.assessment,
            let exit = evidence.livenessLedger[SensorID.confirmedProcessExit.storageKey],
            exit.assessment == evidence.liveness.assessment,
            let binding = identity.processEvidence
        else { return false }
        return exit.observedAt >= binding.observedAt
    }

    public var verifiedOpenRolloutAt: Date? {
        guard identity.key.provider == "codex", identity.process != nil,
            case .live = evidence.liveness.assessment,
            evidence.providerStatus?.activity == .working,
            let binding = identity.processEvidence,
            let presence = evidence.livenessLedger[SensorID.verifiedOpenRollout.storageKey],
            case .live = presence.assessment,
            presence.observedAt >= binding.observedAt,
            presence.ingestSequence >= binding.ingestSequence
        else { return nil }
        return presence.observedAt
    }

    public init(identity: SessionIdentity, evidence: SessionEvidence, history: BoundedEventHistory) {
        self.identity = identity
        self.evidence = evidence
        self.history = history
    }
}

/// Source-compatible name retained while downstream modules move to V3.
public typealias SessionRecordV2 = SessionRecordV3

/// Projected UI view. Field-compatible with the former Session struct so the
/// projections and CLI keep reading the same shape. NEVER persisted, hence
/// deliberately not Codable.
public struct EffectiveSession: Equatable, Sendable {
    public var key: SessionKey
    public var cwd: String
    public var workspaceRoot: String?
    public var tty: String?
    /// Host family from the hook locator (e.g. `vsCodeFamily`), when known.
    public var hostProgram: String?
    public var parentPID: Int32?
    public var processTree: [Int32]
    public var activity: ActivityState
    public var attention: AttentionState
    public var confidence: Confidence
    public var lifecycle: Lifecycle
    public var activityChangedAt: Date
    public var lastObservedAt: Date
    public var closedAt: Date?
    /// When the session began, when the provider records it.
    public var startedAt: Date?
    /// When work first appeared. Nil means the session has only ever announced
    /// itself, and the presentation filter keeps it out of the rail and counts.
    public var firstPromptAt: Date?
    public var fusionDecision: FusionDecision
    /// From liveness.assessment when staleSuspected; nil otherwise.
    public var staleReason: StaleReason?
    /// When the current stale suspicion began; nil when not staleSuspected.
    public var staleSince: Date?
    /// True when the record carries a process identity for probe-based liveness.
    public var hasProcessIdentity: Bool
    /// An admitted kernel-confirmed process exit still governs this stale session.
    public var hasConfirmedProcessLoss: Bool
    /// Recent session-specific open-rollout evidence, independent of status age.
    public var verifiedOpenRolloutAt: Date?
    /// Newest sub-agent transcript append, from `MetadataEvidence`. Read by
    /// `SessionSort.isBackgroundActive`; nil for providers without one.
    public var backgroundActivityAt: Date?
    /// From `MetadataEvidence.backgroundCompletionUnverifiedAt`. Read by
    /// `SessionSort.isBackgroundCompletionUnverified`; nil when no background
    /// work is pending verification.
    public var backgroundCompletionUnverifiedAt: Date?
    /// Client-reported model identity, when a structured field proved it.
    /// Nil means "not reported or contradictory", never a guess.
    public var modelIdentity: ModelIdentity?

    public var projectName: String {
        let stablePath = workspaceRoot?.trimmingCharacters(in: .whitespacesAndNewlines)
        return URL(fileURLWithPath: stablePath?.isEmpty == false ? stablePath! : cwd).lastPathComponent
    }

    /// True when the selected status came from an aggregated child session.
    /// The synthetic sensor exists only in this read-time projection. Until a
    /// selected member key and exact binding are carried alongside it, root
    /// acknowledgement and navigation are unsafe and must stay disabled.
    public var statusIsSubagentDerived: Bool {
        fusionDecision.supportingSensors.contains {
            $0.instance.hasPrefix("subagent-")
        }
    }

    public init(
        key: SessionKey, cwd: String, workspaceRoot: String? = nil,
        tty: String?, parentPID: Int32?,
        processTree: [Int32], activity: ActivityState, attention: AttentionState,
        confidence: Confidence, lifecycle: Lifecycle, activityChangedAt: Date,
        lastObservedAt: Date, closedAt: Date?, startedAt: Date? = nil,
        firstPromptAt: Date? = nil,
        hostProgram: String? = nil,
        staleReason: StaleReason? = nil, staleSince: Date? = nil,
        hasProcessIdentity: Bool = false,
        backgroundActivityAt: Date? = nil,
        modelIdentity: ModelIdentity? = nil,
        backgroundCompletionUnverifiedAt: Date? = nil,
        hasConfirmedProcessLoss: Bool = false, verifiedOpenRolloutAt: Date? = nil
    ) {
        self.init(
            key: key,
            cwd: cwd,
            workspaceRoot: workspaceRoot,
            tty: tty,
            parentPID: parentPID,
            processTree: processTree,
            activity: activity,
            attention: attention,
            confidence: confidence,
            lifecycle: lifecycle,
            activityChangedAt: activityChangedAt,
            lastObservedAt: lastObservedAt,
            closedAt: closedAt,
            startedAt: startedAt,
            firstPromptAt: firstPromptAt,
            hostProgram: hostProgram,
            fusionDecision: FusionDecision(
                activity: activity,
                lifecycle: lifecycle,
                confidence: confidence,
                score: confidence == .exact ? 1 : (confidence == .heuristic ? 0.65 : 0),
                supportingSensors: [],
                conflicts: [],
                reason: confidence == .exact
                    ? .authoritative
                    : (confidence == .heuristic ? .heuristic : .noEvidence),
                observedAt: lastObservedAt,
                activitySince: activityChangedAt,
                age: nil),
            staleReason: staleReason,
            staleSince: staleSince,
            hasProcessIdentity: hasProcessIdentity,
            backgroundActivityAt: backgroundActivityAt,
            modelIdentity: modelIdentity,
            backgroundCompletionUnverifiedAt: backgroundCompletionUnverifiedAt,
            hasConfirmedProcessLoss: hasConfirmedProcessLoss,
            verifiedOpenRolloutAt: verifiedOpenRolloutAt)
    }

    public init(
        key: SessionKey, cwd: String, workspaceRoot: String? = nil,
        tty: String?, parentPID: Int32?,
        processTree: [Int32], activity: ActivityState, attention: AttentionState,
        confidence: Confidence, lifecycle: Lifecycle, activityChangedAt: Date,
        lastObservedAt: Date, closedAt: Date?, startedAt: Date? = nil,
        firstPromptAt: Date? = nil,
        hostProgram: String? = nil,
        fusionDecision: FusionDecision,
        staleReason: StaleReason? = nil, staleSince: Date? = nil,
        hasProcessIdentity: Bool = false,
        backgroundActivityAt: Date? = nil,
        modelIdentity: ModelIdentity? = nil,
        backgroundCompletionUnverifiedAt: Date? = nil,
        hasConfirmedProcessLoss: Bool = false, verifiedOpenRolloutAt: Date? = nil
    ) {
        self.key = key
        self.cwd = cwd
        self.workspaceRoot = workspaceRoot
        self.tty = tty
        self.hostProgram = hostProgram
        self.parentPID = parentPID
        self.processTree = processTree
        self.activity = activity
        self.attention = attention
        self.confidence = confidence
        self.lifecycle = lifecycle
        self.activityChangedAt = activityChangedAt
        self.lastObservedAt = lastObservedAt
        self.closedAt = closedAt
        self.startedAt = startedAt
        self.firstPromptAt = firstPromptAt
        self.fusionDecision = fusionDecision
        self.staleReason = staleReason
        self.staleSince = staleSince
        self.hasProcessIdentity = hasProcessIdentity
        self.hasConfirmedProcessLoss = hasConfirmedProcessLoss
        self.verifiedOpenRolloutAt = verifiedOpenRolloutAt
        self.backgroundActivityAt = backgroundActivityAt
        self.backgroundCompletionUnverifiedAt = backgroundCompletionUnverifiedAt
        self.modelIdentity = modelIdentity
    }
}
