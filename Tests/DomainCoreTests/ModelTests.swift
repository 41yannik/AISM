import XCTest
@testable import DomainCore

final class ModelTests: XCTestCase {

    private func makeSession() -> EffectiveSession {
        EffectiveSession(
            key: SessionKey(provider: "claude-code", providerSessionID: "abc-123"),
            cwd: "/Users/dev/Developer/my-project",
            tty: "/dev/ttys003",
            parentPID: 4711,
            processTree: [4711, 4700, 1],
            activity: .needsInput(.permission),
            attention: .unseen,
            confidence: .exact,
            lifecycle: .live,
            activityChangedAt: Date(timeIntervalSince1970: 1_000_000),
            lastObservedAt: Date(timeIntervalSince1970: 1_000_100),
            closedAt: nil
        )
    }

    func testActivityStateCodableRoundTrip() throws {
        let states: [ActivityState] = [
            .working, .needsInput(.permission), .needsInput(.question),
            .needsInput(.elicitation), .needsInput(.sessionLimit), .needsInput(.interrupted),
            .turnFinished, .idle, .error, .unknown,
        ]
        let data = try JSONEncoder().encode(states)
        let decoded = try JSONDecoder().decode([ActivityState].self, from: data)
        XCTAssertEqual(decoded, states)
    }

    func testSessionKeyStorageKeyIsStable() {
        let key = SessionKey(provider: "claude-code", providerSessionID: "abc-123")
        XCTAssertEqual(key.storageKey, "claude-code#abc-123")
    }

    // NOTE: the former `testSessionCodableRoundTrip` covered the deleted v1
    // `Session` struct. Persisted-record round-tripping is now covered by
    // EvidenceTests.testCodableRoundTripPreservesRecord (SessionRecordV2);
    // EffectiveSession is deliberately not Codable (never persisted).

    func testProjectNameIsLastPathComponent() {
        XCTAssertEqual(makeSession().projectName, "my-project")
    }

    func testMonitorStateEmpty() {
        let state = MonitorState.empty
        XCTAssertEqual(state.schemaVersion, MonitorState.currentSchemaVersion)
        XCTAssertTrue(state.sessions.isEmpty)
        XCTAssertTrue(state.recentEventIDs.isEmpty)
    }
}
