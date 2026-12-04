import Foundation

/// Installs Claude-compatible lifecycle hooks into Factory Droid's
/// `~/.factory/settings.json`.
///
/// Only installs when `.factory` or `droid` already exists; preserves all
/// unrelated keys, foreign hooks, and `disableAllHooks: true`.
public enum DroidHookInstaller {
    public static let provider = "droid"

    public static func settingsURL(home: URL) -> URL {
        home.appendingPathComponent(".factory/settings.json")
    }

    public static func isDetected(settingsURL: URL) -> Bool {
        let directory = settingsURL.deletingLastPathComponent()
        if FileManager.default.fileExists(atPath: settingsURL.path)
            || FileManager.default.fileExists(atPath: directory.path)
        {
            return true
        }
        let configuredRoot = directory.deletingLastPathComponent().standardizedFileURL
        let actualHome = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
        guard configuredRoot == actualHome else { return false }
        return ProviderVersionDetector.executablePath(named: "droid") != nil
    }
}
