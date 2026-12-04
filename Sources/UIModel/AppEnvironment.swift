import Foundation

/// Which of the three environments a process runs in. Every path,
/// identifier, port and Keychain service follows from this one value through
/// `EnvironmentPaths`, so a development build cannot reach a production
/// resource by accident.
///
/// Resolution fails safe towards development. A binary without a bundle
/// (SwiftPM `swift run`, the `.build` products), an unpackaged bundle whose
/// `AISMReleaseChannel` is still the `__RELEASE_CHANNEL__` placeholder, and a
/// bundle with a foreign identifier all count as development, and no
/// environment variable promotes them: `AISM_ENVIRONMENT=production` is
/// ignored on purpose, because an operator habit must not point a worktree
/// build at the real socket, data root and provider configuration. Only
/// `AISM_ENVIRONMENT=test` is honoured, for explicit test launches.
public enum AppEnvironment: String, Sendable, CaseIterable, Codable {
    case production
    case development
    case test

    public static let productionBundleIdentifier = "de.yannik.AISessionMonitor"
    public static let developmentBundleIdentifier = "de.yannik.AISessionMonitor.dev"
    /// The value `Resources/Info.plist` carries until packaging substitutes
    /// a real channel.
    public static let placeholderReleaseChannel = "__RELEASE_CHANNEL__"
    /// The channel packaging writes into a development bundle.
    public static let developmentReleaseChannel = "Development"
    public static let environmentVariableName = "AISM_ENVIRONMENT"

    /// - Parameters:
    ///   - bundleIdentifier: `Bundle.main.bundleIdentifier`, nil for an
    ///     unbundled binary.
    ///   - releaseChannel: The raw `AISMReleaseChannel` value of the bundle's
    ///     Info.plist, nil when the key is missing.
    ///   - environmentVariable: The raw `AISM_ENVIRONMENT` value, nil when unset.
    public static func resolve(
        bundleIdentifier: String?,
        releaseChannel: String?,
        environmentVariable: String?
    ) -> AppEnvironment {
        if environmentVariable == AppEnvironment.test.rawValue { return .test }
        guard let bundleIdentifier else { return .development }
        if bundleIdentifier == developmentBundleIdentifier { return .development }
        guard bundleIdentifier == productionBundleIdentifier else { return .development }
        let channel = releaseChannel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !channel.isEmpty,
            channel != placeholderReleaseChannel,
            channel != developmentReleaseChannel
        else { return .development }
        return .production
    }

    /// Resolves from a bundle's Info.plist and a process environment. Pure
    /// apart from the two values it reads; callers pass `Bundle.main` and
    /// `ProcessInfo.processInfo.environment`.
    public static func resolve(bundle: Bundle, environment: [String: String]) -> AppEnvironment {
        resolve(
            bundleIdentifier: bundle.bundleIdentifier,
            releaseChannel: bundle.object(forInfoDictionaryKey: "AISMReleaseChannel") as? String,
            environmentVariable: environment[environmentVariableName])
    }

    /// The product name shown in Settings and diagnostics, so a developer can
    /// tell a development instance from the installed app at a glance.
    public var displayName: String {
        switch self {
        case .production: return "AISM"
        case .development: return "AISM Dev"
        case .test: return "AISM Test"
        }
    }
}
