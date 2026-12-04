import XCTest
@testable import InstallerKit

/// Uninstall used to remove Claude's entries and nothing else. Five other
/// providers kept hook entries pointing at a relay that was about to disappear:
/// `CodexHookInstaller.uninstall` had no caller at all, and Gemini, Kimi, Qwen
/// and Grok had no removal path in the first place.
final class UninstallAllProvidersTests: XCTestCase {

    private var home: URL!
    private var paths: ProviderConfigurationPaths!
    private let relay = RelayInvocation(executable: "/usr/bin/true")

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-uninstall-\(UUID().uuidString)")
        // Create every provider home so reconcile treats them as installed.
        for directory in [".claude", ".codex", ".gemini", ".kimi-code", ".qwen", ".grok/hooks"] {
            try FileManager.default.createDirectory(
                at: home.appendingPathComponent(directory),
                withIntermediateDirectories: true)
        }
        paths = ProviderConfigurationPaths(root: home)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: home)
    }

    private func fileContains(_ url: URL, _ needle: String) -> Bool {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return false }
        return text.contains(needle)
    }

    /// Every configuration file that exists and mentions AISM after a reconcile.
    private func filesMentioningAISM() -> [String] {
        [
            paths.claude, paths.codex, paths.codexHooks,
            paths.gemini, paths.kimi, paths.qwen, paths.grok,
        ]
        .filter { fileContains($0, "aism-session-monitor") }
        .map(\.lastPathComponent)
    }

    /// Renamed on 2026-08-18. It used to promise "...AndSurvivesTheNextReconcile"
    /// and never ran a reconcile, so it certified coverage it did not have; the
    /// defect it implied it was guarding (a launch reconcile putting everything
    /// back) went unnoticed until an external review found it. The surviving
    /// half is tested where the decision lives, in ProviderSetupOptOutPolicy.
    func testUninstallRemovesEveryProvider() throws {
        // Seed the two foreign files that need to exist to be detected.
        try Data("{}".utf8).write(to: paths.gemini)
        try Data("{}".utf8).write(to: paths.qwen)
        try Data("".utf8).write(to: paths.kimi)

        let configured = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay)
        XCTAssertTrue(
            configured.contains { $0.state == .configured },
            "the fixture must actually install something to be worth uninstalling")
        XCTAssertFalse(
            filesMentioningAISM().isEmpty,
            "precondition: entries exist before the uninstall")

        ProviderIntegrationManager.uninstallAll(paths: paths, relayInvocation: relay)

        XCTAssertEqual(
            filesMentioningAISM(), [],
            "no AISM entry may survive an uninstall")
    }

    /// The half the old name promised: a guarded reconcile after an uninstall
    /// must not write. Here the guard is exhausted, which is what an opt-out
    /// produces in the app; the policy test covers the persistent decision.
    func testAGuardedReconcileAfterUninstallWritesNothingBack() throws {
        try Data("{}".utf8).write(to: paths.gemini)
        try Data("{}".utf8).write(to: paths.qwen)
        try Data("".utf8).write(to: paths.kimi)
        _ = ProviderIntegrationManager.reconcile(paths: paths, relayInvocation: relay)
        ProviderIntegrationManager.uninstallAll(paths: paths, relayInvocation: relay)
        XCTAssertEqual(filesMentioningAISM(), [])

        let blocked = AutomaticWriteGuard(
            limits: .init(minimumInterval: 300, maxWritesPerDay: 3, maxWritesPerProcess: 0))
        _ = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay, writeGuard: blocked)

        XCTAssertEqual(
            filesMentioningAISM(), [],
            "a refused reconcile must not restore what the uninstall removed")
    }

    func testUninstallIsIdempotent() throws {
        try Data("{}".utf8).write(to: paths.gemini)
        try Data("{}".utf8).write(to: paths.qwen)
        try Data("".utf8).write(to: paths.kimi)
        _ = ProviderIntegrationManager.reconcile(paths: paths, relayInvocation: relay)

        ProviderIntegrationManager.uninstallAll(paths: paths, relayInvocation: relay)
        let second = ProviderIntegrationManager.uninstallAll(
            paths: paths, relayInvocation: relay)

        XCTAssertFalse(
            second.contains { $0.state == .configured },
            "a second uninstall has nothing left to change")
        XCTAssertEqual(filesMentioningAISM(), [])
    }

    func testUninstallKeepsForeignEntriesByteForByte() throws {
        let foreignGemini: [String: Any] = [
            "theme": "dark",
            "hooks": [
                "SessionStart": [
                    [
                        "hooks": [
                            ["name": "someone-else", "type": "command", "command": "/usr/bin/false"]
                        ]
                    ]
                ]
            ],
        ]
        try JSONSerialization
            .data(withJSONObject: foreignGemini, options: [.prettyPrinted, .sortedKeys])
            .write(to: paths.gemini)
        try Data("{}".utf8).write(to: paths.qwen)
        try Data("# my kimi config\n".utf8).write(to: paths.kimi)

        _ = ProviderIntegrationManager.reconcile(paths: paths, relayInvocation: relay)
        ProviderIntegrationManager.uninstallAll(paths: paths, relayInvocation: relay)

        let after =
            try JSONSerialization.jsonObject(
                with: try Data(contentsOf: paths.gemini)) as! [String: Any]
        XCTAssertEqual(after["theme"] as? String, "dark", "foreign settings survive")
        let hooks = after["hooks"] as? [String: Any] ?? [:]
        let entries = hooks["SessionStart"] as? [[String: Any]] ?? []
        let names =
            entries
            .flatMap { $0["hooks"] as? [[String: Any]] ?? [] }
            .compactMap { $0["name"] as? String }
        XCTAssertEqual(names, ["someone-else"], "the foreign hook is untouched")

        XCTAssertTrue(
            fileContains(paths.kimi, "# my kimi config"),
            "foreign TOML content survives the managed-block removal")
    }

    /// Grok's document belongs to AISM alone, so removal deletes it, and only it.
    func testGrokManagedFileIsDeletedButItsDirectorySurvives() throws {
        _ = ProviderIntegrationManager.reconcile(paths: paths, relayInvocation: relay)
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.grok.path))
        let neighbour = paths.grok.deletingLastPathComponent()
            .appendingPathComponent("someone-elses-hook.json")
        try Data("{}".utf8).write(to: neighbour)

        ProviderIntegrationManager.uninstallAll(paths: paths, relayInvocation: relay)

        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.grok.path))
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: neighbour.path),
            "a foreign hook file in the same directory must survive")
    }

    func testUninstallReportsNotDetectedForAbsentProviders() throws {
        let empty = home.appendingPathComponent("empty-home")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)

        let results = ProviderIntegrationManager.uninstallAll(
            paths: ProviderConfigurationPaths(root: empty), relayInvocation: relay)

        XCTAssertFalse(results.isEmpty)
        for result in results {
            XCTAssertEqual(
                result.state, .notDetected,
                "\(result.provider) is not installed and must not be an error")
        }
    }

    /// From the pre-push review: an event array that holds nothing of ours must
    /// not be rewritten. The first version reported `.configured` for a file
    /// AISM had never touched, because an empty cleaned list was taken as
    /// "we emptied it".
    func testForeignOnlyConfigurationIsNotRewritten() throws {
        let foreign: [String: Any] = [
            "hooks": [
                // SessionStart is one of the events the uninstaller actually
                // walks for Gemini, so the foreign entry sits in its path
                // rather than beside it.
                "SessionStart": [
                    [
                        "hooks": [
                            ["name": "someone-else", "command": "/usr/bin/true"]
                        ]
                    ]
                ],
                "Notification": [],
            ]
        ]
        let data = try JSONSerialization.data(
            withJSONObject: foreign, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: paths.gemini)
        try Data("{}".utf8).write(to: paths.qwen)

        let results = ProviderIntegrationManager.uninstallAll(
            paths: paths, relayInvocation: relay)

        let gemini = try XCTUnwrap(results.first { $0.provider == "gemini-cli" })
        XCTAssertNotEqual(
            gemini.state, .configured,
            "a file with none of our entries must not be reported as changed")
        XCTAssertEqual(
            try Data(contentsOf: paths.gemini), data,
            "the foreign file must be byte-for-byte unchanged")
    }

    /// An entry that carries siblings next to our hook keeps them.
    func testSiblingKeysSurviveWhenOurHookIsRemoved() throws {
        let mixed: [String: Any] = [
            "hooks": [
                "SessionStart": [
                    [
                        "matcher": "*",
                        "hooks": [
                            [
                                "name": "aism-session-monitor",
                                "type": "command",
                                "command": "/old/relay",
                            ]
                        ],
                    ]
                ]
            ]
        ]
        try JSONSerialization
            .data(withJSONObject: mixed, options: [.prettyPrinted, .sortedKeys])
            .write(to: paths.gemini)
        try Data("{}".utf8).write(to: paths.qwen)

        ProviderIntegrationManager.uninstallAll(paths: paths, relayInvocation: relay)

        let after =
            try JSONSerialization.jsonObject(
                with: try Data(contentsOf: paths.gemini)) as! [String: Any]
        let hooks = after["hooks"] as? [String: Any] ?? [:]
        let entries = hooks["SessionStart"] as? [[String: Any]] ?? []
        XCTAssertEqual(entries.count, 1, "the entry survives because it has a sibling")
        XCTAssertEqual(entries.first?["matcher"] as? String, "*")
        XCTAssertTrue((entries.first?["hooks"] as? [Any] ?? []).isEmpty)
    }

    /// Muse handlers carry no `name` marker. Removal still has to find them
    /// from the relay command, and the settings file itself stays.
    func testUninstallRemovesMuseHandlersAndKeepsTheSettingsFile() throws {
        try FileManager.default.createDirectory(
            at: paths.museCode.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        let document: [String: Any] = [
            "schema_version": 1,
            "theme": "dark",
            "hooks": [
                "SessionStart": [
                    [
                        "matcher": "*",
                        "hooks": [
                            ["name": "foreign", "type": "command", "command": "/usr/bin/false"],
                            [
                                "type": "command",
                                "command": "/Applications/AISM.app/Contents/MacOS/aism relay --provider muse-code",
                                "timeout": 5,
                                "statusMessage": "AI Session Monitor",
                            ],
                        ],
                    ]
                ]
            ],
        ]
        try JSONSerialization.data(
            withJSONObject: document, options: [.prettyPrinted, .sortedKeys]
        )
        .write(to: paths.museCode)

        let results = ProviderIntegrationManager.uninstallAll(
            paths: paths, relayInvocation: relay)
        let muse = try XCTUnwrap(results.first { $0.provider == "muse-code" })
        XCTAssertEqual(muse.state, .configured)
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.museCode.path))

        let after = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: paths.museCode)) as? [String: Any])
        XCTAssertEqual(after["schema_version"] as? Int, 1)
        XCTAssertEqual(after["theme"] as? String, "dark")
        let text = try String(contentsOf: paths.museCode, encoding: .utf8)
        XCTAssertFalse(text.contains("aism relay"))
        XCTAssertTrue(text.contains("foreign"))
    }
}
