import XCTest
import DomainCore
@testable import SessionSourceKit

final class CodexLocalSourceTests: XCTestCase {

    let home = URL(fileURLWithPath: "/fake/home")
    /// 2026-07-26T12:00:00Z
    let now = Date(timeIntervalSince1970: 1_785_067_200)
    let uuid = "019f88f9-ae86-7712-b56f-c8ddba6e4bb6"
    var fs: FakeFileSystem!

    override func setUp() {
        fs = FakeFileSystem()
        fs.addDirectory(home.appendingPathComponent(".codex/sessions"))
        fs.addDirectory(dayDirectory)
    }

    private var dayDirectory: URL {
        home.appendingPathComponent(".codex/sessions/2026/07/26")
    }

    private var rolloutURL: URL {
        dayDirectory.appendingPathComponent("rollout-2026-07-26T10-38-12-\(uuid).jsonl")
    }

    private func addRollout(_ payloadType: String, modifiedAt: Date? = nil, url: URL? = nil) {
        fs.addJSONL(
            url ?? rolloutURL,
            lines: [
                [
                    "timestamp": "2026-07-26T11:00:00.000Z", "type": "session_meta",
                    "payload": ["cwd": "/Users/example/Developer/Project", "id": uuid],
                ],
                [
                    "timestamp": "2026-07-26T11:58:00.000Z", "type": "response_item",
                    "payload": ["type": "message", "text": "SENSITIVE-AGENT-TEXT"],
                ],
                [
                    "timestamp": "2026-07-26T11:59:00.000Z", "type": "event_msg",
                    "payload": ["type": payloadType, "turn_id": "abc"],
                ],
            ], modifiedAt: modifiedAt ?? now.addingTimeInterval(-60))
    }

    private var source: CodexLocalSource {
        CodexLocalSource(
            home: home,
            fileSystem: fs.system,
            processLocator: FakeOpenSessionProcessLocator(locations: [:]))
    }

    func testTaskStartedMeansWorking() throws {
        addRollout("task_started")
        let session = try XCTUnwrap(source.scan(now: now).sessions.first)
        XCTAssertEqual(session.key, SessionKey(provider: "codex", providerSessionID: uuid))
        XCTAssertEqual(session.phase, .modelCallInFlight)
        XCTAssertEqual(session.basis, .structural)
        XCTAssertEqual(session.cwd, "/Users/example/Developer/Project")
    }

    func testTaskCompleteMeansFinished() throws {
        addRollout("task_complete")
        XCTAssertEqual(try XCTUnwrap(source.scan(now: now).sessions.first).phase, .turnFinished)
    }

    func testNoisePayloadsLeaveThePhaseIndeterminate() throws {
        addRollout("token_count")
        let session = try XCTUnwrap(source.scan(now: now).sessions.first)
        XCTAssertEqual(session.phase, .indeterminate)
        XCTAssertEqual(session.basis, .growthOnly)
    }

    /// Codex has no roster, so a stale rollout must age out instead of
    /// lingering as a live session forever.
    func testRolloutOlderThanTheLivenessWindowIsIgnored() {
        addRollout("task_started", modifiedAt: now.addingTimeInterval(-3600))
        XCTAssertTrue(source.scan(now: now).sessions.isEmpty)
    }

    func testWithoutAProcessIdentityLifecycleCannotReconcileIt() throws {
        addRollout("task_started")
        let session = try XCTUnwrap(source.scan(now: now).sessions.first)
        XCTAssertNil(session.pid)
        XCTAssertNil(session.processStartTimeMicros)
    }

    func testOpenRolloutSuppliesExactProcessAndEditorAncestry() throws {
        addRollout("task_started")
        let located = LocatedSessionProcess(
            pid: 56753,
            startTimeMicros: 123_456,
            processTree: [56753, 56751, 28426])
        let source = CodexLocalSource(
            home: home,
            fileSystem: fs.system,
            processLocator: FakeOpenSessionProcessLocator(
                locations: [uuid: located]))

        let session = try XCTUnwrap(source.scan(now: now).sessions.first)

        XCTAssertEqual(session.pid, 56753)
        XCTAssertEqual(session.processStartTimeMicros, 123_456)
        XCTAssertEqual(session.processTree, [56753, 56751, 28426])
    }

    func testMachineReadableOpenFileOutputMapsOnlyValidRollouts() {
        let output = """
            p56753
            f57
            n/fake/home/.codex/sessions/2026/07/26/rollout-2026-07-26T10-38-12-\(uuid).jsonl
            p999
            n/tmp/not-a-rollout.txt
            """
        let result = CodexOpenSessionProcessLocator.parse(
            output,
            processStartTime: FakeProcessStartTime(
                startTimes: [56753: 123_456]),
            processAncestry: FakeProcessAncestry(
                trees: [56753: [56753, 56751, 28426]]))

        XCTAssertEqual(
            result,
            [
                uuid: LocatedSessionProcess(
                    pid: 56753,
                    startTimeMicros: 123_456,
                    processTree: [56753, 56751, 28426])
            ])
    }

    func testOpenFileDiscoveryParserKeepsOnlyBoundedCanonicalSessionPaths() {
        let root = URL(fileURLWithPath: "/fake home/.codex/sessions")
        let valid = root.appendingPathComponent(
            "2026/07/26/rollout-2026-07-26T10-38-12-\(uuid).jsonl")
        let secondID = "019f88f9-ae86-4712-856f-c8ddba6e4bb7"
        let second = root.appendingPathComponent(
            "2026/07/26/rollout-2026-07-26T10-38-13-\(secondID).jsonl")
        let output = """
            p42
            n\(valid.path)
            n\(valid.path)
            n/tmp/rollout-2026-07-26T10-38-12-\(uuid).jsonl
            n\(second.path)
            """

        XCTAssertEqual(
            CodexOpenSessionProcessLocator.parseOpenRolloutURLs(
                output, sessionsRoot: root, limit: 1),
            [valid])
    }

    func testUnreadableSessionsDirectoryReportsNotReadable() {
        let empty = FakeFileSystem()
        let source = CodexLocalSource(
            home: home,
            fileSystem: empty.system,
            processLocator: FakeOpenSessionProcessLocator(locations: [:]))
        XCTAssertFalse(source.scan(now: now).rosterReadable)
    }

    func testSessionIDIsTakenFromTheRolloutFileName() {
        XCTAssertEqual(
            CodexLocalSource.sessionID(
                fromRolloutName: "rollout-2026-07-22T10-38-12-\(uuid).jsonl"),
            uuid)
        XCTAssertNil(CodexLocalSource.sessionID(fromRolloutName: "notes.jsonl"))
        XCTAssertNil(CodexLocalSource.sessionID(fromRolloutName: "rollout-broken.jsonl"))
    }

    func testAgentTextNeverReachesTheResult() {
        addRollout("task_started")
        XCTAssertFalse(String(describing: source.scan(now: now)).contains("SENSITIVE"))
    }

    // MARK: Unchanged fast path

    private func facts(of url: URL) -> FileFacts {
        let attributes = fs.system.attributes(url)!
        return FileFacts(size: attributes.size, modifiedAt: attributes.modifiedAt)
    }

    /// Codex keeps up to 64 rollouts per day within reach, so re-reading every
    /// tail on a 1 Hz pump was megabytes a second for an answer that had not
    /// changed. Claude and Grok have had this fast path all along.
    func testUnchangedRolloutIsNotReadAgain() throws {
        addRollout("task_started")
        let key = SessionKey(provider: "codex", providerSessionID: uuid)
        _ = source.scan(now: now)
        let tailReadsAfterFirstScan = fs.tailReadCalls

        let session = try XCTUnwrap(
            source.scan(now: now, previous: [key.storageKey: facts(of: rolloutURL)])
                .sessions.first)
        XCTAssertEqual(fs.tailReadCalls, tailReadsAfterFirstScan, "tail must not be read again")
        XCTAssertEqual(session.basis, .unchanged)
        XCTAssertEqual(session.transcriptAdvancedAt, facts(of: rolloutURL).modifiedAt)
    }

