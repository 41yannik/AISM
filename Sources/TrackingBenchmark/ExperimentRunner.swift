import Foundation

public struct ScenarioResult: Codable, Equatable, Sendable {
    public var scenarioID: String
    public var scenarioTitle: String
    /// Carried so a failing gate can be attributed to a provider instead of
    /// being reported as one undifferentiated suite-wide number.
    public var provider: String
    public var metrics: ScenarioMetrics
    public var selectedObservations: Int
    public var selectedPayloadBytes: Int
    public var selectedBySource: [SensorKind: Int]
    public var duplicateObservations: Int
    public var staleObservations: Int

    public init(
        scenarioID: String,
        scenarioTitle: String,
        provider: String = "",
        metrics: ScenarioMetrics,
        selectedObservations: Int,
        selectedPayloadBytes: Int,
        selectedBySource: [SensorKind: Int],
        duplicateObservations: Int,
        staleObservations: Int
    ) {
        self.scenarioID = scenarioID
        self.scenarioTitle = scenarioTitle
        self.provider = provider
        self.metrics = metrics
        self.selectedObservations = selectedObservations
        self.selectedPayloadBytes = selectedPayloadBytes
        self.selectedBySource = selectedBySource
        self.duplicateObservations = duplicateObservations
        self.staleObservations = staleObservations
    }
}

public struct VariantResult: Codable, Equatable, Sendable {
    public var variantID: String
    public var displayName: String
    /// Which code path produced these numbers. Rows from different engines are
    /// NOT directly comparable: only `productionAISM` exercises the shipped
    /// reducer, so the engine has to travel with every result.
    public var engine: EvaluationEngine
    public var sources: [SensorKind]
    public var role: VariantRole
    public var description: String
    public var aggregate: ScenarioMetrics
    public var qualityScore: Double
    public var efficiencyScore: Double
    public var overallScore: Double
    public var qualityGatePassed: Bool
    public var resourceUnits: Double
    public var setupCost: Double
    public var maintenanceRisk: Double
    public var privacyRisk: Double
    public var processingNanosecondsPerObservation: Double
    public var scenarios: [ScenarioResult]

    public init(
        variantID: String,
        displayName: String,
        engine: EvaluationEngine,
        sources: [SensorKind],
        role: VariantRole,
        description: String,
        aggregate: ScenarioMetrics,
        qualityScore: Double,
        efficiencyScore: Double,
        overallScore: Double,
        qualityGatePassed: Bool,
        resourceUnits: Double,
        setupCost: Double,
        maintenanceRisk: Double,
        privacyRisk: Double,
        processingNanosecondsPerObservation: Double,
        scenarios: [ScenarioResult]
    ) {
        self.variantID = variantID
        self.displayName = displayName
        self.engine = engine
        self.sources = sources
        self.role = role
        self.description = description
        self.aggregate = aggregate
        self.qualityScore = qualityScore
        self.efficiencyScore = efficiencyScore
        self.overallScore = overallScore
        self.qualityGatePassed = qualityGatePassed
        self.resourceUnits = resourceUnits
        self.setupCost = setupCost
        self.maintenanceRisk = maintenanceRisk
        self.privacyRisk = privacyRisk
        self.processingNanosecondsPerObservation = processingNanosecondsPerObservation
        self.scenarios = scenarios
    }
}

public struct ExperimentReport: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var suiteName: String
    public var generatedAt: Date
    public var iterations: Int
    public var qualityGate: Double
    public var winnerVariantID: String?
    public var highestQualityVariantID: String?
    public var paretoFrontier: [String]
    public var ranking: [VariantResult]
    public var releaseGate: ReleaseGateAssessment

    public init(
        // v2 adds `VariantResult.engine`, without which two rows of the
        // ranking cannot be told apart as production vs. lab code path.
        schemaVersion: Int = 2,
        suiteName: String,
        generatedAt: Date,
        iterations: Int,
        qualityGate: Double,
        winnerVariantID: String?,
        highestQualityVariantID: String?,
        paretoFrontier: [String],
        ranking: [VariantResult],
        releaseGate: ReleaseGateAssessment
    ) {
        self.schemaVersion = schemaVersion
        self.suiteName = suiteName
        self.generatedAt = generatedAt
        self.iterations = iterations
        self.qualityGate = qualityGate
        self.winnerVariantID = winnerVariantID
        self.highestQualityVariantID = highestQualityVariantID
        self.paretoFrontier = paretoFrontier
        self.ranking = ranking
        self.releaseGate = releaseGate
    }
}

