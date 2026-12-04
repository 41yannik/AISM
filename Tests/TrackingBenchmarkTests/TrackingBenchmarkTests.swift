import Foundation
import XCTest
@testable import TrackingBenchmark

final class TrackingBenchmarkTests: XCTestCase {
    private var suiteURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Experiments/SessionTracking/suite.json")
    }

    func testReferenceSuiteLoadsAndCoversAllExperimentClasses() throws {
        let suite = try SuiteIO.load(from: suiteURL)

        XCTAssertEqual(suite.variants.count, 17)
        XCTAssertEqual(suite.scenarios.count, 13)
        // Below the convergence point of 0.1 s the measured latency and
        // false-confident rate stop changing; above it both are dominated by
        // sampling quantization rather than by the system under test.
        XCTAssertLessThanOrEqual(suite.sampleInterval, 0.1)
        XCTAssertTrue(suite.variants.contains { $0.engine == .productionAISM })
        XCTAssertTrue(suite.variants.contains { $0.role == .researchOnly })
        XCTAssertTrue(suite.variants.contains { $0.role == .negativeControl })
        XCTAssertEqual(
            Set(suite.scenarios.map(\.provider)),
            Set(["claude-code", "codex", "gemini-cli", "kimi-code", "grok"]))
    }

    /// Every sensor set that is offered as a production candidate must also be
    /// measurable on the shipped reducer. Otherwise a winner can be declared on
    /// a code path the product does not run.
    func testEveryEventFirstSensorSetHasAProductionTwin() throws {
        let suite = try SuiteIO.load(from: suiteURL)
        let production = suite.variants
            .filter { $0.engine == .productionAISM }
            .map { Set($0.sources) }

        for variant in suite.variants
        where variant.engine == .weightedFusion && variant.role == .productionCandidate
            && variant.id.hasPrefix("event-first")
        {
            XCTAssertTrue(
                production.contains(Set(variant.sources)),
                "\(variant.id) has no productionAISM twin")
        }
    }

    /// The engine effect must be separable from the sensor effect: one variant
    /// runs the current sensor set through the other engine.
    func testSuiteContainsAnEngineOnlyControl() throws {
        let suite = try SuiteIO.load(from: suiteURL)
        let control = try XCTUnwrap(
            suite.variants.first { $0.id == "engine-control-weighted-current" })
        let current = try XCTUnwrap(suite.variants.first { $0.id == "current-aism" })

        XCTAssertEqual(Set(control.sources), Set(current.sources))
        XCTAssertNotEqual(control.engine, current.engine)
    }

    func testCurrentControlUsesRealReducerAndRejectsLateDuplicateRewind() throws {
        let suite = try SuiteIO.load(from: suiteURL)
        let scenario = try XCTUnwrap(suite.scenarios.first { $0.id == "out-of-order" })
        let variant = try XCTUnwrap(suite.variants.first { $0.id == "current-aism" })

        let replay = ReplayEngine.run(
            scenario: scenario, variant: variant, sampleInterval: suite.sampleInterval)

        XCTAssertEqual(replay.duplicateObservations, 1)
        XCTAssertGreaterThanOrEqual(replay.staleObservations, 1)
        XCTAssertEqual(replay.samples.first { $0.at == 60 }?.predicted, .error)
        XCTAssertEqual(replay.samples.first { $0.at == 66 }?.predicted, .closed)
    }

    func testWeightedFusionRejectsOlderDeliveryFromSameSource() {
        let scenario = TrackingScenario(
            id: "late",
            title: "Late delivery",
            provider: "codex",
            duration: 25,
            truth: [
                TruthTransition(at: 0, state: .working),
                TruthTransition(at: 20, state: .finished),
            ],
            observations: [
                SensorObservation(
                    id: "finish", source: .runtimeAPI,
                    observedAt: 20, deliveredAt: 20, state: .finished,
                    certainty: .exact, payloadBytes: 100),
                SensorObservation(
                    id: "late-working", source: .runtimeAPI,
                    observedAt: 10, deliveredAt: 21, state: .working,
                    certainty: .exact, payloadBytes: 100),
            ])
        let variant = TrackingVariant(
            id: "runtime", displayName: "Runtime", engine: .weightedFusion,
            sources: [.runtimeAPI], description: "")

        let replay = ReplayEngine.run(scenario: scenario, variant: variant, sampleInterval: 1)

        XCTAssertEqual(replay.staleObservations, 1)
        XCTAssertEqual(replay.samples.first { $0.at == 22 }?.predicted, .finished)
    }

    func testProductionControlDoesNotInventUnverifiedGeminiFileCoverage() {
        let scenario = TrackingScenario(
            id: "gemini-files",
            title: "Gemini files",
            provider: "gemini-cli",
            duration: 5,
            truth: [TruthTransition(at: 0, state: .working)],
            observations: [
                SensorObservation(
                    id: "file", source: .localArtifact,
                    observedAt: 0, deliveredAt: 0, state: .working,
                    certainty: .heuristic, payloadBytes: 100)
            ])
        let variant = TrackingVariant(
            id: "current", displayName: "Current", engine: .productionAISM,
            sources: [.localArtifact], description: "")

        let replay = ReplayEngine.run(scenario: scenario, variant: variant, sampleInterval: 1)

        XCTAssertEqual(replay.selectedObservations, 0)
        XCTAssertTrue(replay.samples.allSatisfy { $0.predicted == .unknown })
    }

    /// Production wires OTLP and the runtime bridge INTO the reducer, so the
    /// benchmark must be able to replay them there too.
    func testProductionReplaySupportsRuntimeAndOTelSources() {
        for source in [SensorKind.runtimeAPI, .openTelemetry] {
            let scenario = TrackingScenario(
                id: "codex-\(source.rawValue)",
                title: "Codex \(source.rawValue)",
                provider: "codex",
                duration: 12,
                truth: [
                    TruthTransition(at: 0, state: .working),
                    TruthTransition(at: 6, state: .needsPermission),
                ],
                observations: [
                    SensorObservation(
                        id: "start", source: source,
                        observedAt: 0, deliveredAt: 0, state: .working,
                        certainty: .exact, payloadBytes: 100),
                    SensorObservation(
                        id: "permission", source: source,
                        observedAt: 6, deliveredAt: 6, state: .needsPermission,
                        certainty: .exact, payloadBytes: 100),
                ])
            let variant = TrackingVariant(
                id: "prod", displayName: "Prod", engine: .productionAISM,
                sources: [source], description: "")

            let replay = ReplayEngine.run(
                scenario: scenario, variant: variant, sampleInterval: 1)

            XCTAssertEqual(replay.selectedObservations, 2, "\(source.rawValue)")
            XCTAssertEqual(replay.samples.first { $0.at == 3 }?.predicted, .working)
            XCTAssertEqual(replay.samples.first { $0.at == 8 }?.predicted, .needsPermission)
            XCTAssertEqual(replay.samples.first { $0.at == 8 }?.certainty, .exact)
        }
    }

    /// The reducer's late guard has to apply to runtime events as well; this is
    /// exactly the semantics the weightedFusion arm never exercised.
    func testProductionReplayAppliesReducerLateGuardToRuntimeEvents() {
        let scenario = TrackingScenario(
            id: "runtime-late",
            title: "Runtime late delivery",
            provider: "codex",
            duration: 25,
            truth: [
                TruthTransition(at: 0, state: .working),
                TruthTransition(at: 15, state: .finished),
            ],
            observations: [
                SensorObservation(
                    id: "working", source: .runtimeAPI,
                    observedAt: 0, deliveredAt: 0, state: .working,
                    certainty: .exact, payloadBytes: 100),
                SensorObservation(
                    id: "finish", source: .runtimeAPI,
                    observedAt: 15, deliveredAt: 15, state: .finished,
                    certainty: .exact, payloadBytes: 100),
                SensorObservation(
                    id: "late-working", source: .runtimeAPI,
                    observedAt: 5, deliveredAt: 18, state: .working,
                    certainty: .exact, payloadBytes: 100),
            ])
        let variant = TrackingVariant(
            id: "prod", displayName: "Prod", engine: .productionAISM,
            sources: [.runtimeAPI], description: "")

        let replay = ReplayEngine.run(scenario: scenario, variant: variant, sampleInterval: 1)

        XCTAssertEqual(
            replay.samples.first { $0.at == 20 }?.predicted, .finished,
            "a late runtime event must not rewind the turn")
    }

    /// A local artifact may report a pending approval only for the provider
    /// whose shipping adapter can actually derive one. Grok can, because its
    /// hook contract has no PermissionRequest event and the wait is only ever
    /// written to `events.jsonl`.
    func testLocalArtifactPermissionIsCreditedForGrokAndWithheldFromClaude() {
        func replay(provider: String) -> ReplayOutput {
            let scenario = TrackingScenario(
                id: "\(provider)-file-permission",
                title: "Pending approval seen only in a file",
                provider: provider,
                duration: 30,
                truth: [
                    TruthTransition(at: 0, state: .working),
                    TruthTransition(at: 10, state: .needsPermission),
                ],
                observations: [
                    SensorObservation(
                        id: "work", source: .hook,
                        observedAt: 0, deliveredAt: 0, state: .working,
                        certainty: .exact, payloadBytes: 100),
                    SensorObservation(
                        id: "wait", source: .localArtifact,
                        observedAt: 10, deliveredAt: 13, state: .needsPermission,
                        certainty: .heuristic, payloadBytes: 100),
                ])
            let variant = TrackingVariant(
                id: "prod", displayName: "Prod", engine: .productionAISM,
                sources: [.hook, .localArtifact], description: "")
            return ReplayEngine.run(scenario: scenario, variant: variant, sampleInterval: 1)
        }

        XCTAssertEqual(
            replay(provider: "grok").samples.first { $0.at == 20 }?.predicted,
            .needsPermission)
        // Claude announces a prompt through its hook with exact confidence, so
        // crediting its file with the same answer would measure a capability
        // the shipped adapter does not have.
        XCTAssertNotEqual(
            replay(provider: "claude-code").samples.first { $0.at == 20 }?.predicted,
            .needsPermission)
    }

    /// A provider without a controlled runtime bridge must not be credited with
    /// runtime coverage, exactly as with the local-artifact restrictions.
    func testProductionReplayDoesNotInventRuntimeCoverageForClaude() {
        let scenario = TrackingScenario(
            id: "claude-runtime",
            title: "Claude runtime",
            provider: "claude-code",
            duration: 5,
            truth: [TruthTransition(at: 0, state: .working)],
            observations: [
                SensorObservation(
                    id: "runtime", source: .runtimeAPI,
                    observedAt: 0, deliveredAt: 0, state: .working,
                    certainty: .exact, payloadBytes: 100)
            ])
        let variant = TrackingVariant(
            id: "prod", displayName: "Prod", engine: .productionAISM,
            sources: [.runtimeAPI], description: "")

        let replay = ReplayEngine.run(scenario: scenario, variant: variant, sampleInterval: 1)

        XCTAssertEqual(replay.selectedObservations, 0)
    }

    func testMetricsPenalizeUnknownAndMeasureTransitionLatency() {
        let samples = [
            PredictionSample(at: 0, truth: .idle, predicted: .unknown, certainty: nil),
            PredictionSample(at: 1, truth: .idle, predicted: .idle, certainty: .exact),
            PredictionSample(at: 2, truth: .working, predicted: .idle, certainty: .exact),
            PredictionSample(at: 3, truth: .working, predicted: .working, certainty: .exact),
        ]
        let metrics = MetricCalculator.calculate(
            samples: samples,
            transitions: [
                TruthTransition(at: 0, state: .idle),
                TruthTransition(at: 2, state: .working),
            ])

        XCTAssertEqual(metrics.sampleAccuracy, 0.5, accuracy: 0.000_001)
        XCTAssertEqual(metrics.knownCoverage, 0.75, accuracy: 0.000_001)
        XCTAssertEqual(metrics.transitionRecall, 1, accuracy: 0.000_001)
        XCTAssertEqual(metrics.latencyP95, 1)
        XCTAssertEqual(metrics.falseConfidentRate, 1.0 / 3.0, accuracy: 0.000_001)
    }

    func testReferenceDecisionSelectsEventFirstAndKeepsACPResearchOnly() throws {
        let suite = try SuiteIO.load(from: suiteURL)
        let report = try ExperimentRunner.run(
            suite: suite, iterations: 2,
            generatedAt: Date(timeIntervalSince1970: 0))
        let current = try XCTUnwrap(report.ranking.first { $0.variantID == "current-aism" })
        let eventFirst = try XCTUnwrap(report.ranking.first { $0.variantID == "event-first" })
        let fullHybrid = try XCTUnwrap(report.ranking.first { $0.variantID == "full-hybrid" })
        let acp = try XCTUnwrap(report.ranking.first { $0.variantID == "acp-bridge" })
        let usage = try XCTUnwrap(report.ranking.first { $0.variantID == "usage-only" })

        // The winner must be measurable on the shipped code path, not only in
        // the lab engine. Anything else is a claim about code nobody runs.
        let winner = try XCTUnwrap(
            report.ranking.first { $0.variantID == report.winnerVariantID })
        XCTAssertEqual(winner.engine, .productionAISM)
        XCTAssertEqual(report.winnerVariantID, "prod-event-first-no-artifacts")
        XCTAssertEqual(report.highestQualityVariantID, "acp-bridge")
        XCTAssertEqual(acp.role, .researchOnly)

        // Both engines must agree on the SAME sensor set, otherwise the lab
        // ablations say nothing about the product. Direct FusionEngine replay
        // and the full reducer path can diverge slightly (ingest/TTL edges);
        // they must stay in the same quality band, not bitwise identical.
        let labTwin = try XCTUnwrap(
            report.ranking.first { $0.variantID == "event-first-no-artifacts" })
        XCTAssertEqual(
            winner.aggregate.sampleAccuracy, labTwin.aggregate.sampleAccuracy,
            accuracy: 0.02)
        XCTAssertEqual(winner.aggregate.macroF1, labTwin.aggregate.macroF1, accuracy: 0.02)
        XCTAssertEqual(
            winner.aggregate.falseConfidentRate,
            labTwin.aggregate.falseConfidentRate, accuracy: 0.01)

        // And the engine-only control isolates how much the engine itself is
        // worth: nearly nothing. The sensor set is what moves the numbers.
        let engineControl = try XCTUnwrap(
            report.ranking.first { $0.variantID == "engine-control-weighted-current" })
        XCTAssertEqual(
            engineControl.aggregate.sampleAccuracy,
            current.aggregate.sampleAccuracy, accuracy: 0.02)
        XCTAssertGreaterThan(eventFirst.aggregate.sampleAccuracy, current.aggregate.sampleAccuracy)
        XCTAssertGreaterThan(eventFirst.aggregate.transitionRecall, current.aggregate.transitionRecall)
        XCTAssertLessThan(eventFirst.resourceUnits, fullHybrid.resourceUnits)
        XCTAssertFalse(usage.qualityGatePassed)
        XCTAssertEqual(usage.aggregate.knownCoverage, 0)
        XCTAssertFalse(report.releaseGate.productionReady)
        XCTAssertTrue(
            report.releaseGate.failures.contains(
                "real-reference-runs-0-of-100"))
    }

    func testReportWriterProducesMachineAndHumanReadableArtifacts() throws {
        let suite = try SuiteIO.load(from: suiteURL)
        let report = try ExperimentRunner.run(
            suite: suite, iterations: 1,
            generatedAt: Date(timeIntervalSince1970: 0))
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-tracking-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }

        try SuiteIO.write(report: report, to: directory)

        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: directory.appendingPathComponent("results.json").path))
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: directory.appendingPathComponent("report.md").path))
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: directory.appendingPathComponent("ranking.csv").path))
        let markdown = try String(
            contentsOf: directory.appendingPathComponent("report.md"), encoding: .utf8)
        XCTAssertTrue(markdown.contains("event-first"))
        XCTAssertTrue(markdown.contains("Contract-/Chaos-Benchmark"))
    }

    /// Two rows measured on different engines are not comparable, so the report
    /// has to say which engine produced each row.
    func testReportDisclosesEnginePerVariant() throws {
        let suite = try SuiteIO.load(from: suiteURL)
        let report = try ExperimentRunner.run(
            suite: suite, iterations: 1,
            generatedAt: Date(timeIntervalSince1970: 0))

        XCTAssertEqual(report.schemaVersion, 2)
        for variant in suite.variants {
            let result = try XCTUnwrap(report.ranking.first { $0.variantID == variant.id })
            XCTAssertEqual(result.engine, variant.engine)
        }
        let markdown = SuiteIO.markdown(report)
        XCTAssertTrue(markdown.contains("| Engine |"))
        XCTAssertTrue(markdown.contains("`productionAISM`"))
        XCTAssertTrue(markdown.contains("`weightedFusion`"))

        let csv = SuiteIO.csv(report)
        let header = try XCTUnwrap(csv.split(separator: "\n").first)
        XCTAssertTrue(header.contains("engine"))
        for line in csv.split(separator: "\n").dropFirst() {
            let engine = line.split(separator: ",")[2]
            XCTAssertTrue(["productionAISM", "weightedFusion"].contains(String(engine)))
        }
    }

    func testValidationRejectsDeliveryBeforeObservation() {
        let suite = ExperimentSuite(
            name: "invalid",
            variants: [
                TrackingVariant(
                    id: "v", displayName: "V", engine: .weightedFusion,
                    sources: [.hook], description: "")
            ],
            scenarios: [
                TrackingScenario(
                    id: "s", title: "S", provider: "codex", duration: 10,
                    truth: [TruthTransition(at: 0, state: .idle)],
                    observations: [
                        SensorObservation(
                            id: "o", source: .hook,
                            observedAt: 5, deliveredAt: 4, state: .idle,
                            certainty: .exact, payloadBytes: 1)
                    ])
            ])

        XCTAssertThrowsError(try suite.validated()) { error in
            XCTAssertEqual(
                error as? SuiteValidationError,
                .invalidObservation(scenario: "s", observation: "o"))
        }
    }

    // MARK: End-event recovery

    /// A delayed or lost `SessionEnd` must fall back to the process-watching
    /// policy. Timeline: death at 100, first miss at the next 30 s tick, stale
    /// once the 60 s grace has passed, end 300 s after that.
    func testProcessDeathRecoversFromDelayedOrLostSessionEnd() throws {
        let scenario = TrackingScenario(
            id: "process-death", title: "process death", provider: "codex", duration: 700,
            truth: [
                TruthTransition(at: 0, state: .working),
                TruthTransition(at: 100, state: .closed),
            ],
            observations: [
                SensorObservation(
                    id: "a", source: .runtimeAPI, observedAt: 0, deliveredAt: 0.1,
                    state: .working, certainty: .exact, payloadBytes: 1),
                SensorObservation(
                    id: "b", source: .runtimeAPI, observedAt: 100, deliveredAt: 100,
                    state: nil, kind: .processExit, certainty: .exact, payloadBytes: 0),
            ])
        let variant = TrackingVariant(
            id: "v", displayName: "V", engine: .productionAISM,
            sources: [.runtimeAPI], description: "")

        let output = ReplayEngine.run(
            scenario: scenario, variant: variant, sampleInterval: 1)

        let closed = output.samples.filter { $0.predicted == .closed }
        XCTAssertFalse(closed.isEmpty, "process death must eventually end the session")
        let firstClosed = try XCTUnwrap(closed.first?.at)
        XCTAssertGreaterThan(firstClosed, 100 + 60 + 300)
        XCTAssertLessThan(firstClosed, 700)
        // Once the grace window has passed, the row must stop claiming an exact
        // "working". Before that no observer could know, so those samples are
        // delivery lag rather than a defect. 100 s death + 60 s grace + two
        // 30 s driver ticks is the first moment the policy can have acted.
        XCTAssertTrue(
            output.samples
                .filter { $0.at >= 220 && $0.at < firstClosed }
                .allSatisfy { $0.certainty != .exact },
            "an unconfirmed session kept claiming exact confidence")
        // And it must never fall back to working once it has closed.
        XCTAssertTrue(
            output.samples
                .filter { $0.at >= firstClosed }
                .allSatisfy { $0.predicted == .closed })
    }

    /// A local artifact no longer listing a session is absence, not an end
    /// event. Only the process policy may close it, in both engines.
    func testLocalArtifactAloneNeverClosesASession() {
        let scenario = TrackingScenario(
            id: "artifact-close", title: "artifact close", provider: "codex", duration: 200,
            truth: [
                TruthTransition(at: 0, state: .working),
                TruthTransition(at: 100, state: .closed),
            ],
            observations: [
                SensorObservation(
                    id: "a", source: .localArtifact, observedAt: 0, deliveredAt: 1,
                    state: .working, certainty: .heuristic, payloadBytes: 1),
                SensorObservation(
                    id: "b", source: .localArtifact, observedAt: 100, deliveredAt: 101,
                    state: .closed, certainty: .heuristic, payloadBytes: 1),
            ])

        for engine in [EvaluationEngine.productionAISM, .weightedFusion] {
            let output = ReplayEngine.run(
                scenario: scenario,
                variant: TrackingVariant(
                    id: "v", displayName: "V", engine: engine,
                    sources: [.localArtifact], description: ""),
                sampleInterval: 1)

            XCTAssertFalse(
                output.samples.contains { $0.predicted == .closed },
                "\(engine.rawValue) let a local artifact close a session on its own")
        }
    }

    // MARK: Delivery-lag-corrected false-confident

    private func sample(
        _ at: TimeInterval, truth: TrackingState, predicted: TrackingState,
        certainty: ObservationCertainty? = .exact
    ) -> PredictionSample {
        PredictionSample(at: at, truth: truth, predicted: predicted, certainty: certainty)
    }

    /// Being wrong before any evidence about the new truth could arrive is
    /// physics, not a defect, and must not count against the gated rate.
    func testDeliveryLagWindowIsNotCountedAsFalseConfident() {
        let transitions = [
            TruthTransition(at: 0, state: .working),
            TruthTransition(at: 10, state: .finished),
        ]
        let samples = [
            sample(9, truth: .working, predicted: .working),
            sample(10, truth: .finished, predicted: .working),
            sample(11, truth: .finished, predicted: .finished),
        ]

        let metrics = MetricCalculator.calculate(
            samples: samples, transitions: transitions, informedAt: [0, 10.5])

        XCTAssertGreaterThan(metrics.falseConfidentRate, 0)
        XCTAssertEqual(metrics.persistentFalseConfidentRate, 0)
    }

    /// Once the evidence has been delivered, staying confidently wrong is a
    /// defect and must count.
    func testConfidentlyWrongAfterDeliveryCounts() {
        let transitions = [
            TruthTransition(at: 0, state: .working),
            TruthTransition(at: 10, state: .finished),
        ]
        let samples = [
            sample(11, truth: .finished, predicted: .working)
        ]

        let metrics = MetricCalculator.calculate(
            samples: samples, transitions: transitions, informedAt: [0, 10.5])

        XCTAssertEqual(metrics.persistentFalseConfidentRate, 1)
    }

    /// A sensor that reports minutes late must not excuse minutes of
    /// confidently wrong display: the grace is capped.
    func testVeryLateEvidenceDoesNotExcuseTheWholeGap() {
        let transitions = [
            TruthTransition(at: 0, state: .working),
            TruthTransition(at: 10, state: .finished),
        ]
        let samples = [
            sample(20, truth: .finished, predicted: .working),
            sample(200, truth: .finished, predicted: .working),
        ]

        let metrics = MetricCalculator.calculate(
            samples: samples, transitions: transitions, informedAt: [0, 300])

        XCTAssertEqual(metrics.persistentFalseConfidentRate, 0.5)
    }

    /// No evidence at all for the current truth: every confidently wrong
    /// sample counts, because nothing justified the claim of exactness.
    func testTruthSegmentWithoutAnyEvidenceCountsInFull() {
        let transitions = [
            TruthTransition(at: 0, state: .working),
            TruthTransition(at: 10, state: .finished),
        ]
        let samples = [sample(11, truth: .finished, predicted: .working)]

        let metrics = MetricCalculator.calculate(
            samples: samples, transitions: transitions, informedAt: [0, nil])

        XCTAssertEqual(metrics.persistentFalseConfidentRate, 1)
    }

    func testPerStateCountsAndConfusionAreRecorded() {
        let samples = [
            sample(0, truth: .working, predicted: .working),
            sample(1, truth: .finished, predicted: .working),
            sample(2, truth: .finished, predicted: .finished),
        ]

        let metrics = MetricCalculator.calculate(
            samples: samples, transitions: [TruthTransition(at: 0, state: .working)])

        XCTAssertEqual(metrics.perState["finished"]?.support, 2)
        XCTAssertEqual(metrics.perState["finished"]?.truePositive, 1)
        XCTAssertEqual(metrics.perState["finished"]?.recall, 0.5)
        XCTAssertEqual(metrics.perState["working"]?.predicted, 2)
        XCTAssertEqual(metrics.perState["working"]?.precision, 0.5)
        XCTAssertEqual(metrics.confusion["finished"]?["working"], 1)
    }

    /// `informedAt` must follow the sensors a variant actually uses: a state
    /// that only an unused sensor reports counts as never informed.
    func testInformedAtRespectsTheVariantSensorSet() {
        let scenario = TrackingScenario(
            id: "s", title: "S", provider: "codex", duration: 20,
            truth: [
                TruthTransition(at: 0, state: .working),
                TruthTransition(at: 10, state: .finished),
            ],
            observations: [
                SensorObservation(
                    id: "a", source: .localArtifact, observedAt: 10, deliveredAt: 12,
                    state: .finished, certainty: .heuristic, payloadBytes: 1)
            ])
        let hookOnly = TrackingVariant(
            id: "v", displayName: "V", engine: .weightedFusion,
            sources: [.hook], description: "")
        let withArtifacts = TrackingVariant(
            id: "w", displayName: "W", engine: .weightedFusion,
            sources: [.hook, .localArtifact], description: "")

        XCTAssertEqual(
            ExperimentRunner.informedAt(scenario: scenario, variant: hookOnly),
            [nil, nil])
        XCTAssertEqual(
            ExperimentRunner.informedAt(scenario: scenario, variant: withArtifacts),
            [nil, 12])
    }
}
