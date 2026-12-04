import Foundation

/// Every path, identifier, port and service one environment uses, derived in
/// one place so that production and development cannot share a resource.
///
/// Production values are byte-identical to what the app used before the
/// environment model existed (`EnvironmentPathsTests` pins every one of
/// them), so no persisted data moves and no migration is needed. Development
/// gets fresh roots beside them; a developer who wants old development data
/// copies it by hand. The test profile keeps everything under one root.
///
/// Preference keys inside a domain keep their `de.yannik.AISessionMonitor.`
/// prefix in every environment: they are key names, not domains, and
/// renaming them would be a migration.
///
/// The test profile has no default root. Inventing one in the real home
/// would let an `AISM_ENVIRONMENT=test` launch of the installed app leave
/// state there, so `make(.test, ...)` without a root throws, and the CLI
/// resolves the root from `AISM_TEST_ROOT` before it touches anything.
public struct EnvironmentPaths: Equatable, Sendable {
    public let environment: AppEnvironment
    /// The identifier the bundle of this environment carries. An unbundled
    /// development binary has none at runtime; this is the value packaging
    /// writes for the environment.
    public let bundleIdentifier: String
    /// The CFPreferences domain decisions are recorded in. Equal to
    /// `bundleIdentifier`, so a bundled process reaches it through `.standard`.
    public let preferencesDomain: String
    /// The legacy `aism` CLI domain production still unions for the
    /// provider-setup opt-out. Nil outside production: there is no old data.
    public let legacyPreferencesDomain: String?
    public let socketPath: String
    /// `bin/` beside the socket, where `StableRelay.beside(socketPath:)`
    /// keeps the relay copy hooks name.
    public let stableRelayDirectory: URL
    public let dataRoot: URL
    public let stateURL: URL
    /// The root the provider configurations (`.claude`, `.codex`, ...) are
    /// read from and written to. The user's home in production; a sandbox
    /// under the data root otherwise (E4 fills it, E1 only names it).
    public let providerHome: URL
    /// Default for `--settings`: Claude Code's settings under the provider home.
    public let claudeSettingsURL: URL
    /// Where a process WITHOUT its own bundle (`swift run`, a `.build`
    /// binary, a test runner) records preferences when no `--preferences-*`
    /// flag is given: a plist file under the data root, never a cfprefsd
    /// domain, because cfprefsd ignores `HOME` and a suite would land in the
    /// real `~/Library/Preferences`. Nil in production, which has no unbundled
    /// process. A bundled app ignores it and uses its own standard domain.
    public let unbundledPreferencesFile: URL?
    public let keychainService: String
    /// 0 means no OTLP listener unless `--otlp-port` asks for one.
    public let otlpDefaultPort: UInt16
    public let registersLoginItem: Bool
    public let hotkeyEnabledByDefault: Bool

    public var displayName: String { environment.displayName }

    /// The variable a test launch names its root in.
    public static let testRootVariableName = "AISM_TEST_ROOT"
    /// File name of `unbundledPreferencesFile`; deliberately not a domain
    /// name, so `PreferenceSandbox.isAllowedPreferencesFile` accepts it.
    static let unbundledPreferencesFileName = "preferences.plist"

    /// The production profile: byte-identical to the values the app shipped
    /// with before the environment model existed.
    public static func production(home: URL) -> EnvironmentPaths {
        let socketDirectory = home.appendingPathComponent(".config/ai-session-monitor", isDirectory: true)
        let dataRoot = home.appendingPathComponent("Library/Application Support/AISessionMonitor", isDirectory: true)
        return EnvironmentPaths(
            environment: .production,
            bundleIdentifier: AppEnvironment.productionBundleIdentifier,
            preferencesDomain: PreferenceDomains.appBundle,
            legacyPreferencesDomain: PreferenceDomains.commandLineToolLegacy,
            socketDirectory: socketDirectory,
            dataRoot: dataRoot,
            providerHome: home,
            unbundledPreferencesFile: nil,
            keychainService: "de.yannik.AISessionMonitor.accounts",
            otlpDefaultPort: 43_183,
            registersLoginItem: true,
            hotkeyEnabledByDefault: true)
    }

