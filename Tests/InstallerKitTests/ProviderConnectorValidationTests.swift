import XCTest
@testable import InstallerKit

/// Gemini and Qwen are configured through the same JSON hook document shape,
/// and both reconcilers checked that shape down to "every hook is an object"
/// and no further.
///
/// Status, reconcile and uninstall must share one schema decision. Anything
/// that cannot be identified as a non-empty command hook is refused before a
/// write; a structurally valid foreign command remains untouched.
final class ProviderConnectorValidationTests: XCTestCase {

    private var home: URL!
    private var paths: ProviderConfigurationPaths!
    private let relay = RelayInvocation(executable: "/usr/bin/true")

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-connector-validation-\(UUID().uuidString)")
        for directory in [".claude", ".codex", ".gemini", ".kimi-code", ".qwen", ".grok/hooks"] {
            try FileManager.default.createDirectory(
                at: home.appendingPathComponent(directory),
                withIntermediateDirectories: true)
        }
        paths = ProviderConfigurationPaths(root: home)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

    private func managedBackups(of url: URL) -> [String] {
        let directory = url.deletingLastPathComponent()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter {
            ManagedBackup.stamp(
                ofManagedBackup: $0,
                base: url.deletingPathExtension().lastPathComponent,
                ext: url.pathExtension) != nil
        }
    }

    /// One managed event per provider, so the fixtures plant the broken hook
    /// exactly where the reconciler is going to look.
    private struct Connector {
        let provider: String
        let event: String
        let file: (ProviderConfigurationPaths) -> URL
    }

    private let connectors = [
        Connector(provider: "gemini-cli", event: "BeforeAgent", file: { $0.gemini }),
        Connector(provider: "qwen-code", event: "PermissionRequest", file: { $0.qwen }),
    ]

    private func write(_ object: [String: Any], to url: URL) throws -> Data {
        let data = try JSONSerialization.data(
            withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: url, options: .atomic)
        return data
    }

    func testACommandlessHookObjectBlocksTheReconcileAndLeavesTheFileUntouched() throws {
        // Each of these declares a type and then fails to say what to run.
        let brokenHooks: [(String, [String: Any])] = [
            ("missing type", ["command": "/bin/true"]),
            ("type command, no command at all", ["type": "command"]),
            (
                "named hook with a type but no command",
                ["name": "some-other-tool", "type": "command"]
            ),
            ("command is empty", ["type": "command", "command": ""]),
            ("command is not a string", ["type": "command", "command": 7]),
            (
                "a type we do not implement, still no command",
                ["type": "http", "url": "https://example.invalid"]
            ),
            ("type is not a string", ["type": 7, "command": "/bin/true"]),
            ("type is empty", ["type": "", "command": "/bin/true"]),
        ]

        for connector in connectors {
            for (label, hook) in brokenHooks {
                let context = "\(connector.provider)/\(label)"
                let url = connector.file(paths)
                let fixture: [String: Any] = [
                    "theme": "dark",
                    "hooks": [connector.event: [["matcher": "*", "hooks": [hook]]]],
                ]
                let original = try write(fixture, to: url)
                let backupsBefore = managedBackups(of: url)

                let status = ProviderIntegrationManager.status(
                    paths: paths, relayInvocation: relay)
                XCTAssertEqual(
                    status.first { $0.provider == connector.provider }?.reason,
                    .malformedConfiguration,
                    "\(context): status accepted a malformed hook")

                let results = ProviderIntegrationManager.reconcile(
                    paths: paths, relayInvocation: relay)
                let result = try XCTUnwrap(
                    results.first { $0.provider == connector.provider }, context)

                XCTAssertEqual(
                    result.state, .blocked,
                    "\(context): a hook we cannot read must not report as configured")
                XCTAssertEqual(
                    result.reason, .malformedConfiguration,
                    "\(context): reported \(result.reason)")
                XCTAssertNil(
                    result.backupFileName,
                    "\(context): a refused reconcile has nothing to back up")
                XCTAssertEqual(
                    try Data(contentsOf: url), original,
                    "\(context): the refused reconcile rewrote the file")
                XCTAssertEqual(
                    managedBackups(of: url), backupsBefore,
                    "\(context): a refused reconcile wrote a backup")

                let uninstall = ProviderIntegrationManager.uninstallAll(
                    paths: paths, relayInvocation: relay)
                XCTAssertEqual(
                    uninstall.first { $0.provider == connector.provider }?.reason,
                    .malformedConfiguration,
                    "\(context): uninstall accepted a malformed hook")
                XCTAssertEqual(
                    try Data(contentsOf: url), original,
                    "\(context): uninstall rewrote a malformed file")

                // The refusal is scoped to the provider that owns the broken
                // file; the healthy connectors in the same run still get their
                // entries. A guard that stopped everything would be a different
                // defect wearing the same green test.
                XCTAssertTrue(
                    results.contains {
                        $0.provider != connector.provider && $0.state == .configured
                    },
                    "\(context): one broken provider blocked the healthy ones")

                try FileManager.default.removeItem(at: url)
            }
        }
    }

