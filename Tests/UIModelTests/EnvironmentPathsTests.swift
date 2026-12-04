import XCTest
@testable import UIModel

/// `EnvironmentPaths` is the one place that derives every path, identifier,
/// port and service from the environment. Two things are proven here: the
/// production profile is byte-identical to the values the app used before
/// the environment model existed (so no persisted data moves and no
/// migration is needed), and development shares none of those resources.
final class EnvironmentPathsTests: XCTestCase {

    private let home = URL(fileURLWithPath: "/Users/fixture", isDirectory: true)

    private var production: EnvironmentPaths { EnvironmentPaths.production(home: home) }
    private var development: EnvironmentPaths { EnvironmentPaths.development(home: home) }
    private let testRoot = URL(fileURLWithPath: "/tmp/aism-fixture-root", isDirectory: true)

    // MARK: Production pin

    /// Every literal below is the value the app shipped with before E1. A
    /// change here is a persistence or identity change and needs a migration
    /// and a documented decision, not an edit of this test.
    func testProductionIsByteIdenticalToTheShippedValues() {
        let paths = production
        XCTAssertEqual(paths.environment, .production)
        XCTAssertEqual(paths.bundleIdentifier, "de.yannik.AISessionMonitor")
        XCTAssertEqual(paths.preferencesDomain, "de.yannik.AISessionMonitor")
        XCTAssertEqual(paths.legacyPreferencesDomain, "aism")
        XCTAssertEqual(paths.socketPath, "/Users/fixture/.config/ai-session-monitor/events.sock")
        XCTAssertEqual(paths.stableRelayDirectory.path, "/Users/fixture/.config/ai-session-monitor/bin")
        XCTAssertEqual(paths.dataRoot.path, "/Users/fixture/Library/Application Support/AISessionMonitor")
        XCTAssertEqual(paths.stateURL.path, "/Users/fixture/Library/Application Support/AISessionMonitor/state.json")
        XCTAssertEqual(paths.providerHome.path, "/Users/fixture")
        XCTAssertEqual(paths.claudeSettingsURL.path, "/Users/fixture/.claude/settings.json")
        XCTAssertEqual(paths.keychainService, "de.yannik.AISessionMonitor.accounts")
        XCTAssertEqual(paths.otlpDefaultPort, 43_183)
        XCTAssertTrue(paths.registersLoginItem)
        XCTAssertTrue(paths.hotkeyEnabledByDefault)
        XCTAssertEqual(paths.displayName, "AISM")
        XCTAssertNil(
            paths.unbundledPreferencesFile,
            "production never has an unbundled process; its preferences stay in cfprefsd")
    }

    /// The production profile must agree with the constants the rest of the
    /// code still carries, so neither side can drift alone.
    func testProductionAgreesWithTheExistingConstants() {
        XCTAssertEqual(production.preferencesDomain, PreferenceDomains.appBundle)
        XCTAssertEqual(production.legacyPreferencesDomain, PreferenceDomains.commandLineToolLegacy)
        XCTAssertEqual(production.bundleIdentifier, AppEnvironment.productionBundleIdentifier)
    }

    // MARK: Development values

    func testDevelopmentUsesItsOwnResources() {
        let paths = development
        XCTAssertEqual(paths.environment, .development)
        XCTAssertEqual(paths.bundleIdentifier, "de.yannik.AISessionMonitor.dev")
        XCTAssertEqual(paths.preferencesDomain, "de.yannik.AISessionMonitor.dev")
        XCTAssertNil(paths.legacyPreferencesDomain, "development has no legacy CLI domain to union")
        XCTAssertEqual(paths.socketPath, "/Users/fixture/.config/ai-session-monitor-dev/events.sock")
        XCTAssertEqual(paths.stableRelayDirectory.path, "/Users/fixture/.config/ai-session-monitor-dev/bin")
        XCTAssertEqual(paths.dataRoot.path, "/Users/fixture/Library/Application Support/AISessionMonitor-Dev")
        XCTAssertEqual(paths.stateURL.path, "/Users/fixture/Library/Application Support/AISessionMonitor-Dev/state.json")
        XCTAssertEqual(
            paths.providerHome.path,
            "/Users/fixture/Library/Application Support/AISessionMonitor-Dev/provider-home")
        XCTAssertEqual(
            paths.claudeSettingsURL.path,
            "/Users/fixture/Library/Application Support/AISessionMonitor-Dev/provider-home/.claude/settings.json")
        XCTAssertEqual(paths.keychainService, "de.yannik.AISessionMonitor.accounts.dev")
        XCTAssertEqual(paths.otlpDefaultPort, 43_184)
        XCTAssertFalse(paths.registersLoginItem)
        XCTAssertFalse(paths.hotkeyEnabledByDefault)
        XCTAssertEqual(paths.displayName, "AISM Dev")
    }

