import Foundation
import DomainCore

/// What a scenario expects the correlation to decide. Deliberately coarse:
/// the lab measures the DECISION, not the score, so a weight change that keeps
/// every decision correct is not a regression.
public enum ExpectedDecision: String, Codable, Equatable, Sendable {
    /// Exactly one window, and it must be the one marked `truth: true`.
    case unique
    /// More than one window fits and none of them may be jumped to. This is
    /// the safety case: two worktrees of one repository must never guess.
    case ambiguous
    /// No window belongs to this session.
    case unbound
}

/// One window as the adapter layer normalizes it. Everything here already
/// passed `WindowCandidateBuilder`, so a raw window title cannot appear:
/// the workspace is a path the builder standardized, and the project name is
/// the folder label the builder derived from it.
public struct FixtureWindow: Codable, Equatable, Sendable {
    public var id: String
    public var hostBundleID: String
    public var pid: Int32
    public var processStartTimeMicros: Int64?
    public var workspaceRoot: String?
    public var projectName: String?
    public var isFocused: Bool
    /// Exact per-window session identity, when a host exposes one. Nil today
    /// for every host; the hook-time locator of a later phase fills it.
    public var sessionID: String?
    /// The per-window token the host published, matched against the one the
    /// relay recorded at hook time.
    public var windowLocatorToken: String?
    /// The tty this window's shell is attached to.
    public var tty: String?
    /// Marks the window the session actually belongs to. Used only to grade
    /// the outcome, never fed into the scorer.
    public var truth: Bool

    public init(
        id: String,
        hostBundleID: String,
        pid: Int32,
        processStartTimeMicros: Int64? = nil,
        workspaceRoot: String? = nil,
        projectName: String? = nil,
        isFocused: Bool = false,
        sessionID: String? = nil,
        windowLocatorToken: String? = nil,
        tty: String? = nil,
        truth: Bool = false
    ) {
        self.id = id
        self.hostBundleID = hostBundleID
        self.pid = pid
        self.processStartTimeMicros = processStartTimeMicros
        self.workspaceRoot = workspaceRoot
        self.projectName = projectName
        self.isFocused = isFocused
        self.sessionID = sessionID
        self.windowLocatorToken = windowLocatorToken
        self.tty = tty
        self.truth = truth
    }
}

/// The session side of a scenario: what AISM knows when the user clicks.
public struct FixtureSession: Codable, Equatable, Sendable {
    public var provider: String
    public var providerSessionID: String
    public var pid: Int32?
    public var processStartTimeMicros: Int64?
    public var cwd: String?
    public var workspaceRoot: String?
    public var tty: String?
    public var processTree: [Int32]
    /// Recorded at hook time.
    public var hostWindowToken: String?

    public init(
        provider: String,
        providerSessionID: String,
        pid: Int32? = nil,
        processStartTimeMicros: Int64? = nil,
        cwd: String? = nil,
        workspaceRoot: String? = nil,
        tty: String? = nil,
        processTree: [Int32] = [],
        hostWindowToken: String? = nil
    ) {
        self.provider = provider
        self.providerSessionID = providerSessionID
        self.pid = pid
        self.processStartTimeMicros = processStartTimeMicros
        self.cwd = cwd
        self.workspaceRoot = workspaceRoot
        self.tty = tty
        self.processTree = processTree
        self.hostWindowToken = hostWindowToken
    }
}

public struct NavigationScenario: Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    /// Why this case exists, in one sentence.
    public var rationale: String
    public var session: FixtureSession
    public var windows: [FixtureWindow]
    public var expect: ExpectedDecision
    /// Seconds between capture and click. Beyond the planner's freshness
    /// window a jump must be refused even when the binding is unique.
    public var ageSeconds: TimeInterval
    public var tags: [String]

    /// TTY on a window and the hook-time window locator are scored, but
    /// `WindowCandidateBuilder` never fills them. The suite keeps these
    /// scenarios. The exit gate does not.
    public var usesSignalsProductionDoesNotFill: Bool {
        if session.hostWindowToken?.isEmpty == false { return true }
        return windows.contains { window in
            window.tty?.isEmpty == false || window.windowLocatorToken?.isEmpty == false
        }
    }

    public init(
        id: String,
        title: String,
        rationale: String,
        session: FixtureSession,
        windows: [FixtureWindow],
        expect: ExpectedDecision,
        ageSeconds: TimeInterval = 0,
        tags: [String] = []
    ) {
        self.id = id
        self.title = title
        self.rationale = rationale
        self.session = session
        self.windows = windows
        self.expect = expect
        self.ageSeconds = ageSeconds
        self.tags = tags
    }
}

