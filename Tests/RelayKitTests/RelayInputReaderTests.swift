import Foundation
import XCTest
@testable import RelayKit

final class RelayInputReaderTests: XCTestCase {
    func testOpenSilentPipeReturnsWithinBudget() throws {
        let pipe = Pipe()
        defer { pipe.fileHandleForWriting.closeFile() }
        let start = Date()

        let data = RelayInputReader.read(
            from: pipe.fileHandleForReading,
            maxBytes: 1_024,
            timeout: 0.05)

        XCTAssertTrue(data.isEmpty)
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.25)
    }

    func testReadsAvailablePayloadAndStopsAtEOF() {
        let pipe = Pipe()
        pipe.fileHandleForWriting.write(Data("payload".utf8))
        pipe.fileHandleForWriting.closeFile()

        let data = RelayInputReader.read(
            from: pipe.fileHandleForReading,
            maxBytes: 1_024,
            timeout: 0.2)

        XCTAssertEqual(String(decoding: data, as: UTF8.self), "payload")
    }

    func testCapsInputBytes() {
        let pipe = Pipe()
        pipe.fileHandleForWriting.write(Data(repeating: 0x41, count: 2_048))
        pipe.fileHandleForWriting.closeFile()

        XCTAssertEqual(
            RelayInputReader.read(
                from: pipe.fileHandleForReading,
                maxBytes: 128,
                timeout: 0.2
            ).count,
            128)
    }
}
