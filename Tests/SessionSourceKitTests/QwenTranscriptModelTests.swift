import XCTest
import DomainCore
@testable import SessionSourceKit

/// B3: Qwen Code writes a top-level `model` on every assistant record. The
/// local source takes it from the NEWEST assistant record only, normalizes it,
/// and never reads the message parts that carry prompt and answer text.
final class QwenTranscriptModelTests: XCTestCase {

    let home = URL(fileURLWithPath: "/fake/home")
    let now = Date(timeIntervalSince1970: 3_000_000)
    var fs: FakeFileSystem!

    override func setUp() {
        fs = FakeFileSystem()
        fs.addDirectory(home.appendingPathComponent(".qwen/projects"))
        fs.addDirectory(home.appendingPathComponent(".qwen/projects/wd_x/chats"))
    }

    private var transcriptURL: URL {
        home.appendingPathComponent(".qwen/projects/wd_x/chats/session_abc.jsonl")
    }

    private func source() -> QwenCodeLocalSource {
        QwenCodeLocalSource(
            home: home, fileSystem: fs.system,
            processStartTime: FakeProcessStartTime(startTimes: [:]),
            processLocator: FakeRosterProcessLocator(startTimes: [:]))
    }

    private func assistant(_ model: Any?, at: String = "2026-10-08T10:01:00.000Z")
        -> [String: Any]
    {
        var line: [String: Any] = [
            "type": "assistant", "timestamp": at, "cwd": "/p",
            "message": ["role": "model", "parts": [["text": "SENSITIVE-ANSWER deepseek-v4-flash"]]],
        ]
        if let model { line["model"] = model }
        return line
    }

    private func user(at: String) -> [String: Any] {
        [
            "type": "user", "timestamp": at, "cwd": "/p",
            "message": ["role": "user", "parts": [["text": "SENSITIVE-PROMPT use qwen3.8-max"]]],
        ]
    }

    private func classify(_ lines: [[String: Any]]) -> QwenCodeLocalSource.QwenOutcome {
        let data =
            lines
            .map { String(decoding: try! JSONSerialization.data(withJSONObject: $0), as: UTF8.self) }
            .joined(separator: "\n") + "\n"
        return QwenCodeLocalSource.classify(tail: Data(data.utf8), startsAtFileStart: true)
    }

    private let deepSeekPro = ModelIdentity(vendorID: "deepseek", modelID: "deepseek-v4-pro")
    private let qwenMax = ModelIdentity(vendorID: "alibaba", modelID: "qwen3.8-max")

    func testNewestAssistantRecordNamesTheModel() {
        let outcome = classify([
            assistant("qwen3.8-max", at: "2026-10-08T10:00:00.000Z"),
            user(at: "2026-10-08T10:00:30.000Z"),
            assistant("deepseek-v4-pro", at: "2026-10-08T10:01:00.000Z"),
        ])
        XCTAssertEqual(outcome.modelIdentity, deepSeekPro)
        XCTAssertEqual(outcome.signal?.phase, .turnFinished)
    }

    /// The phase stops at the newer user line; the model still comes from the
    /// assistant record behind it.
    func testModelIsFoundBehindANewerUserRecord() {
        let outcome = classify([
            assistant("qwen3.8-max", at: "2026-10-08T10:00:00.000Z"),
            user(at: "2026-10-08T10:00:30.000Z"),
        ])
        XCTAssertEqual(outcome.signal?.phase, .userTurnStarted)
        XCTAssertEqual(outcome.modelIdentity, qwenMax)
    }

    /// Only the newest assistant record counts. When it has no usable model,
    /// an older record's model is stale and is not borrowed.
    func testRejectedOrMissingNewestModelStaysAbsent() {
        for bad: Any? in [
            nil, "mystery-model-1", 42, "deepseek v4 (pro)",
            String(repeating: "deepseek-", count: 10),
        ] {
            let outcome = classify([
                assistant("qwen3.8-max", at: "2026-10-08T10:00:00.000Z"),
                assistant(bad, at: "2026-10-08T10:01:00.000Z"),
            ])
            XCTAssertNil(outcome.modelIdentity, "value: \(String(describing: bad))")
        }
    }

