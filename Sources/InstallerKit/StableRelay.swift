import Darwin
import Foundation

/// A copy of the relay that lives beside the event socket instead of inside
/// the app bundle. Provider hooks name this copy, so deleting, moving or
/// rebuilding the bundle no longer breaks them.
///
/// The measured failure this exists for (2026-10-01): an app launched from a
/// git worktree's `dist/` wrote that path into every provider configuration.
/// The worktree was deleted while the app kept running, every hook failed
/// silently, and repair could only rewrite the same dead path, because the
/// only source of "the expected command" was the deleted bundle itself.
public final class StableRelay: @unchecked Sendable {
    public static let fileName = "aism-relay"

    public enum SyncResult: Equatable, Sendable {
        /// The copy already matched the source, or the source is gone and the
        /// existing copy is kept.
        case current
        case installed
        /// The bundle was deleted after launch; the copy was rebuilt from the
        /// descriptor held since the first sync.
        case restoredFromRetainedSource
        /// No usable copy and nothing to build one from.
        case unavailable
    }

    public let destination: URL
    private let lock = NSLock()
    /// Held for the process lifetime: a deleted file stays readable through an
    /// open descriptor, so the copy can be restored even after the bundle that
    /// launched this process is gone.
    private var retainedSource: FileHandle?
    private var retainedIdentity: FileIdentity?

    public init(directory: URL) {
        destination = directory.appendingPathComponent("bin", isDirectory: true)
            .appendingPathComponent(Self.fileName)
    }

    /// The default location: `bin/` in the socket's own 0700 directory, which
    /// also keeps acceptance-test instances with an isolated socket away from
    /// the real copy.
    public static func beside(socketPath: String) -> StableRelay {
        StableRelay(directory: URL(fileURLWithPath: socketPath).deletingLastPathComponent())
    }

    public var isUsable: Bool {
        lock.lock(); defer { lock.unlock() }
        return Self.isExecutableRegularFile(destination.path)
    }

    /// Makes `destination` an executable copy of `source`. Cheap when nothing
    /// changed: an unchanged copy costs two `lstat` calls, so callers may run
    /// it on every health tick.
    @discardableResult
    public func sync(source: URL) -> SyncResult {
        lock.lock(); defer { lock.unlock() }
        let directory = destination.deletingLastPathComponent()
        guard prepareDirectory(directory) else { return .unavailable }

        if Self.isExecutableRegularFile(source.path), let sourceInfo = FileIdentity(path: source.path) {
            // A replaced source (new inode) is a rebuild even when size and
            // modification time happen to match the copy's.
            let sourceReplaced = retainedIdentity.map { $0.inode != sourceInfo.inode } ?? false
            retain(source: source, identity: sourceInfo)
            if !sourceReplaced,
                let current = FileIdentity(path: destination.path),
                Self.isExecutableRegularFile(destination.path),
                current.size == sourceInfo.size,
                // Tolerance: a Date round trip through setAttributes loses
                // nanoseconds, and an exact compare would recopy every tick.
                abs(current.modified.timeIntervalSince(sourceInfo.modified)) < 0.001
            {
                return .current
            }
            guard let data = try? Data(contentsOf: source),
                install(data, modified: sourceInfo.modified)
            else { return .unavailable }
            return .installed
        }

        if Self.isExecutableRegularFile(destination.path) { return .current }
        guard let handle = retainedSource,
            (try? handle.seek(toOffset: 0)) != nil,
            let data = try? handle.readToEnd(), !data.isEmpty,
            install(data, modified: retainedIdentity?.modified ?? Date())
        else {
            return .unavailable
        }
        return .restoredFromRetainedSource
    }

    // MARK: Helpers

    private func retain(source: URL, identity: FileIdentity) {
        // A rebuild replaces the file (new inode); follow it so a later
        // restore never resurrects an older relay.
        guard retainedIdentity?.inode != identity.inode || retainedSource == nil,
            let handle = try? FileHandle(forReadingFrom: source)
        else { return }
        try? retainedSource?.close()
        retainedSource = handle
        retainedIdentity = identity
    }

    /// Creates `bin/` with 0700 and refuses a symlinked or foreign directory:
    /// the provider tools execute whatever this path names.
    private func prepareDirectory(_ directory: URL) -> Bool {
        let manager = FileManager.default
        if (try? manager.attributesOfItem(atPath: directory.path)) == nil {
            try? manager.createDirectory(
                at: directory, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
        }
        var info = stat()
        guard lstat(directory.path, &info) == 0,
            info.st_mode & S_IFMT == S_IFDIR,
            info.st_uid == getuid()
        else { return false }
        if info.st_mode & 0o022 != 0 {
            guard chmod(directory.path, 0o700) == 0 else { return false }
        }
        return true
    }

    /// Writes a sibling temp file and renames it over the destination, so a
    /// hook firing mid-update sees either the old or the new relay, never a
    /// partial or non-executable file.
    private func install(_ data: Data, modified: Date) -> Bool {
        let manager = FileManager.default
        let temporary = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(Self.fileName).\(UUID().uuidString)")
        guard
            manager.createFile(
                atPath: temporary.path, contents: data,
                attributes: [.posixPermissions: 0o755])
        else { return false }
        try? manager.setAttributes([.modificationDate: modified], ofItemAtPath: temporary.path)
        guard rename(temporary.path, destination.path) == 0 else {
            try? manager.removeItem(at: temporary)
            return false
        }
        return true
    }

    static func isExecutableRegularFile(_ path: String) -> Bool {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return false }
        return access(path, X_OK) == 0
    }

    struct FileIdentity: Equatable {
        var inode: UInt64
        var size: Int64
        var modified: Date

        init?(path: String) {
            var info = stat()
            guard lstat(path, &info) == 0 else { return nil }
            inode = UInt64(info.st_ino)
            size = Int64(info.st_size)
            modified = Date(
                timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec)
                    + TimeInterval(info.st_mtimespec.tv_nsec) / 1_000_000_000)
        }
    }
}