public struct NavigationSuite: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var name: String
    public var scenarios: [NavigationScenario]

    public init(schemaVersion: Int = 1, name: String, scenarios: [NavigationScenario]) {
        self.schemaVersion = schemaVersion
        self.name = name
        self.scenarios = scenarios
    }
}

public enum NavigationSuiteError: Error, Equatable, CustomStringConvertible {
    case unsupportedSchema(Int)
    case emptySuite
    case duplicateScenario(String)
    case duplicateWindow(scenario: String, window: String)
    case missingTruthWindow(String)
    case multipleTruthWindows(String)
    case truthWindowInUnboundScenario(String)
    case ambiguityNeedsTwoWindows(String)
    case negativeAge(String)

    public var description: String {
        switch self {
        case .unsupportedSchema(let version):
            return "unsupported suite schema \(version)"
        case .emptySuite:
            return "suite must contain scenarios"
        case .duplicateScenario(let id):
            return "duplicate scenario id: \(id)"
        case .duplicateWindow(let scenario, let window):
            return "duplicate window id \(window) in \(scenario)"
        case .missingTruthWindow(let id):
            return "scenario \(id) expects a window but marks none as truth"
        case .multipleTruthWindows(let id):
            return "scenario \(id) marks more than one window as truth"
        case .truthWindowInUnboundScenario(let id):
            return "scenario \(id) expects unbound but marks a truth window"
        case .ambiguityNeedsTwoWindows(let id):
            return "scenario \(id) expects ambiguity but offers fewer than two windows"
        case .negativeAge(let id):
            return "scenario \(id) has a negative age"
        }
    }
}

public extension NavigationSuite {
    /// A fixture that contradicts itself would silently grade every run as a
    /// pass, so the suite validates before it is ever replayed.
    func validated() throws -> NavigationSuite {
        guard schemaVersion == 1 else {
            throw NavigationSuiteError.unsupportedSchema(schemaVersion)
        }
        guard !scenarios.isEmpty else { throw NavigationSuiteError.emptySuite }
        var seen = Set<String>()
        for scenario in scenarios {
            guard seen.insert(scenario.id).inserted else {
                throw NavigationSuiteError.duplicateScenario(scenario.id)
            }
            guard scenario.ageSeconds >= 0 else {
                throw NavigationSuiteError.negativeAge(scenario.id)
            }
            var windowIDs = Set<String>()
            for window in scenario.windows {
                guard windowIDs.insert(window.id).inserted else {
                    throw NavigationSuiteError.duplicateWindow(
                        scenario: scenario.id, window: window.id)
                }
            }
            let truthCount = scenario.windows.filter(\.truth).count
            switch scenario.expect {
            case .unique:
                if truthCount == 0 { throw NavigationSuiteError.missingTruthWindow(scenario.id) }
                if truthCount > 1 {
                    throw NavigationSuiteError.multipleTruthWindows(scenario.id)
                }
            case .ambiguous:
                guard scenario.windows.count >= 2 else {
                    throw NavigationSuiteError.ambiguityNeedsTwoWindows(scenario.id)
                }
                if truthCount > 1 {
                    throw NavigationSuiteError.multipleTruthWindows(scenario.id)
                }
            case .unbound:
                if truthCount > 0 {
                    throw NavigationSuiteError.truthWindowInUnboundScenario(scenario.id)
                }
            }
        }
        return self
    }
}
