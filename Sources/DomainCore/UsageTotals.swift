/// Where a usage counter starts. Claude Code transcripts carry no cumulative
/// field, so AISM counts from the moment it first observes the file (no
/// backfill). Codex rollouts carry a provider-cumulative total, which is
/// exact for the whole provider session regardless of AISM's start time.
public enum UsageCounterScope: Equatable, Sendable {
    case sinceObservationStart
    case providerSessionTotal
    /// Provider-owned account quota observed locally; shared by every session
    /// signed into the same provider account.
    case providerAccountSnapshot
}

/// Token counters attributed to one model identifier. Pure value type;
/// arithmetic is exact integer addition.
public struct UsageTokenTotals: Equatable, Sendable {
    public var inputTokens: Int
    public var outputTokens: Int
    public var cacheReadTokens: Int
    public var cacheWriteTokens: Int

    public init(
        inputTokens: Int = 0,
        outputTokens: Int = 0,
        cacheReadTokens: Int = 0,
        cacheWriteTokens: Int = 0
    ) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheReadTokens = cacheReadTokens
        self.cacheWriteTokens = cacheWriteTokens
    }

    public var isEmpty: Bool {
        inputTokens == 0 && outputTokens == 0
            && cacheReadTokens == 0 && cacheWriteTokens == 0
    }

    /// A single counter above this is corrupt or hostile input, not a large
    /// session (a quadrillion tokens). Parsers treat such a record as no
    /// evidence, so sums of plausible counters cannot overflow in practice.
    public static let plausibleCounterMaximum = 1_000_000_000_000_000

    /// Sum that clamps instead of trapping: usage numbers come from files the
    /// product does not control, and a trap here would crash every scan.
    public static func saturatingAdd(_ lhs: Int, _ rhs: Int) -> Int {
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        guard overflow else { return sum }
        return rhs > 0 ? Int.max : Int.min
    }

    public static func + (lhs: UsageTokenTotals, rhs: UsageTokenTotals) -> UsageTokenTotals {
        UsageTokenTotals(
            inputTokens: saturatingAdd(lhs.inputTokens, rhs.inputTokens),
            outputTokens: saturatingAdd(lhs.outputTokens, rhs.outputTokens),
            cacheReadTokens: saturatingAdd(lhs.cacheReadTokens, rhs.cacheReadTokens),
            cacheWriteTokens: saturatingAdd(lhs.cacheWriteTokens, rhs.cacheWriteTokens))
    }

    /// True when every counter is within `plausibleCounterMaximum`.
    public var isPlausible: Bool {
        [inputTokens, outputTokens, cacheReadTokens, cacheWriteTokens].allSatisfy {
            $0 >= 0 && $0 <= Self.plausibleCounterMaximum
        }
    }
}
