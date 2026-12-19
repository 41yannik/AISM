import XCTest
import DomainCore
import HookContract
import Persistence
import SessionStoreKit
import ServerKit
@testable import RelayKit

final class RelayTests: XCTestCase {

    final class NullStore: StatePersisting, @unchecked Sendable {
        func loadForWriter() -> MonitorState? { nil }
        func save(_ state: MonitorState) throws {}
    }

    var socketPath: String!
    var store: SessionStore!
    var server: EventSocketServer!

    override func setUpWithError() throws {
        socketPath = "/tmp/aism-relay-\(UUID().uuidString).sock"
        store = SessionStore(persistence: NullStore())
    }

    override func tearDownWithError() throws {
        server?.stop()
        server = nil
    }

    /// Projects a stored record's activity for assertions (display form).
    func activity(_ state: MonitorState, _ storageKey: String) -> ActivityState? {
        state.sessions[storageKey].map { SessionProjector.project($0, now: Date()).activity }
    }

    func hookJSON(
        _ eventName: String,
        sessionID: String = "sess-relay",
        extra: [String: Any] = [:]
    ) -> Data {
        var object: [String: Any] = [
            "session_id": sessionID,
            "transcript_path": "/Users/dev/.claude/projects/x/\(sessionID).jsonl",
            "cwd": "/Users/dev/Developer/my-project",
            "hook_event_name": eventName,
        ]
        for (key, value) in extra { object[key] = value }
        return try! JSONSerialization.data(withJSONObject: object)
    }