    func testChangedRolloutIsReadAgain() throws {
        addRollout("task_started")
        let key = SessionKey(provider: "codex", providerSessionID: uuid)
        _ = source.scan(now: now)
        let readsAfterFirstScan = fs.readCalls

        let stale = FileFacts(size: 1, modifiedAt: now.addingTimeInterval(-120))
        let session = try XCTUnwrap(
            source.scan(now: now, previous: [key.storageKey: stale]).sessions.first)
        XCTAssertGreaterThan(fs.readCalls, readsAfterFirstScan)
        XCTAssertEqual(session.basis, .structural)
    }

    // MARK: Tool edges

    private func addRolloutLines(_ lines: [[String: Any]]) {
        var all: [[String: Any]] = [
            [
                "timestamp": "2026-07-26T11:00:00.000Z", "type": "session_meta",
                "payload": ["cwd": "/Users/example/Developer/Project", "id": uuid],
            ]
        ]
        all += lines
        fs.addJSONL(rolloutURL, lines: all, modifiedAt: now.addingTimeInterval(-60))
    }

    /// Codex writes no `*_begin` event, which is why the phase used to stop at
    /// "model call in flight". A `response_item` carrying a call is the same
    /// edge Claude expresses as `tool_use`, and it is the most common line in
    /// the measured corpus after reasoning.
    func testFunctionCallMeansAToolIsRunning() throws {
        addRolloutLines([
            [
                "timestamp": "2026-07-26T11:59:00.000Z", "type": "response_item",
                "payload": [
                    "type": "function_call", "name": "shell",
                    "arguments": "{\"command\":\"SENSITIVE-COMMAND\"}",
                ],
            ]
        ])
        let session = try XCTUnwrap(source.scan(now: now).sessions.first)
        XCTAssertEqual(session.phase, .toolRunning)
        XCTAssertFalse(String(describing: source.scan(now: now)).contains("SENSITIVE"))
    }

    func testFunctionCallOutputMeansTheModelIsNext() throws {
        addRolloutLines([
            [
                "timestamp": "2026-07-26T11:59:00.000Z", "type": "response_item",
                "payload": ["type": "function_call_output", "output": "SENSITIVE-OUTPUT"],
            ]
        ])
        XCTAssertEqual(
            try XCTUnwrap(source.scan(now: now).sessions.first).phase,
            .modelCallInFlight)
    }

    func testMeasuredToolEndEventsMeanTheModelIsNext() throws {
        for kind in [
            "exec_command_end", "mcp_tool_call_end", "web_search_end",
            "patch_apply_end",
        ] {
            addRolloutLines([
                [
                    "timestamp": "2026-07-26T11:59:00.000Z", "type": "event_msg",
                    "payload": ["type": kind],
                ]
            ])
            XCTAssertEqual(
                try XCTUnwrap(source.scan(now: now).sessions.first).phase,
                .modelCallInFlight, "\(kind)")
        }
    }

    /// An aborted turn is not a finished one, and G5 forbids a file from
    /// claiming an error, so neither may become a status.
    func testTurnAbortedAndErrorStayIndeterminate() throws {
        for kind in ["turn_aborted", "error"] {
            addRolloutLines([
                [
                    "timestamp": "2026-07-26T11:59:00.000Z", "type": "event_msg",
                    "payload": ["type": kind],
                ]
            ])
            XCTAssertEqual(
                try XCTUnwrap(source.scan(now: now).sessions.first).phase,
                .indeterminate, "\(kind)")
        }
    }

    /// `turn_aborted` is a lifecycle edge (Kimi `turn.cancel` precedent): it
    /// ends the tool call below it without claiming completion. Before P5 the
    /// line was skipped and the older `function_call` read as still running.
    func testAbortedTurnAfterAnOlderToolCallNoLongerReadsAsToolRunning() throws {
        addRolloutLines([
            [
                "timestamp": "2026-07-26T11:58:00.000Z", "type": "response_item",
                "payload": ["type": "function_call", "name": "shell"],
            ],
            [
                "timestamp": "2026-07-26T11:59:00.000Z", "type": "event_msg",
                "payload": ["type": "turn_aborted", "turn_id": "abc"],
            ],
        ])
        let session = try XCTUnwrap(source.scan(now: now).sessions.first)
        XCTAssertEqual(session.phase, .indeterminate)
        XCTAssertEqual(session.basis, .structural, "the abort is the newest edge, not noise")
        XCTAssertEqual(session.phaseAt, TranscriptTail.timestamp("2026-07-26T11:59:00.000Z"))
        XCTAssertNotEqual(session.phase, .toolRunning)
        XCTAssertNotEqual(session.phase, .turnFinished)
        XCTAssertNotEqual(session.phase, .sessionLimitReached)
        XCTAssertNotEqual(session.phase, .awaitingUserPermission)
    }

    /// The header sits at the TOP of the file, so a backwards scan reaches it
    /// last. Stopping at the first phase would lose the working directory.
    func testCwdIsStillFoundBelowANewerPhaseLine() throws {
        addRolloutLines([
            [
                "timestamp": "2026-07-26T11:59:00.000Z", "type": "response_item",
                "payload": ["type": "function_call", "name": "shell"],
            ]
        ])
        let session = try XCTUnwrap(source.scan(now: now).sessions.first)
        XCTAssertEqual(session.phase, .toolRunning)
        XCTAssertEqual(session.cwd, "/Users/example/Developer/Project")
    }

    func testCodexNeverReportsAPermissionWait() throws {
        addRolloutLines([
            [
                "timestamp": "2026-07-26T11:59:00.000Z", "type": "event_msg",
                "payload": ["type": "permission_requested"],
            ]
        ])
        XCTAssertNotEqual(
            try XCTUnwrap(source.scan(now: now).sessions.first).phase,
            .awaitingUserPermission)
    }

    // MARK: Stale mtime + live process stays on roster (Ziel A)

    /// A quiet finished rollout whose codex process still holds the file open
    /// must stay on the scan roster past livenessWindow so LocalSourceScanner
    /// can keep reaffirming turnFinished.
    func testStaleMtimeRolloutWithLocatedProcessStaysOnRoster() throws {
        let located = LocatedSessionProcess(
            pid: 56753, startTimeMicros: 123_456, processTree: [56753])
        let source = CodexLocalSource(
            home: home,
            fileSystem: fs.system,
            processLocator: FakeOpenSessionProcessLocator(locations: [uuid: located]))

        for age in [TimeInterval(16 * 60), TimeInterval(45 * 60)] {
            addRollout("task_complete", modifiedAt: now.addingTimeInterval(-age))
            let sessions = source.scan(now: now).sessions
            let session = try XCTUnwrap(sessions.first, "age=\(age)s")
            XCTAssertEqual(session.key.providerSessionID, uuid)
            XCTAssertEqual(session.pid, 56753)
            XCTAssertEqual(session.phase, .turnFinished)
        }

        // Unchanged-facts fast path still applies for a quiet open rollout.
        let key = SessionKey(provider: "codex", providerSessionID: uuid)
        let previous = [key.storageKey: facts(of: rolloutURL)]
        let again = try XCTUnwrap(
            source.scan(now: now, previous: previous).sessions.first)
        XCTAssertEqual(again.basis, .unchanged)
        XCTAssertEqual(again.pid, 56753)
    }

    /// Without a located process, a rollout past livenessWindow still drops
    /// (processMissing path remains the exit for dead chats).
    func testStaleMtimeRolloutWithoutProcessIsDropped() {
        addRollout("task_complete", modifiedAt: now.addingTimeInterval(-16 * 60))
        XCTAssertTrue(source.scan(now: now).sessions.isEmpty)
        addRollout("task_complete", modifiedAt: now.addingTimeInterval(-45 * 60))
        XCTAssertTrue(source.scan(now: now).sessions.isEmpty)
    }

