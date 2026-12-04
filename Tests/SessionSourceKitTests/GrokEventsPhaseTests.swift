import XCTest
import DomainCore
@testable import SessionSourceKit

final class GrokEventsPhaseTests: XCTestCase {

    let home = URL(fileURLWithPath: "/fake/home")
    let now = Date(timeIntervalSince1970: 1_785_500_000)
    let sessionID = "019fc87b-c11c-71a0-83ef-b235aa587894"
    let pid: Int32 = 26166
    let cwd = "/Users/tester/Projects/Example"
    let openedAt = "2026-08-03T10:00:00.000Z"
    let startTimeMicros: Int64 = 1_785_499_000_000_000

    var fs: FakeFileSystem!

    override func setUp() {
        fs = FakeFileSystem()
        fs.addDirectory(home.appendingPathComponent(".grok"))
        fs.addDirectory(home.appendingPathComponent(".grok/sessions"))
    }

    private var rosterURL: URL {
        home.appendingPathComponent(".grok/active_sessions.json")
    }

    private func eventsURL() -> URL {
        GrokLocalSource.eventsURL(home: home, cwd: cwd, sessionID: sessionID)
    }

    private func addRoster() {
        fs.addFile(
            rosterURL,
            json: [
                [
                    "session_id": sessionID,
                    "pid": pid,
                    "cwd": cwd,
                    "opened_at": openedAt,
                ]
            ])
    }

    private func addEvents(_ lines: [[String: Any]], modifiedAt: Date? = nil) {
        fs.addJSONL(eventsURL(), lines: lines, modifiedAt: modifiedAt)
    }

    private func source() -> GrokLocalSource {
        GrokLocalSource(
            home: home,
            fileSystem: fs.system,
            processStartTime: FakeProcessStartTime(startTimes: [pid: startTimeMicros]))
    }

    private func scanSession() throws -> ObservedSession {
        addRoster()
        let result = source().scan(now: now)
        return try XCTUnwrap(result.sessions.first)
    }

    /// Same parse the source uses, so a phase timestamp can be asserted against
    /// the very line that produced it instead of a hand-computed epoch.
    private func iso(_ value: String) throws -> Date {
        try XCTUnwrap(TranscriptTail.timestamp(value))
    }

    func testPercentEncodedCwdMatchesGrokLayout() {
        XCTAssertEqual(
            GrokLocalSource.percentEncodedCwd(cwd),
            "%2FUsers%2Ftester%2FProjects%2FExample")
        let url = GrokLocalSource.eventsURL(home: home, cwd: cwd, sessionID: sessionID)
        XCTAssertTrue(url.path.contains("%2FUsers%2Ftester%2FProjects%2FExample"))
        XCTAssertTrue(url.path.hasSuffix("/\(sessionID)/events.jsonl"))
    }

    func testGrokEventsStreamingMapsToModelCallInFlight() throws {
        addEvents([
            ["ts": "2026-08-03T10:00:00.000Z", "type": "turn_started", "turn_number": 0],
            ["ts": "2026-08-03T10:00:01.000Z", "type": "phase_changed", "phase": "waiting_for_model"],
            ["ts": "2026-08-03T10:00:02.000Z", "type": "phase_changed", "phase": "streaming_text"],
        ])
        let session = try scanSession()
        XCTAssertEqual(session.phase, .modelCallInFlight)
        XCTAssertNotEqual(session.basis, .rosterOnly)
        XCTAssertEqual(session.basis, .structural)
        XCTAssertNotNil(session.transcriptSize)
        XCTAssertNotNil(session.transcriptAdvancedAt)
        XCTAssertEqual(
            session.phaseAt,
            GrokLocalSource.parseOpenedAt("2026-08-03T10:00:02.000Z"))
    }

