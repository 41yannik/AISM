import XCTest
import DomainCore
import UIModel
@testable import LoadHarness

/// A benchmark that is wrong is worse than no benchmark: it produces numbers
/// that look like evidence. These tests pin the properties the reports rest on.
final class LoadHarnessTests: XCTestCase {

    // MARK: The generated load

    func testEventCountMatchesWhatTheScenarioPromises() {
        let scenario = LoadScenario(id: "t", sessions: 4, turnsPerSession: 3)

        let events = LoadEventFactory.events(
            for: scenario, startingAt: Date(timeIntervalSince1970: 0))

        XCTAssertEqual(events.count, scenario.eventCount)
        XCTAssertEqual(events.count, 4 * 3 * LoadEventFactory.eventsPerTurn)
    }

    /// Two runs must produce identical input, or two reports cannot be
    /// compared and every "improvement" is noise.
    func testGenerationIsDeterministic() {
        let scenario = LoadScenario(id: "t", sessions: 3, turnsPerSession: 2)
        let start = Date(timeIntervalSince1970: 1_700_000_000)

        let first = LoadEventFactory.events(for: scenario, startingAt: start)
        let second = LoadEventFactory.events(for: scenario, startingAt: start)

        XCTAssertEqual(first.map(\.eventID), second.map(\.eventID))
        XCTAssertEqual(first.map(\.observedAt), second.map(\.observedAt))
    }

    /// Every event ID must be unique, otherwise the reducer's idempotency
    /// guard silently drops load and the measured throughput is a fiction.
    func testEveryEventIDIsUnique() {
        let events = LoadEventFactory.events(
            for: LoadScenario(id: "t", sessions: 20, turnsPerSession: 5),
            startingAt: Date(timeIntervalSince1970: 0))

        XCTAssertEqual(Set(events.map(\.eventID)).count, events.count)
    }

    /// Subagent children are what make aggregation do real work. A load shape
    /// without them would flatter every read-path measurement.
    func testTheLoadContainsChildSessions() {
        let events = LoadEventFactory.events(
            for: LoadScenario(id: "t", sessions: 8, turnsPerSession: 1, childRatio: 0.25),
            startingAt: Date(timeIntervalSince1970: 0))

        let withParent = events.filter { $0.observation.parentSessionID != nil }
        XCTAssertFalse(withParent.isEmpty)
        for event in withParent {
            let parentKey = SessionKey(
                provider: event.observation.key.provider,
                providerSessionID: event.observation.parentSessionID!)
            XCTAssertTrue(
                events.contains { $0.observation.key == parentKey },
                "a parent that is not itself in the load would never group")
        }
    }

    /// The generator has no prompts, titles or user paths to leak; this keeps
    /// it that way, because a load fixture is a file that gets committed.
    func testGeneratedLoadCarriesNoUserContent() {
        let events = LoadEventFactory.events(
            for: LoadScenario(id: "t", sessions: 3, turnsPerSession: 2),
            startingAt: Date(timeIntervalSince1970: 0))

        for event in events {
            XCTAssertTrue(event.observation.cwd?.hasPrefix("/load/") ?? false)
            XCTAssertTrue(event.eventID.hasPrefix("load-"))
        }
    }

    /// The cap sweep stops exactly at the persistence bound, so every session
    /// in s2048 is still live and persisted and nothing is evicted mid-run.
    /// Pinned as data: a drifted number would silently measure a different
    /// state than the one the bound describes.
    func testCapSweepEndsAtThePersistenceBound() {
        XCTAssertEqual(LoadScenario.capSweep.map(\.id), ["s1000", "s2048"])
        XCTAssertEqual(LoadScenario.capSweep.map(\.sessions), [1_000, 2_048])
        XCTAssertTrue(LoadScenario.capSweep.allSatisfy { !$0.persistsToDisk })
        XCTAssertFalse(
            LoadScenario.sweep.contains { $0.sessions >= 1_000 },
            "the cap sweep is opt-in, not part of the default sweep")
    }

    // MARK: The measurement itself

    func testRunProducesOneMeasurementPerScenario() async throws {
        let report = try await LoadRunner().runSweep(
            [
                LoadScenario(id: "a", sessions: 2, turnsPerSession: 1),
                LoadScenario(id: "b", sessions: 3, turnsPerSession: 1),
            ],
            label: "test")

        XCTAssertEqual(report.measurements.map(\.scenario), ["a", "b"])
    }

    /// The run must actually build the state it claims to have measured.
    func testMeasurementReportsTheSessionsItBuilt() async throws {
        let measurement = try await LoadRunner().run(
            LoadScenario(id: "a", sessions: 6, turnsPerSession: 2))

        XCTAssertEqual(measurement.sessions, 6)
        XCTAssertEqual(measurement.events, 6 * 2 * LoadEventFactory.eventsPerTurn)
        XCTAssertGreaterThan(measurement.stateBytes, 0)
        XCTAssertGreaterThan(measurement.queries, 0)
        XCTAssertGreaterThan(
            measurement.writes, 0,
            "a run that never persisted anything measured nothing")
    }

    /// The stage split is the harness's main claim. Without a reduce number
    /// there is no way to tell an expensive transition from an expensive write.
    func testReduceIsMeasuredSeparatelyFromApply() async throws {
        let measurement = try await LoadRunner().run(
            LoadScenario(id: "a", sessions: 5, turnsPerSession: 2))

        XCTAssertGreaterThan(measurement.reduceP50Micros, 0)
        XCTAssertGreaterThanOrEqual(measurement.applyP50Micros, 0)
    }

