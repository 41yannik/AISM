import Foundation
import DomainCore

/// Account mode derivable from provider files without touching credentials
/// (Codex `rate_limits`). Deliberately payload-free: the raw plan string is
/// mapped onto the enum at parse time and dropped, so no server-declared text
/// enters the observation vocabulary.
public enum DerivedAccountMode: Equatable, Sendable {
    case subscription
    case apiCredits
}

/// Incremental usage observation for one session. Numeric counters plus a
/// bounded map of model identifiers — the shape tests enforce that no
/// free-text field can exist here.
public struct SessionUsageSample: Equatable, Sendable {
    /// Totals attributed per model, because a session mixing a main model
    /// with cheaper subagent rows must not collapse into one wrong average.
    /// Bounded by `UsageLedger.maxModelsPerSession`.
    public var totalsByModel: [String: UsageTokenTotals]
    public var scope: UsageCounterScope
    public var derivedAccountMode: DerivedAccountMode?
    /// Subscription windows exactly as the provider reported them. Several
    /// windows can govern one account at once (for example 5 h and 7 d).
    public var windows: [UsageWindow]
    /// True when a model-cap drop discarded some usage. A cost must not be
    /// computed from a truncated map.
    public var totalsIncomplete: Bool
    /// Timestamp of the provider-owned quota snapshot, separate from token
    /// activity so a later token record cannot make an older window fresh.
    public var quotaObservedAt: Date?
    public var observedAt: Date
    /// Cost in US dollars exactly as the provider reported it (Grok's
    /// `costUsdTicks`), never computed here (decision 2026-09-04: no price
    /// table). Nil unless finite, not negative and the totals are complete.
    public var providerReportedCostUSD: Double?
    /// When the provider last reported a rate limit that no later turn has
    /// cleared. In memory only, like the rest of this sample.
    public var rateLimitedAt: Date?

    public init(
        totalsByModel: [String: UsageTokenTotals],
        scope: UsageCounterScope,
        derivedAccountMode: DerivedAccountMode? = nil,
        windows: [UsageWindow] = [],
        totalsIncomplete: Bool = false,
        quotaObservedAt: Date? = nil,
        observedAt: Date,
        providerReportedCostUSD: Double? = nil,
        rateLimitedAt: Date? = nil
    ) {
        self.totalsByModel = totalsByModel
        self.scope = scope
        self.derivedAccountMode = derivedAccountMode
        self.windows = Array(windows.prefix(UsageLedger.maxWindowsPerSession))
        self.totalsIncomplete = totalsIncomplete
        self.quotaObservedAt = quotaObservedAt
        self.observedAt = observedAt
        self.providerReportedCostUSD = providerReportedCostUSD
        self.rateLimitedAt = rateLimitedAt
    }

    public var hasUsage: Bool {
        totalsByModel.values.contains { !$0.isEmpty } || !windows.isEmpty
    }
}

/// Per-session accumulation state between scan rounds. Lives in
/// `LocalSourceDriver` beside the `ObservationLedger`; in-memory only by
/// design — nothing here is persisted or crosses the relay boundary.
public struct UsageAccumulator: Equatable, Sendable {
    /// Offset of the next byte not yet fully processed, always on a line
    /// boundary. A partial trailing line stays unread until the next round.
    public var byteOffset: UInt64
    public var totalsByModel: [String: UsageTokenTotals]
    public var scope: UsageCounterScope
    public var derivedAccountMode: DerivedAccountMode?
    public var windows: [UsageWindow]
    public var totalsIncomplete: Bool
    public var lastUsageAt: Date?
    public var lastQuotaAt: Date?
    /// Codex's `rate_limits.plan_type`, mapped onto the allowlist; the raw
    /// string is dropped. `codexPlanAt` is the instant of the line it came from.
    public var codexPlan: CodexPlan?
    public var codexPlanAt: Date?

