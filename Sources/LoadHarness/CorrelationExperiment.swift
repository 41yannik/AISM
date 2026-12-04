import Foundation
import DomainCore
import CorrelationCore
import AdapterCore

/// Measures the correlation pass: for every visible session, score every open
/// window and decide which one it belongs to.
///
/// This runs on a five-second timer for as long as the app is open, and it is
/// the one query whose cost is the PRODUCT of two counts rather than the sum:
/// sessions times windows. It had never been timed.
public enum CorrelationExperiment {

    public struct Result: Sendable, Codable {
        public var sessions: Int
        public var windows: Int
        public var micros: Int64
        /// Of which: the per-session candidate enrichment, which is the part
        /// that is O(sessions x windows) purely because of where it sits.
        public var enrichMicros: Int64 = 0
        /// Cost of one session-window pair. Flat across shapes means the pass
        /// is doing the work it has to and no more.
        public var microsPerPair: Double {
            let pairs = sessions * windows
            return pairs > 0 ? Double(micros) / Double(pairs) : 0
        }
    }

    /// One full pass, exactly as `WindowResolutionService` runs it: enrich the
    /// candidate list per session, then score.
    public static func measure(sessions: Int, windows: Int, repetitions: Int = 5) -> Result {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let host = HostDescriptor(
            profile: HostCatalog.vsCode,
            bundleID: "com.microsoft.VSCode",
            detectedVersion: "1.130.0")
        var built: [BuiltCandidate] = []
        built.reserveCapacity(windows)
        for index in 0..<windows {
            let workspace: String = "/load/workspace-\(index % 17)"
            let project: String = "workspace-\(index % 17)"
            let facts = RawWindowFacts(
                pid: Int32(1000 + index),
                processStartTimeMicros: Int64(index),
                windowToken: WindowToken(rawValue: "w\(index)"),
                title: nil,
                workspacePath: workspace,
                projectName: project,
                isFocused: index == 0)
            built.append(WindowCandidateBuilder.build(facts, host: host, now: now))
        }
        let contexts: [SessionCorrelationInput] = (0..<sessions).map { (index: Int) -> SessionCorrelationInput in
            let workspace: String = "/load/workspace-\(index % 17)"
            let sessionID: String = "load-\(index)"
            let sessionPID: Int32 = Int32(5000 + index)
            let windowPID: Int32 = Int32(1000 + (index % max(1, windows)))
            let start: Int64 = Int64(index)
            let key = SessionKey(provider: "claude-code", providerSessionID: sessionID)
            let process = ProcessIdentity(pid: sessionPID, startTimeMicros: start)
            let tree: [Int32] = [windowPID, sessionPID]
            return SessionCorrelationInput(
                identity: SessionIdentity(key: key, process: process),
                cwd: workspace,
                workspaceRoot: workspace,
                processTree: tree)
        }

        var best = Int64.max
        for _ in 0..<max(1, repetitions) {
            let started = DispatchTime.now()
            var sink = 0
            for context in contexts {
                let enriched = WindowCandidateBuilder.enrich(
                    built,
                    sessionProcess: context.identity.process,
                    sessionProcessTree: context.processTree)
                var input = CorrelationInput(
                    session: context.identity,
                    cwd: context.cwd,
                    tty: nil,
                    candidates: enriched,
                    now: now)
                input.workspaceRoot = context.workspaceRoot
                if case .unique = CorrelationScorer.resolve(input) { sink += 1 }
            }
            best = min(best, LoadRunner.micros(since: started))
            precondition(sink >= 0)
        }
        // The enrichment alone, to say how much of the pass is the scorer
        // doing necessary work and how much is copying the candidate list once
        // per session.
        var enrichBest = Int64.max
        for _ in 0..<max(1, repetitions) {
            let started = DispatchTime.now()
            var count = 0
            for context in contexts {
                count &+=
                    WindowCandidateBuilder.enrich(
                        built,
                        sessionProcess: context.identity.process,
                        sessionProcessTree: context.processTree
                    ).count
            }
            enrichBest = min(enrichBest, LoadRunner.micros(since: started))
            precondition(count >= 0)
        }
        return Result(
            sessions: sessions, windows: windows, micros: best,
            enrichMicros: enrichBest)
    }

    /// The service's own input shape, kept local so the harness does not need
    /// to depend on the app layer to measure a pure function.
    struct SessionCorrelationInput {
        var identity: SessionIdentity
        var cwd: String?
        var workspaceRoot: String?
        var processTree: [Int32]
    }

    public static func report() -> String {
        var lines = [
            "## Korrelation: Sessions × Fenster, ein Durchgang", "",
            "| Sessions | Fenster | µs | davon enrich µs | µs je Paar |",
            "|---:|---:|---:|---:|---:|",
        ]
        for (sessions, windows) in [(5, 10), (10, 20), (25, 40), (50, 60), (200, 100)] {
            let result = measure(sessions: sessions, windows: windows)
            lines.append(
                "| \(result.sessions) | \(result.windows) | \(result.micros) "
                    + "| \(result.enrichMicros) "
                    + "| \(String(format: "%.2f", result.microsPerPair)) |")
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
