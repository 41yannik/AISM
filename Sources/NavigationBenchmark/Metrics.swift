import Foundation

/// What the hermetic stage reports. Ranked by how badly a violation hurts:
/// a false activation sends the user to a stranger's window, an unnecessary
/// refusal only costs a click.
public struct NavigationMetrics: Codable, Equatable, Sendable {
    public var scenarios: Int
    /// Share of scenarios whose decision matched what was expected.
    public var decisionAccuracy: Double
    /// Share of unique decisions that picked the wrong window. Must be 0.
    public var falseActivationRate: Double
    /// Of the scenarios that must refuse, how many actually did.
    public var ambiguityRefusalRate: Double
    /// Unique and correct, but the planner still declined (stale capture).
    public var plannerRefusals: Int
    public var correctWindowRate: Double
    public var failures: [String]

    public var passes: Bool {
        falseActivationRate == 0 && ambiguityRefusalRate == 1 && decisionAccuracy == 1
    }

    public init(outcomes: [ScenarioOutcome]) {
        scenarios = outcomes.count
        let total = Double(max(1, outcomes.count))
        decisionAccuracy = Double(outcomes.filter(\.decisionCorrect).count) / total

        let uniqueDecisions = outcomes.filter { $0.decided == .unique }
        falseActivationRate =
            uniqueDecisions.isEmpty
            ? 0
            : Double(uniqueDecisions.filter(\.falseActivation).count)
                / Double(uniqueDecisions.count)

        let mustRefuse = outcomes.filter { $0.expected != .unique }
        ambiguityRefusalRate =
            mustRefuse.isEmpty
            ? 1
            : Double(mustRefuse.filter { $0.decided != .unique }.count)
                / Double(mustRefuse.count)

        plannerRefusals = outcomes.filter(\.refusedByPlanner).count

        let mustBind = outcomes.filter { $0.expected == .unique }
        correctWindowRate =
            mustBind.isEmpty
            ? 1
            : Double(mustBind.filter { $0.decisionCorrect && !$0.falseActivation }.count)
                / Double(mustBind.count)

        failures = outcomes.filter { !$0.decisionCorrect || $0.falseActivation }
            .map(\.scenarioID)
    }
}

public struct NavigationReport: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var suiteName: String
    public var generatedAt: Date
    /// Exit gate. Scenarios that need a TTY or a hook-time window locator
    /// are not in here.
    public var metrics: NavigationMetrics
    /// The same rules, scored only on the scenarios production cannot fill.
    public var futureMetrics: NavigationMetrics
    public var outcomes: [ScenarioOutcome]

    public init(
        schemaVersion: Int = 1,
        suiteName: String,
        generatedAt: Date,
        metrics: NavigationMetrics,
        futureMetrics: NavigationMetrics = NavigationMetrics(outcomes: []),
        outcomes: [ScenarioOutcome]
    ) {
        self.schemaVersion = schemaVersion
        self.suiteName = suiteName
        self.generatedAt = generatedAt
        self.metrics = metrics
        self.futureMetrics = futureMetrics
        self.outcomes = outcomes
    }
}

public enum NavigationRunner {
    public static func run(
        suite rawSuite: NavigationSuite,
        generatedAt: Date = Date()
    ) throws -> NavigationReport {
        let suite = try rawSuite.validated()
        let outcomes = suite.scenarios.map(ResolutionReplay.run)
        let production = zip(suite.scenarios, outcomes)
            .filter { !$0.0.usesSignalsProductionDoesNotFill }
            .map(\.1)
        let future = zip(suite.scenarios, outcomes)
            .filter { $0.0.usesSignalsProductionDoesNotFill }
            .map(\.1)
        return NavigationReport(
            suiteName: suite.name,
            generatedAt: generatedAt,
            metrics: NavigationMetrics(outcomes: production),
            futureMetrics: NavigationMetrics(outcomes: future),
            outcomes: outcomes)
    }
}
