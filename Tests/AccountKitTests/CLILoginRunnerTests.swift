import XCTest
@testable import AccountKit

/// The provider login runs without a Terminal window, but still with a
/// terminal: some CLIs refuse to start or to open the browser without one.
final class CLILoginRunnerTests: XCTestCase {
    private let environment = ["PATH": "/usr/bin:/bin"]

    func testLoginRunsAttachedToATerminalWithoutAWindow() async {
        let outcome = await CLILoginRunner.run(
            executablePath: "/bin/sh", arguments: ["-c", "test -t 0 && test -t 1"],
            environment: environment, timeout: 10)
        XCTAssertEqual(outcome, .exited(0), "stdin and stdout must be a terminal")
    }

    func testExitStatusIsReported() async {
        let outcome = await CLILoginRunner.run(
            executablePath: "/bin/sh", arguments: ["-c", "echo signing in; exit 3"],
            environment: environment, timeout: 10)
        XCTAssertEqual(outcome, .exited(3))
    }

    /// MiMo Code exits at once when it starts in `/`, the working directory
    /// of a GUI app: the login runs where it is told to.
    func testLoginRunsInTheGivenWorkingDirectory() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-login-cwd-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        // realpath, not resolvingSymlinksInPath: the latter drops `/private`.
        // A named parameter: Swift 6.3 (CI) rejects `$0` inside the `defer`.
        let expected = try XCTUnwrap(
            realpath(directory.path, nil).map { resolved in
                defer { free(resolved) }
                return String(cString: resolved)
            })
        let outcome = await CLILoginRunner.run(
            executablePath: "/bin/sh", arguments: ["-c", "test \"$(pwd -P)\" = \"$0\"", expected],
            environment: environment, workingDirectory: directory, timeout: 10)
        XCTAssertEqual(outcome, .exited(0), "the login must start in \(expected)")
    }

    func testAHangingLoginEndsAtTheTimeout() async {
        let outcome = await CLILoginRunner.run(
            executablePath: "/bin/sleep", arguments: ["30"],
            environment: environment, timeout: 0.3)
        XCTAssertEqual(outcome, .timedOut)
    }

    func testCancelStopsTheLogin() async {
        let handle = CLILoginRunner.Handle()
        Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            handle.cancel()
        }
        let outcome = await CLILoginRunner.run(
            executablePath: "/bin/sleep", arguments: ["30"],
            environment: environment, timeout: 20, handle: handle)
        XCTAssertEqual(outcome, .cancelled)
    }

    func testMissingProgramFailsToLaunch() async {
        let outcome = await CLILoginRunner.run(
            executablePath: "/nonexistent/claude", arguments: [],
            environment: environment, timeout: 5)
        XCTAssertEqual(outcome, .launchFailed)
    }

    // MARK: Key hand-over on stdin (ADR-021 amendment 2026-10-09, A1)

    /// A stand-in for `codex login --with-api-key`: the script records its
    /// arguments, its environment and what it read on stdin into files;
    /// the test proves the key arrived on stdin and nowhere else, and that
    /// stdin was a pipe closed after the payload (the read ends).
    func testAStdinPayloadReachesTheCommandOnStdinOnlyAndNeverItsArgumentsOrEnvironment() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-handover-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let script = directory.appendingPathComponent("fake-codex.sh")
        let lines: [String] = [
            "#!/bin/sh",
            "printf '%s\\n' \"$@\" > \"$1/args\"",
            "env > \"$1/env\"",
            "if test -t 0; then echo tty > \"$1/stdin-kind\"; else echo pipe > \"$1/stdin-kind\"; fi",
            "cat > \"$1/stdin\"",
            "if test -t 1; then echo tty > \"$1/stdout-kind\"; fi",
            "exit 0",
        ]
        try Data(lines.joined(separator: "\n").appending("\n").utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let secret = "sk-test-handover-\(UUID().uuidString)"

        let outcome = await CLILoginRunner.run(
            executablePath: script.path, arguments: [directory.path, "login", "--with-api-key"],
            environment: environment, timeout: 10, stdinPayload: Data((secret + "\n").utf8))
        XCTAssertEqual(outcome, .exited(0))

        let read = { (name: String) in
            try String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8)
        }
        XCTAssertEqual(try read("stdin"), secret + "\n", "the payload arrives on stdin, then stdin ends")
        XCTAssertEqual(try read("stdin-kind").trimmingCharacters(in: .whitespacesAndNewlines), "pipe")
        XCTAssertEqual(
            try read("stdout-kind").trimmingCharacters(in: .whitespacesAndNewlines), "tty",
            "output still goes to the hidden terminal")
        XCTAssertEqual(try read("args"), "\(directory.path)\nlogin\n--with-api-key\n")
        XCTAssertFalse(try read("args").contains(secret), "never an argument")
        XCTAssertFalse(try read("env").contains(secret), "never in the environment")
    }

    /// Without a payload the login keeps its terminal stdin (the CLIs that
    /// refuse to start without one).
    func testWithoutAPayloadStdinStaysTheTerminal() async {
        let outcome = await CLILoginRunner.run(
            executablePath: "/bin/sh", arguments: ["-c", "test -t 0"],
            environment: environment, timeout: 10, stdinPayload: nil)
        XCTAssertEqual(outcome, .exited(0))
    }

    /// A command that exits without reading its stdin ends normally: the
    /// pending write neither blocks the runner nor raises SIGPIPE.
    func testACommandThatNeverReadsStdinStillEnds() async {
        let payload = Data(repeating: 0x41, count: 256 * 1024)
        let outcome = await CLILoginRunner.run(
            executablePath: "/bin/sh", arguments: ["-c", "exit 4"],
            environment: environment, timeout: 10, stdinPayload: payload)
        XCTAssertEqual(outcome, .exited(4))
    }

    // MARK: A login that ignores SIGTERM (X1 finding 8)

    /// `cleanup` runs on every exit path (defer): it SIGKILLs whatever still
    /// runs from this login, found by its unique script path, so a failed or
    /// thrown assertion never leaves an orphaned `login.sh` behind.
    private func stubbornLogin() throws -> (script: String, pidFile: String, cleanup: () -> Void) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-stubborn-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let script = directory.appendingPathComponent("login.sh")
        try Data("#!/bin/sh\ntrap '' TERM\necho $$ > \"$1\"\nwhile :; do sleep 0.1; done\n".utf8)
            .write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let pidFile = directory.appendingPathComponent("pid").path
        return (
            script.path, pidFile,
            {
                if let pid = Self.readPID(pidFile) { kill(pid, SIGKILL) }
                // nosemgrep: aism-process-construction -- test cleanup kills its own fake login script via /usr/bin/pkill with argv
                let pkill = Process()
                pkill.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
                pkill.arguments = ["-9", "-f", script.path]
                try? pkill.run()
                pkill.waitUntilExit()
                try? FileManager.default.removeItem(at: directory)
            }
        )
    }

    private static func readPID(_ path: String) -> pid_t? {
        (try? String(contentsOfFile: path, encoding: .utf8))
            .flatMap { Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    /// The script writes its pid a moment after it starts, which under load
    /// can be late: poll with a bounded deadline instead of assuming it exists.
    private func waitForPID(_ pidFile: String, deadline: TimeInterval = 5) async -> pid_t? {
        let end = Date().addingTimeInterval(deadline)
        while Date() < end {
            if let pid = Self.readPID(pidFile) { return pid }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return Self.readPID(pidFile)
    }

    private func isAlive(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 }

    private func waitUntilGone(_ pid: pid_t) async -> Bool {
        for _ in 0..<50 {
            if !isAlive(pid) { return true }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return false
    }

    func testALoginThatIgnoresSIGTERMIsKilledAtTheTimeout() async throws {
        let login = try stubbornLogin()
        defer { login.cleanup() }
        let outcome = await CLILoginRunner.run(
            executablePath: login.script, arguments: [login.pidFile],
            environment: environment, timeout: 3.0, terminationGrace: 0.3)
        XCTAssertEqual(outcome, .timedOut)
        let written = await waitForPID(login.pidFile)
        let pid = try XCTUnwrap(written, "the login never wrote its pid")
        let gone = await waitUntilGone(pid)
        XCTAssertTrue(gone, "SIGTERM alone leaves this login running; SIGKILL must follow")
    }

    func testCancelEscalatesToSIGKILLForALoginThatIgnoresSIGTERM() async throws {
        let login = try stubbornLogin()
        defer { login.cleanup() }
        let handle = CLILoginRunner.Handle()
        let pidFile = login.pidFile
        // Cancel only once the login runs with its trap installed.
        Task {
            _ = await self.waitForPID(pidFile)
            handle.cancel()
        }
        let outcome = await CLILoginRunner.run(
            executablePath: login.script, arguments: [login.pidFile],
            environment: environment, timeout: 30, handle: handle)
        XCTAssertEqual(outcome, .cancelled)
        let written = await waitForPID(login.pidFile)
        let pid = try XCTUnwrap(written, "the login never wrote its pid")
        let gone = await waitUntilGone(pid)
        XCTAssertTrue(gone)
    }

    /// D-07: cancelling a login must terminate descendant processes in the
    /// child's process group, not only the immediate wrapper PID.
    func testCancelTerminatesDescendantInProcessGroup() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-pgrp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let childPIDFile = dir.appendingPathComponent("child.pid").path
        let script = dir.appendingPathComponent("spawner.sh")
        let body =
            [
                "#!/bin/sh",
                "/bin/sleep 30 &",
                "echo $! > \"$1\"",
                "wait",
            ].joined(separator: "\n") + "\n"
        try Data(body.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

        let handle = CLILoginRunner.Handle()
        Task {
            _ = await self.waitForPID(childPIDFile)
            handle.cancel()
        }
        let outcome = await CLILoginRunner.run(
            executablePath: script.path, arguments: [childPIDFile],
            environment: environment, timeout: 10, handle: handle)
        XCTAssertEqual(outcome, .cancelled)
        let writtenChild = await waitForPID(childPIDFile)
        let childPID = try XCTUnwrap(writtenChild, "child never wrote its pid")
        let gone = await waitUntilGone(childPID)
        XCTAssertTrue(gone, "descendant process in the login's process group must be terminated")
    }

    /// D-07 / M3: even if the group leader obeys SIGTERM and exits at once, a
    /// descendant in the same process group that ignores SIGTERM must still be
    /// terminated via SIGKILL escalation.
    func testCancelEscalatesToSIGKILLForDescendantIgnoringSIGTERM() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-pgrp-stubborn-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let childPIDFile = dir.appendingPathComponent("child.pid").path
        let childScript = dir.appendingPathComponent("stubborn-child.sh")
        let wrapperScript = dir.appendingPathComponent("wrapper.sh")
        defer {
            if let childPID = Self.readPID(childPIDFile) { kill(childPID, SIGKILL) }
            // nosemgrep: aism-process-construction -- test cleanup kills its own fake login script via /usr/bin/pkill with argv
            let pkill = Process()
            pkill.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
            pkill.arguments = ["-9", "-f", childScript.path]
            try? pkill.run()
            pkill.waitUntilExit()
            try? FileManager.default.removeItem(at: dir)
        }

        let childBody = "#!/bin/sh\ntrap '' TERM\necho $$ > \"$1\"\nwhile :; do sleep 0.1; done\n"
        try Data(childBody.utf8).write(to: childScript)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: childScript.path)

        let wrapperBody = "#!/bin/sh\n\"$1\" \"$2\" &\nwait\n"
        try Data(wrapperBody.utf8).write(to: wrapperScript)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: wrapperScript.path)

        let handle = CLILoginRunner.Handle()
        Task {
            _ = await self.waitForPID(childPIDFile)
            handle.cancel()
        }
        let outcome = await CLILoginRunner.run(
            executablePath: wrapperScript.path,
            arguments: [childScript.path, childPIDFile],
            environment: environment,
            timeout: 10,
            terminationGrace: 0.3,
            handle: handle)
        XCTAssertEqual(outcome, .cancelled)
        let writtenChild = await waitForPID(childPIDFile)
        let childPID = try XCTUnwrap(writtenChild, "stubborn descendant never wrote its pid")
        let gone = await waitUntilGone(childPID)
        XCTAssertTrue(
            gone,
            "descendant ignoring SIGTERM must be killed even after the group leader exits on SIGTERM"
        )
    }

    func testTimeoutEscalatesToSIGKILLForDescendantIgnoringSIGTERM() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-pgrp-timeout-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let childPIDFile = dir.appendingPathComponent("child.pid").path
        let childScript = dir.appendingPathComponent("stubborn-child.sh")
        let wrapperScript = dir.appendingPathComponent("wrapper.sh")
        defer {
            if let childPID = Self.readPID(childPIDFile) { kill(childPID, SIGKILL) }
            // nosemgrep: aism-process-construction -- test cleanup kills its own fake login script via /usr/bin/pkill with argv
            let pkill = Process()
            pkill.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
            pkill.arguments = ["-9", "-f", childScript.path]
            try? pkill.run()
            pkill.waitUntilExit()
            try? FileManager.default.removeItem(at: dir)
        }

        let childBody = "#!/bin/sh\ntrap '' TERM\necho $$ > \"$1\"\nwhile :; do sleep 0.1; done\n"
        try Data(childBody.utf8).write(to: childScript)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: childScript.path)

        let wrapperBody = "#!/bin/sh\n\"$1\" \"$2\" &\nwait\n"
        try Data(wrapperBody.utf8).write(to: wrapperScript)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: wrapperScript.path)

        let outcome = await CLILoginRunner.run(
            executablePath: wrapperScript.path,
            arguments: [childScript.path, childPIDFile],
            environment: environment,
            timeout: 0.5,
            terminationGrace: 0.3)
        XCTAssertEqual(outcome, .timedOut)
        let writtenChild = await waitForPID(childPIDFile)
        let childPID = try XCTUnwrap(writtenChild, "stubborn descendant never wrote its pid")
        let gone = await waitUntilGone(childPID)
        XCTAssertTrue(
            gone,
            "timeout must SIGKILL a descendant ignoring SIGTERM even after the group leader exits"
        )
    }
}
