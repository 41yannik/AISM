import XCTest

/// `aism uninstall-hooks` has to record the decision where the app looks for
/// it, and it has to fail loudly when a provider could not be cleaned.
///
/// Both were missing after the first pass: the removal happened, the running
/// app reconciled everything back within a minute, and the command reported
/// success even when providers were blocked.
final class UninstallPersistenceTests: XCTestCase {

    private var binaryURL: URL {
        for bundle in Bundle.allBundles where bundle.bundlePath.hasSuffix(".xctest") {
            return bundle.bundleURL.deletingLastPathComponent().appendingPathComponent("aism")
        }
        fatalError("products directory not found")
    }

    private var directory: URL!
    /// Throwaway preference files, so the test never touches the real domain
    /// and never leaves a suite file in `~/Library/Preferences`.
    private var preferencesFile: URL!
    private var legacyPreferencesFile: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-uninstall-cli-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        preferencesFile = directory.appendingPathComponent("preferences.plist")
        legacyPreferencesFile = directory.appendingPathComponent("legacy-preferences.plist")
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    @discardableResult
    private func run(_ arguments: [String]) throws -> (status: Int32, output: String) {
        try requireHookIsolation(for: arguments)
        // nosemgrep: aism-process-construction -- test runs the built aism binary after requireHookIsolation
        let process = Process()
        process.executableURL = binaryURL
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        process.waitUntilExit()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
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

    /// The decision must land in the domain the app reads. Writing it to
    /// `.standard` while the app runs on an isolated store would record it
    /// where nothing looks, and the uninstall would silently not outlive the
    /// process.
    func testUninstallRecordsTheOptOutInTheSelectedPreferencesFile() throws {
        let settings = directory.appendingPathComponent("settings.json")
        try JSONSerialization.data(withJSONObject: ["hooks": [:]]).write(to: settings)

        let result = try run([
            "uninstall-hooks",
            "--settings", settings.path,
            "--provider-home", directory.path,
            "--preferences-file", preferencesFile.path,
            "--legacy-preferences-file", legacyPreferencesFile.path,
        ])

        XCTAssertEqual(result.status, 0, result.output)
        XCTAssertTrue(
            PreferenceFileFixture.bool(
                "de.yannik.AISessionMonitor.providerSetupOptedOut", at: preferencesFile),
            "the opt-out has to be readable from the file the app was told to use")
    }

    /// A recording file whose bytes cannot be read must stop the uninstall
    /// before the provider settings change, and must keep its bytes.
    func testUninstallRefusesAnUnreadablePreferencesFileBeforeChangingSettings() throws {
        let settings = directory.appendingPathComponent("settings.json")
        let original = try JSONSerialization.data(withJSONObject: ["hooks": [:]])
        try original.write(to: settings)
        let garbage = Data("not a property list".utf8)
        try garbage.write(to: preferencesFile)

        let result = try run([
            "uninstall-hooks", "--settings", settings.path,
            "--provider-home", directory.path,
            "--preferences-file", preferencesFile.path,
            "--legacy-preferences-file", legacyPreferencesFile.path,
        ])

        XCTAssertNotEqual(result.status, 0, result.output)
        XCTAssertTrue(result.output.contains("opt-out"), result.output)
        XCTAssertEqual(try Data(contentsOf: settings), original)
        XCTAssertEqual(try Data(contentsOf: preferencesFile), garbage)
    }

    /// Only `aism.sandbox.` suites may be named. `NSGlobalDomain`, the
    /// production domain and any other name stop with exit 2 before a store
    /// opens or a setting changes.
    func testUninstallRefusesASuiteOutsideTheSandboxPrefix() throws {
        let settings = directory.appendingPathComponent("settings.json")
        let original = try JSONSerialization.data(withJSONObject: ["hooks": [:]])
        try original.write(to: settings)

        for suite in ["NSGlobalDomain", "de.yannik.AISessionMonitor"] {
            let process = Process()  // nosemgrep: aism-process-construction -- test runs the built aism binary with fixed argv
            process.executableURL = binaryURL
            process.arguments = [
                "uninstall-hooks", "--settings", settings.path,
                "--provider-home", directory.path,
                "--preferences-suite", suite,
            ]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            try process.run()
            process.waitUntilExit()
            let output = String(
                decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)

            XCTAssertEqual(process.terminationStatus, 2, output)
            XCTAssertTrue(output.contains("aism.sandbox."), output)
            XCTAssertEqual(try Data(contentsOf: settings), original)
        }
    }

    /// Runs `aism` with arguments that must be refused before any store opens.
    /// `HOME` points into the test directory, which the policy treats as a
    /// home too.
    private func runRefused(_ arguments: [String]) throws -> (status: Int32, output: String) {
        let process = Process()  // nosemgrep: aism-process-construction -- test runs the built aism binary with fixed argv
        process.executableURL = binaryURL
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["HOME"] = directory.appendingPathComponent("home").path
        environment["CFFIXED_USER_HOME"] = directory.appendingPathComponent("home").path
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        process.waitUntilExit()
        return (
            process.terminationStatus,
            String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        )
    }

    /// A legacy preference flag alone leaves the recording domain at the real
    /// product domain; the run stops with exit 2 before a setting changes.
    func testUninstallRefusesALegacyPreferenceFlagWithoutARecordingFlag() throws {
        let settings = directory.appendingPathComponent("settings.json")
        let original = try JSONSerialization.data(withJSONObject: ["hooks": [:]])
        try original.write(to: settings)

        for legacy in [
            ["--legacy-preferences-suite", "aism.sandbox.0123abcd"],
            ["--legacy-preferences-file", legacyPreferencesFile.path],
        ] {
            let result = try runRefused(
                [
                    "uninstall-hooks", "--settings", settings.path,
                    "--provider-home", directory.path,
                ] + legacy)

            XCTAssertEqual(result.status, 2, result.output)
            XCTAssertTrue(result.output.contains("needs --preferences-"), result.output)
            XCTAssertEqual(try Data(contentsOf: settings), original)
            XCTAssertFalse(FileManager.default.fileExists(atPath: legacyPreferencesFile.path))
        }
    }

    /// A preferences file cfprefsd owns is refused: one under the home's
    /// `Library/Preferences` and one named after a protected domain.
    func testUninstallRefusesAPreferencesFileCfprefsdOwns() throws {
        let settings = directory.appendingPathComponent("settings.json")
        let original = try JSONSerialization.data(withJSONObject: ["hooks": [:]])
        try original.write(to: settings)
        let homePreferences = directory.appendingPathComponent("home/Library/Preferences")
        try FileManager.default.createDirectory(
            at: homePreferences, withIntermediateDirectories: true)

        for file in [
            homePreferences.appendingPathComponent("aism.sandbox.0123abcd.plist"),
            directory.appendingPathComponent("de.yannik.AISessionMonitor.plist"),
        ] {
            let result = try runRefused(
                [
                    "uninstall-hooks", "--settings", settings.path,
                    "--provider-home", directory.path, "--preferences-file", file.path,
                ])

            XCTAssertEqual(result.status, 2, result.output)
            XCTAssertTrue(result.output.contains("refused"), result.output)
            XCTAssertEqual(try Data(contentsOf: settings), original)
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        }
    }

    /// install-hooks prints the full backup path; uninstall-hooks printed the
    /// bare file name, which does not say which provider directory to look in.
    func testUninstallPrintsTheFullBackupPath() throws {
        let qwenDirectory = directory.appendingPathComponent(".qwen")
        try FileManager.default.createDirectory(
            at: qwenDirectory, withIntermediateDirectories: true)
        let qwenSettings = qwenDirectory.appendingPathComponent("settings.json")
        try JSONSerialization.data(withJSONObject: [
            "hooks": [
                "SessionStart": [
                    [
                        "hooks": [
                            [
                                "name": "aism-session-monitor",
                                "type": "command",
                                "command": "/nonexistent/aism-relay",
                            ]
                        ]
                    ]
                ]
            ]
        ]).write(to: qwenSettings)

        let settings = directory.appendingPathComponent("settings.json")
        try JSONSerialization.data(withJSONObject: ["hooks": [:]]).write(to: settings)

        let result = try run([
            "uninstall-hooks",
            "--settings", settings.path,
            "--provider-home", directory.path,
            "--preferences-file", preferencesFile.path,
            "--legacy-preferences-file", legacyPreferencesFile.path,
        ])

        XCTAssertEqual(result.status, 0, result.output)
        let backupLines = result.output
            .split(separator: "\n")
            .filter { $0.hasPrefix("backup: ") }
        XCTAssertFalse(backupLines.isEmpty, "removal must report its backup: \(result.output)")
        for line in backupLines {
            let path = String(line.dropFirst("backup: ".count))
            XCTAssertTrue(path.hasPrefix("/"), "not an absolute path: \(path)")
            XCTAssertTrue(
                FileManager.default.fileExists(atPath: path),
                "the reported backup has to be findable: \(path)")
            XCTAssertTrue(
                path.hasPrefix(directory.path),
                "the backup belongs to the sandbox provider home: \(path)")
        }
    }
}
