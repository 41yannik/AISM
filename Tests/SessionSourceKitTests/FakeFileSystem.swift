import Foundation
import DomainCore
@testable import SessionSourceKit

/// Explicit fixture proof of an exact session-file holder. Tests of the
/// operating-system verifier use RosterSessionProcessLocator itself instead.
struct FakeRosterProcessLocator: RosterSessionProcessLocating {
    var startTimes: [Int32: Int64] = [:]
    func locate(candidates: [RosterProcessCandidate], now: Date) -> [String: ProcessIdentity] {
        var result: [String: ProcessIdentity] = [:]
        for candidate in candidates {
            if let start = startTimes[candidate.pid] {
                result[candidate.file.standardizedFileURL.path] = ProcessIdentity(
                    pid: candidate.pid, startTimeMicros: start)
            }
        }
        return result
    }
}

/// In-memory filesystem built from a path dictionary. No temp directories, so
/// adapter tests stay pure and fast.
final class FakeFileSystem: @unchecked Sendable {
    private let lock = NSLock()
    private var files: [String: Data] = [:]
    private var modified: [String: Date] = [:]
    private var readableDirectories: Set<String> = []
    private(set) var listCalls = 0
    private(set) var readCalls = 0
    private(set) var firstLineReadCalls = 0
    private(set) var tailReadCalls = 0
    private(set) var appendedReadCalls = 0

    let defaultModified = Date(timeIntervalSince1970: 3_000_000)

    func addDirectory(_ url: URL) {
        lock.lock(); readableDirectories.insert(url.path); lock.unlock()
    }

    func markDirectoryUnreadable(_ url: URL) {
        lock.lock(); readableDirectories.remove(url.path); lock.unlock()
    }

    func addFile(_ url: URL, _ data: Data, modifiedAt: Date? = nil) {
        lock.lock()
        files[url.path] = data
        modified[url.path] = modifiedAt ?? defaultModified
        readableDirectories.insert(url.deletingLastPathComponent().path)
        lock.unlock()
    }

    func addFile(_ url: URL, json: Any, modifiedAt: Date? = nil) {
        addFile(url, try! JSONSerialization.data(withJSONObject: json), modifiedAt: modifiedAt)
    }

    func addJSONL(_ url: URL, lines: [Any], modifiedAt: Date? = nil) {
        var data = Data()
        for line in lines {
            data.append(try! JSONSerialization.data(withJSONObject: line))
            data.append(0x0A)
        }
        addFile(url, data, modifiedAt: modifiedAt)
    }

    func removeFile(_ url: URL) {
        lock.lock(); files[url.path] = nil; modified[url.path] = nil; lock.unlock()
    }

    /// Test-only look at the current bytes, e.g. to build an appended update.
    func contents(of url: URL) -> Data? {
        lock.lock(); defer { lock.unlock() }
        return files[url.path]
    }

    var system: LocalFileSystem {
        LocalFileSystem(
            listDirectory: { [self] url in
                lock.lock(); defer { lock.unlock() }
                listCalls += 1
                let prefix = url.path.hasSuffix("/") ? url.path : url.path + "/"
                var direct = Set<String>()
                for path in files.keys where path.hasPrefix(prefix) {
                    let remainder = path.dropFirst(prefix.count)
                    guard let first = remainder.split(separator: "/").first else { continue }
                    direct.insert(prefix + first)
                }
                for path in readableDirectories where path.hasPrefix(prefix) {
                    let remainder = path.dropFirst(prefix.count)
                    guard let first = remainder.split(separator: "/").first else { continue }
                    direct.insert(prefix + first)
                }
                return direct.sorted().map { URL(fileURLWithPath: $0) }
            },
            directoryReadable: { [self] url in
                lock.lock(); defer { lock.unlock() }
                return readableDirectories.contains(url.path)
            },
            attributes: { [self] url in
                lock.lock(); defer { lock.unlock() }
                guard let data = files[url.path] else { return nil }
                return FileFacts(
                    size: Int64(data.count),
                    modifiedAt: modified[url.path] ?? defaultModified)
            },
            readFirstLine: { [self] url, maxBytes in
                lock.lock(); defer { lock.unlock() }
                readCalls += 1
                firstLineReadCalls += 1
                guard maxBytes > 0, let data = files[url.path] else { return nil }
                let bounded = data.prefix(maxBytes)
                if let newline = bounded.firstIndex(of: 0x0A) {
                    return Data(bounded.prefix(upTo: newline))
                }
                return data.count <= maxBytes ? Data(data) : nil
            },
            readTail: { [self] url, maxBytes in
                lock.lock(); defer { lock.unlock() }
                readCalls += 1
                tailReadCalls += 1
                guard let data = files[url.path] else { return nil }
                guard data.count > maxBytes else { return (data, true) }
                return (data.suffix(maxBytes), false)
            },
            readSmallFile: { [self] url, maxBytes in
                lock.lock(); defer { lock.unlock() }
                readCalls += 1
                guard let data = files[url.path], data.count <= maxBytes else { return nil }
                return data
            },
            readAppended: { [self] url, offset, maxBytes in
                lock.lock(); defer { lock.unlock() }
                readCalls += 1
                appendedReadCalls += 1
                guard maxBytes > 0, let data = files[url.path] else { return nil }
                let size = UInt64(data.count)
                guard size >= offset else { return nil }
                guard size > offset else { return (Data(), offset) }
                let start = Int(offset)
                let end = min(data.count, start + maxBytes)
                return (data.subdata(in: start..<end), UInt64(end))
            })
    }
}