    func testGrokEventsStreamingReasoningMapsToModelCallInFlight() throws {
        addEvents([
            ["ts": "2026-08-03T10:00:00.000Z", "type": "phase_changed", "phase": "streaming_reasoning"]
        ])
        let session = try scanSession()
        XCTAssertEqual(session.phase, .modelCallInFlight)
        XCTAssertEqual(session.basis, .structural)
    }

    func testGrokEventsTurnEndedMapsToTurnFinished() throws {
        addEvents([
            ["ts": "2026-08-03T10:00:00.000Z", "type": "turn_started", "turn_number": 0],
            ["ts": "2026-08-03T10:00:01.000Z", "type": "phase_changed", "phase": "waiting_for_model"],
            ["ts": "2026-08-03T10:00:02.000Z", "type": "phase_changed", "phase": "streaming_text"],
            ["ts": "2026-08-03T10:00:10.000Z", "type": "turn_ended"],
        ])
        let session = try scanSession()
        XCTAssertEqual(session.phase, .turnFinished)
        XCTAssertEqual(session.basis, .structural)
        XCTAssertEqual(
            session.phaseAt,
            GrokLocalSource.parseOpenedAt("2026-08-03T10:00:10.000Z"))
    }

    func testGrokEventsToolExecutionMapsToToolRunning() throws {
        addEvents([
            ["ts": "2026-08-03T10:00:00.000Z", "type": "phase_changed", "phase": "tool_execution"]
        ])
        let session = try scanSession()
        XCTAssertEqual(session.phase, .toolRunning)
        XCTAssertEqual(session.basis, .structural)
    }

    func testGrokEventsToolStartedWithoutCompletedMapsToToolRunning() throws {
        addEvents([
            ["ts": "2026-08-03T10:00:00.000Z", "type": "tool_started"]
        ])
        let session = try scanSession()
        XCTAssertEqual(session.phase, .toolRunning)
        XCTAssertEqual(session.basis, .structural)
    }

    func testGrokEventsToolCompletedMapsToModelCallInFlight() throws {
        addEvents([
            ["ts": "2026-08-03T10:00:00.000Z", "type": "tool_started"],
            ["ts": "2026-08-03T10:00:01.000Z", "type": "tool_completed"],
        ])
        let session = try scanSession()
        XCTAssertEqual(session.phase, .modelCallInFlight)
        XCTAssertEqual(session.basis, .structural)
    }

    func testGrokEventsTurnStartedMapsToUserTurnStarted() throws {
        addEvents([
            ["ts": "2026-08-03T10:00:00.000Z", "type": "turn_started", "turn_number": 0]
        ])
        let session = try scanSession()
        XCTAssertEqual(session.phase, .userTurnStarted)
        XCTAssertEqual(session.basis, .structural)
    }

    func testGrokEventsFirstTokenAndLoopStartedMapToModelCallInFlight() throws {
        addEvents([
            ["ts": "2026-08-03T10:00:00.000Z", "type": "first_token"]
        ])
        XCTAssertEqual(try scanSession().phase, .modelCallInFlight)

        fs = FakeFileSystem()
        fs.addDirectory(home.appendingPathComponent(".grok"))
        fs.addDirectory(home.appendingPathComponent(".grok/sessions"))
        addEvents([
            ["ts": "2026-08-03T10:00:00.000Z", "type": "loop_started"]
        ])
        XCTAssertEqual(try scanSession().phase, .modelCallInFlight)
    }

    func testMissingEventsFileStaysIndeterminateRosterOnly() throws {
        let session = try scanSession()
        XCTAssertEqual(session.phase, .indeterminate)
        XCTAssertEqual(session.basis, .rosterOnly)
        XCTAssertNil(session.transcriptSize)
        XCTAssertNil(session.transcriptAdvancedAt)
    }

    // The two tests below replace `testPermissionPromptStaysIndeterminate...`
    // and `testPermissionRequestedStaysIndeterminate...`. Those pinned the
    // documented blindness, not a safeguard: a session blocked on a person kept
    // rendering as whatever it was doing before. What protects against painting
    // an auto-approval as a wait is the dwell threshold in LocalSourceScanner,
    // not a refusal to classify the line.