    /// An unbundled development process (`swift run`, `.build`) records its
    /// preferences in a plist file under the data root, never in a cfprefsd
    /// domain: cfprefsd ignores `HOME`, so a suite would land in the real
    /// `~/Library/Preferences`. The file name is not a protected domain name,
    /// so G's file check accepts it.
    func testTheUnbundledDevelopmentPreferencesLiveInAFileUnderTheDataRoot() throws {
        let file = try XCTUnwrap(development.unbundledPreferencesFile)
        XCTAssertEqual(
            file.path,
            "/Users/fixture/Library/Application Support/AISessionMonitor-Dev/preferences.plist")
        XCTAssertTrue(Self.isSameOrBelow(file, development.dataRoot))
        XCTAssertTrue(PreferenceSandbox.isAllowedPreferencesFile(file, homes: [home]))

        let test = try EnvironmentPaths.make(.test, home: home, testRoot: testRoot)
        let testFile = try XCTUnwrap(test.unbundledPreferencesFile)
        XCTAssertTrue(Self.isSameOrBelow(testFile, testRoot))
        XCTAssertTrue(PreferenceSandbox.isAllowedPreferencesFile(testFile, homes: [home]))
    }

    /// The development preferences domain is one G already protects, so no
    /// explicit `--preferences-file` can be named after it.
    func testTheDevelopmentDomainIsAProtectedDomain() {
        XCTAssertTrue(PreferenceSandbox.protectedDomains.contains(development.preferencesDomain))
        XCTAssertTrue(PreferenceSandbox.protectedDomains.contains(production.preferencesDomain))
    }

    // MARK: Disjointness table

    /// One row per resource. Paths are compared by components, because
    /// `AISessionMonitor` is a string prefix of `AISessionMonitor-Dev` while
    /// the directories are siblings.
    func testDevelopmentAndProductionShareNoResource() {
        let prod = production
        let dev = development

        let identifiers: [(resource: String, production: String, development: String)] = [
            ("bundle identifier", prod.bundleIdentifier, dev.bundleIdentifier),
            ("preferences domain", prod.preferencesDomain, dev.preferencesDomain),
            ("Keychain service", prod.keychainService, dev.keychainService),
            ("OTLP port", String(prod.otlpDefaultPort), String(dev.otlpDefaultPort)),
            ("display name", prod.displayName, dev.displayName),
        ]
        for row in identifiers {
            XCTAssertNotEqual(row.production, row.development, row.resource)
        }
        XCTAssertNotEqual(
            dev.preferencesDomain, prod.legacyPreferencesDomain,
            "the development domain must not collide with the legacy CLI domain")

        let paths: [(resource: String, production: URL, development: URL)] = [
            ("socket", URL(fileURLWithPath: prod.socketPath), URL(fileURLWithPath: dev.socketPath)),
            ("stable relay directory", prod.stableRelayDirectory, dev.stableRelayDirectory),
            ("data root", prod.dataRoot, dev.dataRoot),
            ("state file", prod.stateURL, dev.stateURL),
            ("Claude settings", prod.claudeSettingsURL, dev.claudeSettingsURL),
        ]
        for row in paths {
            XCTAssertFalse(
                Self.isSameOrBelow(row.development, row.production),
                "\(row.resource): development must not lie under production")
            XCTAssertFalse(
                Self.isSameOrBelow(row.production, row.development),
                "\(row.resource): production must not lie under development")
        }

        // The production provider home IS the user's home, so a prefix rule
        // cannot apply to it. The development provider home must be distinct
        // and must live inside the development data root, never beside the
        // real `~/.claude`, `~/.codex`, ... directories.
        XCTAssertNotEqual(dev.providerHome, prod.providerHome)
        XCTAssertTrue(Self.isSameOrBelow(dev.providerHome, dev.dataRoot))
        XCTAssertTrue(Self.isSameOrBelow(dev.claudeSettingsURL, dev.providerHome))
        for real in [".claude", ".codex", ".config", ".gemini"] {
            XCTAssertFalse(
                Self.isSameOrBelow(dev.providerHome, prod.providerHome.appendingPathComponent(real)),
                "the development provider home must not be inside ~/\(real)")
        }
    }

    // MARK: Test environment

