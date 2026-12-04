import Darwin
import Foundation

public struct FileFacts: Equatable, Sendable {
    public var size: Int64
    public var modifiedAt: Date

    public init(size: Int64, modifiedAt: Date) {
        self.size = size
        self.modifiedAt = modifiedAt
    }
}

/// The only filesystem the adapters may touch, injected as closures the way
/// `FileStateStore` already does it.
///
/// Note what is missing: there is no "read whole file". Transcripts reach tens
/// of megabytes, and a bounded API is a stronger guarantee than a rule someone
/// has to remember.
public struct LocalFileSystem: Sendable {
    /// Non-recursive and sorted. Non-recursive is load bearing: sub-agent
    /// transcripts live one level deeper and must never be attributed to their
    /// parent session.
    public var listDirectory: @Sendable (URL) -> [URL]
    /// Distinguishes "readable and empty" from "not there or not readable".
    /// Without it an unreadable roster would look like "no sessions running",
    /// which is the one conclusion it must never support.
    public var directoryReadable: @Sendable (URL) -> Bool
    public var attributes: @Sendable (URL) -> FileFacts?
    /// First complete JSONL line, bounded before allocation. This is separate
    /// from `readTail`: provider session metadata lives at byte zero even when
    /// the current turn is megabytes later in the file.
    public var readFirstLine: @Sendable (URL, Int) -> Data?
    /// Last `maxBytes` of the file plus whether that window starts at byte 0.
    public var readTail: @Sendable (URL, Int) -> (data: Data, startsAtFileStart: Bool)?
    /// Bounded read for small registry JSON. Returns nil when the file is
    /// larger than `maxBytes`, rather than truncating into invalid JSON.
    public var readSmallFile: @Sendable (URL, Int) -> Data?
    /// Bytes appended at or after `offset`, bounded before allocation. The
    /// returned offset is one past the last byte actually read, so callers
    /// can continue where they stopped. nil when the file is unreadable or no
    /// longer at least `offset` bytes long (rotation): the caller treats that
    /// as a reset, never as evidence. An offset equal to the file size yields
    /// empty data, not nil: "nothing new" and "gone" are different facts.
    public var readAppended: @Sendable (URL, UInt64, Int) -> (data: Data, offset: UInt64)?

    public init(
        listDirectory: @escaping @Sendable (URL) -> [URL],
        directoryReadable: @escaping @Sendable (URL) -> Bool,
        attributes: @escaping @Sendable (URL) -> FileFacts?,
        readFirstLine: @escaping @Sendable (URL, Int) -> Data?,
        readTail: @escaping @Sendable (URL, Int) -> (data: Data, startsAtFileStart: Bool)?,
        readSmallFile: @escaping @Sendable (URL, Int) -> Data?,
        readAppended: @escaping @Sendable (URL, UInt64, Int) -> (data: Data, offset: UInt64)?
    ) {
        self.listDirectory = listDirectory
        self.directoryReadable = directoryReadable
        self.attributes = attributes
        self.readFirstLine = readFirstLine
        self.readTail = readTail
        self.readSmallFile = readSmallFile
        self.readAppended = readAppended
    }

    public static let live = LocalFileSystem(
        listDirectory: { url in
            (try? FileManager.default.contentsOfDirectory(
                at: url, includingPropertiesForKeys: nil,
                options: [.skipsSubdirectoryDescendants, .skipsHiddenFiles]))?
                .sorted { $0.lastPathComponent < $1.lastPathComponent } ?? []
        },
        directoryReadable: { url in
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
                isDirectory.boolValue
            else { return false }
            return access(url.path, R_OK | X_OK) == 0
        },
        attributes: { url in
            var info = stat()
            guard stat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
            let seconds =
                TimeInterval(info.st_mtimespec.tv_sec)
                + TimeInterval(info.st_mtimespec.tv_nsec) / 1_000_000_000
            return FileFacts(
                size: Int64(info.st_size),
                modifiedAt: Date(timeIntervalSince1970: seconds))
        },
        readFirstLine: { url, maxBytes in
            guard maxBytes > 0,
                let handle = openRegularFileForReading(url)
            else { return nil }
            defer { try? handle.close() }
            var line = Data()
            while line.count < maxBytes {
                let remaining = maxBytes - line.count
                guard let chunk = try? handle.read(upToCount: min(4_096, remaining)),
                    !chunk.isEmpty
                else {
                    return line.isEmpty ? nil : line
                }
                if let newline = chunk.firstIndex(of: 0x0A) {
                    line.append(chunk.prefix(upTo: newline))
                    return line
                }
                line.append(chunk)
            }
            // No complete line within the privacy/performance bound.
            return nil
        },
        readTail: { url, maxBytes in
            guard let handle = openRegularFileForReading(url) else { return nil }
            defer { try? handle.close() }
            guard let size = try? handle.seekToEnd() else { return nil }
            let offset = size > UInt64(maxBytes) ? size - UInt64(maxBytes) : 0
            guard (try? handle.seek(toOffset: offset)) != nil else { return nil }
            guard let data = try? handle.readToEnd() else { return nil }
            return (data, offset == 0)
        },
        readSmallFile: { url, maxBytes in
            guard let handle = openRegularFileForReading(url, followingSymlinks: true)
            else { return nil }
            defer { try? handle.close() }
            guard let size = try? handle.seekToEnd(), size <= UInt64(maxBytes) else { return nil }
            guard (try? handle.seek(toOffset: 0)) != nil else { return nil }
            return try? handle.readToEnd()
        },
        readAppended: { url, offset, maxBytes in
            guard maxBytes > 0,
                let handle = openRegularFileForReading(url)
            else { return nil }
            defer { try? handle.close() }
            guard let size = try? handle.seekToEnd(), size >= offset else { return nil }
            guard size > offset else { return (Data(), offset) }
            guard (try? handle.seek(toOffset: offset)) != nil else { return nil }
            let wanted = Int(min(UInt64(maxBytes), size - offset))
            guard let data = try? handle.read(upToCount: wanted),
                !data.isEmpty
            else { return nil }
            return (data, offset + UInt64(data.count))
        })
}