    public init(
        byteOffset: UInt64,
        totalsByModel: [String: UsageTokenTotals] = [:],
        scope: UsageCounterScope,
        derivedAccountMode: DerivedAccountMode? = nil,
        windows: [UsageWindow] = [],
        totalsIncomplete: Bool = false,
        lastUsageAt: Date? = nil,
        lastQuotaAt: Date? = nil,
        codexPlan: CodexPlan? = nil,
        codexPlanAt: Date? = nil
    ) {
        self.byteOffset = byteOffset
        self.totalsByModel = totalsByModel
        self.scope = scope
        self.derivedAccountMode = derivedAccountMode
        self.windows = Array(windows.prefix(UsageLedger.maxWindowsPerSession))
        self.totalsIncomplete = totalsIncomplete
        self.lastUsageAt = lastUsageAt
        self.lastQuotaAt = lastQuotaAt
        self.codexPlan = codexPlan
        self.codexPlanAt = codexPlanAt
    }
}

/// What the usage scan knew after its last round, keyed by
/// `SessionKey.storageKey`. "Ledger rein, Ereignisse raus", the same contract
/// as `ObservationLedger`, for a separate concern.
public struct UsageLedger: Equatable, Sendable {
    public var entries: [String: UsageAccumulator]

    public static let empty = UsageLedger(entries: [:])
    /// Bounded so a long-running app cannot accumulate every session it ever
    /// saw. Entries beyond the cap are dropped deterministically by key.
    public static let maxEntries = 256
    /// A session that switches models mid-flight still stays bounded.
    public static let maxModelsPerSession = 8
    /// Providers currently expose at most a short-, week- and month-window.
    /// Four keeps malformed input bounded without constraining those shapes.
    public static let maxWindowsPerSession = 4

    public init(entries: [String: UsageAccumulator]) {
        self.entries = entries
    }
}

/// The result of one usage scan round for one provider.
public struct UsageScanResult: Sendable {
    /// Samples for sessions with known usage, keyed by storage key.
    public var samples: [String: SessionUsageSample]
    /// Accumulators for every session the source still sees. The driver
    /// replaces its entries for this provider wholesale, which retires the
    /// sessions that disappeared without any extra bookkeeping.
    public var accumulators: [String: UsageAccumulator]
    /// False when the source could not read its roster or sessions directory.
    /// The driver must keep the previous keys rather than treat this as
    /// "no sessions".
    public var sourceReadable: Bool

    public init(
        samples: [String: SessionUsageSample] = [:],
        accumulators: [String: UsageAccumulator] = [:],
        sourceReadable: Bool = true
    ) {
        self.samples = samples
        self.accumulators = accumulators
        self.sourceReadable = sourceReadable
    }
}

/// How far a usage cursor may move after folding one appended chunk.
enum UsageByteCursor {
    /// Complete lines advance by `consumed`. A full-cap chunk that produced
    /// no complete line is an oversize record: skip the chunk so a later
    /// usage line is not stalled behind it. A short chunk with no newline
    /// is a trailing partial line and stays unread.
    static func advance(consumed: Int, chunk: Data, cap: Int) -> Int {
        if consumed > 0 { return consumed }
        if chunk.count >= cap { return chunk.count }
        return 0
    }
}

/// A local source that can additionally extract incremental token usage from
/// appended file bytes. Opt-in: sources that do not conform are simply never
/// asked. The usage channel is derived display data — it never feeds the
/// store, the relay, or persistence (ADR-020).
public protocol UsageReportingSource: LocalSessionSource {
    func scanUsage(now: Date, previous: UsageLedger) -> UsageScanResult
}

/// Supplies a usage scan backed by evidence captured during this poll's status scan.
protocol PollUsageReportingSource: UsageReportingSource {
    func scanForPoll(
        now: Date, previous: KnownFileFacts
    ) -> (status: ScanResult, usage: (UsageLedger) -> UsageScanResult)
}
