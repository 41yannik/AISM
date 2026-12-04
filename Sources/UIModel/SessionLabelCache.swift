import Foundation
import DomainCore

/// Supplies allowlisted session display labels for visible rows.
///
/// UIModel stays free of filesystem and SessionSourceKit; AppCore (or a test
/// double) implements resolution and injects the map into the projection path.
public protocol SessionLabelProviding: AnyObject {
    /// Labels for exactly these sessions, keyed by `SessionKey.storageKey`.
    /// Missing keys mean "no title" (omit Chat line). Values must already be
    /// sanitized display text.
    func labels(for sessions: [EffectiveSession]) -> [String: String]
}

/// Memoises projected chat / thread labels per session.
///
/// Resolution may open provider files (Claude transcript tail, Grok summary,
/// Codex index). The panel projects once a second while open, so the caller
/// wraps its resolve closure here and only pays I/O when the session path or
/// observation stamp changes. Sessions absent from the argument are forgotten
/// so the map cannot grow past what is on screen.
public final class SessionLabelCache {
    private struct Entry {
        let cwd: String
        let workspaceRoot: String?
        let lastObservedAt: Date
        /// `nil` means resolved and absent (do not re-hit the filesystem until
        /// the fingerprint changes).
        let text: String?

        func matches(_ session: EffectiveSession) -> Bool {
            cwd == session.cwd
                && workspaceRoot == session.workspaceRoot
                && lastObservedAt == session.lastObservedAt
        }
    }

    private var entries: [String: Entry] = [:]

    public private(set) var hits = 0
    public private(set) var misses = 0

    public init() {}

    /// Labels for exactly these sessions, keyed by storage key.
    ///
    /// `resolve` runs only on cache miss. Empty and whitespace-only results are
    /// stored as missing (not present in the returned map).
    public func labels(
        for sessions: [EffectiveSession],
        resolve: (EffectiveSession) -> String?
    ) -> [String: String] {
        var result: [String: String] = [:]
        var retained: [String: Entry] = [:]
        result.reserveCapacity(sessions.count)
        retained.reserveCapacity(sessions.count)

        for session in sessions {
            let key = session.key.storageKey
            if let cached = entries[key], cached.matches(session) {
                hits += 1
                if let text = cached.text {
                    result[key] = text
                }
                retained[key] = cached
                continue
            }
            misses += 1
            let raw = resolve(session)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let text = (raw?.isEmpty == false) ? raw : nil
            let entry = Entry(
                cwd: session.cwd,
                workspaceRoot: session.workspaceRoot,
                lastObservedAt: session.lastObservedAt,
                text: text)
            if let text {
                result[key] = text
            }
            retained[key] = entry
        }

        entries = retained
        return result
    }

    /// Drops the memo so the next tick re-reads provider files.
    public func invalidate() {
        entries.removeAll()
    }

    public var hitRate: Double {
        let total = hits + misses
        return total == 0 ? 0 : Double(hits) / Double(total)
    }
}
