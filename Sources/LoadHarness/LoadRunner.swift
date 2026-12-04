import Foundation
import DomainCore
import Persistence
import SessionStoreKit
import UIModel

/// A clock the store can read from its actor without capturing a mutable var.
final class ClockBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date
    init(_ value: Date) { self.value = value }
    var now: Date {
        get { lock.lock(); defer { lock.unlock() }; return value }
        set { lock.lock(); value = newValue; lock.unlock() }
    }
}

/// Persistence that keeps the state in memory but still pays the encoding
/// cost, so a scenario can separate "serializing is expensive" from "writing
/// to disk is expensive". Both are real; only measuring them apart is useful.
final class MeasuringMemoryStore: StatePersisting, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: MonitorState?
    private(set) var lastEncodedBytes = 0

    func loadForWriter() -> MonitorState? {
        lock.lock(); defer { lock.unlock() }
        return stored
    }

    func save(_ state: MonitorState) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(state)
        lock.lock()
        stored = state
        lastEncodedBytes = data.count
        lock.unlock()
    }
}

/// Counts what actually reached persistence, wrapping whatever store is under
/// test.
///
/// Needed because the answer stopped being obvious: with write-behind, a sweep
/// that applies thousands of events in half a second produces a handful of
/// writes, not thousands. A report that says "disk: yes" without saying how
/// many writes happened invites exactly the wrong conclusion.
final class CountingPersistence: StatePersisting, @unchecked Sendable {
    private let inner: any StatePersisting
    private let lock = NSLock()
    private var count = 0

    init(_ inner: any StatePersisting) { self.inner = inner }

    func loadForWriter() -> MonitorState? { inner.loadForWriter() }

    func save(_ state: MonitorState) throws {
        try inner.save(state)
        lock.lock(); count += 1; lock.unlock()
    }

    func clearRetainedSessionData() throws { try inner.clearRetainedSessionData() }

    var writes: Int { lock.lock(); defer { lock.unlock() }; return count }
}

/// Drives one scenario end to end through the REAL store, reducer, aggregation
/// and projection. Nothing is reimplemented here: a benchmark that measures a
/// copy of the code measures nothing.
public struct LoadRunner: Sendable {

    /// Queries are sampled rather than run per event: the app runs its read
    /// path once per event AND once per UI tick, and sampling keeps the two
    /// costs separable in the report.
    public static let querySampleInterval = 10

    public init() {}

    public func run(_ scenario: LoadScenario) async throws -> LoadMeasurement {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let events = LoadEventFactory.events(for: scenario, startingAt: start)

        var directory: URL?
        let persistence: any StatePersisting
        let memory = MeasuringMemoryStore()
        if scenario.persistsToDisk {
            let base = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("aism-load-\(scenario.id)-\(UUID().uuidString)")
            try FileManager.default.createDirectory(
                at: base, withIntermediateDirectories: true)
            directory = base
            persistence = FileStateStore(fileURL: base.appendingPathComponent("state.json"))
        } else {
            persistence = memory
        }
        defer {
            if let directory { try? FileManager.default.removeItem(at: directory) }
        }

        // A fixed clock: retention and staleness must not depend on how long
        // the benchmark itself took to run. Boxed because the store reads it
        // from its own actor context.
        let clock = ClockBox(start)
        let counting = CountingPersistence(persistence)
        let store = SessionStore(persistence: counting, now: { clock.now })

        var apply = LatencySamples(reservingCapacity: events.count)
        var query = LatencySamples(reservingCapacity: events.count / Self.querySampleInterval + 1)
        var queries = 0
        let displayPipeline = SessionDisplayProjectionPipeline()

        let began = DispatchTime.now()
        for (index, event) in events.enumerated() {
            clock.now = event.observedAt
            let t0 = DispatchTime.now()
            await store.apply(event)
            apply.record(Self.micros(since: t0))

            if index % Self.querySampleInterval == 0 {
                let snapshot = await store.snapshot()
                let q0 = DispatchTime.now()
                _ = Self.fullReadPath(
                    snapshot, now: clock.now, pipeline: displayPipeline)
                query.record(Self.micros(since: q0))
                queries += 1
            }
        }
        // Without this the run ends inside the coalescing window and the last
        // state never reaches the store under test, which for the disk sweep
        // means most of the writes it is supposed to measure never happen.
        await store.flush()
        let totalMillis = Int(Self.micros(since: began) / 1000)

        // The same stream through the pure reducer only. This is what tells
        // an expensive domain transition apart from an expensive write, and
        // without it every optimisation is a guess about which of the two it is.
        var reduce = LatencySamples(reservingCapacity: events.count)
        var pure = MonitorState.empty
        for event in events {
            let t0 = DispatchTime.now()
            pure = Reducer.reduce(pure, event)
            pure = Reducer.purgingClosed(
                pure, before: event.observedAt.addingTimeInterval(-SessionStore.closedRetention))
            reduce.record(Self.micros(since: t0))
        }

        let finalState = await store.snapshot()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let stateBytes = (try? encoder.encode(finalState).count) ?? 0

        return LoadMeasurement(
            scenario: scenario.id,
            sessions: finalState.sessions.count,
            events: events.count,
            persistsToDisk: scenario.persistsToDisk,
            totalMillis: totalMillis,
            eventsPerSecond: totalMillis > 0
                ? Int(Double(events.count) / (Double(totalMillis) / 1000)) : events.count,
            reduce: reduce.percentiles(),
            apply: apply.percentiles(),
            query: query.percentiles(),
            queries: queries,
            stateBytes: stateBytes,
            writes: counting.writes)
    }

