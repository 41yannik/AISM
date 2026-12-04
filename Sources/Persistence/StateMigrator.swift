import Foundation
import DomainCore

/// Decodes any known persisted schema and returns current-schema state.
/// v1 types are private verbatim copies of the pre-Phase-C model, so the
/// migrator keeps decoding old files even as DomainCore evolves.
public enum StateMigrator {

    /// Not a second constant: the writer bounds the state it saves with the
    /// same policy, so this is the one value both sides agree on.
    static let maxSessions = SessionCapPolicy.maxSessions
    static let maxIdentityBytes = 512
    static let maxProviderBytes = 128
    static let maxCWDBytes = 4_096
    static let maxTTYBytes = 1_024
    static let maxHistoryKindBytes = 128

    public enum MigrationResult: Equatable {
        case ok(MonitorState)
        /// Loaded, but at least one session needed repair. `FileStateStore`
        /// backs up the pre-repair file before returning this, because the
        /// caller's next `save` overwrites the only copy that still holds
        /// what was removed.
        ///
        /// - `droppedSessionKeys`: the session's own identity was not
        ///   trustworthy, so the whole session went rather than taking the
        ///   rest of the file down with it.
        /// - `sanitizedSessionKeys`: the session survived, but one piece of
        ///   METADATA was discarded. Naming them keeps the removal auditable
        ///   instead of silent.
        /// - `cappedSessionKeys`: valid sessions evicted by `SessionCapPolicy`
        ///   because the file held more than `maxSessions`. Kept apart from
        ///   `droppedSessionKeys` because the user is told something
        ///   different: nothing about them was invalid, they were the oldest
        ///   ended or stale ones and no longer fit. The backup is the only
        ///   place they survive.
        case repaired(
            MonitorState,
            droppedSessionKeys: [String],
            sanitizedSessionKeys: [String],
            cappedSessionKeys: [String])
        case corrupt
        case newerSchema(Int)
    }

    /// What `validateAndNormalize` had to change to make a file loadable.
    struct Repairs: Equatable {
        var droppedSessionKeys: [String] = []
        var sanitizedSessionKeys: [String] = []
        var cappedSessionKeys: [String] = []

        var isEmpty: Bool {
            droppedSessionKeys.isEmpty && sanitizedSessionKeys.isEmpty
                && cappedSessionKeys.isEmpty
        }

        var sorted: Repairs {
            Repairs(
                droppedSessionKeys: droppedSessionKeys.sorted(),
                sanitizedSessionKeys: sanitizedSessionKeys.sorted(),
                cappedSessionKeys: cappedSessionKeys.sorted())
        }
    }

    public static func migrate(data: Data) -> MigrationResult {
        struct VersionProbe: Decodable { let schemaVersion: Int }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let probe = try? decoder.decode(VersionProbe.self, from: data) else { return .corrupt }
        if probe.schemaVersion > MonitorState.currentSchemaVersion {
            return .newerSchema(probe.schemaVersion)
        }
        if probe.schemaVersion == MonitorState.currentSchemaVersion {
            guard let decoded = try? decoder.decode(LossyStateEnvelope.self, from: data) else {
                return .corrupt
            }
            guard let result = validateAndNormalize(decoded.state) else { return .corrupt }
            return Self.result(merging(decoded.undecodableSessionKeys, into: result))
        }
        if probe.schemaVersion == 2 || probe.schemaVersion == 3
            || probe.schemaVersion == 4 || probe.schemaVersion == 5
        {
            // Resilient decoders accept the V2 materialized status, the V3
            // unqualified parentSessionID and V4's ordered parent link. V5
            // adds ordered model-identity evidence; every earlier schema
            // migrates that channel as absent rather than inventing a model.
            guard let decoded = try? decoder.decode(LossyStateEnvelope.self, from: data) else {
                return .corrupt
            }
            var state = decoded.state
            // V6 orders process ownership separately from status/liveness.
            // Preserve legacy PID/start pairs, but do not fabricate the source
            // or observation time at which that association was established.
            for key in state.sessions.keys {
                state.sessions[key]?.identity.processEvidence = nil
            }
            state.schemaVersion = MonitorState.currentSchemaVersion
            guard let result = validateAndNormalize(state) else { return .corrupt }
            return Self.result(merging(decoded.undecodableSessionKeys, into: result))
        }
        guard probe.schemaVersion == 1,
            let legacy = try? decoder.decode(LegacyStateV1.self, from: data)
        else { return .corrupt }
        guard let result = validateAndNormalize(migrateV1(legacy)) else { return .corrupt }
        return Self.result(result)
    }

