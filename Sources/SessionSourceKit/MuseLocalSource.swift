import Darwin
import DomainCore
import Foundation

/// Reads Muse Code's session list via `muse sessions --json` using
/// `QuotaChildProcess` (bounded timeout, own process group, `MUSE_NO_AUTO_UPDATE=1`,
/// `HOME` pinned to the configured provider home).
///
/// Only structural identifiers and timestamps are decoded; side chats carrying
/// `sideOf != nil` are suppressed from the top-level roster and reported via
/// `excludedSessions`.
public final class MuseLocalSource: LocalSessionSource, @unchecked Sendable {

    public let providerID = "muse-code"
    public var verification: SourceVerification { .pathsVerifiedOnly }

    static let maxSessions = 64
    public static let defaultLivenessWindow: TimeInterval = 15 * 60
    public static let defaultTimeout: TimeInterval = 4
    public static let defaultCacheLifetime: TimeInterval = 30

    private let lock = NSLock()
    private let home: URL
    private let livenessWindow: TimeInterval
    private let cacheLifetime: TimeInterval
    private let timeout: TimeInterval
    private let executableResolver: @Sendable (URL) -> String?
    private let commandRunner: @Sendable (String, [String], [String: String], TimeInterval) -> Data?
    private var cachedAt = Date.distantPast
    private var cachedResult: ScanResult?

