import Foundation

/// Whether the packaged app was built from the exact committed source tree.
/// `unknown` is used by SwiftPM development binaries and old bundles that do
/// not yet carry provenance metadata.
public enum SourceState: String, Equatable, Sendable {
    case clean
    case dirty
    case unknown

    public var displayText: String {
        switch self {
        case .clean: return "sauber"
        case .dirty: return "mit lokalen Änderungen"
        case .unknown: return "unbekannt"
        }
    }
}

/// Immutable product metadata displayed in Settings and release diagnostics.
/// Values come from the signed bundle in production and remain injectable in tests.
public struct ProductIdentity: Equatable, Sendable {
    public let version: String
    public let build: String
    public let bundleIdentifier: String
    public let releaseChannel: String
    public let sourceRevision: String
    public let sourceState: SourceState
    /// The resolved environment (`AppEnvironment.resolve`). Only
    /// `from(bundle:)` can yield `.production`: the memberwise default is
    /// development, because an identity assembled by hand describes a
    /// development or test build.
    public let environment: AppEnvironment

    public init(
        version: String,
        build: String,
        bundleIdentifier: String,
        releaseChannel: String,
        sourceRevision: String = "unbekannt",
        sourceState: SourceState = .unknown,
        environment: AppEnvironment = .development
    ) {
        self.version = version
        self.build = build
        self.bundleIdentifier = bundleIdentifier
        self.releaseChannel = releaseChannel
        self.sourceRevision = sourceRevision
        self.sourceState = sourceState
        self.environment = environment
    }

    /// - Parameter environment: Overrides the resolution from the bundle's
    ///   identifier and raw `AISMReleaseChannel` plus `AISM_ENVIRONMENT`.
    ///   The display text in `releaseChannel` never takes part in it.
    public static func from(
        bundle: Bundle, releaseChannel: String? = nil, environment: AppEnvironment? = nil
    ) -> Self {
        let revision = (bundle.object(forInfoDictionaryKey: "AISMSourceRevision") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let state =
            (bundle.object(forInfoDictionaryKey: "AISMSourceState") as? String)
            .flatMap(SourceState.init(rawValue:)) ?? .unknown
        return Self(
            version: bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
                ?? "Entwicklungsbuild",
            build: bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "lokal",
            bundleIdentifier: bundle.bundleIdentifier ?? "de.yannik.AISessionMonitor",
            releaseChannel: releaseChannel
                ?? (bundle.object(forInfoDictionaryKey: "AISMReleaseChannel") as? String)?
                .replacingOccurrences(of: "-", with: " ")
                ?? "Entwicklung",
            sourceRevision: revision.flatMap { $0.isEmpty ? nil : $0 } ?? "unbekannt",
            sourceState: state,
            environment: environment
                ?? AppEnvironment.resolve(bundle: bundle, environment: ProcessInfo.processInfo.environment))
    }

    /// "AISM" for the installed app, "AISM Dev" or "AISM Test" otherwise, so
    /// Settings and diagnostics name the instance they belong to.
    public var displayName: String { environment.displayName }

    /// Short enough for Settings and diagnostics while the full revision stays
    /// in the signed Info.plist and build manifest.
    public var sourceDescription: String {
        let shortRevision =
            sourceRevision == "unbekannt"
            ? sourceRevision
            : String(sourceRevision.prefix(12))
        return "\(shortRevision) (\(sourceState.displayText))"
    }
}
