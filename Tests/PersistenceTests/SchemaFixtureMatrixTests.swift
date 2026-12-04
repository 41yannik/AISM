import CryptoKit
import XCTest
import DomainCore
@testable import Persistence

/// One frozen, synthetic, content-free state file per historical schema
/// (`Fixtures/state-v1.json` … `state-v6.json`) plus one tagged with a schema
/// this build does not know (`state-v7-newer-schema.json`). The hand-built
/// JSON in `MigrationTests` pins individual rules; these pin the files
/// themselves, so a decoder change that stops reading a real old file is
/// caught by the file, not by a fixture rebuilt with the new assumption.
///
/// Every fixture holds the same two sessions: `claude-code#fixture-a`, live
/// and working, and `codex#fixture-b`, ended after `turnFinished`. Each
/// version adds only what its migration step introduced (V3 unqualified
/// parent id, V4 ordered parent link, V5 model identity, V6 process
/// evidence). None was copied from a real state file.
final class SchemaFixtureMatrixTests: XCTestCase {

    static let historicalVersions = Array(1...MonitorState.currentSchemaVersion)
    static let legacyVersions = Array(1..<MonitorState.currentSchemaVersion)

    private static let fixturesDirectory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .appendingPathComponent("Fixtures")

    private func fixture(_ name: String) throws -> Data {
        try Data(contentsOf: Self.fixturesDirectory.appendingPathComponent(name))
    }

    private func fixture(version: Int) throws -> Data {
        try fixture("state-v\(version).json")
    }

    private func newerSchemaFixture() throws -> Data {
        try fixture("state-v7-newer-schema.json")
    }

    private func migrated(version: Int, file: StaticString = #filePath, line: UInt = #line) throws -> MonitorState {
        guard case .ok(let state) = StateMigrator.migrate(data: try fixture(version: version)) else {
            XCTFail("the V\(version) fixture must load cleanly, without a repair", file: file, line: line)
            throw XCTSkip("fixture did not load")
        }
        return state
    }

    private func temporaryStateDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-fixture-matrix-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Matrix

    /// Every historical fixture declares the version its name says. A fixture
    /// edited to a different version would silently test the wrong row.
    func testEveryFixtureDeclaresItsOwnVersion() throws {
        struct Probe: Decodable { let schemaVersion: Int }
        for version in Self.historicalVersions {
            let probe = try JSONDecoder().decode(Probe.self, from: try fixture(version: version))
            XCTAssertEqual(probe.schemaVersion, version, "state-v\(version).json")
        }
        let newer = try JSONDecoder().decode(Probe.self, from: try newerSchemaFixture())
        XCTAssertEqual(newer.schemaVersion, MonitorState.currentSchemaVersion + 1)
    }

    /// The invariants every row of the matrix shares: both sessions survive,
    /// with the status and liveness the file recorded, at the current schema.
    func testEveryHistoricalFixtureLoadsIntoTheCurrentSchemaWithBothSessions() throws {
        for version in Self.historicalVersions {
            let state = try migrated(version: version)
            let row = "V\(version)"
            XCTAssertEqual(state.schemaVersion, MonitorState.currentSchemaVersion, row)
            XCTAssertEqual(state.sessions.count, 2, row)

            let live = try XCTUnwrap(state.sessions["claude-code#fixture-a"], row)
            XCTAssertEqual(live.identity.key, SessionKey(provider: "claude-code", providerSessionID: "fixture-a"), row)
            XCTAssertEqual(live.evidence.providerStatus?.activity, .working, row)
            XCTAssertEqual(live.evidence.providerStatus?.confidence, .exact, row)
            XCTAssertEqual(live.evidence.liveness.assessment, .live, row)
            XCTAssertEqual(live.evidence.attention?.state, .unseen, row)
            XCTAssertEqual(live.evidence.metadata.cwd, "/tmp/fixture-a", row)
            XCTAssertEqual(live.evidence.metadata.parentPID, 4242, row)
            XCTAssertEqual(live.evidence.metadata.processTree, [4242, 4200], row)
            XCTAssertNil(live.evidence.windowBinding, "window bindings never come back from disk, \(row)")

            let ended = try XCTUnwrap(state.sessions["codex#fixture-b"], row)
            XCTAssertEqual(ended.evidence.providerStatus?.activity, .turnFinished, row)
            guard case .ended(let reason, let at) = ended.evidence.liveness.assessment else {
                XCTFail("fixture-b must load as ended, \(row)")
                continue
            }
            XCTAssertEqual(reason, .sessionEnd, row)
            XCTAssertEqual(at, Date(timeIntervalSince1970: 1_785_576_600), "2026-08-01T09:30:00Z, \(row)")
            XCTAssertEqual(ended.evidence.attention?.state, .seen, row)
            XCTAssertEqual(ended.evidence.metadata.closedAt, at, row)

            XCTAssertTrue(state.recentEventIDs.contains("fixture-event-1"), row)
            XCTAssertTrue(state.recentEventIDs.contains("fixture-event-2"), row)
        }
    }

