import XCTest
@testable import SessionSourceKit

final class GrokSessionLabelReaderTests: XCTestCase {

    private let title = "Letzte Optimierungen Überblick"
    private let secretSummary = "SECRET SESSION SUMMARY NARRATIVE WITH PROMPT DETAILS"

    // MARK: Pure data

    func testRead_generatedTitle_ignoresSessionSummary() {
        let data = summaryJSON(
            generatedTitle: title,
            sessionSummary: secretSummary)
        let label = GrokSessionLabelReader.read(data: data)
        let unwrapped = try! XCTUnwrap(label)
        XCTAssertEqual(unwrapped.text, title)
        XCTAssertEqual(unwrapped.source, .grokGeneratedTitle)
        assertNoSecrets(in: unwrapped)
    }

    func testRead_nilWhenGeneratedTitleMissing() {
        let data = try! JSONSerialization.data(withJSONObject: [
            "session_summary": secretSummary,
            "other": "x",
        ])
        XCTAssertNil(GrokSessionLabelReader.read(data: data))
    }

    func testRead_nilWhenGeneratedTitleEmptyOrUnsanitary() {
        XCTAssertNil(
            GrokSessionLabelReader.read(
                data: summaryJSON(generatedTitle: "   ", sessionSummary: secretSummary)))
        XCTAssertNil(
            GrokSessionLabelReader.read(
                data: summaryJSON(generatedTitle: "a\nb", sessionSummary: secretSummary)))
        let long = String(repeating: "x", count: SessionDisplayLabelSanitizer.maxLength + 1)
        XCTAssertNil(
            GrokSessionLabelReader.read(
                data: summaryJSON(generatedTitle: long, sessionSummary: secretSummary)))
    }

    func testRead_trimsTitle() {
        let data = summaryJSON(
            generatedTitle: "  Hello Chat  ",
            sessionSummary: secretSummary)
        XCTAssertEqual(GrokSessionLabelReader.read(data: data)?.text, "Hello Chat")
    }

    func testRead_propagatesObservedAt() {
        let at = Date(timeIntervalSince1970: 1_700_000_000)
        let data = summaryJSON(generatedTitle: title, sessionSummary: secretSummary)
        let label = GrokSessionLabelReader.read(data: data, observedAt: at)
        XCTAssertEqual(label?.observedAt, at)
    }

    // MARK: FileSystem path

    func testRead_fromSummaryURLViaFileSystem() {
        let fs = FakeFileSystem()
        let url = URL(fileURLWithPath: "/tmp/grok-label-test/session/summary.json")
        fs.addFile(url, summaryJSON(generatedTitle: title, sessionSummary: secretSummary))
        let label = GrokSessionLabelReader.read(summaryURL: url, fileSystem: fs.system)
        let unwrapped = try! XCTUnwrap(label)
        XCTAssertEqual(unwrapped.text, title)
        XCTAssertEqual(unwrapped.source, .grokGeneratedTitle)
        XCTAssertEqual(unwrapped.observedAt, fs.defaultModified)
        assertNoSecrets(in: unwrapped)
        XCTAssertGreaterThan(fs.readCalls, 0)
    }

    func testRead_fromSessionDirectory() {
        let fs = FakeFileSystem()
        let dir = URL(fileURLWithPath: "/tmp/grok-label-test/session-dir")
        let url = dir.appendingPathComponent("summary.json")
        fs.addFile(url, summaryJSON(generatedTitle: title, sessionSummary: secretSummary))
        let label = GrokSessionLabelReader.read(sessionDirectory: dir, fileSystem: fs.system)
        XCTAssertEqual(label?.text, title)
    }

    func testRead_missingFileReturnsNil() {
        let fs = FakeFileSystem()
        let url = URL(fileURLWithPath: "/tmp/grok-label-test/missing/summary.json")
        XCTAssertNil(GrokSessionLabelReader.read(summaryURL: url, fileSystem: fs.system))
    }

    func testSummaryURL_matchesEventsSiblingLayout() {
        let home = URL(fileURLWithPath: "/Users/test")
        let cwd = "/Users/test/Developer/AISM"
        let sessionID = "sess-abc"
        let events = GrokLocalSource.eventsURL(home: home, cwd: cwd, sessionID: sessionID)
        let summary = GrokSessionLabelReader.summaryURL(
            home: home, cwd: cwd, sessionID: sessionID)
        XCTAssertEqual(
            summary.deletingLastPathComponent(),
            events.deletingLastPathComponent())
        XCTAssertEqual(summary.lastPathComponent, "summary.json")
    }

    func testValidatedSummaryURLRejectsUnsafeSessionIDs() {
        let home = URL(fileURLWithPath: "/Users/test")
        let cwd = "/Users/test/Developer/AISM"
        for bad in [".", "..", "../etc", "a/b", "a\\b"] {
            XCTAssertNil(
                GrokSessionLabelReader.validatedSummaryURL(home: home, cwd: cwd, sessionID: bad),
                bad)
        }
        XCTAssertNotNil(
            GrokSessionLabelReader.validatedSummaryURL(home: home, cwd: cwd, sessionID: "sess-abc"))
    }

    // MARK: Helpers

    private func summaryJSON(generatedTitle: String, sessionSummary: String) -> Data {
        try! JSONSerialization.data(withJSONObject: [
            "generated_title": generatedTitle,
            "session_summary": sessionSummary,
            "num_messages": 12,
        ])
    }

    private func assertNoSecrets(in label: SessionDisplayLabel?) {
        guard let label else { return }
        XCTAssertFalse(
            label.text.contains(secretSummary),
            "returned label must not contain session_summary narrative")
        let dump = String(describing: label)
        XCTAssertFalse(dump.contains(secretSummary))
    }
}
