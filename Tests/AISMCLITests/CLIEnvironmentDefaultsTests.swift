import XCTest

/// The built `aism` binary is unbundled, so it must resolve to the development
/// environment and derive every default from it. `help` is read-only: it
/// opens no socket and writes no state.
///
/// HOME and CFFIXED_USER_HOME point into a temporary directory. That protects
/// files, not cfprefsd: a preference suite ignores both variables and lands in
/// the real `~/Library/Preferences`. The cases with `--preferences-file` keep
/// the lookup in a temp file; `testARunWithoutPreferenceFlagsCreatesNoDomain`
/// runs without the flags and checks the real preferences directory instead.
final class CLIEnvironmentDefaultsTests: XCTestCase {

    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-e1-home-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let home { try? FileManager.default.removeItem(at: home) }
    }

    private var binaryURL: URL {
        for bundle in Bundle.allBundles where bundle.bundlePath.hasSuffix(".xctest") {
            return bundle.bundleURL.deletingLastPathComponent().appendingPathComponent("aism")
        }
        fatalError("products directory not found")
    }

    private var preferenceFlags: [String] {
        [
            "--preferences-file", home.appendingPathComponent("prefs.plist").path,
            "--legacy-preferences-file", home.appendingPathComponent("legacy-prefs.plist").path,
        ]
    }

    private func run(
        _ arguments: [String],
        environment extra: [String: String] = [:]
    ) throws -> (status: Int32, output: String) {
        // nosemgrep: aism-process-construction -- test helper runs the built binary with an argv array
        let process = Process()
        process.executableURL = binaryURL
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["HOME"] = home.path
        environment["CFFIXED_USER_HOME"] = home.path
        environment.removeValue(forKey: "AISM_ENVIRONMENT")
        environment.removeValue(forKey: "AISM_TEST_ROOT")
        for (key, value) in extra { environment[key] = value }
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

    private func help(environment extra: [String: String] = [:]) throws -> String {
        let result = try run(["help"] + preferenceFlags, environment: extra)
        XCTAssertEqual(result.status, 0, result.output)
        return result.output
    }

    func testTheUnbundledBinaryResolvesToDevelopmentDefaults() throws {
        let output = try help()
        XCTAssertTrue(output.contains("environment: development (AISM Dev)"), output)
        XCTAssertTrue(output.contains(home.path + "/.config/ai-session-monitor-dev/events.sock"), output)
        XCTAssertTrue(output.contains(home.path + "/Library/Application Support/AISessionMonitor-Dev/state.json"), output)
        XCTAssertTrue(
            output.contains(
                home.path + "/Library/Application Support/AISessionMonitor-Dev/provider-home/.claude/settings.json"),
            output)
        XCTAssertTrue(
            output.contains("(default: " + home.path + "/Library/Application Support/AISessionMonitor-Dev/provider-home)"),
            output)
        XCTAssertTrue(output.contains("(default: 43184;"), output)
        XCTAssertTrue(
            output.contains(home.path + "/Library/Application Support/AISessionMonitor-Dev/preferences.plist"),
            "help names the unbundled preferences file: \(output)")

        XCTAssertFalse(output.contains("/ai-session-monitor/events.sock"), "production socket must not appear: \(output)")
        XCTAssertFalse(output.contains("AISessionMonitor/state.json"), "production state must not appear: \(output)")
        XCTAssertFalse(output.contains("43183"), "production OTLP port must not appear: \(output)")
    }

    func testTheEnvironmentVariableCannotPromoteTheBinaryToProduction() throws {
        let output = try help(environment: ["AISM_ENVIRONMENT": "production"])
        XCTAssertTrue(output.contains("environment: development (AISM Dev)"), output)
        XCTAssertFalse(output.contains("43183"), output)
    }

    func testTheTestValueIsHonouredWithARoot() throws {
        let root = home.appendingPathComponent("test-root", isDirectory: true)
        let output = try help(environment: ["AISM_ENVIRONMENT": "test", "AISM_TEST_ROOT": root.path])
        XCTAssertTrue(output.contains("environment: test (AISM Test)"), output)
        XCTAssertTrue(output.contains(root.path + "/events.sock"), output)
        XCTAssertTrue(output.contains(root.path + "/state.json"), output)
        XCTAssertTrue(output.contains("(default: 0;"), output)
        XCTAssertFalse(output.contains("Application Support"), "a test run must not name the home: \(output)")
    }

    /// `AISM_ENVIRONMENT=test` without an absolute `AISM_TEST_ROOT` exits
    /// non-zero before anything else happens, with a message naming the
    /// variable; nothing appears under the home.
    func testTheTestEnvironmentWithoutARootIsRefused() throws {
        let missing = try run(["help"] + preferenceFlags, environment: ["AISM_ENVIRONMENT": "test"])
        XCTAssertNotEqual(missing.status, 0, missing.output)
        XCTAssertTrue(missing.output.contains("AISM_TEST_ROOT"), missing.output)
        XCTAssertFalse(missing.output.contains("usage:"), "help text must not print: \(missing.output)")

        let relative = try run(
            ["help"] + preferenceFlags,
            environment: ["AISM_ENVIRONMENT": "test", "AISM_TEST_ROOT": "relative/root"])
        XCTAssertNotEqual(relative.status, 0, relative.output)
        XCTAssertTrue(relative.output.contains("AISM_TEST_ROOT"), relative.output)
        XCTAssertTrue(relative.output.contains("relative/root"), relative.output)

        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: home.path), [])
    }

    /// Nothing under the temporary home may be created by `help`: no socket
    /// directory, no data root, no provider home, no preferences file.
    func testHelpCreatesNothingUnderTheHome() throws {
        _ = try help()
        let entries = try FileManager.default.contentsOfDirectory(atPath: home.path)
        XCTAssertEqual(entries, [], "help must not create anything: \(entries)")
    }

    /// Without `--preferences-file`, an unbundled development or test process
    /// must still open no cfprefsd domain: a suite named after the environment
    /// would land in the REAL `~/Library/Preferences` regardless of HOME. The
    /// listing of that directory is compared before and after (names only,
    /// read-only) for entries naming the development or test domain.
    func testARunWithoutPreferenceFlagsCreatesNoDomain() throws {
        let realPreferences = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Preferences", isDirectory: true)
        func suspects() throws -> Set<String> {
            Set(
                try FileManager.default.contentsOfDirectory(atPath: realPreferences.path)
                    .filter { name in
                        let lowered = name.lowercased()
                        return lowered.contains("aisessionmonitor.dev") || lowered.contains("aisessionmonitor.test")
                    })
        }
        let before = try suspects()

        let development = try run(["help"])
        XCTAssertEqual(development.status, 0, development.output)
        XCTAssertTrue(development.output.contains("environment: development"), development.output)

        let root = home.appendingPathComponent("test-root", isDirectory: true)
        let test = try run(["help"], environment: ["AISM_ENVIRONMENT": "test", "AISM_TEST_ROOT": root.path])
        XCTAssertEqual(test.status, 0, test.output)
        XCTAssertTrue(test.output.contains("environment: test"), test.output)

        let after = try suspects()
        XCTAssertEqual(
            after.subtracting(before), [],
            "new cfprefsd domains appeared: \(after.subtracting(before))")
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: home.path), [],
            "a read-only command creates no preferences file either")
    }

    /// Writing commands without preference flags, development profile, under
    /// a temp HOME. Two variants, both must leave the real
    /// `~/Library/Preferences` without a `.dev`/`.test` entry:
    ///
    /// 1. With `--socket` and `--provider-home` in the temp home: packet G's
    ///    `PreferenceWriteSandboxPolicy` refuses the write (exit 2) because a
    ///    sandbox flag without `--preferences-file`/`--preferences-suite`
    ///    would otherwise address the real domain. Current behaviour, kept.
    /// 2. Plain call (no sandbox flag, the guard allows it): the development
    ///    defaults under the temp HOME apply and the decision is recorded in
    ///    `<dataRoot>/preferences.plist`, the positive control.
    ///
    /// The home sits under `/tmp` with a short name so the default development
    /// socket path stays inside the 104-byte unix socket limit.
    func testHookCommandsWithoutPreferenceFlagsRecordIntoTheFileAndCreateNoDomain() throws {
        let shortHome = URL(fileURLWithPath: "/tmp/aism-e1h-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: shortHome, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: shortHome) }
        let dataRoot = shortHome.appendingPathComponent("Library/Application Support/AISessionMonitor-Dev")
        let providerHome = dataRoot.appendingPathComponent("provider-home")
        try FileManager.default.createDirectory(
            at: providerHome.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: providerHome.appendingPathComponent(".claude/settings.json"))
        let preferencesFile = dataRoot.appendingPathComponent("preferences.plist")

        let realPreferences = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Preferences", isDirectory: true)
        func suspects() throws -> Set<String> {
            Set(
                try FileManager.default.contentsOfDirectory(atPath: realPreferences.path)
                    .filter { name in
                        let lowered = name.lowercased()
                        return lowered.contains("aisessionmonitor.dev") || lowered.contains("aisessionmonitor.test")
                    })
        }
        let before = try suspects()
        let shortHomeEnvironment = ["HOME": shortHome.path, "CFFIXED_USER_HOME": shortHome.path]
        let relayOverride = ["--relay-command", "/usr/local/bin/aism relay"]

        // Variant 1: sandbox flags without a preference flag are refused.
        let sandboxFlags = [
            "--socket", shortHome.appendingPathComponent("s.sock").path,
            "--provider-home", providerHome.path,
        ]
        for command in ["install-hooks", "uninstall-hooks"] {
            let refused = try run([command] + sandboxFlags + relayOverride, environment: shortHomeEnvironment)
            XCTAssertEqual(refused.status, 2, "\(command): \(refused.output)")
            XCTAssertTrue(refused.output.contains("refusing to write the real preference domain"), refused.output)
        }
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: preferencesFile.path),
            "a refused write leaves no preferences file")

        // Variant 2: the plain call records into the development file.
        let uninstall = try run(["uninstall-hooks"] + relayOverride, environment: shortHomeEnvironment)
        XCTAssertEqual(uninstall.status, 0, uninstall.output)
        XCTAssertTrue(
            uninstall.output.contains("aism: preferences written to domain '\(preferencesFile.path)'"),
            uninstall.output)
        XCTAssertTrue(FileManager.default.fileExists(atPath: preferencesFile.path), "positive control")
        let recorded = try XCTUnwrap(
            PropertyListSerialization.propertyList(
                from: Data(contentsOf: preferencesFile), options: [], format: nil) as? [String: Any])
        XCTAssertEqual(recorded["de.yannik.AISessionMonitor.providerSetupOptedOut"] as? Bool, true)

        let install = try run(["install-hooks"] + relayOverride, environment: shortHomeEnvironment)
        XCTAssertEqual(install.status, 0, install.output)
        XCTAssertTrue(
            install.output.contains("aism: preferences written to domain '\(preferencesFile.path)'"),
            install.output)
        let revoked = try XCTUnwrap(
            PropertyListSerialization.propertyList(
                from: Data(contentsOf: preferencesFile), options: [], format: nil) as? [String: Any])
        XCTAssertEqual(revoked["de.yannik.AISessionMonitor.providerSetupOptedOut"] as? Bool, false)

        XCTAssertEqual(try suspects().subtracting(before), [], "new cfprefsd domains appeared")
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: shortHome.appendingPathComponent(".config/ai-session-monitor/events.sock").path),
            "the production socket directory must not be touched")
    }
}
