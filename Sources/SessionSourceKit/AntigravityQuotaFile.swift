import Darwin
import DomainCore
import Foundation

/// Numbers-only account quota snapshot written by the Antigravity CLI
/// status-line bridge and read by `AntigravityLocalSource`.
public struct AntigravityQuotaSnapshot: Codable, Equatable, Sendable {
    public enum PlanTier: String, Codable, Equatable, Sendable, CaseIterable {
        case free = "Free"
        case pro = "Pro"
        case ultra = "Ultra"
        case team = "Team"
        case enterprise = "Enterprise"

        public init?(planString: String?) {
            guard let raw = planString?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty
            else { return nil }
            switch raw.lowercased() {
            case "free": self = .free
            case "pro": self = .pro
            case "ultra": self = .ultra
            case "team": self = .team
            case "enterprise": self = .enterprise
            default: return nil
            }
        }
    }

    public struct Window: Codable, Equatable, Sendable {
        public var minutes: Int
        public var usedPercent: Double
        public var resetsAt: Int?

        public init(minutes: Int, usedPercent: Double, resetsAt: Int?) {
            self.minutes = minutes
            self.usedPercent = usedPercent
            self.resetsAt = resetsAt
        }
    }

    public static let currentVersion = 1

    public var version: Int
    public var observedAt: Double
    public var planTier: PlanTier?
    public var windows: [Window]

    public init(
        version: Int = AntigravityQuotaSnapshot.currentVersion,
        observedAt: Double,
        planTier: PlanTier? = nil,
        windows: [Window]
    ) {
        self.version = version
        self.observedAt = observedAt
        self.planTier = planTier
        self.windows = windows
    }

    public var observedDate: Date { Date(timeIntervalSince1970: observedAt) }
}

/// Structural per-session token counters captured from Antigravity's
/// status-line JSON. Carries numbers, session id, optional cwd, and an optional
/// bounded model id; never prompts, answers, or titles.
public struct AntigravitySessionTokenEntry: Codable, Equatable, Sendable {
    public var observedAt: Double
    public var cwd: String?
    public var modelID: String?
    public var inputTokens: Int
    public var outputTokens: Int
    public var cacheReadTokens: Int
    public var cacheWriteTokens: Int

    public init(
        observedAt: Double,
        cwd: String? = nil,
        modelID: String? = nil,
        inputTokens: Int,
        outputTokens: Int,
        cacheReadTokens: Int = 0,
        cacheWriteTokens: Int = 0
    ) {
        self.observedAt = observedAt
        self.cwd = cwd
        self.modelID = modelID
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheReadTokens = cacheReadTokens
        self.cacheWriteTokens = cacheWriteTokens
    }

    public var observedDate: Date { Date(timeIntervalSince1970: observedAt) }

    public var totals: UsageTokenTotals {
        UsageTokenTotals(
            inputTokens: inputTokens,
            outputTokens: outputTokens,
            cacheReadTokens: cacheReadTokens,
            cacheWriteTokens: cacheWriteTokens)
    }
}

public struct AntigravitySessionTokenStore: Codable, Equatable, Sendable {
    public static let currentVersion = 1
    public static let maxEntries = 32

    public var version: Int
    public var sessions: [String: AntigravitySessionTokenEntry]

    public init(
        version: Int = AntigravitySessionTokenStore.currentVersion,
        sessions: [String: AntigravitySessionTokenEntry] = [:]
    ) {
        self.version = version
        self.sessions = sessions
    }
}

public enum AntigravityQuotaFile {
    public static let maxBytes = 8 * 1024
    public static let maxSessionStoreBytes = 32 * 1024
    public static let relativePath = ".config/ai-session-monitor/quota/antigravity.json"
    public static let sessionUsageRelativePath =
        ".config/ai-session-monitor/quota/antigravity-sessions.json"

    static let maxModelKeyLength = 128

    public static func url(home: URL) -> URL {
        home.appendingPathComponent(relativePath)
    }

    public static func sessionUsageURL(home: URL) -> URL {
        home.appendingPathComponent(sessionUsageRelativePath)
    }

