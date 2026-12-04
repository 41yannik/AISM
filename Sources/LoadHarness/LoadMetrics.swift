import Foundation

/// Latency samples in microseconds with the percentiles a load report needs.
///
/// Microseconds, not seconds: the hot paths here run in tens of microseconds,
/// and a Double of seconds loses the resolution that makes a regression
/// visible.
public struct LatencySamples: Sendable {
    private var values: [Int64] = []

    public init(reservingCapacity capacity: Int = 0) {
        values.reserveCapacity(capacity)
    }

    public mutating func record(_ micros: Int64) { values.append(micros) }

    public var count: Int { values.count }
    public var totalMicros: Int64 { values.reduce(0, +) }

    /// Sorted once per accessor group. Callers ask for a handful of
    /// percentiles, so sorting on demand costs less than keeping a heap.
    public func percentiles() -> (p50: Int64, p95: Int64, p99: Int64, max: Int64) {
        guard !values.isEmpty else { return (0, 0, 0, 0) }
        let sorted = values.sorted()
        // Nearest rank, the conventional definition for latency percentiles:
        // p50 of 100 samples is the 50th, not something interpolated between
        // the 50th and 51st. Interpolation would report a latency that no
        // request actually had.
        func at(_ fraction: Double) -> Int64 {
            let rank = Int((fraction * Double(sorted.count)).rounded(.up))
            return sorted[min(sorted.count - 1, max(0, rank - 1))]
        }
        return (at(0.50), at(0.95), at(0.99), sorted[sorted.count - 1])
    }
}

/// What one scenario cost, split by the stage that spent it. The split is the
/// point: a single "it took 4 seconds" cannot tell an expensive projection
/// apart from an expensive write.
public struct LoadMeasurement: Sendable, Codable {
    public var scenario: String
    public var sessions: Int
    public var events: Int
    public var persistsToDisk: Bool

    /// Wall clock for the whole event stream, milliseconds.
    public var totalMillis: Int
    public var eventsPerSecond: Int

    /// The pure state transition, with no store and no persistence at all.
    /// Measured separately because "apply is slow" is not actionable: it only
    /// becomes actionable once the domain cost and the persistence cost are
    /// two numbers instead of one.
    public var reduceP50Micros: Int64
    public var reduceP95Micros: Int64

    /// Reducer + persistence, per event.
    public var applyP50Micros: Int64
    public var applyP95Micros: Int64
    public var applyP99Micros: Int64
    public var applyMaxMicros: Int64

    /// One full read path: aggregate + project + rows, per query.
    public var queryP50Micros: Int64
    public var queryP95Micros: Int64
    public var queryMaxMicros: Int64
    public var queries: Int

    /// Serialized state size, bytes. Grows with sessions and is written in full
    /// on every write, so it is a cost driver, not a curiosity.
    public var stateBytes: Int
    /// How many writes actually reached persistence. Since writes are coalesced
    /// this is far below the event count, and saying so is the difference
    /// between a disk row that means something and one that only looks like it.
    public var writes: Int

    public init(
        scenario: String, sessions: Int, events: Int, persistsToDisk: Bool,
        totalMillis: Int, eventsPerSecond: Int,
        reduce: (p50: Int64, p95: Int64, p99: Int64, max: Int64),
        apply: (p50: Int64, p95: Int64, p99: Int64, max: Int64),
        query: (p50: Int64, p95: Int64, p99: Int64, max: Int64), queries: Int,
        stateBytes: Int, writes: Int = 0
    ) {
        self.scenario = scenario
        self.sessions = sessions
        self.events = events
        self.persistsToDisk = persistsToDisk
        self.totalMillis = totalMillis
        self.eventsPerSecond = eventsPerSecond
        self.reduceP50Micros = reduce.p50
        self.reduceP95Micros = reduce.p95
        self.applyP50Micros = apply.p50
        self.applyP95Micros = apply.p95
        self.applyP99Micros = apply.p99
        self.applyMaxMicros = apply.max
        self.queryP50Micros = query.p50
        self.queryP95Micros = query.p95
        self.queryMaxMicros = query.max
        self.queries = queries
        self.stateBytes = stateBytes
        self.writes = writes
    }

    /// What fraction of an apply is persistence rather than the domain
    /// transition. A high share says the fix belongs in the write path, not in
    /// the reducer, which is exactly the mistake this number prevents.
    ///
    /// Clamped, because the two numbers come from two passes over the same
    /// events: once persistence is small enough, the difference between them
    /// is run-to-run variance and the raw subtraction goes negative. It once
    /// printed -160 %, which reads like a defect rather than what it is, a
    /// share too small to measure this way.
    public var persistenceShare: Double {
        guard applyP50Micros > 0 else { return 0 }
        let share = Double(applyP50Micros - reduceP50Micros) / Double(applyP50Micros)
        return min(1, max(0, share))
    }

    /// Microseconds of apply cost per session held in state. Flat means the
    /// path is O(1) in the session count; rising means it is not, which is the
    /// single most important thing a scalability report can say.
    public var applyMicrosPerSession: Double {
        sessions > 0 ? Double(applyP50Micros) / Double(sessions) : 0
    }
}

/// A complete run: every scenario plus the environment it was measured in.
public struct LoadReport: Sendable, Codable {
    public var measurements: [LoadMeasurement]
    /// Free-text label so two reports can be told apart in a diff.
    public var label: String

    public init(label: String, measurements: [LoadMeasurement]) {
        self.label = label
        self.measurements = measurements
    }

    /// Scaling verdict per stage. A path whose per-event cost grows with the
    /// session count fails, whatever its absolute numbers look like.
    public func scalingFactor(
        from small: String, to large: String, _ metric: (LoadMeasurement) -> Int64
    ) -> Double? {
        guard let a = measurements.first(where: { $0.scenario == small }),
            let b = measurements.first(where: { $0.scenario == large }),
            metric(a) > 0
        else { return nil }
        return Double(metric(b)) / Double(metric(a))
    }
}