    private static func result(
        _ pair: (state: MonitorState, repairs: Repairs)
    ) -> MigrationResult {
        pair.repairs.isEmpty
            ? .ok(pair.state)
            : .repaired(
                pair.state,
                droppedSessionKeys: pair.repairs.droppedSessionKeys,
                sanitizedSessionKeys: pair.repairs.sanitizedSessionKeys,
                cappedSessionKeys: pair.repairs.cappedSessionKeys)
    }

    private static func merging(
        _ undecodableSessionKeys: [String],
        into result: (state: MonitorState, repairs: Repairs)
    ) -> (state: MonitorState, repairs: Repairs) {
        guard !undecodableSessionKeys.isEmpty else { return result }
        var repairs = result.repairs
        repairs.droppedSessionKeys =
            (repairs.droppedSessionKeys + undecodableSessionKeys).sorted()
        return (result.state, repairs)
    }

    /// Decodes the top-level shape by hand so one session's `Decodable`
    /// failure cannot abort the whole file's decode the way `pendingToolNames`
    /// once did: a field added to `SessionEvidence`/`ProviderStatusEvidence`
    /// without its own lenient `init(from:)` throws on any session recorded
    /// before that field existed, and a plain `decoder.decode(MonitorState
    /// .self, …)` fails the ENTIRE top-level decode on that one throw, before
    /// `validateAndNormalize` ever runs. Defense in depth alongside the
    /// per-session guards below: those catch a session that decodes but is
    /// invalid, this catches one that does not decode at all.
    ///
    /// Mirrors `MonitorState`'s own synthesized `Decodable` field-for-field
    /// (same implicit coding keys, `recentEventIDs` decoded as the
    /// `RecentEventIndex` it is actually stored as) so a file this parses
    /// differently from `MonitorState` itself would be a bug here, not a
    /// silently different behavior.
    private struct LossyStateEnvelope: Decodable {
        var schemaVersion: Int
        var sessions: [String: SessionRecordV3]
        var recentEventIDs: RecentEventIndex
        var appliedSequence: UInt64
        var undecodableSessionKeys: [String]

        private enum CodingKeys: String, CodingKey {
            case schemaVersion, sessions, recentEventIDs, appliedSequence
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
            recentEventIDs = try container.decode(RecentEventIndex.self, forKey: .recentEventIDs)
            appliedSequence = try container.decode(UInt64.self, forKey: .appliedSequence)
            let raw = try container.decode([String: LossySession].self, forKey: .sessions)
            var decoded: [String: SessionRecordV3] = [:]
            var failed: [String] = []
            for (key, entry) in raw {
                if let record = entry.value {
                    decoded[key] = record
                } else {
                    failed.append(key)
                }
            }
            sessions = decoded
            undecodableSessionKeys = failed.sorted()
        }

        var state: MonitorState {
            var state = MonitorState.empty
            state.schemaVersion = schemaVersion
            state.sessions = sessions
            state.recentEventIDs = recentEventIDs
            state.appliedSequence = appliedSequence
            return state
        }
    }

    /// One entry of the sessions dictionary: a session whose JSON shape does
    /// not match `SessionRecordV3` decodes to `nil` here instead of throwing,
    /// so it cannot abort the sessions dictionary's decode, let alone the
    /// whole file's. `JSONDecoder` parses the input into an in-memory tree
    /// before any `init(from:)` runs, so a failed `try?` here does not
    /// consume or corrupt anything the next entry needs.
    private struct LossySession: Decodable {
        let value: SessionRecordV3?
        init(from decoder: Decoder) throws {
            value = try? SessionRecordV3(from: decoder)
        }
    }

