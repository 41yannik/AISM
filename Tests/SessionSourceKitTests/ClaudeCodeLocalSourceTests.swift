import XCTest
import DomainCore
@testable import SessionSourceKit

final class ClaudeCodeLocalSourceTests: XCTestCase {

    let home = URL(fileURLWithPath: "/fake/home")
    let now = Date(timeIntervalSince1970: 3_000_100)
    let sessionID = "6a6b50ea-24fa-400f-af89-499dc7bbf3ec"
    let cwd = "/Users/tester/Projects/Example"
    var startedAtMillis: Double { 3_000_000_000 }
    var startTimeMicros: Int64 { 3_000_000_000_000 }

    var fs: FakeFileSystem!

    override func setUp() {
        fs = FakeFileSystem()
        fs.addDirectory(home.appendingPathComponent(".claude/sessions"))
        fs.addDirectory(home.appendingPathComponent(".claude/projects"))
    }

    private var rosterURL: URL {
        home.appendingPathComponent(".claude/sessions/7043.json")
    }

    private var transcriptURL: URL {
        home.appendingPathComponent(".claude/projects")
            .appendingPathComponent(ClaudeCodeLocalSource.slug(for: cwd))
            .appendingPathComponent("\(sessionID).jsonl")
    }

    /// Shaped exactly like a measured roster entry, including the fields the
    /// adapter must NOT read.
    private func addRoster(pid: Int32 = 7043, sessionID: String? = nil, cwd: String? = nil) {
        fs.addFile(
            rosterURL,
            json: [
                "pid": pid,
                "sessionId": sessionID ?? self.sessionID,
                "cwd": cwd ?? self.cwd,
                "startedAt": startedAtMillis,
                "procStart": "Sun Jul 26 13:49:16 2026",
                "version": "2.1.220",
                "peerProtocol": 1,
                "kind": "interactive",
                "entrypoint": "claude-vscode",
                "name": "SENSITIVE-DERIVED-NAME",
                "nameSource": "derived",
            ])
    }

    private func addTranscript(
        stopReason: String, at url: URL? = nil,
        modifiedAt: Date? = nil
    ) {
        fs.addJSONL(
            url ?? transcriptURL,
            lines: [
                [
                    "type": "assistant", "timestamp": "2026-07-26T13:52:34.661Z",
                    "isSidechain": false,
                    "message": [
                        "role": "assistant", "stop_reason": stopReason,
                        "content": [["type": "text", "text": "SENSITIVE-ANSWER"]],
                    ],
                ]
            ], modifiedAt: modifiedAt)
    }

    private func source(
        startTimes: [Int32: Int64]? = nil,
        ancestryTrees: [Int32: [Int32]]? = nil,
        taskHolderProbe: (any BackgroundTaskHolderProbing)? = nil,
        taskTempRoot: URL? = nil,
        taskRootIsPrivate: (@Sendable (URL) -> Bool)? = nil
    ) -> ClaudeCodeLocalSource {
        ClaudeCodeLocalSource(
            home: home, fileSystem: fs.system,
            processStartTime: FakeProcessStartTime(
                startTimes: startTimes ?? [7043: startTimeMicros]),
            processAncestry: FakeProcessAncestry(
                trees: ancestryTrees ?? [7043: [7043, 7000, 6000]]),
            taskHolderProbe: taskHolderProbe,
            taskTempRoot: taskTempRoot,
            taskRootIsPrivate: taskRootIsPrivate)
    }

    // MARK: Roster

    /// The core claim: a running session is visible from files alone, with no
    /// hook involved at all.
    func testRosterEntryWithLiveProcessBecomesAnObservedSession() throws {
        addRoster()
        addTranscript(stopReason: "tool_use")

        let result = source().scan(now: now)

        XCTAssertTrue(result.rosterReadable)
        let session = try XCTUnwrap(result.sessions.first)
        XCTAssertEqual(
            session.key,
            SessionKey(provider: "claude-code", providerSessionID: sessionID))
        XCTAssertEqual(session.pid, 7043)
        XCTAssertEqual(session.processStartTimeMicros, startTimeMicros)
        XCTAssertEqual(session.processTree, [7043, 7000, 6000])
        XCTAssertEqual(session.cwd, cwd)
        XCTAssertEqual(session.phase, .toolRunning)
        XCTAssertEqual(session.basis, .structural)
    }