    /// Exactly what the app does on every published state: aggregate the
    /// session table, project every record, and derive the per-provider
    /// counters. Kept in one place so the harness and the app cannot drift.
    static func fullReadPath(
        _ state: MonitorState,
        now: Date,
        pipeline: SessionDisplayProjectionPipeline =
            SessionDisplayProjectionPipeline()
    ) -> Int {
        let projection = pipeline.project(state, mode: .shadow, now: now)
        var checksum = projection.sessions.reduce(0) {
            $0 &+ ($1.attention == .unseen ? 1 : 0)
        }
        checksum &+= projection.rows.count
        checksum &+= projection.statusItem.badges.count
        checksum &+= projection.providerSensorCounts.count
        return checksum
    }

    static func micros(since start: DispatchTime) -> Int64 {
        Int64((DispatchTime.now().uptimeNanoseconds &- start.uptimeNanoseconds) / 1000)
    }

    /// A/B for the aggregation cache on the shape the app actually has: a
    /// display timer that re-queries an UNCHANGED state once a second.
    ///
    /// Without a cache each of those ticks repeats the full sort, parent walk
    /// and merge to produce a byte-identical result. This measures both sides
    /// on the same state so the claim is a number, not an argument.
    public static func idleTickExperiment(
        sessions: Int, ticks: Int = 60
    ) -> (uncachedMicros: Int64, cachedMicros: Int64, hitRate: Double) {
        let state = EncodingExperiment.makeState(sessions: sessions)

        let uncachedStart = DispatchTime.now()
        var sink = 0
        for _ in 0..<ticks {
            sink &+= SessionAggregation.records(state.sessions).count
        }
        let uncached = micros(since: uncachedStart)

        let cache = SessionAggregationCache()
        let cachedStart = DispatchTime.now()
        for _ in 0..<ticks {
            sink &+= cache.records(for: state).count
        }
        let cached = micros(since: cachedStart)
        precondition(sink > 0)
        return (uncached, cached, cache.hitRate)
    }

    /// Runs a whole sweep. Sequential on purpose: two scenarios sharing a core
    /// would measure the scheduler, not the code.
    public func runSweep(
        _ scenarios: [LoadScenario], label: String,
        progress: (@Sendable (LoadScenario) -> Void)? = nil
    ) async throws -> LoadReport {
        var results: [LoadMeasurement] = []
        for scenario in scenarios {
            progress?(scenario)
            results.append(try await run(scenario))
        }
        return LoadReport(label: label, measurements: results)
    }
}
