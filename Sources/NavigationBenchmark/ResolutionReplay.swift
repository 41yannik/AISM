import Foundation
import DomainCore
import AdapterCore
import CorrelationCore

/// What one scenario actually produced.
public struct ScenarioOutcome: Codable, Equatable, Sendable {
    public var scenarioID: String
    public var title: String
    public var expected: ExpectedDecision
    public var decided: ExpectedDecision
    /// True when the decision matched what the scenario expects.
    public var decisionCorrect: Bool
    /// A unique decision that picked a window the scenario does not consider
    /// the truth. This is the number that must stay at zero: it is the user
    /// being sent to the wrong window.
    public var falseActivation: Bool
    /// A unique, correct binding that the planner still refused, e.g. because
    /// the capture is older than the freshness window.
    public var refusedByPlanner: Bool
    public var score: Int
    public var reasons: [String]

    public init(
        scenarioID: String, title: String, expected: ExpectedDecision,
        decided: ExpectedDecision, decisionCorrect: Bool, falseActivation: Bool,
        refusedByPlanner: Bool, score: Int, reasons: [String]
    ) {
        self.scenarioID = scenarioID
        self.title = title
        self.expected = expected
        self.decided = decided
        self.decisionCorrect = decisionCorrect
        self.falseActivation = falseActivation
        self.refusedByPlanner = refusedByPlanner
        self.score = score
        self.reasons = reasons
    }
}

/// Replays a fixture through the REAL `CorrelationScorer` and the REAL
/// `NavigationPlanner`. There is no simulated scorer anywhere in this target:
/// a lab that grades its own imitation grades nothing.
public enum ResolutionReplay {
    /// Fixed epoch so a run is reproducible on any machine at any time.
    static let epoch = Date(timeIntervalSince1970: 1_900_000_000)

    public static func run(_ scenario: NavigationScenario) -> ScenarioOutcome {
        let capturedAt = epoch
        let now = epoch.addingTimeInterval(scenario.ageSeconds)
        let candidates = scenario.windows.map { candidate($0, capturedAt: capturedAt) }
        let input = input(scenario, candidates: candidates, now: now)

        let resolution = CorrelationScorer.resolve(input)
        let decided = decision(for: resolution)
        var score = 0
        var reasons: [String] = []
        var chosenToken: String?
        if case .unique(let candidate, let value, let matched) = resolution {
            score = value
            reasons = matched.map(\.rawValue)
            chosenToken = candidate.windowToken.rawValue
        }

        let truthToken = scenario.windows.first(where: \.truth)?.id
        let falseActivation = decided == .unique && chosenToken != truthToken
        let plan = NavigationPlanner.plan(resolution, now: now)
        var refusedByPlanner = false
        if case .refuse = plan, decided == .unique { refusedByPlanner = true }

        return ScenarioOutcome(
            scenarioID: scenario.id,
            title: scenario.title,
            expected: scenario.expect,
            decided: decided,
            decisionCorrect: decided == scenario.expect,
            falseActivation: falseActivation,
            refusedByPlanner: refusedByPlanner,
            score: score,
            reasons: reasons)
    }

    private static func decision(for resolution: WindowResolution) -> ExpectedDecision {
        switch resolution {
        case .unique: return .unique
        case .ambiguous: return .ambiguous
        // Nothing bound and nothing available are the same thing to the user:
        // there is no window to jump to.
        case .unbound, .unavailable, .stale: return .unbound
        }
    }

    private static func candidate(
        _ window: FixtureWindow, capturedAt: Date
    ) -> WindowCandidate {
        WindowCandidate(
            fingerprint: WindowFingerprint(
                hostBundleID: window.hostBundleID,
                hostPID: window.pid,
                // The fixture's window id doubles as its token: both are
                // opaque, process-local and never leave the run.
                windowToken: WindowToken(rawValue: window.id),
                workspaceToken: window.workspaceRoot.map(workspaceToken),
                capturedAt: capturedAt),
            processIdentity: window.processStartTimeMicros.map {
                ProcessIdentity(pid: window.pid, startTimeMicros: $0)
            },
            ancestorPIDs: [window.pid],
            workspaceRoot: window.workspaceRoot,
            cwd: window.workspaceRoot,
            projectName: window.projectName
                ?? window.workspaceRoot.map { URL(fileURLWithPath: $0).lastPathComponent },
            hostBundleID: window.hostBundleID,
            hasFreshFocus: window.isFocused,
            sessionID: window.sessionID,
            windowLocatorToken: window.windowLocatorToken,
            tty: window.tty)
    }

    private static func input(
        _ scenario: NavigationScenario,
        candidates: [WindowCandidate],
        now: Date
    ) -> CorrelationInput {
        let session = scenario.session
        var enriched = candidates
        // The adapter appends the session's own pid when the window owner is
        // in its process tree. Mirrored here so ancestry scores as it does in
        // production instead of never scoring at all.
        for index in enriched.indices {
            if let pid = session.pid,
                session.processTree.contains(enriched[index].fingerprint.hostPID ?? -1)
            {
                enriched[index].ancestorPIDs.append(pid)
            }
        }
        var input = CorrelationInput(
            session: SessionIdentity(
                key: SessionKey(
                    provider: session.provider,
                    providerSessionID: session.providerSessionID),
                process: session.pid.flatMap { pid in
                    session.processStartTimeMicros.map {
                        ProcessIdentity(pid: pid, startTimeMicros: $0)
                    }
                }),
            cwd: session.cwd,
            tty: session.tty,
            candidates: enriched,
            now: now)
        input.expectedHostBundleIDs = HostCatalog.allBundleIDs
        input.workspaceRoot = session.workspaceRoot
        input.hostWindowToken = session.hostWindowToken
        return input
    }

    /// Same shape as `WindowCandidateBuilder`: the path never travels, only a
    /// prefix of its digest.
    static func workspaceToken(_ path: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in path.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return "ws:" + String(format: "%016lx", hash)
    }
}