public struct ReleaseGateAssessment: Codable, Equatable, Sendable {
    public var variantID: String?
    public var metricGatesPassed: Bool
    public var productionReady: Bool
    public var realReferenceRunsObserved: Int
    public var realReferenceRunsRequired: Int
    public var conflictFreeShadowDaysObserved: Int
    public var conflictFreeShadowDaysRequired: Int
    public var failures: [String]

    public init(
        variantID: String?,
        metricGatesPassed: Bool,
        productionReady: Bool,
        realReferenceRunsObserved: Int = 0,
        realReferenceRunsRequired: Int = 100,
        conflictFreeShadowDaysObserved: Int = 0,
        conflictFreeShadowDaysRequired: Int = 7,
        failures: [String]
    ) {
        self.variantID = variantID
        self.metricGatesPassed = metricGatesPassed
        self.productionReady = productionReady
        self.realReferenceRunsObserved = realReferenceRunsObserved
        self.realReferenceRunsRequired = realReferenceRunsRequired
        self.conflictFreeShadowDaysObserved = conflictFreeShadowDaysObserved
        self.conflictFreeShadowDaysRequired = conflictFreeShadowDaysRequired
        self.failures = failures
    }
}

private struct UnscoredVariant {
    var variant: TrackingVariant
    var aggregate: ScenarioMetrics
    var qualityScore: Double
    var qualityGatePassed: Bool
    var resourceUnits: Double
    var setupCost: Double
    var maintenanceRisk: Double
    var privacyRisk: Double
    var processingNanosecondsPerObservation: Double
    var scenarios: [ScenarioResult]
}

public enum ExperimentRunner {
    public static func run(
        suite rawSuite: ExperimentSuite,
        iterations: Int = 100,
        generatedAt: Date = Date()
    ) throws -> ExperimentReport {
        let suite = try rawSuite.validated()
        let iterationCount = max(1, iterations)
        let unscored = suite.variants.map { variant in
            evaluate(variant: variant, suite: suite, iterations: iterationCount)
        }
        let minResource = unscored.map(\.resourceUnits).filter { $0 > 0 }.min() ?? 1
        let minSetup = unscored.map(\.setupCost).filter { $0 > 0 }.min() ?? 1
        let minMaintenance = unscored.map(\.maintenanceRisk).filter { $0 > 0 }.min() ?? 1
        let minPrivacy = unscored.map(\.privacyRisk).filter { $0 > 0 }.min() ?? 1

        var results = unscored.map { value -> VariantResult in
            let resourceRatio = min(1, minResource / max(value.resourceUnits, 0.000_001))
            let setupRatio = min(1, minSetup / max(value.setupCost, 0.000_001))
            let maintenanceRatio = min(
                1, minMaintenance / max(value.maintenanceRisk, 0.000_001))
            let privacyRatio = min(1, minPrivacy / max(value.privacyRisk, 0.000_001))
            let efficiency =
                100
                * (0.65 * resourceRatio
                    + 0.15 * setupRatio
                    + 0.10 * maintenanceRatio
                    + 0.10 * privacyRatio)
            let overall = 0.80 * value.qualityScore + 0.20 * efficiency
            return VariantResult(
                variantID: value.variant.id,
                displayName: value.variant.displayName,
                engine: value.variant.engine,
                sources: value.variant.sources,
                role: value.variant.role,
                description: value.variant.description,
                aggregate: value.aggregate,
                qualityScore: value.qualityScore,
                efficiencyScore: efficiency,
                overallScore: overall,
                qualityGatePassed: value.qualityGatePassed,
                resourceUnits: value.resourceUnits,
                setupCost: value.setupCost,
                maintenanceRisk: value.maintenanceRisk,
                privacyRisk: value.privacyRisk,
                processingNanosecondsPerObservation: value.processingNanosecondsPerObservation,
                scenarios: value.scenarios)
        }
        results.sort {
            if roleRank($0.role) != roleRank($1.role) {
                return roleRank($0.role) < roleRank($1.role)
            }
            if $0.qualityGatePassed != $1.qualityGatePassed {
                return $0.qualityGatePassed
            }
            if $0.overallScore != $1.overallScore {
                return $0.overallScore > $1.overallScore
            }
            return $0.variantID < $1.variantID
        }
        let eligible = results.filter {
            $0.qualityGatePassed && $0.role == .productionCandidate
        }
        // Prefer the shipped reducer/projector path among quality-passers.
        // weightedFusion exercises the same FusionEngine but a different
        // evidence-ingestion path; a lab-only winner would not be shippable.
        let productionEligible = eligible.filter { $0.engine == .productionAISM }
        // Same preference in the fallback: when no variant clears the quality
        // gate the report still names a leader, and a leader on a code path the
        // product does not run would contradict the rule directly above.
        let fallback = results.filter {
            $0.role == .productionCandidate && $0.engine == .productionAISM
        }
        let winnerPool =
            productionEligible.isEmpty
            ? (eligible.isEmpty ? fallback : eligible)
            : productionEligible
        let winner =
            (winnerPool.max {
                if $0.overallScore != $1.overallScore {
                    return $0.overallScore < $1.overallScore
                }
                return $0.variantID > $1.variantID
            } ?? results.first)?.variantID
        let highestQuality = results.max {
            if $0.qualityScore == $1.qualityScore {
                return $0.resourceUnits > $1.resourceUnits
            }
            return $0.qualityScore < $1.qualityScore
        }?.variantID

        let selected = eligible.first ?? results.first
        let releaseGate = releaseGate(for: selected)
        return ExperimentReport(
            suiteName: suite.name,
            generatedAt: generatedAt,
            iterations: iterationCount,
            qualityGate: suite.qualityGate,
            winnerVariantID: winner,
            highestQualityVariantID: highestQuality,
            paretoFrontier: paretoFrontier(
                results.filter { $0.role == .productionCandidate }),
            ranking: results,
            releaseGate: releaseGate)
    }