    /// The negative control: the same reconcile, the same events, with hooks
    /// that really are foreign rather than broken. They survive untouched
    /// beside our own entry and the provider reports `.configured`, so the
    /// refusal above cannot be produced by a check that rejects everything it
    /// did not write itself.
    func testWellFormedForeignHooksStillReconcileAndSurvive() throws {
        for connector in connectors {
            let context = connector.provider
            let url = connector.file(paths)
            let foreign: [String: Any] = [
                "name": "some-other-tool",
                "type": "command",
                "command": "/usr/bin/false",
            ]
            let fixture: [String: Any] = [
                "theme": "dark",
                "hooks": [connector.event: [["matcher": "*", "hooks": [foreign]]]],
            ]
            _ = try write(fixture, to: url)

            let results = ProviderIntegrationManager.reconcile(
                paths: paths, relayInvocation: relay)
            let result = try XCTUnwrap(
                results.first { $0.provider == connector.provider }, context)

            XCTAssertEqual(result.state, .configured, context)
            XCTAssertEqual(result.reason, .none, context)

            let after = try XCTUnwrap(
                JSONSerialization.jsonObject(with: try Data(contentsOf: url))
                    as? [String: Any], context)
            XCTAssertEqual(after["theme"] as? String, "dark", "\(context): siblings survive")
            let hooks = try XCTUnwrap(after["hooks"] as? [String: Any], context)
            let entries = try XCTUnwrap(hooks[connector.event] as? [[String: Any]], context)
            let inner = entries.flatMap { $0["hooks"] as? [[String: Any]] ?? [] }
            XCTAssertTrue(
                inner.contains { NSDictionary(dictionary: $0).isEqual(to: foreign) },
                "\(context): the foreign command hook survives untouched")
            XCTAssertTrue(
                inner.contains { $0["name"] as? String == "aism-session-monitor" },
                "\(context): our own hook really was installed")

            try FileManager.default.removeItem(at: url)
        }
    }

    func testMalformedArraysAreRejectedByStatusReconcileAndUninstall() throws {
        let malformedValues: [(String, Any)] = [
            ("event is not an array", "bad"),
            ("event contains a scalar", [7]),
            ("entry has no hooks array", [["matcher": "*"]]),
            ("nested hooks is not an array", [["hooks": "bad"]]),
            ("nested hooks contains a scalar", [["hooks": [7]]]),
        ]

        for connector in connectors {
            for (label, malformed) in malformedValues {
                let context = "\(connector.provider)/\(label)"
                let url = connector.file(paths)
                let original = try write(
                    ["hooks": [connector.event: malformed]], to: url)

                let status = ProviderIntegrationManager.status(
                    paths: paths, relayInvocation: relay)
                XCTAssertEqual(
                    status.first { $0.provider == connector.provider }?.reason,
                    .malformedConfiguration, context)

                let reconcile = ProviderIntegrationManager.reconcile(
                    paths: paths, relayInvocation: relay)
                XCTAssertEqual(
                    reconcile.first { $0.provider == connector.provider }?.reason,
                    .malformedConfiguration, context)
                XCTAssertEqual(try Data(contentsOf: url), original, context)

                let uninstall = ProviderIntegrationManager.uninstallAll(
                    paths: paths, relayInvocation: relay)
                XCTAssertEqual(
                    uninstall.first { $0.provider == connector.provider }?.reason,
                    .malformedConfiguration, context)
                XCTAssertEqual(try Data(contentsOf: url), original, context)

                try FileManager.default.removeItem(at: url)
            }
        }
    }

    /// The reconcile must refuse before it writes anything, not part-way
    /// through: a broken hook on the *last* managed event of each provider
    /// leaves the earlier events exactly as they were, with nothing of ours
    /// added to them.
    func testABrokenHookOnTheLastEventStillPreventsEveryWrite() throws {
        let cases: [(Connector, String)] = [
            (connectors[0], "SessionEnd"),
            (connectors[1], "SessionEnd"),
        ]

        for (connector, lastEvent) in cases {
            let context = connector.provider
            let url = connector.file(paths)
            let fixture: [String: Any] = [
                "hooks": [lastEvent: [["hooks": [["type": "command"]]]]]
            ]
            let original = try write(fixture, to: url)

            let results = ProviderIntegrationManager.reconcile(
                paths: paths, relayInvocation: relay)

            XCTAssertEqual(
                results.first { $0.provider == connector.provider }?.reason,
                .malformedConfiguration,
                context)
            XCTAssertEqual(
                try Data(contentsOf: url), original,
                "\(context): an earlier event was written before the refusal")

            try FileManager.default.removeItem(at: url)
        }
    }
}
