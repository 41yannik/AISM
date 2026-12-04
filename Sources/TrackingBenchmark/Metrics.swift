import Foundation

/// Raw per-state counts. Stored as counts rather than as precision/recall so
/// that aggregating several scenarios is a sum, not an average of ratios.
public struct StateCounts: Codable, Equatable, Sendable {
    public var support: Int
    public var predicted: Int
    public var truePositive: Int

    public init(support: Int = 0, predicted: Int = 0, truePositive: Int = 0) {
        self.support = support
        self.predicted = predicted
        self.truePositive = truePositive
    }

    public var precision: Double { ratio(truePositive, predicted) }
    public var recall: Double { ratio(truePositive, support) }
    public var f1: Double {
        let value = precision + recall
        return value == 0 ? 0 : 2 * precision * recall / value
    }

    public static func + (lhs: StateCounts, rhs: StateCounts) -> StateCounts {
        StateCounts(
            support: lhs.support + rhs.support,
            predicted: lhs.predicted + rhs.predicted,
            truePositive: lhs.truePositive + rhs.truePositive)
    }

    private func ratio(_ numerator: Int, _ denominator: Int) -> Double {
        denominator == 0 ? 0 : Double(numerator) / Double(denominator)
    }
}

public struct ScenarioMetrics: Codable, Equatable, Sendable {
    public var sampleAccuracy: Double
    public var knownCoverage: Double
    public var macroF1: Double
    public var actionableRecall: Double
    public var transitionRecall: Double
    public var latencyP50: TimeInterval?
    public var latencyP95: TimeInterval?
    /// Detection latency split by what kind of transition it was.
    ///
    /// Activity changes must be fast; ending a session is deliberately slow.
    /// "Grace before death" (session-end-detection.md) trades end latency for
    /// not killing a session on a brief process gap, so `processMissingToStale`
    /// plus `staleToEndedByReconciliation` plus the driver tick is a floor of
    /// roughly 440 s that no implementation can undercut without breaking that
    /// rule. Reporting one combined percentile against one threshold would make
    /// a deliberate product decision look like a latency defect.
    public var activityLatencyP95: TimeInterval?
    public var terminalLatencyP95: TimeInterval?
    public var falseConfidentRate: Double
    /// Confidently wrong at a moment when the evidence to be right had already
    /// been delivered — or when no evidence for the current truth ever arrives
    /// and the projection still claims `exact`.
    ///
    /// `falseConfidentRate` also counts the window between a truth change and
    /// the delivery of the first observation about it. No observer can be
    /// correct there, so that share is physics, not a defect, and it makes the
    /// raw rate unreachable at zero. This metric removes exactly that window
    /// and is therefore the one worth gating.
    public var persistentFalseConfidentRate: Double
    public var falseActiveRate: Double
    public var falseFlaps: Int
    public var missedTransitions: Int
    /// Keyed by `TrackingState.rawValue`.
    public var perState: [String: StateCounts]
    /// `confusion[truth][predicted] = count`, keyed by `TrackingState.rawValue`.
    public var confusion: [String: [String: Int]]

    public init(
        sampleAccuracy: Double,
        knownCoverage: Double,
        macroF1: Double,
        actionableRecall: Double,
        transitionRecall: Double,
        latencyP50: TimeInterval?,
        latencyP95: TimeInterval?,
        activityLatencyP95: TimeInterval? = nil,
        terminalLatencyP95: TimeInterval? = nil,
        falseConfidentRate: Double,
        persistentFalseConfidentRate: Double = 0,
        falseActiveRate: Double,
        falseFlaps: Int,
        missedTransitions: Int,
        perState: [String: StateCounts] = [:],
        confusion: [String: [String: Int]] = [:]
    ) {
        self.sampleAccuracy = sampleAccuracy
        self.knownCoverage = knownCoverage
        self.macroF1 = macroF1
        self.actionableRecall = actionableRecall
        self.transitionRecall = transitionRecall
        self.latencyP50 = latencyP50
        self.latencyP95 = latencyP95
        self.activityLatencyP95 = activityLatencyP95
        self.terminalLatencyP95 = terminalLatencyP95
        self.falseConfidentRate = falseConfidentRate
        self.persistentFalseConfidentRate = persistentFalseConfidentRate
        self.falseActiveRate = falseActiveRate
        self.falseFlaps = falseFlaps
        self.missedTransitions = missedTransitions
        self.perState = perState
        self.confusion = confusion
    }
}