/// Opens a provider file for reading without ever blocking and without
/// trusting an earlier `stat` by path: the file is opened non-blocking (a FIFO
/// swapped in after the check cannot hang a scan), a symlink as the last path
/// component is refused unless the caller follows links, and the OPENED
/// descriptor must be a regular file before anything is read from it.
func openRegularFileForReading(_ url: URL, followingSymlinks: Bool = false) -> FileHandle? {
    var flags = O_RDONLY | O_NONBLOCK | O_CLOEXEC
    if !followingSymlinks { flags |= O_NOFOLLOW }
    let descriptor = open(url.path, flags)
    guard descriptor >= 0 else { return nil }
    var info = stat()
    guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
        close(descriptor)
        return nil
    }
    return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
}

/// "Is this exact process still running?" PID alone is not an identity on
/// macOS; the start time makes it one for the process lifetime.
public protocol ProcessStartTimeProviding: Sendable {
    func startTimeMicros(of pid: Int32) -> Int64?
}

public struct SysctlProcessStartTime: ProcessStartTimeProviding {
    public init() {}

    public func startTimeMicros(of pid: Int32) -> Int64? {
        guard let info = processBSDInfo(of: pid) else { return nil }
        return Int64(info.pbi_start_tvsec) * 1_000_000
            + Int64(info.pbi_start_tvusec)
    }
}

public protocol ProcessAncestryProviding: Sendable {
    func ancestry(ofPID pid: Int32, maximumDepth: Int) -> [Int32]
}

public extension ProcessAncestryProviding {
    func ancestry(ofPID pid: Int32) -> [Int32] {
        ancestry(ofPID: pid, maximumDepth: 16)
    }
}

public struct SysctlProcessAncestry: ProcessAncestryProviding {
    public init() {}

    public func ancestry(ofPID initialPID: Int32, maximumDepth: Int) -> [Int32] {
        guard initialPID > 1, maximumDepth > 0 else { return [] }
        var result: [Int32] = []
        var pid = initialPID
        var visited = Set<Int32>()
        while pid > 1, result.count < maximumDepth, visited.insert(pid).inserted {
            result.append(pid)
            guard let info = processBSDInfo(of: pid) else { break }
            let parent = Int32(info.pbi_ppid)
            guard parent > 1 else { break }
            pid = parent
        }
        return result
    }
}

/// The process table as a parent to children map. Built once per scan and
/// shared across sessions, to corroborate that a task a provider reported as
/// running still has a process of its own (ADR-022).
public protocol ProcessChildTableProviding: Sendable {
    func childTable() -> [Int32: [Int32]]
}

/// Reads the parent links of the process table via libproc. Bounded in table
/// size; an unreadable or truncated table (more than `maxProcesses`) yields
/// fewer or no children, which callers read as "no corroboration", never as
/// evidence.
public struct LibprocProcessChildTable: ProcessChildTableProviding {
    static let maxProcesses = 4_096

    public init() {}

    public func childTable() -> [Int32: [Int32]] {
        var pids = [Int32](repeating: 0, count: Self.maxProcesses)
        // `proc_listallpids` takes the buffer size in bytes and returns the
        // number of PIDs written, not bytes.
        let written = proc_listallpids(
            &pids, Int32(Self.maxProcesses * MemoryLayout<Int32>.stride))
        guard written > 0 else { return [:] }
        var children: [Int32: [Int32]] = [:]
        for pid in pids.prefix(min(Int(written), Self.maxProcesses)) where pid > 1 {
            guard let info = processBSDInfo(of: pid) else { continue }
            children[Int32(info.pbi_ppid), default: []].append(pid)
        }
        return children
    }
}

/// Fixed-size libproc query shared by the live local-source probes. The public
/// `Sysctl…` type names remain for source compatibility with existing clients.
private func processBSDInfo(of pid: Int32) -> proc_bsdinfo? {
    var info = proc_bsdinfo()
    let expected = Int32(MemoryLayout<proc_bsdinfo>.stride)
    let received = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, expected)
    guard received == expected, Int32(info.pbi_pid) == pid else { return nil }
    return info
}
