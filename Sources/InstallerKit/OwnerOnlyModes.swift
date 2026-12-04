import Darwin
import Foundation

/// Owner-only modes for the provider files AISM writes into. Codex's
/// `config.toml` carries the OTLP bearer token and `hooks.json` the relay
/// command line, so neither the files nor their directory may be readable or
/// writable by another local user. A symlink chain is resolved and the rule
/// applies to its final target, so a dotfile setup keeps its link. The
/// target's own directory is left alone: it is the user's (a dotfiles folder,
/// possibly the home), and the owner-only file mode already keeps the token
/// unreadable there.
enum OwnerOnlyModes {
    enum Kind: Sendable {
        case file
        case directory
    }

    enum Outcome: Sendable, Equatable {
        /// Absent, or already owner-only.
        case ownerOnly
        /// A wider mode was narrowed to its owner bits.
        case repaired
        /// Still open to others, or not something AISM may narrow.
        case unsafe
    }

    /// The state of `url` once this returns. With `repair` a wider mode on an
    /// object the user owns is narrowed to its owner bits; without it the
    /// check only reads. A foreign owner, an unexpected file type or a failed
    /// `fchmod` answers `unsafe`.
    static func ensure(
        _ url: URL, kind: Kind, repair: Bool, owner: uid_t = getuid()
    ) -> Outcome {
        guard let resolved = realpath(url.path, nil) else {
            return errno == ENOENT ? .ownerOnly : .unsafe
        }
        defer { free(resolved) }
        // O_NOFOLLOW: a link swapped in after `realpath` fails the open
        // instead of redirecting the chmod.
        let descriptor = open(resolved, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return .unsafe }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_uid == owner else { return .unsafe }
        let expected = kind == .file ? S_IFREG : S_IFDIR
        guard info.st_mode & S_IFMT == expected else { return .unsafe }
        let mode = info.st_mode & 0o7777
        guard mode & 0o077 != 0 else { return .ownerOnly }
        guard repair else { return .unsafe }
        return fchmod(descriptor, mode & 0o700) == 0 ? .repaired : .unsafe
    }

    enum WriteError: Error, Equatable {
        /// A link that does not resolve, or a target that is not a regular
        /// file of the user.
        case unsafeTarget
    }

    /// Replaces the content of `url` in one `rename` with a file that is
    /// owner-only before its first byte, whatever the umask. Foundation's
    /// atomic write applies the mode only after the data and swaps a symlink
    /// for a regular file; here a link is written through to its final
    /// target, so a dotfile setup keeps its link and no old token stays
    /// behind in the target. A link that does not resolve, or a target that
    /// is not a regular file of `owner`, is refused and left as it is.
    static func write(
        _ data: Data,
        to url: URL,
        owner: uid_t = getuid(),
        mode: mode_t = 0o600
    ) throws {
        guard mode & 0o077 == 0 else { throw WriteError.unsafeTarget }
        let target = try writeTarget(for: url, owner: owner)
        let directory = target.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        let temporary = directory.appendingPathComponent(
            ".\(target.lastPathComponent).\(UUID().uuidString)")
        let descriptor = open(
            temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode)
        guard descriptor >= 0 else { throw posixError(errno) }
        // The umask narrows the mode `open` applies; `fchmod` sets the exact
        // owner-only mode before a byte is written.
        var failure = fchmod(descriptor, mode) == 0 ? 0 : errno
        if failure == 0 { failure = writeAll(data, to: descriptor) }
        if close(descriptor) != 0, failure == 0 { failure = errno }
        if failure == 0, rename(temporary.path, target.path) != 0 { failure = errno }
        guard failure == 0 else {
            unlink(temporary.path)
            throw posixError(failure)
        }
    }

    private static func writeTarget(for url: URL, owner: uid_t) throws -> URL {
        var link = stat()
        guard lstat(url.path, &link) == 0 else {
            guard errno == ENOENT else { throw posixError(errno) }
            return url
        }
        if link.st_mode & S_IFMT != S_IFLNK {
            guard link.st_uid == owner, link.st_mode & S_IFMT == S_IFREG else {
                throw WriteError.unsafeTarget
            }
            return url
        }
        guard let resolved = realpath(url.path, nil) else { throw WriteError.unsafeTarget }
        defer { free(resolved) }
        var info = stat()
        guard lstat(resolved, &info) == 0, info.st_uid == owner,
            info.st_mode & S_IFMT == S_IFREG
        else { throw WriteError.unsafeTarget }
        return URL(fileURLWithPath: String(cString: resolved))
    }

    /// 0 once every byte is written, otherwise the `errno` of the failed write.
    private static func writeAll(_ data: Data, to descriptor: Int32) -> Int32 {
        data.withUnsafeBytes { buffer -> Int32 in
            var offset = 0
            while offset < buffer.count {
                let written = Darwin.write(
                    descriptor, buffer.baseAddress! + offset, buffer.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    return errno
                }
                offset += written
            }
            return 0
        }
    }

    private static func posixError(_ code: Int32) -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }
}
