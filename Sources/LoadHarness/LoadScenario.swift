import Foundation
import DomainCore

/// One reproducible load shape. Deliberately data, not code: a scenario is
/// declared, printed into the report and can be replayed by anyone.
public struct LoadScenario: Equatable, Sendable, Codable {
    /// Short identifier used in reports and CSV rows.
    public var id: String
    /// How many distinct sessions exist at once.
    public var sessions: Int
    /// Lifecycle turns per session. One turn is prompt -> work -> finish.
    public var turnsPerSession: Int
    /// How many of the sessions are subagent children of another session.
    /// Children are what make aggregation non-trivial, so a load shape without
    /// them would flatter every measurement.
    public var childRatio: Double
    /// Whether persistence writes to a real file. In-memory isolates the
    /// projection cost; file mode measures what the app actually pays.
    public var persistsToDisk: Bool

    public init(
        id: String, sessions: Int, turnsPerSession: Int,
        childRatio: Double = 0.25, persistsToDisk: Bool = false
    ) {
        self.id = id
        self.sessions = sessions
        self.turnsPerSession = turnsPerSession
        self.childRatio = childRatio
        self.persistsToDisk = persistsToDisk
    }

    /// Events this scenario will produce, known up front so the runner can
    /// pre-size its measurement buffers.
    public var eventCount: Int { sessions * turnsPerSession * LoadEventFactory.eventsPerTurn }

    /// The default sweep: one small, one realistic, two beyond anything a real
    /// machine produces. The last one exists to expose complexity, not to
    /// model reality.
    public static let sweep: [LoadScenario] = [
        LoadScenario(id: "s001", sessions: 1, turnsPerSession: 50),
        LoadScenario(id: "s010", sessions: 10, turnsPerSession: 25),
        LoadScenario(id: "s050", sessions: 50, turnsPerSession: 10),
        LoadScenario(id: "s200", sessions: 200, turnsPerSession: 5),
        LoadScenario(id: "s500", sessions: 500, turnsPerSession: 2),
    ]

    /// The persistence bound and the step before it. `SessionCapPolicy
    /// .maxSessions` is 2048: s2048 fills the cap exactly, so every session is
    /// still live and persisted, and the cost of a state at the bound is what
    /// gets measured. Opt-in (`--cap`) because it is an order of magnitude
    /// above the default sweep.
    public static let capSweep: [LoadScenario] = [
        LoadScenario(id: "s1000", sessions: 1_000, turnsPerSession: 1),
        LoadScenario(id: "s2048", sessions: 2_048, turnsPerSession: 1),
    ]

    /// The same sweep through real file persistence, which is what the running
    /// app pays per event.
    public static let diskSweep: [LoadScenario] = [
        LoadScenario(id: "d010", sessions: 10, turnsPerSession: 10, persistsToDisk: true),
        LoadScenario(id: "d100", sessions: 100, turnsPerSession: 4, persistsToDisk: true),
        LoadScenario(id: "d300", sessions: 300, turnsPerSession: 2, persistsToDisk: true),
    ]
}

/// Builds the event stream for a scenario. Content-free by construction: the
/// generator has no prompts, titles or user paths to leak, it only produces
/// the lifecycle shape.
public enum LoadEventFactory {
    /// prompt -> working -> permission -> resolved -> finished.
    public static let eventsPerTurn = 5

    private static let kinds: [EventKind] = [
        .userPromptSubmit,
        .notification(.agentNeedsInput),
        .notification(.permissionPrompt),
        .permissionResolved,
        .stop(windowFocused: false),
    ]

    /// Deterministic: same scenario, same events, same order. Randomness would
    /// make two runs incomparable, which is the one thing a benchmark may not do.
    public static func events(
        for scenario: LoadScenario, startingAt start: Date
    ) -> [SessionEvent] {
        var events: [SessionEvent] = []
        events.reserveCapacity(scenario.eventCount)
        let childCount = Int((Double(scenario.sessions) * scenario.childRatio).rounded())

        for turn in 0..<scenario.turnsPerSession {
            for session in 0..<scenario.sessions {
                let key = SessionKey(
                    provider: provider(session),
                    providerSessionID: "load-\(session)")
                let parent = parentID(of: session, in: scenario, childCount: childCount)
                for (step, kind) in kinds.enumerated() {
                    let offset = Double(turn * kinds.count + step)
                    events.append(
                        SessionEvent(
                            eventID: "load-\(session)-\(turn)-\(step)",
                            schemaVersion: 1,
                            source: .hook,
                            observedAt: start.addingTimeInterval(offset),
                            receivedAt: start.addingTimeInterval(offset),
                            observation: SessionObservation(
                                key: key,
                                cwd: "/load/workspace-\(session % 17)",
                                workspaceRoot: "/load/workspace-\(session % 17)",
                                parentSessionID: parent),
                            kind: kind))
                }
            }
        }
        return events
    }

    /// The parent of a child session, or nil.
    ///
    /// Two constraints make this less obvious than it looks. A parent is only
    /// resolvable when it shares the child's PROVIDER, and providers rotate
    /// every four indices, so the parent index has to keep that parity. And a
    /// parent must not itself be a child, or the load grows chains of nested
    /// subagents that no real provider produces.
    static func parentID(
        of session: Int, in scenario: LoadScenario, childCount: Int
    ) -> String? {
        guard session < childCount else { return nil }
        var candidate = session
        while candidate < childCount { candidate += providerCount }
        guard candidate < scenario.sessions else { return nil }
        return "load-\(candidate)"
    }

    static let providerCount = 4

    /// Several providers, because per-provider queries scan the session table
    /// and a single-provider load would hide that cost.
    private static func provider(_ index: Int) -> String {
        ["claude-code", "codex", "gemini-cli", "kimi-code"][index % 4]
    }
}
