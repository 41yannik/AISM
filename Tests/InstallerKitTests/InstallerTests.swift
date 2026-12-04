import XCTest
@testable import InstallerKit

final class InstallerTests: XCTestCase {

    var directory: URL!
    var settingsURL: URL!
    let relayCommand = "/Applications/AISessionMonitor.app/Contents/MacOS/AISessionMonitor relay"

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-installer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        settingsURL = directory.appendingPathComponent("settings.json")
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    private func json() throws -> [String: Any] {
        let data = try Data(contentsOf: settingsURL)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func commands(for eventName: String, in root: [String: Any]) -> [String] {
        let hooks = root["hooks"] as? [String: Any] ?? [:]
        let entries = hooks[eventName] as? [[String: Any]] ?? []
        return entries.flatMap { entry -> [String] in
            let inner = entry["hooks"] as? [[String: Any]] ?? []
            return inner.compactMap { $0["command"] as? String }
        }
    }

    private func hookObjects(for eventName: String, in root: [String: Any]) -> [[String: Any]] {
        let hooks = root["hooks"] as? [String: Any] ?? [:]
        let entries = hooks[eventName] as? [[String: Any]] ?? []
        return entries.flatMap { $0["hooks"] as? [[String: Any]] ?? [] }
    }

    func testStructuredInvocationKeepsPathAndArgumentsSeparate() throws {
        let invocation = RelayInvocation(
            executable: "/Applications/AI Session Monitor's.app/Contents/MacOS/AISessionMonitor")

        _ = try HookInstaller.install(
            settingsURL: settingsURL,
            relayInvocation: invocation)

        let root = try json()
        for eventName in HookInstaller.managedHookEvents {
            let hook = try XCTUnwrap(hookObjects(for: eventName, in: root).last)
            XCTAssertEqual(hook["command"] as? String, invocation.executable)
            XCTAssertEqual(hook["args"] as? [String], ["relay"])
        }
        XCTAssertEqual(
            HookInstaller.status(settingsURL: settingsURL, relayInvocation: invocation),
            .complete)
    }

    func testStructuredRepairMigratesLegacyShellRegistration() throws {
        let invocation = RelayInvocation(executable: "/Applications/AISessionMonitor.app/Contents/MacOS/AISessionMonitor")
        _ = try HookInstaller.install(settingsURL: settingsURL, relayCommand: relayCommand)

        let result = try HookInstaller.repair(
            settingsURL: settingsURL,
            relayInvocation: invocation)

        XCTAssertTrue(result.changed)
        let hook = try XCTUnwrap(hookObjects(for: "Stop", in: try json()).last)
        XCTAssertEqual(hook["command"] as? String, invocation.executable)
        XCTAssertEqual(hook["args"] as? [String], ["relay"])
        XCTAssertFalse(
            try HookInstaller.repair(
                settingsURL: settingsURL,
                relayInvocation: invocation
            ).changed)
    }

    /// The packaged app registers the dedicated `aism-relay` binary with no
    /// arguments. That form has to be recognized as ours, otherwise every
    /// repair appends another copy of it.
    func testRepeatedRepairOfDedicatedRelayBinaryStaysIdempotent() throws {
        let invocation = RelayInvocation(
            executable: "/Applications/AISessionMonitor.app/Contents/MacOS/aism-relay",
            arguments: [])

        _ = try HookInstaller.install(settingsURL: settingsURL, relayInvocation: invocation)
        for _ in 0..<3 {
            XCTAssertFalse(
                try HookInstaller.repair(settingsURL: settingsURL, relayInvocation: invocation)
                    .changed)
        }

        let root = try json()
        for eventName in HookInstaller.managedHookEvents {
            XCTAssertEqual(commands(for: eventName, in: root), [invocation.executable], eventName)
        }
        XCTAssertEqual(
            HookInstaller.installedRelayCommands(settingsURL: settingsURL),
            [invocation.displayCommand])
    }

    /// Recovery path for files that already accumulated duplicates: a single
    /// repair has to collapse them back to one entry per event.
    func testRepairCollapsesAccumulatedDuplicatesOfDedicatedRelayBinary() throws {
        let executable = "/Applications/AISessionMonitor.app/Contents/MacOS/aism-relay"
        let invocation = RelayInvocation(executable: executable, arguments: [])
        let duplicate: [String: Any] = [
            "hooks": [["type": "command", "command": executable, "args": [String]()]]
        ]
        let existing: [String: Any] = [
            "hooks": Dictionary(
                uniqueKeysWithValues: HookInstaller.managedHookEvents.map {
                    ($0, Array(repeating: duplicate, count: 12))
                })
        ]
        try JSONSerialization.data(withJSONObject: existing).write(to: settingsURL)

        XCTAssertTrue(
            try HookInstaller.repair(settingsURL: settingsURL, relayInvocation: invocation).changed)

        let root = try json()
        for eventName in HookInstaller.managedHookEvents {
            XCTAssertEqual(commands(for: eventName, in: root), [executable], eventName)
        }
    }

    func testInstallIntoMissingFileCreatesAllManagedHooks() throws {
        let outcome = try HookInstaller.install(settingsURL: settingsURL, relayCommand: relayCommand)
        XCTAssertTrue(outcome.changed)
        XCTAssertNil(outcome.backupURL)
        let root = try json()
        for eventName in HookInstaller.managedHookEvents {
            XCTAssertEqual(commands(for: eventName, in: root), [relayCommand], eventName)
        }
    }

    func testInstallPreservesForeignSettingsAndHooks() throws {
        let existing: [String: Any] = [
            "model": "opus",
            "hooks": [
                "Stop": [["hooks": [["type": "command", "command": "other-tool notify"]]]]
            ],
        ]
        try JSONSerialization.data(withJSONObject: existing).write(to: settingsURL)

        let outcome = try HookInstaller.install(settingsURL: settingsURL, relayCommand: relayCommand)
        XCTAssertTrue(outcome.changed)
        let root = try json()
        XCTAssertEqual(root["model"] as? String, "opus")
        XCTAssertEqual(commands(for: "Stop", in: root), ["other-tool notify", relayCommand])
    }

    func testSecondInstallIsIdempotent() throws {
        _ = try HookInstaller.install(settingsURL: settingsURL, relayCommand: relayCommand)
        let before = try Data(contentsOf: settingsURL)
        let outcome = try HookInstaller.install(settingsURL: settingsURL, relayCommand: relayCommand)
        XCTAssertFalse(outcome.changed)
        XCTAssertEqual(try Data(contentsOf: settingsURL), before)
    }

    func testInstallBacksUpExistingFile() throws {
        let original = Data(#"{"model": "opus"}"#.utf8)
        try original.write(to: settingsURL)
        let outcome = try HookInstaller.install(
            settingsURL: settingsURL, relayCommand: relayCommand,
            now: Date(timeIntervalSince1970: 1_752_900_000)
        )
        let backupURL = try XCTUnwrap(outcome.backupURL)
        XCTAssertTrue(backupURL.lastPathComponent.contains("backup"))
        XCTAssertEqual(try Data(contentsOf: backupURL), original)
    }

    func testTwoChangesInSameSecondCreateDistinctBackupsOfBothPriorStates() throws {
        let original = Data(#"{"model":"opus"}"#.utf8)
        let now = Date(timeIntervalSince1970: 1_752_900_000)
        try original.write(to: settingsURL)

        let installed = try HookInstaller.install(
            settingsURL: settingsURL,
            relayCommand: relayCommand,
            now: now
        )
        let installedState = try Data(contentsOf: settingsURL)
        let removed = try HookInstaller.uninstall(
            settingsURL: settingsURL,
            relayCommand: relayCommand,
            now: now
        )

        let firstBackup = try XCTUnwrap(installed.backupURL)
        let secondBackup = try XCTUnwrap(removed.backupURL)
        XCTAssertNotEqual(firstBackup, secondBackup)
        XCTAssertEqual(try Data(contentsOf: firstBackup), original)
        XCTAssertEqual(try Data(contentsOf: secondBackup), installedState)
        XCTAssertTrue(FileManager.default.fileExists(atPath: firstBackup.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: secondBackup.path))
    }

    func testUninstallRemovesOnlyOurEntries() throws {
        let existing: [String: Any] = [
            "hooks": [
                "Stop": [["hooks": [["type": "command", "command": "other-tool notify"]]]]
            ]
        ]
        try JSONSerialization.data(withJSONObject: existing).write(to: settingsURL)
        _ = try HookInstaller.install(settingsURL: settingsURL, relayCommand: relayCommand)

        let outcome = try HookInstaller.uninstall(settingsURL: settingsURL, relayCommand: relayCommand)
        XCTAssertTrue(outcome.changed)
        let root = try json()
        XCTAssertEqual(commands(for: "Stop", in: root), ["other-tool notify"])
        // Managed events that only contained our entry disappear entirely.
        let hooks = root["hooks"] as? [String: Any] ?? [:]
        XCTAssertNil(hooks["SessionStart"])
    }

    func testUninstallWithoutOurHooksChangesNothing() throws {
        try Data(#"{"model": "opus"}"#.utf8).write(to: settingsURL)
        let outcome = try HookInstaller.uninstall(settingsURL: settingsURL, relayCommand: relayCommand)
        XCTAssertFalse(outcome.changed)
        XCTAssertEqual(try Data(contentsOf: settingsURL), Data(#"{"model": "opus"}"#.utf8))
    }

    func testInstallIntoInvalidJSONThrowsAndLeavesFileUntouched() throws {
        let broken = Data("not json".utf8)
        try broken.write(to: settingsURL)
        XCTAssertThrowsError(
            try HookInstaller.install(settingsURL: settingsURL, relayCommand: relayCommand)
        )
        XCTAssertEqual(try Data(contentsOf: settingsURL), broken)
    }

    func testInstallWithMalformedHooksThrowsAndLeavesFileUntouched() throws {
        let original = Data(#"{"hooks": "not-an-object", "model": "opus"}"#.utf8)
        try original.write(to: settingsURL)
        XCTAssertThrowsError(
            try HookInstaller.install(settingsURL: settingsURL, relayCommand: relayCommand)
        ) { error in
            XCTAssertEqual(error as? HookInstaller.InstallerError, .malformedHooks)
        }
        XCTAssertEqual(try Data(contentsOf: settingsURL), original)
    }

    func testInstallWithMalformedManagedEventThrowsAndLeavesFileUntouched() throws {
        let malformedDocuments = [
            #"{"hooks":{"Stop":"not-an-array"},"model":"opus"}"#,
            #"{"hooks":{"Stop":{"hooks":[]}},"model":"opus"}"#,
            #"{"hooks":{"Stop":[{"hooks":[]},"not-an-object"]},"model":"opus"}"#,
        ]

        for document in malformedDocuments {
            let original = Data(document.utf8)
            try original.write(to: settingsURL)

            XCTAssertThrowsError(
                try HookInstaller.install(settingsURL: settingsURL, relayCommand: relayCommand),
                document
            ) { error in
                XCTAssertEqual(error as? HookInstaller.InstallerError, .malformedHooks)
            }
            XCTAssertEqual(try Data(contentsOf: settingsURL), original, document)
        }
    }

    func testUninstallPreservesForeignTopLevelKeys() throws {
        let existing: [String: Any] = [
            "model": "opus",
            "hooks": [
                "Stop": [["hooks": [["type": "command", "command": "other-tool notify"]]]]
            ],
        ]
        try JSONSerialization.data(withJSONObject: existing).write(to: settingsURL)
        _ = try HookInstaller.install(settingsURL: settingsURL, relayCommand: relayCommand)

        _ = try HookInstaller.uninstall(settingsURL: settingsURL, relayCommand: relayCommand)
        let root = try json()
        XCTAssertEqual(root["model"] as? String, "opus")
        XCTAssertEqual(commands(for: "Stop", in: root), ["other-tool notify"])
    }

    func testIsInstalledReflectsHookPresence() throws {
        XCTAssertFalse(HookInstaller.isInstalled(settingsURL: settingsURL, relayCommand: relayCommand))
        _ = try HookInstaller.install(settingsURL: settingsURL, relayCommand: relayCommand)
        XCTAssertTrue(HookInstaller.isInstalled(settingsURL: settingsURL, relayCommand: relayCommand))
        _ = try HookInstaller.uninstall(settingsURL: settingsURL, relayCommand: relayCommand)
        XCTAssertFalse(HookInstaller.isInstalled(settingsURL: settingsURL, relayCommand: relayCommand))
    }

    func testStatusMissingOnFreshFile() {
        XCTAssertEqual(HookInstaller.status(settingsURL: settingsURL, relayCommand: relayCommand), .missing)
    }

    func testStatusCompleteAfterInstall() throws {
        _ = try HookInstaller.install(settingsURL: settingsURL, relayCommand: relayCommand)
        XCTAssertEqual(HookInstaller.status(settingsURL: settingsURL, relayCommand: relayCommand), .complete)
    }

    func testStatusReportsPartialWhenSomeEventsMissing() throws {
        _ = try HookInstaller.install(settingsURL: settingsURL, relayCommand: relayCommand)
        var root = try json()
        var hooks = root["hooks"] as! [String: Any]
        hooks["Stop"] = nil
        root["hooks"] = hooks
        try JSONSerialization.data(withJSONObject: root).write(to: settingsURL)
        guard case .partial(let missing, _) = HookInstaller.status(settingsURL: settingsURL, relayCommand: relayCommand)
        else { return XCTFail("expected partial") }
        XCTAssertTrue(missing.contains("Stop"))
    }

    func testStatusDisabledGlobally() throws {
        _ = try HookInstaller.install(settingsURL: settingsURL, relayCommand: relayCommand)
        var root = try json()
        root["disableAllHooks"] = true
        try JSONSerialization.data(withJSONObject: root).write(to: settingsURL)
        XCTAssertEqual(HookInstaller.status(settingsURL: settingsURL, relayCommand: relayCommand), .disabledGlobally)
    }

    func testRepairRestoresMissingEntriesIdempotently() throws {
        _ = try HookInstaller.install(settingsURL: settingsURL, relayCommand: relayCommand)
        var root = try json()
        var hooks = root["hooks"] as! [String: Any]
        hooks["Stop"] = nil
        root["hooks"] = hooks
        try JSONSerialization.data(withJSONObject: root).write(to: settingsURL)
        let outcome = try HookInstaller.repair(settingsURL: settingsURL, relayCommand: relayCommand)
        XCTAssertTrue(outcome.changed)
        XCTAssertEqual(HookInstaller.status(settingsURL: settingsURL, relayCommand: relayCommand), .complete)
        // A second repair is a no-op.
        XCTAssertFalse(try HookInstaller.repair(settingsURL: settingsURL, relayCommand: relayCommand).changed)
    }

    func testRepairReplacesStaleAISMRelayAndPreservesForeignHooks() throws {
        let stale = "/old/dev/path/aism relay"
        let foreignRelay = "/usr/local/bin/other-tool relay"
        let existing: [String: Any] = [
            "model": "opus",
            "hooks": [
                "Stop": [
                    [
                        "matcher": "all",
                        "hooks": [
                            ["type": "command", "command": stale],
                            ["type": "command", "command": "other-tool notify"],
                            ["type": "command", "command": foreignRelay],
                        ],
                    ]
                ]
            ],
        ]
        try JSONSerialization.data(withJSONObject: existing).write(to: settingsURL)

        let outcome = try HookInstaller.repair(settingsURL: settingsURL, relayCommand: relayCommand)
        XCTAssertTrue(outcome.changed)
        let root = try json()
        let stopCommands = commands(for: "Stop", in: root)
        XCTAssertFalse(stopCommands.contains(stale))
        XCTAssertEqual(stopCommands.filter { $0 == relayCommand }.count, 1)
        XCTAssertTrue(stopCommands.contains("other-tool notify"))
        XCTAssertTrue(stopCommands.contains(foreignRelay))
        XCTAssertEqual(root["model"] as? String, "opus")
        for eventName in HookInstaller.managedHookEvents {
            XCTAssertEqual(commands(for: eventName, in: root).filter { $0 == relayCommand }.count, 1)
        }
        XCTAssertEqual(HookInstaller.status(settingsURL: settingsURL, relayCommand: relayCommand), .complete)
        XCTAssertEqual(HookInstaller.installedRelayCommands(settingsURL: settingsURL), [relayCommand])

        XCTAssertFalse(
            try HookInstaller.repair(
                settingsURL: settingsURL,
                relayCommand: relayCommand
            ).changed)
    }

    // MARK: --socket migration

    func testRepairMigratesZeroArgumentRelayToSocketArguments() throws {
        let executable = "/Applications/AISessionMonitor.app/Contents/MacOS/aism-relay"
        let oldForm = RelayInvocation(executable: executable, arguments: [])
        let socket = "/tmp/aism-test.sock"
        let newForm = RelayInvocation(executable: executable, arguments: ["--socket", socket])

        _ = try HookInstaller.install(settingsURL: settingsURL, relayInvocation: oldForm)
        let first = try HookInstaller.repair(settingsURL: settingsURL, relayInvocation: newForm)
        XCTAssertTrue(first.changed)

        let root = try json()
        for eventName in HookInstaller.managedHookEvents {
            let hooks = hookObjects(for: eventName, in: root)
            XCTAssertEqual(hooks.count, 1, eventName)
            XCTAssertEqual(hooks[0]["command"] as? String, executable, eventName)
            XCTAssertEqual(hooks[0]["args"] as? [String], ["--socket", socket], eventName)
        }
        XCTAssertFalse(
            try HookInstaller.repair(
                settingsURL: settingsURL, relayInvocation: newForm
            ).changed)
    }

    func testRepairMigratesLegacySubcommandToSocketArguments() throws {
        let executable = "/Applications/AISessionMonitor.app/Contents/MacOS/aism"
        let oldForm = RelayInvocation(executable: executable, arguments: ["relay"])
        let socket = "/tmp/aism-legacy.sock"
        let newForm = RelayInvocation(
            executable: executable, arguments: ["relay", "--socket", socket])

        _ = try HookInstaller.install(settingsURL: settingsURL, relayInvocation: oldForm)
        let first = try HookInstaller.repair(settingsURL: settingsURL, relayInvocation: newForm)
        XCTAssertTrue(first.changed)

        let root = try json()
        for eventName in HookInstaller.managedHookEvents {
            let hooks = hookObjects(for: eventName, in: root)
            XCTAssertEqual(hooks.count, 1, eventName)
            XCTAssertEqual(hooks[0]["args"] as? [String], ["relay", "--socket", socket], eventName)
        }
        XCTAssertFalse(
            try HookInstaller.repair(
                settingsURL: settingsURL, relayInvocation: newForm
            ).changed)
    }

    func testInstallOnOldFormDoesNotDuplicate() throws {
        let executable = "/Applications/AISessionMonitor.app/Contents/MacOS/aism-relay"
        let oldForm = RelayInvocation(executable: executable, arguments: [])
        let socket = "/tmp/aism-install.sock"
        let newForm = RelayInvocation(executable: executable, arguments: ["--socket", socket])

        _ = try HookInstaller.install(settingsURL: settingsURL, relayInvocation: oldForm)
        _ = try HookInstaller.install(settingsURL: settingsURL, relayInvocation: newForm)

        let root = try json()
        for eventName in HookInstaller.managedHookEvents {
            let aismHooks = hookObjects(for: eventName, in: root).filter {
                ($0["command"] as? String) == executable
            }
            XCTAssertEqual(aismHooks.count, 1, eventName)
            XCTAssertEqual(aismHooks[0]["args"] as? [String], ["--socket", socket], eventName)
        }
    }

    func testUninstallRemovesOldFormWithNewInvocation() throws {
        let executable = "/Applications/AISessionMonitor.app/Contents/MacOS/aism-relay"
        let oldForm = RelayInvocation(executable: executable, arguments: [])
        let newForm = RelayInvocation(
            executable: executable, arguments: ["--socket", "/tmp/aism.sock"])
        let foreignNotify = "other-tool notify"
        let foreignRelay = "/usr/local/bin/other-tool relay"
        let existing: [String: Any] = [
            "hooks": [
                "Stop": [
                    [
                        "hooks": [
                            ["type": "command", "command": foreignNotify],
                            ["type": "command", "command": foreignRelay],
                        ]
                    ]
                ]
            ]
        ]
        try JSONSerialization.data(withJSONObject: existing).write(to: settingsURL)
        _ = try HookInstaller.install(settingsURL: settingsURL, relayInvocation: oldForm)

        let outcome = try HookInstaller.uninstall(
            settingsURL: settingsURL, relayInvocation: newForm)
        XCTAssertTrue(outcome.changed)
        let root = try json()
        XCTAssertEqual(commands(for: "Stop", in: root), [foreignNotify, foreignRelay])
        XCTAssertFalse(
            HookInstaller.installedRelayCommands(settingsURL: settingsURL)
                .contains { $0.contains("aism-relay") })
    }

    func testUninstallRemovesSocketFormWithOldInvocation() throws {
        let executable = "/Applications/AISessionMonitor.app/Contents/MacOS/aism-relay"
        let oldForm = RelayInvocation(executable: executable, arguments: [])
        let newForm = RelayInvocation(
            executable: executable, arguments: ["--socket", "/tmp/aism.sock"])
        let foreignNotify = "other-tool notify"
        let foreignRelay = "/usr/local/bin/other-tool relay"
        let existing: [String: Any] = [
            "hooks": [
                "Stop": [
                    [
                        "hooks": [
                            ["type": "command", "command": foreignNotify],
                            ["type": "command", "command": foreignRelay],
                        ]
                    ]
                ]
            ]
        ]
        try JSONSerialization.data(withJSONObject: existing).write(to: settingsURL)
        _ = try HookInstaller.install(settingsURL: settingsURL, relayInvocation: newForm)

        let outcome = try HookInstaller.uninstall(
            settingsURL: settingsURL, relayInvocation: oldForm)
        XCTAssertTrue(outcome.changed)
        let root = try json()
        XCTAssertEqual(commands(for: "Stop", in: root), [foreignNotify, foreignRelay])
    }

    func testIsAISMRelayRecognizesSocketFormAndRejectsPartialArgs() throws {
        let executable = "/Applications/AISessionMonitor.app/Contents/MacOS/aism-relay"
        let socketForm = RelayInvocation(
            executable: executable, arguments: ["--socket", "/tmp/s.sock"])
        _ = try HookInstaller.install(settingsURL: settingsURL, relayInvocation: socketForm)
        XCTAssertEqual(
            HookInstaller.installedRelayCommands(settingsURL: settingsURL),
            [socketForm.displayCommand])

        // Incomplete --socket (no value) is not recognized as AISM.
        let incomplete: [String: Any] = [
            "hooks": [
                "Stop": [
                    [
                        "hooks": [
                            [
                                "type": "command",
                                "command": executable,
                                "args": ["--socket"],
                            ]
                        ]
                    ]
                ]
            ]
        ]
        try JSONSerialization.data(withJSONObject: incomplete).write(to: settingsURL)
        XCTAssertEqual(HookInstaller.installedRelayCommands(settingsURL: settingsURL), [])

        let providerOnly: [String: Any] = [
            "hooks": [
                "Stop": [
                    [
                        "hooks": [
                            [
                                "type": "command",
                                "command": executable,
                                "args": ["--provider", "grok"],
                            ]
                        ]
                    ]
                ]
            ]
        ]
        try JSONSerialization.data(withJSONObject: providerOnly).write(to: settingsURL)
        XCTAssertEqual(HookInstaller.installedRelayCommands(settingsURL: settingsURL), [])
    }
}
