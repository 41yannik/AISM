import XCTest
import DomainCore
@testable import Persistence

final class ProcessIdentityMigrationTests: XCTestCase {
    private let at = Date(timeIntervalSince1970: 1_800_000_000)
    private let key = SessionKey(provider: "grok", providerSessionID: "fixture-migration")

    private func state() -> MonitorState {
        Reducer.reduce(
            .empty,
            SessionEvent(
                eventID: "fixture", schemaVersion: 1, source: .hook,
                observedAt: at, receivedAt: at,
                observation: SessionObservation(
                    key: key, parentPID: 4242,
                    processTree: [4242], processStartTimeMicros: 100), kind: .userPromptSubmit))
    }

    private func encode(_ state: MonitorState) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(state)
    }

    private func legacyData() throws -> Data {
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: encode(state())) as? [String: Any])
        json["schemaVersion"] = 5
        var sessions = try XCTUnwrap(json["sessions"] as? [String: Any])
        var record = try XCTUnwrap(sessions[key.storageKey] as? [String: Any])
        var identity = try XCTUnwrap(record["identity"] as? [String: Any])
        identity.removeValue(forKey: "processEvidence")
        record["identity"] = identity
        sessions[key.storageKey] = record
        json["sessions"] = sessions
        return try JSONSerialization.data(withJSONObject: json)
    }

    func testV5MigrationPreservesProcessWithoutInventingAuthority() throws {
        guard case .ok(let migrated) = StateMigrator.migrate(data: try legacyData()) else {
            return XCTFail("V5 must migrate")
        }
        XCTAssertEqual(migrated.schemaVersion, 6)
        XCTAssertEqual(
            migrated.sessions[key.storageKey]?.identity.process,
            ProcessIdentity(pid: 4242, startTimeMicros: 100))
        XCTAssertNil(migrated.sessions[key.storageKey]?.identity.processEvidence)
        let weak = SessionEvent(
            eventID: "weak", schemaVersion: 1, source: .localStore,
            observedAt: at.addingTimeInterval(30), receivedAt: at.addingTimeInterval(30),
            observation: SessionObservation(
                key: key, parentPID: 999,
                processStartTimeMicros: 200), kind: .metadataOnly)
        XCTAssertEqual(
            Reducer.reduce(migrated, weak).sessions[key.storageKey]?.identity,
            migrated.sessions[key.storageKey]?.identity)
        var corroboration = weak
        corroboration.eventID = "weak-same"
        corroboration.observation.parentPID = 4242
        corroboration.observation.processStartTimeMicros = 100
        let afterCorroboration = Reducer.reduce(migrated, corroboration)
        XCTAssertNil(
            afterCorroboration.sessions[key.storageKey]?.identity.processEvidence,
            "weak corroboration must not launder unknown legacy authority into heuristic authority")
        XCTAssertEqual(
            Reducer.reduce(afterCorroboration, weak).sessions[key.storageKey]?.identity,
            migrated.sessions[key.storageKey]?.identity)
        var exact = weak
        exact.eventID = "exact"
        exact.source = .hook
        XCTAssertEqual(
            Reducer.reduce(migrated, exact).sessions[key.storageKey]?.identity.process,
            ProcessIdentity(pid: 999, startTimeMicros: 200))
    }

    func testV6RoundTripPreservesIndependentIdentityClockAndRejectsLateMetadata() throws {
        let original = state()
        guard case .ok(let loaded) = StateMigrator.migrate(data: try encode(original)) else {
            return XCTFail("V6 must round trip")
        }
        XCTAssertEqual(loaded, original)
        let late = SessionEvent(
            eventID: "late", schemaVersion: 1, source: .hook,
            observedAt: at.addingTimeInterval(-1), receivedAt: at.addingTimeInterval(30),
            observation: SessionObservation(
                key: key, parentPID: 999,
                processStartTimeMicros: 200), kind: .metadataOnly)
        XCTAssertEqual(
            Reducer.reduce(loaded, late).sessions[key.storageKey]?.identity,
            original.sessions[key.storageKey]?.identity)
    }

    func testV5ReadOnlyInspectionAndWriterBackupPreserveOriginalBytes() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-process-migration-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("state.json")
        let original = try legacyData()
        try original.write(to: url)
        let persistence = FileStateStore(fileURL: url)
        guard case .ok = persistence.inspect() else { return XCTFail("read-only inspection must migrate") }
        XCTAssertEqual(try Data(contentsOf: url), original)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["state.json"])
        let migrated = try XCTUnwrap(persistence.loadForWriter())
        let backup = try XCTUnwrap(
            FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: nil
            ).first {
                $0.lastPathComponent.hasPrefix("state.v5-backup-")
            })
        XCTAssertEqual(try Data(contentsOf: backup), original)
        try persistence.save(migrated)
        XCTAssertEqual(persistence.loadForWriter(), migrated)
        XCTAssertEqual(try Data(contentsOf: backup), original)
    }

    func testIdentityEvidenceSequenceParticipatesInNormalization() throws {
        var input = state()
        input.sessions[key.storageKey]?.identity.processEvidence?.ingestSequence = 50
        guard case .ok(let loaded) = StateMigrator.migrate(data: try encode(input)) else {
            return XCTFail("valid sequence must normalize")
        }
        XCTAssertEqual(loaded.appliedSequence, 50)
    }

    func testOrphanedIdentityEvidenceCannotSurviveValidation() throws {
        var input = state()
        input.sessions[key.storageKey]?.identity.process = nil
        guard case .repaired(let loaded, let dropped, _, _) = StateMigrator.migrate(data: try encode(input)) else {
            return XCTFail("orphaned ownership evidence must not be trusted")
        }
        XCTAssertEqual(dropped, [key.storageKey])
        XCTAssertTrue(loaded.sessions.isEmpty)
    }
}