    func testTheTestEnvironmentPutsEveryPathUnderTheTestRoot() throws {
        let root = testRoot
        let paths = try EnvironmentPaths.make(.test, home: home, testRoot: root)
        XCTAssertEqual(paths.environment, .test)
        for (name, url) in [
            ("socket", URL(fileURLWithPath: paths.socketPath)),
            ("stable relay directory", paths.stableRelayDirectory),
            ("data root", paths.dataRoot),
            ("state file", paths.stateURL),
            ("provider home", paths.providerHome),
            ("Claude settings", paths.claudeSettingsURL),
        ] {
            XCTAssertTrue(Self.isSameOrBelow(url, root), "\(name) \(url.path) is not under the test root")
            XCTAssertFalse(Self.isSameOrBelow(url, home), "\(name) \(url.path) must not touch the home")
        }
        XCTAssertEqual(paths.otlpDefaultPort, 0, "a test instance opens no OTLP port by default")
        XCTAssertEqual(paths.keychainService, "de.yannik.AISessionMonitor.accounts.test")
        XCTAssertEqual(paths.preferencesDomain, "de.yannik.AISessionMonitor.test")
        XCTAssertNil(paths.legacyPreferencesDomain)
        XCTAssertFalse(paths.registersLoginItem)
        XCTAssertFalse(paths.hotkeyEnabledByDefault)
        XCTAssertEqual(paths.displayName, "AISM Test")
    }

    /// The test profile has no default root: without one it would have to
    /// invent a directory in the real home, and a `AISM_ENVIRONMENT=test`
    /// launch of the installed app would leave state there. `make` refuses.
    func testTheTestEnvironmentWithoutARootIsRefused() {
        XCTAssertThrowsError(try EnvironmentPaths.make(.test, home: home)) { error in
            XCTAssertEqual(error as? EnvironmentPathsError, .missingTestRoot)
        }
        XCTAssertThrowsError(try EnvironmentPaths.make(.test, home: home, testRoot: nil))
    }

    /// The root comes from `AISM_TEST_ROOT` and must be absolute; anything
    /// else is refused before a path is derived.
    func testTheTestRootComesFromTheEnvironmentAndMustBeAbsolute() throws {
        XCTAssertEqual(EnvironmentPaths.testRootVariableName, "AISM_TEST_ROOT")
        XCTAssertEqual(
            try EnvironmentPaths.testRoot(environment: ["AISM_TEST_ROOT": "/tmp/aism-fixture-root"]).path,
            "/tmp/aism-fixture-root")
        XCTAssertEqual(
            try EnvironmentPaths.testRoot(environment: ["AISM_TEST_ROOT": "/tmp/aism-fixture-root/"]).path,
            "/tmp/aism-fixture-root", "a trailing slash does not change the root")

        XCTAssertThrowsError(try EnvironmentPaths.testRoot(environment: [:])) { error in
            XCTAssertEqual(error as? EnvironmentPathsError, .missingTestRoot)
        }
        XCTAssertThrowsError(try EnvironmentPaths.testRoot(environment: ["AISM_TEST_ROOT": ""])) { error in
            XCTAssertEqual(error as? EnvironmentPathsError, .missingTestRoot)
        }
        XCTAssertThrowsError(try EnvironmentPaths.testRoot(environment: ["AISM_TEST_ROOT": "relative/root"])) { error in
            XCTAssertEqual(error as? EnvironmentPathsError, .relativeTestRoot("relative/root"))
        }
        XCTAssertThrowsError(try EnvironmentPaths.testRoot(environment: ["AISM_TEST_ROOT": "~/root"])) { error in
            XCTAssertEqual(error as? EnvironmentPathsError, .relativeTestRoot("~/root"))
        }
        for error in [EnvironmentPathsError.missingTestRoot, .relativeTestRoot("x")] {
            XCTAssertTrue(error.localizedDescription.contains("AISM_TEST_ROOT"), error.localizedDescription)
        }
    }

    /// The test root given to `make` is ignored by the other two profiles:
    /// production and development are defined by `home` alone.
    func testTheTestRootDoesNotLeakIntoTheOtherProfiles() throws {
        XCTAssertEqual(try EnvironmentPaths.make(.production, home: home, testRoot: testRoot), production)
        XCTAssertEqual(try EnvironmentPaths.make(.development, home: home, testRoot: testRoot), development)
        XCTAssertEqual(try EnvironmentPaths.make(.production, home: home), production)
        XCTAssertEqual(try EnvironmentPaths.make(.development, home: home), development)
    }

    // MARK: Helpers

    private static func isSameOrBelow(_ candidate: URL, _ ancestor: URL) -> Bool {
        let child = candidate.standardizedFileURL.pathComponents
        let parent = ancestor.standardizedFileURL.pathComponents
        guard child.count >= parent.count else { return false }
        return Array(child.prefix(parent.count)) == parent
    }
}
