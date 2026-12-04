import XCTest
@testable import SessionSourceKit

final class ClaudeSessionLabelReaderTests: XCTestCase {

    private let secretUser = "SECRET PROMPT"
    private let secretAssistant = "SECRET"
    private let title = "Refactor hover card"

    // MARK: Tail bytes (pure)

    func testRead_lastAITitleFromFixture_ignoresMessageBodies() {
        let tail = jsonl([
            ["type": "user", "message": secretUser],
            ["type": "ai-title", "sessionId": "s1", "aiTitle": title],
            ["type": "assistant", "message": secretAssistant],
        ])
        let label = ClaudeSessionLabelReader.read(tail: tail, startsAtFileStart: true)
        let unwrapped = try! XCTUnwrap(label)
        XCTAssertEqual(unwrapped.text, title)
        XCTAssertEqual(unwrapped.source, .claudeAITitle)
        assertNoSecrets(in: unwrapped)
    }

    func testRead_prefersLastAITitleInTail() {
        let tail = jsonl([
            ["type": "ai-title", "aiTitle": "First title"],
            ["type": "user", "message": secretUser],
            ["type": "ai-title", "aiTitle": "Updated title"],
            ["type": "assistant", "message": secretAssistant],
        ])
        let label = ClaudeSessionLabelReader.read(tail: tail, startsAtFileStart: true)
        XCTAssertEqual(label?.text, "Updated title")
        assertNoSecrets(in: label)
    }

    func testRead_nilWhenNoAITitle() {
        let tail = jsonl([
            ["type": "user", "message": secretUser],
            ["type": "assistant", "message": secretAssistant],
        ])
        XCTAssertNil(ClaudeSessionLabelReader.read(tail: tail, startsAtFileStart: true))
    }

    func testRead_nilWhenAITitleEmptyOrUnsanitary() {
        XCTAssertNil(
            ClaudeSessionLabelReader.read(
                tail: jsonl([["type": "ai-title", "aiTitle": "   "]]),
                startsAtFileStart: true))
        XCTAssertNil(
            ClaudeSessionLabelReader.read(
                tail: jsonl([["type": "ai-title", "aiTitle": "a\nb"]]),
                startsAtFileStart: true))
        let long = String(repeating: "x", count: SessionDisplayLabelSanitizer.maxLength + 1)
        XCTAssertNil(
            ClaudeSessionLabelReader.read(
                tail: jsonl([["type": "ai-title", "aiTitle": long]]),
                startsAtFileStart: true))
    }

    func testRead_skipsAITitleWithoutFieldAndKeepsWalking() {
        let tail = jsonl([
            ["type": "ai-title", "aiTitle": title],
            ["type": "ai-title"],  // no aiTitle — ignore, keep older
            ["type": "user", "message": secretUser],
        ])
        // Newest first: incomplete ai-title is skipped; older valid title is kept.
        XCTAssertEqual(
            ClaudeSessionLabelReader.read(tail: tail, startsAtFileStart: true)?.text,
            title)
    }

    func testRead_trimsTitle() {
        let tail = jsonl([["type": "ai-title", "aiTitle": "  Hello Chat  "]])
        XCTAssertEqual(
            ClaudeSessionLabelReader.read(tail: tail, startsAtFileStart: true)?.text,
            "Hello Chat")
    }

    func testRead_propagatesObservedAt() {
        let at = Date(timeIntervalSince1970: 1_700_000_000)
        let tail = jsonl([["type": "ai-title", "aiTitle": title]])
        let label = ClaudeSessionLabelReader.read(
            tail: tail, startsAtFileStart: true, observedAt: at)
        XCTAssertEqual(label?.observedAt, at)
    }

    // MARK: FileSystem path

    func testRead_fromTranscriptURLViaFileSystem() {
        let fs = FakeFileSystem()
        let url = URL(fileURLWithPath: "/tmp/claude-label-test/session.jsonl")
        fs.addJSONL(
            url,
            lines: [
                ["type": "user", "message": secretUser],
                ["type": "ai-title", "sessionId": "s1", "aiTitle": title],
                ["type": "assistant", "message": secretAssistant],
            ])
        let label = ClaudeSessionLabelReader.read(
            transcriptURL: url,
            fileSystem: fs.system)
        let unwrapped = try! XCTUnwrap(label)
        XCTAssertEqual(unwrapped.text, title)
        XCTAssertEqual(unwrapped.source, .claudeAITitle)
        XCTAssertEqual(unwrapped.observedAt, fs.defaultModified)
        assertNoSecrets(in: unwrapped)
        XCTAssertGreaterThan(fs.readCalls, 0)
    }

    func testRead_missingFileReturnsNil() {
        let fs = FakeFileSystem()
        let url = URL(fileURLWithPath: "/tmp/claude-label-test/missing.jsonl")
        XCTAssertNil(
            ClaudeSessionLabelReader.read(
                transcriptURL: url,
                fileSystem: fs.system))
    }

    // MARK: Helpers

    private func jsonl(_ objects: [[String: Any]]) -> Data {
        var data = Data()
        for object in objects {
            data.append(try! JSONSerialization.data(withJSONObject: object))
            data.append(0x0A)
        }
        return data
    }

    private func assertNoSecrets(in label: SessionDisplayLabel?) {
        guard let label else { return }
        XCTAssertFalse(
            label.text.contains(secretUser),
            "returned label must not contain user message body")
        XCTAssertFalse(
            label.text.contains(secretAssistant),
            "returned label must not contain assistant message body")
        let dump = String(describing: label)
        XCTAssertFalse(dump.contains(secretUser))
        XCTAssertFalse(dump.contains(secretAssistant))
    }
}
