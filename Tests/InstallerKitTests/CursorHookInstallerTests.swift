import XCTest
@testable import InstallerKit

final class CursorHookInstallerTests: XCTestCase {
    private var root: URL!
    private var paths: ProviderConfigurationPaths!
    private var relay: RelayInvocation!

    private let cursorEvents = ["sessionStart", "beforeSubmitPrompt", "stop", "sessionEnd"]

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-cursor-hooks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        paths = ProviderConfigurationPaths(root: root)
        relay = RelayInvocation(executable: root.appendingPathComponent("aism").path, arguments: ["relay"])
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private var flaggedCommand: String {
        RelayInvocation(
            executable: relay.executable,
            arguments: relay.arguments + ["--provider", "cursor"]
        ).displayCommand
    }

    private func reconcile() -> [ProviderIntegrationResult] {
        ProviderIntegrationManager.reconcile(paths: paths, relayInvocation: relay, onlyDetected: true)
    }

    private func cursor(_ results: [ProviderIntegrationResult]) throws -> ProviderIntegrationResult {
        try XCTUnwrap(results.first { $0.provider == "cursor" })
    }

    private func makeCursorDirectory() throws {
        try FileManager.default.createDirectory(
            at: paths.cursorHooks.deletingLastPathComponent(), withIntermediateDirectories: true)
    }

    @discardableResult
    private func write(_ object: [String: Any]) throws -> Data {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: paths.cursorHooks, options: .atomic)
        return data
    }

    private func readRoot() throws -> [String: Any] {
        let data = try Data(contentsOf: paths.cursorHooks)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testCursorHooksMergePreservesForeignCommandsAndSkipsAMissingHome() throws {
        let missing = try cursor(reconcile())
        XCTAssertEqual(missing.state, .notDetected)
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.cursorHooks.path))
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: paths.cursorHooks.deletingLastPathComponent().path))

        try makeCursorDirectory()
        let gemini = ["hooks": [String: Any]()] as [String: Any]
        let geminiData = try JSONSerialization.data(withJSONObject: gemini, options: [.sortedKeys])
        try FileManager.default.createDirectory(
            at: paths.gemini.deletingLastPathComponent(), withIntermediateDirectories: true)
        try geminiData.write(to: paths.gemini)

        try write([
            "version": 1,
            "hooks": ["afterFileEdit": [["command": "./hooks/format.sh"]]],
        ])
        let first = try cursor(reconcile())
        XCTAssertEqual(first.state, .configured)
        let written = try readRoot()
        XCTAssertEqual(written["version"] as? Int, 1)
        let hooks = try XCTUnwrap(written["hooks"] as? [String: Any])
        let foreign = (hooks["afterFileEdit"] as? [[String: Any]])?[0]["command"] as? String
        XCTAssertEqual(foreign, "./hooks/format.sh")
        for event in cursorEvents {
            let commands = (hooks[event] as? [[String: Any]])?.compactMap { $0["command"] as? String }
            XCTAssertEqual(commands?.count, 1, event)
            XCTAssertTrue(commands?.first?.contains("--provider cursor") == true, event)
            XCTAssertFalse(commands?.first?.contains("additional_context") == true, event)
        }
        XCTAssertFalse(
            try String(contentsOf: paths.gemini, encoding: .utf8).contains("--provider cursor"),
            "Cursor reconcile must not write into Gemini settings")
        XCTAssertTrue(
            try String(contentsOf: paths.gemini, encoding: .utf8).contains("SessionStart"),
            "Gemini's own installer still owns settings.json")

        let beforeSecond = try Data(contentsOf: paths.cursorHooks)
        XCTAssertEqual(try cursor(reconcile()).state, .unchanged)
        XCTAssertEqual(try Data(contentsOf: paths.cursorHooks), beforeSecond)
    }

    func testVersionTwoIsBlockedAndUntouched() throws {
        try makeCursorDirectory()
        let original = try write([
            "version": 2,
            "hooks": ["stop": [["command": "./hooks/format.sh"]]],
        ])
        let result = try cursor(reconcile())
        XCTAssertEqual(result.state, .blocked)
        XCTAssertEqual(result.reason, .malformedConfiguration)
        XCTAssertEqual(try Data(contentsOf: paths.cursorHooks), original)
    }

    private func status() throws -> ProviderIntegrationResult {
        try cursor(
            ProviderIntegrationManager.status(
                paths: paths, relayInvocation: relay, probe: { _ in .ok }))
    }

    /// Status and reconcile used to disagree: status called a file without
    /// `version` malformed while reconcile installed into it without complaint.
    func testAFileWithoutVersionIsNotConfiguredYetInsteadOfBlocked() throws {
        try makeCursorDirectory()
        try write(["hooks": ["afterFileEdit": [["command": "./hooks/format.sh"]]]])
        XCTAssertEqual(try status().state, .missing)

        XCTAssertEqual(try cursor(reconcile()).state, .configured)
        XCTAssertEqual(try readRoot()["version"] as? Int, 1)
        XCTAssertEqual(try status().state, .configured)
    }

    /// A complete set of AISM commands without `version` is still not a
    /// finished installation, because reconcile has yet to write the version.
    func testCompleteCommandsWithoutVersionStillReportMissing() throws {
        try makeCursorDirectory()
        var hooks: [String: Any] = [:]
        for event in cursorEvents { hooks[event] = [["command": flaggedCommand]] }
        try write(["hooks": hooks])
        XCTAssertEqual(try status().state, .missing)
    }

    func testStatusStillBlocksAPresentVersionOtherThanOne() throws {
        try makeCursorDirectory()
        try write(["version": 2, "hooks": [String: Any]()])
        let result = try status()
        XCTAssertEqual(result.state, .blocked)
        XCTAssertEqual(result.reason, .malformedConfiguration)
    }

    func testUninstallRemovesOnlyTheMarkerCommand() throws {
        try makeCursorDirectory()
        try write([
            "version": 1,
            "hooks": [
                "afterFileEdit": [["command": "./hooks/format.sh"]],
                "sessionStart": [["command": "echo aism-session-monitor"]],
                "stop": [["command": flaggedCommand]],
            ],
        ])
        let removed = ProviderIntegrationManager.uninstallAll(paths: paths, relayInvocation: relay)
        XCTAssertEqual(try cursor(removed).state, .configured)
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.cursorHooks.path))
        let hooks = try XCTUnwrap((try readRoot())["hooks"] as? [String: Any])
        let foreign = (hooks["afterFileEdit"] as? [[String: Any]])?[0]["command"] as? String
        XCTAssertEqual(foreign, "./hooks/format.sh")
        XCTAssertNil(hooks["sessionStart"])
        XCTAssertNil(hooks["stop"])
        let text = try String(contentsOf: paths.cursorHooks, encoding: .utf8)
        XCTAssertFalse(text.contains("aism-session-monitor"))
        XCTAssertFalse(text.contains("--provider cursor"))
    }
}
