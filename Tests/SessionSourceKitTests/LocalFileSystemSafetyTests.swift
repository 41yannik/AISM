import XCTest
import Darwin
@testable import SessionSourceKit

/// The live reader must never block on, or read from, anything that is not a
/// regular file at the moment it is OPENED: a FIFO swapped in between a stat by
/// path and the open would otherwise hang the scan.
final class LocalFileSystemSafetyTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("aism-fs-safety-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    private func finishesQuickly(_ work: @escaping @Sendable () -> Void) -> Bool {
        let done = expectation(description: "returns")
        DispatchQueue.global().async {
            work(); done.fulfill()
        }
        return XCTWaiter().wait(for: [done], timeout: 3) == .completed
    }

    func testAFifoGivesNoEvidenceAndNeverBlocks() throws {
        let fifo = directory.appendingPathComponent("updates.jsonl")
        XCTAssertEqual(mkfifo(fifo.path, 0o600), 0)
        let live = LocalFileSystem.live
        XCTAssertTrue(
            finishesQuickly {
                XCTAssertNil(live.readFirstLine(fifo, 4_096))
                XCTAssertNil(live.readTail(fifo, 4_096))
                XCTAssertNil(live.readAppended(fifo, 0, 4_096))
                XCTAssertNil(live.readSmallFile(fifo, 4_096))
            }, "a FIFO must be refused, not waited on")
    }

    func testRegularFilesStillReadAndSymlinkedProviderFilesAreRefusedForStreams() throws {
        let file = directory.appendingPathComponent("real.jsonl")
        try Data("one\ntwo\n".utf8).write(to: file)
        let live = LocalFileSystem.live
        XCTAssertEqual(live.readFirstLine(file, 4_096), Data("one".utf8))
        XCTAssertEqual(live.readAppended(file, 4, 4_096)?.data, Data("two\n".utf8))
        XCTAssertEqual(live.readTail(file, 4_096)?.data, Data("one\ntwo\n".utf8))

        let link = directory.appendingPathComponent("link.jsonl")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        XCTAssertNil(live.readTail(link, 4_096), "last-component symlink refused (O_NOFOLLOW)")
        XCTAssertNil(live.readAppended(link, 0, 4_096))
        XCTAssertNil(live.readFirstLine(link, 4_096))
        // Small configuration files keep following links, as before.
        XCTAssertNotNil(live.readSmallFile(link, 4_096))
    }

    func testADirectoryIsNotAFile() {
        let live = LocalFileSystem.live
        XCTAssertNil(live.readTail(directory, 4_096))
        XCTAssertNil(live.readSmallFile(directory, 4_096))
    }
}
