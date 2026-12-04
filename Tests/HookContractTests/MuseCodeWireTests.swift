import XCTest
import DomainCore
@testable import HookContract

/// Muse payloads carry prompt and tool text on stdin. None of it may leave the
/// relay, and model / tool name follow the event allowlists.
final class MuseCodeWireTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)
    private let events = [
        "SessionStart", "UserPromptSubmit", "PermissionRequest", "Notification",
        "PostToolUse", "PostToolUseFailure", "Stop", "StopFailure", "SessionEnd",
    ]
    private let toolBearing: Set<String> = [
        "PermissionRequest", "PostToolUse", "PostToolUseFailure",
    ]
    private let modelBearing: Set<String> = [
        "SessionStart", "UserPromptSubmit", "Stop",
    ]
    private let canaries = [
        "CANARY_PROMPT", "CANARY_TOOL_INPUT", "CANARY_TOOL_RESPONSE",
        "CANARY_ERROR", "CANARY_ERROR_DETAILS", "CANARY_LAST_ASSISTANT",
        "CANARY_TITLE", "CANARY_MESSAGE", "CANARY_TRANSCRIPT", "CANARY_TURN",
    ]

    private func payload(_ name: String, extra: [String: Any] = [:]) -> [String: Any] {
        var object: [String: Any] = [
            "hook_event_name": name,
            "session_id": "muse-session",
            "turn_id": "CANARY_TURN",
            "cwd": "/tmp/muse-project",
            "prompt": "CANARY_PROMPT",
            "tool_input": "CANARY_TOOL_INPUT",
            "tool_response": "CANARY_TOOL_RESPONSE",
            "error": "CANARY_ERROR",
            "error_details": "CANARY_ERROR_DETAILS",
            "last_assistant_message": "CANARY_LAST_ASSISTANT",
            "title": "CANARY_TITLE",
            "message": "CANARY_MESSAGE",
            "transcript_path": "CANARY_TRANSCRIPT",
            "tool_name": "Bash",
            "model": "muse-spark-1.3",
        ]
        for (key, value) in extra { object[key] = value }
        return object
    }

    private func wire(_ name: String, extra: [String: Any] = [:]) throws -> WireEvent {
        try HookEventMapper.wireEvent(
            hookJSON: try JSONSerialization.data(withJSONObject: payload(name, extra: extra)),
            provider: "muse-code",
            eventID: "evt-\(name)",
            observedAt: base,
            tty: nil,
            parentPID: nil,
            processTree: [])
    }

    func testPrivacyCanariesStayOffTheWireAndFieldsFollowTheEventAllowlists() throws {
        for name in events {
            let event = try wire(name)
            let encoded = String(decoding: try JSONEncoder().encode(event), as: UTF8.self)
            for canary in canaries {
                XCTAssertFalse(encoded.contains(canary), "\(name) leaked \(canary)")
            }
            XCTAssertEqual(event.provider, "muse-code", name)
            XCTAssertEqual(event.hookEventName, name, name)
            if toolBearing.contains(name) {
                XCTAssertEqual(event.toolName, "Bash", name)
            } else {
                XCTAssertNil(event.toolName, name)
            }
            if modelBearing.contains(name) {
                XCTAssertEqual(event.modelVendor, "meta", name)
                XCTAssertEqual(event.modelID, "muse-spark-1.3", name)
            } else {
                XCTAssertNil(event.modelVendor, name)
                XCTAssertNil(event.modelID, name)
            }
        }
    }

    func testUnknownModelPrefixIsDropped() throws {
        let event = try wire("SessionStart", extra: ["model": "not-a-known-model"])
        XCTAssertNil(event.modelVendor)
        XCTAssertNil(event.modelID)
    }

    func testNotificationWithoutTypeUsesTheNonClaudeTextRule() throws {
        let permission = try wire(
            "Notification",
            extra: [
                "message": "CANARY_MESSAGE needs permission"
            ])
        XCTAssertEqual(permission.notificationType, NotificationKind.permissionPrompt.rawValue)
        let permissionJSON = String(decoding: try JSONEncoder().encode(permission), as: UTF8.self)
        XCTAssertFalse(permissionJSON.contains("CANARY_MESSAGE"))
        XCTAssertEqual(
            try HookEventMapper.sessionEvent(from: permission, receivedAt: base).kind,
            .notification(.permissionPrompt))

        let plain = try wire("Notification")
        XCTAssertEqual(plain.notificationType, HookEventMapper.unclassified)
        XCTAssertEqual(
            try HookEventMapper.sessionEvent(from: plain, receivedAt: base).kind,
            .metadataOnly)
    }

    func testSessionStartSourceCompactMapsToStart() throws {
        let event = try wire("SessionStart", extra: ["source": "compact"])
        let encoded = String(decoding: try JSONEncoder().encode(event), as: UTF8.self)
        XCTAssertFalse(encoded.contains("compact"))
        XCTAssertEqual(event.provider, "muse-code")
        XCTAssertEqual(
            try HookEventMapper.sessionEvent(from: event, receivedAt: base).kind,
            .sessionStart)
    }
}