    /// An unreadable roster must never read as "nothing is running".
    func testUnreadableRosterReportsNotReadableWithNoSessions() {
        let empty = FakeFileSystem()
        let source = ClaudeCodeLocalSource(
            home: home, fileSystem: empty.system,
            processStartTime: FakeProcessStartTime(startTimes: [:]))
        let result = source.scan(now: now)
        XCTAssertFalse(result.rosterReadable)
        XCTAssertTrue(result.sessions.isEmpty)
    }

    func testReadableButEmptyRosterReportsReadable() {
        let result = source().scan(now: now)
        XCTAssertTrue(result.rosterReadable)
        XCTAssertTrue(result.sessions.isEmpty)
    }

    /// The roster is cleaned up on exit, but a crashed session can linger.
    func testRosterEntryWithoutARunningProcessIsSkipped() {
        addRoster()
        let result = source(startTimes: [:]).scan(now: now)
        XCTAssertTrue(result.sessions.isEmpty)
        XCTAssertEqual(result.diagnostics.skippedNotRunning, 1)
    }

    /// PID reuse: same pid, unrelated process. Without this guard a foreign
    /// process would keep a dead session alive forever.
    func testPidReuseIsRejectedByComparingStartTimes() {
        addRoster()
        let twoHoursLater = startTimeMicros + Int64(2 * 60 * 60 * 1_000_000)
        let result = source(startTimes: [7043: twoHoursLater]).scan(now: now)
        XCTAssertTrue(result.sessions.isEmpty)
        XCTAssertEqual(result.diagnostics.skippedPidReuse, 1)
    }

    /// AISM's own `get_usage` probe is a live Claude Code process with a
    /// roster entry, but no session: it must never show as one, also when
    /// the roster records the directory with a trailing slash.
    func testUsageProbeRosterEntryIsNeverASession() {
        let probe = ClaudeUsageQuota.probeDirectory(home: home).path
        for recorded in [probe, probe + "/"] {
            addRoster(cwd: recorded)
            let result = source().scan(now: now)
            XCTAssertTrue(result.sessions.isEmpty, recorded)
            XCTAssertEqual(result.diagnostics.skippedUsageProbe, 1, recorded)
        }
        // A real session in a directory next to it stays visible.
        addRoster(cwd: probe + "-other")
        XCTAssertEqual(source().scan(now: now).sessions.count, 1)
    }

    func testSmallStartTimeDriftIsTolerated() {
        addRoster()
        let driftedBy30s = startTimeMicros + 30_000_000
        XCTAssertEqual(source(startTimes: [7043: driftedBy30s]).scan(now: now).sessions.count, 1)
    }

    // MARK: Transcript

    func testMissingTranscriptStillYieldsARosterOnlySession() throws {
        addRoster()
        let session = try XCTUnwrap(source().scan(now: now).sessions.first)
        XCTAssertEqual(session.basis, .rosterOnly)
        XCTAssertEqual(session.phase, .indeterminate)
        XCTAssertNil(session.transcriptAdvancedAt)
    }

    func testUnclassifiableTranscriptYieldsGrowthOnly() throws {
        addRoster()
        fs.addJSONL(transcriptURL, lines: [["type": "attachment", "timestamp": "2026-07-26T13:00:00Z"]])
        let session = try XCTUnwrap(source().scan(now: now).sessions.first)
        XCTAssertEqual(session.basis, .growthOnly)
        XCTAssertNotNil(session.transcriptAdvancedAt)
    }

    func testTranscriptIsFoundByFallbackWhenTheCwdMoved() throws {
        addRoster()
        let elsewhere = home.appendingPathComponent(".claude/projects/-old-path")
            .appendingPathComponent("\(sessionID).jsonl")
        addTranscript(stopReason: "end_turn", at: elsewhere)
        let session = try XCTUnwrap(source().scan(now: now).sessions.first)
        XCTAssertEqual(session.phase, .turnFinished)
    }

