import Darwin
import Foundation

/// Blocks non-production processes from modifying provider configurations inside
/// the user's real home directory unless an explicit CLI override permits it.
public enum DevelopmentIsolationGuard {
    public enum IsolationError: Error, Equatable {
        case realHomeTargetBlocked(String)
    }

    private static let productionBundleIdentifier = "de.yannik.AISessionMonitor"
    private static let placeholderReleaseChannel = "__RELEASE_CHANNEL__"
    private static let developmentReleaseChannel = "Development"
    private static let environmentVariableName = "AISM_ENVIRONMENT"
    private static let developmentSandboxRelativePath = "Library/Application Support/AISessionMonitor-Dev"

    private static let cliFlagLock = NSLock()
    private static var cliOverrideEnabled = false

    public static var cliAllowsRealProviders: Bool {
        cliFlagLock.lock()
        defer { cliFlagLock.unlock() }
        return cliOverrideEnabled
    }

    public static func enableRealProvidersFromCLI() {
        cliFlagLock.lock()
        cliOverrideEnabled = true
        cliFlagLock.unlock()
    }

    public static func currentIsProduction(
        bundle: Bundle = .main,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        if environment[environmentVariableName] == "test" {
            return false
        }
        guard bundle.bundleIdentifier == productionBundleIdentifier else {
            return false
        }
        let channel =
            (bundle.object(forInfoDictionaryKey: "AISMReleaseChannel") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !channel.isEmpty,
            channel != placeholderReleaseChannel,
            channel != developmentReleaseChannel
        else {
            return false
        }
        return true
    }

    /// Resolves the OS account's real home directory via `getpwuid`, independent
    /// of `$HOME`.
    public static func realUserHome() -> URL? {
        guard let entry = getpwuid(getuid()), let dir = entry.pointee.pw_dir else {
            return nil
        }
        let path = String(cString: dir)
        guard !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    public static func allowsWrite(
        to url: URL,
        isProduction: Bool = currentIsProduction(),
        allowRealProviders: Bool = cliAllowsRealProviders,
        realHome: URL? = realUserHome()
    ) -> Bool {
        if isProduction || allowRealProviders {
            return true
        }
        guard let realHome else { return false }
        let canonicalHome = canonicalPath(for: realHome).lowercased()
        let canonicalTarget = canonicalPath(for: url).lowercased()
        guard
            canonicalTarget == canonicalHome
                || canonicalTarget.hasPrefix(canonicalHome + "/")
        else {
            return true
        }
        let devSandboxRoot = canonicalHome + "/" + developmentSandboxRelativePath.lowercased()
        return canonicalTarget == devSandboxRoot
            || canonicalTarget.hasPrefix(devSandboxRoot + "/")
    }

    public static func requireWriteAllowed(
        to url: URL,
        isProduction: Bool = currentIsProduction(),
        allowRealProviders: Bool = cliAllowsRealProviders,
        realHome: URL? = realUserHome()
    ) throws {
        guard
            allowsWrite(
                to: url,
                isProduction: isProduction,
                allowRealProviders: allowRealProviders,
                realHome: realHome)
        else {
            throw IsolationError.realHomeTargetBlocked(url.path)
        }
    }

    private static func canonicalPath(for url: URL) -> String {
        let standardized = url.standardizedFileURL
        let fm = FileManager.default
        if fm.fileExists(atPath: standardized.path) {
            return standardized.resolvingSymlinksInPath().standardizedFileURL.path
        }
        var trailingComponents: [String] = []
        var cursor = standardized
        while cursor.path != "/" && !fm.fileExists(atPath: cursor.path) {
            trailingComponents.append(cursor.lastPathComponent)
            cursor.deleteLastPathComponent()
        }
        var resolved = cursor.resolvingSymlinksInPath().standardizedFileURL
        for component in trailingComponents.reversed() {
            resolved.appendPathComponent(component)
        }
        return resolved.standardizedFileURL.path
    }
}
