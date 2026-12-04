import Foundation

/// The one place that writes and bounds the backup copies AISM makes before it
/// changes a configuration file it does not own.
///
/// Three call sites used to carry their own near-identical copy step and none
/// of them ever removed anything, so the copies grew without end: 391 files,
/// about 130 MB, had accumulated under `~/.claude/` on the reference machine by
/// 2026-08-17.
///
/// Two rules keep that bounded without ever risking a file that is not ours:
/// only the newest `keep` copies of a given target survive, and a copy that
/// would duplicate the newest one is not written at all. Deletion is restricted
/// to the exact name shape this type produces, verified component by component
/// rather than by a prefix match, because the same directory holds foreign
/// backups such as `settings.backup-pre-devkit-2026.json`.
enum ManagedBackup {

    /// How many of our own copies survive per target file. Operator decision of
    /// 2026-08-18: enough to step back through a few bad writes, and a hard
    /// bound where there was none.
    static let keep = 5

    /// Copies `url` aside, prunes our older copies of it, and returns the new
    /// copy, or `nil` when nothing was written.
    ///
    /// - Parameter replacementData: content to store instead of the file's own,
    ///   used where the caller already knows the bytes it is about to replace.
    /// - Parameter backupDirectory: an already verified private directory outside
    ///   a provider's autoload surface. Nil retains the original adjacent policy.
    @discardableResult
    static func write(
        for url: URL,
        now: Date,
        replacementData: Data? = nil,
        backupDirectory: URL? = nil
    ) throws -> URL? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }

        let payload: Data
        if let replacementData {
            payload = replacementData
        } else {
            payload = try Data(contentsOf: url)
        }

        let backupTarget = backupDirectory.map { $0.appendingPathComponent(url.lastPathComponent) } ?? url
        let regularFilesOnly = backupDirectory != nil

        // An unchanged state is already backed up. Copying it again is how a
        // repeating repair loop fills a directory with identical files.
        if let newest = existingBackups(for: backupTarget, regularFilesOnly: regularFilesOnly).first,
            let previous = try? Data(contentsOf: newest.url),
            previous == payload
        {
            return nil
        }

        let backup = backupURL(for: backupTarget, stamp: Int(now.timeIntervalSince1970))
        try OwnerOnlyModes.write(payload, to: backup)

        prune(for: backupTarget, regularFilesOnly: regularFilesOnly)
        return backup
    }

    /// Removes all but the newest `keep` of our own copies of `url`.
    static func prune(for url: URL, regularFilesOnly: Bool = false) {
        let ours = existingBackups(for: url, regularFilesOnly: regularFilesOnly)
        guard ours.count > keep else { return }
        for backup in ours.dropFirst(keep) {
            var info = stat()
            guard lstat(backup.url.path, &info) == 0,
                (info.st_mode & S_IFMT) == S_IFREG
            else { continue }
            try? FileManager.default.removeItem(at: backup.url)
        }
    }

    // MARK: Naming

    /// Distinct from the pre-cap `backup-` on purpose; see the type comment.
    static let namePrefix = "aism-backup-"

    private static func backupURL(for url: URL, stamp: Int) -> URL {
        let suffix = "\(namePrefix)\(stamp)-\(UUID().uuidString)"
        let base = url.deletingPathExtension()
        let ext = url.pathExtension
        return ext.isEmpty
            ? base.appendingPathExtension(suffix)
            : base.appendingPathExtension("\(suffix).\(ext)")
    }

    private struct Backup {
        let url: URL
        let stamp: Int
    }

    /// Our own copies of `url`, newest first. Ordering is by the stamp in the
    /// name and falls back to the file's creation date only to break a tie,
    /// because the stamp has one-second resolution.
    private static func existingBackups(for url: URL, regularFilesOnly: Bool = false) -> [Backup] {
        let directory = url.deletingLastPathComponent()
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        guard
            let names = try? FileManager.default.contentsOfDirectory(
                atPath: directory.path)
        else { return [] }

        return
            names
            .compactMap { name -> Backup? in
                guard let stamp = stamp(ofManagedBackup: name, base: base, ext: ext) else {
                    return nil
                }
                let candidate = directory.appendingPathComponent(name)
                if regularFilesOnly {
                    guard let attributes = try? FileManager.default.attributesOfItem(atPath: candidate.path),
                        attributes[.type] as? FileAttributeType == .typeRegular
                    else { return nil }
                }
                return Backup(url: candidate, stamp: stamp)
            }
            .sorted { left, right in
                if left.stamp != right.stamp { return left.stamp > right.stamp }
                return creationDate(of: left.url) > creationDate(of: right.url)
            }
    }

    private static func creationDate(of url: URL) -> Date {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.creationDate] as? Date)
            .flatMap { $0 } ?? .distantPast
    }

    /// Returns the stamp when `name` is exactly
    /// `<base>.aism-backup-<digits>-<uuid>` plus the target's extension, and
    /// `nil` for anything else. Every component is checked: a prefix match alone
    /// would also select foreign files such as
    /// `settings.backup-pre-devkit-2026.json`, which AISM never created and
    /// must never delete. The `aism-` part additionally excludes the copies
    /// written before this type existed, which E3 puts out of scope.
    static func stamp(ofManagedBackup name: String, base: String, ext: String) -> Int? {
        var remainder = name

        if ext.isEmpty {
            guard !remainder.hasSuffix(".") else { return nil }
        } else {
            guard remainder.hasSuffix(".\(ext)") else { return nil }
            remainder.removeLast(ext.count + 1)
        }

        let prefix = "\(base).\(namePrefix)"
        guard remainder.hasPrefix(prefix) else { return nil }
        remainder.removeFirst(prefix.count)

        // What is left must be `<digits>-<uuid>`. The UUID is fixed width, so
        // the split point is unambiguous even though the stamp is not.
        let uuidLength = 36
        guard remainder.count > uuidLength + 1 else { return nil }
        let uuidStart = remainder.index(remainder.endIndex, offsetBy: -uuidLength)
        let uuidPart = String(remainder[uuidStart...])
        let separatorIndex = remainder.index(before: uuidStart)
        guard remainder[separatorIndex] == "-" else { return nil }
        guard UUID(uuidString: uuidPart) != nil else { return nil }

        let stampPart = String(remainder[remainder.startIndex..<separatorIndex])
        guard !stampPart.isEmpty, stampPart.allSatisfy(\.isNumber) else { return nil }
        return Int(stampPart)
    }
}
