import Foundation

public struct LocatedSessionProcess: Equatable, Sendable {
    public var pid: Int32
    public var startTimeMicros: Int64
    public var processTree: [Int32]

    public init(pid: Int32, startTimeMicros: Int64, processTree: [Int32]) {
        self.pid = pid
        self.startTimeMicros = startTimeMicros
        self.processTree = processTree
    }
}

public protocol OpenSessionProcessLocating: Sendable {
    /// Best-effort discovery for rollouts outside the fast date window. An
    /// empty result means no proof, never "no Codex session exists".
    func discoverOpenRolloutURLs(
        sessionsRoot: URL,
        limit: Int,
        now: Date
    ) -> [URL]

    func locate(
        rolloutURLs: [URL],
        now: Date
    ) -> [String: LocatedSessionProcess]
}

public extension OpenSessionProcessLocating {
    func discoverOpenRolloutURLs(
        sessionsRoot: URL,
        limit: Int,
        now: Date
    ) -> [URL] {
        []
    }
}

/// Maps a Codex rollout UUID to the process that currently holds that exact
/// file open. The mapping is content-free and permission-free: `lsof` receives
/// only rollout paths AISM already enumerated and returns PID/file ownership.
///
/// Results are cached because the local source polls at 1 Hz. A five-second
/// refresh keeps click-time ancestry current without spawning a helper every
/// tick. The helper has a hard 250 ms deadline and failure means "no proof".
public final class CodexOpenSessionProcessLocator:
    OpenSessionProcessLocating, @unchecked Sendable
{

    private let lock = NSLock()
    private let processStartTime: any ProcessStartTimeProviding
    private let processAncestry: any ProcessAncestryProviding
    private let executable: URL
    private let cacheLifetime: TimeInterval
    private let commandRunner: @Sendable (URL, [String], TimeInterval) -> String?
    private var cachedPaths: [String] = []
    private var cachedAt = Date.distantPast
    private var cached: [String: LocatedSessionProcess] = [:]
    private var discoveredAt = Date.distantPast
    private var discovered: [URL] = []

    public init(
        processStartTime: any ProcessStartTimeProviding = SysctlProcessStartTime(),
        processAncestry: any ProcessAncestryProviding = SysctlProcessAncestry(),
        executable: URL = URL(fileURLWithPath: "/usr/sbin/lsof"),
        cacheLifetime: TimeInterval = 5,
        commandRunner: (@Sendable (URL, [String], TimeInterval) -> String?)? = nil
    ) {
        self.processStartTime = processStartTime
        self.processAncestry = processAncestry
        self.executable = executable
        self.cacheLifetime = cacheLifetime
        self.commandRunner =
            commandRunner ?? { executable, arguments, timeout in
                runLocatorCommand(executable: executable, arguments: arguments, timeout: timeout)
            }
    }

    public func discoverOpenRolloutURLs(
        sessionsRoot: URL,
        limit: Int,
        now: Date
    ) -> [URL] {
        guard limit > 0 else { return [] }
        if let hit = lock.withLock({ () -> [URL]? in
            guard now.timeIntervalSince(discoveredAt) >= 0,
                now.timeIntervalSince(discoveredAt) < cacheLifetime
            else {
                return nil
            }
            return Array(discovered.prefix(limit))
        }) {
            return hit
        }
        let arguments = ["-n", "-P", "-Fpn", "-a", "-c", "codex"]
        let found =
            commandRunner(executable, arguments, 0.25).map {
                Self.parseOpenRolloutURLs($0, sessionsRoot: sessionsRoot, limit: limit)
            } ?? []
        lock.withLock {
            discoveredAt = now
            discovered = found
        }
        return found
    }

    public func locate(
        rolloutURLs: [URL],
        now: Date
    ) -> [String: LocatedSessionProcess] {
        let paths = rolloutURLs.map(\.path).sorted()
        guard !paths.isEmpty else { return [:] }
        if let hit = lock.withLock({ () -> [String: LocatedSessionProcess]? in
            guard paths == cachedPaths,
                now.timeIntervalSince(cachedAt) >= 0,
                now.timeIntervalSince(cachedAt) < cacheLifetime
            else {
                return nil
            }
            return cached
        }) {
            return hit
        }

        let arguments = ["-n", "-P", "-Fpn", "-a", "-c", "codex"] + paths
        let result =
            commandRunner(executable, arguments, 0.25).map {
                Self.parse(
                    $0,
                    processStartTime: processStartTime,
                    processAncestry: processAncestry)
            } ?? [:]
        lock.withLock {
            cachedPaths = paths
            cachedAt = now
            cached = result
        }
        return result
    }

    static func parseOpenRolloutURLs(
        _ text: String,
        sessionsRoot: URL,
        limit: Int
    ) -> [URL] {
        guard limit > 0 else { return [] }
        var seen = Set<String>()
        var result: [URL] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            guard line.first == "n" else { continue }
            let url = URL(fileURLWithPath: String(line.dropFirst()))
            guard
                CodexLocalSource.acceptedOpenRolloutURL(
                    url, sessionsRoot: sessionsRoot) != nil,
                seen.insert(url.standardizedFileURL.path).inserted
            else {
                continue
            }
            result.append(url)
            if result.count == limit { break }
        }
        return result
    }

    static func parse(
        _ text: String,
        processStartTime: any ProcessStartTimeProviding,
        processAncestry: any ProcessAncestryProviding
    ) -> [String: LocatedSessionProcess] {
        var currentPID: Int32?
        // `-c codex` lowers the odds of a foreign holder but does not change the
        // error class: two codex processes holding one rollout still collide.
        var holders = HolderAccumulator()
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            switch line.first {
            case "p":
                currentPID = Int32(line.dropFirst())
            case "n":
                guard let pid = currentPID,
                    let sessionID = CodexLocalSource.sessionID(
                        fromRolloutName: URL(
                            fileURLWithPath: String(line.dropFirst())
                        )
                        .lastPathComponent),
                    let start = processStartTime.startTimeMicros(of: pid)
                else {
                    continue
                }
                holders.offer(
                    LocatedSessionProcess(
                        pid: pid,
                        startTimeMicros: start,
                        processTree: processAncestry.ancestry(ofPID: pid)),
                    for: sessionID)
            default:
                continue
            }
        }
        return holders.proven
    }
}

