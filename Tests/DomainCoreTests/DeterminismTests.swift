import XCTest
@testable import DomainCore

final class DeterminismTests: XCTestCase {
    /// Same events + same clock = identical projected output, run twice.
    func testReplayIsBitwiseDeterministic() {
        let base = Date(timeIntervalSince1970: 42_000)
        let key = SessionKey(provider: "claude-code", providerSessionID: "s1")
        func run() -> [EffectiveSession] {
            var state = MonitorState.empty
            let kinds: [EventKind] = [
                .sessionStart, .userPromptSubmit,
                .notification(.permissionPrompt), .userPromptSubmit,
                .stop(windowFocused: false), .markSeen, .wake, .livenessConfirmed,
            ]
            for (index, kind) in kinds.enumerated() {
                state = Reducer.reduce(
                    state,
                    SessionEvent(
                        eventID: "e\(index)", schemaVersion: 1,
                        source: index >= 6 ? .system : (kind == .markSeen ? .ui : .hook),
                        observedAt: base.addingTimeInterval(TimeInterval(index)),
                        receivedAt: base.addingTimeInterval(TimeInterval(index)),
                        observation: SessionObservation(key: key, cwd: "/tmp/p"), kind: kind))
            }
            return state.effectiveSessions(now: base.addingTimeInterval(100))
        }
        XCTAssertEqual(run(), run())
    }
}
