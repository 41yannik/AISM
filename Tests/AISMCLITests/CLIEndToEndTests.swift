import Darwin
import XCTest
import DomainCore

/// Black-box tests against the built aism binary. This is the phase 1
/// acceptance harness: hook JSON in, visible status out.
final class CLIEndToEndTests: XCTestCase {

    func testInstallRefusesMalformedStatusLineBeforeWritingHooks() throws {
        let settings = directory.appendingPathComponent("settings.json")
        let command =
            "'" + binaryURL.path.replacingOccurrences(of: "'", with: "'\\''")
            + "' statusline --wrap !!!"
        let original = try JSONSerialization.data(withJSONObject: [
            "statusLine": ["type": "command", "command": command], "model": "fixture-model",
        ])
        try original.write(to: settings)
        let result = try run(["install-hooks", "--settings", settings.path, "--socket", socketPath] + hookIsolation)
        XCTAssertNotEqual(result.status, 0)
        XCTAssertEqual(try Data(contentsOf: settings), original)
    }

    /// A status query reports the stable relay copy but never installs one:
    /// before this, `status` without `--socket` wrote a binary into the real
    /// home during the test run (2026-10-01).
    func testStatusDoesNotInstallTheStableRelayCopy() throws {
        _ = try statusOutput()
        let bin = URL(fileURLWithPath: socketPath).deletingLastPathComponent()
            .appendingPathComponent("bin")
        XCTAssertFalse(FileManager.default.fileExists(atPath: bin.path))
    }