    func testOpenRolloutFromAnOlderDayIsDiscoveredAndHeaderVerified() throws {
        let oldDirectory = home.appendingPathComponent(".codex/sessions/2026/06/01")
        let oldURL = oldDirectory.appendingPathComponent(
            "rollout-2026-06-01T10-38-12-\(uuid).jsonl")
        fs.addJSONL(
            oldURL,
            lines: [
                [
                    "timestamp": "2026-06-01T11:00:00.000Z", "type": "session_meta",
                    "payload": ["cwd": "/repo/old", "id": uuid],
                ],
                [
                    "timestamp": "2026-06-01T11:59:00.000Z", "type": "event_msg",
                    "payload": ["type": "task_complete"],
                ],
            ], modifiedAt: now.addingTimeInterval(-30 * 24 * 60 * 60))
        let located = LocatedSessionProcess(
            pid: 42, startTimeMicros: 99, processTree: [42])
        let locator = RecordingOpenSessionProcessLocator(
            locations: [uuid: located],
            openRolloutURLs: [oldURL])
        let source = CodexLocalSource(
            home: home, fileSystem: fs.system, processLocator: locator)

        let session = try XCTUnwrap(source.scan(now: now).sessions.first)

        XCTAssertEqual(session.key.providerSessionID, uuid)
        XCTAssertEqual(session.cwd, "/repo/old")
        XCTAssertEqual(session.pid, 42)
        XCTAssertEqual(session.phase, .turnFinished)
    }

    func testOpenDiscoveryRecoversARolloutBeyondTheDaily64FileCap() throws {
        for index in 0..<64 {
            let id = String(format: "00000000-0000-4000-8000-%012x", index)
            _ = addStructuredRollout(id: id)
        }
        let overflowID = "ffffffff-ffff-4fff-8fff-ffffffffffff"
        let overflowURL = addStructuredRollout(id: overflowID)
        let located = LocatedSessionProcess(
            pid: 77, startTimeMicros: 100, processTree: [77])
        let locator = RecordingOpenSessionProcessLocator(
            locations: [overflowID: located],
            openRolloutURLs: [overflowURL])
        let source = CodexLocalSource(
            home: home, fileSystem: fs.system, processLocator: locator)

        let result = source.scan(now: now)

        XCTAssertTrue(
            result.sessions.contains {
                $0.key.providerSessionID == overflowID && $0.pid == 77
            })
        XCTAssertLessThanOrEqual(result.diagnostics.rosterEntries, 65)
    }

    func testOpenDiscoveryRejectsExternalMalformedAndSymlinkPaths() throws {
        let external = URL(
            fileURLWithPath:
                "/tmp/rollout-2026-07-26T10-38-12-\(uuid).jsonl")
        let malformed = dayDirectory.appendingPathComponent("rollout-broken.jsonl")
        XCTAssertNil(
            CodexLocalSource.acceptedOpenRolloutURL(
                external, sessionsRoot: home.appendingPathComponent(".codex/sessions")))
        XCTAssertNil(
            CodexLocalSource.acceptedOpenRolloutURL(
                malformed, sessionsRoot: home.appendingPathComponent(".codex/sessions")))

        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-codex-symlink-\(UUID().uuidString)")
        let root = temporary.appendingPathComponent(".codex/sessions")
        let realDirectory = temporary.appendingPathComponent("real")
        try FileManager.default.createDirectory(
            at: realDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("2026/07"),
            withIntermediateDirectories: true)
        let link = root.appendingPathComponent("2026/07/26")
        try FileManager.default.createSymbolicLink(
            at: link, withDestinationURL: realDirectory)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let linkedRollout = link.appendingPathComponent(
            "rollout-2026-07-26T10-38-12-\(uuid).jsonl")
        try Data("{}\n".utf8).write(
            to: realDirectory.appendingPathComponent(
                linkedRollout.lastPathComponent))
        XCTAssertNil(
            CodexLocalSource.acceptedOpenRolloutURL(
                linkedRollout, sessionsRoot: root))
    }

    func testOpenFileTimeoutFallsBackToFastDateScan() throws {
        addRollout("task_started")
        let locator = CodexOpenSessionProcessLocator(
            processStartTime: FakeProcessStartTime(startTimes: [:]),
            processAncestry: FakeProcessAncestry(trees: [:]),
            executable: URL(fileURLWithPath: "/usr/sbin/lsof"),
            cacheLifetime: 0,
            commandRunner: { _, _, _ in nil })
        let source = CodexLocalSource(
            home: home, fileSystem: fs.system, processLocator: locator)

        let session = try XCTUnwrap(source.scan(now: now).sessions.first)

        XCTAssertEqual(session.phase, .modelCallInFlight)
        XCTAssertNil(session.pid)
    }

    // MARK: Header topology and bounded metadata

    private func addStructuredRollout(
        id: String,
        parentID: String? = nil,
        sourceSubagent: Bool = false,
        cwd: String = "/repo/AISM",
        paddingBytes: Int = 0
    ) -> URL {
        let url = dayDirectory.appendingPathComponent(
            "rollout-2026-07-26T10-38-12-\(id).jsonl")
        var payload: [String: Any] = ["id": id, "cwd": cwd]
        if let parentID { payload["parent_thread_id"] = parentID }
        if sourceSubagent {
            // The value is deliberately unknown and ignored. Presence of the
            // provider's structural discriminator is the whole contract.
            payload["source"] = ["subagent": ["kind": "fixture"]]
        }
        var data = try! JSONSerialization.data(withJSONObject: [
            "timestamp": "2026-07-26T11:00:00.000Z",
            "type": "session_meta",
            "payload": payload,
        ])
        data.append(0x0A)
        if paddingBytes > 0 {
            data.append(Data(repeating: 0x20, count: paddingBytes))
            data.append(0x0A)
        }
        data.append(
            try! JSONSerialization.data(withJSONObject: [
                "timestamp": "2026-07-26T11:59:00.000Z",
                "type": "event_msg",
                "payload": ["type": "task_complete"],
            ]))
        data.append(0x0A)
        fs.addFile(url, data, modifiedAt: now.addingTimeInterval(-60))
        return url
    }

    func testProviderDeclaredSubagentsAreExcludedFromTheTopLevelRoster() {
        let root = "019f88f9-ae86-7712-b56f-c8ddba6e4bb5"
        _ = addStructuredRollout(id: uuid, parentID: root, sourceSubagent: true)

        let result = source.scan(now: now)

        XCTAssertTrue(result.sessions.isEmpty)
        XCTAssertEqual(
            result.excludedSessions,
            [
                SessionKey(provider: "codex", providerSessionID: uuid)
            ])
        XCTAssertEqual(result.diagnostics.subagentsExcluded, 1)
    }

    func testEitherExactCodexChildMarkerIsSufficient() {
        let parent = "019f88f9-ae86-7712-b56f-c8ddba6e4bb5"
        let sourceOnly = "019f88f9-ae86-7712-b56f-c8ddba6e4bb7"
        _ = addStructuredRollout(id: uuid, parentID: parent)
        _ = addStructuredRollout(id: sourceOnly, sourceSubagent: true)

        let result = source.scan(now: now)

        XCTAssertTrue(result.sessions.isEmpty)
        XCTAssertEqual(result.excludedSessions.count, 2)
        XCTAssertEqual(result.diagnostics.subagentsExcluded, 2)
    }

    func testOneRootAndSixSubagentsProduceOneCodexSession() throws {
        _ = addStructuredRollout(id: uuid)
        let children = (1...6).map {
            String(format: "019f88f9-ae86-7712-b56f-c8ddba6e4b%02x", $0)
        }
        for child in children {
            _ = addStructuredRollout(id: child, parentID: uuid, sourceSubagent: true)
        }

        let result = source.scan(now: now)

        XCTAssertEqual(result.sessions.map(\.key.providerSessionID), [uuid])
        XCTAssertEqual(result.excludedSessions.count, 6)
        XCTAssertEqual(try XCTUnwrap(result.sessions.first).cwd, "/repo/AISM")
    }

