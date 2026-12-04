import Foundation

/// Tells, content-free, which background shell task-output files are still
/// held open by a process. `nil` means "no evidence" (the helper failed,
/// timed out, or no directories were given) and must never be read as
/// "nothing is running" (core rule 4: weaker or missing evidence never
/// overrides a stronger, fresher signal). An empty `holders` dictionary means
/// the helper ran and genuinely found no holders.
///
/// Mirrors `OpenSessionProcessLocating`: only directories AISM already
/// enumerated cross the `lsof` boundary, and the result carries which
/// process holds a file open, never its content. Files are never opened.
public protocol BackgroundTaskHolderProbing: Sendable {
    /// - Parameter directories: `tasks` directories of sessions already
    ///   known to AISM. Only `*.output` files directly inside one of these
    ///   directories are reported; nested subdirectories are not descended.
    /// - Returns: `holders` maps the standardized path of each held
    ///   `*.output` file to the set of PIDs currently holding it open.
    ///   Several PIDs per file is expected (a shell plus its children) and is
    ///   not ambiguity by itself; see `BackgroundTaskOwnership` for the
    ///   ownership rule. `observedAt` is WHEN the underlying `lsof` call
    ///   actually ran, never the caller's `now`: a cache hit must carry
    ///   forward its original observation time, so a holder that existed
    ///   seconds ago is never mistaken for one observed just now.
    func holders(ofTaskDirectories directories: [URL], now: Date) -> BackgroundTaskHolderSnapshot?
}

/// What the probe saw and when. `observedAt` is the instant the reported
/// `holders` were true, which a caching probe implementation must preserve
/// across cache hits.
public struct BackgroundTaskHolderSnapshot: Equatable, Sendable {
    public let holders: [String: Set<Int32>]
    public let observedAt: Date

    public init(holders: [String: Set<Int32>], observedAt: Date) {
        self.holders = holders
        self.observedAt = observedAt
    }
}

/// `lsof`-backed implementation. Mirrors `CodexOpenSessionProcessLocator`:
/// same helper runner, 250 ms deadline and 5 s cache, so the 1 Hz scanner
/// does not spawn a helper process every tick.
///
/// Exit-code note: `runLocatorCommand` never inspects the child's exit
/// status, only its captured stdout. `lsof` exits non-zero both when it ran
/// cleanly and found nothing (empty stdout) and when it could not run at
/// all; but only the latter case fails to produce a pipe to read from.
/// Concretely: a clean "nothing open" run yields the empty string `""`,
/// which `parse` turns into `[:]`, while a launch failure or a timeout make
/// `runLocatorCommand` itself return `nil`. So the two cases this probe must
/// tell apart ("ran, found nothing" vs. "did not run") already fall out of
/// `runLocatorCommand`'s existing contract without touching it.
public final class LsofBackgroundTaskHolderProbe: BackgroundTaskHolderProbing, @unchecked Sendable {
    private let lock = NSLock()
    private let executable: URL
    private let cacheLifetime: TimeInterval
    private let commandRunner: @Sendable (URL, [String], TimeInterval) -> String?
    private var cachedDirectories: [String] = []
    private var cachedAt = Date.distantPast
    private var cached: BackgroundTaskHolderSnapshot?

    public init(
        executable: URL = URL(fileURLWithPath: "/usr/sbin/lsof"),
        cacheLifetime: TimeInterval = 5,
        commandRunner: (@Sendable (URL, [String], TimeInterval) -> String?)? = nil
    ) {
        self.executable = executable
        self.cacheLifetime = cacheLifetime
        self.commandRunner =
            commandRunner ?? { executable, arguments, timeout in
                runLocatorCommand(executable: executable, arguments: arguments, timeout: timeout)
            }
    }

    public func holders(ofTaskDirectories directories: [URL], now: Date) -> BackgroundTaskHolderSnapshot? {
        guard !directories.isEmpty else { return nil }
        let sortedPaths = directories.map(\.path).sorted()
        if let hit = lock.withLock({ () -> HolderCacheHit? in
            guard sortedPaths == cachedDirectories,
                now.timeIntervalSince(cachedAt) >= 0,
                now.timeIntervalSince(cachedAt) < cacheLifetime
            else {
                return nil
            }
            // The cached snapshot keeps its ORIGINAL observedAt, never this
            // call's `now`: the holders it describes were seen at the time
            // the underlying `lsof` actually ran, not at this later ask.
            return HolderCacheHit(value: cached)
        }) {
            return hit.value
        }

        var arguments = ["-n", "-P", "-Fpn"]
        for directory in directories {
            arguments.append("+d")
            arguments.append(directory.path)
        }
        let result = commandRunner(executable, arguments, 0.25).map {
            BackgroundTaskHolderSnapshot(
                holders: Self.parse($0, directories: directories), observedAt: now)
        }
        lock.withLock {
            cachedDirectories = sortedPaths
            cachedAt = now
            cached = result
        }
        return result
    }