struct FakeProcessStartTime: ProcessStartTimeProviding {
    var startTimes: [Int32: Int64]
    func startTimeMicros(of pid: Int32) -> Int64? { startTimes[pid] }
}

struct FakeProcessAncestry: ProcessAncestryProviding {
    var trees: [Int32: [Int32]]
    func ancestry(ofPID pid: Int32, maximumDepth: Int) -> [Int32] {
        Array((trees[pid] ?? []).prefix(maximumDepth))
    }
}

/// Records what directories it was asked about, so ownership tests can
/// confirm the probe is called at most once per scan.
final class FakeTaskHolderProbe: BackgroundTaskHolderProbing, @unchecked Sendable {
    private let lock = NSLock()
    private var result: [String: Set<Int32>]?
    /// When nil, each call is stamped with that call's own `now` (the common
    /// case). Set to a fixed value to simulate a cache hit whose snapshot
    /// keeps an observation time from an earlier call.
    private var observedAt: Date?
    private(set) var callCount = 0
    private(set) var receivedDirectories: [URL] = []

    init(result: [String: Set<Int32>]? = [:], observedAt: Date? = nil) {
        self.result = result
        self.observedAt = observedAt
    }

    func holders(ofTaskDirectories directories: [URL], now: Date) -> BackgroundTaskHolderSnapshot? {
        lock.lock(); defer { lock.unlock() }
        callCount += 1
        receivedDirectories = directories
        guard let result else { return nil }
        return BackgroundTaskHolderSnapshot(holders: result, observedAt: observedAt ?? now)
    }
}

struct FakeOpenSessionProcessLocator: OpenSessionProcessLocating {
    var locations: [String: LocatedSessionProcess]
    var openRolloutURLs: [URL] = []
    func discoverOpenRolloutURLs(
        sessionsRoot: URL,
        limit: Int,
        now: Date
    ) -> [URL] {
        Array(openRolloutURLs.prefix(limit))
    }
    func locate(
        rolloutURLs: [URL],
        now: Date
    ) -> [String: LocatedSessionProcess] {
        locations
    }
}

final class RecordingOpenSessionProcessLocator: OpenSessionProcessLocating, @unchecked Sendable {
    private let lock = NSLock()
    private var receivedURLs: [URL] = []
    var locations: [String: LocatedSessionProcess]
    var openRolloutURLs: [URL]

    init(
        locations: [String: LocatedSessionProcess] = [:],
        openRolloutURLs: [URL] = []
    ) {
        self.locations = locations
        self.openRolloutURLs = openRolloutURLs
    }

    func discoverOpenRolloutURLs(
        sessionsRoot: URL,
        limit: Int,
        now: Date
    ) -> [URL] {
        Array(openRolloutURLs.prefix(limit))
    }

    func locate(
        rolloutURLs: [URL],
        now: Date
    ) -> [String: LocatedSessionProcess] {
        lock.lock()
        receivedURLs = rolloutURLs
        let result = locations
        lock.unlock()
        return result
    }

    func recordedURLs() -> [URL] {
        lock.lock(); defer { lock.unlock() }
        return receivedURLs
    }
}
