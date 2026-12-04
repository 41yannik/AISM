import XCTest
import Darwin
import DomainCore
@testable import SessionSourceKit

private struct FakeChildTable: ProcessChildTableProviding {
    var children: [Int32: [Int32]]
    func childTable() -> [Int32: [Int32]] { children }
}

/// Counts how often the table is built, to pin one build per scan.
private final class CountingChildTable: ProcessChildTableProviding, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var builds = 0
    let children: [Int32: [Int32]]
    init(children: [Int32: [Int32]]) { self.children = children }
    func childTable() -> [Int32: [Int32]] {
        lock.lock(); defer { lock.unlock() }
        builds += 1
        return children
    }
}

/// ADR-022 / plan G1: a Grok background task that outlives the turn feeds the
/// background shell stamp. Fixtures are redacted shapes of the measured
/// envelope `{method, params: {update: {sessionUpdate, tasks: [...]}}}`.
final class GrokBackgroundTasksTests: XCTestCase {

    let home = URL(fileURLWithPath: "/fake/home")
    let now = Date(timeIntervalSince1970: 1_785_500_000)
    let sessionID = "019fc87b-c11c-71a0-83ef-b235aa587894"
    let pid: Int32 = 26166
    let taskPID: Int32 = 26200
    let cwd = "/Users/redacted/project"
    let parentStartMicros: Int64 = 1_785_499_000_000_000
    /// Task reported as started 120 s before `now`.
    var taskStartedAt: Date { now.addingTimeInterval(-120) }
    var taskProcessStartMicros: Int64 {
        Int64(taskStartedAt.timeIntervalSince1970 * 1_000_000) + 500_000
    }

    let secrets = ["SECRET-COMMAND", "SECRET-DESCRIPTION", "/secret/cwd", "/secret/output.log"]

    var fs: FakeFileSystem!

    override func setUp() {
        fs = FakeFileSystem()
        fs.addDirectory(home.appendingPathComponent(".grok"))
        fs.addDirectory(home.appendingPathComponent(".grok/sessions"))
        fs.addFile(
            home.appendingPathComponent(".grok/active_sessions.json"),
            json: [
                [
                    "session_id": sessionID, "pid": pid, "cwd": cwd,
                    "opened_at": "2026-08-03T10:00:00.000Z",
                ]
            ])
        fs.addJSONL(eventsURL, lines: [["type": "turn_ended", "ts": "2026-08-03T10:01:00.000Z"]])
    }

    private var eventsURL: URL {
        GrokLocalSource.eventsURL(home: home, cwd: cwd, sessionID: sessionID)
    }

    private var updatesURL: URL {
        eventsURL.deletingLastPathComponent().appendingPathComponent("updates.jsonl")
    }

    private func iso(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }

    private func task(_ status: String, startedAt: Date? = nil) -> [String: Any] {
        [
            "task_id": "task-1", "kind": "shell", "status": status,
            "started_at": iso(startedAt ?? taskStartedAt),
            "command": secrets[0], "description": secrets[1], "cwd": secrets[2],
            "output_file": secrets[3],
        ]
    }

    private func snapshot(_ tasks: [[String: Any]], method: String = "_x.ai/session/update") -> [String: Any] {
        [
            "timestamp": "2026-08-03T10:00:05Z", "method": method,
            "params": [
                "sessionId": sessionID,
                "update": ["sessionUpdate": "background_tasks", "tasks": tasks],
            ],
        ]
    }

    private func other(_ kind: String) -> [String: Any] {
        [
            "method": "_x.ai/session/update",
            "params": ["update": ["sessionUpdate": kind, "text": String(repeating: "x", count: 900)]],
        ]
    }

    private func writeUpdates(_ lines: [[String: Any]]) {
        fs.addJSONL(updatesURL, lines: lines)
    }

    private func appendUpdates(_ lines: [[String: Any]], modifiedAt: Date) {
        var data = fs.contents(of: updatesURL) ?? Data()
        for line in lines {
            data.append(try! JSONSerialization.data(withJSONObject: line))
            data.append(0x0A)
        }
        fs.addFile(updatesURL, data, modifiedAt: modifiedAt)
    }

