import XCTest

/// `aism doctor`, `help` and `tracking` argument handling against the built
/// binary. Every run uses the per-test temp socket, state, provider home and
/// preference file from `CLIEndToEndTests.setUpWithError`; nothing here
/// reaches the real home or the real socket.
extension CLIEndToEndTests {

    private var claudeSettingsURL: URL {
        directory.appendingPathComponent(".claude/settings.json")
    }

    private var stableCopyURL: URL {
        socketDirectory.appendingPathComponent("bin/aism-relay")
    }

    /// Runs `aism doctor --json` with the full isolation set. `extraPath` is
    /// put in front of `PATH` so client detection can be made deterministic.
    private func runDoctor(extraPath: URL? = nil) throws -> (status: Int32, report: [String: Any], output: String) {
        // nosemgrep: aism-process-construction -- test runs the built aism binary with fixed argv under test isolation
        let process = Process()
        process.executableURL = binaryURL
        process.arguments =
            [
                "doctor", "--json",
                "--socket", socketPath, "--state", stateURL.path,
                "--settings", claudeSettingsURL.path,
            ] + hookIsolation
        if let extraPath {
            var environment = ProcessInfo.processInfo.environment
            environment["PATH"] = extraPath.path + ":" + (environment["PATH"] ?? "/usr/bin:/bin")
            process.environment = environment
        }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        process.waitUntilExit()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let report = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any], output)
        return (process.terminationStatus, report, output)
    }

    /// `startServe` only waits for the socket node, which exists before the
    /// server listens and answers. Under CPU load the first doctor probe can
    /// hit that window (refused or timed out), so wait on the real condition:
    /// the doctor's own relay.socket check, polled up to 10 s.
    private func waitForDoctorSocketAnswer(extraPath: URL) throws {
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if checks(try runDoctor(extraPath: extraPath).report)["relay.socket"]?.ok == true { return }
            // State-based poll interval for the relay socket answering.
            usleep(50_000)
        }
        XCTFail("relay.socket never answered within 10 s")
    }

    private func checks(_ report: [String: Any]) -> [String: (ok: Bool, reason: String)] {
        var result: [String: (ok: Bool, reason: String)] = [:]
        for check in report["checks"] as? [[String: Any]] ?? [] {
            guard let id = check["id"] as? String else { continue }
            result[id] = (check["ok"] as? Bool ?? false, check["reason"] as? String ?? "")
        }
        return result
    }

    private func assertContentFree(_ output: String, file: StaticString = #filePath, line: UInt = #line) {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        for needle in [home, directory.path, socketDirectory.path, "/Users/", "sess-"] {
            XCTAssertFalse(output.contains(needle), "doctor output leaked \(needle)", file: file, line: line)
        }
    }

    /// A fake `claude` on `PATH`. Detection only checks that an executable
    /// exists; doctor never launches a provider client.
    private func fakeClientDirectory() throws -> URL {
        let bin = directory.appendingPathComponent("fake-bin")
        try FileManager.default.createDirectory(
            at: bin, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        let claude = bin.appendingPathComponent("claude")
        XCTAssertTrue(
            FileManager.default.createFile(
                atPath: claude.path, contents: Data("#!/bin/sh\nexit 1\n".utf8),
                attributes: [.posixPermissions: 0o755]))
        return bin
    }

    /// Everything under `root`: path, kind, mode, size, mtime and content.
    private func treeSnapshot(_ root: URL) throws -> [String: String] {
        var result: [String: String] = [:]
        let manager = FileManager.default
        guard let walker = manager.enumerator(atPath: root.path) else { return result }
        for case let relative as String in walker {
            let path = root.appendingPathComponent(relative).path
            let attributes = try manager.attributesOfItem(atPath: path)
            let type = attributes[.type] as? FileAttributeType
            var entry = [
                type?.rawValue ?? "?",
                String(attributes[.posixPermissions] as? Int ?? -1, radix: 8),
                "\(attributes[.size] as? Int ?? -1)",
                "\((attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? -1)",
            ].joined(separator: "|")
            if type == .typeRegular {
                entry += "|" + (try Data(contentsOf: URL(fileURLWithPath: path))).base64EncodedString()
            }
            result[relative] = entry
        }
        result["."] = String(
            try manager.attributesOfItem(atPath: root.path)[.posixPermissions] as? Int ?? -1, radix: 8)
        return result
    }

    // MARK: doctor

    func testDoctorOfflineFailsWithTypedReasonsAndWritesNothing() throws {
        let beforeHome = try treeSnapshot(directory)
        let beforeSocket = try treeSnapshot(socketDirectory)

        let result = try runDoctor()

        XCTAssertEqual(result.status, 1, result.output)
        XCTAssertEqual(result.report["ok"] as? Bool, false)
        XCTAssertEqual(result.report["schemaVersion"] as? Int, 1)
        let found = checks(result.report)
        XCTAssertEqual(found["relay.socket"]?.reason, "connectionFailed")
        XCTAssertEqual(found["relay.socket"]?.ok, false)
        XCTAssertEqual(found["socket.permissions"]?.reason, "socketMissing")
        // A fresh preference file has not given the integration consent yet,
        // so the absent stable copy is that decision, not a fault.
        XCTAssertEqual(found["relay.stableCopy"]?.reason, "consentPending")
        XCTAssertEqual(found["relay.stableCopy"]?.ok, true)
        XCTAssertEqual(found["state.compatibility"]?.reason, "missing")
        XCTAssertEqual(found["state.compatibility"]?.ok, true)
        XCTAssertEqual(found["hooks.claude-code"]?.reason, "providerNotDetected")
        XCTAssertEqual(found["settings.preferences"]?.reason, "readable")
        assertContentFree(result.output)

        XCTAssertEqual(try treeSnapshot(directory), beforeHome, "doctor wrote under the provider home")
        XCTAssertEqual(try treeSnapshot(socketDirectory), beforeSocket, "doctor wrote beside the socket")
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: stableCopyURL.path),
            "doctor must never install the stable relay copy")
        XCTAssertFalse(FileManager.default.fileExists(atPath: stateURL.path))
    }

    func testDoctorReportsAnUnreadableStateAndExitsOne() throws {
        try Data("{not json".utf8).write(to: stateURL)
        let result = try runDoctor()
        XCTAssertEqual(result.status, 1)
        XCTAssertEqual(checks(result.report)["state.compatibility"]?.reason, "corrupt")
        XCTAssertEqual(
            try Data(contentsOf: stateURL), Data("{not json".utf8),
            "doctor must not quarantine or rewrite the state")
    }

    func testDoctorPassesWithServeRunningAndFailsAfterItStops() throws {
        try FileManager.default.createDirectory(
            at: claudeSettingsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: claudeSettingsURL)
        let install = try run(
            [
                "install-hooks", "--settings", claudeSettingsURL.path, "--socket", socketPath,
            ] + hookIsolation)
        XCTAssertEqual(install.status, 0, install.output)
        let clients = try fakeClientDirectory()
        try startServe()
        try waitForDoctorSocketAnswer(extraPath: clients)

        let healthy = try runDoctor(extraPath: clients)
        let failed = checks(healthy.report).filter { !$0.value.ok }
        XCTAssertEqual(healthy.status, 0, "failed checks: \(failed)")
        XCTAssertEqual(healthy.report["ok"] as? Bool, true)
        let found = checks(healthy.report)
        XCTAssertEqual(found["hooks.claude-code"]?.reason, "configured")
        XCTAssertEqual(found["relay.path"]?.reason, "matches")
        XCTAssertEqual(found["relay.stableCopy"]?.reason, "present")
        XCTAssertEqual(found["relay.process"]?.reason, "started")
        XCTAssertEqual(found["relay.socket"]?.reason, "answered")
        XCTAssertEqual(found["socket.permissions"]?.reason, "ownerOnly")
        XCTAssertEqual(found["spool.directory"]?.reason, "ownerOnly")
        XCTAssertEqual(found["client.claude-code"]?.reason, "clientDetected")
        assertContentFree(healthy.output)
        XCTAssertEqual(
            try statusOutput().trimmingCharacters(in: .whitespacesAndNewlines),
            "no sessions", "the relay probe must not create a session")

        serveProcess?.terminate()
        serveProcess?.waitUntilExit()
        serveProcess = nil

        let offline = try runDoctor(extraPath: clients)
        XCTAssertEqual(offline.status, 1)
        XCTAssertEqual(checks(offline.report)["relay.socket"]?.ok, false)
        XCTAssertEqual(checks(offline.report)["hooks.claude-code"]?.reason, "configured")
    }

    /// Rule 1: hooks the user has not agreed to yet, or removed on purpose,
    /// are a decision and pass with a typed reason. Only after setup was
    /// completed without them are they a fault.
    func testDoctorReportsPendingConsentAndOptOutAsDecisionsNotFaults() throws {
        try FileManager.default.createDirectory(
            at: claudeSettingsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: claudeSettingsURL)

        let pending = checks(try runDoctor().report)
        XCTAssertEqual(pending["hooks.claude-code"]?.ok, true)
        XCTAssertEqual(pending["hooks.claude-code"]?.reason, "consentPending")
        XCTAssertEqual(pending["relay.path"]?.reason, "consentPending")

        var preferences = PreferenceFileFixture.values(at: preferencesFile)
        preferences["de.yannik.AISessionMonitor.onboardingCompleted"] = true
        try PreferenceFileFixture.write(preferences, to: preferencesFile)
        let completed = try runDoctor()
        XCTAssertEqual(completed.status, 1)
        XCTAssertEqual(checks(completed.report)["hooks.claude-code"]?.ok, false)
        XCTAssertEqual(checks(completed.report)["hooks.claude-code"]?.reason, "hooksMissing")
        XCTAssertEqual(checks(completed.report)["relay.path"]?.reason, "relayNotInstalled")

        let uninstall = try run(
            [
                "uninstall-hooks", "--settings", claudeSettingsURL.path, "--socket", socketPath,
            ] + hookIsolation)
        XCTAssertEqual(uninstall.status, 0, uninstall.output)
        let optedOut = checks(try runDoctor().report)
        XCTAssertEqual(optedOut["hooks.claude-code"]?.ok, true)
        XCTAssertEqual(optedOut["hooks.claude-code"]?.reason, "optedOut")
        XCTAssertEqual(optedOut["relay.path"]?.reason, "optedOut")
        XCTAssertEqual(optedOut["relay.stableCopy"]?.reason, "optedOut")
    }

    // MARK: help

    /// Every command a heading of the CLI reference names must be listed by
    /// `help`, so the documented surface and the binary cannot drift apart.
    func testHelpExitsZeroAndListsEveryDocumentedCommand() throws {
        let reference = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/guides/cli-reference.md")
        let markdown = try String(contentsOf: reference, encoding: .utf8)
        let pattern = try NSRegularExpression(pattern: #"\baism ([a-z][a-z-]*)(?: ([a-z][a-z-]*))?"#)
        var commands: Set<String> = []
        for line in markdown.components(separatedBy: .newlines) where line.hasPrefix("#") {
            let heading = line.replacingOccurrences(of: "`", with: "")
            let range = NSRange(heading.startIndex..., in: heading)
            for match in pattern.matches(in: heading, range: range) {
                guard let first = Range(match.range(at: 1), in: heading) else { continue }
                commands.insert(String(heading[first]))
                if heading[first] == "tracking", let second = Range(match.range(at: 2), in: heading) {
                    commands.insert(String(heading[second]))
                }
            }
        }
        XCTAssertTrue(
            commands.isSuperset(of: ["doctor", "relay", "serve", "tracking", "help"]),
            "heading parser found only \(commands.sorted())")

        let result = try run(["help"])
        XCTAssertEqual(result.status, 0)
        let words = Set(result.output.components(separatedBy: CharacterSet(charactersIn: " \t\n/,()")))
        for command in commands.sorted() {
            XCTAssertTrue(words.contains(command), "help does not list documented command \(command)")
        }
    }

    // MARK: tracking argument handling

    /// The subcommand dispatcher rejects unknown and missing subcommands
    /// before any adapter runs, and names every valid one. `hosts`,
    /// `nav-capture` and `resolve` themselves enumerate the real windows of
    /// this machine, so they are not run here.
    func testTrackingRejectsUnknownAndMissingSubcommandsWithoutSideEffects() throws {
        for arguments in [["tracking"], ["tracking", "definitely-not-a-subcommand"]] {
            let result = try run(arguments + ["--state", stateURL.path, "--socket", socketPath])
            XCTAssertEqual(result.status, 1, arguments.joined(separator: " "))
            for subcommand in ["status", "self-test", "shadow", "hosts", "nav-capture", "resolve"] {
                XCTAssertTrue(
                    result.output.contains("'\(subcommand)'"),
                    "\(subcommand) missing from: \(result.output)")
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: stateURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: stableCopyURL.path))
    }
}
