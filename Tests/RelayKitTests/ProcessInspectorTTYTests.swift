import Darwin
import Foundation
import XCTest
@testable import RelayKit

final class ProcessInspectorTTYTests: XCTestCase {
    /// A hook's own stdio is pipes, so the terminal must come from the agent
    /// process. `script` runs its child on a fresh pseudo terminal.
    func testTheControllingTerminalIsFoundForAProcessOnATerminal() throws {
        // nosemgrep: aism-process-construction -- test spawns /usr/bin/script with fixed argv to allocate a pty for controllingTTY
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/script")
        process.arguments = ["-q", "/dev/null", "/bin/sleep", "30"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer {
            process.terminate()
            process.waitUntilExit()
        }
        var found: String?
        for _ in 0..<100 where found == nil {
            if let child = Self.firstChild(of: process.processIdentifier) {
                found = ProcessInspector.controllingTTY(of: child)
            }
            if found == nil { usleep(20_000) }
        }
        let tty = try XCTUnwrap(found)
        XCTAssertNotNil(tty.range(of: #"^/dev/ttys[0-9]+$"#, options: .regularExpression), tty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: tty))
    }

    func testAProcessWithoutATerminalHasNone() {
        XCTAssertNil(ProcessInspector.controllingTTY(of: 1))
        XCTAssertNil(ProcessInspector.controllingTTY(of: -1))
    }

    func testTheAgentTerminalCountsOnlyInAPlainAppleTerminal() {
        func resolve(_ environment: [String: String], own: String? = nil) -> String? {
            ProcessInspector.resolveTTY(
                own: own, agent: "/dev/ttys001", environment: environment)
        }
        let terminal = ["TERM_PROGRAM": "Apple_Terminal"]
        XCTAssertEqual(resolve(terminal), "/dev/ttys001")
        XCTAssertEqual(resolve(terminal, own: "/dev/ttys002"), "/dev/ttys002")
        XCTAssertNil(resolve(terminal.merging(["TMUX": "x"]) { $1 }))
        XCTAssertNil(resolve(terminal.merging(["STY": "x"]) { $1 }))
        XCTAssertNil(resolve(["TERM_PROGRAM": "vscode"]))
        XCTAssertNil(resolve([:]))
    }

    private static func firstChild(of pid: pid_t) -> pid_t? {
        var children = [pid_t](repeating: 0, count: 16)
        let count = proc_listchildpids(
            pid, &children, Int32(children.count * MemoryLayout<pid_t>.stride))
        return count > 0 ? children[0] : nil
    }
}
