import XCTest
@testable import InstallerKit

/// `disableAllHooks` is the file owner's explicit instruction that no hook may
/// run. AISM honoured it when reading (`status()` reports `.disabledGlobally`)
/// but ignored it on every write path, so an install or an automatic repair
/// silently added entries to a configuration that had switched hooks off.
final class HooksDisabledGloballyTests: XCTestCase {

    private var directory: URL!
    private var settingsURL: URL!
    private let relayCommand =
        "/Applications/AISessionMonitor.app/Contents/MacOS/AISessionMonitor relay"

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-disabled-hooks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        settingsURL = directory.appendingPathComponent("settings.json")
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    /// Writes a settings file that switches hooks off and carries one foreign
    /// entry, so an unwanted write would be visible as a content change.
    @discardableResult
    private func writeDisabledSettings() throws -> Data {
        let root: [String: Any] = [
            "disableAllHooks": true,
            "hooks": ["SessionStart": [["hooks": [["command": "/usr/bin/true"]]]]],
        ]
        let data = try JSONSerialization.data(
            withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: settingsURL)
        return data
    }

    func testRepairRefusesWhenHooksAreDisabledGlobally() throws {
        let before = try writeDisabledSettings()

        XCTAssertThrowsError(
            try HookInstaller.repair(settingsURL: settingsURL, relayCommand: relayCommand)
        ) { error in
            XCTAssertEqual(error as? HookInstaller.InstallerError, .hooksDisabled)
        }

        XCTAssertEqual(
            try Data(contentsOf: settingsURL), before,
            "a refused repair must leave the foreign file byte-for-byte unchanged")
    }

    func testInstallRefusesWhenHooksAreDisabledGlobally() throws {
        let before = try writeDisabledSettings()

        XCTAssertThrowsError(
            try HookInstaller.install(settingsURL: settingsURL, relayCommand: relayCommand)
        ) { error in
            XCTAssertEqual(error as? HookInstaller.InstallerError, .hooksDisabled)
        }

        XCTAssertEqual(try Data(contentsOf: settingsURL), before)
    }

    func testUninstallStillWorksWhenHooksAreDisabledGlobally() throws {
        // Removing our own entries is the one write that stays allowed: it moves
        // toward what the flag asks for, and a user who disables hooks and then
        // uninstalls must not be left with our leftovers.
        //
        // The entries come from install() rather than a hand-built fixture, so
        // the test removes exactly the shape production writes.
        try JSONSerialization
            .data(withJSONObject: ["hooks": [:]], options: [.prettyPrinted, .sortedKeys])
            .write(to: settingsURL)
        XCTAssertTrue(
            try HookInstaller.install(
                settingsURL: settingsURL, relayCommand: relayCommand
            ).changed)

        var root =
            try JSONSerialization.jsonObject(
                with: try Data(contentsOf: settingsURL)) as! [String: Any]
        root["disableAllHooks"] = true
        try JSONSerialization
            .data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
            .write(to: settingsURL)

        let outcome = try HookInstaller.uninstall(
            settingsURL: settingsURL, relayCommand: relayCommand)

        XCTAssertTrue(outcome.changed)
        let after =
            try JSONSerialization.jsonObject(
                with: try Data(contentsOf: settingsURL)) as! [String: Any]
        XCTAssertEqual(after["disableAllHooks"] as? Bool, true, "the flag itself stays")
        let hooks = after["hooks"] as? [String: Any] ?? [:]
        for eventName in hooks.keys {
            let entries = hooks[eventName] as? [[String: Any]] ?? []
            let commands =
                entries
                .flatMap { $0["hooks"] as? [[String: Any]] ?? [] }
                .compactMap { $0["command"] as? String }
            XCTAssertFalse(
                commands.contains { $0.contains("AISessionMonitor") },
                "no AISM entry may survive an uninstall, \(eventName)")
        }
    }

    func testWritesStillWorkWhenTheFlagIsAbsentOrFalse() throws {
        for flag in [false, nil] as [Bool?] {
            var root: [String: Any] = ["hooks": [:]]
            if let flag { root["disableAllHooks"] = flag }
            try JSONSerialization
                .data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
                .write(to: settingsURL)

            let outcome = try HookInstaller.install(
                settingsURL: settingsURL, relayCommand: relayCommand)

            XCTAssertTrue(outcome.changed, "flag \(String(describing: flag)) must not block")
        }
    }

    /// B-5: fail-closed is right, but the reason has to be the true one. The
    /// automatic path reported `.unreadableConfiguration` for a file that reads
    /// fine and merely carries the owner's own switch, sending anyone who saw
    /// it to look for a broken file. Status has always said `.managedPolicy`.
    func testAutomaticReconcileReportsManagedPolicyNotUnreadable() throws {
        try writeDisabledSettings()

        let results = ProviderIntegrationManager.reconcile(
            paths: ProviderConfigurationPaths(root: directory, claude: settingsURL),
            relayInvocation: RelayInvocation(executable: "/usr/bin/true"))

        let claude = try XCTUnwrap(results.first { $0.provider == "claude-code" })
        XCTAssertEqual(claude.state, .blocked)
        XCTAssertEqual(claude.reason, .managedPolicy)
    }
}
