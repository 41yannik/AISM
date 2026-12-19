import Foundation
import DomainCore

/// The complete UI-free projection consumed by both AppModel and the load
/// harness. Keeping records, rollout projection, rows, menu-bar status and
/// provider counters together prevents the benchmark from timing a hand-made
/// approximation of the product path.
public struct SessionDisplayProjection {
    public var records: [SessionRecordV3]
    public var sessions: [EffectiveSession]
    public var statusItem: StatusItemModel
    public var rows: [SessionRowModel]
    public var providerSensorCounts: [String: Int]
    public var providerLastObserved: [String: Date]
}

public final class SessionDisplayProjectionPipeline {
    private let aggregationCache = SessionAggregationCache()
    /// Owned here so the libproc walk behind the board's window column happens
    /// only when a session's process tree changes, not on every projection.
    private let windowLabelCache = HostWindowLabelCache()
    /// Optional provider for allowlisted chat titles (filesystem stays outside
    /// UIModel). Nil keeps projection pure for the load harness and unit tests.
    private let sessionLabelProvider: SessionLabelProviding?

    public init(sessionLabelProvider: SessionLabelProviding? = nil) {
        self.sessionLabelProvider = sessionLabelProvider
    }

    /// One policy for the whole tick. The badge and the rows read their windows
    /// from it, so passing it here once is what keeps the two from disagreeing.
    public func project(
        _ state: MonitorState,
        mode: FusionRolloutMode,
        now: Date,
        policy: ProjectionPolicy = ProjectionPolicy()
    ) -> SessionDisplayProjection {
        let records = displayedRecords(for: state, mode: mode)
        let sessions = records.map { record in
            switch mode {
            case .legacy, .shadow:
                return SessionProjector.projectLegacy(record, now: now, policy: policy)
            case .fusion:
                return SessionProjector.project(record, now: now, policy: policy)
            }
        }
        var counts: [String: Int] = [:]
        var observed: [String: Date] = [:]
        for record in state.sessions.values {
            let provider = record.identity.key.provider
            counts[provider, default: 0] +=
                record.evidence.statusLedger.count
                + record.evidence.livenessLedger.count
            let stamp = record.evidence.metadata.lastObservedAt
            observed[provider] = max(observed[provider] ?? .distantPast, stamp)
        }
        // Resolve labels for the full session list, not just the visible ones,
        // so a session that becomes visible again already has a warm cache
        // entry when the provider is memoising; providers still prune to the
        // argument set.
        let sessionLabels = sessionLabelProvider?.labels(for: sessions) ?? [:]
        return SessionDisplayProjection(
            records: records,
            sessions: sessions,
            statusItem: StatusItemProjection.make(sessions, now: now, policy: policy),
            rows: PanelViewModel.rows(
                sessions, now: now,
                windowLabels: windowLabelCache.labels(for: sessions),
                sessionLabels: sessionLabels,
                policy: policy),
            providerSensorCounts: counts,
            providerLastObserved: observed)
    }

    /// How well the window-label memo is holding. Same reason as
    /// `cacheHitRate`: a collapsed hit rate is a performance regression that
    /// nothing else would report.
    public var windowLabelCacheHitRate: Double { windowLabelCache.hitRate }

    /// The record set this mode actually displays.
    ///
    /// The shadow comparison used to call `records(for:)`, which always returns
    /// the aggregated set, while the panel in shadow mode renders the separate
    /// one. The two therefore measured different populations, and the number
    /// that gates the fusion rollout was computed over rows nobody sees. Both
    /// callers now go through this one selection, so they cannot drift apart.
    public func displayedRecords(
        for state: MonitorState,
        mode: FusionRolloutMode
    ) -> [SessionRecordV3] {
        switch mode {
        case .legacy, .shadow:
            // Aggregation adds child state only to the V3 ledger. The legacy
            // projector cannot read those slots, so collapsing here would hide
            // a child row without showing its status on the root.
            return aggregationCache.separateRecords(for: state)
        case .fusion:
            return aggregationCache.records(for: state)
        }
    }

    /// Diagnostics must count the same child rows as the selected panel mode.
    public func visibilityCounts(
        for state: MonitorState, mode: FusionRolloutMode, now: Date,
        policy: ProjectionPolicy = ProjectionPolicy()
    ) -> [String: [String: Int]] {
        SignalVisibility.counts(
            records: displayedRecords(for: state, mode: mode), mode: mode, now: now, policy: policy)
    }

    public func records(for state: MonitorState) -> [SessionRecordV3] {
        aggregationCache.records(for: state)
    }

    public var cacheHitRate: Double { aggregationCache.hitRate }
}
