import XCTest
import DomainCore
@testable import Persistence

final class PersistenceTests: XCTestCase {

    private var directory: URL!
    private var fileURL: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-persistence-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        fileURL = directory.appendingPathComponent("state.json")
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    private func makeState() -> MonitorState {
        let at = Date(timeIntervalSince1970: 1_000_000)
        var state = MonitorState.empty
        state.sessions["claude-code#s1"] = SessionRecordV2(
            identity: SessionIdentity(
                key: SessionKey(provider: "claude-code", providerSessionID: "s1"),
                process: nil),
            evidence: SessionEvidence(
                providerStatus: ProviderStatusEvidence(
                    activity: .working, source: .hook, confidence: .exact,
                    observedAt: at, activitySince: at, ingestSequence: 1, terminal: false),
                liveness: LivenessEvidence(assessment: .live, source: .hook, observedAt: at),
                attention: AttentionEvidence(state: .seen, source: .hook, observedAt: at),
                windowBinding: nil,
                metadata: MetadataEvidence(
                    cwd: "/tmp/proj", tty: nil, parentPID: nil,
                    processTree: [], lastObservedAt: at, closedAt: nil)),
            history: BoundedEventHistory(entries: []))
        state.appliedSequence = 1
        return state
    }

    private func backupFiles() throws -> [URL] {
        try FileManager.default
            .contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.contains("corrupt") }
    }

    private func repairBackupFiles() throws -> [URL] {
        try FileManager.default
            .contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.contains("repaired") }
    }

    func testSaveThenLoadForWriterRoundTrips() throws {
        let store = FileStateStore(fileURL: fileURL)
        let state = makeState()
        try store.save(state)
        XCTAssertEqual(store.loadForWriter(), state)
    }

    func testLoadMissingFileReturnsNilWithoutBackup() throws {
        let store = FileStateStore(fileURL: fileURL)
        XCTAssertEqual(store.inspect(), .none)
        XCTAssertNil(store.loadForWriter())
        XCTAssertTrue(try backupFiles().isEmpty)
    }

    func testInspectNeverQuarantinesCorruptFile() throws {
        try Data("not json".utf8).write(to: fileURL)
        let store = FileStateStore(fileURL: fileURL)
        XCTAssertEqual(store.inspect(), .corrupt)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))  // untouched
        XCTAssertTrue(try backupFiles().isEmpty)
    }

    func testLoadForWriterQuarantinesCorruptFileWithUUIDBackup() throws {
        try Data("not json".utf8).write(to: fileURL)
        let store = FileStateStore(fileURL: fileURL)
        XCTAssertNil(store.loadForWriter())
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
        let backups = try backupFiles()
        XCTAssertEqual(backups.count, 1)
        let attributes = try FileManager.default.attributesOfItem(atPath: backups[0].path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }

    func testCheckedLoadReportsVisibleCorruptRecovery() throws {
        try Data("not json".utf8).write(to: fileURL)
        let result = FileStateStore(fileURL: fileURL).loadForWriterChecked()
        XCTAssertEqual(result, .recoveredEmpty(.corruptStateQuarantined))
    }

    func testCorruptFileContentsArePreservedInBackup() throws {
        try Data("not json {{{".utf8).write(to: fileURL)
        let store = FileStateStore(fileURL: fileURL)
        XCTAssertNil(store.loadForWriter())
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
        let backups = try backupFiles()
        XCTAssertEqual(backups.count, 1)
        XCTAssertEqual(try Data(contentsOf: backups[0]), Data("not json {{{".utf8))
    }

    func testQuarantineFailureIsExplicitAndPreservesCorruptOriginal() throws {
        struct MoveFailure: Error {}
        let original = Data("not json {{{".utf8)
        try original.write(to: fileURL)
        let store = FileStateStore(
            fileURL: fileURL,
            copyItem: { try FileManager.default.copyItem(at: $0, to: $1) },
            moveItem: { _, _ in throw MoveFailure() }
        )

        XCTAssertEqual(store.loadForWriterChecked(), .failed(.migrationFailed))
        XCTAssertEqual(try Data(contentsOf: fileURL), original)
        XCTAssertTrue(try backupFiles().isEmpty)
    }

    /// End to end through the real file store: one broken session must not
    /// take the valid one down with it, and the pre-repair file must survive
    /// as a backup — this is the actual mechanism the five real 2026-07/08
    /// data-loss incidents are fixed by.
    func testLoadForWriterRepairsInvalidSessionAndBacksUpTheOriginal() throws {
        var state = makeState()
        let broken = state.sessions["claude-code#s1"]!
        state.sessions["claude-code#broken"] = broken  // dictionary key != identity.key.storageKey
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let original = try encoder.encode(state)
        try original.write(to: fileURL)

        let store = FileStateStore(fileURL: fileURL)
        guard
            case .loadedRepaired(let repaired, let dropped, let sanitized, _) =
                store.loadForWriterChecked()
        else {
            return XCTFail("one broken session among valid ones must repair, not quarantine or fail")
        }
        XCTAssertEqual(dropped, ["claude-code#broken"])
        XCTAssertTrue(sanitized.isEmpty)
        XCTAssertEqual(repaired.sessions.count, 1)
        XCTAssertNotNil(repaired.sessions["claude-code#s1"], "the valid session must survive")

        // The live file is left as-is; only the caller's next `save` rewrites
        // it with the repaired state. The backup exists independently of that.
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
        let backups = try repairBackupFiles()
        XCTAssertEqual(backups.count, 1)
        XCTAssertEqual(
            try Data(contentsOf: backups[0]), original,
            "the backup must hold the pre-repair bytes verbatim")
        let attributes = try FileManager.default.attributesOfItem(atPath: backups[0].path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }

    func testCheckedLoadReportsInvalidSessionsDroppedRecovery() throws {
        var state = makeState()
        let broken = state.sessions["claude-code#s1"]!
        state.sessions["claude-code#broken"] = broken
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(state).write(to: fileURL)

        guard
            case .loadedRepaired(_, let dropped, _, _) =
                FileStateStore(fileURL: fileURL).loadForWriterChecked()
        else {
            return XCTFail("expected a repaired load")
        }
        XCTAssertEqual(dropped, ["claude-code#broken"])
    }

    /// A repair-backup failure must stop startup before any save can overwrite
    /// the only recoverable copy — the same rule `backUpLegacy` already
    /// follows for a legacy-schema migration.
    func testRepairBackupFailureIsExplicitAndPreservesTheOriginal() throws {
        struct CopyFailure: Error {}
        var state = makeState()
        let broken = state.sessions["claude-code#s1"]!
        state.sessions["claude-code#broken"] = broken
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let original = try encoder.encode(state)
        try original.write(to: fileURL)
        let store = FileStateStore(
            fileURL: fileURL,
            copyItem: { _, _ in throw CopyFailure() },
            moveItem: { try FileManager.default.moveItem(at: $0, to: $1) }
        )

        XCTAssertEqual(store.loadForWriterChecked(), .failed(.migrationFailed))
        XCTAssertEqual(try Data(contentsOf: fileURL), original)
        XCTAssertTrue(try repairBackupFiles().isEmpty)
    }

    func testInspectReportsNewerSchema() throws {
        var s = makeState(); s.schemaVersion = 999
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601
        try e.encode(s).write(to: fileURL)
        XCTAssertEqual(FileStateStore(fileURL: fileURL).inspect(), .newerSchema(999))
    }

    /// A newer build's file is not damage: it is moved aside under its own
    /// `newer-schema-v<N>-` name, never into a `corrupt-` quarantine.
    func testUnknownSchemaVersionIsPreservedNotQuarantinedByLoadForWriter() throws {
        let store = FileStateStore(fileURL: fileURL)
        var state = makeState()
        state.schemaVersion = 999
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let original = try encoder.encode(state)
        try original.write(to: fileURL)
        XCTAssertNil(store.loadForWriter())
        XCTAssertTrue(try backupFiles().isEmpty, "no corrupt- sidecar for a readable newer file")
        let preserved = try FileManager.default
            .contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("state.newer-schema-v999-") }
        XCTAssertEqual(preserved.count, 1)
        XCTAssertEqual(try Data(contentsOf: try XCTUnwrap(preserved.first)), original)
    }

    func testCheckedLoadReportsNewerSchemaRecovery() throws {
        var state = makeState()
        state.schemaVersion = 999
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(state).write(to: fileURL)

        XCTAssertEqual(
            FileStateStore(fileURL: fileURL).loadForWriterChecked(),
            .recoveredEmpty(.newerSchemaQuarantined))
    }

    func testSaveCreatesIntermediateDirectories() throws {
        let nested = directory.appendingPathComponent("a/b/state.json")
        let store = FileStateStore(fileURL: nested)
        try store.save(makeState())
        XCTAssertEqual(store.loadForWriter(), makeState())
    }

    func testSaveHardensExistingDirectoryAndStateFilePermissions() throws {
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: directory.path
        )
        let store = FileStateStore(fileURL: fileURL)
        try store.save(makeState())

        let directoryAttributes = try FileManager.default.attributesOfItem(atPath: directory.path)
        let fileAttributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        XCTAssertEqual((directoryAttributes[.posixPermissions] as? NSNumber)?.intValue, 0o700)
        XCTAssertEqual((fileAttributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }

    func testSaveOverwritesAtomically() throws {
        let store = FileStateStore(fileURL: fileURL)
        try store.save(MonitorState.empty)
        try store.save(makeState())
        XCTAssertEqual(store.loadForWriter(), makeState())
    }

    func testUnreadableFileIsBackedUpAndLoadForWriterReturnsNil() throws {
        let store = FileStateStore(fileURL: fileURL)
        try store.save(makeState())
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: fileURL.path)
        // Some environments (e.g. running as root) ignore the mode; skip there.
        if FileManager.default.isReadableFile(atPath: fileURL.path) {
            throw XCTSkip("cannot make the file unreadable in this environment")
        }
        XCTAssertNil(store.loadForWriter())
        XCTAssertEqual(try backupFiles().count, 1)
    }

    func testSaveRepairsOwnerReadOnlyDirectoryBeforeWriting() throws {
        let readOnlyDir = directory.appendingPathComponent("ro", isDirectory: true)
        try FileManager.default.createDirectory(at: readOnlyDir, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: readOnlyDir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: readOnlyDir.path) }
        let store = FileStateStore(fileURL: readOnlyDir.appendingPathComponent("state.json"))
        try store.save(makeState())
        let attributes = try FileManager.default.attributesOfItem(atPath: readOnlyDir.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o700)
    }

    func testPermissionErrorsAreClassifiedForPersistenceHealth() {
        let error = NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))
        XCTAssertEqual(FileStateStore.classify(error), .permissionDenied)
    }

    func testClearRetainedSessionDataRemovesOnlyOwnedHistoryAndEmptiesState() throws {
        let store = FileStateStore(fileURL: fileURL)
        try store.save(makeState())
        let legacy = directory.appendingPathComponent("state.v1-backup-owned.json")
        let corrupt = directory.appendingPathComponent("state.corrupt-owned.json")
        let repaired = directory.appendingPathComponent("state.repaired-owned.json")
        let unrelated = directory.appendingPathComponent("other.v1-backup-keep.json")
        try Data("session-history".utf8).write(to: legacy)
        try Data("session-history".utf8).write(to: corrupt)
        try Data("session-history".utf8).write(to: repaired)
        try Data("unrelated".utf8).write(to: unrelated)

        try store.clearRetainedSessionData()

        XCTAssertEqual(store.inspect(), .ok(.empty))
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacy.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: corrupt.path))
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: repaired.path),
            "a repair backup holds real session data and must be deleted too")
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelated.path))
    }

    func testClearRetainedSessionDataRemovesOwnedDiagnosticLogsAndLeavesForeignSiblings() throws {
        let store = FileStateStore(fileURL: fileURL)
        try store.save(makeState())
        let audit = directory.appendingPathComponent("integration-audit.json")
        let shadow = directory.appendingPathComponent("fusion-shadow.json")
        let codexShadow = directory.appendingPathComponent("fusion-shadow-codex.json")
        let navigation = directory.appendingPathComponent("navigation-outcomes.json")
        let panel = directory.appendingPathComponent("panel-position.json")
        let foreign = directory.appendingPathComponent("fusion-shadow-extra.json")
        let linkTarget = directory.appendingPathComponent("outside-audit.json")
        try Data("{\"entries\":[]}".utf8).write(to: audit)
        try Data("{\"compared\":0}".utf8).write(to: shadow)
        try Data("{\"compared\":0}".utf8).write(to: codexShadow)
        try Data("{\"x\":1}".utf8).write(to: panel)
        try Data("keep".utf8).write(to: foreign)
        try Data("outside".utf8).write(to: linkTarget)
        try FileManager.default.createSymbolicLink(at: navigation, withDestinationURL: linkTarget)
        let decoy = directory.appendingPathComponent("integration-audit.json.bak")
        try FileManager.default.createSymbolicLink(at: decoy, withDestinationURL: linkTarget)

        try store.clearRetainedSessionData()

        XCTAssertEqual(store.inspect(), .ok(.empty))
        XCTAssertFalse(FileManager.default.fileExists(atPath: audit.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: shadow.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: codexShadow.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: panel.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: foreign.path))
        XCTAssertEqual(
            try FileManager.default.destinationOfSymbolicLink(atPath: navigation.path),
            linkTarget.path)
        XCTAssertEqual(
            try FileManager.default.destinationOfSymbolicLink(atPath: decoy.path),
            linkTarget.path)
        XCTAssertEqual(try Data(contentsOf: linkTarget), Data("outside".utf8))
    }

    // MARK: Session cap round trips

    /// `count` live sessions whose evidence times ascend with the index, so
    /// "the oldest" is always `s0000`. Content-free: synthetic keys, one
    /// fixed path, no titles.
    private func liveState(count: Int) -> MonitorState {
        let base = Date(timeIntervalSince1970: 1_000_000)
        var state = MonitorState.empty
        for index in 0..<count {
            let at = base.addingTimeInterval(Double(index))
            let key = SessionKey(
                provider: "claude-code",
                providerSessionID: String(format: "s%04d", index))
            state.sessions[key.storageKey] = SessionRecordV3(
                identity: SessionIdentity(key: key, process: nil),
                evidence: SessionEvidence(
                    providerStatus: nil,
                    liveness: LivenessEvidence(assessment: .live, source: .hook, observedAt: at),
                    attention: nil,
                    windowBinding: nil,
                    metadata: MetadataEvidence(
                        cwd: "/tmp/proj", tty: nil, parentPID: nil,
                        processTree: [], lastObservedAt: at, closedAt: nil)),
                history: BoundedEventHistory(entries: []))
        }
        return state
    }

    func testRoundTripOneBelowTheCapLoadsUnchanged() throws {
        let store = FileStateStore(fileURL: fileURL)
        let state = liveState(count: SessionCapPolicy.maxSessions - 1)
        try store.save(state)
        XCTAssertEqual(store.loadForWriterChecked(), .loaded(state))
        XCTAssertTrue(try repairBackupFiles().isEmpty)
    }

    func testRoundTripExactlyAtTheCapLoadsUnchanged() throws {
        let store = FileStateStore(fileURL: fileURL)
        let state = liveState(count: SessionCapPolicy.maxSessions)
        try store.save(state)
        XCTAssertEqual(store.loadForWriterChecked(), .loaded(state))
        XCTAssertTrue(try repairBackupFiles().isEmpty)
    }

    /// The data-loss case: a file one above the cap used to be quarantined
    /// whole and the app started empty. It now loads the newest 2048, names
    /// the one it evicted and keeps the original as a repair backup.
    func testRoundTripOneAboveTheCapKeepsTheNewestAndReportsARepair() throws {
        let store = FileStateStore(fileURL: fileURL)
        let state = liveState(count: SessionCapPolicy.maxSessions + 1)
        try store.save(state)
        let original = try Data(contentsOf: fileURL)

        guard
            case .loadedRepaired(let repaired, let dropped, let sanitized, let capped) =
                store.loadForWriterChecked()
        else {
            return XCTFail("a file above the cap must repair, not quarantine")
        }
        XCTAssertEqual(repaired.sessions.count, SessionCapPolicy.maxSessions)
        XCTAssertEqual(capped, ["claude-code#s0000"], "the oldest evidence goes first")
        XCTAssertTrue(dropped.isEmpty, "a capped session was valid; it is not reported as invalid")
        XCTAssertTrue(sanitized.isEmpty)
        XCTAssertNil(repaired.sessions["claude-code#s0000"])
        XCTAssertNotNil(repaired.sessions["claude-code#s2048"])
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: fileURL.path),
            "the live file stays; only the next save rewrites it")
        XCTAssertTrue(try backupFiles().isEmpty, "nothing is quarantined")
        let backups = try repairBackupFiles()
        XCTAssertEqual(backups.count, 1)
        XCTAssertEqual(
            try Data(contentsOf: backups[0]), original,
            "the evicted session survives only in the backup, so the backup must be verbatim")
    }

    /// Read-only inspection sees the same repair without writing anything.
    func testInspectReportsTheCapRepairWithoutABackup() throws {
        let store = FileStateStore(fileURL: fileURL)
        try store.save(liveState(count: SessionCapPolicy.maxSessions + 1))

        guard case .repaired(let repaired, let dropped, _, let capped) = store.inspect() else {
            return XCTFail("inspection must report the repair")
        }
        XCTAssertEqual(repaired.sessions.count, SessionCapPolicy.maxSessions)
        XCTAssertEqual(capped, ["claude-code#s0000"])
        XCTAssertTrue(dropped.isEmpty)
        XCTAssertTrue(try repairBackupFiles().isEmpty)
    }

    func testSaveAndClearRefuseASymlinkAndLeaveItsTargetAlone() throws {
        let target = directory.appendingPathComponent("target.json")
        let original = Data("keep".utf8)
        try original.write(to: target)
        let link = directory.appendingPathComponent("linked.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let store = FileStateStore(fileURL: link)
        XCTAssertThrowsError(try store.save(.empty))
        XCTAssertThrowsError(try store.clearRetainedSessionData())
        XCTAssertEqual(try Data(contentsOf: target), original)
        XCTAssertNoThrow(try FileManager.default.destinationOfSymbolicLink(atPath: link.path))
    }

    func testInspectAndLoadForWriterRefuseSymlinkStateFile() throws {
        let target = directory.appendingPathComponent("outside-state.json")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let encoded = try encoder.encode(makeState())
        try encoded.write(to: target)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: target.path)
        try FileManager.default.createSymbolicLink(at: fileURL, withDestinationURL: target)

        let store = FileStateStore(fileURL: fileURL)
        XCTAssertEqual(store.inspect(), .unreadable)
        XCTAssertEqual(store.loadForWriterChecked(), .failed(.permissionDenied))
        XCTAssertNil(store.loadForWriter())
        XCTAssertEqual(try Data(contentsOf: target), encoded)
        let attributes = try FileManager.default.attributesOfItem(atPath: target.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o644)
        XCTAssertTrue(try backupFiles().isEmpty)
    }
}