    func testHarnessUsesTheProductionDisplayProjection() {
        let state = EncodingExperiment.makeState(sessions: 7, turns: 2)
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let projection = SessionDisplayProjectionPipeline().project(
            state, mode: .shadow, now: now)
        var expected = projection.sessions.reduce(0) {
            $0 &+ ($1.attention == .unseen ? 1 : 0)
        }
        expected &+= projection.rows.count
        expected &+= projection.statusItem.badges.count
        expected &+= projection.providerSensorCounts.count

        XCTAssertEqual(LoadRunner.fullReadPath(state, now: now), expected)
    }

    func testDiskScenariosLeaveNothingBehind() async throws {
        let before = try tempEntryCount()

        _ = try await LoadRunner().run(
            LoadScenario(id: "d", sessions: 2, turnsPerSession: 1, persistsToDisk: true))

        XCTAssertEqual(
            try tempEntryCount(), before,
            "the harness must clean up the state directory it created")
    }

    private func tempEntryCount() throws -> Int {
        try FileManager.default
            .contentsOfDirectory(atPath: NSTemporaryDirectory())
            .filter { $0.hasPrefix("aism-load-") }
            .count
    }

    // MARK: Percentiles

    func testPercentilesFollowTheSamples() {
        var samples = LatencySamples()
        for value in 1...100 { samples.record(Int64(value)) }

        let p = samples.percentiles()

        XCTAssertEqual(p.p50, 50)
        XCTAssertEqual(p.p95, 95)
        XCTAssertEqual(p.max, 100)
    }

    func testEmptySamplesReportZeroRatherThanCrash() {
        XCTAssertEqual(LatencySamples().percentiles().p50, 0)
    }

    // MARK: Reporting

    func testReportRowsCoverEveryMeasurement() async throws {
        let report = try await LoadRunner().runSweep(
            [LoadScenario(id: "a", sessions: 2, turnsPerSession: 1)], label: "test")

        let markdown = LoadReportWriter.markdown(report)
        let csv = LoadReportWriter.csv(report)

        XCTAssertTrue(markdown.contains("| a |"))
        XCTAssertTrue(csv.contains("\na,2,"))
        XCTAssertEqual(csv.split(separator: "\n").count, 2, "header plus one row")
    }

    /// Disk and memory rows measure different things, so a scaling verdict
    /// must never compare one against the other.
    func testScalingPairsNeverMixPersistenceModes() {
        let report = LoadReport(
            label: "t",
            measurements: [
                measurement(id: "m1", sessions: 1, disk: false),
                measurement(id: "m2", sessions: 10, disk: false),
                measurement(id: "d1", sessions: 1, disk: true),
                measurement(id: "d2", sessions: 10, disk: true),
            ])

        XCTAssertEqual(LoadReportWriter.pairs(in: report).map(\.0), ["m1", "d1"])
        XCTAssertEqual(LoadReportWriter.pairs(in: report).map(\.1), ["m2", "d2"])
    }

    func testScalingFactorIsNilWhenAScenarioIsMissing() {
        let report = LoadReport(
            label: "t",
            measurements: [
                measurement(id: "m1", sessions: 1, disk: false)
            ])

        XCTAssertNil(report.scalingFactor(from: "m1", to: "nope") { $0.applyP50Micros })
    }

    private func measurement(id: String, sessions: Int, disk: Bool) -> LoadMeasurement {
        LoadMeasurement(
            scenario: id, sessions: sessions, events: 10, persistsToDisk: disk,
            totalMillis: 1, eventsPerSecond: 10,
            reduce: (1, 2, 3, 4), apply: (10, 20, 30, 40), query: (5, 6, 7, 8),
            queries: 1, stateBytes: 100, writes: 1)
    }

    /// Both numbers come from separate passes over the same events, so once
    /// persistence is small the difference is noise. A negative share reads as
    /// a defect; zero reads as what it is.
    func testPersistenceShareNeverGoesNegative() {
        let noisier = LoadMeasurement(
            scenario: "n", sessions: 1, events: 10, persistsToDisk: false,
            totalMillis: 1, eventsPerSecond: 10,
            reduce: (13, 0, 0, 0), apply: (5, 0, 0, 0), query: (0, 0, 0, 0),
            queries: 1, stateBytes: 1)

        XCTAssertEqual(noisier.persistenceShare, 0)
    }

    func testPersistenceShareIsTheMeasuredFractionWhenItDominates() {
        let dominated = LoadMeasurement(
            scenario: "d", sessions: 1, events: 10, persistsToDisk: false,
            totalMillis: 1, eventsPerSecond: 10,
            reduce: (5, 0, 0, 0), apply: (500, 0, 0, 0), query: (0, 0, 0, 0),
            queries: 1, stateBytes: 1)

        XCTAssertEqual(dominated.persistenceShare, 0.99, accuracy: 0.001)
    }

    // MARK: Encoder A/B

    func testEncoderVariantsAllEncodeTheSameState() {
        let state = EncodingExperiment.makeState(sessions: 3, turns: 1)

        let variants = EncodingExperiment.run(on: state, repetitions: 2)

        XCTAssertEqual(variants.count, 4)
        for variant in variants {
            XCTAssertGreaterThan(variant.bytes, 0, variant.name)
            XCTAssertGreaterThan(variant.bestMicros, 0, variant.name)
        }
    }

    func testEncoderExperimentBuildsARealisticState() {
        let state = EncodingExperiment.makeState(sessions: 7, turns: 1)

        XCTAssertEqual(state.sessions.count, 7)
    }
}
