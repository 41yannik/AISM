import XCTest
@testable import SessionSourceKit

final class CodexSessionLabelReaderTests: XCTestCase {

    private let idHit = "019c621e-085f-7b53-b862-cf6d71c854bd"
    private let idOther = "019c65d9-7f87-7753-bf15-0c717c64a9e1"
    private let idMiss = "00000000-0000-0000-0000-000000000000"
    private let threadName = "Analysiere repositorystruktur"
    private let otherName = "Push aktuellen Code zum Remote"

    // MARK: Index + exact join

    func testIndex_buildsIdToThreadNameMap() {
        let data = jsonl([
            ["id": idHit, "thread_name": threadName, "updated_at": "2026-03-14T23:15:56Z"],
            ["id": idOther, "thread_name": otherName, "updated_at": "2026-03-14T23:16:00Z"],
        ])
        let map = CodexSessionLabelReader.index(from: data)
        XCTAssertEqual(map.count, 2)
        XCTAssertEqual(map[idHit], threadName)
        XCTAssertEqual(map[idOther], otherName)
    }

    func testLabel_exactJoinHit() {
        let map = [idHit: threadName, idOther: otherName]
        let label = CodexSessionLabelReader.label(sessionID: idHit, in: map)
        let unwrapped = try! XCTUnwrap(label)
        XCTAssertEqual(unwrapped.text, threadName)
        XCTAssertEqual(unwrapped.source, .codexThreadName)
    }

    func testLabel_exactJoinMissReturnsNil() {
        // Documented: no fuzzy join against rollout UUIDs or partial ids.
        let map = [idHit: threadName]
        XCTAssertNil(CodexSessionLabelReader.label(sessionID: idMiss, in: map))
        XCTAssertNil(CodexSessionLabelReader.label(sessionID: "", in: map))
        // Prefix / substring of a real id must not match.
        XCTAssertNil(
            CodexSessionLabelReader.label(
                sessionID: String(idHit.prefix(8)), in: map))
    }

    func testLabel_rejectsOverLongThreadName() {
        let long = String(repeating: "x", count: SessionDisplayLabelSanitizer.maxLength + 1)
        let map = [idHit: long]
        XCTAssertNil(CodexSessionLabelReader.label(sessionID: idHit, in: map))
    }

    func testLabel_rejectsUnsanitaryThreadName() {
        XCTAssertNil(
            CodexSessionLabelReader.label(
                sessionID: idHit, in: [idHit: "a\nb"]))
        XCTAssertNil(
            CodexSessionLabelReader.label(
                sessionID: idHit, in: [idHit: "   "]))
    }

    func testLabel_trimsThreadName() {
        let map = [idHit: "  Hello Thread  "]
        XCTAssertEqual(
            CodexSessionLabelReader.label(sessionID: idHit, in: map)?.text,
            "Hello Thread")
    }

    func testIndex_skipsRowsWithoutIdOrThreadName() {
        let data = jsonl([
            ["thread_name": "orphan"],
            ["id": idHit],
            ["id": "", "thread_name": "empty-id"],
            ["id": idOther, "thread_name": otherName],
        ])
        let map = CodexSessionLabelReader.index(from: data)
        XCTAssertEqual(map, [idOther: otherName])
    }

    func testIndex_laterLineWinsForSameId() {
        let data = jsonl([
            ["id": idHit, "thread_name": "First name"],
            ["id": idHit, "thread_name": "Updated name"],
        ])
        let map = CodexSessionLabelReader.index(from: data)
        XCTAssertEqual(map[idHit], "Updated name")
    }

    func testLabel_propagatesObservedAt() {
        let at = Date(timeIntervalSince1970: 1_700_000_000)
        let label = CodexSessionLabelReader.label(
            sessionID: idHit, in: [idHit: threadName], observedAt: at)
        XCTAssertEqual(label?.observedAt, at)
    }

    // MARK: FileSystem path

    func testRead_fromIndexURLViaFileSystem_hitAndMiss() {
        let fs = FakeFileSystem()
        let url = URL(fileURLWithPath: "/tmp/codex-label-test/session_index.jsonl")
        fs.addJSONL(
            url,
            lines: [
                ["id": idHit, "thread_name": threadName, "updated_at": "2026-03-14T23:15:56Z"],
                ["id": idOther, "thread_name": otherName],
            ])
        let hit = CodexSessionLabelReader.read(
            sessionID: idHit, indexURL: url, fileSystem: fs.system)
        let unwrapped = try! XCTUnwrap(hit)
        XCTAssertEqual(unwrapped.text, threadName)
        XCTAssertEqual(unwrapped.source, .codexThreadName)
        XCTAssertEqual(unwrapped.observedAt, fs.defaultModified)

        XCTAssertNil(
            CodexSessionLabelReader.read(
                sessionID: idMiss, indexURL: url, fileSystem: fs.system))
        XCTAssertGreaterThan(fs.readCalls, 0)
    }

    func testIndex_missingFileReturnsEmptyMap() {
        let fs = FakeFileSystem()
        let url = URL(fileURLWithPath: "/tmp/codex-label-test/missing.jsonl")
        XCTAssertEqual(CodexSessionLabelReader.index(from: url, fileSystem: fs.system), [:])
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
}