    private static func evaluate(
        variant: TrackingVariant,
        suite: ExperimentSuite,
        iterations: Int
    ) -> UnscoredVariant {
        var scenarioResults: [ScenarioResult] = []
        var timedObservationCount = 0
        let start = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<iterations {
            for scenario in suite.scenarios {
                let replay = ReplayEngine.run(
                    scenario: scenario,
                    variant: variant,
                    sampleInterval: suite.sampleInterval)
                timedObservationCount += replay.selectedObservations
            }
        }
        let elapsed = DispatchTime.now().uptimeNanoseconds - start

        for scenario in suite.scenarios {
            let replay = ReplayEngine.run(
                scenario: scenario,
                variant: variant,
                sampleInterval: suite.sampleInterval)
            scenarioResults.append(
                ScenarioResult(
                    scenarioID: scenario.id,
                    scenarioTitle: scenario.title,
                    provider: scenario.provider,
                    metrics: MetricCalculator.calculate(
                        samples: replay.samples,
                        transitions: scenario.truth,
                        informedAt: informedAt(scenario: scenario, variant: variant)),
                    selectedObservations: replay.selectedObservations,
                    selectedPayloadBytes: replay.selectedPayloadBytes,
                    selectedBySource: replay.selectedBySource,
                    duplicateObservations: replay.duplicateObservations,
                    staleObservations: replay.staleObservations))
        }

        let aggregate = aggregate(scenarioResults.map(\.metrics))
        let quality = qualityScore(aggregate)
        let setup = variant.sources.reduce(0) {
            $0 + SensorProfiles.profile(for: $1).setupCost
        }
        let maintenance = variant.sources.reduce(0) {
            $0 + SensorProfiles.profile(for: $1).maintenanceRisk
        }
        let privacy = variant.sources.reduce(0) {
            $0 + SensorProfiles.profile(for: $1).privacyRisk
        }
        let resource = resourceUnits(
            scenarioResults: scenarioResults, setupCost: setup)
        let nanosPerObservation =
            timedObservationCount == 0
            ? Double(elapsed)
            : Double(elapsed) / Double(timedObservationCount)
        let gatePassed =
            aggregate.sampleAccuracy >= suite.qualityGate
            && aggregate.transitionRecall >= suite.qualityGate
            && aggregate.falseConfidentRate <= 0.05

        return UnscoredVariant(
            variant: variant,
            aggregate: aggregate,
            qualityScore: quality,
            qualityGatePassed: gatePassed,
            resourceUnits: resource,
            setupCost: setup,
            maintenanceRisk: maintenance,
            privacyRisk: privacy,
            processingNanosecondsPerObservation: nanosPerObservation,
            scenarios: scenarioResults)
    }