    /// The development profile: fresh roots beside production, nothing shared.
    public static func development(home: URL) -> EnvironmentPaths {
        let socketDirectory = home.appendingPathComponent(".config/ai-session-monitor-dev", isDirectory: true)
        let dataRoot = home.appendingPathComponent("Library/Application Support/AISessionMonitor-Dev", isDirectory: true)
        return EnvironmentPaths(
            environment: .development,
            bundleIdentifier: AppEnvironment.developmentBundleIdentifier,
            preferencesDomain: AppEnvironment.developmentBundleIdentifier,
            legacyPreferencesDomain: nil,
            socketDirectory: socketDirectory,
            dataRoot: dataRoot,
            providerHome: dataRoot.appendingPathComponent("provider-home", isDirectory: true),
            unbundledPreferencesFile: dataRoot.appendingPathComponent(unbundledPreferencesFileName),
            keychainService: "de.yannik.AISessionMonitor.accounts.dev",
            otlpDefaultPort: 43_184,
            registersLoginItem: false,
            hotkeyEnabledByDefault: false)
    }

    /// The test profile: every path under `root`, which the caller owns.
    public static func test(root: URL) -> EnvironmentPaths {
        EnvironmentPaths(
            environment: .test,
            bundleIdentifier: AppEnvironment.productionBundleIdentifier + ".test",
            preferencesDomain: AppEnvironment.productionBundleIdentifier + ".test",
            legacyPreferencesDomain: nil,
            socketDirectory: root,
            dataRoot: root,
            providerHome: root.appendingPathComponent("provider-home", isDirectory: true),
            unbundledPreferencesFile: root.appendingPathComponent(unbundledPreferencesFileName),
            keychainService: "de.yannik.AISessionMonitor.accounts.test",
            otlpDefaultPort: 0,
            registersLoginItem: false,
            hotkeyEnabledByDefault: false)
    }

    /// - Parameters:
    ///   - environment: The resolved environment.
    ///   - home: The user's home directory. Production and development derive
    ///     everything from it.
    ///   - testRoot: The directory a `.test` profile keeps every path under.
    ///     Required for `.test` (`EnvironmentPathsError.missingTestRoot`
    ///     otherwise), ignored by the other two profiles.
    public static func make(_ environment: AppEnvironment, home: URL, testRoot: URL? = nil) throws -> EnvironmentPaths {
        switch environment {
        case .production:
            return production(home: home)
        case .development:
            return development(home: home)
        case .test:
            guard let testRoot else { throw EnvironmentPathsError.missingTestRoot }
            return test(root: testRoot)
        }
    }

    /// Reads `AISM_TEST_ROOT` from a process environment. Missing or empty
    /// values and anything that is not an absolute path are refused; a
    /// relative root would resolve against whatever the working directory is.
    public static func testRoot(environment: [String: String]) throws -> URL {
        guard let raw = environment[testRootVariableName], !raw.isEmpty else {
            throw EnvironmentPathsError.missingTestRoot
        }
        guard raw.hasPrefix("/") else { throw EnvironmentPathsError.relativeTestRoot(raw) }
        return URL(fileURLWithPath: raw, isDirectory: true).standardizedFileURL
    }

    private init(
        environment: AppEnvironment,
        bundleIdentifier: String,
        preferencesDomain: String,
        legacyPreferencesDomain: String?,
        socketDirectory: URL,
        dataRoot: URL,
        providerHome: URL,
        unbundledPreferencesFile: URL?,
        keychainService: String,
        otlpDefaultPort: UInt16,
        registersLoginItem: Bool,
        hotkeyEnabledByDefault: Bool
    ) {
        self.environment = environment
        self.bundleIdentifier = bundleIdentifier
        self.preferencesDomain = preferencesDomain
        self.legacyPreferencesDomain = legacyPreferencesDomain
        self.socketPath = socketDirectory.appendingPathComponent("events.sock").path
        self.stableRelayDirectory = socketDirectory.appendingPathComponent("bin", isDirectory: true)
        self.dataRoot = dataRoot
        self.stateURL = dataRoot.appendingPathComponent("state.json")
        self.providerHome = providerHome
        self.claudeSettingsURL = providerHome.appendingPathComponent(".claude/settings.json")
        self.unbundledPreferencesFile = unbundledPreferencesFile
        self.keychainService = keychainService
        self.otlpDefaultPort = otlpDefaultPort
        self.registersLoginItem = registersLoginItem
        self.hotkeyEnabledByDefault = hotkeyEnabledByDefault
    }
}

/// Why `EnvironmentPaths` could not be built for a test launch.
public enum EnvironmentPathsError: Error, Equatable, LocalizedError {
    case missingTestRoot
    case relativeTestRoot(String)

    public var errorDescription: String? {
        switch self {
        case .missingTestRoot:
            return "AISM_ENVIRONMENT=test needs AISM_TEST_ROOT set to an absolute directory; "
                + "the test profile has no default root in the home"
        case .relativeTestRoot(let value):
            return "AISM_TEST_ROOT must be an absolute path, got '\(value)'"
        }
    }
}
