import Darwin
import Foundation
import DomainCore

public protocol StatePersisting: Sendable {
    func loadForWriter() -> MonitorState?
    func loadForWriterChecked() -> WriterLoadResult
    func save(_ state: MonitorState) throws
    func clearRetainedSessionData() throws
}

public extension StatePersisting {
    func loadForWriterChecked() -> WriterLoadResult {
        loadForWriter().map(WriterLoadResult.loaded) ?? .none
    }

    func clearRetainedSessionData() throws {
        try save(.empty)
    }
}

/// Versioned atomic JSON persistence. Never contains prompts or answers:
/// it only ever encodes MonitorState, whose fields are status metadata.
public struct FileStateStore: StatePersisting {
    public let fileURL: URL
    private let copyItem: @Sendable (URL, URL) throws -> Void
    private let moveItem: @Sendable (URL, URL) throws -> Void

    public init(fileURL: URL) {
        self.fileURL = fileURL
        self.copyItem = { try FileManager.default.copyItem(at: $0, to: $1) }
        self.moveItem = { try FileManager.default.moveItem(at: $0, to: $1) }
    }

    init(
        fileURL: URL,
        copyItem: @escaping @Sendable (URL, URL) throws -> Void,
        moveItem: @escaping @Sendable (URL, URL) throws -> Void
    ) {
        self.fileURL = fileURL
        self.copyItem = copyItem
        self.moveItem = moveItem
    }

    public enum InspectionResult: Equatable {
        case none, unreadable, corrupt
        case ok(MonitorState)
        case repaired(
            MonitorState,
            droppedSessionKeys: [String],
            sanitizedSessionKeys: [String],
            cappedSessionKeys: [String])
        case newerSchema(Int)
    }

    /// Strictly read-only. Safe for `aism status`; never mutates the file tree.
    /// Migrates v1 files in memory only; the file bytes are never touched. A
    /// repair is reported but not backed up here: inspection never writes;
    /// only `loadForWriterChecked` does that, since only the writer's `save`
    /// afterward would otherwise let the dropped sessions vanish unrecorded.
    public func inspect() -> InspectionResult {
        switch Self.readOwnedRegularFile(at: fileURL) {
        case .missing:
            return .none
        case .unreadableOwnedRegular, .unsafeFile:
            return .unreadable
        case .data(let data):
            switch StateMigrator.migrate(data: data) {
            case .ok(let state): return .ok(state)
            case .repaired(let state, let dropped, let sanitized, let capped):
                return .repaired(
                    state, droppedSessionKeys: dropped, sanitizedSessionKeys: sanitized,
                    cappedSessionKeys: capped)
            case .corrupt: return .corrupt
            case .newerSchema(let version): return .newerSchema(version)
            }
        }
    }

    /// Writer-only: migrates V1 to V5 files, backing up the original before
    /// returning migrated state; quarantines corrupt/unreadable files and
    /// preserves newer-schema files unchanged before returning nil. After
    /// each backup, older sidecars beyond `BackupRetentionPolicy.keepPerKind`
    /// of the same kind are pruned.
    public func loadForWriter() -> MonitorState? {
        guard case .loaded(let state) = loadForWriterChecked() else { return nil }
        return state
    }

    /// Writer load with an explicit recovery-error channel. A failed legacy
    /// backup or corrupt-file quarantine must stop startup before any save can
    /// overwrite the only recoverable input.
    public func loadForWriterChecked() -> WriterLoadResult {
        let data: Data
        switch Self.readOwnedRegularFile(at: fileURL) {
        case .missing:
            return .none
        case .unsafeFile:
            return .failed(.permissionDenied)
        case .unreadableOwnedRegular:
            do {
                try quarantine()
                return .recoveredEmpty(.unreadableStateQuarantined)
            } catch {
                return .failed(.migrationFailed)
            }
        case .data(let loadedData):
            data = loadedData
        }
        struct VersionProbe: Decodable { let schemaVersion: Int }
        let rawVersion = (try? JSONDecoder().decode(VersionProbe.self, from: data))?.schemaVersion
        switch StateMigrator.migrate(data: data) {
        case .ok(let state):
            if let rawVersion, rawVersion < MonitorState.currentSchemaVersion {
                do {
                    try backUpLegacy(version: rawVersion)
                } catch {
                    return .failed(.migrationFailed)
                }
            }
            return .loaded(state)
        case .repaired(let state, let dropped, let sanitized, let capped):
            // What was removed is only ever recoverable from this backup: the
            // caller's next `save` overwrites the live file with the repaired
            // state, which by definition no longer has it. That is as true for
            // a sanitized model label as for a dropped session, so a repair
            // without dropped keys is backed up too.
            do {
                try backUpBeforeRepair()
            } catch {
                return .failed(.migrationFailed)
            }
            return .loadedRepaired(
                state, droppedSessionKeys: dropped, sanitizedSessionKeys: sanitized,
                cappedSessionKeys: capped)
        case .corrupt:
            do {
                try quarantine()
                return .recoveredEmpty(.corruptStateQuarantined)
            } catch {
                return .failed(.migrationFailed)
            }
        case .newerSchema(let version):
            // Not damage: a newer AISM wrote this file and only that build
            // can read it. It is moved aside unchanged under its own name, not
            // a `corrupt-` one, so the user (and the newer build, after an
            // update) can tell it apart from a real quarantine.
            do {
                try preserveNewerSchema(version: version)
                return .recoveredEmpty(.newerSchemaQuarantined)
            } catch {
                return .failed(.migrationFailed)
            }
        }
    }