    /// Earliest moment the observer could have known about each truth
    /// transition, given the sensors this variant actually uses. Index-aligned
    /// with `scenario.truth`; `nil` means no enabled sensor ever reports that
    /// state.
    static func informedAt(
        scenario: TrackingScenario,
        variant: TrackingVariant
    ) -> [TimeInterval?] {
        let enabled = Set(variant.sources)
        return scenario.truth.map { transition in
            scenario.observations
                .filter {
                    enabled.contains($0.source)
                        && $0.state == transition.state
                        && $0.observedAt >= transition.at
                }
                .map(\.deliveredAt)
                .min()
        }
    }

    private static func aggregate(_ metrics: [ScenarioMetrics]) -> ScenarioMetrics {
        guard !metrics.isEmpty else {
            return ScenarioMetrics(
                sampleAccuracy: 0, knownCoverage: 0, macroF1: 0, actionableRecall: 0,
                transitionRecall: 0, latencyP50: nil, latencyP95: nil,
                falseConfidentRate: 0, falseActiveRate: 0, falseFlaps: 0,
                missedTransitions: 0)
        }
        let divisor = Double(metrics.count)
        let p50 = metrics.compactMap(\.latencyP50)
        let p95 = metrics.compactMap(\.latencyP95)
        let activityP95 = metrics.compactMap(\.activityLatencyP95)
        let terminalP95 = metrics.compactMap(\.terminalLatencyP95)
        var perState: [String: StateCounts] = [:]
        var confusion: [String: [String: Int]] = [:]
        for metric in metrics {
            for (state, counts) in metric.perState {
                perState[state] = (perState[state] ?? StateCounts()) + counts
            }
            for (truth, row) in metric.confusion {
                for (predicted, count) in row {
                    confusion[truth, default: [:]][predicted, default: 0] += count
                }
            }
        }
        return ScenarioMetrics(
            sampleAccuracy: metrics.reduce(0) { $0 + $1.sampleAccuracy } / divisor,
            knownCoverage: metrics.reduce(0) { $0 + $1.knownCoverage } / divisor,
            macroF1: metrics.reduce(0) { $0 + $1.macroF1 } / divisor,
            actionableRecall: metrics.reduce(0) { $0 + $1.actionableRecall } / divisor,
            transitionRecall: metrics.reduce(0) { $0 + $1.transitionRecall } / divisor,
            latencyP50: p50.isEmpty ? nil : p50.reduce(0, +) / Double(p50.count),
            latencyP95: p95.isEmpty ? nil : p95.reduce(0, +) / Double(p95.count),
            activityLatencyP95: activityP95.isEmpty
                ? nil : activityP95.reduce(0, +) / Double(activityP95.count),
            terminalLatencyP95: terminalP95.isEmpty
                ? nil : terminalP95.reduce(0, +) / Double(terminalP95.count),
            falseConfidentRate: metrics.reduce(0) { $0 + $1.falseConfidentRate } / divisor,
            persistentFalseConfidentRate:
                metrics
                .reduce(0) { $0 + $1.persistentFalseConfidentRate } / divisor,
            falseActiveRate: metrics.reduce(0) { $0 + $1.falseActiveRate } / divisor,
            falseFlaps: metrics.reduce(0) { $0 + $1.falseFlaps },
            missedTransitions: metrics.reduce(0) { $0 + $1.missedTransitions },
            perState: perState,
            confusion: confusion)
    }

    /// Per-provider gate metrics, so a red gate can be attributed to a provider
    /// whose hook contract is structurally incomplete instead of being read as
    /// a suite-wide defect.
    static func byProvider(_ scenarios: [ScenarioResult]) -> [String: ScenarioMetrics] {
        Dictionary(grouping: scenarios, by: \.provider)
            .mapValues { aggregate($0.map(\.metrics)) }
    }