    /// Reads `quota.<bucket>.remaining_fraction`, `reset_time`, and allowlisted
    /// `plan_tier` from Antigravity's status-line JSON. Fails closed on
    /// malformed numbers, booleans, or unparseable reset timestamps.
    public static func snapshot(
        fromStatusLineJSON object: [String: Any],
        now: Date
    ) -> AntigravityQuotaSnapshot? {
        let planTier = AntigravityQuotaSnapshot.PlanTier(planString: object["plan_tier"] as? String)
        var byMinutes: [Int: AntigravityQuotaSnapshot.Window] = [:]
        if let quota = object["quota"] as? [String: Any] {
            for key in quota.keys.sorted() {
                guard let bucket = quota[key] as? [String: Any],
                    let fraction = finiteNumber(bucket["remaining_fraction"]),
                    fraction >= 0, fraction <= 1
                else { continue }
                var resetSeconds: Int?
                if let rawReset = bucket["reset_time"], !(rawReset is NSNull) {
                    guard let text = rawReset as? String,
                        let date = ClaudeUsageQuota.parseDate(text),
                        date.timeIntervalSince1970 > 0
                    else { continue }
                    resetSeconds = Int(date.timeIntervalSince1970.rounded())
                }
                let minutes = bucketMinutes(
                    key: key, bucket: bucket,
                    resetAt: resetSeconds.map { Date(timeIntervalSince1970: Double($0)) },
                    now: now)
                guard minutes > 0 else { continue }
                let usedPercent = max(0, min(100, (1.0 - fraction) * 100.0))
                let candidate = AntigravityQuotaSnapshot.Window(
                    minutes: minutes, usedPercent: usedPercent, resetsAt: resetSeconds)
                if let existing = byMinutes[minutes] {
                    if candidate.usedPercent > existing.usedPercent {
                        byMinutes[minutes] = candidate
                    }
                } else {
                    byMinutes[minutes] = candidate
                }
            }
        }
        let windows = Array(
            byMinutes.values
                .sorted { $0.minutes < $1.minutes }
                .prefix(UsageLedger.maxWindowsPerSession))
        guard !windows.isEmpty || planTier != nil else { return nil }
        return AntigravityQuotaSnapshot(
            observedAt: now.timeIntervalSince1970,
            planTier: planTier,
            windows: windows)
    }

