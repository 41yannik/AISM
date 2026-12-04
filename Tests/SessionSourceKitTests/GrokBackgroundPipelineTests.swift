import XCTest
import DomainCore
@testable import SessionSourceKit

private struct FakeChildTable: ProcessChildTableProviding {
    var children: [Int32: [Int32]]
    func childTable() -> [Int32: [Int32]] { children }
}

/// ADR-022 G1 through the whole pipeline: a Grok background task that
/// outlives the turn reads "Hintergrundarbeit" while a live child
/// corroborates it, ends as a plain finish once the completion snapshot
/// lands, and never records "Hintergrundstatus unklar" (Grok persists its own
/// completion edge, so it is not in the unverified set). A new turn ends the
/// claim at once (G7).
final class GrokBackgroundPipelineTests: XCTestCase {

    let home = URL(fileURLWithPath: "/fake/home")
    let sessionID = "019fc87b-c11c-71a0-83ef-b235aa587894"
    let pid: Int32 = 26166
    let taskPID: Int32 = 26200
    let cwd = "/Users/redacted/project"
    let policy = ProjectionPolicy()
    var fs: FakeFileSystem!

    /// The turn's own finish stamp.
    let finishedAt = TranscriptTail.timestamp("2026-08-03T10:01:00.000Z")!
    var taskStartedAt: Date { finishedAt.addingTimeInterval(10) }

    private var key: SessionKey { SessionKey(provider: "grok", providerSessionID: sessionID) }

    private var eventsURL: URL {
        GrokLocalSource.eventsURL(home: home, cwd: cwd, sessionID: sessionID)
    }

    private var updatesURL: URL {
        eventsURL.deletingLastPathComponent().appendingPathComponent("updates.jsonl")
    }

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
        fs.addJSONL(
            eventsURL, lines: [["type": "turn_ended", "ts": "2026-08-03T10:01:00.000Z"]],
            modifiedAt: finishedAt)
    }

    private func micros(_ date: Date) -> Int64 { Int64(date.timeIntervalSince1970 * 1_000_000) }

    private func snapshot(_ status: String) -> [String: Any] {
        [
            "timestamp": "2026-08-03T10:01:10Z", "method": "_x.ai/session/update",
            "params": [
                "sessionId": sessionID,
                "update": [
                    "sessionUpdate": "background_tasks",
                    "tasks": [
                        [
                            "task_id": "task-1", "kind": "shell", "status": status,
                            "started_at": ISO8601DateFormatter().string(from: taskStartedAt),
                        ]
                    ],
                ],
            ],
        ]
    }

    private func append(_ line: [String: Any], modifiedAt: Date) {
        var data = fs.contents(of: updatesURL) ?? Data()
        data.append(try! JSONSerialization.data(withJSONObject: line))
        data.append(0x0A)
        fs.addFile(updatesURL, data, modifiedAt: modifiedAt)
    }

    private func makeSource() -> GrokLocalSource {
        let starts: [Int32: Int64] = [
            pid: micros(finishedAt.addingTimeInterval(-600)),
            taskPID: micros(taskStartedAt) + 500_000,
        ]
        return GrokLocalSource(
            home: home, fileSystem: fs.system,
            processStartTime: FakeProcessStartTime(startTimes: starts),
            processLocator: FakeRosterProcessLocator(startTimes: starts),
            processChildTable: FakeChildTable(children: [pid: [taskPID]]))
    }

    private struct Run {
        var state: MonitorState = .empty
        var ledger: ObservationLedger = .empty
        var backgroundEvents = 0
    }

    private func scan(_ source: GrokLocalSource, _ run: inout Run, at date: Date) {
        let result = source.scan(now: date)
        let ended = Set(
            run.state.sessions.compactMap { key, record -> String? in
                if case .ended = record.evidence.liveness.assessment { return key }
                return nil
            })
        let output = LocalSourceScanner.diff(
            previous: run.ledger, results: [("grok", result)],
            knownKeys: Set(run.state.sessions.keys), endedKeys: ended,
            now: date, policy: LocalSourcePolicy())
        run.ledger = output.ledger
        run.backgroundEvents += output.events.filter { $0.kind == .localBackgroundActive }.count
        run.state = output.events.reduce(run.state) { Reducer.reduce($0, $1) }
    }

    private func project(_ run: Run, at date: Date) throws -> EffectiveSession {
        SessionProjector.project(
            try XCTUnwrap(run.state.sessions[key.storageKey]),
            now: date, policy: policy)
    }

    /// G1: running task with a live child behind the finish, then completion.
    func testRunningTaskReadsAsBackgroundWorkAndCompletionIsAPlainFinish() throws {
        append(snapshot("running"), modifiedAt: taskStartedAt)
        let source = makeSource()
        var run = Run()

        let active = finishedAt.addingTimeInterval(60)
        scan(source, &run, at: active)
        XCTAssertEqual(run.backgroundEvents, 1)
        let working = try project(run, at: active)
        XCTAssertEqual(working.activity, .turnFinished)
        XCTAssertTrue(SessionSort.isBackgroundActive(working, now: active, policy: policy))
        XCTAssertEqual(
            run.state.sessions[key.storageKey]?.evidence.metadata.backgroundActivityAt,
            active)

        append(snapshot("completed"), modifiedAt: finishedAt.addingTimeInterval(70))
        let done = finishedAt.addingTimeInterval(170)
        scan(source, &run, at: finishedAt.addingTimeInterval(75))
        scan(source, &run, at: done)
        XCTAssertEqual(run.backgroundEvents, 1, "a completed snapshot stamps nothing more")
        let finished = try project(run, at: done)
        XCTAssertFalse(SessionSort.isBackgroundActive(finished, now: done, policy: policy))
        XCTAssertNil(
            run.state.sessions[key.storageKey]?
                .evidence.metadata.backgroundCompletionUnverifiedAt)
        XCTAssertNil(finished.backgroundCompletionUnverifiedAt)
        XCTAssertFalse(SessionSort.isBackgroundCompletionUnverified(finished, now: done, policy: policy))
        XCTAssertNotEqual(finished.activity, .working)
        XCTAssertEqual(finished.activity, .turnFinished)
    }

    /// G7: a new turn after the stamp ends the background claim at once and
    /// the session reads as working, not as finished with background work.
    func testNewTurnAfterTheStampEndsTheBackgroundClaim() throws {
        append(snapshot("running"), modifiedAt: taskStartedAt)
        let source = makeSource()
        var run = Run()
        let active = finishedAt.addingTimeInterval(60)
        scan(source, &run, at: active)
        XCTAssertTrue(
            SessionSort.isBackgroundActive(
                try project(run, at: active),
                now: active, policy: policy))

        let toolAt = finishedAt.addingTimeInterval(65)
        fs.addJSONL(
            eventsURL,
            lines: [
                ["type": "turn_ended", "ts": "2026-08-03T10:01:00.000Z"],
                ["type": "tool_started", "ts": "2026-08-03T10:02:05.000Z"],
            ], modifiedAt: toolAt)
        let later = finishedAt.addingTimeInterval(70)
        scan(source, &run, at: later)
        let session = try project(run, at: later)
        XCTAssertEqual(session.activity, .working)
        XCTAssertFalse(SessionSort.isBackgroundActive(session, now: later, policy: policy))
        XCTAssertNil(run.state.sessions[key.storageKey]?.evidence.metadata.backgroundActivityAt)
        XCTAssertFalse(SessionSort.isBackgroundCompletionUnverified(session, now: later, policy: policy))
    }
}
