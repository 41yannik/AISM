import Darwin
import Foundation

/// Owner-only, size-capped NDJSON overflow file for hook events that could not
/// reach a running app.
///
/// Without it, `Relay.run` discarded the send result: every event fired while
/// the app was down was lost forever, and semantic states the transcript
/// cannot reconstruct (a pending permission request) disappeared with it.
///
/// The write path runs inside a hook and therefore never blocks past its
/// budget and never fails the caller. Overflow drops the NEWEST line rather
/// than rewriting the file: a hook process must not do bulk I/O.
public enum EventSpool {
    /// Hard upper bound on bytes read from disk regardless of caller config.
    public static let hardMaximumReadBytes = 16 * 1_048_576

    public struct Config: Sendable {
        public var url: URL
        public var maxBytes: Int
        public var appendBudget: TimeInterval

        public init(url: URL, maxBytes: Int = 1_048_576, appendBudget: TimeInterval = 0.05) {
            self.url = url
            self.maxBytes = maxBytes
            self.appendBudget = appendBudget
        }

        /// Derived from the socket PATH, not just its directory: the spool
        /// belongs to one endpoint. Two hosts sharing a directory but using
        /// different sockets must never drain each other's events.
        public static func besideSocket(_ socketPath: String) -> Config {
            Config(url: URL(fileURLWithPath: socketPath + ".spool.ndjson"))
        }

        var drainingURL: URL {
            URL(fileURLWithPath: url.path + ".draining")
        }
    }

    /// Appends one NDJSON line. Returns false when the line was intentionally
    /// dropped (cap reached, lock contended, symlink/foreign file, budget exhausted).
    /// Never throws.
    @discardableResult
    public static func append(
        _ line: Data, config: Config, deadline: MonotonicDeadline
    ) -> Bool {
        guard !line.isEmpty, config.maxBytes > 0 else { return false }
        var payload = line
        if payload.last != 0x0A { payload.append(0x0A) }

        let fd = open(
            config.url.path,
            O_CREAT | O_WRONLY | O_APPEND | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK,
            0o600)
        guard fd >= 0 else { return false }
        defer { close(fd) }

        var initialInfo = stat()
        guard fstat(fd, &initialInfo) == 0,
            (initialInfo.st_mode & S_IFMT) == S_IFREG,
            initialInfo.st_uid == geteuid()
        else { return false }

        let budget = min(config.appendBudget, deadline.remaining)
        guard lock(fd, within: budget) else { return false }
        defer { flock(fd, LOCK_UN) }

        var info = stat()
        guard fstat(fd, &info) == 0,
            (info.st_mode & S_IFMT) == S_IFREG,
            info.st_uid == geteuid()
        else { return false }
        guard info.st_size < config.maxBytes else { return false }

        _ = fchmod(fd, 0o600)
        // O_APPEND makes a single write atomic against concurrent relays, and
        // wire lines are capped at 32 KB by the server contract.
        return payload.withUnsafeBytes { raw -> Bool in
            write(fd, raw.baseAddress, raw.count) == raw.count
        }
    }

    /// Atomically claims the spool for draining and returns its bounded content.
    /// Reads at most `min(hardMaximumReadBytes, maxBytes + 1)` tail bytes so an
    /// oversized file cannot force unbounded allocation before decoding, while
    /// still letting `SpoolDrainer` observe `data.count > config.maxBytes` and
    /// mark `truncated = true`. Refuses symlinks, non-regular files and files
    /// owned by another user.
    public static func claimForDraining(_ config: Config) -> Data? {
        let manager = FileManager.default
        let draining = config.drainingURL
        let readCap = boundedReadCap(for: config.maxBytes)

        var drainingStat = stat()
        if lstat(draining.path, &drainingStat) == 0 {
            guard isOwnedRegularStat(drainingStat),
                let orphan = readOwnedRegularTail(at: draining, maxBytes: readCap)
            else {
                // Leave `config.url` untouched when the orphan is unreadable,
                // a directory, a symlink or foreign-owned.
                return nil
            }
            var sourceStat = stat()
            if lstat(config.url.path, &sourceStat) == 0 {
                if isOwnedRegularStat(sourceStat),
                    let pending = readOwnedRegularTail(at: config.url, maxBytes: readCap)
                {
                    let combined = Data((orphan + pending).suffix(readCap))
                    do {
                        try combined.write(to: draining, options: .atomic)
                        try? manager.setAttributes(
                            [.posixPermissions: 0o600],
                            ofItemAtPath: draining.path)
                        try? manager.removeItem(at: config.url)
                    } catch {
                        return orphan
                    }
                }
            }
        } else {
            guard errno == ENOENT else { return nil }
            var sourceStat = stat()
            guard lstat(config.url.path, &sourceStat) == 0,
                isOwnedRegularStat(sourceStat)
            else { return nil }
            guard (try? manager.moveItem(at: config.url, to: draining)) != nil else { return nil }
        }
        return readOwnedRegularTail(at: draining, maxBytes: readCap)
    }

    public static func finishDraining(_ config: Config) {
        try? FileManager.default.removeItem(at: config.drainingURL)
    }

    /// Part of "delete local session data": spooled wire events carry session
    /// ids and working directories.
    public static func removeAll(_ config: Config) throws {
        let manager = FileManager.default
        for url in [config.url, config.drainingURL] {
            var info = stat()
            if lstat(url.path, &info) == 0 {
                try manager.removeItem(at: url)
            }
        }
    }

    // MARK: Helpers

    private static func boundedReadCap(for maxBytes: Int) -> Int {
        let clampedBase = min(max(1, maxBytes), hardMaximumReadBytes)
        if clampedBase < hardMaximumReadBytes {
            return clampedBase + 1
        }
        return hardMaximumReadBytes
    }

    private static func isOwnedRegularStat(_ info: stat) -> Bool {
        (info.st_mode & S_IFMT) == S_IFREG && info.st_uid == geteuid()
    }

    private static func readOwnedRegularTail(at url: URL, maxBytes: Int) -> Data? {
        guard maxBytes > 0 else { return nil }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var info = stat()
        guard fstat(fd, &info) == 0,
            isOwnedRegularStat(info),
            info.st_size >= 0
        else { return nil }

        let totalSize = Int64(info.st_size)
        if totalSize == 0 { return Data() }
        let wanted = Int(min(totalSize, Int64(maxBytes)))
        let startOffset = totalSize - Int64(wanted)
        if startOffset > 0 {
            guard lseek(fd, off_t(startOffset), SEEK_SET) == off_t(startOffset) else {
                return nil
            }
        }

        var result = Data()
        result.reserveCapacity(wanted)
        var chunk = [UInt8](repeating: 0, count: min(4_096, wanted))
        while result.count < wanted {
            let remaining = wanted - result.count
            let count = read(fd, &chunk, min(chunk.count, remaining))
            if count > 0 {
                result.append(contentsOf: chunk[0..<count])
            } else if count == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                return nil
            }
        }
        return result
    }

    private static func lock(_ fd: Int32, within budget: TimeInterval) -> Bool {
        let deadline = MonotonicDeadline(budget: budget)
        while true {
            if flock(fd, LOCK_EX | LOCK_NB) == 0 { return true }
            let remaining = deadline.remaining
            if remaining <= 0 { return false }
            let sleepMicros = min(1_000, max(100, Int(remaining * 1_000_000)))
            usleep(useconds_t(sleepMicros))
        }
    }
}