public enum MetricCalculator {
    /// How long a projection may keep claiming `exact` after the world moved on
    /// before that counts as a defect rather than as unavoidable delivery lag.
    ///
    /// Reuses the value the shipped OTLP path already applies to late evidence
    /// (`OTLPLogsParser.maximumExactDeliveryLag`), so the benchmark does not
    /// invent a second, competing definition of "still fresh enough to be
    /// exact". Without this cap a sensor that reports 100 s late would excuse
    /// all 100 s of confidently wrong display.
    public static let confidenceGrace: TimeInterval = 30

    public static func calculate(
        samples: [PredictionSample],
        transitions: [TruthTransition],
        informedAt: [TimeInterval?] = [],
        confidenceGrace: TimeInterval = MetricCalculator.confidenceGrace
    ) -> ScenarioMetrics {
        guard !samples.isEmpty else {
            return ScenarioMetrics(
                sampleAccuracy: 0, knownCoverage: 0, macroF1: 0, actionableRecall: 0,
                transitionRecall: 0, latencyP50: nil, latencyP95: nil,
                falseConfidentRate: 0, falseActiveRate: 0, falseFlaps: 0,
                missedTransitions: max(0, transitions.count - 1))
        }
        let total = Double(samples.count)
        let correct = samples.filter { $0.truth == $0.predicted }.count
        let known = samples.filter { $0.predicted != .unknown }.count
        let actionable = samples.filter { $0.truth.isActionable }
        let actionableCorrect = actionable.filter { $0.truth == $0.predicted }.count
        let wrongAndConfident = samples.filter {
            $0.certainty == .exact && $0.truth != $0.predicted
        }
        let confident = samples.filter { $0.certainty == .exact }.count
        let persistent = wrongAndConfident.filter {
            isPersistent(
                $0, transitions: transitions, informedAt: informedAt,
                confidenceGrace: confidenceGrace)
        }.count
        let predictedActive = samples.filter { $0.predicted == .working }
        let falseActive = predictedActive.filter { $0.truth != .working }.count
        let transitionMetrics = transitionDetection(samples: samples, transitions: transitions)
        let counts = stateCounts(samples)

        return ScenarioMetrics(
            sampleAccuracy: Double(correct) / total,
            knownCoverage: Double(known) / total,
            macroF1: macroF1(counts),
            actionableRecall: ratio(actionableCorrect, actionable.count),
            transitionRecall: ratio(
                transitionMetrics.latencies.count,
                transitionMetrics.latencies.count + transitionMetrics.missed),
            latencyP50: percentile(transitionMetrics.latencies, percentile: 0.50),
            latencyP95: percentile(transitionMetrics.latencies, percentile: 0.95),
            activityLatencyP95: percentile(transitionMetrics.activity, percentile: 0.95),
            terminalLatencyP95: percentile(transitionMetrics.terminal, percentile: 0.95),
            falseConfidentRate: ratio(wrongAndConfident.count, confident),
            persistentFalseConfidentRate: ratio(persistent, confident),
            falseActiveRate: ratio(falseActive, predictedActive.count),
            falseFlaps: falseFlaps(in: samples),
            missedTransitions: transitionMetrics.missed,
            perState: counts,
            confusion: confusion(samples))
    }