    /// Every construction binds the roster pid to its events file through a
    /// fake locator (G2): the stamp is reported only for a bound session, and
    /// no test may spawn a real `lsof` against the fake paths.
    private func source(
        live: Bool = true, readCap: Int? = nil,
        locator: (any RosterSessionProcessLocating)? = nil
    ) -> GrokLocalSource {
        var starts: [Int32: Int64] = [pid: parentStartMicros]
        var children: [Int32: [Int32]] = [:]
        if live {
            starts[taskPID] = taskProcessStartMicros
            children[pid] = [taskPID]
        }
        return GrokLocalSource(
            home: home, fileSystem: fs.system,
            processStartTime: FakeProcessStartTime(startTimes: starts),
            processLocator: locator ?? FakeRosterProcessLocator(startTimes: starts),
            processChildTable: FakeChildTable(children: children),
            backgroundReadBytesPerScan: readCap)
    }

    private func source(
        startTimes: [Int32: Int64], childTable: any ProcessChildTableProviding
    ) -> GrokLocalSource {
        GrokLocalSource(
            home: home, fileSystem: fs.system,
            processStartTime: FakeProcessStartTime(startTimes: startTimes),
            processLocator: FakeRosterProcessLocator(startTimes: startTimes),
            processChildTable: childTable)
    }

    private func scan(
        _ source: GrokLocalSource, at date: Date? = nil,
        previous: KnownFileFacts = [:]
    ) throws -> ObservedSession {
        try XCTUnwrap(source.scan(now: date ?? now, previous: previous).sessions.first)
    }

    // MARK: Snapshot meaning

    func testRunningSnapshotWithLiveTaskProcessStampsScanTime() throws {
        writeUpdates([other("task_backgrounded"), snapshot([task("running")])])
        let s = try scan(source())
        XCTAssertEqual(s.backgroundShellObservedAt, now)
        XCTAssertEqual(s.phase, .turnFinished)
    }

    func testRunningSnapshotWithoutLiveProcessIsNoEvidence() throws {
        writeUpdates([snapshot([task("running")])])
        XCTAssertNil(try scan(source(live: false)).backgroundShellObservedAt)
    }

    /// An MCP server child that predates the task must not corroborate it.
    func testDescendantOlderThanTheTaskDoesNotCorroborate() throws {
        writeUpdates([snapshot([task("running")])])
        let src = source(
            startTimes: [pid: parentStartMicros, taskPID: parentStartMicros + 1_000_000],
            childTable: FakeChildTable(children: [pid: [taskPID]]))
        XCTAssertNil(try scan(src).backgroundShellObservedAt)
    }

    func testRunningTaskWithoutReadableStartTimeCannotBeCorroborated() throws {
        var t = task("running"); t["started_at"] = "not a date"
        writeUpdates([snapshot([t])])
        XCTAssertNil(try scan(source()).backgroundShellObservedAt)
    }

    func testCompletedAndEmptySnapshotsEndIt() throws {
        writeUpdates([
            snapshot([task("running")]), other("task_completed"),
            snapshot([task("completed")]),
        ])
        XCTAssertNil(try scan(source()).backgroundShellObservedAt)
        writeUpdates([snapshot([task("running")]), snapshot([])])
        XCTAssertNil(try scan(source()).backgroundShellObservedAt)
    }

    func testGarbledNewestSnapshotIsNoEvidenceNotOlderRunning() throws {
        let broken: [String: Any] = [
            "method": "_x.ai/session/update",
            "params": ["update": ["sessionUpdate": "background_tasks", "tasks": "oops"]],
        ]
        writeUpdates([snapshot([task("running")]), broken])
        XCTAssertNil(try scan(source()).backgroundShellObservedAt)
    }

    func testMissingFileNoSnapshotAndUnknownStatusAreNoEvidence() throws {
        XCTAssertNil(try scan(source()).backgroundShellObservedAt)
        writeUpdates([other("task_backgrounded")])
        XCTAssertNil(try scan(source()).backgroundShellObservedAt)
        writeUpdates([snapshot([task("mystery")])])
        XCTAssertNil(try scan(source()).backgroundShellObservedAt)
    }

    // MARK: Strict envelope