    /// File-level guards stay fail-closed: there is nothing partial to salvage
    /// from an unknown schema, an overflowed sequence counter, or a corrupt
    /// event FIFO, so any of those still quarantines the whole file (nil).
    ///
    /// A session count above `maxSessions` is NOT file-level damage any more.
    /// Every one of those sessions is individually fine; the file merely holds
    /// more than the product keeps. Quarantining it threw away up to 2048
    /// good sessions over the 2049th, and nothing on the write side ever
    /// prevented the file from getting there. The oldest expendable sessions
    /// are evicted below by `SessionCapPolicy`, reported as capped (not as
    /// dropped: they were valid), and the pre-repair backup keeps them.
    ///
    /// Per-session guards, from here down, drop only the offending session.
    /// One session with a malformed identity or an overflowed sequence used to
    /// mean `return nil` here, which is what quarantined every OTHER session
    /// in the file too — the exact mechanism that took down five real state
    /// files. `Repairs` is empty on the common path and this degrades to plain
    /// `.ok` at the call site.
    ///
    /// Dropping is reserved for damage to what MAKES the session that session:
    /// a storage key that disagrees with its identity, an empty or oversized
    /// provider/session id, an impossible pid or process tree, a ledger keyed
    /// by the wrong sensor, an overflowed ingest sequence. None of those can be
    /// repaired without inventing identity, and keeping such a record would
    /// present a guess as an exact live status.
    ///
    /// Metadata that merely DESCRIBES the session is sanitized instead: the
    /// session stays, the untrustworthy field goes, and the key is reported.
    private static func validateAndNormalize(
        _ input: MonitorState
    ) -> (state: MonitorState, repairs: Repairs)? {
        guard input.schemaVersion == MonitorState.currentSchemaVersion,
            input.appliedSequence < UInt64.max
        else { return nil }

        var state = input
        guard
            state.recentEventIDs.allSatisfy({ eventID in
                !eventID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    && eventID.utf8.count <= maxIdentityBytes
            })
        else { return nil }
        state.recentEventIDs = RecentEventIndex(
            Array(state.recentEventIDs.suffix(MonitorState.maxRecentEventIDs))
        )

        var maximumIngestSequence = state.appliedSequence
        var repairs = Repairs()
        sessionLoop: for (storageKey, var record) in state.sessions {
            func drop() {
                state.sessions.removeValue(forKey: storageKey)
                repairs.droppedSessionKeys.append(storageKey)
            }
            /// Discards one piece of metadata and keeps the session. Only for
            /// facts the session can honestly live without.
            func sanitize() {
                guard repairs.sanitizedSessionKeys.last != storageKey else { return }
                repairs.sanitizedSessionKeys.append(storageKey)
            }

            let key = record.identity.key
            guard storageKey == key.storageKey,
                !key.provider.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                key.provider.utf8.count <= maxProviderBytes,
                !key.providerSessionID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                key.providerSessionID.utf8.count <= maxIdentityBytes,
                record.evidence.metadata.cwd.utf8.count <= maxCWDBytes,
                (record.evidence.metadata.tty?.utf8.count ?? 0) <= maxTTYBytes,
                record.history.entries.allSatisfy({
                    !$0.kind.isEmpty && $0.kind.utf8.count <= maxHistoryKindBytes
                })
            else {
                drop()
                continue sessionLoop
            }

            // An oversized ledger is bounded, not fatal, and never a reason to
            // drop the session: only the entries beyond the cap are lost.
            record.evidence.statusLedger = Self.bounded(record.evidence.statusLedger)
            record.evidence.livenessLedger = Self.bounded(record.evidence.livenessLedger)

            if let process = record.identity.process,
                process.pid <= 0 || process.startTimeMicros <= 0
            {
                drop()
                continue sessionLoop
            }
            if let binding = record.identity.processEvidence {
                guard record.identity.process != nil,
                    binding.observedAt.timeIntervalSince1970.isFinite,
                    binding.confidence <= binding.source.defaultEvidenceConfidence,
                    binding.ingestSequence < UInt64.max
                else {
                    drop()
                    continue sessionLoop
                }
                maximumIngestSequence = max(maximumIngestSequence, binding.ingestSequence)
            }
            if let parentPID = record.evidence.metadata.parentPID, parentPID <= 0 {
                drop()
                continue sessionLoop
            }
            guard record.evidence.metadata.processTree.allSatisfy({ $0 > 0 }) else {
                drop()
                continue sessionLoop
            }
            record.evidence.metadata.processTree = Array(
                record.evidence.metadata.processTree.prefix(64)
            )
            record.history.entries = Array(
                record.history.entries.suffix(BoundedEventHistory.maxEntries)
            )
            if let sequence = record.evidence.providerStatus?.ingestSequence {
                guard sequence < UInt64.max else {
                    drop()
                    continue sessionLoop
                }
                maximumIngestSequence = max(maximumIngestSequence, sequence)
            }
            for (ledgerKey, evidence) in record.evidence.statusLedger {
                guard ledgerKey == evidence.sensor.storageKey,
                    !evidence.sensor.instance.isEmpty,
                    evidence.sensor.instance.utf8.count <= maxIdentityBytes,
                    evidence.ingestSequence < UInt64.max
                else {
                    drop()
                    continue sessionLoop
                }
                maximumIngestSequence = max(maximumIngestSequence, evidence.ingestSequence)
            }
            for (ledgerKey, evidence) in record.evidence.livenessLedger {
                guard ledgerKey == evidence.sensor.storageKey,
                    !evidence.sensor.instance.isEmpty,
                    evidence.sensor.instance.utf8.count <= maxIdentityBytes,
                    evidence.ingestSequence < UInt64.max
                else {
                    drop()
                    continue sessionLoop
                }
                maximumIngestSequence = max(maximumIngestSequence, evidence.ingestSequence)
            }
            if record.evidence.metadata.parentLinkConflicted {
                record.evidence.metadata.parentLink = nil
            } else if let link = record.evidence.metadata.parentLink {
                guard
                    !link.parentSessionID.trimmingCharacters(
                        in: .whitespacesAndNewlines
                    ).isEmpty,
                    link.parentSessionID.utf8.count <= maxIdentityBytes,
                    link.parentSessionID != key.providerSessionID,
                    !link.sensor.instance.isEmpty,
                    link.sensor.instance.utf8.count <= maxIdentityBytes,
                    link.ingestSequence < UInt64.max
                else {
                    drop()
                    continue sessionLoop
                }
                maximumIngestSequence = max(maximumIngestSequence, link.ingestSequence)
            }
            // The model a session talked to is METADATA, not its identity. A
            // malformed label is therefore discarded on its own, exactly as
            // `HookEventMapper` discards one at the relay boundary rather than
            // losing the lifecycle event: dropping the whole session here would
            // destroy correct liveness, attention and history over a field
            // nothing else depends on. What is never done is repairing the
            // value — a renormalized identity would be one this machine never
            // observed, and "no model" is the honest fallback.
            if let conflict = record.evidence.metadata.modelIdentityConflict {
                guard Self.validModelIdentityEvidence(conflict.first),
                    Self.validModelIdentityEvidence(conflict.second),
                    conflict.first.identity != conflict.second.identity
                else {
                    // A conflict that is not a conflict, or one built from
                    // unusable claims, proves nothing. Both channels go, which
                    // leaves the session with no model identity at all.
                    record.evidence.metadata.modelIdentityConflict = nil
                    record.evidence.metadata.modelIdentityEvidence = nil
                    sanitize()
                    state.sessions[storageKey] = record
                    continue sessionLoop
                }
                record.evidence.metadata.modelIdentityEvidence = nil
                maximumIngestSequence = max(
                    maximumIngestSequence,
                    max(conflict.first.ingestSequence, conflict.second.ingestSequence))
            } else if let model = record.evidence.metadata.modelIdentityEvidence {
                guard Self.validModelIdentityEvidence(model) else {
                    record.evidence.metadata.modelIdentityEvidence = nil
                    sanitize()
                    state.sessions[storageKey] = record
                    continue sessionLoop
                }
                maximumIngestSequence = max(maximumIngestSequence, model.ingestSequence)
            }
            state.sessions[storageKey] = record
        }
        // After the per-session guards, so an invalid session is dropped for
        // what it is rather than counted against the cap. The loader bounds
        // with the same tiers as the writer (ended, stale, then live by
        // evidence time); a file the writer saved never trips this.
        let bounded = SessionCapPolicy.bounding(state, cap: maxSessions)
        state = bounded.state
        repairs.cappedSessionKeys = bounded.eviction.allKeys
        state.appliedSequence = maximumIngestSequence
        return (state, repairs.sorted)
    }

