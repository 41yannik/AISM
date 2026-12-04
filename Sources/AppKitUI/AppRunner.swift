import AppKit
import Foundation
import InstallerKit
import UIModel

public struct AppConfig {
    /// The environment profile this instance runs as. Every default below
    /// (`providerHomeURL`, `otlpPort`), the preference domain, the Keychain
    /// service, the login item and the hotkey default come from it.
    public var paths: EnvironmentPaths
    public var environment: AppEnvironment { paths.environment }
    public var socketPath: String
    public var stateURL: URL
    public var settingsURL: URL
    /// Re-evaluated at every integration operation. A running macOS process
    /// survives a bundle move, but its launch argument keeps the old path.
    public var relayInvocationSource: @Sendable () -> RelayInvocation
    public var relayInvocation: RelayInvocation { relayInvocationSource() }
    public var preferencesSuiteName: String?
    public var legacyPreferencesSuiteName: String?
    /// `--preferences-file`: isolated preferences outside CFPreferences.
    public var preferencesFileURL: URL?
    public var legacyPreferencesFileURL: URL?
    public var providerHomeURL: URL
    public var automaticProviderSetup: Bool
    public var otlpPort: UInt16
    public var relayCommand: String { relayInvocation.displayCommand }

    /// The profile a config gets when its caller names none: development
    /// under the current home. Never production, which only the CLI resolves
    /// from the bundle it runs in.
    public static func defaultPaths() -> EnvironmentPaths {
        EnvironmentPaths.development(home: FileManager.default.homeDirectoryForCurrentUser)
    }

    /// - Parameters:
    ///   - paths: The resolved environment profile.
    ///   - providerHomeURL: Nil takes `paths.providerHome`.
    ///   - otlpPort: Nil takes `paths.otlpDefaultPort`.
    public init(
        socketPath: String, stateURL: URL, settingsURL: URL,
        relayInvocation: RelayInvocation,
        paths: EnvironmentPaths = AppConfig.defaultPaths(),
        preferencesSuiteName: String? = nil,
        legacyPreferencesSuiteName: String? = nil,
        preferencesFileURL: URL? = nil,
        legacyPreferencesFileURL: URL? = nil,
        providerHomeURL: URL? = nil,
        automaticProviderSetup: Bool? = nil,
        otlpPort: UInt16? = nil
    ) {
        self.paths = paths
        self.socketPath = socketPath
        self.stateURL = stateURL
        self.settingsURL = settingsURL
        self.relayInvocationSource = { relayInvocation }
        self.preferencesSuiteName = preferencesSuiteName
        self.legacyPreferencesSuiteName = legacyPreferencesSuiteName
        self.preferencesFileURL = preferencesFileURL
        self.legacyPreferencesFileURL = legacyPreferencesFileURL
        self.providerHomeURL = providerHomeURL ?? paths.providerHome
        // Acceptance-test app instances use isolated preferences and must not
        // mutate a developer's real provider configuration.
        self.automaticProviderSetup =
            automaticProviderSetup
            ?? (preferencesSuiteName == nil && preferencesFileURL == nil)
        self.otlpPort = otlpPort ?? paths.otlpDefaultPort
    }

    public init(
        socketPath: String, stateURL: URL, settingsURL: URL,
        relayInvocationSource: @escaping @Sendable () -> RelayInvocation,
        paths: EnvironmentPaths = AppConfig.defaultPaths(),
        preferencesSuiteName: String? = nil,
        legacyPreferencesSuiteName: String? = nil,
        preferencesFileURL: URL? = nil,
        legacyPreferencesFileURL: URL? = nil,
        providerHomeURL: URL? = nil,
        automaticProviderSetup: Bool? = nil,
        otlpPort: UInt16? = nil
    ) {
        self.paths = paths
        self.socketPath = socketPath
        self.stateURL = stateURL
        self.settingsURL = settingsURL
        self.relayInvocationSource = relayInvocationSource
        self.preferencesSuiteName = preferencesSuiteName
        self.legacyPreferencesSuiteName = legacyPreferencesSuiteName
        self.preferencesFileURL = preferencesFileURL
        self.legacyPreferencesFileURL = legacyPreferencesFileURL
        self.providerHomeURL = providerHomeURL ?? paths.providerHome
        // Acceptance-test app instances use isolated preferences and must not
        // mutate a developer's real provider configuration.
        self.automaticProviderSetup =
            automaticProviderSetup
            ?? (preferencesSuiteName == nil && preferencesFileURL == nil)
        self.otlpPort = otlpPort ?? paths.otlpDefaultPort
    }
}

/// Boots the menu-bar app. Touching NSApplication.shared here is the first
/// point that opens a WindowServer connection (accessory policy = no Dock icon).
public enum AppRunner {
    @MainActor public static func runApp(config: AppConfig) -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        EditMenu.install(on: app)
        let delegate = AppDelegate(config: config)
        app.delegate = delegate
        delegate.installSignalHandlers()
        // Retained across the blocking run loop (NSApplication.delegate is weak).
        objc_setAssociatedObject(app, &AppDelegate.retainKey, delegate, .OBJC_ASSOCIATION_RETAIN)
        app.run()
        exit(0)
    }
}