func runLocatorCommand(
    executable: URL,
    arguments: [String],
    timeout: TimeInterval
) -> String? {
    guard FileManager.default.isExecutableFile(atPath: executable.path) else {
        return nil
    }
    // nosemgrep: aism-process-construction -- executable is the caller's injected URL, /usr/sbin/lsof by default in every production caller (RosterSessionProcessLocator, BackgroundTaskHolderProbe, the two locators in this file; tests inject fakes), argv array, stdin/stderr to null device, output read under a timeout
    let process = Process()
    let output = Pipe()
    process.executableURL = executable
    process.arguments = arguments
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    process.standardInput = FileHandle.nullDevice
    let finished = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in finished.signal() }
    do {
        try process.run()
    } catch {
        return nil
    }
    guard finished.wait(timeout: .now() + timeout) == .success else {
        process.terminate()
        return nil
    }
    let maxOutputBytes = 1_048_576
    guard
        let data = try? output.fileHandleForReading.read(
            upToCount: maxOutputBytes + 1),
        data.count <= maxOutputBytes,
        let text = String(data: data, encoding: .utf8)
    else {
        return nil
    }
    return text
}

/// Collects `lsof` results while refusing to guess when a file has more than
/// one holder.
///
/// Both locators map "who holds this session file open" onto the session's
/// process identity, and that identity supplies PID, start time and ancestry to
/// window correlation. Last-wins therefore handed a session whichever entry
/// lsof happened to print last. Two different holders are not a field to pick a
/// winner from, they are missing evidence (core rule 4), and the ambiguity is
/// sticky: a later entry naming the first PID again does not undo the fact that
/// a second holder exists.
struct HolderAccumulator {
    private var result: [String: LocatedSessionProcess] = [:]
    private var ambiguous: Set<String> = []

    /// Same holder listed once per descriptor is normal and keeps its mapping.
    mutating func offer(_ process: LocatedSessionProcess, for sessionID: String) {
        if ambiguous.contains(sessionID) { return }
        if let existing = result[sessionID], existing.pid != process.pid {
            result[sessionID] = nil
            ambiguous.insert(sessionID)
            return
        }
        result[sessionID] = process
    }

    var proven: [String: LocatedSessionProcess] { result }
}

