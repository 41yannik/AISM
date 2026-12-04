import Foundation

public enum InputReason: String, Codable, Sendable, Equatable, CaseIterable {
    case permission
    case question
    case elicitation
    /// The provider stopped because the available turn/session budget was exhausted.
    case sessionLimit
    /// A user or provider cancelled the current turn before it completed.
    case interrupted
}

public enum ActivityState: Codable, Sendable, Equatable {
    case working
    case needsInput(InputReason)
    case turnFinished
    case idle
    case error
    case unknown
}

public enum AttentionState: String, Codable, Sendable, Equatable {
    case seen
    case unseen
}

public enum Confidence: String, Codable, Sendable, Equatable {
    case exact
    case heuristic
    case unknown
}

public enum Lifecycle: String, Codable, Sendable, Equatable {
    case live
    case stale
    case closed
}

public struct SessionKey: Hashable, Codable, Sendable {
    public let provider: String
    public let providerSessionID: String

    public init(provider: String, providerSessionID: String) {
        self.provider = provider
        self.providerSessionID = providerSessionID
    }

    /// Stable string form used as dictionary key in persisted state.
    public var storageKey: String { "\(provider)#\(providerSessionID)" }
}

public struct MonitorState: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 6
    public static let maxRecentEventIDs = 512

    public var schemaVersion: Int
    /// Keyed by SessionKey.storageKey so the persisted JSON stays a plain object.
    public var sessions: [String: SessionRecordV3]
    /// Bounded FIFO of applied event IDs, used for idempotency. Backed by an
    /// index rather than a plain array: this is queried once per event, and a
    /// linear scan there is a per-event cost that grows with the bound.
    public var recentEventIDs: RecentEventIndex
    /// Monotone apply counter; stamped into ProviderStatusEvidence.ingestSequence.
    public var appliedSequence: UInt64

    public init(
        schemaVersion: Int, sessions: [String: SessionRecordV3],
        recentEventIDs: [String], appliedSequence: UInt64 = 0
    ) {
        self.schemaVersion = schemaVersion
        self.sessions = sessions
        self.recentEventIDs = RecentEventIndex(recentEventIDs)
        self.appliedSequence = appliedSequence
    }

    public static var empty: MonitorState {
        MonitorState(schemaVersion: currentSchemaVersion, sessions: [:], recentEventIDs: [])
    }

    /// Projected UI view of every session (any lifecycle; callers filter).
    public func effectiveSessions(now: Date, policy: ProjectionPolicy = ProjectionPolicy()) -> [EffectiveSession] {
        SessionAggregation.records(sessions)
            .map { SessionProjector.project($0, now: now, policy: policy) }
    }
}
