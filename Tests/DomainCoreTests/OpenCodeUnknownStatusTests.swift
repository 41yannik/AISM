import XCTest
@testable import DomainCore

final class OpenCodeUnknownStatusTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)

    private func storageKey(_ provider: String = "opencode") -> String {
        SessionKey(provider: provider, providerSessionID: "s").storageKey
    }

    private func event(_ kind: EventKind, offset: TimeInterval, provider: String = "opencode") -> SessionEvent {
        SessionEvent(
            eventID: "\(provider)-\(offset)-\(kind)", schemaVersion: 2, source: .hook,
            observedAt: base.addingTimeInterval(offset), receivedAt: base.addingTimeInterval(offset),
            observation: SessionObservation(key: SessionKey(provider: provider, providerSessionID: "s")),
            kind: kind)
    }

    func testUnknownImmediatelyRefutesWorkingWithoutChangingLiveness() throws {
        let working = Reducer.reduce(.empty, event(.userPromptSubmit, offset: 0))
        let state = Reducer.reduce(working, event(.providerStatusUnknown, offset: 1))
        let record = try XCTUnwrap(state.sessions[storageKey()])
        XCTAssertEqual(record.evidence.liveness, working.sessions[storageKey()]?.evidence.liveness)
        XCTAssertEqual(record.evidence.livenessLedger, working.sessions[storageKey()]?.evidence.livenessLedger)
        XCTAssertEqual(SessionProjector.project(record, now: base.addingTimeInterval(1)).activity, .unknown)
        XCTAssertEqual(SessionProjector.projectLegacy(record, now: base.addingTimeInterval(1)).activity, .unknown)
        let resumed = Reducer.reduce(state, event(.userPromptSubmit, offset: 2))
        XCTAssertEqual(resumed.sessions[storageKey()]?.evidence.providerStatus?.activity, .working)
    }

    func testUnknownCannotClearNegativeTerminalOrOlderEvidenceAndOtherProvidersAreUnaffected() throws {
        for terminal in [EventKind.stopFailure, .turnInterrupted] {
            let initial = Reducer.reduce(.empty, event(terminal, offset: 0))
            let after = Reducer.reduce(initial, event(.providerStatusUnknown, offset: 1))
            XCTAssertEqual(
                after.sessions[storageKey()]?.evidence.providerStatus,
                initial.sessions[storageKey()]?.evidence.providerStatus)
        }
        let success = Reducer.reduce(.empty, event(.stop(windowFocused: false), offset: 0))
        let uncertain = Reducer.reduce(success, event(.providerStatusUnknown, offset: 1))
        XCTAssertEqual(uncertain.sessions[storageKey()]?.evidence.providerStatus?.activity, .unknown)
        let working = Reducer.reduce(.empty, event(.userPromptSubmit, offset: 3))
        let old = Reducer.reduce(working, event(.providerStatusUnknown, offset: 2))
        XCTAssertEqual(
            old.sessions[storageKey()]?.evidence.providerStatus,
            working.sessions[storageKey()]?.evidence.providerStatus)
        let other = Reducer.reduce(.empty, event(.userPromptSubmit, offset: 0, provider: "qwen-code"))
        let ignored = Reducer.reduce(other, event(.providerStatusUnknown, offset: 1, provider: "qwen-code"))
        XCTAssertEqual(
            ignored.sessions[storageKey("qwen-code")]?.evidence.providerStatus,
            other.sessions[storageKey("qwen-code")]?.evidence.providerStatus)
        let decoded = try JSONDecoder().decode(MonitorState.self, from: JSONEncoder().encode(working))
        XCTAssertEqual(decoded, working, "new event kind adds no persisted-state field")
    }
}