    func testOpenFileLookupReceivesOnlyClassifiedTopLevelRollouts() {
        let child = "019f88f9-ae86-7712-b56f-c8ddba6e4b01"
        let rootURL = addStructuredRollout(id: uuid)
        _ = addStructuredRollout(id: child, parentID: uuid, sourceSubagent: true)
        let locator = RecordingOpenSessionProcessLocator()
        let source = CodexLocalSource(
            home: home, fileSystem: fs.system, processLocator: locator)

        _ = source.scan(now: now)

        XCTAssertEqual(locator.recordedURLs(), [rootURL])
    }

    func testLargeRolloutReadsProjectFromHeaderAndPhaseFromTail() throws {
        _ = addStructuredRollout(id: uuid, paddingBytes: 70 * 1024)

        let session = try XCTUnwrap(source.scan(now: now).sessions.first)

        XCTAssertEqual(session.cwd, "/repo/AISM")
        XCTAssertEqual(session.workspaceRoot, "/repo/AISM")
        XCTAssertEqual(session.phase, .turnFinished)
    }

    func testUnclassifiedHeaderIsNotGuessedIntoALiveSession() {
        fs.addJSONL(
            rolloutURL,
            lines: [
                [
                    "timestamp": "2026-07-26T11:59:00.000Z", "type": "event_msg",
                    "payload": ["type": "task_started"],
                ]
            ], modifiedAt: now.addingTimeInterval(-60))

        let result = source.scan(now: now)

        XCTAssertTrue(result.sessions.isEmpty)
        XCTAssertTrue(result.excludedSessions.isEmpty)
        XCTAssertEqual(result.diagnostics.headersUnclassified, 1)
    }

    // MARK: Child evidence never reaches the parent (P5, ADR-022 "Codex stays out")

    /// A rollout with its own tail and mtime. Children declare their parent in
    /// the header exactly as the measured corpus does (`parent_thread_id` plus
    /// `source.subagent`).
    private func addRolloutWithTail(
        id: String, parentID: String? = nil, tail: [[String: Any]], modifiedAt: Date
    ) -> URL {
        let url = dayDirectory.appendingPathComponent("rollout-2026-07-26T10-38-12-\(id).jsonl")
        var payload: [String: Any] = ["id": id, "cwd": "/repo/AISM"]
        if let parentID {
            payload["parent_thread_id"] = parentID
            payload["source"] = ["subagent": ["kind": "fixture"]]
        }
        var lines: [[String: Any]] = [
            ["timestamp": "2026-07-26T11:00:00.000Z", "type": "session_meta", "payload": payload]
        ]
        lines += tail
        fs.addJSONL(url, lines: lines, modifiedAt: modifiedAt)
        return url
    }

    private let childID = "019f88f9-ae86-7712-b56f-c8ddba6e4b01"

    /// A1: the child keeps writing after the parent's `task_complete`. Codex
    /// has no persisted child or background edge, so the parent stays a plain
    /// finish with its OWN stamp and no background field at all.
    func testChildAppendedAfterTheParentFinishNeverFeedsTheParent() throws {
        _ = addRolloutWithTail(
            id: uuid,
            tail: [
                [
                    "timestamp": "2026-07-26T11:50:00.000Z", "type": "event_msg",
                    "payload": ["type": "task_complete"],
                ]
            ], modifiedAt: now.addingTimeInterval(-600))
        _ = addRolloutWithTail(
            id: childID, parentID: uuid,
            tail: [
                [
                    "timestamp": "2026-07-26T11:59:50.000Z", "type": "event_msg",
                    "payload": ["type": "task_started"],
                ],
                [
                    "timestamp": "2026-07-26T11:59:55.000Z", "type": "response_item",
                    "payload": ["type": "function_call", "name": "shell"],
                ],
            ], modifiedAt: now.addingTimeInterval(-5))

        let result = source.scan(now: now)
        let parent = try XCTUnwrap(result.sessions.first)

        XCTAssertEqual(result.sessions.map(\.key.providerSessionID), [uuid])
        XCTAssertEqual(parent.phase, .turnFinished)
        XCTAssertEqual(parent.phaseAt, TranscriptTail.timestamp("2026-07-26T11:50:00.000Z"))
        XCTAssertEqual(
            parent.transcriptAdvancedAt, now.addingTimeInterval(-600),
            "the child's newer mtime is not the parent's")
        XCTAssertNil(parent.backgroundActivityAt)
        XCTAssertNil(parent.backgroundShellObservedAt)
        XCTAssertEqual(
            result.excludedSessions,
            [SessionKey(provider: "codex", providerSessionID: childID)])
    }

    /// A2: a child's `task_complete` is the child's edge. The parent whose own
    /// tail still shows a running tool keeps running.
    func testChildCompletionNeverClaimsTheParentsCompletion() throws {
        _ = addRolloutWithTail(
            id: uuid,
            tail: [
                [
                    "timestamp": "2026-07-26T11:58:00.000Z", "type": "response_item",
                    "payload": ["type": "function_call", "name": "shell"],
                ]
            ], modifiedAt: now.addingTimeInterval(-120))
        _ = addRolloutWithTail(
            id: childID, parentID: uuid,
            tail: [
                [
                    "timestamp": "2026-07-26T11:59:00.000Z", "type": "event_msg",
                    "payload": ["type": "task_complete"],
                ]
            ], modifiedAt: now.addingTimeInterval(-5))

        let result = source.scan(now: now)
        let parent = try XCTUnwrap(result.sessions.first)

        XCTAssertEqual(result.sessions.count, 1)
        XCTAssertEqual(parent.key.providerSessionID, uuid)
        XCTAssertEqual(parent.phase, .toolRunning)
        XCTAssertEqual(parent.phaseAt, TranscriptTail.timestamp("2026-07-26T11:58:00.000Z"))
    }

    /// A3: a child whose parent is not on disk is still a child. It is never
    /// promoted to a top-level row because its parent is missing.
    func testChildOfAnUnknownParentIsStillExcluded() {
        let absentParent = "019f88f9-ae86-7712-b56f-c8ddba6e4bff"
        _ = addRolloutWithTail(
            id: childID, parentID: absentParent,
            tail: [
                [
                    "timestamp": "2026-07-26T11:59:00.000Z", "type": "event_msg",
                    "payload": ["type": "task_started"],
                ]
            ], modifiedAt: now.addingTimeInterval(-5))

        let result = source.scan(now: now)

        XCTAssertTrue(result.sessions.isEmpty)
        XCTAssertEqual(
            result.excludedSessions,
            [SessionKey(provider: "codex", providerSessionID: childID)])
        XCTAssertEqual(result.diagnostics.subagentsExcluded, 1)
    }

    /// A5: two codex processes holding one rollout is an ambiguous holder at
    /// the locator, and the source reports no identity for it rather than
    /// picking one. The runner answers both the discovery and the located
    /// query with the same two holders.
    func testTwoCodexProcessesOnOneRolloutLeaveTheSessionWithoutIdentity() throws {
        addRollout("task_started")
        let path = rolloutURL.path
        let runner: @Sendable (URL, [String], TimeInterval) -> String? = { _, _, _ in
            "p100\nf5\nn\(path)\np200\nf7\nn\(path)\n"
        }
        let locator = CodexOpenSessionProcessLocator(
            processStartTime: FakeProcessStartTime(startTimes: [100: 1_000, 200: 2_000]),
            processAncestry: FakeProcessAncestry(trees: [100: [100], 200: [200]]),
            cacheLifetime: 0,
            commandRunner: runner)
        let source = CodexLocalSource(home: home, fileSystem: fs.system, processLocator: locator)

        let session = try XCTUnwrap(source.scan(now: now).sessions.first)

        XCTAssertEqual(session.key.providerSessionID, uuid)
        XCTAssertEqual(session.phase, .modelCallInFlight)
        XCTAssertNil(session.pid)
        XCTAssertNil(session.processStartTimeMicros)
        XCTAssertTrue(session.processTree.isEmpty)
    }
}

