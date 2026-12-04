import XCTest
@testable import SessionSourceKit

/// The appended-bytes primitive is the only way usage extraction reads
/// transcripts — the full-read primitive deliberately does not exist. These
/// tests pin its semantics: offsets are continuation points, "nothing new"
/// and "gone" stay distinct, and rotation fails closed.
final class ReadAppendedTests: XCTestCase {

    private let fileURL = URL(fileURLWithPath: "/fake/home/.claude/projects/-repo/s1.jsonl")

    private func makeFileSystem(lines: [String]) -> (FakeFileSystem, LocalFileSystem) {
        let fs = FakeFileSystem()
        let data = Data(lines.joined(separator: "\n").utf8)
        fs.addFile(fileURL, data)
        return (fs, fs.system)
    }

    func testReadsFromOffset() {
        let (_, system) = makeFileSystem(lines: ["line-one", "line-two"])
        let result = system.readAppended(fileURL, 9, 1024)
        XCTAssertEqual(result.map { String(decoding: $0.data, as: UTF8.self) }, "line-two")
        XCTAssertEqual(result?.offset, 17)
    }

    func testReadsFromStartWhenOffsetIsZero() {
        let (_, system) = makeFileSystem(lines: ["abc"])
        let result = system.readAppended(fileURL, 0, 1024)
        XCTAssertEqual(result.map { String(decoding: $0.data, as: UTF8.self) }, "abc")
        XCTAssertEqual(result?.offset, 3)
    }

    func testCapsAtMaxBytesAndReportsWhereItStopped() {
        let (_, system) = makeFileSystem(lines: ["0123456789"])
        let result = system.readAppended(fileURL, 0, 4)
        XCTAssertEqual(result.map { String(decoding: $0.data, as: UTF8.self) }, "0123")
        XCTAssertEqual(result?.offset, 4)
        // The continuation picks up exactly where the capped read stopped.
        let next = system.readAppended(fileURL, result!.offset, 1024)
        XCTAssertEqual(next.map { String(decoding: $0.data, as: UTF8.self) }, "456789")
        XCTAssertEqual(next?.offset, 10)
    }

    func testOffsetAtFileSizeMeansNothingNew() {
        let (_, system) = makeFileSystem(lines: ["abc"])
        let result = system.readAppended(fileURL, 3, 1024)
        XCTAssertNotNil(result)
        XCTAssertEqual(result?.data, Data())
        XCTAssertEqual(result?.offset, 3)
    }

    func testOffsetBeyondSizeMeansRotationAndFailsClosed() {
        let (fs, system) = makeFileSystem(lines: ["abc"])
        XCTAssertNil(system.readAppended(fileURL, 4, 1024))
        // The live contract: after rotation the caller resets its offset to
        // the new size; reading from there yields "nothing new", not nil.
        fs.addFile(fileURL, Data("z".utf8))
        let result = system.readAppended(fileURL, 1, 1024)
        XCTAssertNotNil(result)
        XCTAssertEqual(result?.data, Data())
    }

    func testMissingFileIsNil() {
        let fs = FakeFileSystem()
        XCTAssertNil(fs.system.readAppended(fileURL, 0, 1024))
    }

    func testZeroBudgetIsNil() {
        let (_, system) = makeFileSystem(lines: ["abc"])
        XCTAssertNil(system.readAppended(fileURL, 0, 0))
    }
}
