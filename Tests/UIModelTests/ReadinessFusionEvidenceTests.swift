import XCTest
import DomainCore
import UIModel

final class ReadinessFusionEvidenceTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)

    /// Deliberately divergent materializations test routing, not whether a
    /// natural provider can create this exact ledger disagreement.
    private func divergentState() -> MonitorState {
        let key = SessionKey(provider: "codex", providerSessionID: "fixture-session")
        let event = SessionEvent(
            eventID: "start", schemaVersion: 1, source: .hook,
            observedAt: base, receivedAt: base, observation: SessionObservation(key: key), kind: .userPromptSubmit)
        var state = Reducer.reduce(.empty, event)
        let sensor = SensorID(kind: .nativeHook)
        state.sessions[key.storageKey]?.evidence.statusLedger[sensor.storageKey] = SensorEvidence(
            sensor: sensor, activity: .needsInput(.permission), confidence: .exact,
            observedAt: base, activitySince: base, ingestSequence: 2, terminal: false)
        return state
    }

    func testRF05ShadowShowsLegacyActivityEvenWhenTheLedgerDisagrees() throws {
        let state = divergentState()
        let pipeline = SessionDisplayProjectionPipeline()
        let legacy = pipeline.project(state, mode: .legacy, now: base)
        let shadow = pipeline.project(state, mode: .shadow, now: base)
        let fusion = pipeline.project(state, mode: .fusion, now: base)
        XCTAssertEqual(try XCTUnwrap(legacy.sessions.first).activity, .working)
        XCTAssertEqual(shadow.sessions.first?.activity, legacy.sessions.first?.activity)
        XCTAssertEqual(fusion.sessions.first?.activity, .needsInput(.permission))
        XCTAssertEqual(shadow.rows.first?.signalState, .working)
        XCTAssertEqual(fusion.rows.first?.signalState, .needsInput)
    }

    func testRF05ShadowDiagnosticsExposeTheDifferenceWithoutChangingTheRecord() throws {
        let state = divergentState()
        let record = try XCTUnwrap(state.sessions.values.first)
        let diagnostics = SessionProjector.shadowDiagnostics(record, now: base)
        XCTAssertEqual(diagnostics.activityDifferences, 1)
        XCTAssertEqual(record.evidence.providerStatus?.activity, .working)
        XCTAssertEqual(SessionProjector.projectLegacy(record, now: base).activity, .working)
    }
}
