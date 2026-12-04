import Foundation
import DomainCore

/// The kernel process generation that Grok's readable roster last attributed
/// to each session, kept for one process lifetime (B7, removed-entry leg).
///
/// When Grok removes an entry from `active_sessions.json`, the roster no longer
/// says which process owned it. This memory still knows: the PID the roster
/// listed and the kernel start time that PID had while it was listed. A removed
/// entry is reported gone only when that exact generation no longer runs
/// (no process with the PID, or a different start time after PID reuse). A
/// removal while the generation still runs (`/new`, `/resume`, a concurrent
/// writer dropping a line) is no kernel evidence and is never reported.
///
/// Bookkeeping only, never persisted. A removed entry is kept for `retention`
/// so the scanner's roster-missing grace can see it; after that, or past
/// `maxEntries`, it is forgotten and the record keeps the 4 h unverifiable
/// clock, which is the conservative fallback.
final class GrokRosterProcessMemory: @unchecked Sendable {
    static let maxEntries = 128
    /// Must exceed `LocalSourcePolicy.rosterMissingToStale` (60 s) plus scan
    /// jitter. Not a liveness clock: expiry only withdraws kernel evidence.
    static let retention: TimeInterval = 10 * 60

    private struct Entry {
        var process: ProcessIdentity
        var lastListedAt: Date
    }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]

    /// - Parameters:
    ///   - listed: running roster entries examined this scan, by session id,
    ///     with the kernel generation observed for their PID.
    ///   - rosterIDs: every session id the readable roster lists, examined or
    ///     not. An id past the adapter's cap is still listed, not removed.
    ///   - startTime: current kernel start time of a PID, nil when not running.
    /// - Returns: removed session ids whose recorded generation is gone.
    func update(
        listed: [String: ProcessIdentity], rosterIDs: Set<String>, now: Date,
        startTime: (Int32) -> Int64?
    ) -> Set<String> {
        lock.lock()
        defer { lock.unlock() }
        for (id, process) in listed {
            entries[id] = Entry(process: process, lastListedAt: now)
        }
        var gone = Set<String>()
        for (id, entry) in entries where !rosterIDs.contains(id) {
            if now.timeIntervalSince(entry.lastListedAt) > Self.retention {
                entries[id] = nil
                continue
            }
            if startTime(entry.process.pid) != entry.process.startTimeMicros {
                gone.insert(id)
            }
        }
        if entries.count > Self.maxEntries {
            let oldest = entries.sorted {
                ($0.value.lastListedAt, $0.key) < ($1.value.lastListedAt, $1.key)
            }
            for (id, _) in oldest.prefix(entries.count - Self.maxEntries) {
                entries[id] = nil
                gone.remove(id)
            }
        }
        return gone
    }
}
