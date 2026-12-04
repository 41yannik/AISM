import XCTest
import HookContract
@testable import InstallerKit

final class ClineHookEventSequenceTests: XCTestCase {
    private var root: URL!
    private var captureURL: URL!
    private var fakeRelayURL: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-cline-seq-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        captureURL = root.appendingPathComponent("captured.json")
        fakeRelayURL = root.appendingPathComponent("fake-relay.sh")
        let fakeRelay = """
            #!/bin/sh
            cat > '\(captureURL.path)'
            """
        try Data(fakeRelay.utf8).write(to: fakeRelayURL)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700], ofItemAtPath: fakeRelayURL.path)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func runScript(named hookName: String, stdin: String) throws -> [String: Any]? {
        try? FileManager.default.removeItem(at: captureURL)
        let scriptURL = root.appendingPathComponent(hookName)
        let relay = RelayInvocation(executable: fakeRelayURL.path)
        let content = ClineHookInstaller.scriptContent(
            hookName: hookName, relayInvocation: relay)
        try Data(content.utf8).write(to: scriptURL)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)

        // nosemgrep: aism-process-construction -- test runs generated Cline hook script in temp dir with piped stdin
        let process = Process()
        process.executableURL = scriptURL
        let stdinPipe = Pipe()
        process.standardInput = stdinPipe
        try process.run()
        stdinPipe.fileHandleForWriting.write(Data(stdin.utf8))
        try stdinPipe.fileHandleForWriting.close()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)

        guard FileManager.default.fileExists(atPath: captureURL.path) else {
            return nil
        }
        let data = try Data(contentsOf: captureURL)
        guard !data.isEmpty else { return nil }
        return try JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    func testClineAgentStartEmitsSessionStartWithoutSecretFields() throws {
        let payload = """
            {"hookName":"agent_start","taskId":"t1","timestamp":"2026-09-21T00:00:00.000Z","workspaceRoots":["/tmp/aism-g4b-ws"],"agent_id":"a1","parent_agent_id":null,"userPromptSubmit":{"prompt":"SECRET_CANARY","attachments":[]},"parameters":{"secret":"ARG_CANARY"},"result":"RES_CANARY","messages":["MSG_CANARY"]}
            """
        let emitted = try XCTUnwrap(runScript(named: "TaskStart", stdin: payload))
        XCTAssertEqual(emitted["hook_event_name"] as? String, "SessionStart")
        XCTAssertEqual(emitted["session_id"] as? String, "t1")
        XCTAssertEqual(emitted["cwd"] as? String, "/tmp/aism-g4b-ws")
        let encoded = String(
            decoding: try JSONSerialization.data(withJSONObject: emitted), as: UTF8.self)
        for secret in ["SECRET_CANARY", "ARG_CANARY", "RES_CANARY", "MSG_CANARY"] {
            XCTAssertFalse(encoded.contains(secret), secret)
        }

        let wire = try HookEventMapper.wireEvent(
            hookJSON: try JSONSerialization.data(withJSONObject: emitted),
            provider: "cline", eventID: "e1",
            observedAt: Date(timeIntervalSince1970: 1),
            tty: nil, parentPID: nil, processTree: [])
        XCTAssertEqual(wire.provider, "cline")
        XCTAssertEqual(wire.providerSessionID, "t1")
        XCTAssertEqual(wire.hookEventName, "SessionStart")
    }

    func testClineToolCallIsDropped() throws {
        let payload = """
            {"hookName":"tool_call","taskId":"t1","timestamp":"2026-09-21T00:00:00.000Z","workspaceRoots":["/tmp/aism-g4b-ws"]}
            """
        XCTAssertNil(try runScript(named: "PostToolUse", stdin: payload))
    }

    func testClineHookNameFallbackAndErrorAbortShutdown() throws {
        let endPayload = """
            {"hookName":"agent_end","taskId":"t2","workspaceInfo":{"rootPath":"/tmp/ws2"}}
            """
        let stop = try XCTUnwrap(runScript(named: "TaskComplete", stdin: endPayload))
        XCTAssertEqual(stop["hook_event_name"] as? String, "Stop")
        XCTAssertEqual(stop["cwd"] as? String, "/tmp/ws2")

        let errPayload = """
            {"hookName":"agent_error","sessionContext":{"rootSessionId":"root-1"},"cwd":"/tmp/ws3"}
            """
        let failure = try XCTUnwrap(runScript(named: "TaskCancel", stdin: errPayload))
        XCTAssertEqual(failure["hook_event_name"] as? String, "StopFailure")
        XCTAssertEqual(failure["session_id"] as? String, "root-1")
    }

    func testOversizedStdinIsDroppedAndPostToolUseIsNotInstalled() throws {
        XCTAssertFalse(ClineHookInstaller.managedHookNames.contains("PostToolUse"))
        let padding = String(repeating: "x", count: 70_000)
        let oversized = """
            {"hookName":"agent_start","taskId":"t9","cwd":"/tmp/ws","pad":"\(padding)"}
            """
        XCTAssertNil(try runScript(named: "TaskStart", stdin: oversized))
    }
}