    func waitUntil(
        timeout: TimeInterval = 3,
        _ message: String = "condition not met",
        _ condition: () async -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return }
            // State-based poll interval bounded by the deadline above.
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail(message)
    }

    // MARK: Tests

    func testRelayDeliversEventToRunningServer() async throws {
        server = EventSocketServer(socketPath: socketPath, store: store)
        try server.start()
        let code = Relay.run(
            input: hookJSON("UserPromptSubmit", extra: ["prompt": "SECRET-PROMPT"]),
            socketPath: socketPath
        )
        XCTAssertEqual(code, 0)
        await waitUntil("event did not arrive") {
            await self.activity(self.store.snapshot(), "claude-code#sess-relay") == .working
        }
    }

    func testExplicitClaudeEventSurvivesAForeignHookParent() async throws {
        server = EventSocketServer(socketPath: socketPath, store: store)
        try server.start()
        let code = Relay.runExplicit(
            input: hookJSON("UserPromptSubmit"), socketPath: socketPath, provider: "claude-code",
            inspect: {
                ProcessEnrichment(
                    parentPID: 42, processTree: [42, 41], tty: nil,
                    ancestorNames: ["cursor helper (plugin)", "cursor"])
            })
        XCTAssertEqual(code, 0)
        await waitUntil("Explicit provider selection must override hook ancestry") {
            await self.activity(self.store.snapshot(), "claude-code#sess-relay") == .working
        }
    }

    func testRelayWithoutServerExitsZeroWithinDeadline() {
        let start = Date()
        let code = Relay.run(
            input: hookJSON("Stop"), socketPath: socketPath)
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertEqual(code, 0)
        XCTAssertLessThan(elapsed, 1.0, "offline relay must not block Claude Code")
    }

    func testRelayWithGarbageInputExitsZero() {
        XCTAssertEqual(
            Relay.run(input: Data("garbage".utf8), socketPath: socketPath), 0)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: EventSpool.Config.besideSocket(socketPath).url.path),
            "unmappable input must not be spooled")
    }

    func testRelayWithUnsupportedHookEventSendsNothingAndExitsZero() async throws {
        server = EventSocketServer(socketPath: socketPath, store: store)
        try server.start()
        XCTAssertEqual(
            Relay.run(
                input: hookJSON("PreToolUse"), socketPath: socketPath), 0)
        // Supported event sent afterwards is the observable barrier; once it
        // lands, any wrongly forwarded PreToolUse would also be in the store.
        XCTAssertEqual(
            Relay.run(
                input: hookJSON("Stop", sessionID: "barrier"),
                socketPath: socketPath), 0)
        await waitUntil("barrier event did not arrive") {
            await self.store.snapshot().sessions["claude-code#barrier"] != nil
        }
        let snapshot = await store.snapshot()
        XCTAssertEqual(snapshot.sessions.count, 1)
        XCTAssertNil(
            snapshot.sessions["claude-code#sess-relay"],
            "PreToolUse must not create a session")
    }

    func testUnqualifiedForeignHookIsDroppedButNestedClaudeDelivers() async throws {
        server = EventSocketServer(socketPath: socketPath, store: store)
        try server.start()
        XCTAssertEqual(
            Relay.run(
                input: hookJSON("SessionStart", sessionID: "cursor"),
                socketPath: socketPath,
                enrichment: ProcessEnrichment(
                    parentPID: 42, processTree: [42, 41], tty: nil,
                    ancestorNames: ["cursor helper (plugin)", "cursor"])),
            0)
        XCTAssertEqual(
            Relay.run(
                input: hookJSON("SessionStart", sessionID: "claude-in-cursor"),
                socketPath: socketPath,
                enrichment: ProcessEnrichment(
                    parentPID: 43, processTree: [43, 42, 41], tty: nil,
                    ancestorNames: ["claude", "zsh", "cursor"])),
            0)
        await waitUntil {
            await self.store.snapshot().sessions["claude-code#claude-in-cursor"] != nil
        }
        let snapshot = await store.snapshot()
        XCTAssertNil(snapshot.sessions["claude-code#cursor"])
    }

    func testHealthChecksDoNotConsumeEventBudget() async throws {
        server = EventSocketServer(
            socketPath: socketPath, store: store,
            rateLimit: .init(maxEvents: 1, perSeconds: 30))
        try server.start()
        for _ in 0..<17 {
            XCTAssertTrue(RelaySelfTestProbe.isListening(socketPath: socketPath))
        }
        XCTAssertEqual(server.diagnosticsSnapshot().accepted, 0)
        let before = await store.snapshot()
        XCTAssertTrue(before.sessions.isEmpty)
        XCTAssertEqual(Relay.run(input: hookJSON("SessionStart"), socketPath: socketPath), 0)
        await waitUntil {
            await self.store.snapshot().sessions["claude-code#sess-relay"] != nil
        }
        XCTAssertEqual(server.diagnosticsSnapshot().accepted, 1)
    }

    func testRuntimeCaptureResumesWithoutCarryingAnOfflinePartialFrame() async throws {
        let capture = RuntimeSessionCapture(provider: "codex", socketPath: socketPath)
        let frame = Data(
            """
            {"jsonrpc":"2.0","method":"thread/status/changed","params":{"threadId":"t-1","status":{"type":"active","activeFlags":[]}}}

            """.utf8)
        let midpoint = frame.count / 2
        XCTAssertTrue(capture.observe(frame.prefix(midpoint), direction: .providerToClient).isEmpty)
        XCTAssertFalse(
            RuntimeEventEmitter.emit(
                RuntimeLifecycleSignal(provider: "codex", sessionID: "offline", hookEventName: "Stop"),
                socketPath: socketPath))
        XCTAssertFalse(FileManager.default.fileExists(atPath: EventSpool.Config.besideSocket(socketPath).url.path))

        server = EventSocketServer(socketPath: socketPath, store: store)
        try server.start()
        XCTAssertTrue(capture.observe(frame.suffix(from: midpoint), direction: .providerToClient).isEmpty)
        XCTAssertEqual(capture.observe(frame, direction: .providerToClient).map(\.hookEventName), ["UserPromptSubmit"])
        await server.shutdown()
        XCTAssertTrue(capture.observe(frame, direction: .providerToClient).isEmpty)
    }

    func testProcessInspectorSeesOwnAncestry() {
        let enrichment = ProcessInspector.current()
        XCTAssertEqual(enrichment.parentPID, getppid())
        XCTAssertEqual(enrichment.processTree.first, getppid())
        XCTAssertFalse(enrichment.processTree.isEmpty)
    }

    /// Agent liveness fields: agent is the hook parent (getppid), with a
    /// real start time. Tree starts at that agent for correlation ancestry.
    func testProcessInspectorBindsAgentToHookParent() {
        let enrichment = ProcessInspector.current()
        let parent = getppid()
        XCTAssertEqual(enrichment.agentPID, parent)
        XCTAssertEqual(enrichment.parentPID, parent)
        XCTAssertEqual(enrichment.processTree.first, parent)
        XCTAssertNotNil(enrichment.agentStartTimeMicros)
        XCTAssertEqual(enrichment.agentStartTimeMicros, enrichment.parentStartTimeMicros)
        XCTAssertGreaterThan(enrichment.agentStartTimeMicros ?? 0, 0)
    }

    func testProcessInspectorRepeatedQueriesDoNotCorruptTheCaller() {
        let parent = getppid()

        for _ in 0..<200 {
            let enrichment = ProcessInspector.current()
            XCTAssertEqual(enrichment.parentPID, parent)
            XCTAssertEqual(enrichment.processTree.first, parent)
            XCTAssertGreaterThan(enrichment.parentStartTimeMicros ?? 0, 0)
        }
    }

    /// Minimal raw listener: bind+listen ourselves so we can decode the exact
    /// WireEvent bytes the relay sends, independent of the receiver's mapping.
    func receiveOneWireEvent(from relayRun: () -> Int32) throws -> WireEvent {
        let listenFD = socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(listenFD, 0)
        defer { close(listenFD) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            socketPath.utf8CString.withUnsafeBytes { src in
                raw.copyBytes(from: src.prefix(raw.count))
            }
        }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(listenFD, $0, size) }
        }
        XCTAssertEqual(bound, 0)
        XCTAssertEqual(listen(listenFD, 1), 0)

        let code = relayRun()
        XCTAssertEqual(code, 0)

        let clientFD = accept(listenFD, nil, nil)
        XCTAssertGreaterThanOrEqual(clientFD, 0)
        defer { close(clientFD) }

        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4_096)
        while !buffer.contains(0x0A) {
            let n = read(clientFD, &chunk, chunk.count)
            guard n > 0 else { break }
            buffer.append(contentsOf: chunk[0..<n])
        }
        let line = buffer.firstIndex(of: 0x0A).map { Data(buffer.prefix(upTo: $0)) } ?? buffer
        return try JSONDecoder().decode(WireEvent.self, from: line)
    }

    func testRelaySendsParentStartTimeGreaterThanZero() throws {
        let wire = try receiveOneWireEvent {
            Relay.run(
                input: self.hookJSON("SessionStart"), socketPath: self.socketPath)
        }
        XCTAssertGreaterThan(wire.parentStartTimeMicros ?? 0, 0)
    }
}
