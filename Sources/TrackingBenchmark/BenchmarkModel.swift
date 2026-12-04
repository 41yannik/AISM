import Foundation

public enum TrackingState: String, Codable, CaseIterable, Sendable {
    case unknown
    case idle
    case working
    case needsPermission
    case needsInput
    case finished
    case error
    case closed

    public var isActionable: Bool {
        switch self {
        case .needsPermission, .needsInput, .finished, .error:
            return true
        default:
            return false
        }
    }

    public var isTerminal: Bool {
        self == .closed
    }
}

public enum SensorKind: String, Codable, CaseIterable, Sendable {
    case hook
    case localArtifact
    case runtimeAPI
    case openTelemetry
    case mcpHeartbeat
    case acpBridge
    case localProxy
    case accountUsage
}

public enum ObservationCertainty: String, Codable, Sendable {
    case exact
    case heuristic
}

public enum ObservationKind: String, Codable, Sendable {
    case state
    case heartbeat
    case usage
    /// The agent process is gone from this moment on.
    ///
    /// Needed to exercise recovery when a provider end event is delayed, lost,
    /// or never delivered. In production `LifecycleCoordinator` then watches
    /// the process over a 60 s grace plus a 5 min reconciliation window.
    /// Without a way to express process death the suite could not measure that
    /// policy independently from the provider event path.
    case processExit
}

public struct TruthTransition: Codable, Equatable, Sendable {
    public var at: TimeInterval
    public var state: TrackingState

    public init(at: TimeInterval, state: TrackingState) {
        self.at = at
        self.state = state
    }
}

public struct SensorObservation: Codable, Equatable, Sendable {
    public var id: String
    public var source: SensorKind
    public var observedAt: TimeInterval
    public var deliveredAt: TimeInterval
    public var state: TrackingState?
    public var kind: ObservationKind
    public var certainty: ObservationCertainty
    public var payloadBytes: Int
    public var validFor: TimeInterval?

    public init(
        id: String,
        source: SensorKind,
        observedAt: TimeInterval,
        deliveredAt: TimeInterval,
        state: TrackingState?,
        kind: ObservationKind = .state,
        certainty: ObservationCertainty,
        payloadBytes: Int,
        validFor: TimeInterval? = nil
    ) {
        self.id = id
        self.source = source
        self.observedAt = observedAt
        self.deliveredAt = deliveredAt
        self.state = state
        self.kind = kind
        self.certainty = certainty
        self.payloadBytes = payloadBytes
        self.validFor = validFor
    }
}

public struct TrackingScenario: Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var provider: String
    public var duration: TimeInterval
    public var truth: [TruthTransition]
    public var observations: [SensorObservation]
    public var tags: [String]

    public init(
        id: String,
        title: String,
        provider: String,
        duration: TimeInterval,
        truth: [TruthTransition],
        observations: [SensorObservation],
        tags: [String] = []
    ) {
        self.id = id
        self.title = title
        self.provider = provider
        self.duration = duration
        self.truth = truth
        self.observations = observations
        self.tags = tags
    }
}

public enum EvaluationEngine: String, Codable, Sendable {
    /// Replays observations through the real DomainCore reducer and projector.
    case productionAISM
    /// Uses the candidate fusion policy implemented by the isolated lab.
    case weightedFusion
}

public enum VariantRole: String, Codable, Sendable {
    /// Can observe existing sessions without taking over how the user starts them.
    case productionCandidate
    /// Technically measurable, but changes the execution model or carries a
    /// material policy/security caveat.
    case researchOnly
    /// Deliberately weak comparator used to falsify an unsuitable approach.
    case negativeControl
}

public struct TrackingVariant: Codable, Equatable, Sendable {
    public var id: String
    public var displayName: String
    public var engine: EvaluationEngine
    public var role: VariantRole
    public var sources: [SensorKind]
    public var description: String

    public init(
        id: String,
        displayName: String,
        engine: EvaluationEngine,
        role: VariantRole = .productionCandidate,
        sources: [SensorKind],
        description: String
    ) {
        self.id = id
        self.displayName = displayName
        self.engine = engine
        self.role = role
        self.sources = sources
        self.description = description
    }
}

public struct ExperimentSuite: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var name: String
    public var sampleInterval: TimeInterval
    public var qualityGate: Double
    public var variants: [TrackingVariant]
    public var scenarios: [TrackingScenario]

    public init(
        schemaVersion: Int = 1,
        name: String,
        sampleInterval: TimeInterval = 1,
        qualityGate: Double = 0.8,
        variants: [TrackingVariant],
        scenarios: [TrackingScenario]
    ) {
        self.schemaVersion = schemaVersion
        self.name = name
        self.sampleInterval = sampleInterval
        self.qualityGate = qualityGate
        self.variants = variants
        self.scenarios = scenarios
    }
}