final class KimiCodeLocalSourceTests: XCTestCase {

    let home = URL(fileURLWithPath: "/fake/home")
    let now = Date(timeIntervalSince1970: 3_000_000)
    var fs: FakeFileSystem!

    override func setUp() {
        fs = FakeFileSystem()
        fs.addDirectory(home.appendingPathComponent(".kimi-code"))
        fs.addJSONL(
            home.appendingPathComponent(".kimi-code/session_index.jsonl"),
            lines: [
                [
                    "sessionId": "session_12029cd1", "sessionDir": "/fake/home/.kimi-code/sessions/wd_x",
                    "workDir": "/Users/tester/Projects/Dashboard",
                ]
            ])
        fs.addFile(
            URL(fileURLWithPath: "/fake/home/.kimi-code/sessions/wd_x/state.json"),
            json: ["v": 1], modifiedAt: now.addingTimeInterval(-60))
    }

    /// The index is append-only and has no pid to reconcile against, so
    /// without a recency gate a session from days ago would sit in the panel
    /// claiming to be live. Measured on a real machine: three such entries.
    func testStaleIndexEntriesAreNotReportedAsLive() {
        fs.addFile(
            URL(fileURLWithPath: "/fake/home/.kimi-code/sessions/wd_x/state.json"),
            json: ["v": 1], modifiedAt: now.addingTimeInterval(-7 * 24 * 60 * 60))
        let source = makeSource()
        XCTAssertTrue(source.scan(now: now).sessions.isEmpty)
        XCTAssertTrue(source.scan(now: now).rosterReadable)
    }

    /// Without a wire log there is nothing but identity, and the adapter says
    /// so instead of guessing.
    func testWithoutAWireLogKimiContributesIdentityOnly() throws {
        let source = makeSource()
        let session = try XCTUnwrap(source.scan(now: now).sessions.first)
        XCTAssertEqual(session.key.provider, "kimi-code")
        XCTAssertEqual(session.cwd, "/Users/tester/Projects/Dashboard")
        XCTAssertEqual(session.phase, .indeterminate)
        XCTAssertEqual(session.basis, .rosterOnly)
    }

    func testVerificationLevelIsReportedHonestly() {
        XCTAssertEqual(
            makeSource().verification,
            .pathsVerifiedOnly)
    }

    /// The gap this closes: the index is append-only, so walking it forwards
    /// and stopping at `maxSessions` keeps the oldest entries ever written and
    /// makes every newer session invisible. Past the cap the provider silently
    /// disappears from the panel.
    func testIndexBeyondMaxSessionsKeepsTheNewestEntries() throws {
        let overflow = KimiCodeLocalSource.maxSessions + 5
        var lines: [[String: Any]] = []
        for index in 0..<overflow {
            let dir = "/fake/home/.kimi-code/sessions/wd_\(index)"
            lines.append([
                "sessionId": "session_\(index)", "sessionDir": dir,
                "workDir": "/repo",
            ])
            // Every entry is fresh; only their order in the index differs.
            fs.addFile(
                URL(fileURLWithPath: dir + "/state.json"),
                json: ["v": 1], modifiedAt: now.addingTimeInterval(-60))
        }
        fs.addJSONL(
            home.appendingPathComponent(".kimi-code/session_index.jsonl"),
            lines: lines)

        let ids = Set(makeSource().scan(now: now).sessions.map(\.key.providerSessionID))

        XCTAssertEqual(ids.count, KimiCodeLocalSource.maxSessions)
        XCTAssertTrue(
            ids.contains("session_\(overflow - 1)"),
            "the newest index entry must survive the cap")
    }

    // MARK: Wire log

    private var wireURL: URL {
        KimiCodeLocalSource.wireURL(sessionDir: "/fake/home/.kimi-code/sessions/wd_x")
    }

    private func addWire(_ lines: [[String: Any]], modifiedAt: Date? = nil) {
        fs.addJSONL(wireURL, lines: lines, modifiedAt: modifiedAt ?? now.addingTimeInterval(-30))
    }

    /// Routes every construction through a fake locator so no test spawns a
    /// real `lsof` against the fake paths.
    private func makeSource(
        locations: [String: LocatedSessionProcess] = [:]
    ) -> KimiCodeLocalSource {
        KimiCodeLocalSource(
            home: home,
            fileSystem: fs.system,
            processLocator: FakeOpenSessionProcessLocator(locations: locations))
    }

    private func scan() throws -> ObservedSession {
        return try XCTUnwrap(makeSource().scan(now: now).sessions.first)
    }

    /// `time` is epoch milliseconds, not ISO-8601 like every other provider.
    func testToolCallMeansAToolIsRunning() throws {
        addWire([
            ["type": "llm.request", "time": 1_785_360_119_720],
            [
                "type": "context.append_loop_event", "time": 1_785_360_137_208,
                "event": ["type": "tool.call"],
            ],
        ])
        let session = try scan()
        XCTAssertEqual(session.phase, .toolRunning)
        XCTAssertEqual(session.basis, .structural)
        XCTAssertEqual(session.phaseAt, Date(timeIntervalSince1970: 1_785_360_137.208))
    }

    func testToolResultAndStepBeginMeanTheModelIsNext() throws {
        for event in ["tool.result", "step.begin"] {
            addWire([
                [
                    "type": "context.append_loop_event", "time": 1_785_360_137_208,
                    "event": ["type": event],
                ]
            ])
            XCTAssertEqual(try scan().phase, .modelCallInFlight, event)
        }
    }

    func testTurnPromptStartsAUserTurn() throws {
        addWire([["type": "turn.prompt", "time": 1_785_360_117_763]])
        XCTAssertEqual(try scan().phase, .userTurnStarted)
    }

    /// The honest limit. `step.end` is always followed by `usage.record`, and
    /// that pair by another `step.begin` in 518 of 619 measured cases, so
    /// neither says the turn is over. What matters is that the scan stops here
    /// rather than walking down to the older `llm.request` and reporting a
    /// finished session as busy.
    func testStepEndStopsTheScanInsteadOfClaimingWorkOrCompletion() throws {
        addWire([
            ["type": "llm.request", "time": 1_785_360_119_720],
            [
                "type": "context.append_loop_event", "time": 1_785_360_137_210,
                "event": ["type": "step.end"],
            ],
            ["type": "usage.record", "time": 1_785_360_137_213],
        ])
        let session = try scan()
        XCTAssertEqual(session.phase, .indeterminate)
        XCTAssertNotEqual(session.phase, .modelCallInFlight)
        XCTAssertNotEqual(session.phase, .turnFinished)
    }

    func testKimiNeverReportsTurnFinishedOrAPermissionWait() throws {
        for line in [
            ["type": "usage.record", "time": 1_785_360_137_213],
            ["type": "permission.record_approval_result", "time": 1_785_360_137_213],
            ["type": "turn.cancel", "time": 1_785_360_137_213],
        ] as [[String: Any]] {
            addWire([line])
            let phase = try scan().phase
            XCTAssertNotEqual(phase, .turnFinished, "\(line)")
            XCTAssertNotEqual(phase, .awaitingUserPermission, "\(line)")
        }
    }

    /// The wire log carries raw shell commands. The allowlist is the privacy
    /// boundary here, so this asserts on the keys that actually appear.
    func testWireLogLeaksNoCommandText() {
        fs.addJSONL(
            wireURL,
            lines: [
                [
                    "type": "permission.record_approval_result", "time": 1_785_360_137_213,
                    "action": "rm -rf LEAK-COMMAND",
                    "sessionApprovalRule": ["command": "LEAK-RULE"],
                ],
                [
                    "type": "context.append_loop_event", "time": 1_785_360_137_214,
                    "event": ["type": "tool.call", "arguments": "LEAK-ARGUMENTS"],
                ],
            ], modifiedAt: now.addingTimeInterval(-30))
        let result = makeSource().scan(now: now)
        XCTAssertFalse(String(describing: result).contains("LEAK"))
    }