    private static func validModelIdentityEvidence(_ evidence: ModelIdentityEvidence) -> Bool {
        evidence.confidence == .exact
            && !evidence.sensor.instance.isEmpty
            && evidence.sensor.instance.utf8.count <= maxIdentityBytes
            && evidence.ingestSequence < UInt64.max
            && evidence.identity.vendorID.utf8.count <= ModelIdentityNormalizer.maxFieldLength
            && evidence.identity.modelID.utf8.count <= ModelIdentityNormalizer.maxFieldLength
            && ModelIdentityNormalizer.normalize(
                vendor: evidence.identity.vendorID,
                model: evidence.identity.modelID
            ).identity == evidence.identity
    }

    /// Keeps the newest `maxSensorsPerSession` entries. The tie-breakers make
    /// the result identical on every machine and every launch.
    static let maxSensorsPerSession = 16

    private static func bounded<Evidence>(
        _ ledger: [String: Evidence],
        observedAt: (Evidence) -> Date,
        sequence: (Evidence) -> UInt64
    ) -> [String: Evidence] {
        guard ledger.count > maxSensorsPerSession else { return ledger }
        let kept = ledger.sorted { lhs, rhs in
            let lhsAt = observedAt(lhs.value)
            let rhsAt = observedAt(rhs.value)
            if lhsAt != rhsAt { return lhsAt > rhsAt }
            let lhsSequence = sequence(lhs.value)
            let rhsSequence = sequence(rhs.value)
            if lhsSequence != rhsSequence { return lhsSequence > rhsSequence }
            return lhs.key < rhs.key
        }.prefix(maxSensorsPerSession)
        return Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
    }