    func testOtherMethodsAndBareShapesAreIgnored() throws {
        let wrongMethod = snapshot([task("completed")], method: "something/else")
        let bare: [String: Any] = ["sessionUpdate": "background_tasks", "tasks": []]
        let otherUpdate = other("agent_message_chunk")
        var mentions = otherUpdate
        mentions["note"] = "background_tasks"
        writeUpdates([snapshot([task("running")]), wrongMethod, bare, mentions])
        XCTAssertEqual(
            try scan(source()).backgroundShellObservedAt, now,
            "none of these shapes may end the running snapshot")
    }

    /// A line that claims the method but not the shape is the newest word of
    /// unknown meaning: no evidence, never an older snapshot standing in.
    func testMethodMatchWithBrokenShapeIsGarbledNotSkipped() throws {
        let topUpdate: [String: Any] = [
            "method": "_x.ai/session/update",
            "update": ["sessionUpdate": "background_tasks", "tasks": []],
        ]
        let noKind: [String: Any] = [
            "method": "_x.ai/session/update",
            "params": ["update": ["tasks": [], "note": "background_tasks"]],
        ]
        for broken in [topUpdate, noKind] {
            writeUpdates([snapshot([task("running")]), broken])
            XCTAssertNil(try scan(source()).backgroundShellObservedAt)
        }
        // A complete marker line that is not JSON at all.
        var data = try JSONSerialization.data(withJSONObject: snapshot([task("running")]))
        data.append(0x0A)
        data.append(Data("{\"background_tasks\": broken\n".utf8))
        fs.addFile(updatesURL, data)
        XCTAssertNil(try scan(source()).backgroundShellObservedAt)
    }

    // MARK: Pairing and process identity

    func testChildStartedLongAfterTheTaskDoesNotCorroborate() throws {
        writeUpdates([snapshot([task("running")])])
        let src = source(
            startTimes: [pid: parentStartMicros, taskPID: taskProcessStartMicros + 10_000_000],
            childTable: FakeChildTable(children: [pid: [taskPID]]))
        XCTAssertNil(try scan(src).backgroundShellObservedAt, "an MCP/foreground child 10 s later")
    }

    func testSnapshotOlderThanTheGrokProcessIsNoEvidence() throws {
        writeUpdates([snapshot([task("running")])])
        let src = source(
            startTimes: [
                pid: Int64(now.timeIntervalSince1970 * 1_000_000),
                taskPID: taskProcessStartMicros,
            ],
            childTable: FakeChildTable(children: [pid: [taskPID]]))
        XCTAssertNil(
            try scan(src).backgroundShellObservedAt,
            "a snapshot from before this grok pid started belongs to another process")
    }

    func testTwoRunningTasksNeedTwoProcesses() throws {
        var second = task("running"); second["task_id"] = "task-2"
        writeUpdates([snapshot([task("running"), second])])
        XCTAssertNil(try scan(source()).backgroundShellObservedAt)

        let src = source(
            startTimes: [
                pid: parentStartMicros, taskPID: taskProcessStartMicros,
                taskPID + 1: taskProcessStartMicros + 100_000,
            ],
            childTable: FakeChildTable(children: [pid: [taskPID, taskPID + 1]]))
        XCTAssertEqual(try scan(src).backgroundShellObservedAt, now)
    }

    /// The measured shape is grok, then a shell, then the task.
    func testGrandchildCorroboratesButDeeperDescendantsDoNot() throws {
        writeUpdates([snapshot([task("running")])])
        func src(_ table: [Int32: [Int32]]) -> GrokLocalSource {
            source(
                startTimes: [
                    pid: parentStartMicros, 30_001: taskProcessStartMicros - 100_000,
                    30_002: taskProcessStartMicros,
                ],
                childTable: FakeChildTable(children: table))
        }
        XCTAssertEqual(try scan(src([pid: [30_001], 30_001: [30_002]])).backgroundShellObservedAt, now)
        // Only a great-grandchild is in the window: depth is limited to two.
        XCTAssertNil(
            try scan(src([pid: [40_000], 40_000: [40_001], 40_001: [30_002]]))
                .backgroundShellObservedAt)
    }