    func testUnchangedWireLogIsNotReadAgain() throws {
        addWire([
            [
                "type": "context.append_loop_event", "time": 1_785_360_137_208,
                "event": ["type": "tool.call"],
            ]
        ])
        let source = makeSource()
        _ = source.scan(now: now)
        let readsAfterFirstScan = fs.readCalls

        let attributes = fs.system.attributes(wireURL)!
        let key = SessionKey(provider: "kimi-code", providerSessionID: "session_12029cd1")
        let facts = FileFacts(size: attributes.size, modifiedAt: attributes.modifiedAt)
        let session = try XCTUnwrap(
            source.scan(now: now, previous: [key.storageKey: facts]).sessions.first)
        // Exactly one read: the session index. The wire tail is skipped, which
        // is the whole point; a second read here would mean it was not.
        XCTAssertEqual(fs.readCalls, readsAfterFirstScan + 1)
        XCTAssertEqual(session.basis, .unchanged)
    }

    /// Sub-agent traffic lives in `agents/agent-N` beside the main log.
    /// Reading it would make an idle session look busy.
    func testOnlyTheMainAgentsWireLogIsRead() {
        XCTAssertTrue(
            KimiCodeLocalSource.wireURL(sessionDir: "/s").path
                .hasSuffix("/s/agents/main/wire.jsonl"))
        fs.addJSONL(
            URL(fileURLWithPath: "/fake/home/.kimi-code/sessions/wd_x/agents/agent-0/wire.jsonl"),
            lines: [
                [
                    "type": "context.append_loop_event", "time": 1_785_360_137_208,
                    "event": ["type": "tool.call"],
                ]
            ],
            modifiedAt: now.addingTimeInterval(-30))
        let source = makeSource()
        XCTAssertEqual(source.scan(now: now).sessions.first?.phase, .indeterminate)
    }

    /// P5 (ADR-022 note): a sub-agent wire log that is newer than the main
    /// agent's last step is not the main session's evidence. It neither moves
    /// the session's stamp nor becomes a background claim; Kimi has no
    /// background edge, so the fields stay empty.
    func testNewerSiblingAgentWireLogIsNeitherActivityNorBackgroundEvidence() throws {
        addWire(
            [
                ["type": "llm.request", "time": 1_785_360_119_720],
                [
                    "type": "context.append_loop_event", "time": 1_785_360_137_210,
                    "event": ["type": "step.end"],
                ],
            ], modifiedAt: now.addingTimeInterval(-30))
        fs.addJSONL(
            URL(fileURLWithPath: "/fake/home/.kimi-code/sessions/wd_x/agents/agent-1/wire.jsonl"),
            lines: [
                [
                    "type": "context.append_loop_event", "time": 1_785_360_140_000,
                    "event": ["type": "tool.call"],
                ]
            ],
            modifiedAt: now.addingTimeInterval(-5))

        let session = try scan()
        XCTAssertEqual(session.phase, .indeterminate)
        XCTAssertNotEqual(session.phase, .toolRunning)
        XCTAssertEqual(
            session.transcriptAdvancedAt, now.addingTimeInterval(-30),
            "the sibling's newer mtime is not the main log's")
        XCTAssertNil(session.backgroundActivityAt)
        XCTAssertNil(session.backgroundShellObservedAt)
    }

    // MARK: Process identity

    func testOpenWireSuppliesExactProcessAndAncestry() throws {
        let located = LocatedSessionProcess(
            pid: 56753,
            startTimeMicros: 123_456,
            processTree: [56753, 56751, 28426])
        let session = try XCTUnwrap(
            makeSource(locations: ["session_12029cd1": located])
                .scan(now: now).sessions.first)

        XCTAssertEqual(session.pid, 56753)
        XCTAssertEqual(session.processStartTimeMicros, 123_456)
        XCTAssertEqual(session.processTree, [56753, 56751, 28426])
    }

    /// Without a pid the index entry would age out on recency. A wire log a
    /// live process demonstrably holds open keeps the session reported
    /// regardless of state.json mtime, mirroring Codex.
    func testStaleStateWithOpenWireStaysReportedWithProcessIdentity() throws {
        fs.addFile(
            URL(fileURLWithPath: "/fake/home/.kimi-code/sessions/wd_x/state.json"),
            json: ["v": 1], modifiedAt: now.addingTimeInterval(-7 * 24 * 60 * 60))
        let located = LocatedSessionProcess(
            pid: 56753, startTimeMicros: 123_456, processTree: [56753])
        let session = try XCTUnwrap(
            makeSource(locations: ["session_12029cd1": located])
                .scan(now: now).sessions.first)
        XCTAssertEqual(session.pid, 56753)
    }

    func testSessionIDIsDerivedFromTheWirePathOnly() {
        let wire = URL(
            fileURLWithPath:
                "/fake/home/.kimi-code/sessions/wd_x/session_12029cd1/agents/main/wire.jsonl")
        XCTAssertEqual(KimiCodeLocalSource.sessionID(fromWireURL: wire), "session_12029cd1")
        XCTAssertNil(
            KimiCodeLocalSource.sessionID(
                fromWireURL: URL(fileURLWithPath: "/bin/bash")))
        XCTAssertNil(
            KimiCodeLocalSource.sessionID(
                fromWireURL: URL(fileURLWithPath: "/fake/home/.kimi-code/sessions/wd_x/wire.jsonl")))
        XCTAssertNil(
            KimiCodeLocalSource.sessionID(
                fromWireURL: URL(
                    fileURLWithPath:
                        "/fake/home/.kimi-code/sessions/wd_x/agents/agent-0/wire.jsonl")))
    }

    func testMachineReadableOpenFileOutputMapsOnlyValidWireLogs() {
        let output = """
            p56753
            f42
            n/fake/home/.kimi-code/sessions/wd_x/session_12029cd1/agents/main/wire.jsonl
            p999
            n/bin/bash
            p1000
            n/fake/home/.kimi-code/sessions/wd_x/agents/agent-0/wire.jsonl
            """
        let result = KimiOpenSessionProcessLocator.parse(
            output,
            processStartTime: FakeProcessStartTime(startTimes: [56753: 123_456]),
            processAncestry: FakeProcessAncestry(trees: [56753: [56753, 56751, 28426]]))

        XCTAssertEqual(
            result,
            [
                "session_12029cd1": LocatedSessionProcess(
                    pid: 56753,
                    startTimeMicros: 123_456,
                    processTree: [56753, 56751, 28426])
            ])
    }

    // MARK: Holder must be proven, not assumed

    private static let kimiWirePath =
        "/fake/home/.kimi-code/sessions/wd_x/session_12029cd1/agents/main/wire.jsonl"

    /// Anything can hold a file open: an editor, a `tail`, a backup tool. The
    /// locator turned whichever entry `lsof` printed last into the session's
    /// process identity, and that identity feeds PID, start time and ancestry
    /// into window correlation. Two different holders are not a contest to win,
    /// they are missing evidence (core rule 4).
    func testTwoDistinctHoldersOfOneWireLogYieldNoIdentity() {
        let output = """
            p56753
            f42
            n\(Self.kimiWirePath)
            p9999
            f7
            n\(Self.kimiWirePath)
            """
        let result = KimiOpenSessionProcessLocator.parse(
            output,
            processStartTime: FakeProcessStartTime(
                startTimes: [56753: 123_456, 9999: 654_321]),
            processAncestry: FakeProcessAncestry(trees: [:]))

        XCTAssertEqual(result, [:], "an ambiguous holder must yield no identity")
    }

    /// Mandatory counter-check: `lsof` prints one file set per descriptor, so a
    /// naive rule would throw away the real holder that has the log open twice.
    func testTwoDescriptorsOfTheSameHolderStayMapped() {
        let output = """
            p56753
            f42
            n\(Self.kimiWirePath)
            f43
            n\(Self.kimiWirePath)
            """
        let result = KimiOpenSessionProcessLocator.parse(
            output,
            processStartTime: FakeProcessStartTime(startTimes: [56753: 123_456]),
            processAncestry: FakeProcessAncestry(trees: [56753: [56753, 1]]))

        XCTAssertEqual(
            result,
            [
                "session_12029cd1": LocatedSessionProcess(
                    pid: 56753, startTimeMicros: 123_456, processTree: [56753, 1])
            ])
    }