    func testNoAssistantRecordMeansNoModel() {
        XCTAssertNil(classify([user(at: "2026-10-08T10:00:30.000Z")]).modelIdentity)
    }

    /// The model token that sits inside answer or prompt text is never read:
    /// without the structured field the identity is absent.
    func testModelTextInsideMessagePartsIsNeverRead() {
        let outcome = classify([
            assistant(nil, at: "2026-10-08T10:01:00.000Z"),
            user(at: "2026-10-08T10:01:30.000Z"),
        ])
        XCTAssertNil(outcome.modelIdentity)
    }

    func testScanCarriesTheModelOnTheObservedSession() throws {
        fs.addJSONL(
            transcriptURL, lines: [assistant("deepseek-v4-flash")],
            modifiedAt: now.addingTimeInterval(-30))
        let session = try XCTUnwrap(source().scan(now: now).sessions.first)
        XCTAssertEqual(
            session.modelIdentity,
            ModelIdentity(vendorID: "deepseek", modelID: "deepseek-v4-flash"))
    }

    /// An unchanged transcript is not re-read, so it reports no model rather
    /// than a remembered one. Absence leaves the stored identity alone.
    func testUnchangedTranscriptReportsNoModel() throws {
        fs.addJSONL(
            transcriptURL, lines: [assistant("deepseek-v4-pro")],
            modifiedAt: now.addingTimeInterval(-30))
        let first = try XCTUnwrap(source().scan(now: now).sessions.first)
        let facts = try XCTUnwrap(fs.system.attributes(transcriptURL))
        let second = try XCTUnwrap(
            source().scan(now: now, previous: [first.key.storageKey: facts]).sessions.first)
        XCTAssertEqual(second.basis, .unchanged)
        XCTAssertNil(second.modelIdentity)
    }

    func testModelCarriesTheTimestampOfItsAssistantRecord() {
        let outcome = classify([
            assistant("deepseek-v4-pro", at: "2026-10-08T10:01:00.000Z"),
            user(at: "2026-10-08T10:02:00.000Z"),
        ])
        XCTAssertEqual(outcome.modelIdentity, deepSeekPro)
        XCTAssertEqual(
            outcome.modelObservedAt,
            TranscriptTail.timestamp("2026-10-08T10:01:00.000Z"))
    }

    func testAssistantRecordWithoutTimestampYieldsNoModel() {
        var line = assistant("deepseek-v4-pro")
        line["timestamp"] = nil
        XCTAssertNil(classify([line]).modelIdentity)
    }

    // MARK: Scanner hand-off

    private func observed(
        phaseAt: Date, startedAt: Date?, model: ModelIdentity?, modelAt: Date?,
        size: Int64 = 100
    ) -> ObservedSession {
        ObservedSession(
            key: SessionKey(provider: "qwen-code", providerSessionID: "session_abc"),
            pid: nil, processStartTimeMicros: nil, cwd: "/p", workspaceRoot: nil,
            startedAt: startedAt, phase: .turnFinished, phaseAt: phaseAt,
            transcriptAdvancedAt: phaseAt, transcriptSize: size, basis: .structural,
            modelIdentity: model, modelObservedAt: modelAt)
    }

    private func diff(
        _ session: ObservedSession, previous: ObservationLedger = .empty, at: Date
    ) -> LocalSourceScanner.Output {
        LocalSourceScanner.diff(
            previous: previous,
            results: [("qwen-code", ScanResult(sessions: [session], rosterReadable: true))],
            knownKeys: [], endedKeys: [], now: at)
    }

