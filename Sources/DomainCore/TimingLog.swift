import Darwin
import Foundation

/// Opt-in timing probe for release measurements. It is disabled unless
/// `AISM_TIMING_LOG` names a file and records only a fixed stage, an opaque
/// event identifier and host-monotonic seconds, never event content.
public final class TimingLog: @unchecked Sendable {
    public static let shared = TimingLog(
        path: ProcessInfo.processInfo.environment["AISM_TIMING_LOG"])

    private let path: String?
    private let lock = NSLock()

    public init(path: String?) {
        guard let path, !path.isEmpty else {
            self.path = nil
            return
        }
        self.path = path
        if let descriptor = Self.openOwnedRegularLogFile(at: path) {
            close(descriptor)
        }
    }

    public func record(_ stage: String, id: String) {
        guard let path,
            Self.isSafeComponent(stage),
            Self.isSafeComponent(id)
        else { return }
        let line = String(
            format: "%@\t%@\t%.6f\n",
            locale: Locale(identifier: "en_US_POSIX"),
            stage, id, ProcessInfo.processInfo.systemUptime)
        let bytes = Array(line.utf8)

        lock.lock()
        defer { lock.unlock() }
        guard let descriptor = Self.openOwnedRegularLogFile(at: path) else { return }
        defer { close(descriptor) }
        _ = bytes.withUnsafeBytes { buffer in
            write(descriptor, buffer.baseAddress, buffer.count)
        }
    }

    private static func openOwnedRegularLogFile(at path: String) -> Int32? {
        let descriptor = open(
            path,
            O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK,
            0o600)
        guard descriptor >= 0 else { return nil }
        var info = stat()
        guard fstat(descriptor, &info) == 0,
            (info.st_mode & S_IFMT) == S_IFREG,
            info.st_uid == geteuid()
        else {
            close(descriptor)
            return nil
        }
        _ = fchmod(descriptor, 0o600)
        return descriptor
    }

    private static func isSafeComponent(_ value: String) -> Bool {
        !value.isEmpty
            && value.utf8.allSatisfy {
                ($0 >= 48 && $0 <= 57)
                    || ($0 >= 65 && $0 <= 90)
                    || ($0 >= 97 && $0 <= 122)
                    || $0 == 45 || $0 == 46 || $0 == 95
            }
    }
}