    /// A confidently wrong sample is excused only while BOTH hold: the first
    /// observation carrying the current truth has not been delivered yet, and
    /// the truth changed less than `confidenceGrace` ago. The first condition
    /// covers unavoidable delivery lag; the second stops a very late sensor
    /// from excusing minutes of confidently wrong display, which is precisely
    /// the lost-hook failure mode. A truth segment that never receives any
    /// observation counts in full.
    private static func isPersistent(
        _ sample: PredictionSample,
        transitions: [TruthTransition],
        informedAt: [TimeInterval?],
        confidenceGrace: TimeInterval
    ) -> Bool {
        guard !informedAt.isEmpty,
            let index = transitions.lastIndex(where: { $0.at <= sample.at }),
            index < informedAt.count
        else { return true }
        if sample.at - transitions[index].at > confidenceGrace { return true }
        guard let informed = informedAt[index] else { return true }
        return sample.at >= informed
    }

    public static func stateCounts(_ samples: [PredictionSample]) -> [String: StateCounts] {
        var counts: [String: StateCounts] = [:]
        for sample in samples {
            counts[sample.truth.rawValue, default: StateCounts()].support += 1
            counts[sample.predicted.rawValue, default: StateCounts()].predicted += 1
            if sample.truth == sample.predicted {
                counts[sample.truth.rawValue, default: StateCounts()].truePositive += 1
            }
        }
        return counts
    }

    private static func confusion(
        _ samples: [PredictionSample]
    ) -> [String: [String: Int]] {
        var matrix: [String: [String: Int]] = [:]
        for sample in samples {
            matrix[sample.truth.rawValue, default: [:]][sample.predicted.rawValue, default: 0] += 1
        }
        return matrix
    }

    public static func macroF1(_ counts: [String: StateCounts]) -> Double {
        let states = TrackingState.allCases.filter { $0 != .unknown }
        let scores = states.compactMap { state -> Double? in
            guard let count = counts[state.rawValue],
                count.support > 0 || count.predicted > 0
            else { return nil }
            return count.f1
        }
        guard !scores.isEmpty else { return 0 }
        return scores.reduce(0, +) / Double(scores.count)
    }

    private static func transitionDetection(
        samples: [PredictionSample],
        transitions: [TruthTransition]
    ) -> (
        latencies: [TimeInterval], activity: [TimeInterval],
        terminal: [TimeInterval], missed: Int
    ) {
        guard transitions.count > 1 else { return ([], [], [], 0) }
        var latencies: [TimeInterval] = []
        var activity: [TimeInterval] = []
        var terminal: [TimeInterval] = []
        var missed = 0
        for index in 1..<transitions.count {
            let transition = transitions[index]
            let end =
                index + 1 < transitions.count
                ? transitions[index + 1].at
                : (samples.last?.at ?? transition.at) + 0.000_001
            if let detection = samples.first(where: {
                $0.at >= transition.at && $0.at < end && $0.predicted == transition.state
            }) {
                let latency = max(0, detection.at - transition.at)
                latencies.append(latency)
                if transition.state.isTerminal {
                    terminal.append(latency)
                } else {
                    activity.append(latency)
                }
            } else {
                missed += 1
            }
        }
        return (latencies, activity, terminal, missed)
    }

    private static func falseFlaps(in samples: [PredictionSample]) -> Int {
        guard samples.count > 1 else { return 0 }
        var count = 0
        for index in 1..<samples.count {
            let previous = samples[index - 1]
            let current = samples[index]
            if previous.predicted != current.predicted,
                previous.truth == current.truth,
                current.predicted != current.truth
            {
                count += 1
            }
        }
        return count
    }

    private static func percentile(
        _ values: [TimeInterval],
        percentile: Double
    ) -> TimeInterval? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let rawIndex = percentile * Double(sorted.count - 1)
        let lower = Int(floor(rawIndex))
        let upper = Int(ceil(rawIndex))
        guard lower != upper else { return sorted[lower] }
        let fraction = rawIndex - Double(lower)
        return sorted[lower] + (sorted[upper] - sorted[lower]) * fraction
    }

    private static func ratio(_ numerator: Int, _ denominator: Int) -> Double {
        denominator == 0 ? 0 : Double(numerator) / Double(denominator)
    }
}
