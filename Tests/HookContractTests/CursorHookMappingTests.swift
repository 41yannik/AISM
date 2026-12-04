import XCTest
import HookContract

final class CursorHookMappingTests: XCTestCase {
    private let observed = Date(timeIntervalSince1970: 1_700_000_000)

    func testLifecycleUsesConversationIdAndDropsThePrompt() throws {
        let raw = """
            {"hook_event_name":"beforeSubmitPrompt","conversation_id":"conv-1","generation_id":"gen-9","workspace_roots":["/tmp/work"],"prompt":"PRIVATE_CANARY","user_email":"a@b.c","transcript_path":"/tmp/secret.jsonl"}
            """.data(using: .utf8)!
        let wire = try HookEventMapper.wireEvent(
            hookJSON: raw, provider: "cursor", eventID: "e1",
            observedAt: observed, tty: nil, parentPID: nil, processTree: [])
        XCTAssertEqual(wire.hookEventName, "UserPromptSubmit")
        XCTAssertEqual(wire.providerSessionID, "conv-1")
        XCTAssertEqual(wire.workspaceRoot, "/tmp/work")
        // nosemgrep: aism-force-unwrap-external-input -- UTF-8 always encodes a test wire object
        let encoded = String(data: try JSONEncoder().encode(wire), encoding: .utf8)!
        XCTAssertFalse(encoded.contains("PRIVATE_CANARY"))
        XCTAssertFalse(encoded.contains("a@b.c"))
        XCTAssertFalse(encoded.contains("secret.jsonl"))
        XCTAssertFalse(encoded.contains("gen-9"))
    }

    func testDisagreeingSessionIdsAreInvalid() {
        let raw = """
            {"hook_event_name":"sessionStart","session_id":"a","conversation_id":"b"}
            """.data(using: .utf8)!
        XCTAssertThrowsError(
            try HookEventMapper.wireEvent(
                hookJSON: raw, provider: "cursor", eventID: "e1",
                observedAt: observed, tty: nil, parentPID: nil, processTree: []))
    }

    func testStopStatusMapsWithoutReadingTheErrorText() throws {
        func mapped(_ status: String) throws -> String {
            let raw = """
                {"hook_event_name":"stop","conversation_id":"conv-1","status":"\(status)","error_message":"PRIVATE_CANARY"}
                """.data(using: .utf8)!
            return try HookEventMapper.wireEvent(
                hookJSON: raw, provider: "cursor", eventID: "e1",
                observedAt: observed, tty: nil, parentPID: nil, processTree: []
            ).hookEventName
        }
        XCTAssertEqual(try mapped("completed"), "Stop")
        XCTAssertEqual(try mapped("error"), "StopFailure")
        XCTAssertEqual(try mapped("aborted"), "Interrupt")
        let encoded = try encodedStop(status: "error")
        XCTAssertFalse(encoded.contains("PRIVATE_CANARY"))
    }

    func testUnknownStopIsSilent() throws {
        let raw = """
            {"hook_event_name":"stop","conversation_id":"conv-1","status":"other"}
            """.data(using: .utf8)!
        XCTAssertThrowsError(
            try HookEventMapper.wireEvent(
                hookJSON: raw, provider: "cursor", eventID: "e1",
                observedAt: observed, tty: nil, parentPID: nil, processTree: []))
    }

    func testManyWorkspaceRootsLeaveTheWorkspaceEmpty() throws {
        let raw = """
            {"hook_event_name":"sessionStart","session_id":"conv-1","workspace_roots":["/a","/b"]}
            """.data(using: .utf8)!
        let wire = try HookEventMapper.wireEvent(
            hookJSON: raw, provider: "cursor", eventID: "e1",
            observedAt: observed, tty: nil, parentPID: nil, processTree: [])
        XCTAssertEqual(wire.hookEventName, "SessionStart")
        XCTAssertNil(wire.workspaceRoot)
    }

    func testSessionEndMapsAndAForeignProviderIgnoresConversationId() throws {
        let end = """
            {"hook_event_name":"sessionEnd","conversation_id":"conv-1"}
            """.data(using: .utf8)!
        let wire = try HookEventMapper.wireEvent(
            hookJSON: end, provider: "cursor", eventID: "e1",
            observedAt: observed, tty: nil, parentPID: nil, processTree: [])
        XCTAssertEqual(wire.hookEventName, "SessionEnd")
        XCTAssertEqual(wire.providerSessionID, "conv-1")

        let claude = """
            {"hook_event_name":"SessionStart","conversation_id":"c"}
            """.data(using: .utf8)!
        XCTAssertThrowsError(
            try HookEventMapper.wireEvent(
                hookJSON: claude, provider: "claude-code", eventID: "e1",
                observedAt: observed, tty: nil, parentPID: nil, processTree: [])
        ) { error in
            XCTAssertEqual(error as? HookMappingError, .missingSessionID)
        }
    }

    func testCwdWinsOverASingleWorkspaceRoot() throws {
        let raw = """
            {"hook_event_name":"sessionStart","session_id":"conv-1","cwd":"/tmp/cwd","workspace_roots":["/tmp/root"]}
            """.data(using: .utf8)!
        let wire = try HookEventMapper.wireEvent(
            hookJSON: raw, provider: "cursor", eventID: "e1",
            observedAt: observed, tty: nil, parentPID: nil, processTree: [])
        XCTAssertEqual(wire.workspaceRoot, "/tmp/cwd")
    }

    private func encodedStop(status: String) throws -> String {
        let raw = """
            {"hook_event_name":"stop","conversation_id":"conv-1","status":"\(status)","error_message":"PRIVATE_CANARY"}
            """.data(using: .utf8)!
        let wire = try HookEventMapper.wireEvent(
            hookJSON: raw, provider: "cursor", eventID: "e1",
            observedAt: observed, tty: nil, parentPID: nil, processTree: [])
        // nosemgrep: aism-force-unwrap-external-input -- UTF-8 always encodes a test wire object
        return String(data: try JSONEncoder().encode(wire), encoding: .utf8)!
    }
}