    func testPermissionPromptPhaseAloneKeepsScanning() throws {
        // Measured over the full local corpus: `permission_prompt` fires
        // exactly once per request and always directly above it, so on its own
        // it carries nothing the request does not say better.
        addEvents([
            ["ts": "2026-08-03T10:00:00.000Z", "type": "phase_changed", "phase": "tool_execution"],
            ["ts": "2026-08-03T10:00:01.000Z", "type": "phase_changed", "phase": "permission_prompt"],
        ])
        let session = try scanSession()
        XCTAssertEqual(session.phase, .toolRunning)
        XCTAssertEqual(session.basis, .structural)
    }

    func testUnresolvedPermissionRequestBecomesAwaitingPhase() throws {
        addEvents([
            ["ts": "2026-08-03T10:00:00.000Z", "type": "phase_changed", "phase": "streaming_text"],
            ["ts": "2026-08-03T10:00:01.000Z", "type": "phase_changed", "phase": "permission_prompt"],
            ["ts": "2026-08-03T10:00:01.500Z", "type": "permission_requested"],
        ])
        let session = try scanSession()
        XCTAssertEqual(session.phase, .awaitingUserPermission)
        // Waiting is not working: the beacon must not read as busy.
        XCTAssertFalse(session.phase.isActive)
        XCTAssertEqual(session.basis, .structural)
        // Stamped with the request, so the dwell clock starts when the prompt
        // appeared and not when this scan happened to run.
        XCTAssertEqual(session.phaseAt, try iso("2026-08-03T10:00:01.500Z"))
    }

    func testResolvedPermissionPairIsSkippedAndOlderPhaseWins() throws {
        // The full four-line shape Grok writes around every approval.
        addEvents([
            ["ts": "2026-08-03T10:00:00.000Z", "type": "phase_changed", "phase": "permission_prompt"],
            ["ts": "2026-08-03T10:00:00.100Z", "type": "permission_requested"],
            ["ts": "2026-08-03T10:00:00.100Z", "type": "permission_resolved", "decision": "allow"],
            ["ts": "2026-08-03T10:00:00.200Z", "type": "phase_changed", "phase": "tool_execution"],
        ])
        let session = try scanSession()
        XCTAssertEqual(session.phase, .toolRunning)
    }

    func testResolvedPermissionAsLastLineDoesNotResurrectTheRequest() throws {
        // A resolution can be the newest line before the next phase is written.
        addEvents([
            ["ts": "2026-08-03T10:00:00.000Z", "type": "phase_changed", "phase": "streaming_text"],
            ["ts": "2026-08-03T10:00:01.000Z", "type": "permission_requested"],
            ["ts": "2026-08-03T10:00:01.100Z", "type": "permission_resolved", "decision": "allow"],
        ])
        let session = try scanSession()
        XCTAssertEqual(session.phase, .modelCallInFlight)
    }

    func testDeniedPermissionDoesNotReadAsStillWaiting() throws {
        // `cancelled` is the one non-allow decision in the measured corpus. A
        // denial ends the wait just as an approval does.
        addEvents([
            ["ts": "2026-08-03T10:00:00.000Z", "type": "phase_changed", "phase": "tool_execution"],
            ["ts": "2026-08-03T10:00:01.000Z", "type": "permission_requested"],
            [
                "ts": "2026-08-03T10:00:09.000Z", "type": "permission_resolved",
                "decision": "cancelled", "wait_ms": 8000,
            ],
        ])
        let session = try scanSession()
        XCTAssertNotEqual(session.phase, .awaitingUserPermission)
        XCTAssertEqual(session.phase, .toolRunning)
    }

