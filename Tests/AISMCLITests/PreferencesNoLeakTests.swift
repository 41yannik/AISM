import XCTest

/// Black-box proof for the preference leak: a CLI run isolated with
/// `--preferences-file` writes its decision into that file and creates no new
/// entry in `~/Library/Preferences`.
///
/// cfprefsd ignores `HOME` and `CFFIXED_USER_HOME`, so the temp home below
/// does not isolate a CFPreferences suite; only the file store does. The test
/// lists file names in the real preferences directory and reads no content.
final class PreferencesNoLeakTests: XCTestCase {

    private var binaryURL: URL {
        for bundle in Bundle.allBundles where bundle.bundlePath.hasSuffix(".xctest") {
            return bundle.bundleURL.deletingLastPathComponent().appendingPathComponent("aism")
        }
        fatalError("products directory not found")
    }

    private var directory: URL!
    private var socketDirectory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-noleak-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        socketDirectory = URL(fileURLWithPath: "/tmp/aism-nl-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(
            at: socketDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: socketDirectory)
        try FileManager.default.removeItem(at: directory)
    }

    /// The real per-user preferences directory, resolved from the account
    /// record rather than `HOME`, because cfprefsd resolves it the same way.
    private var realPreferencesDirectory: URL {
        let home = NSHomeDirectoryForUser(NSUserName()) ?? NSHomeDirectory()
        return URL(fileURLWithPath: home).appendingPathComponent("Library/Preferences")
    }

    private func aismPreferenceNames() throws -> Set<String> {
        let names = try FileManager.default.contentsOfDirectory(
            atPath: realPreferencesDirectory.path)
        return Set(
            names.filter {
                $0.range(of: "aism", options: .caseInsensitive) != nil
                    || $0.contains("AISessionMonitor")
            })
    }

    /// Prefixes the pre-migration tests used. A concurrent test run from an
    /// older checkout may still create them; this test never names them.
    private static let foreignLeakPrefixes = [
        "de.yannik.AISessionMonitor.test.", "de.yannik.AISessionMonitor.tests.",
        "de.yannik.AISessionMonitor.sockarg.", "de.yannik.AISessionMonitor.prefguard.",
        "aism.legacy.test.", "aism.tests.legacy.", "AISM.NavigationE2E.",
    ]

    private func run(_ arguments: [String]) throws -> (status: Int32, output: String) {
        let process = Process()  // nosemgrep: aism-process-construction -- test runs the built aism binary with fixed argv
        process.executableURL = binaryURL
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        let home = directory.appendingPathComponent("home").path
        environment["HOME"] = home
        environment["CFFIXED_USER_HOME"] = home
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    func testInstallAndUninstallWithAPreferencesFileCreateNoPreferenceDomain() throws {
        let before = try aismPreferenceNames()
        let preferences = directory.appendingPathComponent("preferences.plist")
        let legacy = directory.appendingPathComponent("legacy-preferences.plist")
        let settings = directory.appendingPathComponent("settings.json")
        try Data(#"{"model": "opus"}"#.utf8).write(to: settings)
        let isolation = [
            "--socket", socketDirectory.appendingPathComponent("s.sock").path,
            "--settings", settings.path,
            "--provider-home", directory.path,
            "--relay-command", "/usr/local/bin/aism relay",
            "--preferences-file", preferences.path,
            "--legacy-preferences-file", legacy.path,
        ]

        let uninstall = try run(["uninstall-hooks"] + isolation)
        XCTAssertEqual(uninstall.status, 0, uninstall.output)
        let install = try run(["install-hooks"] + isolation)
        XCTAssertEqual(install.status, 0, install.output)

        XCTAssertTrue(
            install.output.contains("aism: preferences written to domain '\(preferences.path)'"),
            install.output)
        let values = try XCTUnwrap(
            PropertyListSerialization.propertyList(
                from: Data(contentsOf: preferences), options: [], format: nil) as? [String: Any])
        XCTAssertEqual(
            values["de.yannik.AISessionMonitor.providerSetupOptedOut"] as? Bool, false,
            "the revoked opt-out lives in the named file")

        let added = try aismPreferenceNames().subtracting(before).filter { name in
            !Self.foreignLeakPrefixes.contains(where: name.hasPrefix)
        }
        XCTAssertEqual(added, [], "an isolated run created a real preference domain")
    }
}
