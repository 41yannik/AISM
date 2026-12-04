import Foundation
import XCTest
@testable import RelayKit

/// The shared stdout path for hook answers. A closed reader must not abort the
/// relay, and the text must reach an open handler.
final class HookStdioTests: XCTestCase {

    func testWritesTheTextToTheHandle() {
        let pipe = Pipe()
        HookStdio.write("hello\n", to: pipe.fileHandleForWriting)
        try? pipe.fileHandleForWriting.close()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "hello\n")
    }

    /// Against `FileHandle.write(_:)` this call raises an exception and aborts
    /// the process, so the test would crash rather than fail.
    func testSurvivesAClosedReader() {
        let pipe = Pipe()
        try? pipe.fileHandleForReading.close()
        HookStdio.write("{}\n", to: pipe.fileHandleForWriting)
        try? pipe.fileHandleForWriting.close()
    }
}
