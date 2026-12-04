import Foundation
import DomainCore

public struct RosterProcessCandidate: Equatable, Sendable {
    public let file: URL
    public let pid: Int32

    public init(file: URL, pid: Int32) {
        self.file = file
        self.pid = pid
    }
}

public protocol RosterSessionProcessLocating: Sendable {
    /// Exact file path -> verified roster PID/generation. Absence is no proof,
    /// not a verdict that the provider session has ended.
    func locate(candidates: [RosterProcessCandidate], now: Date) -> [String: ProcessIdentity]
}

/// A roster PID is only a candidate. Bind it when it uniquely holds the exact
/// session file and its kernel generation is unchanged across the query.
/// No file content, command lines or executable-name guesses are involved.
public final class RosterSessionProcessLocator: RosterSessionProcessLocating, @unchecked Sendable {
    private let lock = NSLock()
    private let processStartTime: any ProcessStartTimeProviding
    private let commandRunner: @Sendable ([String]) -> String?
    private let cacheLifetime: TimeInterval
    private var cachedCandidates: [RosterProcessCandidate] = []
    private var cachedAt = Date.distantPast
    private var cached: [String: ProcessIdentity] = [:]

    public init(
        processStartTime: any ProcessStartTimeProviding = SysctlProcessStartTime(),
        cacheLifetime: TimeInterval = 5,
        commandRunner: (@Sendable ([String]) -> String?)? = nil
    ) {
        self.processStartTime = processStartTime
        self.cacheLifetime = cacheLifetime
        self.commandRunner =
            commandRunner ?? { arguments in
                runLocatorCommand(
                    executable: URL(fileURLWithPath: "/usr/sbin/lsof"),
                    arguments: arguments, timeout: 0.25)
            }
    }

    public func locate(candidates: [RosterProcessCandidate], now: Date) -> [String: ProcessIdentity] {
        let bounded = Array(candidates.prefix(64)).sorted {
            $0.file.path == $1.file.path ? $0.pid < $1.pid : $0.file.path < $1.file.path
        }
        guard !bounded.isEmpty else { return [:] }
        lock.lock()
        let hit =
            bounded == cachedCandidates && now >= cachedAt
            && now.timeIntervalSince(cachedAt) < cacheLifetime
        let previous = hit ? cached : nil
        lock.unlock()
        if let previous {
            // The cache may retain a file-holder observation for five seconds,
            // but never let PID reuse retain that observation's generation.
            return previous.filter { processStartTime.startTimeMicros(of: $0.value.pid) == $0.value.startTimeMicros }
        }

        var expected: [String: Set<Int32>] = [:]
        var before: [Int32: Int64] = [:]
        for candidate in bounded where candidate.pid > 0 && candidate.file.isFileURL {
            let path = candidate.file.standardizedFileURL.path
            expected[path, default: []].insert(candidate.pid)
            before[candidate.pid] = processStartTime.startTimeMicros(of: candidate.pid)
        }
        var result: [String: ProcessIdentity] = [:]
        if !expected.isEmpty,
            let output = commandRunner(["-n", "-P", "-Fpn", "--"] + expected.keys.sorted())
        {
            var holders: [String: Set<Int32>] = [:]
            var pid: Int32?
            for line in output.split(separator: "\n") {
                if line.first == "p" { pid = Int32(line.dropFirst()) }
                if line.first == "n", let pid {
                    // Apply the same Foundation path normalization on both
                    // sides (macOS lsof may spell /var as /private/var).
                    let path = URL(fileURLWithPath: String(line.dropFirst())).standardizedFileURL.path
                    if expected[path] != nil { holders[path, default: []].insert(pid) }
                }
            }
            for (path, wanted) in expected {
                guard wanted.count == 1, holders[path] == wanted,
                    let pid = wanted.first, let start = before[pid], start > 0,
                    processStartTime.startTimeMicros(of: pid) == start
                else { continue }
                result[path] = ProcessIdentity(pid: pid, startTimeMicros: start)
            }
        }
        lock.lock()
        if now >= cachedAt {
            cachedCandidates = bounded
            cachedAt = now
            cached = result
        }
        lock.unlock()
        return result
    }
}