    /// Sub-agent transcripts live one level deeper. Attributing them to the
    /// parent would triple the event rate and make an idle parent look busy.
    func testSubagentTranscriptsAreNeverPickedUp() throws {
        addRoster()
        let subagent = home.appendingPathComponent(".claude/projects")
            .appendingPathComponent(ClaudeCodeLocalSource.slug(for: cwd))
            .appendingPathComponent(sessionID)
            .appendingPathComponent("subagents/agent-1.jsonl")
        addTranscript(stopReason: "tool_use", at: subagent)

        let session = try XCTUnwrap(source().scan(now: now).sessions.first)
        XCTAssertEqual(session.basis, .rosterOnly, "only the parent transcript may be read")
        XCTAssertEqual(session.phase, .indeterminate)
    }

    // MARK: Background agent activity

    private func subagentURL(_ name: String) -> URL {
        home.appendingPathComponent(".claude/projects")
            .appendingPathComponent(ClaudeCodeLocalSource.slug(for: cwd))
            .appendingPathComponent(sessionID)
            .appendingPathComponent("subagents/\(name)")
    }

    /// The measured layout: running background agents append to
    /// `<sessionId>/subagents/agent-<id>.jsonl` while the main transcript
    /// already says end_turn. Only the mtime is surfaced, never the content.
    func testFreshSubagentAppendSurfacesAsBackgroundActivity() throws {
        addRoster()
        addTranscript(stopReason: "end_turn")
        let appendAt = now.addingTimeInterval(-5)
        fs.addJSONL(
            subagentURL("agent-af7dfe81.jsonl"),
            lines: [["type": "assistant", "content": "SENSITIVE-SUBAGENT"]],
            modifiedAt: appendAt)

        let session = try XCTUnwrap(source().scan(now: now).sessions.first)
        XCTAssertEqual(session.phase, .turnFinished)
        XCTAssertEqual(session.backgroundActivityAt, appendAt)
    }

    func testNewestSubagentStampWinsAndMetaFilesAreIgnored() throws {
        addRoster()
        addTranscript(stopReason: "end_turn")
        fs.addJSONL(
            subagentURL("agent-aaaa.jsonl"), lines: [["type": "user"]],
            modifiedAt: now.addingTimeInterval(-300))
        fs.addJSONL(
            subagentURL("agent-bbbb.jsonl"), lines: [["type": "user"]],
            modifiedAt: now.addingTimeInterval(-7))
        fs.addFile(
            subagentURL("agent-cccc.meta.json"), json: ["agentType": "Explore"],
            modifiedAt: now.addingTimeInterval(-1))

        let session = try XCTUnwrap(source().scan(now: now).sessions.first)
        XCTAssertEqual(
            session.backgroundActivityAt, now.addingTimeInterval(-7),
            "meta.json is written at spawn and must not count as activity")
    }

    func testNoSubagentDirectoryMeansNoBackgroundActivity() throws {
        addRoster()
        addTranscript(stopReason: "end_turn")
        let session = try XCTUnwrap(source().scan(now: now).sessions.first)
        XCTAssertNil(session.backgroundActivityAt)
    }

    /// The unchanged-transcript fast path must still see background appends:
    /// they happen exactly while the main transcript sits still.
    func testBackgroundActivityIsCheckedOnTheUnchangedFastPath() throws {
        addRoster()
        addTranscript(stopReason: "end_turn")
        fs.addJSONL(
            subagentURL("agent-af7dfe81.jsonl"), lines: [["type": "user"]],
            modifiedAt: now.addingTimeInterval(-5))

        let first = try XCTUnwrap(source().scan(now: now).sessions.first)
        let facts = FileFacts(
            size: try XCTUnwrap(first.transcriptSize),
            modifiedAt: try XCTUnwrap(first.transcriptAdvancedAt))
        let second = try XCTUnwrap(
            source()
                .scan(now: now, previous: [first.key.storageKey: facts]).sessions.first)
        XCTAssertEqual(second.basis, .unchanged)
        XCTAssertEqual(second.backgroundActivityAt, now.addingTimeInterval(-5))
    }

