import Foundation
import DomainCore

/// The one bound on how many sessions a state file may hold, and the one
/// policy for getting back under it. Writer (`SessionStore`) and loader
/// (`StateMigrator`) both use this, so a file the writer produces always
/// loads without a repair, and a file above the cap loads with one instead of
/// being quarantined.
///
/// Why this exists: the loader used to reject any file with more than
/// `maxSessions` sessions as corrupt while nothing on the write side ever
/// capped the count. Only ENDED sessions are purged by age; live and suspect
/// ones are kept indefinitely, so a store that crossed the cap saved fine and
/// lost everything on the next launch.
///
/// Pure and deterministic: same state, same result, on every machine.
public enum SessionCapPolicy {

    /// Hard bound on persisted sessions. Shared with `StateMigrator`.
    public static let maxSessions = 2_048

    /// Which sessions were removed to get under the cap, by tier. The keys are
    /// storage keys, sorted, so the result is auditable and reproducible.
    public struct Eviction: Equatable, Sendable {
        /// Tier 1: ended sessions, oldest end first.
        public var endedKeys: [String] = []
        /// Tier 2: `staleSuspected` sessions (any `StaleReason`), oldest
        /// evidence first. Their liveness is unverifiable by definition: the
        /// process was not found, the machine slept, or the record was loaded
        /// from disk and never reconfirmed. Dropping one loses nothing the
        /// product may present as exact.
        public var staleKeys: [String] = []
        /// Tier 3: live sessions, oldest evidence first. Only ever non-empty
        /// when live sessions ALONE exceed the cap and the caller allowed it
        /// (the on-disk snapshot). Never for in-memory state.
        public var liveKeys: [String] = []

        public init(endedKeys: [String] = [], staleKeys: [String] = [], liveKeys: [String] = []) {
            self.endedKeys = endedKeys
            self.staleKeys = staleKeys
            self.liveKeys = liveKeys
        }

        public var isEmpty: Bool { endedKeys.isEmpty && staleKeys.isEmpty && liveKeys.isEmpty }
        public var count: Int { endedKeys.count + staleKeys.count + liveKeys.count }
        /// Every evicted key, for the repair report.
        public var allKeys: [String] { (endedKeys + staleKeys + liveKeys).sorted() }
    }

    /// Removes expendable sessions until the count is within `cap`. Live
    /// sessions are never removed, so the result can still exceed the cap when
    /// live sessions alone do; callers that must guarantee the bound (the
    /// persistence snapshot, the loader) use `bounding(_:cap:)` instead.
    ///
    /// The common case, count within the cap, returns the input untouched and
    /// allocates nothing: this runs on every applied event.
    public static func evictingExpendable(
        _ state: MonitorState, cap: Int = maxSessions
    ) -> (state: MonitorState, eviction: Eviction) {
        evict(state, cap: cap, allowingLive: false)
    }

    /// Guarantees `state.sessions.count <= cap`. Evicts ended, then stale,
    /// then, only if live sessions alone still exceed the cap, the live
    /// sessions with the oldest evidence. The newest `cap` live sessions by
    /// `metadata.lastObservedAt` survive.
    public static func bounding(
        _ state: MonitorState, cap: Int = maxSessions
    ) -> (state: MonitorState, eviction: Eviction) {
        evict(state, cap: cap, allowingLive: true)
    }

    private static func evict(
        _ state: MonitorState, cap: Int, allowingLive: Bool
    ) -> (state: MonitorState, eviction: Eviction) {
        let cap = max(0, cap)
        guard state.sessions.count > cap else { return (state, Eviction()) }
        var excess = state.sessions.count - cap

        var ended: [(key: String, at: Date, observed: Date)] = []
        var stale: [(key: String, observed: Date, since: Date)] = []
        var live: [(key: String, observed: Date)] = []
        for (key, record) in state.sessions {
            let observed = record.evidence.metadata.lastObservedAt
            switch record.evidence.liveness.assessment {
            case .ended(_, let at):
                ended.append((key, at, observed))
            case .staleSuspected(_, let since):
                stale.append((key, observed, since))
            case .live:
                live.append((key, observed))
            }
        }

        var eviction = Eviction()
        // Oldest first within every tier; the key is the last tie-breaker so
        // two runs over equal timestamps evict the same sessions.
        ended.sort {
            if $0.at != $1.at { return $0.at < $1.at }
            if $0.observed != $1.observed { return $0.observed < $1.observed }
            return $0.key < $1.key
        }
        eviction.endedKeys = ended.prefix(excess).map(\.key)
        excess -= eviction.endedKeys.count

        if excess > 0 {
            stale.sort {
                if $0.observed != $1.observed { return $0.observed < $1.observed }
                if $0.since != $1.since { return $0.since < $1.since }
                return $0.key < $1.key
            }
            eviction.staleKeys = stale.prefix(excess).map(\.key)
            excess -= eviction.staleKeys.count
        }

        if excess > 0 && allowingLive {
            live.sort {
                if $0.observed != $1.observed { return $0.observed < $1.observed }
                return $0.key < $1.key
            }
            eviction.liveKeys = live.prefix(excess).map(\.key)
        }

        guard !eviction.isEmpty else { return (state, eviction) }
        var next = state
        for key in eviction.endedKeys { next.sessions.removeValue(forKey: key) }
        for key in eviction.staleKeys { next.sessions.removeValue(forKey: key) }
        for key in eviction.liveKeys { next.sessions.removeValue(forKey: key) }
        eviction.endedKeys.sort()
        eviction.staleKeys.sort()
        eviction.liveKeys.sort()
        return (next, eviction)
    }
}
