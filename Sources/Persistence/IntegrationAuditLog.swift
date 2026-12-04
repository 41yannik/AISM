import Foundation

/// One automatic-repair decision, recorded so a change the app made to a file
/// it does not own stays auditable. Deliberately content-free beyond fixed
/// identifiers and a backup FILE NAME; never a full path, never settings data.
public struct IntegrationRepairRecord: Codable, Equatable, Sendable {
    public var at: Date
    /// Fixed identifier of the state that triggered the decision, e.g.
    /// "brokenTarget.missing", "pointsElsewhere", "notInstalled".
    public var previous: String
    /// "repaired" | "unchanged" | "failed.<reason>"
    public var outcome: String
    /// Last path component only.
    public var backupFileName: String?
    /// "launch" | "healthRefresh" | "wake" | "manual"
    public var trigger: String

    public init(
        at: Date, previous: String, outcome: String,
        backupFileName: String?, trigger: String
    ) {
        self.at = at
        self.previous = previous
        self.outcome = outcome
        self.backupFileName = backupFileName
        self.trigger = trigger
    }

    public var repaired: Bool { outcome == "repaired" }
}

/// Bounded, owner-only JSON log next to the state file. Every operation is
/// best effort: an unwritable audit log must never block or fail a repair.
public struct IntegrationAuditLog: Sendable {
    public static let maxRecords = 20

    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public func read() -> [IntegrationRepairRecord] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let records = try? decoder.decode([IntegrationRepairRecord].self, from: data) else {
            return []
        }
        return Array(records.suffix(Self.maxRecords))
    }

    /// Appends and truncates to the newest `maxRecords`. Returns false when the
    /// record could not be persisted; the caller reports the repair either way.
    @discardableResult
    public func append(_ record: IntegrationRepairRecord) -> Bool {
        var records = read()
        records.append(record)
        records = Array(records.suffix(Self.maxRecords))

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(records) else { return false }

        let directory = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        guard (try? data.write(to: url, options: .atomic)) != nil else { return false }
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o600], ofItemAtPath: url.path)
        return true
    }

    /// Part of "delete local session data": the log names session-independent
    /// facts only, but it still records when this machine was active.
    public func removeAll() throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }
}
