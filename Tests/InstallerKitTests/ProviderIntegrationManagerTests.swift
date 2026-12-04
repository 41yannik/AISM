import XCTest
@testable import InstallerKit

final class ProviderIntegrationManagerTests: XCTestCase {
    private var root: URL!
    private var paths: ProviderConfigurationPaths!
    private let relay = RelayInvocation(executable: "/Applications/AISM.app/Contents/MacOS/aism")

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-provider-config-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        paths = ProviderConfigurationPaths(root: root)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    /// The second production boundary for the DeepSeek/GLM rule: this is where
    /// AISM writes into a client's own configuration. A model vendor has no
    /// configuration to write into, so neither id may ever appear in a
    /// reconcile or uninstall run — not even as `.notDetected`, which would
    /// still present it as a client AISM knows how to configure.
    func testReconcileAndUninstallNeverNameAModelVendorAsAClient() {
        let reconciled = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay
        ).map(\.provider)
        let uninstalled = ProviderIntegrationManager.uninstallAll(
            paths: paths, relayInvocation: relay
        ).map(\.provider)

        for id in ["deepseek", "glm"] {
            XCTAssertFalse(reconciled.contains(id), "\(id) is a model vendor, not a client")
            XCTAssertFalse(uninstalled.contains(id), "\(id) is a model vendor, not a client")
        }
        XCTAssertEqual(
            reconciled,
            [
                "claude-code", "codex", "gemini-cli", "grok", "kimi-code", "qwen-code",
                "opencode", "mimo-code", "muse-code", "cursor", "antigravity",
                "cline", "droid", "mistral-vibe",
            ])
        XCTAssertEqual(uninstalled, reconciled)
    }

    func testGeminiMergePreservesForeignHooksAndIsIdempotent() throws {
        try FileManager.default.createDirectory(
            at: paths.gemini.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        let original = """
            {
              "theme": "dark",
              "hooks": {
                "SessionStart": [{
                  "matcher": "*",
                  "hooks": [{"name": "foreign", "type": "command", "command": "/bin/true"}]
                }]
              }
            }
            """
        try Data(original.utf8).write(to: paths.gemini)

        let first = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay)
        let gemini = try XCTUnwrap(first.first { $0.provider == "gemini-cli" })
        XCTAssertEqual(gemini.state, .configured)
        XCTAssertNotNil(gemini.backupFileName)

        let data = try Data(contentsOf: paths.gemini)
        let root = try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(root["theme"] as? String, "dark")
        let hooks = try XCTUnwrap(root["hooks"] as? [String: Any])
        let sessionStart = try XCTUnwrap(hooks["SessionStart"] as? [[String: Any]])
        let inner = sessionStart.flatMap { $0["hooks"] as? [[String: Any]] ?? [] }
        XCTAssertTrue(inner.contains { $0["name"] as? String == "foreign" })
        XCTAssertTrue(
            inner.contains {
                $0["name"] as? String == "aism-session-monitor"
            })

        let second = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay)
        XCTAssertEqual(
            second.first { $0.provider == "gemini-cli" }?.state,
            .unchanged)
    }

    func testQwenMergePreservesForeignHooksAndIsIdempotent() throws {
        try FileManager.default.createDirectory(
            at: paths.qwen.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        let original = """
            {
              "theme": "dark",
              "hooks": {
                "SessionStart": [{
                  "matcher": "*",
                  "hooks": [{"name": "foreign", "type": "command", "command": "/bin/true"}]
                }]
              }
            }
            """
        try Data(original.utf8).write(to: paths.qwen)

        let first = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay)
        let qwen = try XCTUnwrap(first.first { $0.provider == "qwen-code" })
        XCTAssertEqual(qwen.state, .configured)
        XCTAssertNotNil(qwen.backupFileName)

        let data = try Data(contentsOf: paths.qwen)
        let root = try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(root["theme"] as? String, "dark")
        let hooks = try XCTUnwrap(root["hooks"] as? [String: Any])
        let sessionStart = try XCTUnwrap(hooks["SessionStart"] as? [[String: Any]])
        let inner = sessionStart.flatMap { $0["hooks"] as? [[String: Any]] ?? [] }
        XCTAssertTrue(inner.contains { $0["name"] as? String == "foreign" })
        XCTAssertTrue(
            inner.contains {
                $0["name"] as? String == "aism-session-monitor"
            })
        let installedEvents = Set(hooks.keys)
        XCTAssertEqual(
            installedEvents.intersection([
                "PreToolUse", "MessageDisplay",
                "SubagentStart", "SubagentStop",
            ]),
            [])
        XCTAssertTrue(
            installedEvents.isSuperset(of: [
                "SessionStart", "UserPromptSubmit", "Notification",
                "PermissionRequest", "PostToolUse", "Stop", "StopFailure", "SessionEnd",
            ]))

        let second = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay)
        XCTAssertEqual(
            second.first { $0.provider == "qwen-code" }?.state,
            .unchanged)
    }

    func testQwenDisableAllHooksBlocksWrites() throws {
        try FileManager.default.createDirectory(
            at: paths.qwen.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        let original = """
            {
              "disableAllHooks": true,
              "theme": "dark"
            }
            """
        try Data(original.utf8).write(to: paths.qwen)
        let before = try Data(contentsOf: paths.qwen)

        let result = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay)
        let qwen = try XCTUnwrap(result.first { $0.provider == "qwen-code" })
        XCTAssertEqual(qwen.state, .blocked)
        XCTAssertEqual(qwen.reason, .managedPolicy)
        XCTAssertEqual(try Data(contentsOf: paths.qwen), before)
        XCTAssertFalse(
            String(decoding: before, as: UTF8.self).contains("aism-session-monitor"))
    }

    func testKimiUsesOwnedBlockAndPreservesForeignTOML() throws {
        try FileManager.default.createDirectory(
            at: paths.kimi.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        let foreign = """
            model = "kimi"

            [[hooks]]
            event = "Notification"
            command = "/usr/bin/true"
            """
        try Data(foreign.utf8).write(to: paths.kimi)

        let first = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay)
        XCTAssertEqual(
            first.first { $0.provider == "kimi-code" }?.state,
            .configured)
        let configured = try String(contentsOf: paths.kimi, encoding: .utf8)
        XCTAssertTrue(configured.contains(foreign))
        XCTAssertTrue(configured.contains("# >>> AISM session monitoring"))
        XCTAssertTrue(configured.contains("event = \"PermissionResult\""))
        XCTAssertTrue(configured.contains("event = \"Interrupt\""))
        XCTAssertTrue(configured.contains("--provider kimi-code"))

        let second = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay)
        XCTAssertEqual(
            second.first { $0.provider == "kimi-code" }?.state,
            .unchanged)
    }

    func testCodexNeverOverwritesForeignOTelExporter() throws {
        try FileManager.default.createDirectory(
            at: paths.codex.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        let foreign = """
            model = "gpt"
            [otel]
            exporter = "none"
            """
        try Data(foreign.utf8).write(to: paths.codex)
        let otlp = OTLPInstallConfiguration(
            endpoint: URL(string: "http://127.0.0.1:43183/v1/logs")!,
            bearerToken: String(repeating: "a", count: 64))

        let result = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay, otlp: otlp)
        let codex = try XCTUnwrap(result.first { $0.provider == "codex" })

        XCTAssertEqual(codex.state, .degraded)
        XCTAssertEqual(codex.reason, .configurationConflict)
        XCTAssertEqual(
            try String(contentsOf: paths.codex, encoding: .utf8),
            foreign)
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.codexHooks.path))
        XCTAssertEqual(
            CodexHookInstaller.status(
                hooksURL: paths.codexHooks,
                configURL: paths.codex,
                relayInvocation: relay),
            .complete)
    }

    func testCodexRequiresLoopbackLogsEndpointAndWritesOwnerOnlyFile() throws {
        let unsafe = OTLPInstallConfiguration(
            endpoint: URL(string: "https://collector.example/v1/logs")!,
            bearerToken: "secret")
        var result = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay, otlp: unsafe)
        XCTAssertEqual(
            result.first { $0.provider == "codex" }?.reason,
            .unsafeReceiver)
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.codex.path))

        let safe = OTLPInstallConfiguration(
            endpoint: URL(string: "http://127.0.0.1:43183/v1/logs")!,
            bearerToken: String(repeating: "b", count: 64))
        result = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay, otlp: safe)
        XCTAssertEqual(
            result.first { $0.provider == "codex" }?.state,
            .configured)
        let contents = try String(contentsOf: paths.codex, encoding: .utf8)
        XCTAssertTrue(contents.contains("log_user_prompt = false"))
        XCTAssertTrue(contents.contains("protocol = \"binary\""))
        let attributes = try FileManager.default.attributesOfItem(
            atPath: paths.codex.path)
        XCTAssertEqual(attributes[.posixPermissions] as? NSNumber, 0o600)
    }

    func testCodexReportsEveryChannelWithoutAssumingObservation() throws {
        let safe = OTLPInstallConfiguration(
            endpoint: URL(string: "http://127.0.0.1:43183/v1/logs")!,
            bearerToken: String(repeating: "z", count: 64))
        _ = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay, otlp: safe)
        let result = ProviderIntegrationManager.status(
            paths: paths,
            relayInvocation: relay,
            otlp: safe,
            probe: { _ in .ok })
        let codex = try XCTUnwrap(result.first { $0.provider == "codex" })
        let channels = Dictionary(
            uniqueKeysWithValues: codex.channels.map {
                ($0.channel, $0)
            })

        XCTAssertEqual(Set(channels.keys), Set(ProviderIntegrationChannel.allCases))
        XCTAssertEqual(channels[.hooks]?.state, .configuredUnverified)
        XCTAssertEqual(channels[.otel]?.state, .configuredUnverified)
        XCTAssertEqual(channels[.controlledRuntime]?.state, .unavailable)
        XCTAssertEqual(channels[.localRecovery]?.state, .missing)
        XCTAssertEqual(channels[.processLiveness]?.state, .configuredUnverified)
        XCTAssertTrue(
            codex.channels.allSatisfy {
                $0.evidenceCount == 0 && $0.lastObservedAt == nil
            })
    }

    func testProviderIntegrationResultDecodesLegacyJSONWithoutChannels() throws {
        let data = Data(#"{"provider":"codex","state":"degraded"}"#.utf8)
        let decoded = try JSONDecoder().decode(ProviderIntegrationResult.self, from: data)

        XCTAssertEqual(decoded.provider, "codex")
        XCTAssertEqual(decoded.state, .degraded)
        XCTAssertEqual(decoded.reason, .none)
        XCTAssertTrue(decoded.channels.isEmpty)
    }

    func testCodexBackupNeverContainsPreviousReceiverCredential() throws {
        let oldToken = String(repeating: "c", count: 64)
        let replacementToken = String(repeating: "d", count: 64)
        let old = OTLPInstallConfiguration(
            endpoint: URL(string: "http://127.0.0.1:43183/v1/logs")!,
            bearerToken: oldToken)
        let replacement = OTLPInstallConfiguration(
            endpoint: URL(string: "http://127.0.0.1:43183/v1/logs")!,
            bearerToken: replacementToken)

        _ = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay, otlp: old)
        let result = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay, otlp: replacement)
        let backupName = try XCTUnwrap(
            result.first { $0.provider == "codex" }?.backupFileName)
        let backup = paths.codex.deletingLastPathComponent()
            .appendingPathComponent(backupName)
        let contents = try String(contentsOf: backup, encoding: .utf8)

        XCTAssertFalse(contents.contains(oldToken))
        XCTAssertFalse(contents.contains(replacementToken))
        let attributes = try FileManager.default.attributesOfItem(
            atPath: backup.path)
        XCTAssertEqual(attributes[.posixPermissions] as? NSNumber, 0o600)
    }

    /// Without a live receiver the block would keep pointing Codex at a port
    /// some other process may own, carrying a token that port never issued.
    func testCodexReconcileWithoutReceiverRemovesOnlyTheManagedBlock() throws {
        let token = String(repeating: "e", count: 64)
        try FileManager.default.createDirectory(
            at: paths.codex.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try Data("model = \"gpt\"\n".utf8).write(to: paths.codex)
        _ = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay,
            otlp: OTLPInstallConfiguration(
                endpoint: URL(string: "http://127.0.0.1:43183/v1/logs")!,
                bearerToken: token))
        XCTAssertTrue(try String(contentsOf: paths.codex, encoding: .utf8).contains(token))

        let result = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay, otlp: nil)
        let codex = try XCTUnwrap(result.first { $0.provider == "codex" })
        let contents = try String(contentsOf: paths.codex, encoding: .utf8)

        XCTAssertFalse(contents.contains(token))
        XCTAssertFalse(contents.contains("[otel]"))
        XCTAssertTrue(contents.contains("model = \"gpt\""))
        XCTAssertEqual(codex.state, .degraded)
        XCTAssertEqual(codex.reason, .receiverUnavailable)
        let backupName = try XCTUnwrap(codex.backupFileName)
        let backup = try String(
            contentsOf: paths.codex.deletingLastPathComponent()
                .appendingPathComponent(backupName),
            encoding: .utf8)
        XCTAssertFalse(backup.contains(token))
    }

    /// A user's own `[otel]` table beside AISM's block blocks a write, but it
    /// must not keep AISM from taking its own token back out.
    func testCodexOTelRemovalKeepsAForeignOTelTable() throws {
        let token = String(repeating: "f", count: 64)
        try FileManager.default.createDirectory(
            at: paths.codex.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        _ = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay,
            otlp: OTLPInstallConfiguration(
                endpoint: URL(string: "http://127.0.0.1:43183/v1/logs")!,
                bearerToken: token))
        let managed = try String(contentsOf: paths.codex, encoding: .utf8)
        let foreign = "[otel]\nexporter = \"none\"\n"
        try Data((managed + foreign).utf8).write(to: paths.codex)

        let removal = ProviderIntegrationManager.removeCodexOTelBlock(paths: paths)
        let contents = try String(contentsOf: paths.codex, encoding: .utf8)

        XCTAssertEqual(removal.state, .configured)
        XCTAssertFalse(contents.contains(token))
        XCTAssertTrue(contents.contains("exporter = \"none\""))
        XCTAssertEqual(
            ProviderIntegrationManager.removeCodexOTelBlock(paths: paths).state,
            .unchanged)
        XCTAssertEqual(try String(contentsOf: paths.codex, encoding: .utf8), contents)
    }

    /// The removal runs on quit, so it must not touch the hooks a running
    /// Codex session still reports through.
    func testCodexOTelRemovalLeavesTheHooksInPlace() throws {
        _ = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay,
            otlp: OTLPInstallConfiguration(
                endpoint: URL(string: "http://127.0.0.1:43183/v1/logs")!,
                bearerToken: String(repeating: "g", count: 64)))
        let hooksBefore = try Data(contentsOf: paths.codexHooks)

        ProviderIntegrationManager.removeCodexOTelBlock(paths: paths)

        XCTAssertEqual(try Data(contentsOf: paths.codexHooks), hooksBefore)
        XCTAssertFalse(
            try String(contentsOf: paths.codex, encoding: .utf8).contains("[otel]"))
    }

    func testOnlyDetectedDoesNotCreateProviderDirectories() {
        let result = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay, onlyDetected: true)

        XCTAssertTrue(result.allSatisfy { $0.state == .notDetected })
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.claude.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.gemini.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.kimi.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.grok.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.grokHome.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.qwen.path))
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: paths.qwen.deletingLastPathComponent().path))
    }

    func testReconcileGrokWritesProviderFlaggedRelay() throws {
        try FileManager.default.createDirectory(
            at: paths.grokHome, withIntermediateDirectories: true)

        let first = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay)
        let grok = try XCTUnwrap(first.first { $0.provider == "grok" })
        XCTAssertEqual(grok.state, .configured)

        let data = try Data(contentsOf: paths.grok)
        let root = try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [String: Any])
        let hooks = try XCTUnwrap(root["hooks"] as? [String: Any])
        let expected = RelayInvocation(
            executable: relay.executable,
            arguments: ["relay", "--provider", "grok"]
        ).displayCommand
        for event in [
            "SessionStart", "UserPromptSubmit", "Stop", "StopFailure",
            "Notification", "SessionEnd",
        ] {
            let entries = try XCTUnwrap(hooks[event] as? [[String: Any]], event)
            let inner = entries.flatMap { $0["hooks"] as? [[String: Any]] ?? [] }
            XCTAssertTrue(
                inner.contains {
                    $0["name"] as? String == "aism-session-monitor"
                        && $0["command"] as? String == expected
                }, event)
            XCTAssertTrue(expected.contains("--provider grok"), event)
        }

        // Fixture executable does not exist on disk; pass a healthy probe so
        // the text-level configuration check is what this test measures.
        let status = ProviderIntegrationManager.status(
            paths: paths, relayInvocation: relay, probe: { _ in .ok })
        XCTAssertEqual(
            status.first { $0.provider == "grok" }?.state,
            .configured)

        let second = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay)
        XCTAssertEqual(
            second.first { $0.provider == "grok" }?.state,
            .unchanged)
    }

    func testStatusGrokNotDetectedAndMissing() throws {
        var status = ProviderIntegrationManager.status(
            paths: paths, relayInvocation: relay)
        XCTAssertEqual(
            status.first { $0.provider == "grok" }?.state,
            .notDetected)

        try FileManager.default.createDirectory(
            at: paths.grokHome, withIntermediateDirectories: true)
        status = ProviderIntegrationManager.status(
            paths: paths, relayInvocation: relay)
        XCTAssertEqual(
            status.first { $0.provider == "grok" }?.state,
            .missing)

        try FileManager.default.createDirectory(
            at: paths.grokHooksDirectory, withIntermediateDirectories: true)
        let incomplete: [String: Any] = [
            "hooks": [
                "SessionStart": [
                    [
                        "hooks": [
                            [
                                "name": "aism-session-monitor",
                                "type": "command",
                                "command": "/bin/true",
                            ]
                        ]
                    ]
                ]
            ]
        ]
        let incompleteData = try JSONSerialization.data(
            withJSONObject: incomplete, options: [.prettyPrinted])
        try incompleteData.write(to: paths.grok)
        status = ProviderIntegrationManager.status(
            paths: paths, relayInvocation: relay)
        XCTAssertEqual(
            status.first { $0.provider == "grok" }?.state,
            .missing)
    }

    func testReconcileGrokDoesNotTouchForeignHookFiles() throws {
        try FileManager.default.createDirectory(
            at: paths.grokHooksDirectory, withIntermediateDirectories: true)
        let foreignURL = paths.grokHooksDirectory
            .appendingPathComponent("foreign-session-start.json")
        let foreign = """
            {
              "hooks": {
                "SessionStart": [{
                  "hooks": [{"type": "command", "command": "/usr/bin/true"}]
                }]
              }
            }
            """
        try Data(foreign.utf8).write(to: foreignURL)

        _ = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay)

        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.grok.path))
        XCTAssertEqual(
            try String(contentsOf: foreignURL, encoding: .utf8),
            foreign)

        let listing = try FileManager.default.contentsOfDirectory(
            at: paths.grokHooksDirectory,
            includingPropertiesForKeys: nil)
        let names = Set(listing.map(\.lastPathComponent))
        XCTAssertTrue(names.contains("aism-session-monitor.json"))
        XCTAssertTrue(names.contains("foreign-session-start.json"))
    }

    func testGrokRepairArchiveLivesOutsideTheHooksDirectory() throws {
        try FileManager.default.createDirectory(
            at: paths.grokHooksDirectory, withIntermediateDirectories: true)
        _ = ProviderIntegrationManager.reconcile(paths: paths, relayInvocation: relay)
        let prior = try driftGrokManagedFile(stamp: 1)
        let foreign = paths.grokHooksDirectory.appendingPathComponent("foreign.json")
        try Data("{\"hooks\":{}}".utf8).write(to: foreign)

        let results = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay, now: Date(timeIntervalSince1970: 100))
        let grok = try XCTUnwrap(results.first { $0.provider == "grok" })
        XCTAssertEqual(grok.state, .configured)
        let archive = ProviderIntegrationManager.grokBackupDirectory(forHome: paths.grokHome)
        let copy = archive.appendingPathComponent(try XCTUnwrap(grok.backupFileName))
        XCTAssertEqual(copy.deletingLastPathComponent(), archive)
        XCTAssertNotEqual(archive, paths.grokHooksDirectory)
        XCTAssertEqual(try Data(contentsOf: copy), prior)
        let hookNames = Set(
            try FileManager.default.contentsOfDirectory(
                atPath: paths.grokHooksDirectory.path))
        XCTAssertEqual(hookNames, ["aism-session-monitor.json", "foreign.json"])
        XCTAssertFalse(hookNames.contains { $0.contains("aism-backup-") })

        _ = ProviderIntegrationManager.uninstallAll(paths: paths, relayInvocation: relay)
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.grok.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: foreign.path))
    }

    func testGrokUnsafeArchiveRefusesRepairWithoutChangingActiveBytes() throws {
        try FileManager.default.createDirectory(
            at: paths.grokHooksDirectory, withIntermediateDirectories: true)
        _ = ProviderIntegrationManager.reconcile(paths: paths, relayInvocation: relay)
        let prior = try driftGrokManagedFile(stamp: 1)
        let archive = ProviderIntegrationManager.grokBackupDirectory(forHome: paths.grokHome)
        try FileManager.default.createDirectory(
            at: archive, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o755])
        let results = ProviderIntegrationManager.reconcile(paths: paths, relayInvocation: relay)
        let grok = try XCTUnwrap(results.first { $0.provider == "grok" })
        XCTAssertNotEqual(grok.state, .configured)
        XCTAssertEqual(try Data(contentsOf: paths.grok), prior)
    }

    func testGrokArchiveRetentionKeepsFiveRegularCopiesAndLeavesForeignEntries() throws {
        try FileManager.default.createDirectory(
            at: paths.grokHooksDirectory, withIntermediateDirectories: true)
        _ = ProviderIntegrationManager.reconcile(paths: paths, relayInvocation: relay)
        let archive = ProviderIntegrationManager.grokBackupDirectory(forHome: paths.grokHome)
        try FileManager.default.createDirectory(
            at: archive, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        let foreign = archive.appendingPathComponent("foreign.json")
        try Data("foreign".utf8).write(to: foreign)
        for stamp in 100..<108 {
            _ = try driftGrokManagedFile(stamp: stamp)
            _ = ProviderIntegrationManager.reconcile(
                paths: paths, relayInvocation: relay,
                now: Date(timeIntervalSince1970: TimeInterval(stamp)))
        }
        let entries = try FileManager.default.contentsOfDirectory(
            at: archive, includingPropertiesForKeys: nil)
        let managed = try entries.filter {
            let attributes = try FileManager.default.attributesOfItem(atPath: $0.path)
            return attributes[.type] as? FileAttributeType == .typeRegular
                && ManagedBackup.stamp(
                    ofManagedBackup: $0.lastPathComponent,
                    base: "aism-session-monitor", ext: "json") != nil
        }
        XCTAssertEqual(managed.count, ManagedBackup.keep)
        XCTAssertEqual(try Data(contentsOf: foreign), Data("foreign".utf8))
        let hookListing = try FileManager.default.contentsOfDirectory(
            atPath: paths.grokHooksDirectory.path)
        XCTAssertFalse(hookListing.contains { $0.contains("aism-backup-") })
    }

    /// Grok compares parsed JSON, so a trailing newline would not force a repair.
    @discardableResult
    private func driftGrokManagedFile(stamp: Int) throws -> Data {
        var root = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: paths.grok)) as? [String: Any])
        root["aismTestStamp"] = stamp
        let data = try JSONSerialization.data(
            withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: paths.grok)
        return data
    }

    func testClaudeAmbiguousStatusLineBlocksReconcileUninstallAndStatusWithoutWrites() throws {
        try FileManager.default.createDirectory(
            at: paths.claude.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        _ = try HookInstaller.install(settingsURL: paths.claude, relayInvocation: relay)
        var document = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: paths.claude)) as? [String: Any])
        document["statusLine"] = ["type": "command", "command": "/fixture/aism statusline | cat"]
        let original = try JSONSerialization.data(withJSONObject: document, options: [.sortedKeys])
        try original.write(to: paths.claude)
        let directory = paths.claude.deletingLastPathComponent()
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        let operations = [
            ProviderIntegrationManager.status(paths: paths, relayInvocation: relay, probe: { _ in .ok }),
            ProviderIntegrationManager.reconcile(paths: paths, relayInvocation: relay),
            ProviderIntegrationManager.uninstallAll(paths: paths, relayInvocation: relay),
        ]
        for results in operations {
            let claude = try XCTUnwrap(results.first { $0.provider == "claude-code" })
            XCTAssertEqual(claude.state, .blocked)
            XCTAssertEqual(claude.reason, .malformedConfiguration)
        }
        XCTAssertEqual(try Data(contentsOf: paths.claude), original)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted(), files)
    }

    // MARK: broken relay target + socket guards

    func testClaudeStatusReportsBrokenRelayTargetWhenProbeMissing() throws {
        try FileManager.default.createDirectory(
            at: paths.claude.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        _ = try HookInstaller.install(settingsURL: paths.claude, relayInvocation: relay)
        let missing = ProviderIntegrationManager.status(
            paths: paths, relayInvocation: relay, probe: { _ in .missing })
        let claude = try XCTUnwrap(missing.first { $0.provider == "claude-code" })
        XCTAssertEqual(claude.state, .degraded)
        XCTAssertEqual(claude.reason, .brokenRelayTarget)

        let ok = ProviderIntegrationManager.status(
            paths: paths, relayInvocation: relay, probe: { _ in .ok })
        XCTAssertEqual(ok.first { $0.provider == "claude-code" }?.state, .configured)
    }

    func testGeminiStatusReportsBrokenRelayTargetWhenProbeMissing() throws {
        try FileManager.default.createDirectory(
            at: paths.gemini.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        _ = ProviderIntegrationManager.reconcile(paths: paths, relayInvocation: relay)
        let missing = ProviderIntegrationManager.status(
            paths: paths, relayInvocation: relay, probe: { _ in .missing })
        let gemini = try XCTUnwrap(missing.first { $0.provider == "gemini-cli" })
        XCTAssertEqual(gemini.state, .degraded)
        XCTAssertEqual(gemini.reason, .brokenRelayTarget)
        let ok = ProviderIntegrationManager.status(
            paths: paths, relayInvocation: relay, probe: { _ in .ok })
        XCTAssertEqual(ok.first { $0.provider == "gemini-cli" }?.state, .configured)
    }

    func testGrokStatusReportsBrokenRelayTargetWhenProbeMissing() throws {
        try FileManager.default.createDirectory(
            at: paths.grokHome, withIntermediateDirectories: true)
        _ = ProviderIntegrationManager.reconcile(paths: paths, relayInvocation: relay)
        let missing = ProviderIntegrationManager.status(
            paths: paths, relayInvocation: relay, probe: { _ in .missing })
        let grok = try XCTUnwrap(missing.first { $0.provider == "grok" })
        XCTAssertEqual(grok.state, .degraded)
        XCTAssertEqual(grok.reason, .brokenRelayTarget)
        let ok = ProviderIntegrationManager.status(
            paths: paths, relayInvocation: relay, probe: { _ in .ok })
        XCTAssertEqual(ok.first { $0.provider == "grok" }?.state, .configured)
    }

    func testKimiStatusReportsBrokenRelayTargetWhenProbeMissing() throws {
        try FileManager.default.createDirectory(
            at: paths.kimi.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        _ = ProviderIntegrationManager.reconcile(paths: paths, relayInvocation: relay)
        let missing = ProviderIntegrationManager.status(
            paths: paths, relayInvocation: relay, probe: { _ in .missing })
        let kimi = try XCTUnwrap(missing.first { $0.provider == "kimi-code" })
        XCTAssertEqual(kimi.state, .degraded)
        XCTAssertEqual(kimi.reason, .brokenRelayTarget)
        let ok = ProviderIntegrationManager.status(
            paths: paths, relayInvocation: relay, probe: { _ in .ok })
        XCTAssertEqual(ok.first { $0.provider == "kimi-code" }?.state, .configured)
    }

    func testQwenStatusReportsBrokenRelayTargetWhenProbeMissing() throws {
        try FileManager.default.createDirectory(
            at: paths.qwen.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        _ = ProviderIntegrationManager.reconcile(paths: paths, relayInvocation: relay)
        let missing = ProviderIntegrationManager.status(
            paths: paths, relayInvocation: relay, probe: { _ in .missing })
        let qwen = try XCTUnwrap(missing.first { $0.provider == "qwen-code" })
        XCTAssertEqual(qwen.state, .degraded)
        XCTAssertEqual(qwen.reason, .brokenRelayTarget)
        let ok = ProviderIntegrationManager.status(
            paths: paths, relayInvocation: relay, probe: { _ in .ok })
        XCTAssertEqual(ok.first { $0.provider == "qwen-code" }?.state, .configured)
    }

    func testCodexStatusReportsBrokenHookRelayWhileOTelRemainsUsable() throws {
        let safe = OTLPInstallConfiguration(
            endpoint: URL(string: "http://127.0.0.1:43183/v1/logs")!,
            bearerToken: String(repeating: "e", count: 64))
        _ = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay, otlp: safe)
        let status = ProviderIntegrationManager.status(
            paths: paths, relayInvocation: relay, otlp: safe, probe: { _ in .missing })
        let codex = try XCTUnwrap(status.first { $0.provider == "codex" })
        XCTAssertEqual(codex.state, .degraded)
        XCTAssertEqual(codex.reason, .brokenRelayTarget)
    }

    func testSocketArgumentPropagatesToProviderCommands() throws {
        let socket = "/tmp/s.sock"
        let withSocket = RelayInvocation(
            executable: relay.executable,
            arguments: ["relay", "--socket", socket])
        try FileManager.default.createDirectory(
            at: paths.gemini.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: paths.kimi.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: paths.grokHome, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: paths.qwen.deletingLastPathComponent(),
            withIntermediateDirectories: true)

        let first = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: withSocket)
        for provider in ["gemini-cli", "grok", "kimi-code", "qwen-code"] {
            XCTAssertEqual(
                first.first { $0.provider == provider }?.state,
                .configured, provider)
        }

        let geminiData = try Data(contentsOf: paths.gemini)
        let geminiRoot = try XCTUnwrap(
            JSONSerialization.jsonObject(with: geminiData) as? [String: Any])
        let geminiText = String(decoding: geminiData, as: UTF8.self)
        XCTAssertTrue(geminiText.contains("--socket"))
        XCTAssertTrue(geminiText.contains(socket))
        XCTAssertTrue(geminiText.contains("--provider gemini-cli"))
        _ = geminiRoot

        let grokText = try String(contentsOf: paths.grok, encoding: .utf8)
        XCTAssertTrue(grokText.contains("--socket \(socket)"))
        XCTAssertTrue(grokText.contains("--provider grok"))

        let kimiText = try String(contentsOf: paths.kimi, encoding: .utf8)
        XCTAssertTrue(kimiText.contains("--socket \(socket)"))
        XCTAssertTrue(kimiText.contains("--provider kimi-code"))

        let qwenText = try String(contentsOf: paths.qwen, encoding: .utf8)
        XCTAssertTrue(qwenText.contains("--socket"))
        XCTAssertTrue(qwenText.contains(socket))
        XCTAssertTrue(qwenText.contains("--provider qwen-code"))
        XCTAssertFalse(qwenText.contains("PreToolUse"))
        XCTAssertFalse(qwenText.contains("MessageDisplay"))

        let second = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: withSocket)
        for provider in ["gemini-cli", "grok", "kimi-code", "qwen-code"] {
            XCTAssertEqual(
                second.first { $0.provider == provider }?.state,
                .unchanged, provider)
        }
    }

    func testOverlongSocketPathBlocksAllHookProviders() throws {
        let longSocket = "/" + String(repeating: "p", count: 200)
        let overlong = RelayInvocation(
            executable: relay.executable,
            arguments: ["relay", "--socket", longSocket])
        try FileManager.default.createDirectory(
            at: paths.claude.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: paths.gemini.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: paths.kimi.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: paths.grokHome, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: paths.qwen.deletingLastPathComponent(),
            withIntermediateDirectories: true)

        let reconciled = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: overlong)
        for provider in ["claude-code", "gemini-cli", "grok", "kimi-code", "qwen-code"] {
            let row = try XCTUnwrap(reconciled.first { $0.provider == provider }, provider)
            XCTAssertEqual(row.state, .blocked, provider)
            XCTAssertEqual(row.reason, .socketPathTooLong, provider)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.claude.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.gemini.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.grok.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.kimi.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.qwen.path))

        let status = ProviderIntegrationManager.status(
            paths: paths, relayInvocation: overlong, probe: { _ in .ok })
        for provider in ["claude-code", "gemini-cli", "grok", "kimi-code", "qwen-code"] {
            let row = try XCTUnwrap(status.first { $0.provider == provider }, provider)
            XCTAssertEqual(row.state, .blocked, provider)
            XCTAssertEqual(row.reason, .socketPathTooLong, provider)
        }

        // Codex keeps OTel usable, but the primary hook channel is blocked.
        let safe = OTLPInstallConfiguration(
            endpoint: URL(string: "http://127.0.0.1:43183/v1/logs")!,
            bearerToken: String(repeating: "f", count: 64))
        let codex = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: overlong, otlp: safe)
        XCTAssertEqual(codex.first { $0.provider == "codex" }?.state, .degraded)
        XCTAssertEqual(
            codex.first { $0.provider == "codex" }?.reason,
            .socketPathTooLong)
    }

    // MARK: Owner-only modes (audit lead 6)

    private var safeReceiver: OTLPInstallConfiguration {
        OTLPInstallConfiguration(
            endpoint: URL(string: "http://127.0.0.1:43183/v1/logs")!,
            bearerToken: String(repeating: "m", count: 64))
    }

    private func mode(_ url: URL) throws -> Int {
        let value = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions]
        return try XCTUnwrap(value as? NSNumber).intValue
    }

    /// `config.toml` holds the receiver token: a mode another tool widened
    /// between two runs is narrowed again on the next reconcile, even when
    /// the content needs no write. The repair is reported as one, so the
    /// audit history and the health refresh see it.
    func testCodexReconcileNarrowsWidenedModesOnTheUnchangedPath() throws {
        _ = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay, otlp: safeReceiver)
        let directory = paths.codex.deletingLastPathComponent()
        XCTAssertEqual(chmod(paths.codex.path, 0o644), 0)
        XCTAssertEqual(chmod(paths.codexHooks.path, 0o644), 0)
        XCTAssertEqual(chmod(directory.path, 0o755), 0)

        let codex = try XCTUnwrap(
            ProviderIntegrationManager.reconcile(
                paths: paths, relayInvocation: relay, otlp: safeReceiver
            ).first { $0.provider == "codex" })

        XCTAssertEqual(codex.state, .configured)
        XCTAssertEqual(try mode(paths.codex), 0o600)
        XCTAssertEqual(try mode(paths.codexHooks), 0o600)
        XCTAssertEqual(try mode(directory), 0o700)

        let quiet = try XCTUnwrap(
            ProviderIntegrationManager.reconcile(
                paths: paths, relayInvocation: relay, otlp: safeReceiver
            ).first { $0.provider == "codex" })
        XCTAssertEqual(quiet.state, .unchanged)
    }

    /// A dotfile setup links `config.toml` elsewhere: the target gets the
    /// owner-only mode and the link stays a link. The content is already
    /// current here, so nothing is written; the next test covers a write.
    func testCodexReconcileNarrowsTheTargetOfASymlinkedConfig() throws {
        _ = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay, otlp: safeReceiver)
        let target = root.appendingPathComponent("dotfiles-config.toml")
        try FileManager.default.moveItem(at: paths.codex, to: target)
        XCTAssertEqual(chmod(target.path, 0o644), 0)
        try FileManager.default.createSymbolicLink(at: paths.codex, withDestinationURL: target)

        _ = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay, otlp: safeReceiver)

        XCTAssertEqual(
            try FileManager.default.destinationOfSymbolicLink(atPath: paths.codex.path),
            target.path)
        XCTAssertEqual(try mode(target), 0o600)
    }

    /// A new receiver token rewrites the block through the link: the link
    /// survives, the target carries the new token and only the owner can
    /// read it.
    func testCodexReconcileWritesANewTokenThroughASymlinkedConfig() throws {
        _ = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay, otlp: safeReceiver)
        let target = root.appendingPathComponent("dotfiles-config.toml")
        try FileManager.default.moveItem(at: paths.codex, to: target)
        XCTAssertEqual(chmod(target.path, 0o644), 0)
        try FileManager.default.createSymbolicLink(at: paths.codex, withDestinationURL: target)
        let renewed = OTLPInstallConfiguration(
            endpoint: safeReceiver.endpoint, bearerToken: String(repeating: "n", count: 64))

        let codex = try XCTUnwrap(
            ProviderIntegrationManager.reconcile(
                paths: paths, relayInvocation: relay, otlp: renewed
            ).first { $0.provider == "codex" })

        XCTAssertEqual(codex.state, .configured)
        XCTAssertEqual(
            try FileManager.default.destinationOfSymbolicLink(atPath: paths.codex.path),
            target.path)
        let written = try String(contentsOf: target, encoding: .utf8)
        XCTAssertTrue(written.contains(renewed.bearerToken))
        XCTAssertFalse(written.contains(safeReceiver.bearerToken))
        XCTAssertEqual(try mode(target), 0o600)
    }

    /// A file AISM cannot narrow (here: an owner that is not the current
    /// user) degrades the integration with its own reason instead of
    /// reporting it configured.
    func testAForeignOwnerDegradesTheCodexIntegration() throws {
        _ = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay, otlp: safeReceiver)
        let configured = ProviderIntegrationManager.status(
            paths: paths, relayInvocation: relay, otlp: safeReceiver, probe: { _ in .ok }
        ).first { $0.provider == "codex" }!
        XCTAssertEqual(configured.state, .configured)

        let checked = ProviderIntegrationManager.applyingOwnerOnlyModes(
            to: configured, configURL: paths.codex, hooksURL: paths.codexHooks,
            repair: true, owner: getuid() &+ 1)

        XCTAssertEqual(checked.state, .degraded)
        XCTAssertEqual(checked.reason, .unsafePermissions)
        let channels = Dictionary(uniqueKeysWithValues: checked.channels.map { ($0.channel, $0) })
        XCTAssertEqual(channels[.hooks]?.state, .degraded)
        XCTAssertEqual(channels[.hooks]?.reason, .unsafePermissions)
        XCTAssertEqual(channels[.otel]?.state, .degraded)
        XCTAssertEqual(channels[.otel]?.reason, .unsafePermissions)
    }

    /// Status only reads: a widened mode shows as degraded until the next
    /// reconcile narrows it, and status itself never changes it.
    func testCodexStatusReportsAWidenedModeWithoutChangingIt() throws {
        _ = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay, otlp: safeReceiver)
        XCTAssertEqual(chmod(paths.codex.path, 0o644), 0)

        let codex = try XCTUnwrap(
            ProviderIntegrationManager.status(
                paths: paths, relayInvocation: relay, otlp: safeReceiver, probe: { _ in .ok }
            ).first { $0.provider == "codex" })

        XCTAssertEqual(codex.state, .degraded)
        XCTAssertEqual(codex.reason, .unsafePermissions)
        XCTAssertEqual(try mode(paths.codex), 0o644)
    }

    /// An already degraded result takes the permission reason as its
    /// aggregate reason, while the OTel channel keeps its own.
    func testAWideModeOnADegradedCodexKeepsTheChannelReasons() throws {
        _ = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay, otlp: nil)
        XCTAssertEqual(chmod(paths.codexHooks.path, 0o644), 0)

        let codex = try XCTUnwrap(
            ProviderIntegrationManager.status(
                paths: paths, relayInvocation: relay, otlp: nil, probe: { _ in .ok }
            ).first { $0.provider == "codex" })

        XCTAssertEqual(codex.state, .degraded)
        XCTAssertEqual(codex.reason, .unsafePermissions)
        let channels = Dictionary(uniqueKeysWithValues: codex.channels.map { ($0.channel, $0) })
        XCTAssertEqual(channels[.hooks]?.state, .degraded)
        XCTAssertEqual(channels[.hooks]?.reason, .unsafePermissions)
        XCTAssertEqual(channels[.otel]?.state, .missing)
        XCTAssertEqual(channels[.otel]?.reason, .receiverUnavailable)
    }

    /// A blocked integration keeps its own, more specific reason.
    func testOwnerOnlyModesLeaveABlockedResultAlone() {
        let blocked = ProviderIntegrationResult(
            provider: "codex", state: .blocked, reason: .configurationConflict)
        let checked = ProviderIntegrationManager.applyingOwnerOnlyModes(
            to: blocked, configURL: paths.codex, hooksURL: paths.codexHooks,
            repair: true, owner: getuid() &+ 1)
        XCTAssertEqual(checked, blocked)
    }

    /// A tool that keeps widening the modes (a dotfile manager applying 0644
    /// on every sync) must not spend the unattended write budget: the repair
    /// is still reported, but only a content write counts against the brake.
    func testAModeRepairDoesNotSpendTheAutomaticWriteBudget() throws {
        _ = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay, otlp: safeReceiver)
        XCTAssertEqual(chmod(paths.codex.path, 0o644), 0)
        let writeGuard = AutomaticWriteGuard()
        let now = Date()

        let results = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay, otlp: safeReceiver,
            now: now, writeGuard: writeGuard)

        XCTAssertEqual(results.filter { $0.state == .configured }.map(\.provider), ["codex"])
        XCTAssertEqual(try mode(paths.codex), 0o600)
        XCTAssertNil(writeGuard.permitWrites(now: now.addingTimeInterval(1)))
    }

    /// `hooks.json` behind a dotfile link is written through to its target
    /// like `config.toml`: the link stays and the target is owner-only.
    func testCodexHooksAreWrittenThroughASymlinkedHooksFile() throws {
        _ = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay, otlp: safeReceiver)
        let target = root.appendingPathComponent("dotfiles-hooks.json")
        try FileManager.default.removeItem(at: paths.codexHooks)
        try Data("{}".utf8).write(to: target)
        XCTAssertEqual(chmod(target.path, 0o644), 0)
        try FileManager.default.createSymbolicLink(at: paths.codexHooks, withDestinationURL: target)

        let codex = try XCTUnwrap(
            ProviderIntegrationManager.reconcile(
                paths: paths, relayInvocation: relay, otlp: safeReceiver
            ).first { $0.provider == "codex" })

        XCTAssertEqual(codex.state, .configured)
        XCTAssertEqual(
            try FileManager.default.destinationOfSymbolicLink(atPath: paths.codexHooks.path),
            target.path)
        XCTAssertTrue(try String(contentsOf: target, encoding: .utf8).contains("SessionStart"))
        XCTAssertEqual(try mode(target), 0o600)
    }

    /// A `config.toml` link without a target is refused, and the result
    /// names the permission problem instead of calling the file unreadable.
    func testADanglingConfigLinkIsBlockedAsUnsafe() throws {
        let missing = root.appendingPathComponent("missing-config.toml")
        try FileManager.default.createDirectory(
            at: paths.codex.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: paths.codex, withDestinationURL: missing)

        let codex = try XCTUnwrap(
            ProviderIntegrationManager.reconcile(
                paths: paths, relayInvocation: relay, otlp: safeReceiver
            ).first { $0.provider == "codex" })

        XCTAssertEqual(codex.state, .degraded)
        XCTAssertEqual(codex.reason, .unsafePermissions)
        let otel = try XCTUnwrap(codex.channels.first { $0.channel == .otel })
        XCTAssertEqual(otel.state, .blocked)
        XCTAssertEqual(otel.reason, .unsafePermissions)
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path))
    }

    func testGrokReconcileMigratesHistoricalBackupsAndLeavesForeignUntouched() throws {
        try FileManager.default.createDirectory(
            at: paths.grokHooksDirectory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        let aismBackup = paths.grokHooksDirectory.appendingPathComponent(
            "aism-session-monitor.aism-backup-1-\(UUID().uuidString).json")
        let legacyBackup = paths.grokHooksDirectory.appendingPathComponent(
            "aism-session-monitor.backup-2-\(UUID().uuidString).json")
        let foreignBackupLike = paths.grokHooksDirectory.appendingPathComponent(
            "aism-session-monitor.aism-backup-3-foreign.json")
        let sibling = paths.grokHooksDirectory.appendingPathComponent("foreign-hook.json")

        let marked = Data(
            ("{\"hooks\":{\"SessionStart\":[{\"hooks\":"
                + "[{\"name\":\"aism-session-monitor\",\"type\":\"command\",\"command\":\"/usr/bin/true\"}]}]}}")
                .utf8)
        try marked.write(to: aismBackup)
        try marked.write(to: legacyBackup)
        try Data("{\"hooks\":{\"SessionStart\":[{\"hooks\":[{\"name\":\"other\",\"type\":\"command\",\"command\":\"/bin/true\"}]}]}}".utf8)
            .write(to: foreignBackupLike)
        try Data("{\"hooks\":{}}".utf8).write(to: sibling)

        let results = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay, onlyDetected: true)
        XCTAssertEqual(results.first { $0.provider == "grok" }?.state, .configured)

        XCTAssertFalse(FileManager.default.fileExists(atPath: aismBackup.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacyBackup.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: foreignBackupLike.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sibling.path))

        let archive = ProviderIntegrationManager.grokBackupDirectory(forHome: paths.grokHome)
        let archivedNames = try FileManager.default.contentsOfDirectory(atPath: archive.path)
        XCTAssertTrue(archivedNames.contains(aismBackup.lastPathComponent))
        XCTAssertTrue(archivedNames.contains(legacyBackup.lastPathComponent))
        for name in [aismBackup.lastPathComponent, legacyBackup.lastPathComponent] {
            let attrs = try FileManager.default.attributesOfItem(
                atPath: archive.appendingPathComponent(name).path)
            XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        }
    }

    func testWithdrawCrashLeftCodexOTelStripsOrphanedBlockUnconditionally() throws {
        try FileManager.default.createDirectory(
            at: paths.codex.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        let content = """
            model = "gpt-5"

            # >>> AISM session monitoring
            [otel]
            environment = "local"
            exporter = { otlp-http = { endpoint = "http://127.0.0.1:43183/v1/logs", protocol = "binary", headers = { Authorization = "Bearer dead-token" } } }
            log_user_prompt = false
            # <<< AISM session monitoring
            """
        try Data(content.utf8).write(to: paths.codex)

        let result = ProviderIntegrationManager.withdrawCrashLeftCodexOTel(paths: paths)
        XCTAssertEqual(result.provider, "codex")
        XCTAssertEqual(result.state, .configured)

        let updated = try String(contentsOf: paths.codex, encoding: .utf8)
        XCTAssertTrue(updated.contains("model = \"gpt-5\""))
        XCTAssertFalse(updated.contains("[otel]"))
        XCTAssertFalse(updated.contains("dead-token"))
    }
}
