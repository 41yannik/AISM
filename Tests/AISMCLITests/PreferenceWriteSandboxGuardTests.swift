import XCTest

/// Black-box matrix for the sandbox guard on preference-writing commands.
///
/// Refusal rows deliberately run WITHOUT `--preferences-file`, so they are the
/// only CLI tests that would reach the real preference domain if the guard
/// regressed. Two containments keep a regression away from the real machine:
/// `HOME` and `CFFIXED_USER_HOME` point into a temp directory (the default
/// provider home and settings path follow them), and the binary refuses before
/// it opens any store for writing. Success rows always name a throwaway
/// preference file in the temp directory, never a CFPreferences suite.
///
/// No characterization test of the old behavior exists on purpose: the old
/// binary wrote the opt-out into the real domain, and reproducing that would
/// be the very damage this guard prevents.
final class PreferenceWriteSandboxGuardTests: XCTestCase {

    private var binaryURL: URL {
        for bundle in Bundle.allBundles where bundle.bundlePath.hasSuffix(".xctest") {
            return bundle.bundleURL.deletingLastPathComponent().appendingPathComponent("aism")
        }
        fatalError("products directory not found")
    }

    private var directory: URL!
    /// Short, so the socket path fits the 104-byte limit; the stable relay
    /// copy lands beside the socket, so it needs its own directory as well.
    private var socketDirectory: URL!
    private var preferencesFile: URL!
    private var legacyPreferencesFile: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-prefguard-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        socketDirectory = URL(fileURLWithPath: "/tmp/aism-pg-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(
            at: socketDirectory, withIntermediateDirectories: true)
        preferencesFile = directory.appendingPathComponent("preferences.plist")
        legacyPreferencesFile = directory.appendingPathComponent("legacy-preferences.plist")
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
        try FileManager.default.removeItem(at: socketDirectory)
    }

    private struct Result {
        let status: Int32
        let stdout: String
        let stderr: String
    }

    private func run(_ arguments: [String]) throws -> Result {
        // nosemgrep: aism-process-construction -- test runs the built aism binary with HOME redirected to a temp directory
        let process = Process()
        process.executableURL = binaryURL
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["HOME"] = directory.path
        environment["CFFIXED_USER_HOME"] = directory.path
        process.environment = environment
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        try process.run()
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return Result(
            status: process.terminationStatus,
            stdout: String(decoding: outData, as: UTF8.self),
            stderr: String(decoding: errData, as: UTF8.self))
    }

    private func sandboxValue(for flag: String) throws -> String {
        switch flag {
        case "--socket":
            return socketDirectory.appendingPathComponent("events.sock").path
        case "--state":
            return directory.appendingPathComponent("state.json").path
        case "--settings":
            let settings = directory.appendingPathComponent("settings.json")
            try Data(#"{"model": "opus"}"#.utf8).write(to: settings)
            return settings.path
        case "--provider-home":
            return directory.path
        default:
            XCTFail("unexpected flag \(flag)")
            return ""
        }
    }

    func testEverySandboxFlagWithoutAPreferenceStoreRefusesEveryWritingCommand() throws {
        for command in ["install-hooks", "uninstall-hooks"] {
            for flag in ["--socket", "--state", "--settings", "--provider-home"] {
                let settings = directory.appendingPathComponent("settings.json")
                try? FileManager.default.removeItem(at: settings)
                let value = try sandboxValue(for: flag)
                let before = try? Data(contentsOf: settings)

                let result = try run([command, flag, value])

                let row = "\(command) \(flag): \(result.stderr)"
                XCTAssertEqual(result.status, 2, row)
                XCTAssertTrue(result.stderr.contains(flag), row)
                XCTAssertTrue(result.stderr.contains("--preferences-file"), row)
                XCTAssertTrue(result.stderr.contains("--preferences-suite"), row)
                XCTAssertEqual(
                    result.stderr.split(separator: "\n").count, 1,
                    "the refusal is one line: \(row)")
                XCTAssertTrue(result.stdout.isEmpty, "nothing ran: \(result.stdout)")
                XCTAssertEqual(
                    try? Data(contentsOf: settings), before,
                    "a refused command must not touch Claude settings: \(row)")
            }
        }
    }

    func testEverySandboxFlagWithAPreferencesFileWritesAndNamesTheFile() throws {
        for flag in ["--socket", "--state", "--settings", "--provider-home"] {
            let settings = directory.appendingPathComponent("settings.json")
            try Data(#"{"model": "opus"}"#.utf8).write(to: settings)
            // The default socket under the temp HOME exceeds the 104-byte
            // limit, so every success row names the short socket.
            let isolation = [
                "--socket", try sandboxValue(for: "--socket"),
                "--settings", settings.path,
                "--provider-home", directory.path,
                "--preferences-file", preferencesFile.path,
                "--legacy-preferences-file", legacyPreferencesFile.path,
            ]
            let extra =
                ["--socket", "--settings", "--provider-home"].contains(flag)
                ? [] : [flag, try sandboxValue(for: flag)]

            for command in ["install-hooks", "uninstall-hooks"] {
                let result = try run([command] + extra + isolation)
                let row = "\(command) \(flag): \(result.stdout)\(result.stderr)"
                XCTAssertEqual(result.status, 0, row)
                XCTAssertTrue(
                    result.stderr.contains("aism: preferences written to domain '\(preferencesFile.path)'"),
                    row)
            }
            XCTAssertTrue(
                PreferenceFileFixture.bool(
                    "de.yannik.AISessionMonitor.providerSetupOptedOut", at: preferencesFile),
                "uninstall-hooks recorded the opt-out in the named file")
        }
    }

    /// Revoking an opt-out that only a legacy domain holds rewrites that
    /// domain too, so the report names it beside the recording domain.
    func testInstallNamesTheLegacyDomainItRevokedTheOptOutIn() throws {
        let key = "de.yannik.AISessionMonitor.providerSetupOptedOut"
        try PreferenceFileFixture.write([key: true], to: legacyPreferencesFile)
        let settings = directory.appendingPathComponent("settings.json")
        try Data(#"{"model": "opus"}"#.utf8).write(to: settings)

        let result = try run([
            "install-hooks",
            "--socket", try sandboxValue(for: "--socket"),
            "--settings", settings.path,
            "--provider-home", directory.path,
            "--preferences-file", preferencesFile.path,
            "--legacy-preferences-file", legacyPreferencesFile.path,
        ])

        XCTAssertEqual(result.status, 0, result.stderr)
        XCTAssertTrue(
            result.stderr.contains("aism: preferences written to domain '\(preferencesFile.path)'"),
            result.stderr)
        XCTAssertTrue(
            result.stderr.contains("aism: preferences written to domain '\(legacyPreferencesFile.path)'"),
            result.stderr)
        XCTAssertEqual(
            PreferenceFileFixture.values(at: legacyPreferencesFile)[key] as? Bool, false)
    }

    /// Read-only commands keep working without a preference store.
    func testReadOnlyCommandsAreNotGuarded() throws {
        let result = try run([
            "status",
            "--socket", try sandboxValue(for: "--socket"),
            "--state", try sandboxValue(for: "--state"),
            "--provider-home", directory.path,
        ])
        XCTAssertEqual(result.status, 0, result.stderr)
        XCTAssertFalse(result.stderr.contains("--preferences-suite"), result.stderr)
    }
}
