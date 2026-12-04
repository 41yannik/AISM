import Foundation
import DomainCore

/// Memoises the board's "Fenster" label per session.
///
/// `HostWindowLabel.make` walks the session's process tree and asks libproc for
/// each PID's executable path. That is a syscall per PID per session, and the
/// panel projects rows once a second while it is open, whether or not the board
/// is even showing. `5e9c86a` took exactly this class of work off that timer
/// once already (48 % of a core down to 0.5 %) after four provider config files
/// were being parsed every second for values that almost never change. A host
/// label changes even less often: only when the session's process tree, its
/// host program or its TTY changes.
///
/// Counters are public for the same reason `SessionAggregationCache` exposes
/// them: a cache whose hit rate quietly collapses is a regression nobody would
/// otherwise see.
public final class HostWindowLabelCache {
    private struct Entry {
        let hostProgram: String?
        let tty: String?
        let processTree: [Int32]
        let label: String

        func matches(_ session: EffectiveSession) -> Bool {
            hostProgram == session.hostProgram
                && tty == session.tty
                && processTree == session.processTree
        }
    }

    private var entries: [String: Entry] = [:]

    public private(set) var hits = 0
    public private(set) var misses = 0

    public init() {}

    /// Labels for exactly these sessions, keyed by storage key.
    ///
    /// Sessions absent from the argument are forgotten, so the map cannot grow
    /// past what is on screen.
    public func labels(for sessions: [EffectiveSession]) -> [String: String] {
        var result: [String: String] = [:]
        var retained: [String: Entry] = [:]
        result.reserveCapacity(sessions.count)
        retained.reserveCapacity(sessions.count)

        for session in sessions {
            let key = session.key.storageKey
            if let cached = entries[key], cached.matches(session) {
                hits += 1
                result[key] = cached.label
                retained[key] = cached
                continue
            }
            misses += 1
            let label = HostWindowLabel.make(
                hostProgram: session.hostProgram,
                tty: session.tty,
                processTree: session.processTree)
            let entry = Entry(
                hostProgram: session.hostProgram,
                tty: session.tty,
                processTree: session.processTree,
                label: label)
            result[key] = label
            retained[key] = entry
        }

        entries = retained
        return result
    }

    /// Drops the memo. Nothing outside the session itself changes what a label
    /// would say today; this exists so a future caller has an honest way out
    /// instead of a stale read.
    public func invalidate() {
        entries.removeAll()
    }

    public var hitRate: Double {
        let total = hits + misses
        return total == 0 ? 0 : Double(hits) / Double(total)
    }
}