    /// Adjacent rows agree on what matters: the N-1 fixture migrated to V6
    /// names the same sessions with the same status and liveness as the N
    /// fixture does. A migration step that changed a status on its way up
    /// would show here as a disagreement between neighbours.
    func testEachFixtureAgreesWithItsSuccessorOnSessionsStatusAndLiveness() throws {
        for version in Self.legacyVersions {
            let older = try migrated(version: version)
            let newer = try migrated(version: version + 1)
            let pair = "V\(version) vs V\(version + 1)"
            XCTAssertEqual(Set(older.sessions.keys), Set(newer.sessions.keys), pair)
            for key in older.sessions.keys {
                XCTAssertEqual(
                    older.sessions[key]?.evidence.providerStatus?.activity,
                    newer.sessions[key]?.evidence.providerStatus?.activity, "\(pair), \(key)")
                XCTAssertEqual(
                    older.sessions[key]?.evidence.liveness.assessment,
                    newer.sessions[key]?.evidence.liveness.assessment, "\(pair), \(key)")
                XCTAssertEqual(
                    older.sessions[key]?.evidence.metadata.cwd,
                    newer.sessions[key]?.evidence.metadata.cwd, "\(pair), \(key)")
            }
        }
    }

    /// What each version introduced, and what no earlier version may invent.
    func testEachVersionCarriesOnlyWhatItsSchemaIntroduced() throws {
        for version in Self.historicalVersions {
            let state = try migrated(version: version)
            let row = "V\(version)"
            let live = try XCTUnwrap(state.sessions["claude-code#fixture-a"], row)
            let ended = try XCTUnwrap(state.sessions["codex#fixture-b"], row)

            // V1 cannot reconstruct history or process identity.
            if version == 1 {
                XCTAssertTrue(live.history.entries.isEmpty, row)
                XCTAssertNil(live.identity.process, row)
            } else {
                XCTAssertEqual(live.history.entries.map(\.kind), ["userPromptSubmit"], row)
                XCTAssertEqual(ended.history.entries.map(\.kind), ["sessionEnd"], row)
            }

            // Parent topology: absent before V3, heuristic from the V3
            // unqualified id, exact from the V4 ordered link onward.
            switch version {
            case 1, 2:
                XCTAssertNil(ended.evidence.metadata.parentLink, row)
            case 3:
                XCTAssertEqual(ended.evidence.metadata.parentLink?.parentSessionID, "fixture-a", row)
                XCTAssertEqual(ended.evidence.metadata.parentLink?.confidence, .heuristic, row)
                XCTAssertNil(
                    ended.evidence.metadata.parentSessionID,
                    "an unqualified V3 parent must not aggregate as exact, \(row)")
            default:
                XCTAssertEqual(ended.evidence.metadata.parentSessionID, "fixture-a", row)
                XCTAssertEqual(ended.evidence.metadata.parentLink?.confidence, .exact, row)
            }

            // Process identity: present from V4 on, its ordering evidence
            // only from V6 on; never invented for an older file.
            if version >= 4 {
                XCTAssertEqual(live.identity.process, ProcessIdentity(pid: 4242, startTimeMicros: 1_754_042_400_000_000), row)
            } else {
                XCTAssertNil(live.identity.process, row)
            }
            if version == MonitorState.currentSchemaVersion {
                XCTAssertEqual(live.identity.processEvidence?.source, .hook, row)
                XCTAssertEqual(live.identity.processEvidence?.confidence, .exact, row)
            } else {
                XCTAssertNil(
                    live.identity.processEvidence,
                    "pre-V6 files have no process provenance to preserve, \(row)")
            }

            // Model identity: only V5 and later may name one.
            if version >= 5 {
                XCTAssertEqual(
                    live.evidence.metadata.modelIdentity,
                    ModelIdentity(vendorID: "anthropic", modelID: "claude-opus-4"), row)
            } else {
                XCTAssertNil(
                    live.evidence.metadata.modelIdentity,
                    "migration never derives a model, \(row)")
            }
            XCTAssertNil(ended.evidence.metadata.modelIdentity, row)
            XCTAssertFalse(ended.evidence.metadata.modelIdentityConflicted, row)
        }
    }