/// Maps a Kimi Code `wire.jsonl` path to the process that currently holds that
/// exact file open. The session index already enumerates the files, so there
/// is no broad discovery step; only the exact paths AISM already read cross
/// the `lsof` boundary. Content-free and permission-free, like the Codex
/// locator.
///
/// Fail-closed: if no `kimi` process holds a wire log open (or `lsof` fails),
/// the locator returns no mapping and the session keeps its recency-only
/// liveness. It can only supply a PID where one demonstrably exists, never
/// infer one.
public final class KimiOpenSessionProcessLocator:
    OpenSessionProcessLocating, @unchecked Sendable
{

    private let lock = NSLock()
    private let processStartTime: any ProcessStartTimeProviding
    private let processAncestry: any ProcessAncestryProviding
    private let executable: URL
    private let cacheLifetime: TimeInterval
    private let commandRunner: @Sendable (URL, [String], TimeInterval) -> String?
    private var cachedPaths: [String] = []
    private var cachedAt = Date.distantPast
    private var cached: [String: LocatedSessionProcess] = [:]

    public init(
        processStartTime: any ProcessStartTimeProviding = SysctlProcessStartTime(),
        processAncestry: any ProcessAncestryProviding = SysctlProcessAncestry(),
        executable: URL = URL(fileURLWithPath: "/usr/sbin/lsof"),
        cacheLifetime: TimeInterval = 5,
        commandRunner: (@Sendable (URL, [String], TimeInterval) -> String?)? = nil
    ) {
        self.processStartTime = processStartTime
        self.processAncestry = processAncestry
        self.executable = executable
        self.cacheLifetime = cacheLifetime
        self.commandRunner =
            commandRunner ?? { executable, arguments, timeout in
                runLocatorCommand(executable: executable, arguments: arguments, timeout: timeout)
            }
    }

    public func locate(
        rolloutURLs: [URL],
        now: Date
    ) -> [String: LocatedSessionProcess] {
        let paths = rolloutURLs.map(\.path).sorted()
        guard !paths.isEmpty else { return [:] }
        if let hit = lock.withLock({ () -> [String: LocatedSessionProcess]? in
            guard paths == cachedPaths,
                now.timeIntervalSince(cachedAt) >= 0,
                now.timeIntervalSince(cachedAt) < cacheLifetime
            else {
                return nil
            }
            return cached
        }) {
            return hit
        }

        // `-a` is not optional next to `-c`: without it lsof ORs its selectors
        // and the filter would widen the result instead of narrowing it. The
        // paths alone do not constrain anything, because any process may hold
        // that log open, and whoever does would become the session's identity.
        let arguments = lsofCommandFilterArguments(command: "kimi", paths: paths)
        let result =
            commandRunner(executable, arguments, 0.25).map {
                Self.parse(
                    $0,
                    processStartTime: processStartTime,
                    processAncestry: processAncestry)
            } ?? [:]
        lock.withLock {
            cachedPaths = paths
            cachedAt = now
            cached = result
        }
        return result
    }

    static func parse(
        _ text: String,
        processStartTime: any ProcessStartTimeProviding,
        processAncestry: any ProcessAncestryProviding
    ) -> [String: LocatedSessionProcess] {
        var currentPID: Int32?
        var holders = HolderAccumulator()
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            switch line.first {
            case "p":
                currentPID = Int32(line.dropFirst())
            case "n":
                guard let pid = currentPID,
                    let sessionID = KimiCodeLocalSource.sessionID(
                        fromWireURL: URL(fileURLWithPath: String(line.dropFirst()))),
                    let start = processStartTime.startTimeMicros(of: pid)
                else {
                    continue
                }
                holders.offer(
                    LocatedSessionProcess(
                        pid: pid,
                        startTimeMicros: start,
                        processTree: processAncestry.ancestry(ofPID: pid)),
                    for: sessionID)
            default:
                continue
            }
        }
        return holders.proven
    }
}

/// Shared lsof selector builder for command-filtered open-file discovery.
private func lsofCommandFilterArguments(command: String, paths: [String] = []) -> [String] {
    ["-n", "-P", "-Fpn", "-a", "-c", command] + paths
}

/// A Grok session discovered directly from an open `events.jsonl` or
/// `updates.jsonl` descriptor held by a live `grok` process (for example
/// `grok agent stdio` runs omitted from `active_sessions.json`).
public struct DiscoveredGrokSession: Equatable, Sendable {
    public var sessionID: String
    public var cwd: String?
    public var eventsURL: URL
    public var process: LocatedSessionProcess

    public init(
        sessionID: String,
        cwd: String?,
        eventsURL: URL,
        process: LocatedSessionProcess
    ) {
        self.sessionID = sessionID
        self.cwd = cwd
        self.eventsURL = eventsURL
        self.process = process
    }
}

public protocol GrokOpenSessionDiscovering: Sendable {
    func discoverOpenSessions(
        sessionsRoot: URL,
        limit: Int,
        now: Date
    ) -> [DiscoveredGrokSession]
}