    /// Status events never carry the model. It travels on its own event,
    /// stamped with its assistant record's time, even when a newer user or
    /// tool record set the phase time.
    func testScannerSendsTheModelOnItsOwnEventAtTheRecordTime() throws {
        let modelAt = now.addingTimeInterval(-40)
        let output = diff(
            observed(
                phaseAt: now.addingTimeInterval(-10), startedAt: now.addingTimeInterval(-600),
                model: deepSeekPro, modelAt: modelAt), at: now)
        XCTAssertEqual(
            output.events.map(\.kind), [.localSessionObserved, .localTurnIdle, .metadataOnly])
        XCTAssertNil(output.events[0].observation.modelIdentity)
        XCTAssertNil(output.events[1].observation.modelIdentity)
        let modelEvent = output.events[2]
        XCTAssertEqual(modelEvent.observation.modelIdentity, deepSeekPro)
        XCTAssertEqual(modelEvent.observedAt, modelAt)
        XCTAssertEqual(
            modelEvent.receivedAt, now,
            "received at the scan, so the reducer can judge the delivery lag")
    }

    /// The same assistant record seen by a second scan is not sent again.
    func testAnUnchangedModelFromTheSameRecordIsSentOnce() {
        let modelAt = now.addingTimeInterval(-10)
        let first = diff(
            observed(
                phaseAt: modelAt, startedAt: nil, model: deepSeekPro, modelAt: modelAt), at: now)
        let later = now.addingTimeInterval(5)
        let second = diff(
            observed(
                phaseAt: later, startedAt: nil, model: deepSeekPro, modelAt: modelAt, size: 200),
            previous: first.ledger, at: later.addingTimeInterval(1))
        XCTAssertFalse(second.events.contains { $0.observation.modelIdentity != nil })
    }

    /// A newer assistant record with the same model is sent again, under an
    /// ID derived from that record's time, so a replayed scan stays idempotent.
    func testTheSameModelFromANewerRecordIsSentAgain() throws {
        let first = diff(
            observed(
                phaseAt: now.addingTimeInterval(-10), startedAt: nil,
                model: deepSeekPro, modelAt: now.addingTimeInterval(-10)), at: now)
        let later = now.addingTimeInterval(5)
        let second = diff(
            observed(
                phaseAt: later, startedAt: nil, model: deepSeekPro, modelAt: later, size: 200),
            previous: first.ledger, at: later.addingTimeInterval(1))
        let resent = try XCTUnwrap(second.events.first { $0.observation.modelIdentity != nil })
        XCTAssertEqual(resent.observedAt, later)
        XCTAssertEqual(
            resent.eventID,
            LocalSourceScanner.deterministicID("qwen-code#session_abc", "model", later))
    }

    /// Review 2026-10-08, defect 1: an assistant record from minutes ago
    /// found at app start is not adopted as exact model evidence, also when
    /// newer user or tool records keep the transcript itself recent.
    func testAStaleAssistantRecordIsNotAdoptedAsTheModel() throws {
        let output = diff(
            observed(
                phaseAt: now.addingTimeInterval(-2), startedAt: now.addingTimeInterval(-900),
                model: deepSeekPro, modelAt: now.addingTimeInterval(-300)), at: now)
        XCTAssertTrue(output.events.contains { $0.observation.modelIdentity == deepSeekPro })
        var state = MonitorState.empty
        for event in output.events { state = Reducer.reduce(state, event) }
        let metadata = try XCTUnwrap(state.sessions["qwen-code#session_abc"]?.evidence.metadata)
        XCTAssertNil(metadata.modelIdentity)
        XCTAssertFalse(metadata.modelIdentityConflicted)
    }