    /// The privacy boundary, pinned on the fixtures themselves: no KEY that
    /// could carry prompt, answer, title or notification text, no string VALUE
    /// that is free text (identifiers, enum cases, dates and synthetic paths
    /// never contain whitespace), and no personal path. A fixture that gained
    /// one of these would be refused here before it was ever committed.
    /// (`userPromptSubmit` is a fixed history kind, which is why keys and
    /// values are checked rather than the raw text.)
    func testFixturesCarryNoContentFieldsAndNoPersonalPaths() throws {
        let forbiddenKeyFragments = [
            "prompt", "answer", "response", "transcript", "title", "notification",
            "message", "text", "token", "apikey", "api_key", "secret",
        ]
        func walk(_ value: Any, path: String, in name: String) {
            switch value {
            case let object as [String: Any]:
                for (key, child) in object {
                    let lowered = key.lowercased()
                    for fragment in forbiddenKeyFragments {
                        XCTAssertFalse(lowered.contains(fragment), "\(name): key \(path)/\(key) contains \"\(fragment)\"")
                    }
                    walk(child, path: "\(path)/\(key)", in: name)
                }
            case let array as [Any]:
                for (index, child) in array.enumerated() { walk(child, path: "\(path)[\(index)]", in: name) }
            case let string as String:
                XCTAssertNil(
                    string.rangeOfCharacter(from: .whitespacesAndNewlines),
                    "\(name): \(path) holds free text \"\(string)\"")
                XCTAssertFalse(
                    string.contains("/Users/") || string.hasPrefix("~"),
                    "\(name): \(path) holds a personal path \"\(string)\"")
            default:
                break
            }
        }
        let names = Self.historicalVersions.map { "state-v\($0).json" } + ["state-v7-newer-schema.json"]
        for name in names {
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: try fixture(name)) as? [String: Any])
            walk(object, path: "", in: name)
            // Every path in a fixture is a synthetic /tmp one.
            let sessions = try XCTUnwrap(object["sessions"] as? [String: Any])
            for (_, raw) in sessions {
                let session = try XCTUnwrap(raw as? [String: Any])
                let metadata = (session["evidence"] as? [String: Any])?["metadata"] as? [String: Any]
                let cwd = (metadata?["cwd"] ?? session["cwd"]) as? String
                XCTAssertEqual(cwd?.hasPrefix("/tmp/fixture-"), true, "\(name): \(cwd ?? "nil")")
            }
        }
    }

    // MARK: Writer and read-only paths over the fixtures

    /// Read-only inspection migrates every row in memory and leaves the file
    /// bytes and the directory untouched.
    func testInspectLeavesEveryLegacyFixtureByteIdentical() throws {
        for version in Self.legacyVersions {
            let dir = try temporaryStateDirectory()
            defer { try? FileManager.default.removeItem(at: dir) }
            let url = dir.appendingPathComponent("state.json")
            let original = try fixture(version: version)
            try original.write(to: url)

            guard case .ok(let state) = FileStateStore(fileURL: url).inspect() else {
                XCTFail("V\(version) must inspect as ok")
                continue
            }
            XCTAssertEqual(state.schemaVersion, MonitorState.currentSchemaVersion, "V\(version)")
            XCTAssertEqual(sha256(try Data(contentsOf: url)), sha256(original), "V\(version)")
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["state.json"], "V\(version)")
        }
    }

    /// The writer backs every legacy row up under its version before the next
    /// save could overwrite it, and the backup is the original byte for byte.
    func testWriterBacksUpEveryLegacyFixtureByteIdenticalUnderItsVersion() throws {
        for version in Self.legacyVersions {
            let dir = try temporaryStateDirectory()
            defer { try? FileManager.default.removeItem(at: dir) }
            let url = dir.appendingPathComponent("state.json")
            let original = try fixture(version: version)
            try original.write(to: url)

            guard case .loaded(let state) = FileStateStore(fileURL: url).loadForWriterChecked() else {
                XCTFail("V\(version) must load for the writer without a repair")
                continue
            }
            XCTAssertEqual(state.sessions.count, 2, "V\(version)")
            let files = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
            let backups = files.filter { $0.hasPrefix("state.v\(version)-backup-") && $0.hasSuffix(".json") }
            XCTAssertEqual(backups.count, 1, "V\(version): \(files)")
            XCTAssertEqual(files.count, 2, "only the live file and its one backup, V\(version): \(files)")
            let backup = try XCTUnwrap(backups.first)
            XCTAssertEqual(
                sha256(try Data(contentsOf: dir.appendingPathComponent(backup))), sha256(original),
                "the V\(version) backup must be the original")
            XCTAssertEqual(
                BackupRetentionPolicy.kind(ofSidecar: backup, stem: "state"), .legacy, "V\(version)")
        }
    }

    /// The current-schema fixture loads for the writer with no sidecar at all.
    func testCurrentSchemaFixtureLoadsWithoutAnyBackup() throws {
        let dir = try temporaryStateDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("state.json")
        try fixture(version: MonitorState.currentSchemaVersion).write(to: url)

        guard case .loaded(let state) = FileStateStore(fileURL: url).loadForWriterChecked() else {
            return XCTFail("the current schema must load without a repair")
        }
        XCTAssertEqual(state.sessions.count, 2)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["state.json"])
    }

    // MARK: Downgrade: a file from a newer AISM

    /// An older build that finds a newer-schema file must not call it corrupt
    /// and must not lose a byte of it: the file is moved aside under its own
    /// name, hash-identical, and the load reports the dedicated reason so the
    /// empty session list is explained.
    func testNewerSchemaFixtureIsPreservedHashIdenticalUnderItsOwnName() throws {
        let dir = try temporaryStateDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("state.json")
        let original = try newerSchemaFixture()
        try original.write(to: url)
        let originalHash = sha256(original)

        XCTAssertEqual(
            FileStateStore(fileURL: url).loadForWriterChecked(),
            .recoveredEmpty(.newerSchemaQuarantined))

        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertFalse(files.contains("state.json"), "the live slot is free for this build's empty state")
        XCTAssertFalse(files.contains { $0.contains("corrupt") }, "a newer file is not damage: \(files)")
        XCTAssertEqual(files.count, 1, files.description)
        let preserved = try XCTUnwrap(files.first)
        XCTAssertTrue(preserved.hasPrefix("state.newer-schema-v7-"), preserved)
        XCTAssertTrue(preserved.hasSuffix(".json"), preserved)
        XCTAssertEqual(BackupRetentionPolicy.kind(ofSidecar: preserved, stem: "state"), .newerSchema)
        XCTAssertEqual(
            sha256(try Data(contentsOf: dir.appendingPathComponent(preserved))), originalHash,
            "the newer build must find exactly the file it wrote")
        let attributes = try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent(preserved).path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }

    /// Read-only inspection of the same file: reported, never moved.
    func testNewerSchemaFixtureInspectsAsNewerWithoutTouchingTheFile() throws {
        let dir = try temporaryStateDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("state.json")
        let original = try newerSchemaFixture()
        try original.write(to: url)

        XCTAssertEqual(FileStateStore(fileURL: url).inspect(), .newerSchema(7))
        XCTAssertEqual(sha256(try Data(contentsOf: url)), sha256(original))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["state.json"])
    }

    /// A failed move stops startup and leaves the original where it was: the
    /// alternative is this build's first save overwriting the newer file.
    func testNewerSchemaMoveFailureStopsTheWriterAndPreservesTheOriginal() throws {
        struct MoveFailure: Error {}
        let dir = try temporaryStateDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("state.json")
        let original = try newerSchemaFixture()
        try original.write(to: url)
        let store = FileStateStore(
            fileURL: url,
            copyItem: { try FileManager.default.copyItem(at: $0, to: $1) },
            moveItem: { _, _ in throw MoveFailure() })

        XCTAssertEqual(store.loadForWriterChecked(), .failed(.migrationFailed))
        XCTAssertEqual(sha256(try Data(contentsOf: url)), sha256(original))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["state.json"])
    }

    /// "Delete session data" removes the preserved newer-schema copy too: it
    /// holds every session the newer build had.
    func testClearRetainedSessionDataRemovesThePreservedNewerSchemaCopy() throws {
        let dir = try temporaryStateDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("state.json")
        try newerSchemaFixture().write(to: url)
        let store = FileStateStore(fileURL: url)
        _ = store.loadForWriterChecked()
        XCTAssertTrue(
            try FileManager.default.contentsOfDirectory(atPath: dir.path)
                .contains { $0.hasPrefix("state.newer-schema-") })

        try store.clearRetainedSessionData()

        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["state.json"])
    }
}
