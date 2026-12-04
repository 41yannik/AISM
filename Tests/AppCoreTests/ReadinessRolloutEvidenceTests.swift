import XCTest
import DomainCore
import SessionStoreKit
import ServerKit
import UIModel
@testable import AppCore

@MainActor
final class ReadinessRolloutEvidenceTests: XCTestCase {
    func testRF05AppStartsInShadowUntilExplicitlyConfiguredOtherwise() {
        let model = AppModel(
            store: SessionStore(persistence: AppModelTests.MemoryStore()),
            diagnostics: DiagnosticsInputs(
                socketPath: "/fixture/events.sock", listening: { true },
                serverDiagnostics: { ServerDiagnostics() }, accessibilityTrusted: { false },
                hooksInstalled: { true }, hotkeyStatus: { .registered }))
        XCTAssertEqual(model.rolloutMode, .shadow)
    }
    func testRF05AppModelPublishesLegacyRowsInShadowAndChangesOnlyOnExplicitFusion() async throws {
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        let key = SessionKey(provider: "codex", providerSessionID: "fixture-mode-routing")
        var state = Reducer.reduce(
            .empty,
            SessionEvent(
                eventID: "start", schemaVersion: 1,
                source: .hook, observedAt: at, receivedAt: at,
                observation: SessionObservation(key: key), kind: .userPromptSubmit))
        let sensor = SensorID(kind: .nativeHook)
        state.sessions[key.storageKey]?.evidence.statusLedger[sensor.storageKey] = SensorEvidence(
            sensor: sensor, activity: .needsInput(.permission), confidence: .exact,
            observedAt: at, activitySince: at, ingestSequence: 2, terminal: false)
        let store = SessionStore(persistence: AppModelTests.MemoryStore(initial: state), now: { at })
        await store.apply(
            SessionEvent(
                eventID: "alive", schemaVersion: 1, source: .system,
                observedAt: at, receivedAt: at, observation: SessionObservation(key: key), kind: .livenessConfirmed))
        let model = AppModel(
            store: store,
            diagnostics: DiagnosticsInputs(
                socketPath: "/fixture/events.sock", listening: { true },
                serverDiagnostics: { ServerDiagnostics() }, accessibilityTrusted: { false },
                hooksInstalled: { true }, hotkeyStatus: { .registered }), now: { at })
        await model.start()
        defer { model.stop() }
        XCTAssertEqual(model.rolloutMode, .shadow)
        XCTAssertEqual(try XCTUnwrap(model.rows.first).signalState, .working)
        model.setFusionRolloutMode(.fusion)
        XCTAssertEqual(try XCTUnwrap(model.rows.first).signalState, .needsInput)
        model.setFusionRolloutMode(.shadow)
        XCTAssertEqual(try XCTUnwrap(model.rows.first).signalState, .working)
    }

}