    func testInstallHooksInstallsTheStableRelayCopyBesideTheSocket() throws {
        let settings = directory.appendingPathComponent("settings.json")
        try Data("{}".utf8).write(to: settings)
        let result = try run(["install-hooks", "--settings", settings.path, "--socket", socketPath] + hookIsolation)
        XCTAssertEqual(result.status, 0, result.output)
        let copy = URL(fileURLWithPath: socketPath).deletingLastPathComponent()
            .appendingPathComponent("bin/aism-relay")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: copy.path))
        let text = try String(contentsOf: settings, encoding: .utf8)
        XCTAssertTrue(text.contains(copy.path), "hooks must name the stable copy")
        XCTAssertFalse(
            text.contains(binaryURL.deletingLastPathComponent().path + "/aism-relay"),
            "hooks must not name the build directory")
    }

    var binaryURL: URL {
        for bundle in Bundle.allBundles where bundle.bundlePath.hasSuffix(".xctest") {
            return bundle.bundleURL.deletingLastPathComponent().appendingPathComponent("aism")
        }
        fatalError("products directory not found")
    }

    var relayBinaryURL: URL {
        binaryURL.deletingLastPathComponent().appendingPathComponent("aism-relay")
    }

    var directory: URL!
    var socketDirectory: URL!
    var socketPath: String!
    var stateURL: URL!
    var serveProcess: Process?
    var preferencesFile: URL!
    var legacyPreferencesFile: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-e2e-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Own directory per test: install-hooks keeps the stable relay copy in
        // `bin/` beside the socket, and a bare /tmp socket put it in the
        // shared /tmp/bin. Short /tmp path for the 104-byte socket limit.
        socketDirectory = URL(fileURLWithPath: "/tmp/aism-e2e-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: socketDirectory, withIntermediateDirectories: true)
        socketPath = socketDirectory.appendingPathComponent("s.sock").path
        stateURL = directory.appendingPathComponent("state.json")
        preferencesFile = directory.appendingPathComponent("preferences.plist")
        legacyPreferencesFile = directory.appendingPathComponent("legacy-preferences.plist")
    }

    override func tearDownWithError() throws {
        if let process = serveProcess {
            if process.isRunning {
                process.terminate()
                let deadline = Date().addingTimeInterval(2.0)
                while process.isRunning && Date() < deadline {
                    Thread.sleep(forTimeInterval: 0.02)
                }
                if process.isRunning {
                    kill(process.processIdentifier, SIGKILL)
                }
            }
            process.waitUntilExit()
        }
        serveProcess = nil
        try? FileManager.default.removeItem(at: socketDirectory)
        try? FileManager.default.removeItem(at: directory)
    }

    var hookIsolation: [String] {
        [
            "--provider-home", directory.path,
            "--preferences-file", preferencesFile.path,
            "--legacy-preferences-file", legacyPreferencesFile.path,
        ]
    }

    var optOutKey: String { "de.yannik.AISessionMonitor.providerSetupOptedOut" }

    @discardableResult
    func run(_ arguments: [String], stdin: Data? = nil) throws -> (status: Int32, output: String) {
        try requireHookIsolation(for: arguments)
        return try run(
            executable: binaryURL,
            arguments: addingTestIsolation(to: arguments),
            stdin: stdin)
    }

    private func addingTestIsolation(to arguments: [String]) -> [String] {
        var isolated = arguments
        for (flag, value) in stride(from: 0, to: hookIsolation.count, by: 2).map({
            (hookIsolation[$0], hookIsolation[$0 + 1])
        }) where !isolated.contains(flag) {
            isolated.append(contentsOf: [flag, value])
        }
        return isolated
    }

    private func requireHookIsolation(for arguments: [String]) throws {
        guard let command = arguments.first,
            ["install-hooks", "uninstall-hooks"].contains(command)
        else { return }
        for flag in ["--provider-home", "--preferences-file", "--legacy-preferences-file"]
        where !arguments.contains(flag) {
            XCTFail("Refusing to run \(command) without test isolation flag \(flag)")
            throw NSError(
                domain: "AISessionMonitorTests.HookIsolation",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Missing test isolation flag \(flag)"])
        }
    }

    // MARK: Status-line bridge

    private let statusLineJSON = Data(
        """
        {"session_id":"6a6b50ea-24fa-400f-af89-499dc7bbf3ec",
         "model":{"id":"claude-opus-5","display_name":"Opus"},
         "context_window":{"used_percentage":23.4},
         "cost":{"total_cost_usd":1.5},
         "rate_limits":{"five_hour":{"used_percentage":23.5,"resets_at":1757003600},
                        "seven_day":{"used_percentage":41,"resets_at":1757400000},
                        "spend_limit":{"used_percentage":162.8,"resets_at":1760000000}}}
        """.utf8)

    func testStatusLineWritesNumericQuotaAndPrintsMinimalLine() throws {
        try startServe()
        let quota = directory.appendingPathComponent("quota/claude-code.json")

        let result = try run(["statusline", "--socket", socketPath, "--quota-file", quota.path], stdin: statusLineJSON)

        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.output.trimmingCharacters(in: .whitespacesAndNewlines), "[Opus] ctx 23 %")
        let written = String(decoding: try Data(contentsOf: quota), as: UTF8.self)
        XCTAssertTrue(written.contains("\"minutes\":300"))
        XCTAssertTrue(written.contains("\"minutes\":10080"))
        XCTAssertFalse(written.contains("spend"), "the gateway spend limit is not a subscription window")
        XCTAssertFalse(written.contains("6a6b50ea"), "no session id in the quota file")
        XCTAssertFalse(written.contains("Opus"), "no model name in the quota file")
        // Structural check instead of a substring scan: `observedAt` is a
        // timestamp whose digits can contain "1.5" by chance.
        let root = try JSONSerialization.jsonObject(with: Data(contentsOf: quota))
        let object = try XCTUnwrap(root as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["observedAt", "version", "windows"])
        func walk(_ node: Any) {
            if let dict = node as? [String: Any] {
                for (key, value) in dict {
                    XCTAssertFalse(key.lowercased().contains("cost"), "no money key in the quota file")
                    walk(value)
                }
            } else if let array = node as? [Any] {
                array.forEach(walk)
            } else if let number = node as? NSNumber {
                XCTAssertNotEqual(number.doubleValue, 1.5, "no money value in the quota file")
            }
        }
        walk(object)
    }

    func testOfflineStatusLineWrapsForeignCommandWithTheSameStdinWithoutWritingQuota() throws {
        let quota = directory.appendingPathComponent("quota/claude-code.json")
        let token = Data("cat | wc -c | tr -d ' '".utf8).base64EncodedString()

        let result = try run(
            ["statusline", "--socket", socketPath, "--quota-file", quota.path, "--wrap", token], stdin: statusLineJSON)

        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(
            result.output.trimmingCharacters(in: .whitespacesAndNewlines),
            "\(statusLineJSON.count)", "the foreign command sees the untouched stdin")
        XCTAssertFalse(FileManager.default.fileExists(atPath: quota.path))
    }

    func testAntigravityStatusLinesSkipQuotaAndSessionUsageUntilServeStarts() throws {
        let payload = Data(
            """
            {"session_id":"ag-fixture","context_window":{"total_input_tokens":120},
             "quota":{"five_hour":{"remaining_fraction":0.5}}}
            """.utf8)
        let token = Data("cat".utf8).base64EncodedString()

        for executable in [binaryURL, relayBinaryURL] {
            let quota = directory.appendingPathComponent("quota-\(executable.lastPathComponent).json")
            let usage = directory.appendingPathComponent("usage-\(executable.lastPathComponent).json")
            let args = [
                "statusline", "--socket", try XCTUnwrap(socketPath), "--provider", "antigravity",
                "--quota-file", quota.path, "--session-usage-file", usage.path, "--wrap", token,
            ]
            let offline = try run(executable: executable, arguments: args, stdin: payload)
            XCTAssertEqual(offline.status, 0)
            XCTAssertEqual(offline.output, String(decoding: payload, as: UTF8.self))
            XCTAssertFalse(FileManager.default.fileExists(atPath: quota.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: usage.path))
        }

        try startServe()
        for executable in [binaryURL, relayBinaryURL] {
            let quota = directory.appendingPathComponent("quota-\(executable.lastPathComponent).json")
            let usage = directory.appendingPathComponent("usage-\(executable.lastPathComponent).json")
            let args = [
                "statusline", "--socket", try XCTUnwrap(socketPath), "--provider", "antigravity",
                "--quota-file", quota.path, "--session-usage-file", usage.path, "--wrap", token,
            ]
            let live = try run(executable: executable, arguments: args, stdin: payload)
            XCTAssertEqual(live.status, 0)
            XCTAssertEqual(live.output, String(decoding: payload, as: UTF8.self))
            XCTAssertTrue(FileManager.default.fileExists(atPath: quota.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: usage.path))
        }
    }

    func testStatusLineWithoutWindowsWritesNothingAndNeverFails() throws {
        try startServe()
        let quota = directory.appendingPathComponent("quota/claude-code.json")
        let api = Data(#"{"model":{"display_name":"Sonnet"},"context_window":{"used_percentage":null}}"#.utf8)

        let result = try run(["statusline", "--socket", socketPath, "--quota-file", quota.path], stdin: api)

        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.output.trimmingCharacters(in: .whitespacesAndNewlines), "[Sonnet]")
        XCTAssertFalse(FileManager.default.fileExists(atPath: quota.path))

        let garbage = try run(["statusline", "--socket", socketPath, "--quota-file", quota.path], stdin: Data("not json".utf8))
        XCTAssertEqual(garbage.status, 0)
    }

    @discardableResult
    func run(
        executable: URL,
        arguments: [String],
        stdin: Data? = nil,
        environment: [String: String]? = nil
    ) throws -> (status: Int32, output: String) {
        // nosemgrep: aism-process-construction -- test helper runs the built binaries with argv arrays
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        let outputPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = outputPipe
        if let stdin {
            let inputPipe = Pipe()
            process.standardInput = inputPipe
            try process.run()
            inputPipe.fileHandleForWriting.write(stdin)
            inputPipe.fileHandleForWriting.closeFile()
        } else {
            try process.run()
        }
        process.waitUntilExit()
        let data = outputPipe.fileHandleForReading.readDataToEndOfFile()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    func testMinimalRelayHasNoAppKitOrSwiftUIDependency() throws {
        XCTAssertTrue(
            FileManager.default.isExecutableFile(
                atPath: relayBinaryURL.path))
        // nosemgrep: aism-process-construction -- test runs /usr/bin/otool -L on the built relay
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/otool")
        process.arguments = ["-L", relayBinaryURL.path]
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        process.waitUntilExit()
        let linked = String(
            decoding: output.fileHandleForReading.readDataToEndOfFile(),
            as: UTF8.self)
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertFalse(linked.contains("AppKit.framework"), linked)
        XCTAssertFalse(linked.contains("SwiftUI.framework"), linked)
    }

    func testMinimalRelayDeliversWhenServeStarts() throws {
        try startServe()
        let result = try run(
            executable: relayBinaryURL,
            arguments: ["--socket", socketPath, "--provider", "claude-code"],
            stdin: hookJSON("Stop"))
        XCTAssertEqual(result.status, 0)
        try waitForStatus(containing: "e2e-project")
    }

    func testCodexHookResponseIsExactAndNormalRelayStaysSilent() throws {
        let codex = try run(
            executable: relayBinaryURL,
            arguments: [
                "--socket", socketPath,
                "--provider", "codex",
                "--codex-hook-response",
            ],
            stdin: hookJSON("SessionStart"))
        XCTAssertEqual(codex.status, 0)
        XCTAssertEqual(codex.output, "{}\n")

        let normal = try run(
            executable: relayBinaryURL,
            arguments: ["--socket", socketPath, "--provider", "codex"],
            stdin: hookJSON("SessionStart"))
        XCTAssertEqual(normal.status, 0)
        XCTAssertEqual(normal.output, "")
    }

    func startServe() throws {
        // nosemgrep: aism-process-construction -- test starts the built aism serve with fixed isolated argv
        let process = Process()
        process.executableURL = binaryURL
        process.arguments = addingTestIsolation(to: [
            "serve", "--socket", socketPath, "--state", stateURL.path,
            "--no-local-sources",
        ])
        try process.run()
        serveProcess = process
        let deadline = Date().addingTimeInterval(5)
        while !FileManager.default.fileExists(atPath: socketPath) {
            if Date() > deadline {
                XCTFail("serve did not create socket")
                return
            }
            // State-based poll interval for the socket-node readiness barrier.
            usleep(20_000)
        }
    }

    func hookJSON(_ eventName: String, extra: [String: String] = [:]) -> Data {
        var object: [String: Any] = [
            "session_id": "sess-e2e",
            "cwd": "/tmp/e2e-project",
            "hook_event_name": eventName,
            "transcript_path": "/tmp/e2e-transcript.jsonl",
        ]
        for (key, value) in extra { object[key] = value }
        return try! JSONSerialization.data(withJSONObject: object)
    }

    func statusOutput() throws -> String {
        try run(["status", "--state", stateURL.path, "--socket", socketPath]).output
    }

    func waitForStatus(containing needle: String) throws {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if try statusOutput().contains(needle) { return }
            // State-based poll interval for persisted CLI status.
            usleep(50_000)
        }
        XCTFail("status never contained \(needle); last output: \(try statusOutput())")
    }

    // MARK: Tests

    /// A quarantine means suspected data loss, so a RECENT one must be said
    /// out loud even when the list looks empty.
    /// Persistence is coalesced now: `apply` publishes and a later flush writes.
    /// The one moment that must never be lost is an orderly exit, so this
    /// relays an event and terminates the server immediately, well inside the
    /// coalescing window, and requires the event to be on disk afterwards.
    func testAnOrderlyShutdownWritesWhatWasStillCoalesced() throws {
        try startServe()
        let relayed = try run(
            ["relay", "--socket", socketPath],
            stdin: hookJSON("UserPromptSubmit"))
        XCTAssertEqual(relayed.status, 0)

        // No wait on purpose. Terminating milliseconds after the relay keeps
        // this inside the coalescing window, so a pass cannot come from the
        // periodic flush having fired anyway. An event still sitting in the
        // queue is not a hole either: shutdown drains before it flushes.
        serveProcess?.terminate()
        serveProcess?.waitUntilExit()
        serveProcess = nil

        let data = try Data(contentsOf: stateURL)
        let state = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let sessions = try XCTUnwrap(state["sessions"] as? [String: Any])
        XCTAssertFalse(
            sessions.isEmpty,
            "a clean shutdown must flush what coalescing was still holding")
    }

    func testStatusReportsARecentQuarantine() throws {
        let quarantine = directory.appendingPathComponent("state.corrupt-recent.json")
        try Data("{}".utf8).write(to: quarantine)

        let result = try run(["status", "--state", stateURL.path])

        XCTAssertTrue(result.output.contains("recovery: state.corrupt-recent.json"), result.output)
    }

    /// A repair backup (some sessions dropped, the rest kept) is the same
    /// suspected-loss evidence as a full quarantine and gets the same warning.
    func testStatusReportsARecentRepairBackup() throws {
        let repaired = directory.appendingPathComponent("state.repaired-recent.json")
        try Data("{}".utf8).write(to: repaired)

        let result = try run(["status", "--state", stateURL.path])

        XCTAssertTrue(result.output.contains("recovery: state.repaired-recent.json"), result.output)
    }

    /// A newer build's state file, moved aside unchanged by an older build,
    /// also means the list below is missing sessions.
    func testStatusReportsARecentNewerSchemaCopy() throws {
        let preserved = directory.appendingPathComponent("state.newer-schema-v7-recent.json")
        try Data("{}".utf8).write(to: preserved)

        let result = try run(["status", "--state", stateURL.path])

        XCTAssertTrue(
            result.output.contains("recovery: state.newer-schema-v7-recent.json"), result.output)
    }

    /// And an old one must NOT be, on every invocation, forever. Sessions are
    /// gone after a day, so a quarantine older than that cannot be hiding
    /// anything the current list should have shown, and a warning that never
    /// stops is one the user learns to skip.
    func testStatusStaysSilentAboutAnOldQuarantine() throws {
        let quarantine = directory.appendingPathComponent("state.corrupt-old.json")
        try Data("{}".utf8).write(to: quarantine)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-48 * 3600)],
            ofItemAtPath: quarantine.path)

        let result = try run(["status", "--state", stateURL.path])

        XCTAssertFalse(result.output.contains("state.corrupt-old.json"), result.output)
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: quarantine.path),
            "the alarm expires, the file never does")
    }

    func testStatusWithEmptyStateReportsNoSessions() throws {
        let result = try run(["status", "--state", stateURL.path])
        XCTAssertEqual(result.status, 0)
        XCTAssertTrue(result.output.contains("no sessions"))
    }

    func testStateCompatibilityAcceptsMissingAndCurrentState() throws {
        var result = try run(["state-compatibility", "--state", stateURL.path])
        XCTAssertEqual(result.status, 0)
        XCTAssertTrue(result.output.contains("\"compatible\":true"), result.output)

        let data = try JSONEncoder().encode(MonitorState.empty)
        try data.write(to: stateURL)
        result = try run(["state-compatibility", "--state", stateURL.path])
        XCTAssertEqual(result.status, 0)
        XCTAssertTrue(result.output.contains("\"state\":\"readable\""), result.output)
    }

    func testStateCompatibilityRejectsNewerSchemaWithoutMovingIt() throws {
        let original = Data(
            "{\"schemaVersion\":\(MonitorState.currentSchemaVersion + 1)}".utf8)
        try original.write(to: stateURL)

        let result = try run(["state-compatibility", "--state", stateURL.path])

        XCTAssertEqual(result.status, 3)
        XCTAssertTrue(result.output.contains("newer than supported schema"), result.output)
        XCTAssertEqual(try Data(contentsOf: stateURL), original)
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: directory.path),
            ["state.json"],
            "compatibility preflight must not quarantine or back up state")
    }

    func testTrackingStatusCountsHiddenSessionsWithoutExposingIdentifiers() throws {
        try startServe()
        for name in ["SessionStart", "UserPromptSubmit"] {
            let result = try run(["relay", "--socket", socketPath], stdin: hookJSON(name))
            XCTAssertEqual(result.status, 0)
        }
        try waitForStatus(containing: "e2e-project")
        let end = try run(["relay", "--socket", socketPath], stdin: hookJSON("SessionEnd"))
        XCTAssertEqual(end.status, 0)
        try waitForStatus(containing: "no sessions")
        let result = try run([
            "tracking", "status", "--json", "--state", stateURL.path,
            "--socket", socketPath, "--provider-home", directory.path,
        ])
        XCTAssertEqual(result.status, 0)
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(result.output.utf8)) as? [String: Any])
        let counts = try XCTUnwrap(object["shadowVisibility"] as? [String: [String: Int]])
        XCTAssertEqual(counts["claude-code"]?["closed"], 1)
        let fusion = try XCTUnwrap(object["fusionVisibility"] as? [String: [String: Int]])
        XCTAssertEqual(fusion["claude-code"]?["closed"], 1)
        XCTAssertEqual(object["scanPreviewBasis"] as? String, "emptyLedger")
        XCTAssertFalse(result.output.contains("sess-e2e"))
        XCTAssertFalse(result.output.contains("e2e-project"))
    }

    func testTrackingStatusJSONIsStructuralAndWorksWithoutState() throws {
        let result = try run([
            "tracking", "status", "--json",
            "--state", stateURL.path,
            "--socket", socketPath,
            "--provider-home", directory.path,
            "--settings", directory.appendingPathComponent("claude.json").path,
        ])
        XCTAssertEqual(result.status, 0)
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(result.output.utf8))
                as? [String: Any])
        XCTAssertEqual(
            object["schemaVersion"] as? Int,
            MonitorState.currentSchemaVersion)
        XCTAssertEqual((object["sessions"] as? [Any])?.count, 0)
        XCTAssertEqual(object["scanPreview"] as? [String: Int], ["selected": 0, "deferred": 0])
        XCTAssertEqual(object["shadowVisibility"] as? [String: [String: Int]], [:])
        let providers = try XCTUnwrap(object["providers"] as? [[String: Any]])
        // Full catalog: installer-backed + catalog-only adapters.
        XCTAssertEqual(providers.count, AIProviderCatalog.all.count)
        // Presence detection runs for every row, installer-backed or not.
        for provider in providers {
            XCTAssertNotNil(
                provider["clientDetected"] as? Bool,
                "clientDetected must be a boolean on \(provider["provider"] ?? "?")")
        }
        let byID = Dictionary(
            uniqueKeysWithValues: providers.compactMap { row -> (String, [String: Any])? in
                guard let id = row["provider"] as? String else { return nil }
                return (id, row)
            })
        let claude = try XCTUnwrap(byID["claude-code"])
        let claudeChannels = try XCTUnwrap(claude["channels"] as? [String: Any])
        XCTAssertEqual(claudeChannels["autoInstaller"] as? Bool, true)
        XCTAssertEqual(claudeChannels["localSource"] as? String, "verified")
        XCTAssertEqual(claudeChannels["defaultRelayNeedsProviderFlag"] as? Bool, false)
        let claudeSource = try XCTUnwrap(claude["localSource"] as? [String: Any])
        XCTAssertEqual(claudeSource["verification"] as? String, "verifiedOnReferenceMachine")
        XCTAssertEqual(claudeSource["rosterReadable"] as? Bool, false)
        XCTAssertEqual(claudeSource["sessionCount"] as? Int, 0)
        XCTAssertEqual(claudeSource["subagentsExcluded"] as? Int, 0)
        XCTAssertEqual(claudeSource["headersUnclassified"] as? Int, 0)
        XCTAssertEqual(claudeSource["backgroundShellHolders"] as? Int, 0)

        let grok = try XCTUnwrap(byID["grok"])
        let grokChannels = try XCTUnwrap(grok["channels"] as? [String: Any])
        XCTAssertEqual(grokChannels["autoInstaller"] as? Bool, true)
        XCTAssertEqual(grokChannels["localSource"] as? String, "paths")
        XCTAssertEqual(grokChannels["defaultRelayNeedsProviderFlag"] as? Bool, true)
        let grokSource = try XCTUnwrap(grok["localSource"] as? [String: Any])
        XCTAssertEqual(grokSource["verification"] as? String, "pathsVerifiedOnly")
        // Empty temp home: Grok client not detected, no install hint.
        XCTAssertEqual(grok["state"] as? String, "notDetected")
        XCTAssertNil(grok["hint"])

        let codex = try XCTUnwrap(byID["codex"])
        let codexHealth = try XCTUnwrap(codex["channelHealth"] as? [[String: Any]])
        XCTAssertEqual(codexHealth.count, 5)
        XCTAssertEqual(
            Set(codexHealth.compactMap { $0["channel"] as? String }),
            Set([
                "hooks", "otel", "controlledRuntime", "localRecovery",
                "processLiveness",
            ]))
        XCTAssertTrue(
            codexHealth.allSatisfy {
                ($0["evidenceCount"] as? Int) == 0
                    && $0["lastObservedAt"] is NSNull
            })

        let qwen = try XCTUnwrap(byID["qwen-code"])
        XCTAssertEqual(qwen["state"] as? String, "notDetected")
        let qwenChannels = try XCTUnwrap(qwen["channels"] as? [String: Any])
        XCTAssertEqual(qwenChannels["autoInstaller"] as? Bool, true)

        // Detected Grok home without managed hooks → missing + German hint.
        try FileManager.default.createDirectory(
            at: directory.appendingPathComponent(".grok"),
            withIntermediateDirectories: true)
        let missingResult = try run([
            "tracking", "status", "--json",
            "--state", stateURL.path,
            "--socket", socketPath,
            "--provider-home", directory.path,
            "--settings", directory.appendingPathComponent("claude.json").path,
        ])
        XCTAssertEqual(missingResult.status, 0)
        let missingObject = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(missingResult.output.utf8))
                as? [String: Any])
        let missingProviders = try XCTUnwrap(missingObject["providers"] as? [[String: Any]])
        let missingGrok = try XCTUnwrap(
            missingProviders.first { $0["provider"] as? String == "grok" })
        XCTAssertEqual(missingGrok["state"] as? String, "missing")
        XCTAssertEqual(missingGrok["hint"] as? String, "Hooks unter ~/.grok/hooks fehlen")

        let receiver = try XCTUnwrap(object["receiver"] as? [String: Any])
        XCTAssertEqual(receiver["listening"] as? Bool, false)
    }

    func testTrackingShadowProviderFilterReadsOnlyCodexLog() throws {
        let codexLog = stateURL.deletingLastPathComponent()
            .appendingPathComponent("fusion-shadow-codex.json")
        let globalLog = stateURL.deletingLastPathComponent()
            .appendingPathComponent("fusion-shadow.json")
        let record: [String: Any] = [
            "at": "2026-08-09T10:00:00Z",
            "comparedSessions": 2,
            "activityDifferences": 1,
            "confidenceDifferences": 0,
            "lifecycleDifferences": 0,
            "conflictDifferences": 0,
        ]
        try JSONSerialization.data(withJSONObject: [record]).write(to: codexLog)
        try JSONSerialization.data(withJSONObject: []).write(to: globalLog)

        let result = try run([
            "tracking", "shadow", "--provider", "codex", "--json",
            "--state", stateURL.path,
        ])
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(result.output.utf8))
                as? [String: Any])

        XCTAssertEqual(result.status, 1)
        XCTAssertEqual(object["provider"] as? String, "codex")
        XCTAssertEqual(object["records"] as? Int, 1)
        XCTAssertEqual(object["activityDifferences"] as? Int, 1)
    }

    func testTrackingSelfTestOfflineIsMachineReadable() throws {
        let result = try run([
            "tracking", "self-test", "--provider", "codex",
            "--state", stateURL.path,
            "--socket", socketPath,
            "--provider-home", directory.path,
            "--settings", directory.appendingPathComponent("claude.json").path,
        ])
        XCTAssertEqual(result.status, 1)
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(result.output.utf8))
                as? [String: Any])
        XCTAssertEqual(object["ok"] as? Bool, false)
        XCTAssertEqual(object["provider"] as? String, "codex")
        XCTAssertEqual(object["receiver"] as? String, "unavailable")
    }

    func testLaunchRejectsUnsupportedProviderWithoutSideEffects() throws {
        let result = try run([
            "launch", "--provider", "gemini-cli", "--cwd", directory.path,
        ])
        XCTAssertEqual(result.status, 1)
        XCTAssertTrue(result.output.contains("codex|kimi"))
    }

    func testProvidersListsEverySupportedVendorAndHonestCoverage() throws {
        let result = try run(["providers"])

        XCTAssertEqual(result.status, 0)
        for expected in [
            "Anthropic", "OpenAI", "Google", "xAI", "Moonshot AI",
            "Alibaba", "DeepSeek", "Zhipu AI", "Meta", "Mistral AI",
        ] {
            XCTAssertTrue(result.output.contains(expected), expected)
        }
        XCTAssertTrue(result.output.contains("external-events-only"))
        XCTAssertTrue(result.output.contains("turn-completion-only"))
    }

    /// `--integrations` adds the read-only status column without changing the
    /// default eight columns. An installer-backed provider reports its real
    /// status, never `none`; a catalog entry without an installer reports
    /// `none`, never a fabricated status.
    func testProvidersIntegrationsColumnIsReadOnlyAndHonest() throws {
        let plain = try run(["providers"] + hookIsolation)
        XCTAssertEqual(plain.status, 0)
        for row in plain.output.split(separator: "\n") {
            XCTAssertEqual(row.split(separator: "\t").count, 8, "default output stays eight columns")
        }

        let result = try run(["providers", "--integrations"] + hookIsolation)
        XCTAssertEqual(result.status, 0)
        let rows = result.output.split(separator: "\n").map { $0.split(separator: "\t") }
        XCTAssertEqual(rows.count, AIProviderCatalog.all.count)
        for row in rows {
            XCTAssertEqual(row.count, 9, "\(row)")
            let id = String(row[0])
            let state = String(row[8])
            if row[4] == "yes" {
                XCTAssertNotEqual(state, "none", "an installer-backed provider needs a status: \(id)")
            } else {
                XCTAssertEqual(state, "none", "no installer means no status: \(id)")
            }
        }
    }

    func testHookEventsFlowEndToEnd() throws {
        try startServe()

        var result = try run(["relay", "--socket", socketPath], stdin: hookJSON("SessionStart"))
        XCTAssertEqual(result.status, 0)
        try waitForStatus(containing: "e2e-project")

        result = try run(
            ["relay", "--socket", socketPath],
            stdin: hookJSON("UserPromptSubmit", extra: ["prompt": "SECRET-PROMPT"]))
        XCTAssertEqual(result.status, 0)
        try waitForStatus(containing: "🔴")

        // The real Claude Code hook for a blocking ask is PermissionRequest,
        // not a free-text Notification message: the mapper classifies it
        // unconditionally by hook name, never by guessing from text.
        result = try run(
            ["relay", "--socket", socketPath],
            stdin: hookJSON(
                "PermissionRequest",
                extra: [
                    "tool_name": "Bash",
                    "command": "SECRET-COMMAND-TEXT",
                ]))
        XCTAssertEqual(result.status, 0)
        try waitForStatus(containing: "🟡")

        // The matching PostToolUse is what tells AISM the prompt was
        // answered: Claude Code has no dedicated resolution hook. It resolves
        // back to "working" (🔴), the same colour as before the prompt, not
        // "finished" (🟢) — only Stop produces that.
        result = try run(
            ["relay", "--socket", socketPath],
            stdin: hookJSON("PostToolUse", extra: ["tool_name": "Bash"]))
        XCTAssertEqual(result.status, 0)
        try waitForStatus(containing: "🔴")

        result = try run(["relay", "--socket", socketPath], stdin: hookJSON("Stop"))
        XCTAssertEqual(result.status, 0)
        try waitForStatus(containing: "🟢")

        // Acceptance: persistence never contains prompt, command or transcript content.
        let persisted = try String(contentsOf: stateURL, encoding: .utf8)
        XCTAssertFalse(persisted.contains("SECRET-PROMPT"))
        XCTAssertFalse(persisted.contains("SECRET-COMMAND-TEXT"))
        XCTAssertFalse(persisted.contains("transcript"))
    }

    /// The installed flag applies only to native payloads missing an event name.
    func testDeclaredHookEventFillsAnAbsentPayloadName() throws {
        try startServe()
        let args: [String] = ["--socket", socketPath, "--provider", "antigravity", "--hook-event", "SessionStart"]

        let refused = try run(
            ["relay"] + args,
            stdin: Data(#"{"conversationId":"c-conflict","hook_event_name":"Stop"}"#.utf8))
        XCTAssertEqual(refused.status, 0)
        let nonNative = try run(
            ["relay"] + args,
            stdin: Data(#"{"session_id":"s-nonnative"}"#.utf8))
        XCTAssertEqual(nonNative.status, 0)

        let filled = try run(
            ["relay"] + args,
            stdin: Data(#"{"conversationId":"c-cli"}"#.utf8))
        XCTAssertEqual(filled.status, 0)
        XCTAssertEqual(filled.output, "{}\n")

        let standalone = try run(
            executable: relayBinaryURL, arguments: args,
            stdin: Data(#"{"conversationId":"c-relay"}"#.utf8))
        XCTAssertEqual(standalone.status, 0)
        XCTAssertEqual(standalone.output, "{}\n")
        try waitForState(containing: "c-relay")
        let persisted = try String(contentsOf: stateURL, encoding: .utf8)
        XCTAssertTrue(persisted.contains("c-cli"))
        XCTAssertFalse(persisted.contains("c-conflict"))
        XCTAssertFalse(persisted.contains("s-nonnative"))
    }

    /// Antigravity reads a decision back from a hook handler. A missing answer
    /// there can block the very calls AISM watches, so the relay answers the
    /// observation-safe `allow` and nothing that approves or extends a turn.
    func testAntigravityDecisionEventsAnswerAllow() throws {
        let stop = try run(
            [
                "relay", "--socket", socketPath, "--provider", "antigravity",
                "--hook-event", "Stop",
            ],
            stdin: Data(#"{"conversationId":"c-e2e","fullyIdle":true,"terminationReason":"model_stop"}"#.utf8))
        XCTAssertEqual(stop.status, 0)
        XCTAssertEqual(stop.output, "{\"decision\":\"allow\"}\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: socketPath + ".spool.ndjson"))

        let preToolUse = try run(
            [
                "relay", "--socket", socketPath + ".ask", "--provider", "antigravity",
                "--hook-event", "PreToolUse",
            ],
            stdin: Data(#"{"conversationId":"c-e2e","toolCall":{"name":"ask_permission"}}"#.utf8))
        XCTAssertEqual(preToolUse.status, 0)
        XCTAssertEqual(preToolUse.output, "{\"decision\":\"allow\"}\n")
    }

    /// Even when a payload cannot be parsed, documented decision events still
    /// answer `"allow"` so an unexpected payload never blocks a user prompt,
    /// while undefined events answer `{}`.
    func testAntigravityUnreadablePayloadAnswersOnlyDocumentedDecisions() throws {
        let preToolUse = try run(
            [
                "relay", "--socket", socketPath, "--provider", "antigravity",
                "--hook-event", "PreToolUse",
            ],
            stdin: Data("not json".utf8))
        XCTAssertEqual(preToolUse.status, 0)
        XCTAssertEqual(preToolUse.output, "{\"decision\":\"allow\"}\n")

        let permission = try run(
            [
                "relay", "--socket", socketPath + ".perm", "--provider", "antigravity",
                "--hook-event", "PermissionRequest",
            ],
            stdin: Data("not json".utf8))
        XCTAssertEqual(permission.status, 0)
        XCTAssertEqual(permission.output, "{}\n", "an undefined event never gets a decision")
    }

    /// The Antigravity answer must never appear for another provider, and the
    /// `--hook-event` flag must not manufacture an event for one either.
    func testDeclaredHookEventStaysAntigravityOnly() throws {
        try startServe()
        let result = try run(
            [
                "relay", "--socket", socketPath, "--provider", "claude-code",
                "--hook-event", "Stop",
            ],
            stdin: Data(#"{"session_id":"s-e2e"}"#.utf8))
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.output, "", "another provider parses no stdout")
        let marker = hookJSON("UserPromptSubmit", extra: ["session_id": "live-marker"])
        XCTAssertEqual(try run(["relay", "--socket", socketPath], stdin: marker).status, 0)
        try waitForState(containing: "live-marker")
        XCTAssertFalse(try String(contentsOf: stateURL, encoding: .utf8).contains("s-e2e"))
    }

    func testDeclaredHookEventDoesNotResurrectMalformedEventNames() throws {
        try startServe()
        let result = try run(
            [
                "relay", "--socket", socketPath, "--provider", "antigravity",
                "--hook-event", "Stop",
            ],
            stdin: Data(#"{"session_id":"sess-e2e","hook_event_name":123}"#.utf8))
        XCTAssertEqual(result.status, 0)
        let marker = hookJSON("UserPromptSubmit", extra: ["session_id": "live-marker"])
        XCTAssertEqual(try run(["relay", "--socket", socketPath], stdin: marker).status, 0)
        try waitForState(containing: "live-marker")
        XCTAssertFalse(try String(contentsOf: stateURL, encoding: .utf8).contains("sess-e2e"))
    }

    func testOfflineRelayIsFastSilentAndExitsZero() throws {
        let start = Date()
        let result = try run(["relay", "--socket", socketPath], stdin: hookJSON("Stop"))
        XCTAssertEqual(result.status, 0)
        // Spec allows 1 s for the relay itself; the extra second covers
        // process spawn overhead in this black-box test.
        XCTAssertLessThan(Date().timeIntervalSince(start), 2.0)
        XCTAssertEqual(result.output, "")
    }

    func testQuitDiscardsHooksWithAStaleSocketAndRestartReceivesImmediately() throws {
        try startServe()
        let process = try XCTUnwrap(serveProcess)
        process.terminate()
        process.waitUntilExit()
        let savedState = try Data(contentsOf: stateURL)

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = socketPath.utf8CString
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: pathBytes.prefix($0.count).map { UInt8(bitPattern: $0) }) }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(fd, 0)
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        close(fd)
        XCTAssertEqual(bound, 0)

        let args: [String] = ["--socket", socketPath, "--provider", "claude-code"]
        try assertExitsWithOpenStdin(executable: binaryURL, arguments: ["relay"] + args)
        try assertExitsWithOpenStdin(executable: relayBinaryURL, arguments: args)
        let emit = try run(["emit"] + args + ["--event", "finished", "--session", "offline-emit"])
        XCTAssertEqual(emit.status, 0)
        XCTAssertEqual(try run(["relay"] + args, stdin: hookJSON("Stop", extra: ["session_id": "offline-cli"])).status, 0)
        XCTAssertEqual(
            try run(
                executable: relayBinaryURL, arguments: args,
                stdin: hookJSON("Stop", extra: ["session_id": "offline-relay"])
            ).status, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: socketPath + ".spool.ndjson"))
        XCTAssertEqual(try Data(contentsOf: stateURL), savedState)

        XCTAssertEqual(unlink(socketPath), 0)
        try startServe()
        XCTAssertEqual(try run(["relay"] + args, stdin: hookJSON("UserPromptSubmit")).status, 0)
        try waitForState(containing: "sess-e2e")
        let persisted = try String(contentsOf: stateURL, encoding: .utf8)
        XCTAssertFalse(persisted.contains("offline-emit"))
        XCTAssertFalse(persisted.contains("offline-cli"))
        XCTAssertFalse(persisted.contains("offline-relay"))
    }

    private func assertExitsWithOpenStdin(executable: URL, arguments: [String]) throws {
        // nosemgrep: aism-process-construction -- test runs built relay binaries with an unreadable input pipe
        let child = Process()
        let stdin = Pipe()
        let readFD = dup(stdin.fileHandleForReading.fileDescriptor)
        XCTAssertGreaterThanOrEqual(readFD, 0)
        defer { close(readFD) }
        let marker = Data("unread hook input".utf8)
        try stdin.fileHandleForWriting.write(contentsOf: marker)
        child.executableURL = executable
        child.arguments = arguments
        child.standardInput = stdin
        try child.run()
        let deadline = Date().addingTimeInterval(2)
        while child.isRunning && Date() < deadline {
            usleep(5_000)
        }
        XCTAssertFalse(child.isRunning, "an offline relay must exit with its input pipe still open")
        try stdin.fileHandleForWriting.close()
        child.waitUntilExit()
        XCTAssertEqual(child.terminationStatus, 0)

        var retained = [UInt8](repeating: 0, count: marker.count)
        XCTAssertEqual(read(readFD, &retained, retained.count), marker.count)
        XCTAssertEqual(Data(retained), marker)
    }

    private func waitForState(containing needle: String) throws {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if (try? String(contentsOf: stateURL, encoding: .utf8))?.contains(needle) == true { return }
            usleep(20_000)
        }
        XCTFail("persisted state never contained \(needle)")
    }

    /// Isolated `--provider-home` must be the only local-source root `serve`
    /// scans, including the background-agent path that watches directories.
    func testServeHonorsProviderHomeForBackgroundActivity() throws {
        // nosemgrep: aism-process-construction -- test spawns /bin/sleep as a placeholder child
        let sleeper = Process()
        sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
        sleeper.arguments = ["180"]
        try sleeper.run()
        defer {
            sleeper.terminate()
            sleeper.waitUntilExit()
        }

        let sessionID = "synth-background-session"
        let cwd = directory.appendingPathComponent("synth-project").path
        let claude = directory.appendingPathComponent(".claude")
        let sessionsDir = claude.appendingPathComponent("sessions")
        let slug = cwd.replacingOccurrences(of: "/", with: "-")
        let projectDir = claude.appendingPathComponent("projects")
            .appendingPathComponent(slug)
        let subagentsDir =
            projectDir
            .appendingPathComponent(sessionID)
            .appendingPathComponent("subagents")
        try FileManager.default.createDirectory(
            at: sessionsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: subagentsDir, withIntermediateDirectories: true)

        let roster: [String: Any] = [
            "pid": sleeper.processIdentifier,
            "sessionId": sessionID,
            "cwd": cwd,
            "startedAt": Date().timeIntervalSince1970 * 1_000,
        ]
        try JSONSerialization.data(withJSONObject: roster).write(
            to: sessionsDir.appendingPathComponent(
                "\(sleeper.processIdentifier).json"))

        func writeJSONL(_ object: [String: Any], to url: URL) throws {
            var data = try JSONSerialization.data(withJSONObject: object)
            data.append(0x0A)
            try data.write(to: url)
        }
        try writeJSONL(
            [
                "type": "assistant",
                "timestamp": "2026-07-26T13:52:34.661Z",
                "isSidechain": false,
                "message": [
                    "role": "assistant",
                    "stop_reason": "end_turn",
                    "content": [
                        ["type": "text", "text": "SYNTHETIC-ACCEPTANCE"]
                    ],
                ],
            ], to: projectDir.appendingPathComponent("\(sessionID).jsonl"))
        try writeJSONL(
            [
                "type": "assistant",
                "timestamp": "2026-07-26T13:52:34.661Z",
                "content": "SYNTHETIC-ACCEPTANCE",
            ], to: subagentsDir.appendingPathComponent("agent-x.jsonl"))

        let settingsURL = directory.appendingPathComponent("settings.json")
        try Data("{}\n".utf8).write(to: settingsURL)
        let otlpPort = UInt16.random(in: 45_000...55_000)

        // nosemgrep: aism-process-construction -- test starts the built aism serve with fixed isolated argv
        let process = Process()
        process.executableURL = binaryURL
        process.arguments = addingTestIsolation(to: [
            "serve",
            "--socket", socketPath,
            "--state", stateURL.path,
            "--settings", settingsURL.path,
            "--provider-home", directory.path,
            "--otlp-port", "\(otlpPort)",
        ])
        try process.run()
        serveProcess = process
        let socketDeadline = Date().addingTimeInterval(5)
        while !FileManager.default.fileExists(atPath: socketPath) {
            if Date() > socketDeadline {
                XCTFail("serve did not create socket")
                return
            }
            usleep(20_000)
        }

        let deadline = Date().addingTimeInterval(10)
        var last = ""
        while Date() < deadline {
            last = try statusOutput()
            if last.contains("🔵"),
                last.contains("turnFinished"),
                last.contains("synth-project")
            {
                break
            }
            usleep(50_000)
        }
        XCTAssertTrue(last.contains("🔵"), last)
        XCTAssertTrue(last.contains("turnFinished"), last)
        XCTAssertTrue(last.contains("synth-project"), last)

        let persisted = try String(contentsOf: stateURL, encoding: .utf8)
        XCTAssertFalse(persisted.contains("SYNTHETIC-ACCEPTANCE"), persisted)
    }

    /// `sources` is a read-only diagnostic: no socket, no state, and it must
    /// state each adapter's verification level rather than implying uniform
    /// coverage.
    func testSourcesReportsEveryAdapterWithItsVerificationLevel() throws {
        let result = try run(["sources"])
        XCTAssertEqual(result.status, 0)
        XCTAssertTrue(result.output.contains("claude-code\tverifiedOnReferenceMachine"))
        XCTAssertTrue(result.output.contains("codex\tverifiedOnReferenceMachine"))
        XCTAssertTrue(result.output.contains("kimi-code\tpathsVerifiedOnly"))
        XCTAssertTrue(result.output.contains("qwen-code\tpathsVerifiedOnly"))
        XCTAssertTrue(result.output.contains("grok\tpathsVerifiedOnly"))
        XCTAssertTrue(result.output.contains("opencode\tpathsVerifiedOnly"))
        XCTAssertTrue(result.output.contains("mimo-code\tpathsVerifiedOnly"))
        XCTAssertTrue(result.output.contains("muse-code\tpathsVerifiedOnly"))
        XCTAssertTrue(result.output.contains("antigravity\tpathsVerifiedOnly"))
        for declared in ["gemini-cli", "llama", "mistral-vibe", "deepseek", "glm"] {
            XCTAssertTrue(
                result.output.contains("\(declared)\tdeclaredUnverified"),
                "\(declared) must be shown as unverified, not silently omitted")
        }
        XCTAssertTrue(
            result.output.contains("cursor\tclientEventsOnly"),
            "cursor must be shown as a client-events-only provider")
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: stateURL.path),
            "a diagnostic must not create state")
    }

    func testSelfTestEchoesNonceAndCreatesNoSessionState() throws {
        try startServe()
        let start = Date()
        let result = try run(["self-test", "--socket", socketPath])
        XCTAssertEqual(result.status, 0)
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(result.output.utf8)) as? [String: Any])
        XCTAssertEqual(object["ok"] as? Bool, true)
        XCTAssertNotNil(object["nonce"] as? String)
        XCTAssertEqual(
            try statusOutput().trimmingCharacters(in: .whitespacesAndNewlines),
            "no sessions")
        if FileManager.default.fileExists(atPath: stateURL.path) {
            let state = try String(contentsOf: stateURL, encoding: .utf8)
            XCTAssertFalse(state.contains("providerSessionID"))
            XCTAssertFalse(state.contains("healthProbe"))
        }
    }

    func testSelfTestOfflineFailsFastWithMachineReadableReason() throws {
        let start = Date()
        let result = try run(["self-test", "--socket", socketPath])
        XCTAssertEqual(result.status, 1)
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(result.output.utf8)) as? [String: Any])
        XCTAssertEqual(object["ok"] as? Bool, false)
        XCTAssertEqual(object["reason"] as? String, "connection_failed")
    }

    func testInstallAndUninstallHooksRoundTrip() throws {
        let settingsURL = directory.appendingPathComponent("settings.json")
        try Data(#"{"model": "opus"}"#.utf8).write(to: settingsURL)

        var result = try run(
            [
                "install-hooks", "--settings", settingsURL.path,
                "--relay-command", "/usr/local/bin/aism relay",
            ]
                + hookIsolation)
        XCTAssertEqual(result.status, 0)
        var settings = try String(contentsOf: settingsURL, encoding: .utf8)
        XCTAssertTrue(settings.contains("SessionStart"))
        XCTAssertTrue(settings.contains("/usr/local/bin/aism"))
        XCTAssertTrue(settings.contains("\"args\" : ["))
        XCTAssertTrue(settings.contains("\"relay\""))
        XCTAssertTrue(settings.contains("opus"))
        let installedOpenCode =
            directory
            .appendingPathComponent(".config/opencode/plugins/aism-session-monitor.js")
        let installedGrok =
            directory
            .appendingPathComponent(".grok/hooks/aism-session-monitor.json")
        try FileManager.default.createDirectory(
            at: installedOpenCode.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: installedGrok.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try Data("// aism-session-monitor-plugin-marker\n".utf8).write(
            to: installedOpenCode)
        try Data(#"{"hooks":{}}"#.utf8).write(to: installedGrok)
        XCTAssertTrue(FileManager.default.fileExists(atPath: installedOpenCode.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: installedGrok.path))

        result = try run(
            [
                "uninstall-hooks", "--settings", settingsURL.path,
                "--relay-command", "/usr/local/bin/aism relay",
            ]
                + hookIsolation)
        XCTAssertEqual(result.status, 0)
        settings = try String(contentsOf: settingsURL, encoding: .utf8)
        XCTAssertFalse(settings.contains("/usr/local/bin/aism"))
        XCTAssertTrue(settings.contains("opus"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: installedOpenCode.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: installedGrok.path))
    }

    func testInstallAfterUninstallRevokesTheOptOut() throws {
        let settingsURL = directory.appendingPathComponent("settings.json")
        try Data(#"{"model": "opus"}"#.utf8).write(to: settingsURL)

        let uninstall = try run(
            [
                "uninstall-hooks", "--settings", settingsURL.path,
                "--relay-command", "/usr/local/bin/aism relay",
            ] + hookIsolation)
        XCTAssertEqual(uninstall.status, 0, uninstall.output)
        XCTAssertTrue(PreferenceFileFixture.bool(optOutKey, at: preferencesFile))

        let install = try run(
            [
                "install-hooks", "--settings", settingsURL.path,
                "--relay-command", "/usr/local/bin/aism relay",
            ] + hookIsolation)

        XCTAssertEqual(install.status, 0, install.output)
        XCTAssertFalse(PreferenceFileFixture.bool(optOutKey, at: preferencesFile))
    }

    func testInstallRefusesUnreadableLegacyDecisionBeforeWritingHooks() throws {
        let settingsURL = directory.appendingPathComponent("settings.json")
        let original = Data(#"{"model": "opus"}"#.utf8)
        try original.write(to: settingsURL)
        try PreferenceFileFixture.write(
            [optOutKey: ["malformed": true]], to: legacyPreferencesFile)

        let install = try run([
            "install-hooks", "--settings", settingsURL.path,
            "--relay-command", "/usr/local/bin/aism relay",
            "--provider-home", directory.path,
            "--preferences-file", preferencesFile.path,
            "--legacy-preferences-file", legacyPreferencesFile.path,
        ])

        XCTAssertNotEqual(install.status, 0, install.output)
        XCTAssertTrue(install.output.contains("unreadable"), install.output)
        XCTAssertEqual(try Data(contentsOf: settingsURL), original)
    }

    func testExplicitProviderEventsFlowForAllRequestedVendors() throws {
        try startServe()
        let providers = AIProviderCatalog.all.map(\.id)

        for (index, provider) in providers.enumerated() {
            let result = try run([
                "emit", "--socket", socketPath,
                "--provider", provider,
                "--session", "session-\(index)",
                "--event", "working",
                "--cwd", "/tmp/provider-\(index)",
                "--workspace-root", "/tmp/provider-\(index)",
            ])
            XCTAssertEqual(result.status, 0, provider)
        }

        let deadline = Date().addingTimeInterval(5)
        var persisted = ""
        while Date() < deadline {
            persisted = (try? String(contentsOf: stateURL, encoding: .utf8)) ?? ""
            if providers.allSatisfy({ persisted.contains("\"provider\":\"\($0)\"") }) { break }
            // State-based poll interval for the atomic state-file update.
            usleep(50_000)
        }
        for provider in providers {
            XCTAssertTrue(persisted.contains("\"provider\":\"\(provider)\""), provider)
        }
        XCTAssertFalse(persisted.contains("prompt"))
        XCTAssertFalse(persisted.contains("answer"))

        for (index, provider) in providers.enumerated() {
            let result = try run([
                "emit", "--socket", socketPath,
                "--provider", provider,
                "--session", "session-\(index)",
                "--event", "ended",
            ])
            XCTAssertEqual(result.status, 0, provider)
        }

        let hiddenDeadline = Date().addingTimeInterval(5)
        var visible = try statusOutput()
        while Date() < hiddenDeadline, !visible.contains("no sessions") {
            usleep(50_000)
            visible = try statusOutput()
        }
        XCTAssertTrue(visible.contains("no sessions"), visible)
    }

    /// Real OpenCode order, measured on the reference machine 2026-08-27:
    /// the session starts without a model, the model is attached right after,
    /// and the first working event carries it. The identity must reach
    /// persisted state from the working event, with the vendor derived from
    /// the model-id prefix.
    func testOpenCodeModelFromTheFirstWorkingEventReachesState() throws {
        try startServe()
        var result = try run([
            "emit", "--socket", socketPath,
            "--provider", "opencode",
            "--session", "opencode-model-probe",
            "--event", "start",
            "--cwd", "/tmp/opencode-model",
        ])
        XCTAssertEqual(result.status, 0)
        result = try run([
            "emit", "--socket", socketPath,
            "--provider", "opencode",
            "--session", "opencode-model-probe",
            "--event", "working",
            "--model", "glm-5.3-flash",
        ])
        XCTAssertEqual(result.status, 0)

        let deadline = Date().addingTimeInterval(5)
        var persisted = ""
        while Date() < deadline {
            persisted = (try? String(contentsOf: stateURL, encoding: .utf8)) ?? ""
            if persisted.contains("zhipu") { break }
            usleep(50_000)
        }
        XCTAssertTrue(persisted.contains("\"provider\":\"opencode\""))
        XCTAssertTrue(
            persisted.contains("glm-5.3-flash"),
            "the structured model token must reach state on the working event")
        XCTAssertTrue(
            persisted.contains("zhipu"),
            "the vendor is derived from the model-id prefix")
    }

    func testNativeGrokCamelCaseHookFlowsThroughRelayWithoutContent() throws {
        try startServe()
        let payload = try JSONSerialization.data(withJSONObject: [
            "hookEventName": "UserPromptSubmit",
            "sessionId": "grok-e2e",
            "cwd": "/tmp/grok-project",
            "workspaceRoot": "/tmp/grok-project",
            "prompt": "GROK-E2E-SECRET",
        ])

        let result = try run(
            ["relay", "--provider", "grok", "--socket", socketPath],
            stdin: payload)
        XCTAssertEqual(result.status, 0)
        try waitForStatus(containing: "grok-project")

        let persisted = try String(contentsOf: stateURL, encoding: .utf8)
        XCTAssertTrue(persisted.contains("\"provider\":\"grok\""))
        XCTAssertFalse(persisted.contains("GROK-E2E-SECRET"))
    }

    /// Muse clears the hook environment down to a small inherited set. None of
    /// the variables the host locator reads are in it, so the event must land
    /// without a guessed terminal or editor.
    func testMuseRelayRoundTripInStrippedEnvironmentLandsWithoutAFalseHost() throws {
        try startServe()
        let environment = museHookEnvironment()
        for key in environment.keys {
            XCTAssertNotEqual(key, "TERM_PROGRAM")
            XCTAssertFalse(key.hasPrefix("VSCODE_"))
            XCTAssertNotEqual(key, "TMUX")
            XCTAssertFalse(key.hasPrefix("KITTY_"))
        }
        let payload = try JSONSerialization.data(withJSONObject: [
            "hook_event_name": "UserPromptSubmit",
            "session_id": "muse-e2e",
            "cwd": "/tmp/muse-e2e-project",
            "prompt": "MUSE-E2E-SECRET",
            "turn_id": "turn-secret",
            "model": "muse-spark-1.3",
        ])

        let result = try run(
            executable: binaryURL,
            arguments: addingTestIsolation(to: [
                "relay", "--provider", "muse-code", "--socket", socketPath,
            ]),
            stdin: payload,
            environment: environment)
        XCTAssertEqual(result.status, 0, result.output)
        try waitForStatus(containing: "muse-e2e-project")

        let persisted = try String(contentsOf: stateURL, encoding: .utf8)
        XCTAssertTrue(persisted.contains("\"provider\":\"muse-code\""))
        XCTAssertTrue(persisted.contains("muse-e2e"))
        XCTAssertFalse(persisted.contains("MUSE-E2E-SECRET"))
        XCTAssertFalse(persisted.contains("turn-secret"))
        let state = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(persisted.utf8)) as? [String: Any])
        assertNoHostIdentity(in: state)
    }

    /// The variables Muse keeps (F9). `TERM` is present; the host-locator
    /// variables are not.
    private func museHookEnvironment() -> [String: String] {
        [
            "HOME": directory.path,
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "USER": NSUserName(),
            "LOGNAME": NSUserName(),
            "TMPDIR": NSTemporaryDirectory(),
            "TEMP": NSTemporaryDirectory(),
            "TMP": NSTemporaryDirectory(),
            "SHELL": "/bin/zsh",
            "LANG": "C",
            "LC_ALL": "C",
            "TERM": "xterm-256color",
            "MUSE_SESSION_ID": "muse-e2e",
            "MUSE_THREAD_ID": "thread-e2e",
        ]
    }

    private func assertNoHostIdentity(in value: Any, file: StaticString = #filePath, line: UInt = #line) {
        if let object = value as? [String: Any] {
            XCTAssertNil(object["hostProgram"], file: file, line: line)
            XCTAssertNil(object["hostWindowToken"], file: file, line: line)
            for child in object.values {
                assertNoHostIdentity(in: child, file: file, line: line)
            }
        } else if let list = value as? [Any] {
            for child in list {
                assertNoHostIdentity(in: child, file: file, line: line)
            }
        }
    }

    func testUnknownCommandExitsNonZero() throws {
        let result = try run(["definitely-not-a-command"])
        XCTAssertNotEqual(result.status, 0)
        XCTAssertTrue(result.output.contains("usage"))
    }

    /// The usage text must name every client in the catalog, so a new provider
    /// cannot ship without a discoverable `--provider` value.
    func testUsageNamesEveryCatalogProvider() throws {
        let result = try run(["definitely-not-a-command"])
        for id in AIProviderCatalog.all.map(\.id) {
            XCTAssertTrue(result.output.contains(id), "usage does not name \(id)")
        }
    }

    func testStatusShowsUncertainWhenServeIsDown() throws {
        try startServe()
        var result = try run(["relay", "--socket", socketPath], stdin: hookJSON("SessionStart"))
        XCTAssertEqual(result.status, 0)
        result = try run(["relay", "--socket", socketPath], stdin: hookJSON("UserPromptSubmit"))
        XCTAssertEqual(result.status, 0)
        try waitForStatus(containing: "🔴")  // working while serve is up

        // Simulate a crash/reboot: serve dies; its persisted live session remains.
        serveProcess?.terminate()
        serveProcess?.waitUntilExit()
        serveProcess = nil

        // A standalone status must not present the dead session as working.
        let status = try run(["status", "--state", stateURL.path, "--socket", socketPath]).output
        XCTAssertTrue(status.contains("⚪?"), "expected uncertain marker, got: \(status)")
        XCTAssertFalse(status.contains("🔴"))
    }

    /// "Seven conflict-free shadow days" is a release criterion. It has to be
    /// readable from the log, not asserted by hand.
    func testTrackingShadowReportsConflictFreeDaysFromTheLog() throws {
        let day: TimeInterval = 86_400
        let now = Date()
        let records = (0..<7).map { back -> [String: Any] in
            [
                "at": ISO8601DateFormatter().string(from: now.addingTimeInterval(-Double(back) * day)),
                "comparedSessions": 2,
                "activityDifferences": 0,
                "confidenceDifferences": 1,
                "lifecycleDifferences": 0,
                "conflictDifferences": 0,
            ]
        }
        try JSONSerialization.data(withJSONObject: records)
            .write(to: directory.appendingPathComponent("fusion-shadow.json"))

        let result = try run(["tracking", "shadow", "--state", stateURL.path, "--json"])

        XCTAssertEqual(result.status, 0, result.output)
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(result.output.utf8)) as? [String: Any])
        XCTAssertEqual(object["conflictFreeDays"] as? Int, 7)
        XCTAssertEqual(object["ok"] as? Bool, true)
        // Confidence divergence is expected after the V3 heartbeat fix and is
        // reported, but must not block the rollout.
        XCTAssertEqual(object["confidenceDifferences"] as? Int, 7)
    }

    func testTrackingShadowFailsWhenNoShadowDataExists() throws {
        let result = try run(["tracking", "shadow", "--state", stateURL.path, "--json"])

        XCTAssertEqual(result.status, 1)
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(result.output.utf8)) as? [String: Any])
        XCTAssertEqual(object["conflictFreeDays"] as? Int, 0)
        XCTAssertEqual(object["ok"] as? Bool, false)
    }

    func testRelayStaysFastWithAppKitLinked() throws {
        // The app binary now links AppKit/SwiftUI/Carbon. Merely linking must
        // not make the hook-fired relay path pay a GUI init cost. Measure a few
        // runs and assert the median is well under the 1 s spec budget.
        var times: [TimeInterval] = []
        for _ in 0..<5 {
            let start = Date()
            let result = try run(["relay", "--socket", socketPath], stdin: hookJSON("Stop"))
            XCTAssertEqual(result.status, 0)
            times.append(Date().timeIntervalSince(start))
        }
        times.sort()
        let median = times[times.count / 2]
        XCTAssertLessThan(median, 1.0, "relay regressed with AppKit linked: median \(median)s")
    }

    func testStatusLinesIncludeConfidenceAndLifecycle() throws {
        try startServe()
        let start = try run(["relay", "--socket", socketPath], stdin: hookJSON("SessionStart"))
        XCTAssertEqual(start.status, 0)
        let working = try run(["relay", "--socket", socketPath], stdin: hookJSON("UserPromptSubmit"))
        XCTAssertEqual(working.status, 0)
        try waitForStatus(containing: "🔴")

        let liveStatus = try run(["status", "--state", stateURL.path, "--socket", socketPath])
        XCTAssertEqual(liveStatus.status, 0)
        XCTAssertTrue(liveStatus.output.contains("exact"), liveStatus.output)
        XCTAssertTrue(liveStatus.output.contains("live"), liveStatus.output)

        serveProcess?.terminate()
        serveProcess?.waitUntilExit()
        serveProcess = nil

        let uncertainStatus = try run(["status", "--state", stateURL.path, "--socket", socketPath])
        XCTAssertEqual(uncertainStatus.status, 0)
        XCTAssertTrue(uncertainStatus.output.contains("⚪?"), uncertainStatus.output)
        XCTAssertTrue(uncertainStatus.output.contains("heuristic"), uncertainStatus.output)
        XCTAssertTrue(uncertainStatus.output.contains("stale"), uncertainStatus.output)
    }
}
