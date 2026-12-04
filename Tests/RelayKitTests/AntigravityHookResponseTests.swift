import Foundation
import XCTest
import HookContract
@testable import RelayKit

/// The exact stdout Antigravity reads back from a hook handler. The bytes go to
/// the client, so they are pinned here: `{"decision":"allow"}` for the two
/// events Antigravity documents a decision for, an empty object for every other
/// event, and nothing at all for any other provider.
final class AntigravityHookResponseTests: XCTestCase {

    func testDecisionEventsAnswerAllow() {
        for event in ["PreToolUse", "Stop"] {
            XCTAssertEqual(
                AntigravityHookResponse.text(declaredHookEvent: event),
                #"{"decision":"allow"}"#, event)
        }
    }

    /// Antigravity documents a decision only for `PreToolUse` and `Stop`. Other
    /// clients read `allow` on a `PermissionRequest` as a grant, so an event
    /// name the Antigravity contract does not define never gets a decision.
    func testUndocumentedDecisionEventsAnswerAnEmptyObject() {
        for event in ["StopFailure", "PermissionRequest"] {
            XCTAssertEqual(AntigravityHookResponse.text(declaredHookEvent: event), "{}", event)
        }
    }

    func testEveryOtherEventAnswersAnEmptyObject() {
        let events: [String?] = [
            "SessionStart", "PreInvocation", "PostToolUse",
            "UserPromptSubmit", nil,
        ]
        for event in events {
            XCTAssertEqual(
                AntigravityHookResponse.text(declaredHookEvent: event),
                "{}", String(describing: event))
        }
    }

    /// Only the declared event decides. A hand-written hook without
    /// `--hook-event` gets the empty object even when its payload names `Stop`,
    /// because the payload is not trusted to choose a decision.
    func testAHookWithoutDeclaredEventAnswersAnEmptyObject() {
        XCTAssertEqual(AntigravityHookResponse.text(declaredHookEvent: nil), "{}")
    }

    /// End-to-end `Relay.run` check: unreadable payloads still answer the
    /// documented `"allow"` on `PreToolUse`/`Stop` so an unexpected payload
    /// never blocks a user prompt, while undocumented/unhandled events always
    /// answer `{}`.
    func testRelayRunEmitsDocumentedAllowOnParseFailureAndEmptyObjectForUnhandledEvents() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-ag-relay-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let spool = EventSpool.Config(url: tempDir.appendingPathComponent("spool.ndjson"))
        let socketPath = tempDir.appendingPathComponent("missing.sock").path
        let enrichment = ProcessEnrichment(parentPID: 99, processTree: [99], tty: nil)

        for event in ["PreToolUse", "Stop"] {
            let pipe = Pipe()
            let code = Relay.run(
                input: Data("{not-json".utf8),
                socketPath: socketPath,
                provider: "antigravity",
                enrichment: enrichment,
                spool: spool,
                declaredHookEvent: event,
                antigravityOutput: pipe.fileHandleForWriting)
            try? pipe.fileHandleForWriting.close()
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            XCTAssertEqual(code, 0)
            XCTAssertEqual(
                output, "{\"decision\":\"allow\"}\n",
                "malformed \(event) must still answer allow per Antigravity contract")
        }

        for event in ["StopFailure", "PermissionRequest"] {
            let pipe = Pipe()
            let code = Relay.run(
                input: Data("{not-json".utf8),
                socketPath: socketPath,
                provider: "antigravity",
                enrichment: enrichment,
                spool: spool,
                declaredHookEvent: event,
                antigravityOutput: pipe.fileHandleForWriting)
            try? pipe.fileHandleForWriting.close()
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            XCTAssertEqual(code, 0)
            XCTAssertEqual(output, "{}\n", "malformed \(event) must not emit allow")
        }

        // Valid payload for unhandled decision events still emits `{}`.
        let validPayload = Data(#"{"conversationId":"ag-2"}"#.utf8)
        for event in ["StopFailure", "PermissionRequest", "SessionStart"] {
            let pipe = Pipe()
            let code = Relay.run(
                input: validPayload,
                socketPath: socketPath,
                provider: "antigravity",
                enrichment: enrichment,
                spool: spool,
                declaredHookEvent: event,
                antigravityOutput: pipe.fileHandleForWriting)
            try? pipe.fileHandleForWriting.close()
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            XCTAssertEqual(code, 0)
            XCTAssertEqual(output, "{}\n", "unhandled event \(event) must not emit allow")
        }
    }

    /// An `ask_question` PreToolUse maps to the wire name `Notification`, and
    /// the client still gets its required PreToolUse decision, because the
    /// answer follows the declared event and not the mapped name.
    func testAnAskQuestionPreToolUseStillAnswersADecision() throws {
        let payload = Data(
            #"{"conversationId":"ag-1","toolCall":{"name":"ask_question"}}"#.utf8)
        let mapped = try HookEventMapper.wireEvent(
            hookJSON: payload, provider: "antigravity", eventID: "e1",
            observedAt: Date(timeIntervalSince1970: 1_700_000_000), tty: nil,
            parentPID: nil, processTree: [], declaredHookEvent: "PreToolUse")
        XCTAssertEqual(mapped.hookEventName, "Notification")
        XCTAssertEqual(
            AntigravityHookResponse.text(declaredHookEvent: "PreToolUse"),
            #"{"decision":"allow"}"#)
    }

    /// Nothing is written for any provider other than Antigravity. An alias that
    /// canonicalises to Antigravity is answered too.
    func testEmitIsSilentForOtherProvidersAndAnswersForAliases() {
        XCTAssertEqual(capture(provider: "claude-code"), "")
        XCTAssertEqual(capture(provider: "cursor"), "")
        XCTAssertEqual(capture(provider: "antigravity"), #"{"decision":"allow"}"# + "\n")
        XCTAssertEqual(capture(provider: "agy"), #"{"decision":"allow"}"# + "\n")
    }

    private func capture(provider: String) -> String {
        let pipe = Pipe()
        AntigravityHookResponse.emit(
            provider: provider, declaredHookEvent: "Stop", to: pipe.fileHandleForWriting)
        try? pipe.fileHandleForWriting.close()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return String(decoding: data, as: UTF8.self)
    }

    /// A client that closed stdout must not abort the relay. The write fails,
    /// the answer is lost, but the call returns so the event is still sent. The
    /// non-throwing `write(_:)` would raise an exception here and kill the
    /// process.
    func testEmitSurvivesAClosedReader() {
        let pipe = Pipe()
        try? pipe.fileHandleForReading.close()
        AntigravityHookResponse.emit(
            provider: "antigravity", declaredHookEvent: "Stop", to: pipe.fileHandleForWriting)
        try? pipe.fileHandleForWriting.close()
    }

    func testAntigravityWorkspaceRootPrefersSingleWorkspacePathOverConfigCWD() throws {
        let payload = try JSONSerialization.data(withJSONObject: [
            "conversationId": "ag-1",
            "cwd": "/Users/tester/.gemini/config",
            "workspacePaths": ["/Users/tester/Developer/App"],
        ])
        XCTAssertEqual(
            WorkspaceRootResolver.resolve(fromHookJSON: payload, provider: "antigravity"),
            "/Users/tester/Developer/App")

        let multiRoot = try JSONSerialization.data(withJSONObject: [
            "conversationId": "ag-1",
            "cwd": "/Users/tester/.gemini/config",
            "workspacePaths": ["/Users/tester/A", "/Users/tester/B"],
        ])
        XCTAssertNil(
            WorkspaceRootResolver.resolve(fromHookJSON: multiRoot, provider: "antigravity"))
    }

    func testForeignClaudeHookAncestorsDropGhostInvocationsOnlyForTheImmediateForeignParent() throws {
        XCTAssertTrue(Relay.isForeignClaudeHookAncestor(["cursor-agent", "cursor"]))
        XCTAssertTrue(Relay.isForeignClaudeHookAncestor(["grok", "zsh"]))
        XCTAssertFalse(Relay.isForeignClaudeHookAncestor(["claude", "zsh", "cursor"]))
        XCTAssertFalse(Relay.isForeignClaudeHookAncestor(["claude", "zsh", "grok"]))
        XCTAssertFalse(Relay.isForeignClaudeHookAncestor(["zsh", "terminal"]))
        // A real Claude Code run inside Cursor's terminal: the native
        // installer runs a versioned binary and the npm one runs as `node`.
        XCTAssertFalse(
            Relay.isForeignClaudeHookAncestor(
                ["2.1.287", "zsh", "cursor helper (plugin)", "cursor"]))
        XCTAssertFalse(
            Relay.isForeignClaudeHookAncestor(["node", "zsh", "cursor helper (plugin)", "cursor"]))
        XCTAssertFalse(Relay.isForeignClaudeHookAncestor([]))

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-ghost-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let spool = EventSpool.Config(url: tempDir.appendingPathComponent("spool.ndjson"))
        let payload = try JSONSerialization.data(withJSONObject: [
            "hook_event_name": "SessionStart",
            "session_id": "ghost-session",
        ])

        let dropped = Relay.run(
            input: payload,
            socketPath: tempDir.appendingPathComponent("missing.sock").path,
            provider: "claude-code",
            enrichment: ProcessEnrichment(
                parentPID: 42, processTree: [42, 41], tty: nil,
                ancestorNames: ["cursor helper (plugin)", "cursor"]),
            spool: spool,
            providerExplicitlySpecified: false)
        XCTAssertEqual(dropped, 0)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: spool.url.path),
            "foreign Cursor ancestor without claude binary must not spool a ghost claude-code event")

        let claudeInsideCursor = Relay.run(
            input: payload,
            socketPath: tempDir.appendingPathComponent("missing.sock").path,
            provider: "claude-code",
            enrichment: ProcessEnrichment(
                parentPID: 43, processTree: [43, 42, 41], tty: nil,
                ancestorNames: ["claude", "zsh", "cursor"]),
            spool: spool,
            providerExplicitlySpecified: false)
        XCTAssertEqual(claudeInsideCursor, 0)
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: spool.url.path),
            "real claude CLI running inside Cursor's terminal must still deliver")
    }
}