    /// Review finding 2026-08-15: a truncated sample could permanently miss
    /// the one file an active agent is appending to. The scan is unbounded;
    /// the freshest file must win even when it sorts last among many.
    func testEverySubagentFileIsScannedEvenBeyondTheFormerBound() throws {
        addRoster()
        addTranscript(stopReason: "end_turn")
        for index in 0..<70 {
            fs.addJSONL(
                subagentURL(String(format: "agent-%03d.jsonl", index)),
                lines: [["type": "user"]],
                modifiedAt: now.addingTimeInterval(-600))
        }
        // Name-sorted last, mtime freshest: exactly the file a prefix cut off.
        fs.addJSONL(
            subagentURL("agent-zzz.jsonl"), lines: [["type": "user"]],
            modifiedAt: now.addingTimeInterval(-3))

        let session = try XCTUnwrap(source().scan(now: now).sessions.first)
        XCTAssertEqual(session.backgroundActivityAt, now.addingTimeInterval(-3))
    }

    /// A future mtime is a clock correction or a restored file, not evidence.
    func testFutureDatedSubagentFileIsIgnored() throws {
        addRoster()
        addTranscript(stopReason: "end_turn")
        fs.addJSONL(
            subagentURL("agent-real.jsonl"), lines: [["type": "user"]],
            modifiedAt: now.addingTimeInterval(-5))
        fs.addJSONL(
            subagentURL("agent-fromthefuture.jsonl"), lines: [["type": "user"]],
            modifiedAt: now.addingTimeInterval(3_600))

        let session = try XCTUnwrap(source().scan(now: now).sessions.first)
        XCTAssertEqual(session.backgroundActivityAt, now.addingTimeInterval(-5))

        fs.removeFile(subagentURL("agent-real.jsonl"))
        let onlyFuture = try XCTUnwrap(source().scan(now: now).sessions.first)
        XCTAssertNil(onlyFuture.backgroundActivityAt)
    }

    /// Privacy: the sub-agent check may stat files, never read them.
    func testSubagentDetectionNeverReadsFileContent() throws {
        addRoster()
        addTranscript(stopReason: "end_turn")
        fs.addJSONL(
            subagentURL("agent-af7dfe81.jsonl"),
            lines: [["type": "assistant", "content": "SENSITIVE-SUBAGENT"]],
            modifiedAt: now.addingTimeInterval(-5))

        let readsBefore = fs.readCalls
        let rendered = String(describing: source().scan(now: now))
        // Exactly one tail read is expected: the MAIN transcript.
        XCTAssertEqual(
            fs.readCalls - readsBefore, 2,
            "roster + main transcript tail, nothing else")
        XCTAssertFalse(rendered.contains("SENSITIVE-SUBAGENT"))
    }

    func testSlugMatchesTheMeasuredLayout() {
        XCTAssertEqual(
            ClaudeCodeLocalSource.slug(for: "/Users/tester/Projects/Example"),
            "-Users-tester-Projects-Example")
    }

    // MARK: Privacy

    /// The roster's `name` is not a contractual field and the same install
    /// writes model-generated ai-title lines, so it is never decoded.
    func testNeitherRosterNameNorAnswerTextEverAppearsInTheResult() {
        addRoster()
        addTranscript(stopReason: "tool_use")
        let rendered = String(describing: source().scan(now: now))
        XCTAssertFalse(rendered.contains("SENSITIVE-DERIVED-NAME"))
        XCTAssertFalse(rendered.contains("SENSITIVE-ANSWER"))
    }

    // MARK: Background shell task holders (ADR-022)

    private var taskRoot: URL { URL(fileURLWithPath: "/fake/tmp/claude-501") }

    private func tasksURL(sessionID: String, cwd: String, root: URL? = nil) -> URL {
        (root ?? taskRoot)
            .appendingPathComponent(ClaudeCodeLocalSource.slug(for: cwd))
            .appendingPathComponent(sessionID)
            .appendingPathComponent("tasks")
    }

    /// Creates a readable `tasks` directory containing one `*.output` file,
    /// which is what makes the directory worth probing at all.
    @discardableResult
    private func addTasksDirectory(
        sessionID: String? = nil, cwd: String? = nil, root: URL? = nil, outputFile: String = "task-a.output"
    ) -> URL {
        let directory = tasksURL(
            sessionID: sessionID ?? self.sessionID, cwd: cwd ?? self.cwd, root: root)
        fs.addFile(directory.appendingPathComponent(outputFile), Data())
        return directory
    }