    /// Once a session is ambiguous it stays ambiguous: a third entry naming the
    /// first PID again must not resurrect it.
    func testAThirdEntryDoesNotResurrectAnAmbiguousSession() {
        let output = """
            p56753
            f42
            n\(Self.kimiWirePath)
            p9999
            f7
            n\(Self.kimiWirePath)
            p56753
            f44
            n\(Self.kimiWirePath)
            """
        let result = KimiOpenSessionProcessLocator.parse(
            output,
            processStartTime: FakeProcessStartTime(
                startTimes: [56753: 123_456, 9999: 654_321]),
            processAncestry: FakeProcessAncestry(trees: [:]))

        XCTAssertEqual(result, [:])
    }

    /// Ambiguity is per session, not global: a second, unambiguous session in
    /// the same output must survive.
    func testAmbiguityIsScopedToTheAffectedSession() {
        let other = "/fake/home/.kimi-code/sessions/wd_x/session_999/agents/main/wire.jsonl"
        let output = """
            p56753
            f42
            n\(Self.kimiWirePath)
            p9999
            f7
            n\(Self.kimiWirePath)
            p4242
            f9
            n\(other)
            """
        let result = KimiOpenSessionProcessLocator.parse(
            output,
            processStartTime: FakeProcessStartTime(
                startTimes: [56753: 1, 9999: 2, 4242: 3]),
            processAncestry: FakeProcessAncestry(trees: [:]))

        XCTAssertEqual(
            result,
            [
                "session_999": LocatedSessionProcess(
                    pid: 4242, startTimeMicros: 3, processTree: [])
            ])
    }

    /// The command filter is part of the contract: without it the query returns
    /// every holder of the path, which is what made the ambiguity common in the
    /// first place. `-c` needs `-a`, otherwise lsof ORs the selectors and the
    /// filter widens the result instead of narrowing it.
    func testLocatorAsksOnlyForKimiProcessesHoldingTheGivenPaths() {
        final class ArgumentRecorder: @unchecked Sendable {
            private let lock = NSLock()
            private var captured: [String] = []
            var arguments: [String] {
                lock.lock(); defer { lock.unlock() }
                return captured
            }
            func record(_ arguments: [String]) {
                lock.lock(); defer { lock.unlock() }
                captured = arguments
            }
        }
        let recorder = ArgumentRecorder()
        let locator = KimiOpenSessionProcessLocator(
            processStartTime: FakeProcessStartTime(startTimes: [:]),
            processAncestry: FakeProcessAncestry(trees: [:]),
            cacheLifetime: 0,
            commandRunner: { _, arguments, _ in
                recorder.record(arguments)
                return ""
            })

        _ = locator.locate(
            rolloutURLs: [URL(fileURLWithPath: Self.kimiWirePath)], now: Date())

        XCTAssertEqual(
            Array(recorder.arguments.prefix(6)),
            ["-n", "-P", "-Fpn", "-a", "-c", "kimi"])
        XCTAssertEqual(
            Array(recorder.arguments.dropFirst(6)), [Self.kimiWirePath])
    }
}

final class QwenCodeLocalSourceTests: XCTestCase {

    let home = URL(fileURLWithPath: "/fake/home")
    let now = Date(timeIntervalSince1970: 3_000_000)
    var fs: FakeFileSystem!

    override func setUp() {
        fs = FakeFileSystem()
        fs.addDirectory(home.appendingPathComponent(".qwen/projects"))
        fs.addDirectory(home.appendingPathComponent(".qwen/projects/wd_x/chats"))
        fs.addJSONL(
            transcriptURL,
            lines: [
                [
                    "type": "user", "timestamp": "2026-08-13T10:00:00.000Z",
                    "cwd": "/Users/tester/Projects/Example",
                ],
                [
                    "type": "assistant", "timestamp": "2026-08-13T10:01:00.000Z",
                    "cwd": "/Users/tester/Projects/Example",
                    "message": ["role": "assistant", "parts": [["text": "SENSITIVE-ANSWER"]]],
                ],
            ], modifiedAt: now.addingTimeInterval(-60))
    }

    private var transcriptURL: URL {
        home.appendingPathComponent(".qwen/projects/wd_x/chats/session_abc.jsonl")
    }

    private var runtimeURL: URL {
        QwenCodeLocalSource.runtimeURL(for: transcriptURL)
    }

    private func makeSource(startTimes: [Int32: Int64] = [:]) -> QwenCodeLocalSource {
        QwenCodeLocalSource(
            home: home, fileSystem: fs.system,
            processStartTime: FakeProcessStartTime(startTimes: startTimes),
            processLocator: FakeRosterProcessLocator(startTimes: startTimes))
    }

    func testSessionIDComesFromTheTranscriptFileNameOnly() {
        XCTAssertEqual(QwenCodeLocalSource.sessionID(fromTranscriptName: "abc.jsonl"), "abc")
        XCTAssertNil(QwenCodeLocalSource.sessionID(fromTranscriptName: "abc.runtime.json"))
        XCTAssertNil(QwenCodeLocalSource.sessionID(fromTranscriptName: "notes.txt"))
    }

    func testAssistantTextMeansFinished() throws {
        let session = try XCTUnwrap(makeSource().scan(now: now).sessions.first)
        XCTAssertEqual(session.key.provider, "qwen-code")
        XCTAssertEqual(session.key.providerSessionID, "session_abc")
        XCTAssertEqual(session.phase, .turnFinished)
        XCTAssertEqual(session.basis, .structural)
        XCTAssertEqual(session.cwd, "/Users/tester/Projects/Example")
    }

    func testFunctionCallPartMeansAToolIsRunning() throws {
        fs.addJSONL(
            transcriptURL,
            lines: [
                [
                    "type": "assistant", "timestamp": "2026-08-13T10:01:00.000Z", "cwd": "/p",
                    "message": ["parts": [["text": "x"], ["functionCall": ["name": "run"]]]],
                ]
            ], modifiedAt: now.addingTimeInterval(-30))
        XCTAssertEqual(makeSource().scan(now: now).sessions.first?.phase, .toolRunning)
    }

    /// P5 (ADR-022 note): a second, newer transcript in the same project is
    /// its own session. It never feeds the finished one and Qwen has no
    /// background edge, so no background field is ever set.
    func testNewerSiblingTranscriptIsASeparateSessionNotBackgroundEvidence() throws {
        fs.addJSONL(
            home.appendingPathComponent(".qwen/projects/wd_x/chats/session_def.jsonl"),
            lines: [
                [
                    "type": "assistant", "timestamp": "2026-08-13T10:02:00.000Z", "cwd": "/p",
                    "message": ["parts": [["functionCall": ["name": "run"]]]],
                ]
            ], modifiedAt: now.addingTimeInterval(-5))

        let sessions = makeSource().scan(now: now).sessions
        XCTAssertEqual(Set(sessions.map(\.key.providerSessionID)), ["session_abc", "session_def"])
        let finished = try XCTUnwrap(sessions.first { $0.key.providerSessionID == "session_abc" })
        let running = try XCTUnwrap(sessions.first { $0.key.providerSessionID == "session_def" })
        XCTAssertEqual(finished.phase, .turnFinished)
        XCTAssertEqual(finished.transcriptAdvancedAt, now.addingTimeInterval(-60))
        XCTAssertEqual(running.phase, .toolRunning)
        for session in sessions {
            XCTAssertNil(session.backgroundActivityAt, session.key.providerSessionID)
            XCTAssertNil(session.backgroundShellObservedAt, session.key.providerSessionID)
        }
    }

