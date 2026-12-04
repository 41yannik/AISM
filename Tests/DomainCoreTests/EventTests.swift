import XCTest
@testable import DomainCore

final class EventTests: XCTestCase {

    func testNotificationKindRawValuesMatchSpec() {
        XCTAssertEqual(NotificationKind.permissionPrompt.rawValue, "permission_prompt")
        XCTAssertEqual(NotificationKind.agentNeedsInput.rawValue, "agent_needs_input")
        XCTAssertEqual(NotificationKind.elicitationDialog.rawValue, "elicitation_dialog")
        XCTAssertEqual(NotificationKind.idlePrompt.rawValue, "idle_prompt")
        XCTAssertEqual(NotificationKind.agentCompleted.rawValue, "agent_completed")
    }

    func testSessionEventCodableRoundTrip() throws {
        let event = SessionEvent(
            eventID: "evt-1",
            schemaVersion: 1,
            source: .hook,
            observedAt: Date(timeIntervalSince1970: 1_000_000),
            receivedAt: Date(timeIntervalSince1970: 1_000_001),
            observation: SessionObservation(
                key: SessionKey(provider: "claude-code", providerSessionID: "abc"),
                cwd: "/tmp/proj",
                tty: "/dev/ttys001",
                parentPID: 99,
                processTree: [99, 1]
            ),
            kind: .notification(.permissionPrompt),
            toolName: "Bash"
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(SessionEvent.self, from: encoder.encode(event))
        XCTAssertEqual(decoded, event)
        XCTAssertEqual(decoded.toolName, "Bash")
    }

    /// Forward compatibility: a state file written by a NEWER build that knows
    /// more sources must never make an OLDER build fail to decode, because a
    /// decode failure quarantines the user's whole state file.
    func testUnknownEventSourceDecodesAsSystem() throws {
        let decoded = try JSONDecoder().decode([EventSource].self, from: Data(#"["quantum"]"#.utf8))
        XCTAssertEqual(decoded, [.system])
    }

    func testKnownEventSourcesRoundTrip() throws {
        let sources: [EventSource] = [.hook, .ax, .ui, .system]
        let data = try JSONEncoder().encode(sources)
        XCTAssertEqual(try JSONDecoder().decode([EventSource].self, from: data), sources)
        XCTAssertEqual(String(decoding: data, as: UTF8.self), #"["hook","ax","ui","system"]"#)
    }

    func testEventKindCodableCoversAllCases() throws {
        let kinds: [EventKind] = [
            .sessionStart, .userPromptSubmit, .notification(.idlePrompt),
            .stop(windowFocused: true), .stopFailure, .sessionEnd,
            .metadataOnly, .markSeen, .markStale(reason: "restart"),
        ]
        let data = try JSONEncoder().encode(kinds)
        let decoded = try JSONDecoder().decode([EventKind].self, from: data)
        XCTAssertEqual(decoded, kinds)
    }
}
