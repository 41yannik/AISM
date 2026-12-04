import XCTest
import DomainCore
@testable import SessionSourceKit

/// P5 / ADR-022 note of 2026-10-09: Codex stays out of every background set.
/// From the source through the scanner and the reducer to the projection, a
/// finished Codex turn is a plain finish. Nothing on disk says that child
/// work started or ended, so no scan may claim "Hintergrundarbeit" and no
/// aged finish may read "Hintergrundstatus unklar" (A4).
final class CodexBackgroundContractTests: XCTestCase {

    let home = URL(fileURLWithPath: "/fake/home")
    /// 2026-07-26T12:00:00Z
    let now = Date(timeIntervalSince1970: 1_785_067_200)
    let parentID = "019f88f9-ae86-7712-b56f-c8ddba6e4bb6"
    let childID = "019f88f9-ae86-7712-b56f-c8ddba6e4b01"
    let policy = ProjectionPolicy()
    var fs: FakeFileSystem!

    private var key: SessionKey { SessionKey(provider: "codex", providerSessionID: parentID) }

    private var dayDirectory: URL { home.appendingPathComponent(".codex/sessions/2026/07/26") }

    private func rolloutURL(_ id: String) -> URL {
        dayDirectory.appendingPathComponent("rollout-2026-07-26T10-38-12-\(id).jsonl")
    }

    override func setUp() {
        fs = FakeFileSystem()
        fs.addDirectory(home.appendingPathComponent(".codex/sessions"))
        fs.addDirectory(dayDirectory)
        // The parent finished its turn 60 s before the first scan.
        fs.addJSONL(
            rolloutURL(parentID),
            lines: [
                [
                    "timestamp": "2026-07-26T11:00:00.000Z", "type": "session_meta",
                    "payload": ["id": parentID, "cwd": "/repo/AISM"],
                ],
                [
                    "timestamp": "2026-07-26T11:59:00.000Z", "type": "event_msg",
                    "payload": ["type": "task_complete"],
                ],
            ], modifiedAt: now.addingTimeInterval(-60))
    }

    /// A bound process so the session cannot age out on recency alone.
    private var source: CodexLocalSource {
        CodexLocalSource(
            home: home, fileSystem: fs.system,
            processLocator: FakeOpenSessionProcessLocator(locations: [
                parentID: LocatedSessionProcess(
                    pid: 4242, startTimeMicros: 999_000,
                    processTree: [4242, 3000])
            ]))
    }

    private struct Run {
        var state: MonitorState = .empty
        var ledger: ObservationLedger = .empty
        var backgroundEvents = 0
    }

    private func scan(_ run: inout Run, at date: Date) {
        let result = source.scan(now: date)
        let ended = Set(
            run.state.sessions.compactMap { key, record -> String? in
                if case .ended = record.evidence.liveness.assessment { return key }
                return nil
            })
        let output = LocalSourceScanner.diff(
            previous: run.ledger, results: [("codex", result)],
            knownKeys: Set(run.state.sessions.keys), endedKeys: ended,
            now: date, policy: LocalSourcePolicy())
        run.ledger = output.ledger
        run.backgroundEvents += output.events.filter { $0.kind == .localBackgroundActive }.count
        run.state = output.events.reduce(run.state) { Reducer.reduce($0, $1) }
    }

    private func assertPlainFinish(
        _ run: Run, at date: Date,
        file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let record = try XCTUnwrap(run.state.sessions[key.storageKey], file: file, line: line)
        XCTAssertNil(record.evidence.metadata.backgroundActivityAt, file: file, line: line)
        XCTAssertNil(record.evidence.metadata.backgroundCompletionUnverifiedAt, file: file, line: line)
        let session = SessionProjector.project(record, now: date, policy: policy)
        XCTAssertFalse(
            SessionSort.isBackgroundActive(session, now: date, policy: policy),
            file: file, line: line)
        XCTAssertFalse(
            SessionSort.isBackgroundCompletionUnverified(session, now: date, policy: policy),
            file: file, line: line)
        XCTAssertNil(session.backgroundCompletionUnverifiedAt, file: file, line: line)
        XCTAssertEqual(session.activity, .turnFinished, file: file, line: line)
    }

    /// The source itself carries no background field for Codex.
    func testSourceReportsNoBackgroundFieldsForAFinishedTurn() throws {
        let session = try XCTUnwrap(source.scan(now: now).sessions.first)
        XCTAssertEqual(session.phase, .turnFinished)
        XCTAssertEqual(session.pid, 4242)
        XCTAssertNil(session.backgroundActivityAt)
        XCTAssertNil(session.backgroundShellObservedAt)
    }

    /// Repeated scans of a finished, bound session, including the aged ones
    /// past the 90 s window: no background event, no fact, plain finish.
    func testFinishedCodexSessionNeverGainsABackgroundClaim() throws {
        var run = Run()
        for offset in [0.0, 30, 95, 200] {
            scan(&run, at: now.addingTimeInterval(offset))
        }
        XCTAssertEqual(run.backgroundEvents, 0)
        try assertPlainFinish(run, at: now.addingTimeInterval(200))
    }

    /// A child rollout that keeps writing after the parent's finish (the one
    /// place Codex could have a background edge) changes nothing upstream.
    func testChildWritingAfterTheFinishNeverReachesTheParentRecord() throws {
        var run = Run()
        scan(&run, at: now)
        fs.addJSONL(
            rolloutURL(childID),
            lines: [
                [
                    "timestamp": "2026-07-26T11:00:30.000Z", "type": "session_meta",
                    "payload": [
                        "id": childID, "cwd": "/repo/AISM", "parent_thread_id": parentID,
                        "source": ["subagent": ["kind": "fixture"]],
                    ],
                ],
                [
                    "timestamp": "2026-07-26T12:00:20.000Z", "type": "event_msg",
                    "payload": ["type": "task_started"],
                ],
                [
                    "timestamp": "2026-07-26T12:00:25.000Z", "type": "response_item",
                    "payload": ["type": "function_call", "name": "shell"],
                ],
            ], modifiedAt: now.addingTimeInterval(25))
        for offset in [30.0, 60, 150] {
            scan(&run, at: now.addingTimeInterval(offset))
        }
        XCTAssertEqual(run.backgroundEvents, 0)
        XCTAssertEqual(run.state.sessions.count, 1, "the child is excluded, never a row")
        try assertPlainFinish(run, at: now.addingTimeInterval(150))
    }
}