/// Discovers live `grok` processes holding `events.jsonl` or `updates.jsonl`
/// under `<grokHome>/sessions/<encoded-cwd>/<session_id>/` via `lsof`.
public final class GrokOpenSessionProcessLocator:
    GrokOpenSessionDiscovering, @unchecked Sendable
{
    private let lock = NSLock()
    private let processStartTime: any ProcessStartTimeProviding
    private let processAncestry: any ProcessAncestryProviding
    private let executable: URL
    private let cacheLifetime: TimeInterval
    private let commandRunner: @Sendable (URL, [String], TimeInterval) -> String?
    private var cachedRoot: String?
    private var cachedAt = Date.distantPast
    private var cached: [DiscoveredGrokSession] = []

    public init(
        processStartTime: any ProcessStartTimeProviding = SysctlProcessStartTime(),
        processAncestry: any ProcessAncestryProviding = SysctlProcessAncestry(),
        executable: URL = URL(fileURLWithPath: "/usr/sbin/lsof"),
        cacheLifetime: TimeInterval = 5,
        commandRunner: (@Sendable (URL, [String], TimeInterval) -> String?)? = nil
    ) {
        self.processStartTime = processStartTime
        self.processAncestry = processAncestry
        self.executable = executable
        self.cacheLifetime = cacheLifetime
        self.commandRunner =
            commandRunner ?? { executable, arguments, timeout in
                runLocatorCommand(executable: executable, arguments: arguments, timeout: timeout)
            }
    }

    public func discoverOpenSessions(
        sessionsRoot: URL,
        limit: Int,
        now: Date
    ) -> [DiscoveredGrokSession] {
        guard limit > 0 else { return [] }
        let rootPath = sessionsRoot.standardizedFileURL.path
        if let hit = lock.withLock({ () -> [DiscoveredGrokSession]? in
            guard cachedRoot == rootPath,
                now.timeIntervalSince(cachedAt) >= 0,
                now.timeIntervalSince(cachedAt) < cacheLifetime
            else { return nil }
            return Array(cached.prefix(limit))
        }) {
            return hit
        }

        let arguments = lsofCommandFilterArguments(command: "grok")
        let found =
            commandRunner(executable, arguments, 0.25).map {
                Self.parse(
                    $0,
                    sessionsRoot: sessionsRoot,
                    limit: limit,
                    processStartTime: processStartTime,
                    processAncestry: processAncestry)
            } ?? []
        lock.withLock {
            cachedRoot = rootPath
            cachedAt = now
            cached = found
        }
        return found
    }

    static func parse(
        _ text: String,
        sessionsRoot: URL,
        limit: Int,
        processStartTime: any ProcessStartTimeProviding,
        processAncestry: any ProcessAncestryProviding
    ) -> [DiscoveredGrokSession] {
        guard limit > 0 else { return [] }
        let rootPath = sessionsRoot.standardizedFileURL.path
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"

        var currentPID: Int32?
        var holders = HolderAccumulator()
        var metaByID: [String: (cwd: String?, eventsURL: URL)] = [:]
        var orderedIDs: [String] = []

        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            switch line.first {
            case "p":
                currentPID = Int32(line.dropFirst())
            case "n":
                guard let pid = currentPID,
                    let start = processStartTime.startTimeMicros(of: pid)
                else { continue }
                let rawPath = String(line.dropFirst())
                let url = URL(fileURLWithPath: rawPath).standardizedFileURL
                let path = url.path
                guard path.hasPrefix(prefix) else { continue }
                let relative = String(path.dropFirst(prefix.count))
                let parts = relative.split(separator: "/", omittingEmptySubsequences: false)
                guard parts.count == 3 else { continue }
                let fileName = String(parts[2])
                guard fileName == "events.jsonl" || fileName == "updates.jsonl" else { continue }
                let sessionID = String(parts[1])
                guard GrokLocalSource.isSafeSessionID(sessionID) else { continue }
                let encodedCwd = String(parts[0])
                let decodedCwd = encodedCwd.removingPercentEncoding.flatMap { value -> String? in
                    value.hasPrefix("/") && value != "/" ? value : nil
                }
                let eventsURL = url.deletingLastPathComponent()
                    .appendingPathComponent("events.jsonl")
                if metaByID[sessionID] == nil {
                    metaByID[sessionID] = (decodedCwd, eventsURL)
                    orderedIDs.append(sessionID)
                }
                holders.offer(
                    LocatedSessionProcess(
                        pid: pid,
                        startTimeMicros: start,
                        processTree: processAncestry.ancestry(ofPID: pid)),
                    for: sessionID)
            default:
                continue
            }
        }

        let proven = holders.proven
        var results: [DiscoveredGrokSession] = []
        for id in orderedIDs {
            guard results.count < limit else { break }
            guard let process = proven[id], let meta = metaByID[id] else { continue }
            results.append(
                DiscoveredGrokSession(
                    sessionID: id,
                    cwd: meta.cwd,
                    eventsURL: meta.eventsURL,
                    process: process))
        }
        return results
    }
}

private extension NSLock {
    func withLock<T>(_ body: () -> T) -> T {
        lock()
        defer { unlock() }
        return body()
    }
}
