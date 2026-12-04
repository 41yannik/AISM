import XCTest
@testable import InstallerKit

/// Muse Code's handler object is a closed set, so the installer must not write
/// Qwen's `name` marker. Identity lives in the relay command.
final class MuseCodeHookInstallerTests: XCTestCase {
    private var root: URL!
    private var paths: ProviderConfigurationPaths!
    private var relay: RelayInvocation!

    private let forbiddenEvents = [
        "PreToolUse", "PostToolBatch", "PreLLMCall", "PostLLMCall",
        "PreCompact", "PostCompact", "SubagentStart", "SubagentStop",
    ]

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-muse-hooks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        paths = ProviderConfigurationPaths(root: root)
        relay = RelayInvocation(executable: root.appendingPathComponent("aism").path)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private var flaggedCommand: String {
        RelayInvocation(
            executable: relay.executable,
            arguments: relay.arguments + ["--provider", "muse-code"]
        ).displayCommand
    }

    private func reconcile(
        lookup: @escaping (String) -> String? = { $0 == "muse" ? "/usr/local/bin/muse" : nil }
    ) -> [ProviderIntegrationResult] {
        ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay, executableLookup: lookup)
    }

    private func status(
        lookup: @escaping (String) -> String? = { $0 == "muse" ? "/usr/local/bin/muse" : nil }
    ) -> [ProviderIntegrationResult] {
        ProviderIntegrationManager.status(
            paths: paths, relayInvocation: relay, probe: { _ in .ok },
            executableLookup: lookup)
    }

    private func muse(_ results: [ProviderIntegrationResult]) throws -> ProviderIntegrationResult {
        try XCTUnwrap(results.first { $0.provider == "muse-code" })
    }

    private func makeMuseDirectory() throws {
        try FileManager.default.createDirectory(
            at: paths.museCode.deletingLastPathComponent(),
            withIntermediateDirectories: true)
    }

    @discardableResult
    private func write(_ object: [String: Any]) throws -> Data {
        let data = try JSONSerialization.data(
            withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: paths.museCode, options: .atomic)
        return data
    }

    private func readRoot() throws -> [String: Any] {
        let data = try Data(contentsOf: paths.museCode)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func entries(in root: [String: Any], event: String) -> [[String: Any]] {
        let hooks = root["hooks"] as? [String: Any] ?? [:]
        return hooks[event] as? [[String: Any]] ?? []
    }

    private func handlers(in root: [String: Any], event: String) -> [[String: Any]] {
        entries(in: root, event: event).flatMap { $0["hooks"] as? [[String: Any]] ?? [] }
    }

    func testFreshFileGetsSchemaVersionAndNineEvents() throws {
        try makeMuseDirectory()

        let first = try muse(reconcile())
        XCTAssertEqual(first.state, .configured)
        XCTAssertEqual(first.capabilities, ["native-hooks"])
        XCTAssertTrue(flaggedCommand.contains("--provider muse-code"))

        let root = try readRoot()
        XCTAssertEqual(root["schema_version"] as? Int, 1)
        let hooks = try XCTUnwrap(root["hooks"] as? [String: Any])
        XCTAssertEqual(Set(hooks.keys), Set(ProviderIntegrationManager.museEvents))
        XCTAssertEqual(ProviderIntegrationManager.museEvents.count, 9)
        XCTAssertTrue(Set(hooks.keys).isDisjoint(with: forbiddenEvents))

        for event in ProviderIntegrationManager.museEvents {
            let eventEntries = entries(in: root, event: event)
            XCTAssertEqual(eventEntries.count, 1, event)
            XCTAssertEqual(eventEntries.first?["matcher"] as? String, "*", event)
            let inner = try XCTUnwrap(eventEntries.first?["hooks"] as? [[String: Any]], event)
            XCTAssertEqual(inner.count, 1, event)
            try assertCurrentHandler(inner[0], event: event)
        }

        XCTAssertEqual(try muse(status()).state, .configured)

        let beforeSecond = try Data(contentsOf: paths.museCode)
        let second = try muse(reconcile())
        XCTAssertEqual(second.state, .unchanged)
        XCTAssertEqual(try Data(contentsOf: paths.museCode), beforeSecond)
    }

    func testExistingFileKeepsForeignHooksAndAddsAISMOnce() throws {
        try makeMuseDirectory()
        let foreign: [String: Any] = [
            "name": "foreign", "type": "command", "command": "/usr/bin/false",
        ]
        try write([
            "schema_version": 1,
            "theme": "dark",
            "hooks": ["SessionStart": [["matcher": "Edit", "hooks": [foreign]]]],
        ])

        let first = try muse(reconcile())
        XCTAssertEqual(first.state, .configured)
        XCTAssertNotNil(first.backupFileName)

        let root = try readRoot()
        XCTAssertEqual(root["theme"] as? String, "dark")
        let session = handlers(in: root, event: "SessionStart")
        XCTAssertEqual(session.filter { $0["name"] as? String == "foreign" }.count, 1)
        XCTAssertEqual(session.filter { $0["command"] as? String == flaggedCommand }.count, 1)
        let ours = try XCTUnwrap(session.first { $0["command"] as? String == flaggedCommand })
        try assertCurrentHandler(ours, event: "SessionStart")

        let second = try muse(reconcile())
        XCTAssertEqual(second.state, .unchanged)
        let again = handlers(in: try readRoot(), event: "SessionStart")
        XCTAssertEqual(again.filter { $0["command"] as? String == flaggedCommand }.count, 1)
    }

    func testStaleAISMHandlerIsReplaced() throws {
        try makeMuseDirectory()
        let stale: [String: Any] = [
            "name": "aism-session-monitor",
            "type": "command",
            "command": flaggedCommand,
            "timeout": 600,
            "statusMessage": "old",
        ]
        try write([
            "schema_version": 1,
            "hooks": ["Stop": [["matcher": "*", "hooks": [stale]]]],
        ])

        XCTAssertEqual(try muse(reconcile()).state, .configured)
        let stop = handlers(in: try readRoot(), event: "Stop")
        XCTAssertEqual(stop.count, 1)
        try assertCurrentHandler(stop[0], event: "Stop")
        XCTAssertNil(stop[0]["name"])
        XCTAssertEqual(try muse(reconcile()).state, .unchanged)
    }

    func testSchemaVersionTwoIsBlockedAndUntouched() throws {
        try makeMuseDirectory()
        let original = try write([
            "schema_version": 2,
            "hooks": [
                "Stop": [
                    [
                        "hooks": [
                            ["type": "command", "command": "/usr/bin/false"]
                        ]
                    ]
                ]
            ],
        ])

        let result = try muse(reconcile())
        XCTAssertEqual(result.state, .blocked)
        XCTAssertEqual(result.reason, .malformedConfiguration)
        XCTAssertEqual(try Data(contentsOf: paths.museCode), original)
        XCTAssertEqual(try muse(status()).state, .blocked)
        XCTAssertEqual(try muse(status()).reason, .malformedConfiguration)
    }

    func testFileWithoutSchemaVersionIsBlockedAndUntouched() throws {
        try makeMuseDirectory()
        let original = try write([
            "theme": "dark",
            "hooks": [
                "Stop": [
                    [
                        "hooks": [
                            ["type": "command", "command": "/usr/bin/false"]
                        ]
                    ]
                ]
            ],
        ])

        let result = try muse(reconcile())
        XCTAssertEqual(result.state, .blocked)
        XCTAssertEqual(result.reason, .malformedConfiguration)
        XCTAssertEqual(try Data(contentsOf: paths.museCode), original)
        XCTAssertFalse(
            try String(contentsOf: paths.museCode, encoding: .utf8)
                .contains("--provider muse-code"))
    }

    func testManagedHooksPathIsPreserved() throws {
        try makeMuseDirectory()
        try write([
            "schema_version": 1,
            "managed_hooks_path": "/managed/hooks.json",
            "hooks": [:],
        ])

        XCTAssertEqual(try muse(reconcile()).state, .configured)
        let root = try readRoot()
        XCTAssertEqual(root["managed_hooks_path"] as? String, "/managed/hooks.json")
        XCTAssertEqual(root["schema_version"] as? Int, 1)
        let hooks = try XCTUnwrap(root["hooks"] as? [String: Any])
        XCTAssertEqual(Set(hooks.keys), Set(ProviderIntegrationManager.museEvents))
    }

    func testDirectoryWithoutBinaryIsNotDetectedAndWritesNothing() throws {
        try makeMuseDirectory()

        let result = try muse(reconcile(lookup: { _ in nil }))
        XCTAssertEqual(result.state, .notDetected)
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.museCode.path))
    }

    func testBinaryWithoutConfigDirectoryWritesNothing() throws {
        let result = try muse(reconcile())
        XCTAssertEqual(result.state, .notDetected)
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.museCode.path))
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: paths.museCode.deletingLastPathComponent().path))
    }

    func testMalformedHooksAreBlockedAndUnchanged() throws {
        try makeMuseDirectory()
        let original = try write(["schema_version": 1, "hooks": ["Stop": "bad"]])

        let result = try muse(reconcile())
        XCTAssertEqual(result.state, .blocked)
        XCTAssertEqual(result.reason, .malformedConfiguration)
        XCTAssertEqual(try Data(contentsOf: paths.museCode), original)
    }

    func testUninstallLeavesSchemaVersionAndForeignHooks() throws {
        try makeMuseDirectory()
        let foreign: [String: Any] = [
            "name": "foreign", "type": "command", "command": "/usr/bin/false",
        ]
        let ours: [String: Any] = [
            "type": "command",
            "command": flaggedCommand,
            "timeout": 5,
            "statusMessage": "AI Session Monitor",
        ]
        try write([
            "schema_version": 1,
            "theme": "dark",
            "managed_hooks_path": "/managed/hooks.json",
            "hooks": [
                "SessionStart": [["matcher": "Edit", "hooks": [foreign, ours]]],
                "Stop": [["hooks": [ours]]],
            ],
        ])

        let removed = ProviderIntegrationManager.uninstallAll(
            paths: paths, relayInvocation: relay)
        XCTAssertEqual(try muse(removed).state, .configured)
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.museCode.path))

        let root = try readRoot()
        XCTAssertEqual(root["schema_version"] as? Int, 1)
        XCTAssertEqual(root["theme"] as? String, "dark")
        XCTAssertEqual(root["managed_hooks_path"] as? String, "/managed/hooks.json")
        let hooks = try XCTUnwrap(root["hooks"] as? [String: Any])
        XCTAssertNil(hooks["Stop"])
        let session = handlers(in: root, event: "SessionStart")
        XCTAssertEqual(session.count, 1)
        XCTAssertEqual(session[0]["name"] as? String, "foreign")
        XCTAssertFalse(try String(contentsOf: paths.museCode, encoding: .utf8).contains(relay.executable))
    }

    func testUninstallKeepsTheFileWhenOnlySchemaVersionRemains() throws {
        try makeMuseDirectory()
        XCTAssertEqual(try muse(reconcile()).state, .configured)

        let removed = ProviderIntegrationManager.uninstallAll(
            paths: paths, relayInvocation: relay)
        XCTAssertEqual(try muse(removed).state, .configured)
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.museCode.path))
        let root = try readRoot()
        XCTAssertEqual(root["schema_version"] as? Int, 1)
        XCTAssertNil(root["hooks"])
    }

    func testStatusIsNotDetectedWithoutAConfigDirectory() throws {
        XCTAssertEqual(try muse(status()).state, .notDetected)
    }

    func testStatusIsNotDetectedForDirectoryWithoutBinary() throws {
        try makeMuseDirectory()
        try write(["schema_version": 1, "hooks": [:]])
        XCTAssertEqual(try muse(status(lookup: { _ in nil })).state, .notDetected)
    }

    func testStatusIsMissingWhenAMuseEventLacksTheCurrentHandler() throws {
        try makeMuseDirectory()
        try write(["schema_version": 1, "hooks": [:]])
        XCTAssertEqual(try muse(status()).state, .missing)
    }

    func testAHandlerUnderANarrowMatcherIsMovedBackToTheWildcard() throws {
        try makeMuseDirectory()
        let current: [String: Any] = [
            "type": "command",
            "command": flaggedCommand,
            "timeout": 5,
            "statusMessage": "AI Session Monitor",
        ]
        try write([
            "schema_version": 1,
            "hooks": ["PostToolUse": [["matcher": "Edit", "hooks": [current]]]],
        ])
        XCTAssertEqual(try muse(status()).state, .missing)

        let repaired = try muse(reconcile())
        XCTAssertEqual(repaired.state, .configured)
        let post = entries(in: try readRoot(), event: "PostToolUse")
        let wildcard = post.filter { ($0["matcher"] as? String) == "*" }
        XCTAssertEqual(wildcard.count, 1)
        let kept = wildcard.flatMap { $0["hooks"] as? [[String: Any]] ?? [] }
        XCTAssertEqual(kept.count, 1)
        XCTAssertEqual(kept[0]["command"] as? String, flaggedCommand)
        XCTAssertFalse(post.contains { ($0["matcher"] as? String) == "Edit" })
        XCTAssertEqual(try muse(status()).state, .configured)
    }

    private func assertCurrentHandler(
        _ hook: [String: Any], event: String, file: StaticString = #filePath, line: UInt = #line
    ) throws {
        XCTAssertEqual(
            Set(hook.keys), ["command", "statusMessage", "timeout", "type"],
            event, file: file, line: line)
        XCTAssertEqual(hook["type"] as? String, "command", event, file: file, line: line)
        XCTAssertEqual(hook["command"] as? String, flaggedCommand, event, file: file, line: line)
        XCTAssertEqual(hook["statusMessage"] as? String, "AI Session Monitor", file: file, line: line)
        XCTAssertNil(hook["name"], event, file: file, line: line)
        XCTAssertNil(hook["async"], event, file: file, line: line)
        let timeout = try XCTUnwrap(hook["timeout"] as? NSNumber, event, file: file, line: line)
        XCTAssertEqual(timeout.intValue, 5, event, file: file, line: line)
        XCTAssertEqual(timeout.doubleValue, 5, event, file: file, line: line)
        let type = String(cString: timeout.objCType)
        XCTAssertTrue(
            type == "q" || type == "i" || type == "l",
            "timeout must be an integer, objCType \(type)", file: file, line: line)
        XCTAssertTrue(
            flaggedCommand.contains("--provider muse-code"), file: file, line: line)
    }
}
