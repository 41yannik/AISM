import Darwin
import XCTest

extension CLIEndToEndTests {
    /// After a crash the managed `[otel]` block still names the old token and
    /// port. When the next `serve` cannot bind that port, whoever holds it
    /// would keep receiving Codex's exports. `serve` holds the state lock by
    /// then, so the token file beside the state belongs to an AISM that is
    /// gone: both the file and the block are taken back.
    func testABindFailureAfterACrashTakesTheStaleBlockAndTokenBack() throws {
        let (squatter, port) = try occupyLoopbackPort()
        defer { close(squatter) }
        try assertServeClearsACrashedReceiver(servingOn: port, blockPort: port)
    }

    /// The same crash leftovers with `--otlp-port 0`: no receiver starts, so a
    /// token file left behind would let `doctor` and `providers` report the
    /// Codex OTel channel as usable while nothing listens.
    func testAStartWithOTLPDisabledAfterACrashTakesTheStaleBlockAndTokenBack() throws {
        try assertServeClearsACrashedReceiver(servingOn: 0, blockPort: 43183)
    }

    private func assertServeClearsACrashedReceiver(
        servingOn port: UInt16, blockPort: UInt16, file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        var preferences = PreferenceFileFixture.values(at: preferencesFile)
        preferences["de.yannik.AISessionMonitor.onboardingCompleted"] = true
        try PreferenceFileFixture.write(preferences, to: preferencesFile)

        let staleToken = String(repeating: "c", count: 64)
        let tokenURL = stateURL.deletingLastPathComponent()
            .appendingPathComponent("otlp-install-token")
        try Data(staleToken.utf8).write(to: tokenURL)
        let codexConfig = directory.appendingPathComponent(".codex/config.toml")
        try FileManager.default.createDirectory(
            at: codexConfig.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(
            ([
                "model = \"gpt\"",
                "",
                "# >>> AISM session monitoring",
                "[otel]",
                "environment = \"local\"",
                "exporter = { otlp-http = { endpoint = \"http://127.0.0.1:\(blockPort)/v1/logs\", protocol = \"binary\", headers = { Authorization = \"Bearer \(staleToken)\" } } }",
                "log_user_prompt = false",
                "# <<< AISM session monitoring",
                "",
            ]).joined(separator: "\n").utf8
        ).write(to: codexConfig)
        let settingsURL = directory.appendingPathComponent("settings.json")
        try Data("{}\n".utf8).write(to: settingsURL)

        // nosemgrep: aism-process-construction -- test starts the built aism serve with fixed isolated argv
        let process = Process()
        process.executableURL = binaryURL
        process.arguments =
            [
                "serve", "--socket", socketPath, "--state", stateURL.path,
                "--settings", settingsURL.path, "--otlp-port", "\(port)",
            ] + hookIsolation
        process.standardError = FileHandle.nullDevice
        try process.run()
        serveProcess = process

        let deadline = Date().addingTimeInterval(10)
        var config = ""
        while Date() < deadline {
            config = (try? String(contentsOf: codexConfig, encoding: .utf8)) ?? ""
            if !FileManager.default.fileExists(atPath: tokenURL.path),
                !config.contains("[otel]")
            {
                break
            }
            // State-based poll interval for the serve start-up reconcile.
            usleep(50_000)
        }
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: tokenURL.path),
            "the stale token file must go", file: file, line: line)
        XCTAssertFalse(config.contains(staleToken), config, file: file, line: line)
        XCTAssertFalse(config.contains("[otel]"), config, file: file, line: line)
        XCTAssertTrue(config.contains("model = \"gpt\""), config, file: file, line: line)
    }

    /// A listening loopback socket on a port the kernel picks; the caller
    /// closes it.
    private func occupyLoopbackPort() throws -> (Int32, UInt16) {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EMFILE) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let resolved = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(fd, $0, &size)
            }
        }
        guard bound == 0, resolved == 0, listen(fd, 4) == 0 else {
            close(fd)
            throw POSIXError(.EADDRINUSE)
        }
        return (fd, UInt16(bigEndian: address.sin_port))
    }
}
