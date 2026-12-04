import Foundation
import SessionStoreKit

/// Which quarantined state files `aism status` should still warn about.
///
/// A quarantine means suspected data loss, so it must be said out loud. But it
/// was said unconditionally for every quarantine file that had ever been
/// written, on every single invocation, forever. A warning that never stops is
/// a warning the user learns to skip, which is worse than none: the next real
/// incident then reads as the same old noise.
///
/// The window is the session retention window. Sessions themselves are gone
/// after a day, so a quarantine older than that cannot be hiding anything the
/// current list should have shown. The file is never deleted; only the alarm
/// expires.
enum StatusRecovery {

    static let reportingWindow: TimeInterval = SessionStore.closedRetention

    static func quarantineNamesToReport(
        stateURL: URL,
        now: Date,
        contentsOfDirectory: (String) -> [String]? = {
            try? FileManager.default.contentsOfDirectory(atPath: $0)
        },
        modificationDate: (String) -> Date? = { path in
            (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
        }
    ) -> [String] {
        let directory = stateURL.deletingLastPathComponent().path
        let stem = stateURL.deletingPathExtension().lastPathComponent
        // "corrupt-" quarantines the whole file (empty restart); "repaired-"
        // backs up a file some of whose sessions were dropped, the rest kept;
        // "newer-schema-" preserves a file this build cannot read (empty
        // restart too). All three mean the list below may be missing
        // sessions, so all three get the same warning window.
        let prefixes = ["\(stem).corrupt-", "\(stem).repaired-", "\(stem).newer-schema-"]
        let siblings = contentsOfDirectory(directory) ?? []
        return siblings.sorted().filter { name in
            guard prefixes.contains(where: { name.hasPrefix($0) }) else { return false }
            // Unreadable timestamp: report it. Staying silent about a file we
            // cannot date would be the one failure mode worth avoiding.
            guard let modified = modificationDate("\(directory)/\(name)") else { return true }
            return now.timeIntervalSince(modified) <= reportingWindow
        }
    }
}
