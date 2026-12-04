import Foundation

/// Metadata of a provider's credential file from one `stat` call. The file is
/// never opened or read (ADR-021 §1, §2).
public struct CredentialFileMetadata: Equatable, Sendable {
    public let inode: UInt64
    public let size: Int64
    public let modifiedSeconds: Int
    public let modifiedNanoseconds: Int

    /// Nil when the path does not exist or cannot be stat-ed.
    public init?(path: String) {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        inode = UInt64(info.st_ino)
        size = Int64(info.st_size)
        modifiedSeconds = Int(info.st_mtimespec.tv_sec)
        modifiedNanoseconds = Int(info.st_mtimespec.tv_nsec)
    }

    /// Changes when a login rewrites or replaces the file.
    public var fingerprint: String {
        "\(inode)-\(size)-\(modifiedSeconds).\(modifiedNanoseconds)"
    }

    public var modified: Date {
        Date(
            timeIntervalSince1970: TimeInterval(modifiedSeconds)
                + TimeInterval(modifiedNanoseconds) / 1_000_000_000)
    }
}