    private func backUpLegacy(version: Int) throws {
        let backupURL = fileURL.deletingPathExtension()
            .appendingPathExtension("v\(version)-backup-\(UUID().uuidString).json")
        try copyItem(fileURL, backupURL)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backupURL.path)
        pruneSidecars(protecting: backupURL.lastPathComponent)
    }

    /// Copies rather than moves, unlike `quarantine()`: a repair keeps the
    /// live file in place (with the offending sessions removed) instead of
    /// replacing it with empty state, so there is no move to make — only a
    /// snapshot of what the file held before the repair.
    private func backUpBeforeRepair() throws {
        let backupURL = fileURL.deletingPathExtension()
            .appendingPathExtension("repaired-\(UUID().uuidString).json")
        try copyItem(fileURL, backupURL)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backupURL.path)
        pruneSidecars(protecting: backupURL.lastPathComponent)
    }

    /// Moves, like `quarantine()`, because the next `save` would otherwise
    /// overwrite the only copy. A rename changes no byte, which is the point:
    /// the newer build must find exactly the file it wrote.
    private func preserveNewerSchema(version: Int) throws {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        let backupURL = fileURL.deletingPathExtension()
            .appendingPathExtension("newer-schema-v\(version)-\(UUID().uuidString).json")
        try moveItem(fileURL, backupURL)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backupURL.path)
        pruneSidecars(protecting: backupURL.lastPathComponent)
    }

    /// Best effort, after a backup was written: keeps the newest
    /// `BackupRetentionPolicy.keepPerKind` sidecars of each kind. Never the
    /// live file, never the backup this load just wrote, never a symlink or a
    /// file another user owns. A failure here is not a load failure; the
    /// backup that matters is already on disk.
    private func pruneSidecars(protecting newest: String) {
        let directoryURL = fileURL.deletingLastPathComponent()
        let stem = fileURL.deletingPathExtension().lastPathComponent
        guard
            let siblings = try? FileManager.default.contentsOfDirectory(
                at: directoryURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        else { return }
        var candidates: [BackupRetentionPolicy.Candidate] = []
        for sibling in siblings {
            let name = sibling.lastPathComponent
            guard BackupRetentionPolicy.kind(ofSidecar: name, stem: stem) != nil,
                let attributes = try? FileManager.default.attributesOfItem(atPath: sibling.path),
                Self.isOwnedRegularFile(attributes),
                let modified = attributes[.modificationDate] as? Date
            else { continue }
            candidates.append(.init(name: name, modifiedAt: modified))
        }
        for name in BackupRetentionPolicy.namesToPrune(
            candidates, stem: stem, protecting: [newest]
        ) {
            try? FileManager.default.removeItem(at: directoryURL.appendingPathComponent(name))
        }
    }

    /// `attributesOfItem` does not follow symlinks, so a link named like a
    /// sidecar reports `.typeSymbolicLink` here and is left alone.
    private static func isOwnedRegularFile(_ attributes: [FileAttributeKey: Any]) -> Bool {
        attributes[.type] as? FileAttributeType == .typeRegular
            && (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == geteuid()
    }

    private static let maxStateFileBytes = 64 * 1_048_576

    private enum RawFileReadResult {
        case missing
        case unreadableOwnedRegular
        case unsafeFile
        case data(Data)
    }

    private static func readOwnedRegularFile(at url: URL) -> RawFileReadResult {
        var linkInfo = stat()
        if lstat(url.path, &linkInfo) != 0 {
            return errno == ENOENT ? .missing : .unsafeFile
        }
        guard (linkInfo.st_mode & S_IFMT) == S_IFREG,
            linkInfo.st_uid == geteuid()
        else {
            return .unsafeFile
        }

        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else {
            if errno == ENOENT { return .missing }
            if errno == ELOOP { return .unsafeFile }
            return .unreadableOwnedRegular
        }
        defer { close(fd) }

        var openInfo = stat()
        guard fstat(fd, &openInfo) == 0,
            (openInfo.st_mode & S_IFMT) == S_IFREG,
            openInfo.st_uid == geteuid()
        else {
            return .unsafeFile
        }
        guard openInfo.st_size >= 0,
            openInfo.st_size <= off_t(maxStateFileBytes)
        else {
            return .unreadableOwnedRegular
        }

        let targetBytes = Int(openInfo.st_size)
        if targetBytes == 0 { return .data(Data()) }
        var result = Data()
        result.reserveCapacity(targetBytes)
        var chunk = [UInt8](repeating: 0, count: min(16_384, max(1, targetBytes)))
        while result.count <= maxStateFileBytes {
            let count = read(fd, &chunk, chunk.count)
            if count > 0 {
                result.append(contentsOf: chunk[0..<count])
            } else if count == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                return .unreadableOwnedRegular
            }
        }
        guard result.count <= maxStateFileBytes else {
            return .unreadableOwnedRegular
        }
        return .data(result)
    }

    /// `load` refuses a symlink or a foreign file; a save must not replace it.
    private func requireReplaceableTarget() throws {
        var info = stat()
        if lstat(fileURL.path, &info) != 0 {
            guard errno == ENOENT else { throw PersistenceError(.permissionDenied) }
            return
        }
        guard (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == geteuid()
        else { throw PersistenceError(.permissionDenied) }
    }

    public func save(_ state: MonitorState) throws {
        try requireReplaceableTarget()
        let directoryURL = fileURL.deletingLastPathComponent()
        do {
            var dirInfo = stat()
            if stat(directoryURL.path, &dirInfo) != 0
                || (dirInfo.st_mode & S_IFMT) != S_IFDIR
                || (dirInfo.st_mode & 0o777) != 0o700
            {
                try FileManager.default.createDirectory(
                    at: directoryURL, withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700])
                try FileManager.default.setAttributes(
                    [.posixPermissions: 0o700],
                    ofItemAtPath: directoryURL.path
                )
            }
        } catch { throw PersistenceError(Self.classify(error)) }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let data: Data
        do { data = try encoder.encode(state) } catch { throw PersistenceError(.encodingFailed) }
        do {
            try data.write(to: fileURL, options: .atomic)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: fileURL.path
            )
        } catch { throw PersistenceError(Self.classify(error)) }
    }

    /// Diagnostic siblings next to `state.json`. Exact basename only; never a prefix.
    static let ownedDiagnosticBasenames: Set<String> = [
        "integration-audit.json",
        "fusion-shadow.json",
        "fusion-shadow-codex.json",
        "navigation-outcomes.json",
    ]

    /// Removes this state's migration/quarantine sidecars and owned diagnostic
    /// logs, then atomically replaces the live file with an empty state.
    /// Files with any other base name, and any symlink, are not touched.
    public func clearRetainedSessionData() throws {
        try requireReplaceableTarget()
        let directoryURL = fileURL.deletingLastPathComponent()
        let stem = fileURL.deletingPathExtension().lastPathComponent
        // Every sidecar kind holds session data verbatim: a repair backup
        // carries whatever the dropped session carried (cwd, provider
        // identifiers), a newer-schema copy carries every session the newer
        // build had. "Delete local session data" must remove them all, or the
        // deletion it promised would still be sitting on disk.
        do {
            let siblings = try FileManager.default.contentsOfDirectory(
                at: directoryURL,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles])
            for candidate in siblings {
                let name = candidate.lastPathComponent
                let ownedSidecar = BackupRetentionPolicy.kind(ofSidecar: name, stem: stem) != nil
                let ownedDiagnostic = Self.ownedDiagnosticBasenames.contains(name)
                guard ownedSidecar || ownedDiagnostic else { continue }
                // A sibling that vanished mid-sweep is already gone; it must not
                // end the sweep and leave the remaining owned files behind.
                do {
                    let attributes = try FileManager.default.attributesOfItem(atPath: candidate.path)
                    guard Self.isOwnedRegularFile(attributes) else { continue }
                    try FileManager.default.removeItem(at: candidate)
                } catch let error as CocoaError
                    where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile
                {
                    continue
                }
            }
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            // No state directory means no historical files to remove.
        } catch {
            throw PersistenceError(Self.classify(error))
        }
        try save(.empty)
    }

    static func classify(_ error: Error) -> PersistenceIssue {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain {
            switch ns.code {
            case NSFileWriteNoPermissionError: return .permissionDenied
            case NSFileWriteOutOfSpaceError: return .diskFull
            default: return .atomicReplaceFailed
            }
        }
        if ns.domain == NSPOSIXErrorDomain {
            if ns.code == Int(EACCES) || ns.code == Int(EPERM) { return .permissionDenied }
            if ns.code == Int(ENOSPC) { return .diskFull }
        }
        return .unknown
    }

    private func quarantine() throws {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        let backupURL = fileURL.deletingPathExtension()
            .appendingPathExtension("corrupt-\(UUID().uuidString).json")
        try moveItem(fileURL, backupURL)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backupURL.path)
        pruneSidecars(protecting: backupURL.lastPathComponent)
    }
}