    func testOwnedHolderSurfacesAsBackgroundShellObservedAt() throws {
        addRoster()
        let directory = addTasksDirectory()
        let probe = FakeTaskHolderProbe(
            result: [directory.appendingPathComponent("task-a.output").path: [7043]])

        let result = source(
            taskHolderProbe: probe, taskTempRoot: taskRoot, taskRootIsPrivate: { _ in true }
        )
        .scan(now: now)

        let session = try XCTUnwrap(result.sessions.first)
        XCTAssertEqual(session.backgroundShellObservedAt, now)
        XCTAssertEqual(result.diagnostics.backgroundShellHolders, 1)
    }

    func testHolderNotDescendingFromTheSessionYieldsNoEvidence() throws {
        addRoster()
        let directory = addTasksDirectory()
        let probe = FakeTaskHolderProbe(
            result: [directory.appendingPathComponent("task-a.output").path: [9999]])

        let session = try XCTUnwrap(
            source(
                taskHolderProbe: probe, taskTempRoot: taskRoot, taskRootIsPrivate: { _ in true }
            )
            .scan(now: now).sessions.first)

        XCTAssertNil(session.backgroundShellObservedAt)
    }

    /// A holder whose ancestry reaches into two different live sessions is
    /// ambiguous and counts for neither (mirrors `BackgroundTaskOwnership`).
    func testHolderDescendingFromTwoLiveSessionsYieldsNoEvidenceForEither() throws {
        let otherSessionID = "11111111-2222-3333-4444-555555555555"
        addRoster(pid: 7043, sessionID: sessionID, cwd: cwd)
        fs.addFile(
            home.appendingPathComponent(".claude/sessions/8000.json"),
            json: [
                "pid": 8000, "sessionId": otherSessionID, "cwd": cwd,
                "startedAt": startedAtMillis,
            ])
        let directoryA = addTasksDirectory(sessionID: sessionID)
        let directoryB = addTasksDirectory(sessionID: otherSessionID)
        let sharedHolderPID: Int32 = 5000
        let probe = FakeTaskHolderProbe(result: [
            directoryA.appendingPathComponent("task-a.output").path: [sharedHolderPID],
            directoryB.appendingPathComponent("task-a.output").path: [sharedHolderPID],
        ])

        let result = source(
            startTimes: [7043: startTimeMicros, 8000: startTimeMicros],
            ancestryTrees: [sharedHolderPID: [sharedHolderPID, 7043, 8000]],
            taskHolderProbe: probe, taskTempRoot: taskRoot, taskRootIsPrivate: { _ in true }
        )
        .scan(now: now)

        XCTAssertEqual(result.sessions.count, 2)
        for session in result.sessions {
            XCTAssertNil(
                session.backgroundShellObservedAt,
                "a holder ambiguous across sessions is no evidence for either")
        }
        XCTAssertEqual(result.diagnostics.backgroundShellHolders, 0)
    }

    /// ADR-022 point 2, PID plus start time: a descendant holder counts,
    /// one that predates the session (a reused PID in the ancestry) does not.
    func testDescendantHolderStartedAfterTheSessionSurfaces() throws {
        addRoster()
        let directory = addTasksDirectory()
        let holder: Int32 = 7100
        let probe = FakeTaskHolderProbe(
            result: [directory.appendingPathComponent("task-a.output").path: [holder]])

        let session = try XCTUnwrap(
            source(
                startTimes: [7043: startTimeMicros, holder: startTimeMicros + 5_000_000],
                ancestryTrees: [7043: [7043, 7000], holder: [holder, 7043, 7000]],
                taskHolderProbe: probe, taskTempRoot: taskRoot, taskRootIsPrivate: { _ in true }
            )
            .scan(now: now).sessions.first)

        XCTAssertEqual(session.backgroundShellObservedAt, now)
    }

