import XCTest
@testable import SessionSourceKit

/// The bridge now runs from both `aism` and `aism-relay`; its token format must
/// stay the one the installer writes.
final class ClaudeStatusLineBridgeTests: XCTestCase {

    func testUnwrapsTheInstallerToken() {
        let foreign = "bash ~/.claude/statusline-command.sh --style 'fancy one'"
        let token = Data(foreign.utf8).base64EncodedString()
        XCTAssertEqual(ClaudeStatusLineBridge.unwrapCommand(token), foreign)
    }

    func testRejectsTokensThatAreNotACommand() {
        XCTAssertNil(ClaudeStatusLineBridge.unwrapCommand("not base64 !"))
        XCTAssertNil(ClaudeStatusLineBridge.unwrapCommand(""))
    }

    func testWaitsForWrappedOutputAfterWrappedCommandClosesStdin() throws {
        let output = URL(fileURLWithPath: "/tmp/aism-wrapped-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: output) }
        let command = "exec 0<&-; /bin/sleep 0.2; print -r -- footer > '\(output.path)'"
        let token = Data(command.utf8).base64EncodedString()
        let input = Data(repeating: 0x41, count: 1_048_576)

        let status = ClaudeStatusLineBridge.finishStatusLine(
            input: input, object: nil, arguments: [ClaudeStatusLineBridge.wrapFlag, token])

        XCTAssertEqual(status, 0)
        XCTAssertEqual(try String(contentsOf: output, encoding: .utf8), "footer\n")
    }

    func testMinimalLineShowsModelAndContextOnly() {
        let object: [String: Any] = [
            "model": ["display_name": "Opus"],
            "context_window": ["used_percentage": 41.6],
            "session_id": "must-not-appear",
        ]
        XCTAssertEqual(ClaudeStatusLineBridge.minimalLine(object), "[Opus] ctx 42 %")
        XCTAssertEqual(ClaudeStatusLineBridge.minimalLine(nil), "")
    }
}
