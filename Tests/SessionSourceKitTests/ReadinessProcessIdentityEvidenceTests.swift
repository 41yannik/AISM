import XCTest
import DomainCore
@testable import SessionSourceKit

final class ReadinessProcessIdentityEvidenceTests: XCTestCase {
    private let home = URL(fileURLWithPath: "/fixture/home")
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let pid: Int32 = 4242

    private func grok(start: Int64?, verified: Bool = false) -> ScanResult {
        let fs = FakeFileSystem()
        fs.addFile(
            home.appendingPathComponent(".grok/active_sessions.json"),
            json: [
                [
                    "session_id": "fixture-session", "pid": pid, "cwd": "/fixture/project",
                    "opened_at": "2026-01-01T00:00:00Z",
                ]
            ])
        let file = GrokLocalSource.eventsURL(home: home, cwd: "/fixture/project", sessionID: "fixture-session")
        fs.addFile(file, Data(), modifiedAt: now)
        let probe = FakeProcessStartTime(startTimes: start.map { [pid: $0] } ?? [:])
        let output = verified ? "p\(pid)\nn\(file.path)\n" : ""
        return GrokLocalSource(
            home: home, fileSystem: fs.system,
            processStartTime: probe,
            processLocator: RosterSessionProcessLocator(processStartTime: probe, commandRunner: { _ in output })
        )
        .scan(now: now)
    }

    private func qwen(start: Int64?, fresh: Bool, verified: Bool = false) -> ScanResult {
        let fs = FakeFileSystem()
        let projects = home.appendingPathComponent(".qwen/projects")
        let project = projects.appendingPathComponent("fixture")
        let chats = project.appendingPathComponent("chats")
        fs.addDirectory(projects)
        fs.addDirectory(project)
        fs.addDirectory(chats)
        let transcript = chats.appendingPathComponent("fixture-session.jsonl")
        fs.addJSONL(
            transcript, lines: [["type": "tool_result", "timestamp": "2026-01-01T00:00:00Z"]],
            modifiedAt: fresh ? now : now.addingTimeInterval(-86_400))
        fs.addFile(
            QwenCodeLocalSource.runtimeURL(for: transcript),
            json: [
                "pid": pid, "work_dir": "/fixture/project", "started_at": 1_767_225_600,
            ])
        let probe = FakeProcessStartTime(startTimes: start.map { [pid: $0] } ?? [:])
        let output = verified ? "p\(pid)\nn\(transcript.path)\n" : ""
        return QwenCodeLocalSource(
            home: home, fileSystem: fs.system,
            processStartTime: probe,
            processLocator: RosterSessionProcessLocator(processStartTime: probe, commandRunner: { _ in output })
        )
        .scan(now: now)
    }

    func testRF02GrokDoesNotBindAnOldRosterToANewProcess() {
        let result = grok(start: 1_799_999_999_000_000)
        XCTAssertTrue(result.rosterReadable)
        XCTAssertTrue(
            result.sessions.allSatisfy {
                $0.pid == nil && $0.processStartTimeMicros == nil && $0.processTree.isEmpty
            }, "heuristic observation may remain, but must not bind the unrelated process")
    }

    func testRF02QwenDoesNotKeepAnOldTranscriptAliveUsingAnUnrelatedNewProcess() {
        let result = qwen(start: 1_799_999_999_000_000, fresh: false)
        XCTAssertTrue(result.rosterReadable)
        XCTAssertTrue(result.sessions.isEmpty)
    }

    func testRF02GrokDeadProcessIsExcluded() {
        let result = grok(start: nil)
        XCTAssertTrue(result.sessions.isEmpty)
        XCTAssertEqual(result.diagnostics.skippedNotRunning, 1)
    }

    func testRF02QwenDeadProcessAndStaleTranscriptAreExcluded() {
        XCTAssertTrue(qwen(start: nil, fresh: false).sessions.isEmpty)
    }

    func testRF02QwenFreshTranscriptWithoutProcessRemainsHeuristicAndUnbound() throws {
        let session = try XCTUnwrap(qwen(start: nil, fresh: true).sessions.first)
        XCTAssertNil(session.pid)
        XCTAssertNil(session.processStartTimeMicros)
        XCTAssertEqual(session.basis, .structural)
    }

    func testRF02GrokResumedSessionMayBindANewerVerifiedFileHolder() throws {
        let session = try XCTUnwrap(grok(start: 1_799_999_999_000_000, verified: true).sessions.first)
        XCTAssertEqual(session.pid, pid)
        XCTAssertEqual(session.processStartTimeMicros, 1_799_999_999_000_000)
        XCTAssertLessThan(try XCTUnwrap(session.startedAt).timeIntervalSince1970, 1_799_999_999)
    }

    func testRF02QwenVerifiedFileHolderKeepsAnOldResumedTranscript() throws {
        let session = try XCTUnwrap(qwen(start: 1_799_999_999_000_000, fresh: false, verified: true).sessions.first)
        XCTAssertEqual(session.pid, pid)
        XCTAssertEqual(session.processStartTimeMicros, 1_799_999_999_000_000)
        XCTAssertLessThan(try XCTUnwrap(session.startedAt).timeIntervalSince1970, 1_799_999_999)
    }

    func testRF02UnverifiedGrokCannotBecomeExactThroughTheScannerAndProjector() throws {
        let result = grok(start: 1_799_999_999_000_000)
        let scan = LocalSourceScanner.diff(
            previous: .empty, results: [("grok", result)],
            knownKeys: [], endedKeys: [], now: now)
        var state = MonitorState.empty
        for event in scan.events { state = Reducer.reduce(state, event) }
        let record = try XCTUnwrap(state.sessions.values.first)
        XCTAssertNil(record.identity.process)
        XCTAssertNotEqual(SessionProjector.projectLegacy(record, now: now).confidence, .exact)
        XCTAssertNotEqual(SessionProjector.project(record, now: now).confidence, .exact)
    }
}