    func testHolderOlderThanTheSessionYieldsNoEvidence() throws {
        addRoster()
        let directory = addTasksDirectory()
        let holder: Int32 = 7100
        let probe = FakeTaskHolderProbe(
            result: [directory.appendingPathComponent("task-a.output").path: [holder]])

        let result = source(
            startTimes: [7043: startTimeMicros, holder: startTimeMicros - 5_000_000],
            ancestryTrees: [7043: [7043, 7000], holder: [holder, 7043, 7000]],
            taskHolderProbe: probe, taskTempRoot: taskRoot, taskRootIsPrivate: { _ in true }
        )
        .scan(now: now)

        XCTAssertNil(
            try XCTUnwrap(result.sessions.first).backgroundShellObservedAt,
            "a holder cannot predate the session it descends from")
        XCTAssertEqual(result.diagnostics.backgroundShellHolders, 0)
    }

    func testProbeReturningNilYieldsNoEvidence() throws {
        addRoster()
        addTasksDirectory()
        let probe = FakeTaskHolderProbe(result: nil)

        let session = try XCTUnwrap(
            source(
                taskHolderProbe: probe, taskTempRoot: taskRoot, taskRootIsPrivate: { _ in true }
            )
            .scan(now: now).sessions.first)

        XCTAssertNil(session.backgroundShellObservedAt)
    }

    func testNoTasksDirectoryMeansTheProbeIsNeverCalled() throws {
        addRoster()
        let probe = FakeTaskHolderProbe(result: [:])

        let session = try XCTUnwrap(
            source(
                taskHolderProbe: probe, taskTempRoot: taskRoot, taskRootIsPrivate: { _ in true }
            )
            .scan(now: now).sessions.first)

        XCTAssertEqual(probe.callCount, 0)
        XCTAssertNil(session.backgroundShellObservedAt)
    }

    func testTasksDirectoryWithNoOutputEntriesIsNeverProbed() throws {
        addRoster()
        fs.addDirectory(tasksURL(sessionID: sessionID, cwd: cwd))
        let probe = FakeTaskHolderProbe(result: [:])

        _ = try XCTUnwrap(
            source(
                taskHolderProbe: probe, taskTempRoot: taskRoot, taskRootIsPrivate: { _ in true }
            )
            .scan(now: now).sessions.first)

        XCTAssertEqual(probe.callCount, 0)
    }

    func testRootNotPrivateIsNeverProbed() throws {
        addRoster()
        let directory = addTasksDirectory()
        let probe = FakeTaskHolderProbe(
            result: [directory.appendingPathComponent("task-a.output").path: [7043]])

        let session = try XCTUnwrap(
            source(
                taskHolderProbe: probe, taskTempRoot: taskRoot, taskRootIsPrivate: { _ in false }
            )
            .scan(now: now).sessions.first)

        XCTAssertEqual(probe.callCount, 0)
        XCTAssertNil(session.backgroundShellObservedAt)
    }

    func testUnchangedFastPathStillCarriesTheShellStamp() throws {
        addRoster()
        addTranscript(stopReason: "end_turn")
        let directory = addTasksDirectory()
        let probe = FakeTaskHolderProbe(
            result: [directory.appendingPathComponent("task-a.output").path: [7043]])
        let liveSource = source(
            taskHolderProbe: probe, taskTempRoot: taskRoot, taskRootIsPrivate: { _ in true })

        let first = try XCTUnwrap(liveSource.scan(now: now).sessions.first)
        let facts = FileFacts(
            size: try XCTUnwrap(first.transcriptSize),
            modifiedAt: try XCTUnwrap(first.transcriptAdvancedAt))
        let second = try XCTUnwrap(
            liveSource
                .scan(now: now, previous: [first.key.storageKey: facts]).sessions.first)

        XCTAssertEqual(second.basis, .unchanged)
        XCTAssertEqual(second.backgroundShellObservedAt, now)
    }

