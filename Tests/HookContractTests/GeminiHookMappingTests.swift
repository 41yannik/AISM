import XCTest
import DomainCore
import HookContract

final class GeminiHookMappingTests: XCTestCase {
    func testBeforeAgentAndAfterAgentMatchTheSharedLifecycle() throws {
        XCTAssertEqual(
            HookEventMapper.normalizedHookEvent("BeforeAgent", provider: "gemini-cli"),
            "UserPromptSubmit")
        XCTAssertEqual(
            HookEventMapper.normalizedHookEvent("AfterAgent", provider: "gemini-cli"),
            "Stop")
        XCTAssertNil(HookEventMapper.normalizedHookEvent("BeforeAgent", provider: "claude-code"))
    }

    func testPromptAndTranscriptNeverLeaveTheWire() throws {
        let raw = """
            {"hook_event_name":"BeforeAgent","session_id":"g-1","cwd":"/tmp/work","prompt":"PRIVATE_CANARY","transcript_path":"/tmp/secret.jsonl"}
            """.data(using: .utf8)!
        let wire = try HookEventMapper.wireEvent(
            hookJSON: raw, provider: "gemini-cli", eventID: "e1",
            observedAt: Date(timeIntervalSince1970: 1_700_000_000),
            tty: nil, parentPID: nil, processTree: [])
        XCTAssertEqual(wire.hookEventName, "UserPromptSubmit")
        XCTAssertEqual(wire.providerSessionID, "g-1")
        // nosemgrep: aism-force-unwrap-external-input -- UTF-8 always encodes a test wire object
        let encoded = String(data: try JSONEncoder().encode(wire), encoding: .utf8)!
        XCTAssertFalse(encoded.contains("PRIVATE_CANARY"))
        XCTAssertFalse(encoded.contains("secret.jsonl"))
    }

    func testAfterAgentMapsToTurnFinishedOnSessionEvent() throws {
        let raw = """
            {"hook_event_name":"AfterAgent","session_id":"g-after-1","cwd":"/tmp/work"}
            """.data(using: .utf8)!
        let observed = Date(timeIntervalSince1970: 1_700_000_000)
        let wire = try HookEventMapper.wireEvent(
            hookJSON: raw, provider: "gemini-cli", eventID: "e-after",
            observedAt: observed, tty: nil, parentPID: nil, processTree: [])
        XCTAssertEqual(wire.hookEventName, "Stop")
        let event = try HookEventMapper.sessionEvent(from: wire, receivedAt: observed)
        guard case .stop(windowFocused: false) = event.kind else {
            return XCTFail("expected .stop(windowFocused: false), got \(event.kind)")
        }
        let state = Reducer.reduce(.empty, event)
        let session = try XCTUnwrap(state.effectiveSessions(now: observed).first)
        XCTAssertEqual(session.activity, .turnFinished)
    }

    /// B-03: Gemini CLI sends `notification_type: "ToolPermission"` for
    /// permission waits; normalize it to `.permissionPrompt` so it is visible.
    func testToolPermissionNotificationMapsToPermissionPrompt() throws {
        let raw = """
            {"hook_event_name":"Notification","notification_type":"ToolPermission","session_id":"g-perm-1","cwd":"/tmp/work"}
            """.data(using: .utf8)!
        let observed = Date(timeIntervalSince1970: 1_700_000_000)
        let wire = try HookEventMapper.wireEvent(
            hookJSON: raw, provider: "gemini-cli", eventID: "e-perm",
            observedAt: observed, tty: nil, parentPID: nil, processTree: [])
        XCTAssertEqual(wire.notificationType, NotificationKind.permissionPrompt.rawValue)
        let event = try HookEventMapper.sessionEvent(from: wire, receivedAt: observed)
        XCTAssertEqual(event.kind, .notification(.permissionPrompt))
    }
}