    /// Reads structural session token counters (`context_window` and
    /// `current_usage`) alongside `session_id` and `cwd`.
    public static func sessionTokenEntry(
        fromStatusLineJSON object: [String: Any],
        now: Date
    ) -> (sessionID: String, entry: AntigravitySessionTokenEntry)? {
        guard let sessionID = object["session_id"] as? String,
            GrokLocalSource.isSafeSessionID(sessionID)
        else { return nil }
        guard let context = object["context_window"] as? [String: Any] else { return nil }
        let currentUsage = context["current_usage"] as? [String: Any]
        let input =
            nonNegativeInt(context["total_input_tokens"])
            ?? nonNegativeInt(currentUsage?["input_tokens"])
            ?? 0
        let output =
            nonNegativeInt(context["total_output_tokens"])
            ?? nonNegativeInt(currentUsage?["output_tokens"])
            ?? 0
        let cacheRead = nonNegativeInt(currentUsage?["cache_read_input_tokens"]) ?? 0
        let cacheWrite = nonNegativeInt(currentUsage?["cache_creation_input_tokens"]) ?? 0
        let totals = UsageTokenTotals(
            inputTokens: input, outputTokens: output,
            cacheReadTokens: cacheRead, cacheWriteTokens: cacheWrite)
        guard !totals.isEmpty, totals.isPlausible else { return nil }
        let rawCWD = (object["cwd"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cwd = (rawCWD?.hasPrefix("/") == true && rawCWD != "/") ? rawCWD : nil
        let rawModel = (object["model"] as? [String: Any])?["id"] as? String
        let modelID = rawModel.flatMap { value -> String? in
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= maxModelKeyLength else { return nil }
            return trimmed
        }
        return (
            sessionID,
            AntigravitySessionTokenEntry(
                observedAt: now.timeIntervalSince1970,
                cwd: cwd,
                modelID: modelID,
                inputTokens: input,
                outputTokens: output,
                cacheReadTokens: cacheRead,
                cacheWriteTokens: cacheWrite)
        )
    }

    public static func encode(_ snapshot: AntigravityQuotaSnapshot) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(snapshot)
    }

    public static func decode(_ data: Data) -> AntigravityQuotaSnapshot? {
        guard data.count <= maxBytes,
            let snapshot = try? JSONDecoder().decode(AntigravityQuotaSnapshot.self, from: data),
            snapshot.version == AntigravityQuotaSnapshot.currentVersion,
            snapshot.observedAt.isFinite, snapshot.observedAt > 0
        else { return nil }
        return snapshot
    }

    public static func decodeSessionStore(_ data: Data) -> AntigravitySessionTokenStore? {
        guard data.count <= maxSessionStoreBytes,
            let store = try? JSONDecoder().decode(AntigravitySessionTokenStore.self, from: data),
            store.version == AntigravitySessionTokenStore.currentVersion
        else { return nil }
        return store
    }

    public static func usageWindows(
        from snapshot: AntigravityQuotaSnapshot,
        now: Date = Date()
    ) -> [UsageWindow] {
        guard snapshot.observedDate <= now.addingTimeInterval(QuotaClock.futureTolerance) else {
            return []
        }
        var seen = Set<Int>()
        var windows: [UsageWindow] = []
        for window in snapshot.windows {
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

    /// Writes `snapshot` atomically with `0600` permissions set on the open
    /// descriptor before the first byte is written.
    public static func write(_ snapshot: AntigravityQuotaSnapshot, to url: URL) throws {
        try writeOwnerOnly(try encode(snapshot), to: url)
    }

    /// Updates the bounded per-session token snapshot file with owner-only
    /// descriptor permissions before writing.
    public static func recordSessionTokens(
        fromStatusLineJSON object: [String: Any],
        to url: URL,
        fileSystem: LocalFileSystem = .live,
        now: Date = Date()
    ) throws {
        guard let (sessionID, entry) = sessionTokenEntry(fromStatusLineJSON: object, now: now)
        else { return }
        var store =
            fileSystem.readSmallFile(url, maxSessionStoreBytes)
            .flatMap(decodeSessionStore)
            ?? AntigravitySessionTokenStore()
        store.sessions[sessionID] = entry
        if store.sessions.count > AntigravitySessionTokenStore.maxEntries {
            let kept = store.sessions
                .sorted { lhs, rhs in
                    if lhs.value.observedAt != rhs.value.observedAt {
                        return lhs.value.observedAt > rhs.value.observedAt
                    }
                    return lhs.key < rhs.key
                }
                .prefix(AntigravitySessionTokenStore.maxEntries)
            store.sessions = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try writeOwnerOnly(try encoder.encode(store), to: url)
    }

    /// Creates a sibling temp file with `open(..., O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW, 0o600)`,
    /// calls `fchmod(fd, 0o600)` before writing bytes, then renames into place.
    static func writeOwnerOnly(_ data: Data, to url: URL) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        var directoryInfo = stat()
        if Darwin.lstat(directory.path, &directoryInfo) == 0,
            (directoryInfo.st_mode & S_IFMT) == S_IFDIR
        {
            _ = Darwin.chmod(directory.path, 0o700)
        }

        let tempURL = directory.appendingPathComponent(
            ".\(url.lastPathComponent).tmp-\(UUID().uuidString)")
        let fd = Darwin.open(
            tempURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        var closed = false
        func cleanupFailure() {
            if !closed {
                _ = Darwin.close(fd)
                closed = true
            }
            _ = Darwin.unlink(tempURL.path)
        }
        guard Darwin.fchmod(fd, 0o600) == 0 else {
            let code = Int(errno)
            cleanupFailure()
            throw NSError(domain: NSPOSIXErrorDomain, code: code)
        }
        let wroteAll = data.withUnsafeBytes { rawBuffer -> Bool in
            guard let base = rawBuffer.baseAddress else { return true }
            var offset = 0
            while offset < rawBuffer.count {
                let written = Darwin.write(fd, base + offset, rawBuffer.count - offset)
                if written > 0 {
                    offset += written
                } else if written < 0, errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
        guard wroteAll else {
            let code = Int(errno)
            cleanupFailure()
            throw NSError(domain: NSPOSIXErrorDomain, code: code)
        }
        let closeResult = Darwin.close(fd)
        closed = true
        guard closeResult == 0 else {
            let code = Int(errno)
            _ = Darwin.unlink(tempURL.path)
            throw NSError(domain: NSPOSIXErrorDomain, code: code)
        }
        guard Darwin.rename(tempURL.path, url.path) == 0 else {
            let code = Int(errno)
            _ = Darwin.unlink(tempURL.path)
            throw NSError(domain: NSPOSIXErrorDomain, code: code)
        }
    }

    // MARK: Helpers

    private static func bucketMinutes(
        key: String, bucket: [String: Any], resetAt: Date?, now: Date
    ) -> Int {
        if let explicit = nonNegativeInt(bucket["window_minutes"])
            ?? nonNegativeInt(bucket["duration_minutes"]),
            explicit > 0
        {
            return explicit
        }
        // Since agy 1.5 the ids name group and length (`gemini-weekly`, `3p-5h`).
        let name = key.lowercased()
        if name.hasSuffix("-weekly") { return 10_080 }
        if name.hasSuffix("-5h") { return 300 }
        switch name {
        case "hourly", "1h", "hour":
            return 60
        case "five_hour", "5h", "5_hour", "short", "session":
            return 300
        case "daily", "1d", "24h", "day":
            return 1_440
        case "seven_day", "7d", "7_day", "weekly", "week":
            return 10_080
        case "monthly", "30d", "month":
            return 43_200
        default:
            // A model-family bucket (for example `claude`, `gemini_pro`) states
            // no window length. Inventing one would present a guess as exact,
            // so the length comes only from the stated reset time: the nearest
            // known period that contains the remaining time. No reset time, an
            // elapsed one, or one beyond a month gives no window at all.
            guard let resetAt else { return 0 }
            let remaining = resetAt.timeIntervalSince(now) / 60
            switch remaining {
            case ..<0: return 0
            case ...300: return 300
            case ...1_440: return 1_440
            case ...10_080: return 10_080
            case ...43_200: return 43_200
            default: return 0
            }
        }
    }

    private static func finiteNumber(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber,
            CFGetTypeID(number) != CFBooleanGetTypeID()
        else { return nil }
        let double = number.doubleValue
        return double.isFinite ? double : nil
    }

    private static func nonNegativeInt(_ value: Any?) -> Int? {
        guard let double = finiteNumber(value),
            double >= 0, double == double.rounded(),
            double <= Double(UsageTokenTotals.plausibleCounterMaximum)
        else { return nil }
        return Int(double)
    }
}