    /// Review 2026-10-08, defect 2: local Qwen, then a resumed `SessionStart`
    /// hook confirming Qwen (the hook takes ownership), then a newer local
    /// Qwen record, then a local DeepSeek switch. The newer local record must
    /// reach the reducer so the switch is a same-sensor change, not a sticky
    /// cross-sensor conflict that removes the label.
    func testALocalSwitchAfterAHookConfirmationIsAdopted() throws {
        let key = "qwen-code#session_abc"
        let started = now.addingTimeInterval(-600)
        var state = MonitorState.empty

        let t0 = now
        let scan0 = diff(
            observed(
                phaseAt: t0, startedAt: started, model: qwenMax, modelAt: t0), at: t0.addingTimeInterval(2))
        for event in scan0.events { state = Reducer.reduce(state, event) }
        XCTAssertEqual(state.sessions[key]?.evidence.metadata.modelIdentity, qwenMax)

        let t1 = now.addingTimeInterval(20)
        state = Reducer.reduce(
            state,
            SessionEvent(
                eventID: "hook-start", schemaVersion: 1, source: .hook,
                sensorID: EventSource.hook.defaultSensorID, providerVersion: nil,
                observedAt: t1, receivedAt: t1,
                observation: SessionObservation(
                    key: SessionKey(provider: "qwen-code", providerSessionID: "session_abc"),
                    cwd: "/p", modelIdentity: qwenMax),
                kind: .sessionStart))
        XCTAssertEqual(
            state.sessions[key]?.evidence.metadata.modelIdentityEvidence?.sensor,
            EventSource.hook.defaultSensorID, "the hook now owns the fact")

        let t2 = now.addingTimeInterval(40)
        let scan2 = diff(
            observed(
                phaseAt: t2, startedAt: started, model: qwenMax, modelAt: t2, size: 200),
            previous: scan0.ledger, at: t2.addingTimeInterval(2))
        XCTAssertTrue(
            scan2.events.contains { $0.observation.modelIdentity == qwenMax },
            "a newer local record with the same model is sent again")
        for event in scan2.events { state = Reducer.reduce(state, event) }

        let t3 = now.addingTimeInterval(60)
        let scan3 = diff(
            observed(
                phaseAt: t3, startedAt: started, model: deepSeekPro, modelAt: t3, size: 300),
            previous: scan2.ledger, at: t3.addingTimeInterval(2))
        for event in scan3.events { state = Reducer.reduce(state, event) }

        let metadata = try XCTUnwrap(state.sessions[key]?.evidence.metadata)
        XCTAssertEqual(metadata.modelIdentity, deepSeekPro)
        XCTAssertFalse(metadata.modelIdentityConflicted)
    }

    /// Regression (review 2026-10-08): a fast turn after `/model` finished
    /// between two scans, so both scans saw `.turnFinished` and no status
    /// event fired. The switch must still reach the store, and the reducer
    /// must adopt it instead of keeping the old label.
    func testASwitchAcrossTwoFinishedScansReachesTheReducer() throws {
        let qwenAt = now.addingTimeInterval(-30)
        let first = diff(
            observed(
                phaseAt: qwenAt, startedAt: now.addingTimeInterval(-600),
                model: qwenMax, modelAt: qwenAt), at: qwenAt.addingTimeInterval(2))
        var adopted = MonitorState.empty
        for event in first.events { adopted = Reducer.reduce(adopted, event) }
        XCTAssertEqual(
            adopted.sessions["qwen-code#session_abc"]?.evidence.metadata.modelIdentity,
            qwenMax, "the first scan must adopt Qwen for the switch to mean anything")
        let deepSeekAt = now.addingTimeInterval(5)
        let second = diff(
            observed(
                phaseAt: deepSeekAt, startedAt: now.addingTimeInterval(-600),
                model: deepSeekPro, modelAt: deepSeekAt, size: 300),
            previous: first.ledger, at: now.addingTimeInterval(8))
        XCTAssertFalse(
            second.events.contains { $0.kind == .localTurnIdle },
            "the phase did not change, so no status event fires")

        var state = MonitorState.empty
        for event in first.events + second.events {
            state = Reducer.reduce(state, event)
        }
        let metadata = try XCTUnwrap(state.sessions["qwen-code#session_abc"]?.evidence.metadata)
        XCTAssertEqual(metadata.modelIdentity, deepSeekPro)
        XCTAssertFalse(metadata.modelIdentityConflicted)
    }
}
