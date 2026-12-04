import Foundation
import DomainCore

/// What the Claude Code status-line bridge hands to the usage scan: numbers
/// only. The bridge reads Claude Code's status-line JSON and keeps exactly the
/// subscription windows; no model name, no session id and no text of any kind
/// enters this file, so it can never carry a prompt or a title by accident.
public struct ClaudeQuotaSnapshot: Codable, Equatable, Sendable {
    public struct Window: Codable, Equatable, Sendable {
        /// Window length in minutes (300 = five hours, 10 080 = seven days).
        public var minutes: Int
        /// `used_percentage` exactly as Claude Code reported it.
        public var usedPercent: Double
        /// `resets_at` in epoch seconds, as reported; nil when absent.
        public var resetsAt: Int?

        public init(minutes: Int, usedPercent: Double, resetsAt: Int?) {
            self.minutes = minutes
            self.usedPercent = usedPercent
            self.resetsAt = resetsAt
        }
    }

    public static let currentVersion = 1

    public var version: Int
    /// Epoch seconds of the status-line update that carried the windows.
    public var observedAt: Double
    public var windows: [Window]

    public init(
        version: Int = ClaudeQuotaSnapshot.currentVersion,
        observedAt: Double, windows: [Window]
    ) {
        self.version = version
        self.observedAt = observedAt
        self.windows = windows
    }

    public var observedDate: Date { Date(timeIntervalSince1970: observedAt) }
}

/// The one local file the bridge writes and the usage scan reads.
public enum ClaudeQuotaFile {
    /// A snapshot is well under a kilobyte; anything larger is not ours.
    public static let maxBytes = 4 * 1024
    public static let relativePath = ".config/ai-session-monitor/quota/claude-code.json"

    /// The windows Claude Code documents for Pro/Max accounts. `spend_limit`
    /// is a gateway figure that can exceed 100 and is not a subscription
    /// window; it stays unread.
    static let documentedWindows: [(key: String, minutes: Int)] = [
        ("five_hour", 300),
        ("seven_day", 10_080),
    ]

    public static func url(home: URL) -> URL {
        home.appendingPathComponent(relativePath)
    }

    /// Reads only `rate_limits.five_hour` and `rate_limits.seven_day` from the
    /// status-line JSON. Nil when no window is present, so the bridge writes
    /// nothing for API accounts and the previous snapshot stays untouched.
    public static func snapshot(
        fromStatusLineJSON object: [String: Any],
        now: Date
    ) -> ClaudeQuotaSnapshot? {
        guard let limits = object["rate_limits"] as? [String: Any] else { return nil }
        var windows: [ClaudeQuotaSnapshot.Window] = []
        for (key, minutes) in documentedWindows {
            // A JSON boolean is an NSNumber too, but it is not a percentage;
            // reading `true` as 1 % would be a guessed number (core rule 1).
            guard let window = limits[key] as? [String: Any],
                let used = window["used_percentage"] as? NSNumber,
                CFGetTypeID(used) != CFBooleanGetTypeID(),
                used.doubleValue.isFinite
            else { continue }
            // A reset the status line sent but AISM cannot read as a positive
            // whole epoch second is not "no reset": it drops this one window,
            // so the expired-window guard is never bypassed. The other window
            // is still read. The `get_usage` reader in `ClaudeUsageQuota` is
            // stricter and voids its whole answer on one unreadable window;
            // both fail closed. Absent or null stays unknown.
            var reset: Int?
            if let raw = window["resets_at"], !(raw is NSNull) {
                guard let seconds = raw as? NSNumber,
                    CFGetTypeID(seconds) != CFBooleanGetTypeID(),
                    seconds.doubleValue.isFinite, seconds.doubleValue.rounded() == seconds.doubleValue,
                    seconds.doubleValue > 0, seconds.doubleValue < 1e15
                else { continue }
                reset = Int(seconds.doubleValue)
            }
            windows.append(
                ClaudeQuotaSnapshot.Window(
                    minutes: minutes, usedPercent: used.doubleValue, resetsAt: reset))
        }
        guard !windows.isEmpty else { return nil }
        return ClaudeQuotaSnapshot(observedAt: now.timeIntervalSince1970, windows: windows)
    }

    public static func encode(_ snapshot: ClaudeQuotaSnapshot) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(snapshot)
    }

    /// Strict: wrong version, oversize payload or a non-numeric field yields
    /// nil rather than a partial snapshot.
    public static func decode(_ data: Data) -> ClaudeQuotaSnapshot? {
        guard data.count <= maxBytes,
            let snapshot = try? JSONDecoder().decode(ClaudeQuotaSnapshot.self, from: data),
            snapshot.version == ClaudeQuotaSnapshot.currentVersion,
            snapshot.observedAt.isFinite, snapshot.observedAt > 0
        else { return nil }
        return snapshot
    }

    /// Fail-closed conversion: a window outside its sane range is dropped by
    /// `UsageWindow`, never displayed.
    public static func usageWindows(from snapshot: ClaudeQuotaSnapshot) -> [UsageWindow] {
        var seen = Set<Int>()
        var windows: [UsageWindow] = []
        for window in snapshot.windows {
            // Validate first: an invalid entry must not shadow a valid one
            // for the same window length.
            guard
                let valid = UsageWindow(
                    validatedPercent: window.usedPercent,
                    windowMinutes: window.minutes,
                    resetsAtEpochSeconds: window.resetsAt),
                seen.insert(valid.windowMinutes).inserted
            else { continue }
            windows.append(valid)
        }
        return Array(
            windows
                .sorted { $0.windowMinutes < $1.windowMinutes }
                .prefix(UsageLedger.maxWindowsPerSession))
    }

    /// Atomic replace inside a user-only directory. After a successful write,
    /// stale leftovers of interrupted earlier writes are removed.
    public static func write(_ snapshot: ClaudeQuotaSnapshot, to url: URL, now: Date = Date()) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        try encode(snapshot).write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        removeStaleAtomicLeftovers(of: url, now: now)
    }

    /// An `.atomic` write goes through a Foundation temp file named
    /// `<name>.sb-<id>-<random>` next to the target; a bridge process killed
    /// mid-write leaves it behind empty. Removes only regular, zero-byte files
    /// with exactly that prefix that are older than `staleLeftoverAge`, so an
    /// in-flight write of a concurrent bridge is never touched. Never throws.
    static let staleLeftoverAge: TimeInterval = 3_600

    /// Only the default file name is cleaned up: a custom `--quota-file`
    /// target may share its directory with files that are not ours.
    static let leftoverPrefix = "claude-code.json.sb-"

    static func removeStaleAtomicLeftovers(of url: URL, now: Date) {
        guard url.lastPathComponent == "claude-code.json" else { return }
        let manager = FileManager.default
        let prefix = leftoverPrefix
        let directory = url.deletingLastPathComponent()
        guard let names = try? manager.contentsOfDirectory(atPath: directory.path) else { return }
        for name in names where name.hasPrefix(prefix) {
            let path = directory.appendingPathComponent(name).path
            // attributesOfItem does not follow a symlink: a link reports
            // .typeSymbolicLink and is left alone, as is its target.
            guard let attributes = try? manager.attributesOfItem(atPath: path),
                attributes[.type] as? FileAttributeType == .typeRegular,
                (attributes[.size] as? NSNumber)?.int64Value == 0,
                let modified = attributes[.modificationDate] as? Date,
                modified < now.addingTimeInterval(-staleLeftoverAge)
            else { continue }
            try? manager.removeItem(atPath: path)
        }
    }
}
