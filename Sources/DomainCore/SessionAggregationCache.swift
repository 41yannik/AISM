import Foundation

/// Memoises `SessionAggregation.records` for an unchanged session table.
///
/// The aggregation depends on the session table and on nothing else, while the
/// paths that need it run on every arriving event AND on a one-second display
/// timer. Without memoisation an idle app with 200 sessions repeats the same
/// sort, the same parent walk and the same merge once a second forever, to
/// produce a result identical to the previous one.
///
/// The key is exact rather than heuristic. `appliedSequence` is monotone and
/// only the reducer advances it, so an unchanged sequence means no event was
/// applied. Retention purges remove records WITHOUT applying an event, which
/// the session count catches. Together they cover every way the table can
/// change, and neither requires hashing the records themselves — which would
/// cost more than the aggregation it is meant to avoid.
///
/// Not thread-safe by design: it belongs to one consumer (the UI model), and
/// making it an actor would put a suspension point in front of every read.
public final class SessionAggregationCache {
    private var cachedAggregated: [SessionRecordV3]?
    private var cachedSeparate: [SessionRecordV3]?
    private var cachedSequence: UInt64 = .max
    private var cachedCount = -1

    /// Counters for diagnostics and tests. A cache whose hit rate nobody can
    /// see is a cache nobody can tell is broken.
    public private(set) var hits = 0
    public private(set) var misses = 0

    public init() {}

    public func records(for state: MonitorState) -> [SessionRecordV3] {
        records(for: state, aggregatingSubagents: true)
    }

    /// Legacy/shadow projection cannot consume the V3 child slots written by
    /// `SessionAggregation`. Returning separate records there prevents a child
    /// from disappearing before the visible projector has represented it.
    public func separateRecords(for state: MonitorState) -> [SessionRecordV3] {
        records(for: state, aggregatingSubagents: false)
    }

    private func records(
        for state: MonitorState,
        aggregatingSubagents: Bool
    ) -> [SessionRecordV3] {
        let keyMatches =
            cachedSequence == state.appliedSequence
            && cachedCount == state.sessions.count
        if keyMatches,
            let cached = aggregatingSubagents ? cachedAggregated : cachedSeparate
        {
            hits += 1
            return cached
        }
        misses += 1
        if !keyMatches {
            cachedAggregated = nil
            cachedSeparate = nil
        }
        let records: [SessionRecordV3]
        if aggregatingSubagents {
            records = SessionAggregation.records(state.sessions)
            cachedAggregated = records
        } else {
            records = state.sessions.keys.sorted().compactMap { state.sessions[$0] }
            cachedSeparate = records
        }
        cachedSequence = state.appliedSequence
        cachedCount = state.sessions.count
        return records
    }

    /// Drops the memo. Only needed when something outside the state itself
    /// changes what aggregation would produce, which today is nothing — it
    /// exists so a future caller has an honest way out instead of a stale read.
    public func invalidate() {
        cachedAggregated = nil
        cachedSeparate = nil
        cachedSequence = .max
        cachedCount = -1
    }

    public var hitRate: Double {
        let total = hits + misses
        return total > 0 ? Double(hits) / Double(total) : 0
    }
}
