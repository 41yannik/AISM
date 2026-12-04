import XCTest
@testable import InstallerKit

final class HookSchemaConsistencyTests: XCTestCase {
    private var directory: URL!
    private var settingsURL: URL!
    private var relay: RelayInvocation!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-hook-schema-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        settingsURL = directory.appendingPathComponent("settings.json")
        let relayURL = directory.appendingPathComponent("aism-relay")
        try Data("#!/bin/sh\n".utf8).write(to: relayURL)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: relayURL.path)
        relay = RelayInvocation(executable: relayURL.path, arguments: [])
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func write(_ root: [String: Any]) throws -> Data {
        let data = try JSONSerialization.data(
            withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: settingsURL, options: .atomic)
        return data
    }

    private func assertMalformedWithoutWrite(
        _ root: [String: Any],
        label: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let original = try write(root)

        XCTAssertEqual(
            HookInstaller.status(settingsURL: settingsURL, relayInvocation: relay),
            .malformed, label, file: file, line: line)
        XCTAssertEqual(
            HookInstaller.snapshot(settingsURL: settingsURL, relayInvocation: relay),
            .init(status: .malformed, installedRelayCommands: []),
            label, file: file, line: line)
        XCTAssertFalse(
            HookInstaller.isInstalled(settingsURL: settingsURL, relayInvocation: relay),
            label, file: file, line: line)
        XCTAssertEqual(
            HookInstaller.installedRelayCommands(settingsURL: settingsURL), [],
            label, file: file, line: line)

        for operation in [
            {
                try HookInstaller.install(
                    settingsURL: self.settingsURL, relayInvocation: self.relay)
            },
            {
                try HookInstaller.repair(
                    settingsURL: self.settingsURL, relayInvocation: self.relay)
            },
            {
                try HookInstaller.uninstall(
                    settingsURL: self.settingsURL, relayInvocation: self.relay)
            },
        ] {
            XCTAssertThrowsError(try operation(), label, file: file, line: line) {
                XCTAssertEqual(
                    $0 as? HookInstaller.InstallerError, .malformedHooks,
                    label, file: file, line: line)
            }
            XCTAssertEqual(
                try Data(contentsOf: settingsURL), original,
                label, file: file, line: line)
        }
    }

    func testEveryReadAndWriteUsesTheSameMalformedSchemaDecision() throws {
        let malformed: [(String, [String: Any])] = [
            ("hooks is not an object", ["hooks": "bad"]),
            ("event is not an array", ["hooks": ["Stop": "bad"]]),
            ("entry is not an object", ["hooks": ["Stop": [7]]]),
            ("entry has no nested hooks", ["hooks": ["Stop": [["matcher": "*"]]]]),
            ("nested hooks is not an array", ["hooks": ["Stop": [["hooks": "bad"]]]]),
            ("hook is not an object", ["hooks": ["Stop": [["hooks": [7]]]]]),
            ("hook has no type", ["hooks": ["Stop": [["hooks": [["command": "/bin/true"]]]]]]),
            ("type is not a string", ["hooks": ["Stop": [["hooks": [["type": 7, "command": "/bin/true"]]]]]]),
            ("type is unknown", ["hooks": ["Stop": [["hooks": [["type": "http", "command": "/bin/true"]]]]]]),
            ("command is missing", ["hooks": ["Stop": [["hooks": [["type": "command"]]]]]]),
            (
                "args is malformed",
                [
                    "hooks": [
                        "Stop": [
                            [
                                "hooks": [
                                    [
                                        "type": "command", "command": "/bin/true", "args": [7],
                                    ]
                                ]
                            ]
                        ]
                    ]
                ]
            ),
        ]

        for (label, root) in malformed {
            try assertMalformedWithoutWrite(root, label: label)
        }
    }

    func testStructurallyValidForeignCommandSurvivesTheFullLifecycle() throws {
        let foreign: [String: Any] = [
            "name": "foreign-tool",
            "type": "command",
            "command": "/usr/bin/false",
            "futureField": true,
        ]
        _ = try write([
            "theme": "dark",
            "hooks": ["Stop": [["matcher": "*", "hooks": [foreign]]]],
        ])

        XCTAssertEqual(
            HookInstaller.status(settingsURL: settingsURL, relayInvocation: relay), .missing)
        XCTAssertTrue(
            try HookInstaller.install(
                settingsURL: settingsURL, relayInvocation: relay
            ).changed)

        let snapshot = HookInstaller.snapshot(
            settingsURL: settingsURL, relayInvocation: relay)
        XCTAssertEqual(snapshot.status, .complete)
        XCTAssertEqual(snapshot.installedRelayCommands, [relay.displayCommand])
        XCTAssertFalse(
            try HookInstaller.repair(
                settingsURL: settingsURL, relayInvocation: relay
            ).changed)
        XCTAssertTrue(
            try HookInstaller.uninstall(
                settingsURL: settingsURL, relayInvocation: relay
            ).changed)

        let root = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: settingsURL))
                as? [String: Any])
        XCTAssertEqual(root["theme"] as? String, "dark")
        let events = try XCTUnwrap(root["hooks"] as? [String: Any])
        let entries = try XCTUnwrap(events["Stop"] as? [[String: Any]])
        let remaining = entries.flatMap { $0["hooks"] as? [[String: Any]] ?? [] }
        XCTAssertEqual(remaining.count, 1)
        XCTAssertTrue(NSDictionary(dictionary: remaining[0]).isEqual(to: foreign))
    }

    func testInvalidJSONRemainsUnreadableAndIsNeverOverwritten() throws {
        let original = Data("{not-json".utf8)
        try original.write(to: settingsURL)

        XCTAssertEqual(
            HookInstaller.status(settingsURL: settingsURL, relayInvocation: relay),
            .unreadable)
        XCTAssertThrowsError(
            try HookInstaller.install(
                settingsURL: settingsURL, relayInvocation: relay))
        XCTAssertEqual(try Data(contentsOf: settingsURL), original)
    }
}