    func testStartedAtWithANonUtcOffsetMatchesTheSameInstant() throws {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 7_200)
        var t = task("running")
        t["started_at"] = formatter.string(from: taskStartedAt)
        XCTAssertTrue((t["started_at"] as! String).hasSuffix("+02:00"))
        writeUpdates([snapshot([t])])
        XCTAssertEqual(try scan(source()).backgroundShellObservedAt, now)
    }

    func testProcessTableIsBuiltOncePerScanAndOnlyWhenNeeded() throws {
        writeUpdates([snapshot([task("running")])])
        let counting = CountingChildTable(children: [pid: [taskPID]])
        let src = source(
            startTimes: [pid: parentStartMicros, taskPID: taskProcessStartMicros],
            childTable: counting)
        _ = try scan(src)
        XCTAssertEqual(counting.builds, 1)

        writeUpdates([snapshot([])])
        let idle = CountingChildTable(children: [:])
        let quiet = source(startTimes: [pid: parentStartMicros], childTable: idle)
        _ = try scan(quiet)
        XCTAssertEqual(idle.builds, 0, "no running task, no process table")
    }

    /// The measured chain grok, shell, task: both processes start inside the
    /// window, but one live task must not cover a second, dead running task.
    func testOneChainCountsOnceAtItsTop() throws {
        var second = task("running"); second["task_id"] = "task-2"
        let starts: [Int32: Int64] = [
            pid: parentStartMicros, 30_001: taskProcessStartMicros - 100_000,
            30_002: taskProcessStartMicros,
        ]
        func src() -> GrokLocalSource {
            source(
                startTimes: starts,
                childTable: FakeChildTable(children: [pid: [30_001], 30_001: [30_002]]))
        }
        writeUpdates([snapshot([task("running"), second])])
        XCTAssertNil(
            try scan(src()).backgroundShellObservedAt,
            "shell and task are one chain: one process for two running tasks")
        writeUpdates([snapshot([task("running")])])
        XCTAssertEqual(try scan(src()).backgroundShellObservedAt, now)
    }

    /// Live test of the libproc reader. Fails on a table that covers only part
    /// of the process list (the PID count was once read as a byte count, which
    /// scanned a quarter), not just on one that misses a fresh child.
    func testLiveChildTableCoversTheProcessListAndSeesASpawnedChild() throws {
        // nosemgrep: aism-process-construction -- test spawns /bin/sleep as a visible child for the libproc reader
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        try child.run()
        defer { child.terminate() }
        let table = LibprocProcessChildTable().childTable()
        XCTAssertTrue(table[getpid()]?.contains(child.processIdentifier) ?? false)

        // Processes this test itself can inspect: the table must cover them
        // (a quarter-scan bug covers about 25 %; a few may exit meanwhile).
        var pids = [Int32](repeating: 0, count: 4_096)
        let listed = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.stride)))
        let expected = pids.prefix(max(listed, 0)).filter { candidate in
            guard candidate > 1 else { return false }
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
            return proc_pidinfo(candidate, PROC_PIDTBSDINFO, 0, &info, size) == size
        }.count
        let covered = table.values.reduce(0) { $0 + $1.count }
        XCTAssertGreaterThan(expected, 20)
        XCTAssertGreaterThanOrEqual(
            Double(covered), Double(expected) * 0.9,
            "table covers \(covered) of \(expected) inspectable processes")
    }

    // MARK: Incremental reading

    /// The newest snapshot sits far before the end of the file (measured:
    /// hundreds of lines and megabytes).
    func testSnapshotBehindManyLinesAndBytesIsStillFound() throws {
        var lines: [[String: Any]] = [snapshot([task("running")])]
        lines += (0..<400).map { _ in other("agent_message_chunk") }
        writeUpdates(lines)
        XCTAssertGreaterThan(fs.contents(of: updatesURL)!.count, 300 * 1024)
        XCTAssertEqual(try scan(source()).backgroundShellObservedAt, now)
    }

    func testAppendedCompletionEndsAPreviouslyRunningTask() throws {
        writeUpdates([snapshot([task("running")])])
        let src = source()
        let first = try scan(src)
        XCTAssertEqual(first.backgroundShellObservedAt, now)
        let later = now.addingTimeInterval(10)
        appendUpdates([other("task_completed"), snapshot([task("completed")])], modifiedAt: later)
        XCTAssertNil(try scan(src, at: later).backgroundShellObservedAt)
    }

    func testAppendedRunningSnapshotStartsItAfterAnEmptyOne() throws {
        writeUpdates([snapshot([])])
        let src = source()
        XCTAssertNil(try scan(src).backgroundShellObservedAt)
        let later = now.addingTimeInterval(10)
        appendUpdates([snapshot([task("running")])], modifiedAt: later)
        XCTAssertEqual(try scan(src, at: later).backgroundShellObservedAt, later)
    }

    func testOnlyAppendedBytesAreReadOnLaterScans() throws {
        writeUpdates([snapshot([task("running")])] + (0..<50).map { _ in other("chunk") })
        let src = source()
        _ = try scan(src)
        let before = fs.appendedReadCalls
        appendUpdates([other("chunk")], modifiedAt: now.addingTimeInterval(1))
        _ = try scan(src, at: now.addingTimeInterval(1))
        XCTAssertEqual(fs.appendedReadCalls, before + 1)
        _ = try scan(src, at: now.addingTimeInterval(2))
        XCTAssertEqual(fs.appendedReadCalls, before + 1, "an unchanged file is not read again")
    }

    func testTruncatedFileResetsToNoEvidenceAndIsRescanned() throws {
        writeUpdates([snapshot([task("running")])] + (0..<20).map { _ in other("chunk") })
        let src = source()
        XCTAssertEqual(try scan(src).backgroundShellObservedAt, now)
        writeUpdates([snapshot([])])
        XCTAssertNil(try scan(src, at: now.addingTimeInterval(5)).backgroundShellObservedAt)
    }

    /// Replaced by a larger file with a different first line: the old offset
    /// and snapshot must not carry over.
    func testReplacedFileIsRescannedFromItsOwnStart() throws {
        writeUpdates([["method": "first-file"], snapshot([task("running")])])
        let src = source()
        XCTAssertEqual(try scan(src).backgroundShellObservedAt, now)
        writeUpdates([["method": "second-file"], snapshot([])] + (0..<30).map { _ in other("chunk") })
        XCTAssertNil(try scan(src, at: now.addingTimeInterval(5)).backgroundShellObservedAt)
    }

    /// With a small per-scan cap the reader catches up over several scans and
    /// reports no evidence until it has reached the end.
    func testCatchUpIsNoEvidenceUntilTheEndIsReached() throws {
        var lines: [[String: Any]] = [snapshot([task("running")])]
        lines += (0..<12).map { _ in other("chunk") }
        writeUpdates(lines)
        let src = source(readCap: 4_096)
        XCTAssertNil(try scan(src).backgroundShellObservedAt)
        var found = false
        for step in 1...10 where !found {
            found =
                try scan(src, at: now.addingTimeInterval(Double(step)))
                .backgroundShellObservedAt != nil
        }
        XCTAssertTrue(found)
    }

    // MARK: Existing fast path and privacy

    func testUnchangedEventsFileStillReadsUpdates() throws {
        writeUpdates([snapshot([task("running")])])
        let src = source()
        let first = try scan(src)
        let facts = [
            first.key.storageKey: FileFacts(
                size: first.transcriptSize ?? 0,
                modifiedAt: first.transcriptAdvancedAt ?? now)
        ]
        let later = now.addingTimeInterval(30)
        let second = try scan(src, at: later, previous: facts)
        XCTAssertEqual(second.basis, .unchanged)
        XCTAssertEqual(second.backgroundShellObservedAt, later)
    }

    /// Scope of this check: the observed session carries no task content
    /// string. It does not prove what the parser read, only what it kept.
    func testNoTaskContentStringIsKeptOnTheObservedSession() throws {
        writeUpdates([snapshot([task("running")])])
        let dump = String(reflecting: try scan(source()))
        for secret in secrets { XCTAssertFalse(dump.contains(secret), secret) }
    }

    // MARK: Scanner end to end

    func testScannerAnnouncesBackgroundWorkOnlyAfterTheFinishedTurn() throws {
        writeUpdates([snapshot([task("running")])])
        let src = source()
        // The scan must happen after the turn's own finish stamp.
        let finishedAt = try XCTUnwrap(TranscriptTail.timestamp("2026-08-03T10:01:00.000Z"))
        let scanAt = finishedAt.addingTimeInterval(60)
        let observed = try scan(src, at: scanAt)
        XCTAssertEqual(observed.phaseAt, finishedAt)
        let finished = LocalSourceScanner.diff(
            previous: .empty, results: [("grok", ScanResult(sessions: [observed], rosterReadable: true))],
            knownKeys: [], endedKeys: [], now: scanAt)
        XCTAssertTrue(finished.events.contains { $0.kind == .localBackgroundActive })

        // The same stamp while the turn is active is ignored.
        fs.addJSONL(eventsURL, lines: [["type": "tool_started", "ts": "2026-08-03T10:01:00.000Z"]])
        let working = try scan(src, at: scanAt)
        XCTAssertEqual(working.phase, .toolRunning)
        XCTAssertNotNil(working.backgroundShellObservedAt)
        let active = LocalSourceScanner.diff(
            previous: .empty, results: [("grok", ScanResult(sessions: [working], rosterReadable: true))],
            knownKeys: [], endedKeys: [], now: scanAt)
        XCTAssertFalse(active.events.contains { $0.kind == .localBackgroundActive })
    }

    // MARK: Evidence contract (P5): binding, ownership, gone process, slack, prune

    private var rosterURL: URL { home.appendingPathComponent(".grok/active_sessions.json") }

    private let key = SessionKey(
        provider: "grok",
        providerSessionID: "019fc87b-c11c-71a0-83ef-b235aa587894")

    /// G2: a running snapshot with a live child is still no evidence unless the
    /// roster pid demonstrably holds THIS session's events file. Unbound, the
    /// roster entry and the process table may describe two different sessions.
    func testStampRequiresTheRosterPidToHoldTheEventsFile() throws {
        writeUpdates([snapshot([task("running")])])

        let unbound = try scan(source(locator: FakeRosterProcessLocator(startTimes: [:])))
        XCTAssertNil(unbound.pid)
        XCTAssertNil(
            unbound.backgroundShellObservedAt,
            "no binding, no stamp: the live child may belong to another session")

        let foreign = try scan(source(locator: ForeignOwnerLocator(owner: pid + 7)))
        XCTAssertNil(foreign.pid, "a holder other than the roster pid is not a binding")
        XCTAssertNil(foreign.backgroundShellObservedAt)

        let bound = try scan(source())
        XCTAssertEqual(bound.pid, pid)
        XCTAssertEqual(bound.backgroundShellObservedAt, now)
    }

    /// G3: a running snapshot in another session's directory, or an events
    /// file that resolves to two directories, is nobody's evidence.
    func testSnapshotOfAnotherSessionOrAnAmbiguousDirectoryIsNoEvidence() throws {
        // Another session under the same cwd runs a task; ours has no updates.
        let otherSession = "019fc87b-c11c-71a0-83ef-b235aa587800"
        let otherUpdates = GrokLocalSource.eventsURL(home: home, cwd: cwd, sessionID: otherSession)
            .deletingLastPathComponent().appendingPathComponent("updates.jsonl")
        fs.addJSONL(otherUpdates, lines: [snapshot([task("running")])])
        let own = try scan(source())
        XCTAssertEqual(own.pid, pid)
        XCTAssertNil(own.backgroundShellObservedAt)

        // The direct path is gone and the fallback finds the id twice.
        fs.removeFile(eventsURL)
        for directory in ["moved-a", "moved-b"] {
            let base = home.appendingPathComponent(".grok/sessions/\(directory)/\(sessionID)")
            fs.addJSONL(
                base.appendingPathComponent("events.jsonl"),
                lines: [["type": "turn_ended", "ts": "2026-08-03T10:01:00.000Z"]])
            fs.addJSONL(
                base.appendingPathComponent("updates.jsonl"),
                lines: [snapshot([task("running")])])
        }
        let ambiguous = try scan(source())
        XCTAssertNil(ambiguous.pid)
        XCTAssertEqual(ambiguous.basis, .rosterOnly)
        XCTAssertNil(ambiguous.backgroundShellObservedAt)
    }

    /// G4: the roster still lists the pid but the kernel does not run it. The
    /// session is reported gone, and a live child in the table changes nothing:
    /// no row, no stamp, no background event downstream.
    func testRosterPidTheKernelDoesNotRunReportsGoneAndNoBackground() {
        writeUpdates([snapshot([task("running")])])
        let src = source(
            startTimes: [taskPID: taskProcessStartMicros],
            childTable: FakeChildTable(children: [pid: [taskPID]]))
        let result = src.scan(now: now)
        XCTAssertTrue(result.sessions.isEmpty)
        XCTAssertEqual(result.processGoneSessions, [key])
        XCTAssertEqual(result.diagnostics.skippedNotRunning, 1)

        let output = LocalSourceScanner.diff(
            previous: .empty, results: [("grok", result)],
            knownKeys: [key.storageKey], endedKeys: [], now: now)
        XCTAssertFalse(output.events.contains { $0.kind == .localBackgroundActive })
    }

    /// G5: Grok may have started up to `startSlack` (2 s) after the task's
    /// stamp. One second more and the snapshot predates this process.
    func testGrokStartSlackBoundaryIsExactlyTwoSeconds() throws {
        writeUpdates([snapshot([task("running")])])
        let taskMicros = Int64(taskStartedAt.timeIntervalSince1970 * 1_000_000)
        func src(grokStartOffsetSeconds: Int64) -> GrokLocalSource {
            source(
                startTimes: [
                    pid: taskMicros + grokStartOffsetSeconds * 1_000_000,
                    taskPID: taskProcessStartMicros,
                ],
                childTable: FakeChildTable(children: [pid: [taskPID]]))
        }
        XCTAssertEqual(try scan(src(grokStartOffsetSeconds: 2)).backgroundShellObservedAt, now)
        XCTAssertNil(
            try scan(src(grokStartOffsetSeconds: 3)).backgroundShellObservedAt,
            "a Grok process that started 3 s after the task did not start it")
    }

    /// G6: a session that left the roster drops its tracker state. When the
    /// id returns with a replaced file of the same head and a larger size, the
    /// read starts from the file's own beginning. A stale offset would skip
    /// the newer empty snapshot and keep the old running one alive.
    func testSessionGoneFromTheRosterDropsItsTrackerState() throws {
        let running = snapshot([task("running")])
        fs.addJSONL(
            updatesURL, lines: [running] + (0..<20).map { _ in other("chunk") },
            modifiedAt: now)
        let src = source()
        XCTAssertEqual(try scan(src).backgroundShellObservedAt, now)

        fs.addFile(rosterURL, json: [] as [Any])
        XCTAssertTrue(src.scan(now: now.addingTimeInterval(1)).sessions.isEmpty)

        fs.addFile(
            rosterURL,
            json: [
                [
                    "session_id": sessionID, "pid": pid, "cwd": cwd,
                    "opened_at": "2026-08-03T10:00:00.000Z",
                ]
            ])
        fs.addJSONL(
            updatesURL, lines: [running, snapshot([])] + (0..<40).map { _ in other("chunk") },
            modifiedAt: now.addingTimeInterval(2))
        XCTAssertNil(try scan(src, at: now.addingTimeInterval(2)).backgroundShellObservedAt)
    }

    /// G8: a marker line appended after a good stamp that cannot be read is
    /// the newest word about background tasks: no evidence, and the earlier
    /// running snapshot does not stand in for it.
    func testAppendedBrokenMarkerLineEndsTheStampInsteadOfKeepingTheOldSnapshot() throws {
        writeUpdates([snapshot([task("running")])])
        let src = source()
        XCTAssertEqual(try scan(src).backgroundShellObservedAt, now)

        var data = try XCTUnwrap(fs.contents(of: updatesURL))
        data.append(Data("{\"background_tasks\": broken\n".utf8))
        let later = now.addingTimeInterval(5)
        fs.addFile(updatesURL, data, modifiedAt: later)
        XCTAssertNil(try scan(src, at: later).backgroundShellObservedAt)
    }
}

/// A locator that binds every candidate file to a pid other than the roster's.
private struct ForeignOwnerLocator: RosterSessionProcessLocating {
    let owner: Int32
    func locate(candidates: [RosterProcessCandidate], now: Date) -> [String: ProcessIdentity] {
        Dictionary(
            uniqueKeysWithValues: candidates.map {
                ($0.file.standardizedFileURL.path, ProcessIdentity(pid: owner, startTimeMicros: 1))
            })
    }
}