    private static func bounded(
        _ ledger: [String: SensorEvidence]
    ) -> [String: SensorEvidence] {
        bounded(ledger, observedAt: \.observedAt, sequence: \.ingestSequence)
    }

    private static func bounded(
        _ ledger: [String: SensorLivenessEvidence]
    ) -> [String: SensorLivenessEvidence] {
        bounded(ledger, observedAt: \.observedAt, sequence: \.ingestSequence)
    }

    // MARK: v1 -> v2

    private static func migrateV1(_ legacy: LegacyStateV1) -> MonitorState {
        var sessions: [String: SessionRecordV2] = [:]
        for (storageKey, old) in legacy.sessions {
            // Conservative source mapping: only v1-exact is trusted as hook.
            let wasExact = old.confidence == .exact
            let status = ProviderStatusEvidence(
                activity: old.activity,
                source: wasExact ? .hook : .system,
                confidence: wasExact ? .exact : .heuristic,
                observedAt: old.lastObservedAt,
                activitySince: old.activityChangedAt,
                ingestSequence: 0,
                terminal: false)
            let assessment: LivenessAssessment
            switch old.lifecycle {
            case .live: assessment = .live
            case .stale: assessment = .staleSuspected(reason: .recovery, since: old.lastObservedAt)
            case .closed: assessment = .ended(reason: .sessionEnd, at: old.closedAt ?? old.lastObservedAt)
            }
            sessions[storageKey] = SessionRecordV2(
                identity: SessionIdentity(key: old.key, process: nil),  // not reconstructable
                evidence: SessionEvidence(
                    providerStatus: old.activity == .unknown ? nil : status,
                    liveness: LivenessEvidence(
                        assessment: assessment, source: .system,
                        observedAt: old.lastObservedAt),
                    attention: AttentionEvidence(
                        state: old.attention, source: .system,
                        observedAt: old.lastObservedAt),
                    windowBinding: nil,  // not reconstructable
                    metadata: MetadataEvidence(
                        cwd: old.cwd, tty: old.tty, parentPID: old.parentPID,
                        processTree: old.processTree,
                        lastObservedAt: old.lastObservedAt, closedAt: old.closedAt)),
                history: BoundedEventHistory(entries: []))  // not reconstructable
        }
        return MonitorState(
            schemaVersion: MonitorState.currentSchemaVersion,
            sessions: sessions, recentEventIDs: legacy.recentEventIDs)
    }

    // MARK: Legacy v1 shapes (verbatim copies, never edit with the live model)

    private struct LegacyStateV1: Decodable {
        let schemaVersion: Int
        let sessions: [String: LegacySessionV1]
        let recentEventIDs: [String]
    }

    private struct LegacySessionV1: Decodable {
        let key: SessionKey
        let cwd: String
        let tty: String?
        let parentPID: Int32?
        let processTree: [Int32]
        let activity: ActivityState
        let attention: AttentionState
        let confidence: Confidence
        let lifecycle: Lifecycle
        let activityChangedAt: Date
        let lastObservedAt: Date
        let closedAt: Date?
    }
}
