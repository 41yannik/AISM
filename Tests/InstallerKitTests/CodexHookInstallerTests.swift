import XCTest
@testable import InstallerKit

final class CodexHookInstallerTests: XCTestCase {
    private var directory: URL!
    private var hooksURL: URL!
    private var configURL: URL!
    private let relay = RelayInvocation(
        executable: "/Applications/AISM.app/Contents/MacOS/aism-relay",
        arguments: ["--socket", "/tmp/aism.sock"])

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-codex-hooks-\(UUID().uuidString)")
        hooksURL = directory.appendingPathComponent(".codex/hooks.json")
        configURL = directory.appendingPathComponent(".codex/config.toml")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testRepairPreservesForeignHooksAndUnknownFieldsAndIsIdempotent() throws {
        try FileManager.default.createDirectory(
            at: hooksURL.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        let original: [String: Any] = [
            "description": "foreign document metadata",
            "future": ["enabled": true],
            "hooks": [
                "SessionStart": [
                    [
                        "matcher": "startup",
                        "description": "foreign group",
                        "futureGroupField": 7,
                        "hooks": [
                            [
                                "name": "foreign-hook",
                                "type": "command",
                                "command": "/usr/bin/true",
                                "futureHandlerField": "preserve-me",
                            ]
                        ],
                    ]
                ],
                "FutureEvent": [
                    [
                        "future": "untouched",
                        "hooks": [
                            [
                                "type": "command",
                                "command": "/usr/bin/false",
                            ]
                        ],
                    ]
                ],
            ],
        ]
        try JSONSerialization.data(withJSONObject: original).write(to: hooksURL)

        let first = try CodexHookInstaller.repair(
            hooksURL: hooksURL,
            configURL: configURL,
            relayInvocation: relay,
            now: Date(timeIntervalSince1970: 123))
        XCTAssertTrue(first.changed)
        XCTAssertNotNil(first.backupURL)

        let root = try readRoot()
        XCTAssertEqual(root["description"] as? String, "foreign document metadata")
        XCTAssertEqual((root["future"] as? [String: Any])?["enabled"] as? Bool, true)
        let hooks = try XCTUnwrap(root["hooks"] as? [String: Any])
        XCTAssertNotNil(hooks["FutureEvent"])
        let start = try XCTUnwrap(hooks["SessionStart"] as? [[String: Any]])
        let foreignGroup = try XCTUnwrap(start.first { $0["matcher"] as? String == "startup" })
        XCTAssertEqual(foreignGroup["description"] as? String, "foreign group")
        XCTAssertEqual(foreignGroup["futureGroupField"] as? Int, 7)
        let foreign = try XCTUnwrap(
            (foreignGroup["hooks"] as? [[String: Any]])?.first)
        XCTAssertEqual(foreign["futureHandlerField"] as? String, "preserve-me")

        let expected = CodexHookInstaller.invocation(from: relay).displayCommand
        for event in CodexHookInstaller.managedHookEvents {
            let entries = try XCTUnwrap(hooks[event] as? [[String: Any]], event)
            let handlers = entries.flatMap { $0["hooks"] as? [[String: Any]] ?? [] }
            let managed = handlers.filter {
                $0["name"] as? String == CodexHookInstaller.marker
            }
            XCTAssertEqual(managed.count, 1, event)
            XCTAssertEqual(managed[0]["command"] as? String, expected, event)
            XCTAssertEqual(managed[0]["timeout"] as? Int, 3, event)
        }

        let second = try CodexHookInstaller.repair(
            hooksURL: hooksURL,
            configURL: configURL,
            relayInvocation: relay)
        XCTAssertFalse(second.changed)
        XCTAssertNil(second.backupURL)
    }

    func testMalformedHooksFailClosedWithoutOverwrite() throws {
        try FileManager.default.createDirectory(
            at: hooksURL.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        let malformed = Data(#"{"hooks":{"SessionStart":"not-an-array"}}"#.utf8)
        try malformed.write(to: hooksURL)

        XCTAssertThrowsError(
            try CodexHookInstaller.repair(
                hooksURL: hooksURL,
                configURL: configURL,
                relayInvocation: relay))
        XCTAssertEqual(try Data(contentsOf: hooksURL), malformed)
    }

    func testDisabledHooksBlockRepairWithoutChangingEitherFile() throws {
        try FileManager.default.createDirectory(
            at: configURL.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        let config = Data("[features]\nhooks = false\n".utf8)
        try config.write(to: configURL)

        XCTAssertThrowsError(
            try CodexHookInstaller.repair(
                hooksURL: hooksURL,
                configURL: configURL,
                relayInvocation: relay)
        ) { error in
            XCTAssertEqual(error as? CodexHookInstaller.InstallerError, .hooksDisabled)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: hooksURL.path))
        XCTAssertEqual(try Data(contentsOf: configURL), config)
        XCTAssertEqual(
            CodexHookInstaller.status(
                hooksURL: hooksURL,
                configURL: configURL,
                relayInvocation: relay),
            .disabledGlobally)
    }

    func testRepairAndBackupUseOwnerOnlyPermissions() throws {
        try FileManager.default.createDirectory(
            at: hooksURL.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try Data(#"{"description":"existing"}"#.utf8).write(to: hooksURL)
        let outcome = try CodexHookInstaller.repair(
            hooksURL: hooksURL,
            configURL: configURL,
            relayInvocation: relay)
        let backup = try XCTUnwrap(outcome.backupURL)

        XCTAssertEqual(permissions(hooksURL), 0o600)
        XCTAssertEqual(permissions(backup), 0o600)
        XCTAssertEqual(permissions(hooksURL.deletingLastPathComponent()), 0o700)
    }

    func testUninstallRemovesOnlyNamedHandlers() throws {
        _ = try CodexHookInstaller.repair(
            hooksURL: hooksURL,
            configURL: configURL,
            relayInvocation: relay)
        var root = try readRoot()
        var hooks = try XCTUnwrap(root["hooks"] as? [String: Any])
        var entries = try XCTUnwrap(hooks["SessionStart"] as? [[String: Any]])
        entries.append([
            "hooks": [
                [
                    "name": "foreign",
                    "type": "command",
                    "command": "/usr/bin/true",
                ]
            ]
        ])
        hooks["SessionStart"] = entries
        root["hooks"] = hooks
        try JSONSerialization.data(withJSONObject: root).write(to: hooksURL)

        let first = try CodexHookInstaller.uninstall(hooksURL: hooksURL)
        XCTAssertTrue(first.changed)
        let updated = try readRoot()
        let updatedHooks = try XCTUnwrap(updated["hooks"] as? [String: Any])
        let start = try XCTUnwrap(updatedHooks["SessionStart"] as? [[String: Any]])
        let handlers = start.flatMap { $0["hooks"] as? [[String: Any]] ?? [] }
        XCTAssertEqual(handlers.map { $0["name"] as? String }, ["foreign"])
        XCTAssertFalse(String(describing: updated).contains(CodexHookInstaller.marker))

        let second = try CodexHookInstaller.uninstall(hooksURL: hooksURL)
        XCTAssertFalse(second.changed)
    }

    private func readRoot() throws -> [String: Any] {
        try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: hooksURL))
                as? [String: Any])
    }

    /// Codex fires no `PostToolUseFailure` (checked against its event list,
    /// CLI 0.159.2), but it does fire `Interrupt`.
    func testManagedEventsMatchTheEventsCodexFires() {
        XCTAssertFalse(CodexHookInstaller.managedHookEvents.contains("PostToolUseFailure"))
        XCTAssertTrue(CodexHookInstaller.managedHookEvents.contains("Interrupt"))
        XCTAssertEqual(
            Set(CodexHookInstaller.managedHookEvents).count,
            CodexHookInstaller.managedHookEvents.count)
    }

    /// An older build wrote an AISM handler under `PostToolUseFailure`. Repair
    /// removes exactly that handler, keeps a foreign one under the same event,
    /// installs `Interrupt`, and is idempotent afterwards.
    func testRepairRetiresStaleAISMHandlersAndKeepsForeignOnes() throws {
        try FileManager.default.createDirectory(
            at: hooksURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let stale: [String: Any] = [
            "name": "aism-session-monitor", "type": "command",
            "command": "/old/aism-relay --provider codex --codex-hook-response",
            "timeout": 3,
        ]
        let foreign: [String: Any] = ["type": "command", "command": "/usr/bin/true"]
        let original: [String: Any] = [
            "hooks": [
                "PostToolUseFailure": [["hooks": [stale]], ["hooks": [foreign]]],
                "PostCompact": [["hooks": [stale, foreign]]],
            ]
        ]
        try JSONSerialization.data(withJSONObject: original).write(to: hooksURL)

        XCTAssertTrue(
            try CodexHookInstaller.repair(
                hooksURL: hooksURL, configURL: configURL, relayInvocation: relay
            ).changed)
        let root = try XCTUnwrap(
            JSONSerialization.jsonObject(
                with: Data(contentsOf: hooksURL)) as? [String: Any])
        let hooks = try XCTUnwrap(root["hooks"] as? [String: Any])
        func handlers(_ event: String) -> [[String: Any]] {
            ((hooks[event] as? [[String: Any]]) ?? []).flatMap {
                $0["hooks"] as? [[String: Any]] ?? []
            }
        }
        XCTAssertEqual(handlers("PostToolUseFailure").count, 1)
        XCTAssertEqual(handlers("PostToolUseFailure").first?["command"] as? String, "/usr/bin/true")
        XCTAssertEqual(handlers("PostCompact").map { $0["command"] as? String }, ["/usr/bin/true"])
        XCTAssertTrue(
            handlers("Interrupt").contains {
                $0["name"] as? String == "aism-session-monitor"
            })
        XCTAssertEqual(
            CodexHookInstaller.status(
                hooksURL: hooksURL, configURL: configURL, relayInvocation: relay), .complete)
        XCTAssertFalse(
            try CodexHookInstaller.repair(
                hooksURL: hooksURL, configURL: configURL, relayInvocation: relay
            ).changed)
    }

    private func permissions(_ url: URL) -> Int {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes?[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }
}
