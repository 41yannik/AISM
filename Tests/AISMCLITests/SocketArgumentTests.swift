import XCTest

/// Black-box coverage for explicit `--socket` on install-hooks. Lives in its own
/// file so CLIEndToEndTests.swift (owner WIP) stays untouched.
final class SocketArgumentTests: XCTestCase {

    var binaryURL: URL {
        for bundle in Bundle.allBundles where bundle.bundlePath.hasSuffix(".xctest") {
            return bundle.bundleURL.deletingLastPathComponent().appendingPathComponent("aism")
        }
        fatalError("products directory not found")
    }

    var directory: URL!
    var preferencesFile: URL!
    var legacyPreferencesFile: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-sockarg-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        preferencesFile = directory.appendingPathComponent("preferences.plist")
        legacyPreferencesFile = directory.appendingPathComponent("legacy-preferences.plist")
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    var hookIsolation: [String] {
        [
            "--provider-home", directory.path,
            "--preferences-file", preferencesFile.path,
            "--legacy-preferences-file", legacyPreferencesFile.path,
        ]
    }

    @discardableResult
    func run(_ arguments: [String]) throws -> (status: Int32, output: String) {
        try requireHookIsolation(for: arguments)
        // nosemgrep: aism-process-construction -- test runs the built aism binary after requireHookIsolation
        let process = Process()
        process.executableURL = binaryURL
        process.arguments = arguments
        let outputPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = outputPipe
        try process.run()
        process.waitUntilExit()
        let data = outputPipe.fileHandleForReading.readDataToEndOfFile()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    private func requireHookIsolation(for arguments: [String]) throws {
        guard let command = arguments.first,
            ["install-hooks", "uninstall-hooks"].contains(command)
        else { return }
        for flag in ["--provider-home", "--preferences-file", "--legacy-preferences-file"]
        where !arguments.contains(flag) {
            XCTFail("Refusing to run \(command) without test isolation flag \(flag)")
            throw NSError(
                domain: "AISessionMonitorTests.HookIsolation",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Missing test isolation flag \(flag)"])
        }
    }

    func testInstallHooksWritesSocketArgumentAndUninstallRemovesIt() throws {
        let settingsURL = directory.appendingPathComponent("settings.json")
        try Data(#"{"model": "opus"}"#.utf8).write(to: settingsURL)
        let socket = "/tmp/aism-sockarg-\(UUID().uuidString).sock"

        var result = try run(
            [
                "install-hooks",
                "--settings", settingsURL.path,
                "--socket", socket,
            ] + hookIsolation)
        XCTAssertEqual(result.status, 0, result.output)
        var settings = try String(contentsOf: settingsURL, encoding: .utf8)
        XCTAssertTrue(settings.contains("\"--socket\""), settings)
        XCTAssertTrue(settings.contains(socket), settings)
        XCTAssertTrue(settings.contains("opus"), settings)

        result = try run(
            [
                "uninstall-hooks",
                "--settings", settingsURL.path,
                "--socket", socket,
            ] + hookIsolation)
        XCTAssertEqual(result.status, 0, result.output)
        settings = try String(contentsOf: settingsURL, encoding: .utf8)
        XCTAssertFalse(settings.contains(socket), settings)
        XCTAssertTrue(settings.contains("opus"), settings)
    }

    func testInstallHooksRejectsOverlongSocketPath() throws {
        let settingsURL = directory.appendingPathComponent("settings.json")
        let original = Data(#"{"model": "opus"}"#.utf8)
        try original.write(to: settingsURL)
        // 105 bytes total: exceeds sun_path capacity of 104.
        let overlong = "/" + String(repeating: "x", count: 104)

        let result = try run(
            [
                "install-hooks",
                "--settings", settingsURL.path,
                "--socket", overlong,
            ] + hookIsolation)
        XCTAssertNotEqual(result.status, 0, result.output)
        XCTAssertTrue(
            result.output.contains("socket path") || result.output.contains("104"),
            result.output)
        XCTAssertEqual(try Data(contentsOf: settingsURL), original)
    }

    func testInstallHooksMigratesZeroArgumentFormWithoutDuplicate() throws {
        let settingsURL = directory.appendingPathComponent("settings.json")
        let executable = binaryURL.deletingLastPathComponent()
            .appendingPathComponent("aism-relay").path
        // Prefer sibling aism-relay when present; fall back to aism binary path
        // shape that install-hooks would write for the unpackaged form.
        let commandPath: String
        let oldArgs: [String]
        if FileManager.default.isExecutableFile(atPath: executable) {
            commandPath = executable
            oldArgs = []
        } else {
            commandPath = binaryURL.path
            oldArgs = ["relay"]
        }
        let existing: [String: Any] = [
            "model": "opus",
            "hooks": Dictionary(
                uniqueKeysWithValues: [
                    "SessionStart", "UserPromptSubmit", "Notification", "PermissionRequest",
                    "Stop", "StopFailure", "CwdChanged", "SessionEnd",
                ].map { event in
                    (
                        event,
                        [
                            [
                                "hooks": [
                                    [
                                        "type": "command",
                                        "command": commandPath,
                                        "args": oldArgs,
                                    ]
                                ]
                            ]
                        ]
                    )
                }),
        ]
        try JSONSerialization.data(withJSONObject: existing, options: [.prettyPrinted])
            .write(to: settingsURL)

        let socket = "/tmp/aism-sockarg-migrate-\(UUID().uuidString).sock"
        let result = try run(
            [
                "install-hooks",
                "--settings", settingsURL.path,
                "--socket", socket,
            ] + hookIsolation)
        XCTAssertEqual(result.status, 0, result.output)

        let data = try Data(contentsOf: settingsURL)
        let root = try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [String: Any])
        let hooks = try XCTUnwrap(root["hooks"] as? [String: Any])
        for event in [
            "SessionStart", "UserPromptSubmit", "Notification", "PermissionRequest",
            "Stop", "StopFailure", "CwdChanged", "SessionEnd",
        ] {
            let entries = try XCTUnwrap(hooks[event] as? [[String: Any]], event)
            let inner = entries.flatMap { $0["hooks"] as? [[String: Any]] ?? [] }
            let aism = inner.filter {
                ($0["command"] as? String)?.contains("aism") == true
                    || ($0["command"] as? String) == commandPath
            }
            XCTAssertEqual(aism.count, 1, "duplicate AISM hooks for \(event): \(aism)")
            let args = aism[0]["args"] as? [String] ?? []
            XCTAssertTrue(args.contains("--socket"), "\(event): \(args)")
            XCTAssertTrue(args.contains(socket), "\(event): \(args)")
        }
        XCTAssertEqual(root["model"] as? String, "opus")
    }
}