    private static func qualityScore(_ metrics: ScenarioMetrics) -> Double {
        let p95 = metrics.latencyP95 ?? 60
        let latencyScore = 1 / (1 + p95 / 10)
        return 100
            * (0.30 * metrics.sampleAccuracy
                + 0.25 * metrics.macroF1
                + 0.20 * metrics.transitionRecall
                + 0.10 * metrics.actionableRecall
                + 0.10 * (1 - metrics.falseConfidentRate)
                + 0.05 * latencyScore)
    }

    private static func resourceUnits(
        scenarioResults: [ScenarioResult],
        setupCost: Double
    ) -> Double {
        var processing = 0.0
        for result in scenarioResults {
            for (source, count) in result.selectedBySource {
                processing += SensorProfiles.profile(for: source).processingCost * Double(count)
            }
        }
        let bytes = Double(scenarioResults.reduce(0) { $0 + $1.selectedPayloadBytes }) / 1024
        return processing + bytes + setupCost * 5
    }

    private static func paretoFrontier(_ results: [VariantResult]) -> [String] {
        results.filter { candidate in
            !results.contains { other in
                guard other.variantID != candidate.variantID else { return false }
                let noWorseQuality = other.qualityScore >= candidate.qualityScore
                let noWorseResource = other.resourceUnits <= candidate.resourceUnits
                let strictlyBetter =
                    other.qualityScore > candidate.qualityScore
                    || other.resourceUnits < candidate.resourceUnits
                return noWorseQuality && noWorseResource && strictlyBetter
            }
        }
        .sorted { $0.qualityScore > $1.qualityScore }
        .map(\.variantID)
    }

    private static func roleRank(_ role: VariantRole) -> Int {
        switch role {
        case .productionCandidate: return 0
        case .researchOnly: return 1
        case .negativeControl: return 2
        }
    }

    private static func releaseGate(
        for result: VariantResult?
    ) -> ReleaseGateAssessment {
        guard let result else {
            return ReleaseGateAssessment(
                variantID: nil,
                metricGatesPassed: false,
                productionReady: false,
                failures: ["no-candidate"])
        }
        var failures: [String] = []
        let metrics = result.aggregate
        if metrics.sampleAccuracy < 0.98 { failures.append("accuracy-below-98") }
        if metrics.macroF1 < 0.97 { failures.append("macro-f1-below-97") }
        if metrics.transitionRecall < 1 { failures.append("transition-recall-below-100") }
        if metrics.actionableRecall < 1 { failures.append("actionable-recall-below-100") }
        // Gated on the delivery-lag-corrected rate. The raw `falseConfidentRate`
        // stays in the report but cannot be a gate: it also counts the window
        // between a truth change and the arrival of the first observation about
        // it, where no observer can be correct. A gate that is unreachable by
        // construction can never turn green and therefore carries no signal.
        if metrics.persistentFalseConfidentRate > 0 {
            failures.append("persistent-false-confident-above-zero")
        }
        if metrics.falseFlaps > 0 { failures.append("false-flaps-above-zero") }
        // Split on purpose: an activity change must be visible within seconds,
        // while ending a session is bounded from BELOW by the grace windows of
        // session-end-detection.md (60 s + 5 min, plus the 30 s driver tick).
        // One combined threshold would report a deliberate safety margin as a
        // latency defect, and lowering the threshold to make it pass would mean
        // killing sessions on brief process gaps.
        if (metrics.activityLatencyP95 ?? .infinity) > 6 {
            failures.append("activity-latency-p95-above-six")
        }
        if (metrics.terminalLatencyP95 ?? 0) > 480 {
            failures.append("end-latency-p95-above-policy-budget")
        }
        let metricPassed = failures.isEmpty
        failures.append("real-support-matrix-not-attested")
        failures.append("real-reference-runs-0-of-100")
        failures.append("conflict-free-shadow-days-0-of-7")
        return ReleaseGateAssessment(
            variantID: result.variantID,
            metricGatesPassed: metricPassed,
            productionReady: false,
            failures: failures)
    }
}