    func testSecondRequestAfterAResolvedOneStillWaits() throws {
        // Only the newest request is unpaired; the older one was answered.
        addEvents([
            ["ts": "2026-08-03T10:00:00.000Z", "type": "permission_requested"],
            ["ts": "2026-08-03T10:00:00.100Z", "type": "permission_resolved", "decision": "allow"],
            ["ts": "2026-08-03T10:00:05.000Z", "type": "permission_requested"],
        ])
        let session = try scanSession()
        XCTAssertEqual(session.phase, .awaitingUserPermission)
        XCTAssertEqual(session.phaseAt, try iso("2026-08-03T10:00:05.000Z"))
    }

    func testPermissionEventsLeakNoToolNameOrDecision() throws {
        addEvents([
            [
                "ts": "2026-08-03T10:00:01.000Z", "type": "permission_requested",
                "tool_name": "SECRET-TOOL", "command": "SECRET-COMMAND",
            ]
        ])
        let session = try scanSession()
        XCTAssertEqual(session.phase, .awaitingUserPermission)
        let dump = String(describing: session)
        XCTAssertFalse(dump.contains("SECRET"))
    }

    func testDecoderIgnoresUnknownPayloadKeysWithoutStoringContent() throws {
        addEvents([
            [
                "ts": "2026-08-03T10:00:02.000Z",
                "type": "phase_changed",
                "phase": "streaming_text",
                "content": "SECRET-USER-PROMPT",
                "message": "SECRET-MESSAGE",
                "text": "SECRET-TEXT",
            ]
        ])
        let session = try scanSession()
        XCTAssertEqual(session.phase, .modelCallInFlight)
        let dump = String(describing: session)
        XCTAssertFalse(dump.contains("SECRET-USER-PROMPT"))
        XCTAssertFalse(dump.contains("SECRET-MESSAGE"))
        XCTAssertFalse(dump.contains("SECRET-TEXT"))
        XCTAssertFalse(dump.contains("SECRET"))
    }

    func testUnchangedEventsFileReportsUnchangedBasis() throws {
        let modified = Date(timeIntervalSince1970: 1_785_499_500)
        addEvents(
            [
                ["ts": "2026-08-03T10:00:02.000Z", "type": "phase_changed", "phase": "streaming_text"]
            ], modifiedAt: modified)
        addRoster()
        let key = SessionKey(provider: "grok", providerSessionID: sessionID)
        let facts = FileFacts(size: fs.system.attributes(eventsURL())!.size, modifiedAt: modified)
        let result = source().scan(now: now, previous: [key.storageKey: facts])
        let session = try XCTUnwrap(result.sessions.first)
        XCTAssertEqual(session.basis, .unchanged)
        XCTAssertEqual(session.phase, .indeterminate)
        XCTAssertEqual(session.transcriptAdvancedAt, modified)
    }

    /// Grok and Claude share `TranscriptTail.scan`, so the bounds are proven
    /// once and apply to both. This is the second caller's spot check: a window
    /// cut mid-file must drop its leading fragment rather than mistake it for a
    /// line, and a request inside that fragment must not be believed.
    func testGrokDropsAFragmentAtTheStartOfACutWindow() {
        let fragment = "sion_requested\"}\n"
        let complete = "{\"ts\":\"2026-08-03T10:00:00.000Z\",\"type\":\"turn_ended\"}\n"
        let outcome = GrokLocalSource.classify(
            tail: Data((fragment + complete).utf8), startsAtFileStart: false)
        XCTAssertEqual(outcome.signal?.phase, .turnFinished)
        XCTAssertEqual(outcome.linesScanned, 1)
    }

    func testEventsExistButUnclassifiableUsesGrowthOnly() throws {
        addEvents([
            ["ts": "2026-08-03T10:00:00.000Z", "type": "some_future_noise"]
        ])
        let session = try scanSession()
        XCTAssertEqual(session.phase, .indeterminate)
        XCTAssertEqual(session.basis, .growthOnly)
        XCTAssertNotNil(session.transcriptSize)
    }
}