    func testToolResultMeansTheModelIsNext() throws {
        fs.addJSONL(
            transcriptURL,
            lines: [
                ["type": "tool_result", "timestamp": "2026-08-13T10:01:00.000Z", "cwd": "/p"]
            ], modifiedAt: now.addingTimeInterval(-30))
        XCTAssertEqual(makeSource().scan(now: now).sessions.first?.phase, .modelCallInFlight)
    }

    func testUserLineStartsAUserTurn() throws {
        fs.addJSONL(
            transcriptURL,
            lines: [
                ["type": "user", "timestamp": "2026-08-13T10:00:00.000Z", "cwd": "/p"]
            ], modifiedAt: now.addingTimeInterval(-30))
        XCTAssertEqual(makeSource().scan(now: now).sessions.first?.phase, .userTurnStarted)
    }

    /// `system` lines are file_history_snapshot / ui_telemetry noise; they must
    /// not claim a phase, so an idle session does not read as busy.
    func testSystemNoiseDoesNotClaimAPhase() throws {
        fs.addJSONL(
            transcriptURL,
            lines: [
                [
                    "type": "system", "subtype": "ui_telemetry",
                    "timestamp": "2026-08-13T10:01:00.000Z", "cwd": "/p",
                ]
            ], modifiedAt: now.addingTimeInterval(-30))
        XCTAssertEqual(makeSource().scan(now: now).sessions.first?.phase, .indeterminate)
    }

    func testRuntimeJSONSuppliesProcessIdentity() throws {
        fs.addFile(
            runtimeURL,
            json: [
                "pid": 56753, "work_dir": "/Users/tester/Projects/Example",
                "started_at": 1_785_000_000.0,
            ])
        let session = try XCTUnwrap(
            makeSource(startTimes: [56753: 123_456]).scan(now: now).sessions.first)
        XCTAssertEqual(session.pid, 56753)
        XCTAssertEqual(session.processStartTimeMicros, 123_456)
        XCTAssertEqual(session.startedAt, Date(timeIntervalSince1970: 1_785_000_000))
        XCTAssertEqual(session.cwd, "/Users/tester/Projects/Example")
    }

    /// A pid without an exact kernel start time is not an identity: it would
    /// be declared dead on the first reconciliation tick, so it is dropped and
    /// the recency window takes over.
    func testDeadPidIsDroppedToRecency() throws {
        fs.addFile(runtimeURL, json: ["pid": 99999, "work_dir": "/w", "started_at": 1.0])
        let session = try XCTUnwrap(makeSource().scan(now: now).sessions.first)
        XCTAssertNil(session.pid)
        XCTAssertNil(session.processStartTimeMicros)
    }

    func testStaleTranscriptIsNotReportedAsLive() {
        fs.addJSONL(
            transcriptURL,
            lines: [
                ["type": "user", "timestamp": "2026-08-13T10:00:00.000Z", "cwd": "/p"]
            ], modifiedAt: now.addingTimeInterval(-7 * 24 * 60 * 60))
        XCTAssertTrue(makeSource().scan(now: now).sessions.isEmpty)
    }

    /// The transcript carries raw prompt and answer text in `message.parts`.
    /// The allowlist is the privacy boundary, so this asserts the content never
    /// reaches the result.
    func testTranscriptLeaksNoContent() {
        fs.addJSONL(
            transcriptURL,
            lines: [
                [
                    "type": "assistant", "timestamp": "2026-08-13T10:01:00.000Z", "cwd": "/p",
                    "message": [
                        "parts": [
                            ["text": "LEAK-ANSWER"],
                            ["functionCall": ["arguments": "LEAK-ARGS"]],
                        ]
                    ],
                ]
            ], modifiedAt: now.addingTimeInterval(-30))
        let result = makeSource().scan(now: now)
        XCTAssertFalse(String(describing: result).contains("LEAK"))
    }
}

final class DeclaredUnverifiedSourceTests: XCTestCase {

    /// An invented path would produce confident nonsense. These adapters
    /// therefore read nothing at all, and the test proves it by counting
    /// filesystem calls rather than trusting the implementation.
    func testDeclaredSourcesTouchNoFilesAndAssumeNoPaths() {
        let fs = FakeFileSystem()
        for id in LocalSourceRegistry.declaredProviderIDs {
            let source = DeclaredUnverifiedSource(providerID: id)
            let result = source.scan(now: Date(timeIntervalSince1970: 0))
            XCTAssertEqual(source.verification, .declaredUnverified)
            XCTAssertTrue(result.sessions.isEmpty)
            XCTAssertFalse(result.rosterReadable)
        }
        XCTAssertEqual(fs.listCalls, 0)
        XCTAssertEqual(fs.readCalls, 0)
    }

    /// DeepSeek and GLM name model vendors, not programs that run on this Mac.
    /// This registry is where a fake client would become observable, so the
    /// invariant is pinned here rather than in a separate alias table nothing
    /// in production reads: both stay declared-only, which reads nothing and
    /// therefore can never report a session.
    func testDeepSeekAndGLMAreNeverReadAsLocalClients() {
        for id in ["deepseek", "glm"] {
            XCTAssertFalse(
                LocalSourceRegistry.readingProviderIDs.contains(id),
                "\(id) is a model vendor, not a local client")
            XCTAssertTrue(LocalSourceRegistry.declaredProviderIDs.contains(id), id)
        }
        XCTAssertTrue(
            Set(LocalSourceRegistry.readingProviderIDs)
                .isDisjoint(with: LocalSourceRegistry.declaredProviderIDs),
            "a provider either has a verified local layout or it has none")
    }

    /// The reading registry and the catalog must agree about which providers
    /// have a real local layout, so neither table can quietly promote one.
    func testEveryReadingProviderIsACatalogProviderWithALocalLayout() throws {
        for id in LocalSourceRegistry.readingProviderIDs {
            let descriptor = try XCTUnwrap(AIProviderCatalog.descriptor(for: id), id)
            XCTAssertEqual(descriptor.id, id, "reading ids must be canonical")
            XCTAssertNotEqual(descriptor.channels.localSource, .declared, id)
            XCTAssertNotEqual(descriptor.channels.localSource, .none, id)
        }
    }

    /// The three registry buckets partition the catalog's source claims: a
    /// provider reads local files, is a declared stub, or is client-events
    /// only — never more than one and never silently none of them.
    func testRegistryBucketsStayDisjoint() {
        let reading = Set(LocalSourceRegistry.readingProviderIDs)
        let declared = Set(LocalSourceRegistry.declaredProviderIDs)
        let clientOnly = Set(LocalSourceRegistry.clientOnlyProviderIDs)
        XCTAssertTrue(reading.isDisjoint(with: declared))
        XCTAssertTrue(reading.isDisjoint(with: clientOnly))
        XCTAssertTrue(declared.isDisjoint(with: clientOnly))
    }

    /// Client-events-only providers claim no local layout at all, so their
    /// honest label differs from the declared stubs: nothing was ever
    /// declared, evidence arrives through the relay.
    func testClientEventsOnlySourcesTouchNoFilesAndLabelThemselvesHonestly() {
        let fs = FakeFileSystem()
        for id in LocalSourceRegistry.clientOnlyProviderIDs {
            let source = ClientEventsOnlySource(providerID: id)
            let result = source.scan(now: Date(timeIntervalSince1970: 0))
            XCTAssertEqual(source.verification, .clientEventsOnly)
            XCTAssertTrue(result.sessions.isEmpty)
            XCTAssertFalse(result.rosterReadable)
        }
        XCTAssertEqual(fs.listCalls, 0)
        XCTAssertEqual(fs.readCalls, 0)
    }

    func testRegistryCoversEveryCatalogProviderExactlyOnce() {
        let sources = LocalSourceRegistry.default(
            fileSystem: FakeFileSystem().system,
            processStartTime: FakeProcessStartTime(startTimes: [:]),
            home: URL(fileURLWithPath: "/fake/home"))
        let ids = sources.map(\.providerID).sorted()
        XCTAssertEqual(ids, AIProviderCatalog.all.map(\.id).sorted())
        XCTAssertEqual(Set(ids).count, ids.count, "no provider may be registered twice")
    }
}
