import XCTest
@testable import SessionSourceKit

final class KimiSessionLabelReaderTests: XCTestCase {

    func testIndexMapsSessionIDToSessionDir() {
        let data = Data(
            """
            {"sessionId":"a","sessionDir":"/kimi/sessions/wd/a"}
            {"sessionId":"b","sessionDir":"/kimi/sessions/wd/b"}
            """.utf8)
        XCTAssertEqual(
            KimiSessionLabelReader.index(from: data),
            ["a": "/kimi/sessions/wd/a", "b": "/kimi/sessions/wd/b"])
    }

    /// `title` is the first prompt when `isCustomTitle` is false; it must never
    /// become a chat label. Only a user-set custom title is safe.
    func testLabelOnlyForUserSetTitle() {
        let fs = FakeFileSystem()
        fs.addFile(
            URL(fileURLWithPath: "/kimi/sessions/wd/a/state.json"),
            json: ["title": "Custom", "isCustomTitle": true, "lastPrompt": "LEAK-PROMPT"])
        let label = KimiSessionLabelReader.label(
            sessionID: "a",
            in: ["a": "/kimi/sessions/wd/a"],
            fileSystem: fs.system)
        XCTAssertEqual(label?.text, "Custom")
        XCTAssertEqual(label?.source, .kimiCustomTitle)
    }

    func testAutoTitleAndLastPromptAreNeverExposed() {
        let fs = FakeFileSystem()
        fs.addFile(
            URL(fileURLWithPath: "/kimi/sessions/wd/a/state.json"),
            json: ["title": "LEAK-FIRST-PROMPT", "isCustomTitle": false, "lastPrompt": "LEAK-PROMPT"])
        let label = KimiSessionLabelReader.label(
            sessionID: "a",
            in: ["a": "/kimi/sessions/wd/a"],
            fileSystem: fs.system)
        XCTAssertNil(label)
    }

    func testMissingStateOrSessionDirIsNil() {
        let fs = FakeFileSystem()
        XCTAssertNil(
            KimiSessionLabelReader.label(
                sessionID: "a", in: [:], fileSystem: fs.system))
        fs.addFile(
            URL(fileURLWithPath: "/kimi/sessions/wd/a/state.json"),
            json: ["title": "X", "isCustomTitle": true])
        XCTAssertNil(
            KimiSessionLabelReader.label(
                sessionID: "missing", in: ["a": "/kimi/sessions/wd/a"], fileSystem: fs.system))
    }
}