    public init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        livenessWindow: TimeInterval = MuseLocalSource.defaultLivenessWindow,
        cacheLifetime: TimeInterval = MuseLocalSource.defaultCacheLifetime,
        timeout: TimeInterval = MuseLocalSource.defaultTimeout,
        executableResolver: (@Sendable (URL) -> String?)? = nil,
        commandRunner: (@Sendable (String, [String], [String: String], TimeInterval) -> Data?)? =
            nil
    ) {
        self.home = home
        self.livenessWindow = livenessWindow
        self.cacheLifetime = cacheLifetime
        self.timeout = timeout
        self.executableResolver = executableResolver ?? Self.defaultResolveExecutable
        self.commandRunner =
            commandRunner ?? { executable, arguments, environment, timeout in
                QuotaChildProcess.runCollectingOutput(
                    executablePath: executable,
                    arguments: arguments,
                    environment: environment,
                    workingDirectory: nil,
                    timeout: timeout)
            }
    }

    public func scan(now: Date, previous: KnownFileFacts = [:]) -> ScanResult {
        lock.lock()
        let hit: ScanResult? =
            (now >= cachedAt && now.timeIntervalSince(cachedAt) < cacheLifetime)
            ? cachedResult : nil
        lock.unlock()
        if let hit { return hit }

        guard let executable = executableResolver(home) else {
            let empty = ScanResult(sessions: [], rosterReadable: false)
            lock.lock()
            cachedAt = now
            cachedResult = empty
            lock.unlock()
            return empty
        }
        let environment = Self.childEnvironment(home: home, executablePath: executable)
        guard
            let data = commandRunner(
                executable, ["sessions", "--json"], environment, timeout)
        else {
            let failed = ScanResult(sessions: [], rosterReadable: false)
            lock.lock()
            cachedAt = now
            cachedResult = failed
            lock.unlock()
            return failed
        }

        let result = Self.parse(output: data, now: now, livenessWindow: livenessWindow)
        lock.lock()
        cachedAt = now
        cachedResult = result
        lock.unlock()
        return result
    }

    static func childEnvironment(
        home: URL,
        executablePath: String? = nil,
        base: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String: String] {
        var env = base.filter { key, _ in
            !key.hasPrefix("DYLD_") && key != "NODE_OPTIONS" && key != "BASH_ENV"
        }
        if let executablePath {
            let dir = URL(fileURLWithPath: executablePath).deletingLastPathComponent().path
            env["PATH"] = "\(dir):/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        }
        env["HOME"] = home.path
        env["MUSE_NO_AUTO_UPDATE"] = "1"
        return env
    }

    /// Parses `muse sessions --json` output structurally. Fails closed when the
    /// payload is neither a JSON array nor an object carrying a `sessions` array.
    static func parse(
        output: Data,
        now: Date,
        livenessWindow: TimeInterval = MuseLocalSource.defaultLivenessWindow
    ) -> ScanResult {
        guard output.count <= QuotaChildProcess.maxOutputBytes,
            let raw = try? JSONSerialization.jsonObject(with: output)
        else {
            return ScanResult(sessions: [], rosterReadable: false)
        }
        let records: [[String: Any]]
        if let array = raw as? [[String: Any]] {
            records = array
        } else if let object = raw as? [String: Any],
            let array = object["sessions"] as? [[String: Any]]
        {
            records = array
        } else {
            return ScanResult(sessions: [], rosterReadable: false)
        }

        var diagnostics = SourceDiagnostics(rosterEntries: records.count)
        var excluded = Set<SessionKey>()
        var sessions: [ObservedSession] = []

        for record in records {
            guard let id = firstString(in: record, keys: ["id", "sessionId", "session_id"]),
                GrokLocalSource.isSafeSessionID(id)
            else {
                diagnostics.linesUnparsable += 1
                continue
            }
            let key = SessionKey(provider: "muse-code", providerSessionID: id)
            if let sideOf = firstString(in: record, keys: ["sideOf", "side_of"]), !sideOf.isEmpty {
                excluded.insert(key)
                diagnostics.subagentsExcluded += 1
                continue
            }
            if let archived = record["archived"] as? NSNumber,
                CFGetTypeID(archived) == CFBooleanGetTypeID(),
                archived.boolValue
            {
                continue
            }
            let rawStatus = firstString(in: record, keys: ["status", "state"])?.lowercased()
            if rawStatus == "archived" || rawStatus == "closed" || rawStatus == "ended" {
                continue
            }

            let createdAt = parseDate(
                record["createdAt"] ?? record["created_at"], now: now)
            let updatedAt = parseDate(
                record["updatedAt"] ?? record["updated_at"]
                    ?? record["lastActivityAt"] ?? record["last_activity_at"],
                now: now)
            let effectiveAt = updatedAt ?? createdAt ?? now
            // A roster status such as "active" most likely says the session is
            // open, not that a model is generating (turn semantics are not
            // observed live), so it never claims a working turn and never
            // bypasses the liveness window.
            guard now.timeIntervalSince(effectiveAt) <= livenessWindow
            else { continue }

            if sessions.count >= Self.maxSessions { break }
            let cwd = validatedAbsolutePath(
                firstString(in: record, keys: ["cwd", "workDir", "workspace", "directory"]))
            sessions.append(
                ObservedSession(
                    key: key,
                    pid: nil,
                    processStartTimeMicros: nil,
                    cwd: cwd,
                    workspaceRoot: cwd,
                    startedAt: createdAt,
                    phase: .indeterminate,
                    phaseAt: min(effectiveAt, now),
                    transcriptAdvancedAt: updatedAt.map { min($0, now) },
                    transcriptSize: nil,
                    basis: .rosterOnly))
        }

        return ScanResult(
            sessions: sessions,
            excludedSessions: excluded,
            rosterReadable: true,
            diagnostics: diagnostics)
    }

    private static func firstString(in object: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let value = object[key] as? String, !value.isEmpty {
                return value
            }
        }
        return nil
    }

    private static func validatedAbsolutePath(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
            trimmed.hasPrefix("/"), trimmed != "/"
        else { return nil }
        return trimmed
    }

    private static func parseDate(_ value: Any?, now: Date) -> Date? {
        if let date = TranscriptTail.timestamp(value, now: now) {
            return date
        }
        if let date = TranscriptTail.epochMilliseconds(value, now: now) {
            return date
        }
        if let number = value as? NSNumber,
            CFGetTypeID(number) != CFBooleanGetTypeID()
        {
            let seconds = number.doubleValue
            if seconds.isFinite, seconds >= 1_000_000_000, seconds < 10_000_000_000 {
                let date = Date(timeIntervalSince1970: seconds)
                guard date <= now.addingTimeInterval(QuotaClock.futureTolerance) else { return nil }
                return min(date, now)
            }
        }
        return nil
    }

    @Sendable static func defaultResolveExecutable(home: URL) -> String? {
        var isDir: ObjCBool = false
        let configDir = home.appendingPathComponent(".config/muse").path
        guard FileManager.default.fileExists(atPath: configDir, isDirectory: &isDir),
            isDir.boolValue
        else {
            return nil
        }
        let candidates = [
            "/opt/homebrew/bin/muse",
            "/usr/local/bin/muse",
            home.appendingPathComponent(".local/bin/muse").path,
            home.appendingPathComponent(".muse/bin/muse").path,
        ]
        for path in candidates where isVettedExecutable(path) {
            return path
        }
        return nil
    }

    private static func isVettedExecutable(_ path: String) -> Bool {
        guard FileManager.default.isExecutableFile(atPath: path) else { return false }
        var info = stat()
        guard stat(path, &info) == 0,
            (info.st_mode & S_IFMT) == S_IFREG,
            (info.st_mode & 0o022) == 0,
            info.st_uid == 0 || info.st_uid == geteuid()
        else { return false }
        return true
    }
}
