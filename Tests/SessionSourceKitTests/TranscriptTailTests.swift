import XCTest
@testable import SessionSourceKit

/// Every case here mirrors a line shape measured in real Claude Code
/// transcripts (assistant 2313, user 1448, attachment 428, last-prompt 388,
/// ai-title 301, queue-operation 134, file-history-delta 107, system 88;
/// stop reasons tool_use 2256, end_turn 55, stop_sequence 2).
final class TranscriptTailTests: XCTestCase {

    let stamp = "2026-07-26T13:52:34.661Z"
    var stampDate: Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: stamp)!
    }

    private func tail(_ objects: [[String: Any]], startsAtFileStart: Bool = true) -> Data {
        var data = Data()
        for object in objects {
            data.append(try! JSONSerialization.data(withJSONObject: object))
            data.append(0x0A)
        }
        return data
    }

    private func classify(_ objects: [[String: Any]], startsAtFileStart: Bool = true)
        -> TranscriptTail.Outcome
    {
        TranscriptTail.classify(tail: tail(objects), startsAtFileStart: startsAtFileStart)
    }

    private func assistant(stopReason: String?, blocks: [String] = ["text"]) -> [String: Any] {
        var message: [String: Any] = [
            "role": "assistant",
            "content": blocks.map { ["type": $0, "text": "SECRET-ASSISTANT-TEXT"] },
        ]
        if let stopReason { message["stop_reason"] = stopReason }
        return ["type": "assistant", "timestamp": stamp, "isSidechain": false, "message": message]
    }

    private func user(blocks: [String]) -> [String: Any] {
        [
            "type": "user", "timestamp": stamp, "isSidechain": false,
            "message": [
                "role": "user",
                "content": blocks.map { ["type": $0, "text": "SECRET-USER-TEXT"] },
            ],
        ]
    }

    // MARK: Classification table

    func testAssistantWithToolUseStopReasonIsToolRunning() {
        let outcome = classify([assistant(stopReason: "tool_use", blocks: ["tool_use"])])
        XCTAssertEqual(outcome.signal?.phase, .toolRunning)
        XCTAssertEqual(outcome.signal?.at, stampDate)
        XCTAssertEqual(outcome.signal?.shape, .toolUse)
    }

    func testOnlyTheExactInterruptionMarkerIsAnInterruption() {
        func line(_ content: Any) -> [String: Any] {
            [
                "type": "user", "timestamp": stamp, "isSidechain": false,
                "message": ["role": "user", "content": content],
            ]
        }
        func text(_ value: String) -> [String: Any] { ["type": "text", "text": value] }
        let running = assistant(stopReason: "tool_use", blocks: ["tool_use"])
        for marker in [
            "[Request interrupted by user]", "[Request interrupted by user for tool use]",
        ] {
            XCTAssertEqual(classify([running, line([text(marker)])]).signal?.phase, .interrupted)
        }
        let marker = "[Request interrupted by user]"
        for content: Any in [
            [text(marker + " please")], [text("x " + marker)], [text(marker), text(marker)], marker,
            [["type": "tool_result", "text": marker]],
        ] as [Any] {
            XCTAssertNotEqual(classify([running, line(content)]).signal?.phase, .interrupted)
        }
    }

    func testAssistantWithEndTurnIsFinished() {
        XCTAssertEqual(classify([assistant(stopReason: "end_turn")]).signal?.phase, .turnFinished)
        XCTAssertEqual(
            classify([assistant(stopReason: "stop_sequence")]).signal?.phase,
            .turnFinished)
        XCTAssertEqual(
            classify([assistant(stopReason: "max_tokens")]).signal?.phase,
            .sessionLimitReached)
    }

    func testAssistantWithoutOrWithUnknownStopReasonIsIndeterminate() {
        XCTAssertNil(classify([assistant(stopReason: nil)]).signal)
        XCTAssertNil(classify([assistant(stopReason: "something_new")]).signal)
    }

    func testUserWithToolResultMeansTheModelCallIsInFlight() {
        let outcome = classify([user(blocks: ["tool_result"])])
        XCTAssertEqual(outcome.signal?.phase, .modelCallInFlight)
        XCTAssertEqual(outcome.signal?.shape, .toolResult)
    }

    func testUserWithTextStartsATurn() {
        XCTAssertEqual(classify([user(blocks: ["text"])]).signal?.phase, .userTurnStarted)
        XCTAssertEqual(classify([user(blocks: ["image", "text"])]).signal?.phase, .userTurnStarted)
    }

    func testUserWithPlainStringContentStartsATurn() {
        let line: [String: Any] = [
            "type": "user", "timestamp": stamp,
            "message": ["role": "user", "content": "SECRET"],
        ]
        let outcome = classify([line])
        XCTAssertEqual(outcome.signal?.phase, .userTurnStarted)
        XCTAssertEqual(outcome.signal?.shape, .text)
    }

    func testNonSemanticLineTypesAreSkippedAndTheOlderSemanticLineWins() {
        let noise = [
            "attachment", "ai-title", "queue-operation", "file-history-delta",
            "file-history-snapshot", "system", "mode", "permission-mode",
            "bridge-session", "pr-link", "last-prompt", "something-future",
        ]
        var objects: [[String: Any]] = [assistant(stopReason: "tool_use", blocks: ["tool_use"])]
        objects += noise.map { ["type": $0, "timestamp": stamp] }
        XCTAssertEqual(classify(objects).signal?.phase, .toolRunning)
    }

    /// The permission wait is Grok's alone. Claude announces a pending approval
    /// through a hook with exact confidence, and its transcript has no line
    /// that means "waiting for a person", so this classifier must never invent
    /// one from a type that merely contains the word.
    func testClaudeTranscriptNeverProducesAPermissionWait() {
        let objects: [[String: Any]] = [
            assistant(stopReason: "tool_use", blocks: ["tool_use"]),
            ["type": "permission-mode", "timestamp": stamp],
            ["type": "permission_requested", "timestamp": stamp],
        ]
        XCTAssertNotEqual(classify(objects).signal?.phase, .awaitingUserPermission)
        XCTAssertEqual(classify(objects).signal?.phase, .toolRunning)
    }

    func testNewestSemanticLineWins() {
        let objects = [
            assistant(stopReason: "tool_use", blocks: ["tool_use"]),
            assistant(stopReason: "end_turn"),
        ]
        XCTAssertEqual(classify(objects).signal?.phase, .turnFinished)
    }

    // MARK: Boundaries

    /// Sub-agent traffic belongs to its own transcript; attributing it to the
    /// parent would make an idle parent look busy.
    func testSidechainLinesAreIgnored() {
        var sidechain = assistant(stopReason: "tool_use", blocks: ["tool_use"])
        sidechain["isSidechain"] = true
        let objects = [assistant(stopReason: "end_turn"), sidechain]
        XCTAssertEqual(classify(objects).signal?.phase, .turnFinished)
    }

    func testOversizedLineIsCountedNotParsed() {
        let huge: [String: Any] = [
            "type": "user", "timestamp": stamp,
            "message": [
                "role": "user",
                "content": [
                    [
                        "type": "tool_result",
                        "text": String(repeating: "x", count: 4000),
                    ]
                ],
            ],
        ]
        let outcome = TranscriptTail.classify(
            tail: tail([assistant(stopReason: "end_turn"), huge]), startsAtFileStart: true,
            window: TranscriptTail.Window(maxLineBytes: 500))
        XCTAssertEqual(outcome.linesTooLarge, 1)
        XCTAssertEqual(outcome.signal?.phase, .turnFinished)
    }

    /// A tail window cut mid-file starts inside a line, which is not JSON.
    func testPartialLeadingFragmentIsDropped() {
        var data = Data("this-is-half-a-line\n".utf8)
        data.append(tail([assistant(stopReason: "end_turn")]))
        let outcome = TranscriptTail.classify(tail: data, startsAtFileStart: false)
        XCTAssertEqual(outcome.signal?.phase, .turnFinished)
        XCTAssertEqual(outcome.linesUnparsable, 0)
    }

    /// A file being appended to right now can end mid-line.
    func testTrailingIncompleteLineIsDropped() {
        var data = tail([assistant(stopReason: "end_turn")])
        data.append(Data(#"{"type":"assistant","stop_re"#.utf8))
        let outcome = TranscriptTail.classify(tail: data, startsAtFileStart: true)
        XCTAssertEqual(outcome.signal?.phase, .turnFinished)
        XCTAssertEqual(outcome.linesUnparsable, 0)
    }

    func testEmptyAndUnparsableInput() {
        XCTAssertNil(TranscriptTail.classify(tail: Data(), startsAtFileStart: true).signal)
        let broken = Data("not json\nalso not json\n".utf8)
        let outcome = TranscriptTail.classify(tail: broken, startsAtFileStart: true)
        XCTAssertNil(outcome.signal)
        XCTAssertEqual(outcome.linesUnparsable, 2)
    }

    func testLineWithoutTimestampProducesNoSignal() {
        let line: [String: Any] = [
            "type": "assistant",
            "message": ["role": "assistant", "stop_reason": "end_turn"],
        ]
        XCTAssertNil(classify([line]).signal)
    }

    func testScanIsBoundedByMaxLinesScanned() {
        var objects: [[String: Any]] = [assistant(stopReason: "end_turn")]
        objects += (0..<50).map { _ in ["type": "attachment", "timestamp": stamp] }
        let outcome = TranscriptTail.classify(
            tail: tail(objects), startsAtFileStart: true,
            window: TranscriptTail.Window(maxLinesScanned: 10))
        XCTAssertNil(outcome.signal, "the semantic line is beyond the scan bound")
        XCTAssertEqual(outcome.linesScanned, 10)
    }

    // MARK: The privacy invariant

    /// The return type cannot express text, so no parser mistake can leak it.
    /// This checks the property rather than trusting the type.
    func testNoInputTextEverReachesTheOutcome() {
        let objects = [
            user(blocks: ["tool_result"]),
            assistant(stopReason: "tool_use", blocks: ["tool_use"]),
        ]
        let outcome = classify(objects)
        let rendered = String(describing: outcome)
        XCTAssertFalse(rendered.contains("SECRET"))
        XCTAssertFalse(rendered.contains("SECRET-USER-TEXT"))
        XCTAssertFalse(rendered.contains("SECRET-ASSISTANT-TEXT"))
    }

    /// P1.6: when bounded against `now`, timestamps beyond `QuotaClock.futureTolerance`
    /// are dropped, and minor positive skew is clamped to `now`.
    func testBoundedClassifyDropsFarFutureStampsAndClampsSmallSkew() {
        let now = stampDate
        let formatter = ISO8601DateFormatter()
        let farFuture = formatter.string(from: now.addingTimeInterval(3_600))
        let slightSkew = formatter.string(from: now.addingTimeInterval(30))

        var futureLine = assistant(stopReason: "tool_use", blocks: ["tool_use"])
        futureLine["timestamp"] = farFuture
        let dropped = TranscriptTail.classify(
            tail: tail([assistant(stopReason: "end_turn"), futureLine]),
            startsAtFileStart: true,
            now: now)
        XCTAssertEqual(dropped.signal?.phase, .turnFinished)
        XCTAssertEqual(dropped.signal?.at, now)

        var skewedLine = assistant(stopReason: "tool_use", blocks: ["tool_use"])
        skewedLine["timestamp"] = slightSkew
        let clamped = TranscriptTail.classify(
            tail: tail([skewedLine]),
            startsAtFileStart: true,
            now: now)
        XCTAssertEqual(clamped.signal?.phase, .toolRunning)
        XCTAssertEqual(clamped.signal?.at, now)
    }
}