    /// The cwd may have moved since the temp layout was created: the same
    /// bounded fallback used for the transcript applies to the tasks
    /// directory too.
    func testSlugMissFallbackFindsTheTasksDirectoryUnderAnotherProjectFolder() throws {
        addRoster()
        let movedRoot = taskRoot.appendingPathComponent("-old-path")
        let directory = movedRoot.appendingPathComponent(sessionID).appendingPathComponent("tasks")
        fs.addFile(directory.appendingPathComponent("task-a.output"), Data())
        let probe = FakeTaskHolderProbe(
            result: [directory.appendingPathComponent("task-a.output").path: [7043]])

        let session = try XCTUnwrap(
            source(
                taskHolderProbe: probe, taskTempRoot: taskRoot, taskRootIsPrivate: { _ in true }
            )
            .scan(now: now).sessions.first)

        XCTAssertEqual(session.backgroundShellObservedAt, now)
    }

    /// The bug this guards against: a cached `lsof` result must be stamped
    /// with WHEN it was actually observed, not the later scan that happened
    /// to hit the cache — otherwise a holder seen during a still-running
    /// foreground command could be credited to a scan taken after the turn
    /// already finished.
    func testCacheHitSnapshotKeepsItsOldObservedAtAsTheStamp() throws {
        addRoster()
        let directory = addTasksDirectory()
        let observedAt = now.addingTimeInterval(-4)
        let probe = FakeTaskHolderProbe(
            result: [directory.appendingPathComponent("task-a.output").path: [7043]],
            observedAt: observedAt)

        let session = try XCTUnwrap(
            source(
                taskHolderProbe: probe, taskTempRoot: taskRoot, taskRootIsPrivate: { _ in true }
            )
            .scan(now: now).sessions.first)

        XCTAssertEqual(
            session.backgroundShellObservedAt, observedAt,
            "the stamp must be the probe's own observation time, not the scan's now")
    }

    /// One `lsof` call must cover every live session's directory, never one
    /// call per session.
    func testProbeReceivesAllDirectoriesInOneCallForTwoSessions() throws {
        let otherSessionID = "11111111-2222-3333-4444-555555555555"
        addRoster(pid: 7043, sessionID: sessionID, cwd: cwd)
        fs.addFile(
            home.appendingPathComponent(".claude/sessions/8000.json"),
            json: [
                "pid": 8000, "sessionId": otherSessionID, "cwd": cwd,
                "startedAt": startedAtMillis,
            ])
        let directoryA = addTasksDirectory(sessionID: sessionID)
        let directoryB = addTasksDirectory(sessionID: otherSessionID)
        let probe = FakeTaskHolderProbe(result: [
            directoryA.appendingPathComponent("task-a.output").path: [7043],
            directoryB.appendingPathComponent("task-a.output").path: [8000],
        ])

        let result = source(
            startTimes: [7043: startTimeMicros, 8000: startTimeMicros],
            taskHolderProbe: probe, taskTempRoot: taskRoot, taskRootIsPrivate: { _ in true }
        )
        .scan(now: now)

        XCTAssertEqual(probe.callCount, 1)
        XCTAssertEqual(Set(probe.receivedDirectories), Set([directoryA, directoryB]))
        XCTAssertEqual(result.diagnostics.backgroundShellHolders, 2)
        for session in result.sessions {
            XCTAssertEqual(session.backgroundShellObservedAt, now)
        }
    }

    /// P2.2: without `startedAt`, a roster PID cannot be verified against PID
    /// reuse, so the session stays observed but unbound (`pid == nil`).
    func testRosterEntryWithoutStartedAtRemainsUnbound() throws {
        fs.addFile(
            rosterURL,
            json: [
                "pid": 7043,
                "sessionId": sessionID,
                "cwd": cwd,
            ])
        addTranscript(stopReason: "tool_use")

        let result = source().scan(now: now)
        XCTAssertTrue(result.rosterReadable)
        let session = try XCTUnwrap(result.sessions.first)
        XCTAssertNil(session.pid)
        XCTAssertNil(session.processStartTimeMicros)
        XCTAssertTrue(session.processTree.isEmpty)
        XCTAssertEqual(session.phase, .toolRunning)
    }

    /// P2.8: traversal tokens in a session ID are rejected before path construction.
    func testTranscriptURLRejectsTraversalSessionIDs() {
        for bad in [".", "..", "../etc", "a/b", "a\\b"] {
            XCTAssertNil(
                ClaudeCodeLocalSource.transcriptURL(
                    home: home, sessionID: bad, cwd: cwd, fileSystem: fs.system),
                bad)
        }
    }
}