    /// Parses `lsof -Fpn` output into held `*.output` paths and their
    /// holder PIDs. `p<pid>` lines set the current holder; `n<path>` lines
    /// attach to it. Any other line prefix (e.g. a stray `f<fd>`) is
    /// ignored. Only files whose extension is `output` and whose parent
    /// directory resolves to one of `directories` are kept; a file one or
    /// more subdirectories deeper is not. `/tmp` vs. `/private/tmp` is
    /// handled by `resolvedPath` on both the parsed parent and the given
    /// directories before comparing.
    static func parse(_ text: String, directories: [URL]) -> [String: Set<Int32>] {
        let directoryPaths = Set(directories.map(Self.resolvedPath))
        var currentPID: Int32?
        var result: [String: Set<Int32>] = [:]
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            switch line.first {
            case "p":
                currentPID = Int32(line.dropFirst())
            case "n":
                guard let pid = currentPID else { continue }
                let fileURL = URL(fileURLWithPath: String(line.dropFirst()))
                guard fileURL.pathExtension == "output" else { continue }
                let parentPath = Self.resolvedPath(fileURL.deletingLastPathComponent())
                guard directoryPaths.contains(parentPath) else { continue }
                result[fileURL.standardizedFileURL.path, default: []].insert(pid)
            default:
                continue
            }
        }
        return result
    }

    /// Normalizes a directory path the way `lsof` prints it. `resolvingSymlinksInPath()`
    /// shells out to `realpath`, which requires the path to exist on disk; a
    /// session's `tasks` directory does, but comparing against it should not
    /// depend on that. The one symlink this project's temp root crosses is
    /// `/tmp` -> `/private/tmp` (ADR-022, point 6), so that single, known
    /// rewrite is applied directly instead.
    static func resolvedPath(_ url: URL) -> String {
        let path = url.standardizedFileURL.path
        if path == "/tmp" || path.hasPrefix("/tmp/") {
            return "/private" + path
        }
        return path
    }
}

/// Lets `holders(ofTaskDirectories:now:)` cache and return `nil` itself
/// (distinct from "no cache entry yet").
private struct HolderCacheHit {
    let value: BackgroundTaskHolderSnapshot?
}

/// Decides which held task-output files belong to a given session.
public enum BackgroundTaskOwnership {
    /// Counts the `*.output` files directly inside `directory` that have at
    /// least one holder descending from `sessionPID` (or whose own PID is
    /// `sessionPID`). `ancestry` returns the chain of parent PIDs for a
    /// given PID; whether or not it includes the PID itself, both cases are
    /// handled here.
    ///
    /// A file that also has a holder descending from any PID in
    /// `otherSessionPIDs` is ambiguous (two sessions both reaching into the
    /// same file) and counts for nobody, mirroring the project's "no
    /// evidence beats a guess" rule. Holders that descend from no known
    /// session are simply ignored.
    ///
    /// Identity (ADR-022 point 2, "PID plus start time"): when
    /// `sessionStartMicros` and `startTimeMicros` are given, a PID number
    /// alone is not enough. The session PID must still carry the start time
    /// the roster check verified (otherwise it was reused and nothing counts),
    /// and a holder counts for the session only if it started no earlier than
    /// the session: a real descendant cannot predate its ancestor, so a holder
    /// whose start time is older or unreadable is no evidence.
    public static func ownedHolderCount(
        holders: [String: Set<Int32>],
        directory: URL,
        sessionPID: Int32,
        otherSessionPIDs: Set<Int32>,
        ancestry: (Int32) -> [Int32],
        sessionStartMicros: Int64? = nil,
        startTimeMicros: ((Int32) -> Int64?)? = nil
    ) -> Int {
        if let sessionStartMicros, let startTimeMicros,
            startTimeMicros(sessionPID) != sessionStartMicros
        {
            return 0
        }
        func startedWithinSession(_ pid: Int32) -> Bool {
            guard let sessionStartMicros, let startTimeMicros else { return true }
            guard let holderStart = startTimeMicros(pid) else { return false }
            return holderStart >= sessionStartMicros
        }
        let directoryPath = LsofBackgroundTaskHolderProbe.resolvedPath(directory)
        var count = 0
        for (path, pids) in holders {
            let parentPath = LsofBackgroundTaskHolderProbe.resolvedPath(
                URL(fileURLWithPath: path).deletingLastPathComponent())
            guard parentPath == directoryPath else { continue }

            var ownedBySession = false
            var ownedByOther = false
            for pid in pids {
                let chain = Set(ancestry(pid)).union([pid])
                if pid == sessionPID || chain.contains(sessionPID),
                    startedWithinSession(pid)
                {
                    ownedBySession = true
                }
                if !otherSessionPIDs.isDisjoint(with: chain) || otherSessionPIDs.contains(pid) {
                    ownedByOther = true
                }
            }
            guard !ownedByOther, ownedBySession else { continue }
            count += 1
        }
        return count
    }
}

private extension NSLock {
    func withLock<T>(_ body: () -> T) -> T {
        lock()
        defer { unlock() }
        return body()
    }
}
