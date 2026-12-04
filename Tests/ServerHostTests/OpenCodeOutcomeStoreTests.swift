import XCTest
import DomainCore
import HookContract
import SessionStoreKit
import Persistence

final class OpenCodeOutcomeStoreTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)
    private let key = SessionKey(provider: "opencode", providerSessionID: "outcome-fixture")

    private func replay(names: [String], expected: [ActivityState]) async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-opencode-store-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = FileStateStore(fileURL: directory.appendingPathComponent("state.json"))
        let instant = base
        let store = SessionStore(persistence: persistence, flushInterval: 0, now: { instant })
        var firstLiveness: LivenessEvidence?
        for (index, name) in names.enumerated() {
            let now = base.addingTimeInterval(Double(index))
            let input = try JSONSerialization.data(withJSONObject: [
                "hook_event_name": name, "session_id": key.providerSessionID,
            ])
            let wire = try HookEventMapper.wireEvent(
                hookJSON: input, provider: key.provider,
                eventID: "outcome-\(index)", observedAt: now, tty: nil, parentPID: nil, processTree: [])
            await store.apply(try HookEventMapper.sessionEvent(from: wire, receivedAt: now))
            let state = await store.snapshot()
            let record = try XCTUnwrap(state.sessions[key.storageKey])
            if index == 0 { firstLiveness = record.evidence.liveness }
            if name == "StatusUnknown" {
                XCTAssertEqual(
                    record.evidence.liveness, firstLiveness,
                    "status uncertainty must not refresh process liveness")
            }
            XCTAssertEqual(SessionProjector.project(record, now: now).activity, expected[index])
            XCTAssertEqual(SessionProjector.projectLegacy(record, now: now).activity, expected[index])
            let persisted = try XCTUnwrap(persistence.loadForWriter())
            XCTAssertEqual(
                persisted.sessions[key.storageKey]?.evidence.providerStatus,
                record.evidence.providerStatus, "existing V6 state preserves unknown/negative outcomes")
        }
    }

    func testWireUnknownRefutesWorkingThroughStoreAndPersistence() async throws {
        try await replay(names: ["UserPromptSubmit", "StatusUnknown"], expected: [.working, .unknown])
    }

    func testWireUnknownAfterProducerStateLossPreservesNegativeUntilVerifiedNewTurn() async throws {
        for (name, activity) in [
            ("StopFailure", ActivityState.error),
            ("Interrupt", ActivityState.needsInput(.interrupted)),
        ] {
            try await replay(
                names: [name, "StatusUnknown", "UserPromptSubmit", "Stop"],
                expected: [activity, activity, .working, .turnFinished])
        }
    }
}