public struct SensorProfile: Equatable, Sendable {
    public var priority: Int
    public var defaultTTL: TimeInterval
    public var processingCost: Double
    public var setupCost: Double
    public var maintenanceRisk: Double
    public var privacyRisk: Double

    public init(
        priority: Int,
        defaultTTL: TimeInterval,
        processingCost: Double,
        setupCost: Double,
        maintenanceRisk: Double,
        privacyRisk: Double
    ) {
        self.priority = priority
        self.defaultTTL = defaultTTL
        self.processingCost = processingCost
        self.setupCost = setupCost
        self.maintenanceRisk = maintenanceRisk
        self.privacyRisk = privacyRisk
    }
}

public enum SensorProfiles {
    public static func profile(for source: SensorKind) -> SensorProfile {
        switch source {
        case .runtimeAPI:
            return SensorProfile(
                priority: 110, defaultTTL: 120, processingCost: 1,
                setupCost: 3, maintenanceRisk: 2, privacyRisk: 1)
        case .hook:
            return SensorProfile(
                priority: 100, defaultTTL: 600, processingCost: 1,
                setupCost: 2, maintenanceRisk: 2, privacyRisk: 1)
        case .localProxy:
            return SensorProfile(
                priority: 105, defaultTTL: 120, processingCost: 4,
                setupCost: 5, maintenanceRisk: 5, privacyRisk: 5)
        case .acpBridge:
            return SensorProfile(
                priority: 100, defaultTTL: 120, processingCost: 2,
                setupCost: 5, maintenanceRisk: 3, privacyRisk: 2)
        case .openTelemetry:
            return SensorProfile(
                priority: 85, defaultTTL: 90, processingCost: 2,
                setupCost: 3, maintenanceRisk: 3, privacyRisk: 2)
        case .localArtifact:
            return SensorProfile(
                priority: 60, defaultTTL: 90, processingCost: 2,
                setupCost: 1, maintenanceRisk: 4, privacyRisk: 2)
        case .mcpHeartbeat:
            return SensorProfile(
                priority: 35, defaultTTL: 30, processingCost: 1,
                setupCost: 2, maintenanceRisk: 3, privacyRisk: 1)
        case .accountUsage:
            return SensorProfile(
                priority: 5, defaultTTL: 300, processingCost: 3,
                setupCost: 4, maintenanceRisk: 2, privacyRisk: 3)
        }
    }
}

public enum SuiteValidationError: Error, Equatable, CustomStringConvertible {
    case unsupportedSchema(Int)
    case emptySuite
    case duplicateVariant(String)
    case duplicateScenario(String)
    case invalidScenario(String)
    case invalidObservation(scenario: String, observation: String)

    public var description: String {
        switch self {
        case .unsupportedSchema(let version):
            return "unsupported suite schema \(version)"
        case .emptySuite:
            return "suite must contain variants and scenarios"
        case .duplicateVariant(let id):
            return "duplicate variant id: \(id)"
        case .duplicateScenario(let id):
            return "duplicate scenario id: \(id)"
        case .invalidScenario(let id):
            return "invalid timeline in scenario \(id)"
        case .invalidObservation(let scenario, let observation):
            return "invalid observation \(observation) in \(scenario)"
        }
    }
}

public extension ExperimentSuite {
    func validated() throws -> ExperimentSuite {
        guard schemaVersion == 1 else {
            throw SuiteValidationError.unsupportedSchema(schemaVersion)
        }
        guard !variants.isEmpty, !scenarios.isEmpty, sampleInterval > 0, qualityGate > 0,
            qualityGate <= 1
        else {
            throw SuiteValidationError.emptySuite
        }
        var variantIDs = Set<String>()
        for variant in variants {
            guard !variant.id.isEmpty, !variant.sources.isEmpty,
                variantIDs.insert(variant.id).inserted
            else {
                throw SuiteValidationError.duplicateVariant(variant.id)
            }
        }
        var scenarioIDs = Set<String>()
        for scenario in scenarios {
            guard scenarioIDs.insert(scenario.id).inserted else {
                throw SuiteValidationError.duplicateScenario(scenario.id)
            }
            let orderedTruth = scenario.truth.sorted { $0.at < $1.at }
            guard !scenario.id.isEmpty, scenario.duration > 0,
                orderedTruth.first?.at == 0,
                orderedTruth == scenario.truth,
                orderedTruth.allSatisfy({ $0.at >= 0 && $0.at <= scenario.duration })
            else {
                throw SuiteValidationError.invalidScenario(scenario.id)
            }
            for observation in scenario.observations {
                guard observation.observedAt >= 0,
                    observation.deliveredAt >= observation.observedAt,
                    observation.deliveredAt <= scenario.duration,
                    observation.payloadBytes >= 0,
                    observation.kind == .state ? observation.state != nil : true,
                    observation.kind == .processExit ? observation.state == nil : true
                else {
                    throw SuiteValidationError.invalidObservation(
                        scenario: scenario.id, observation: observation.id)
                }
            }
        }
        return self
    }
}
