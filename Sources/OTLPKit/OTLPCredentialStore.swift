import Darwin
import Foundation

/// The OTLP bearer token lives exactly as long as one bound receiver: a start
/// makes a fresh value, persists it only once the listener is ready, and a
/// clean stop removes it. A file that is present therefore names the token of
/// a receiver that is (or, after a crash, was) live; the next start deletes
/// it before it binds. The value is never written to state, logs, backups or reports.
public enum OTLPCredentialStore {
    public static func makeToken() -> String {
        UUID().uuidString.replacingOccurrences(of: "-", with: "")
            + UUID().uuidString.replacingOccurrences(of: "-", with: "")
    }

    /// The persisted token, or nil when none is present or it is truncated.
    public static func load(at url: URL) -> String? {
        guard
            let value = try? String(contentsOf: url, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines),
            value.count >= 32
        else { return nil }
        return value
    }

    /// Replaces the token atomically. `open` creates the temporary file with
    /// mode 0600 before a byte is written (`FileManager.createFile` would
    /// apply its attributes only after the data), so no reader ever sees the
    /// token under a wider mode, and `rename` swaps it in as one step.
    public static func persist(_ token: String, at url: URL) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        let temporary = directory.appendingPathComponent(
            ".\(url.lastPathComponent).\(UUID().uuidString)")
        let descriptor = open(
            temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        // The umask narrows the mode `open` applies; `fchmod` makes it exactly
        // 0600, still before the token is written.
        guard fchmod(descriptor, 0o600) == 0 else {
            let code = errno
            close(descriptor)
            try? FileManager.default.removeItem(at: temporary)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        let bytes = Array((token + "\n").utf8)
        let written = bytes.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }
        let writeError = errno
        close(descriptor)
        guard written == bytes.count else {
            try? FileManager.default.removeItem(at: temporary)
            throw POSIXError(POSIXErrorCode(rawValue: writeError) ?? .EIO)
        }
        guard rename(temporary.path, url.path) == 0 else {
            let code = errno
            try? FileManager.default.removeItem(at: temporary)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
    }

    /// Removes the token. A missing file is already the wanted state.
    public static func invalidate(at url: URL) {
        try? FileManager.default.removeItem(at: url)
    }
}
