import XCTest
@testable import InstallerKit

/// Antigravity hooks live in `~/.gemini/config/hooks.json`, in one top-level
/// group AISM owns. The Gemini CLI settings file sits in the same directory and
/// belongs to a different installer, so these tests check both sides: the group
/// is written, merged and removed exactly, and `settings.json` is never touched.
final class AntigravityHookInstallerTests: XCTestCase {
    private var root: URL!
    private var paths: ProviderConfigurationPaths!
    private var relay: RelayInvocation!

    private let flatEvents = ["SessionStart", "PreInvocation", "Stop"]
    private let askEvents = ["PreToolUse", "PostToolUse"]
    private let groupName = "aism-session-monitor"

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-antigravity-hooks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        paths = ProviderConfigurationPaths(root: root)
        relay = RelayInvocation(
            executable: root.appendingPathComponent("aism").path, arguments: ["relay"])
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func command(for event: String) -> String {
        RelayInvocation(
            executable: relay.executable,
            arguments: relay.arguments + ["--provider", "antigravity", "--hook-event", event]
        )
        .displayCommand
    }

    private func reconcile() -> [ProviderIntegrationResult] {
        ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay, onlyDetected: true)
    }

    private func antigravity(
        _ results: [ProviderIntegrationResult]
    ) throws -> ProviderIntegrationResult {
        try XCTUnwrap(results.first { $0.provider == "antigravity" })
    }

    private func makeAntigravityHome() throws {
        try FileManager.default.createDirectory(
            at: paths.antigravityHome.appendingPathComponent(".gemini/antigravity-ide"),
            withIntermediateDirectories: true)
    }

    @discardableResult
    private func write(_ object: [String: Any]) throws -> Data {
        let data = try JSONSerialization.data(
            withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        try FileManager.default.createDirectory(
            at: paths.antigravityHooks.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try data.write(to: paths.antigravityHooks, options: .atomic)
        return data
    }

    private func readRoot() throws -> [String: Any] {
        let data = try Data(contentsOf: paths.antigravityHooks)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testAGateWithoutAnAntigravityDirectoryIsNotDetected() throws {
        let missing = try antigravity(reconcile())
        XCTAssertEqual(missing.state, .notDetected)
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.antigravityHooks.path))
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: paths.antigravityHooks.deletingLastPathComponent().path))
    }

    /// Any one of the three Antigravity directories is the gate. Gemini's own
    /// `settings.json` is not, and neither is a bare `.gemini` directory.
    func testEachAntigravityDirectoryNameIsEnoughAndGeminiAloneIsNot() throws {
        try FileManager.default.createDirectory(
            at: paths.antigravityHome.appendingPathComponent(".gemini"),
            withIntermediateDirectories: true)
        let geminiOnly = Data("{\"hooks\":{\"SessionStart\":[]}}".utf8)
        try geminiOnly.write(to: root.appendingPathComponent(".gemini/settings.json"))
        XCTAssertEqual(try antigravity(reconcile()).state, .notDetected)
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.antigravityHooks.path))

        for name in [".gemini/antigravity", ".gemini/antigravity-cli"] {
            try FileManager.default.createDirectory(
                at: paths.antigravityHome.appendingPathComponent(name),
                withIntermediateDirectories: true)
            XCTAssertEqual(try antigravity(reconcile()).state, .configured, name)
            XCTAssertEqual(
                try antigravity(
                    ProviderIntegrationManager.uninstallAll(
                        paths: paths, relayInvocation: relay)
                ).state,
                .configured, name)
        }
    }

    func testTheGroupIsWrittenBesideForeignSettingsAndForeignGroups() throws {
        try makeAntigravityHome()
        let settings = root.appendingPathComponent(".gemini/settings.json")
        let settingsBytes = Data("{\"theme\":\"dark\"}\n".utf8)
        try settingsBytes.write(to: settings)

        try write([
            "my-linter-hook": ["enabled": true, "SessionStart": [["type": "command", "command": "/bin/true"]]],
            "theme": "dark",
        ])

        let first = try antigravity(reconcile())
        XCTAssertEqual(first.state, .configured)
        XCTAssertEqual(first.reason, .none)
        XCTAssertEqual(first.capabilities, ["native-hooks"])
        XCTAssertEqual(first.backupFileName.map { $0.isEmpty }, false)

        let written = try readRoot()
        XCTAssertEqual(written["theme"] as? String, "dark")
        XCTAssertNil(written["version"])
        let foreign = try XCTUnwrap(written["my-linter-hook"] as? [String: Any])
        XCTAssertEqual(
            (foreign["SessionStart"] as? [[String: Any]])?.first?["command"] as? String,
            "/bin/true")

        let group = try XCTUnwrap(written[groupName] as? [String: Any])
        XCTAssertEqual(group["enabled"] as? Bool, true)
        for event in flatEvents {
            let entries = try XCTUnwrap(group[event] as? [[String: Any]], event)
            XCTAssertEqual(entries.count, 1, event)
            XCTAssertNil(entries[0]["matcher"], event)
            XCTAssertNil(entries[0]["name"], event)
            XCTAssertEqual(entries[0]["type"] as? String, "command", event)
            XCTAssertEqual(entries[0]["command"] as? String, command(for: event), event)
        }
        for event in askEvents {
            let entries = try XCTUnwrap(group[event] as? [[String: Any]], event)
            XCTAssertEqual(entries.count, 1, event)
            XCTAssertEqual(entries[0]["matcher"] as? String, "ask_question|ask_permission", event)
            let hooks = try XCTUnwrap(entries[0]["hooks"] as? [[String: Any]], event)
            XCTAssertEqual(hooks.count, 1, event)
            // Antigravity documents `type`, `command` and `timeout` only, so the
            // group name is the whole ownership marker.
            XCTAssertEqual(Set(hooks[0].keys), ["type", "command"], event)
            XCTAssertEqual(hooks[0]["command"] as? String, command(for: event), event)
        }
        // Exactly the five managed events, no LLM or compact event and no
        // permission event that would carry a prompt.
        XCTAssertEqual(Set(group.keys), Set(flatEvents + askEvents + ["enabled"]))

        // Gemini's own reconciler owns `settings.json` in the same directory and
        // runs in the same tick. Only Antigravity's handlers carry `--hook-event`,
        // so its absence is the proof that Antigravity stayed in hooks.json.
        let settingsText = try String(contentsOf: settings, encoding: .utf8)
        XCTAssertTrue(settingsText.contains("--provider gemini-cli"), settingsText)
        XCTAssertFalse(settingsText.contains("--hook-event"), settingsText)
    }

    func testASecondReconcileIsUnchangedAndADisabledGroupStaysDisabled() throws {
        try makeAntigravityHome()
        XCTAssertEqual(try antigravity(reconcile()).state, .configured)
        let written = try Data(contentsOf: paths.antigravityHooks)
        XCTAssertEqual(try antigravity(reconcile()).state, .unchanged)
        XCTAssertEqual(try Data(contentsOf: paths.antigravityHooks), written)

        var root = try readRoot()
        var group = try XCTUnwrap(root[groupName] as? [String: Any])
        group["enabled"] = false
        root[groupName] = group
        try write(root)

        XCTAssertEqual(try antigravity(reconcile()).state, .unchanged)
        let after = try XCTUnwrap(try readRoot()[groupName] as? [String: Any])
        XCTAssertEqual(
            after["enabled"] as? Bool, false,
            "repairing the switch back on would override the user")

        // The exact value a user wrote is kept, whatever JSON type it has. A
        // repair that normalised `0` or `"false"` to `false` would still read as
        // off but would have rewritten the user's file.
        for value in [false, 0, "false"] as [Any] {
            var root = try readRoot()
            var group = try XCTUnwrap(root[groupName] as? [String: Any])
            group["enabled"] = value
            root[groupName] = group
            try write(root)
            let before = try Data(contentsOf: paths.antigravityHooks)

            XCTAssertEqual(try antigravity(reconcile()).state, .unchanged, "\(value)")
            XCTAssertEqual(
                try Data(contentsOf: paths.antigravityHooks), before,
                "a disabled group is left byte-for-byte untouched: \(value)")
            let kept = try XCTUnwrap(try readRoot()[groupName] as? [String: Any])["enabled"]
            let original = try JSONSerialization.data(
                withJSONObject: ["enabled": value], options: [.sortedKeys])
            let written = try JSONSerialization.data(
                withJSONObject: ["enabled": kept as Any], options: [.sortedKeys])
            XCTAssertEqual(written, original, "the exact JSON value is preserved: \(value)")
        }
    }

    func testUninstallRemovesOnlyTheGroupAndNeverTheFile() throws {
        try makeAntigravityHome()
        try write([
            "theme": "dark",
            "my-linter-hook": ["enabled": true],
            groupName: ["enabled": true, "SessionStart": [["type": "command", "command": "/bin/true"]]],
            ".gemini": ["unrelated": true],
        ])

        let removed = ProviderIntegrationManager.uninstallAll(
            paths: paths, relayInvocation: relay)
        XCTAssertEqual(try antigravity(removed).state, .configured)
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.antigravityHooks.path))
        let written = try readRoot()
        XCTAssertNil(written[groupName])
        XCTAssertEqual(written["theme"] as? String, "dark")
        XCTAssertNotNil(written["my-linter-hook"])
        XCTAssertNotNil(written[".gemini"])

        let second = ProviderIntegrationManager.uninstallAll(
            paths: paths, relayInvocation: relay)
        XCTAssertEqual(try antigravity(second).state, .unchanged)
    }

    /// Removal follows the group, not the client: a user who uninstalled
    /// Antigravity still has to be able to take AISM's entry out of the file.
    func testUninstallStillReachesTheGroupAfterTheClientIsGone() throws {
        try makeAntigravityHome()
        XCTAssertEqual(try antigravity(reconcile()).state, .configured)
        try FileManager.default.removeItem(
            at: paths.antigravityHome.appendingPathComponent(".gemini/antigravity-ide"))

        XCTAssertEqual(
            try antigravity(
                ProviderIntegrationManager.uninstallAll(
                    paths: paths, relayInvocation: relay)
            ).state,
            .configured)
        XCTAssertNil(try readRoot()[groupName])
    }

    func testAMalformedDocumentOrGroupBlocksAndStaysUntouched() throws {
        try makeAntigravityHome()
        try FileManager.default.createDirectory(
            at: paths.antigravityHooks.deletingLastPathComponent(),
            withIntermediateDirectories: true)

        let notAnObject = Data("[1, 2, 3]".utf8)
        try notAnObject.write(to: paths.antigravityHooks)
        var result = try antigravity(reconcile())
        XCTAssertEqual(result.state, .blocked)
        XCTAssertEqual(result.reason, .malformedConfiguration)
        XCTAssertEqual(try Data(contentsOf: paths.antigravityHooks), notAnObject)
        XCTAssertEqual(
            try antigravity(
                ProviderIntegrationManager.uninstallAll(
                    paths: paths, relayInvocation: relay)
            ).reason,
            .malformedConfiguration)

        let foreignGroup = try write([groupName: "not-a-group"])
        result = try antigravity(reconcile())
        XCTAssertEqual(result.state, .blocked)
        XCTAssertEqual(result.reason, .malformedConfiguration)
        XCTAssertEqual(try Data(contentsOf: paths.antigravityHooks), foreignGroup)
    }

    func testAnOverlongSocketPathBlocksWithoutWriting() throws {
        try makeAntigravityHome()
        let overlong = RelayInvocation(
            executable: relay.executable,
            arguments: ["relay", "--socket", "/" + String(repeating: "p", count: 200)])

        let result = try antigravity(
            ProviderIntegrationManager.reconcile(
                paths: paths, relayInvocation: overlong, onlyDetected: true))
        XCTAssertEqual(result.state, .blocked)
        XCTAssertEqual(result.reason, .socketPathTooLong)
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.antigravityHooks.path))

        let status = try antigravity(
            ProviderIntegrationManager.status(
                paths: paths, relayInvocation: overlong, probe: { _ in .ok }))
        XCTAssertEqual(status.reason, .socketPathTooLong)
    }

    func testStatusReportsMissingForAStaleOrAbsentGroup() throws {
        try makeAntigravityHome()
        func status() throws -> ProviderIntegrationResult {
            try antigravity(
                ProviderIntegrationManager.status(
                    paths: paths, relayInvocation: relay, probe: { _ in .ok }))
        }
        XCTAssertEqual(try status().state, .missing)

        XCTAssertEqual(try antigravity(reconcile()).state, .configured)
        XCTAssertEqual(try status().state, .configured)

        var root = try readRoot()
        var group = try XCTUnwrap(root[groupName] as? [String: Any])
        group["Stop"] = [["type": "command", "command": "/bin/true"]]
        root[groupName] = group
        try write(root)
        XCTAssertEqual(try status().state, .missing)

        // The user's own switch is not part of AISM's shape: a complete group
        // that was switched off is still installed.
        group["Stop"] = [["type": "command", "command": command(for: "Stop")]]
        group["enabled"] = false
        root[groupName] = group
        try write(root)
        XCTAssertEqual(try status().state, .configured)
    }
}
