import Foundation
import UIModel

/// Which preference arguments a CLI or app run may use at all.
///
/// A named suite goes through cfprefsd, which ignores `HOME`, so it always
/// becomes a real file in `~/Library/Preferences`. Isolated runs therefore use
/// `--preferences-file`. A suite stays possible for acceptance runs against a
/// packaged bundle, but only under one prefix, so every such file can be found
/// and removed by `scripts/cleanup-preference-sandboxes.sh`, and no run can
/// name the production domain, a development domain, or `NSGlobalDomain`. A
/// file may not lie under `Library/Preferences` or carry a protected domain's
/// name. `SettingsStore.persisted` applies the same `PreferenceSandbox` checks
/// again, so a caller that skips this policy still fails closed.
public enum PreferenceSuiteNamePolicy {
    public static let prefix = PreferenceSandbox.suitePrefix
    public static let suiteFlags = ["--preferences-suite", "--legacy-preferences-suite"]
    public static let fileFlags = ["--preferences-file", "--legacy-preferences-file"]

    /// True for `aism.sandbox.` followed by 8 to 64 letters, digits or hyphens.
    public static func isAllowedSuiteName(_ name: String) -> Bool {
        PreferenceSandbox.isAllowedSuiteName(name)
    }

    /// - Parameter homes: the homes whose `Library/Preferences` no file may
    ///   lie under; injectable for tests.
    /// - Returns: nil when the arguments may proceed, otherwise a one-line reason.
    public static func refusal(
        arguments: [String], homes: [URL] = PreferenceSandbox.defaultHomes()
    ) -> String? {
        for flag in suiteFlags {
            guard let index = arguments.firstIndex(of: flag) else { continue }
            guard index + 1 < arguments.count else {
                return "\(flag) needs a value"
            }
            let name = arguments[index + 1]
            if !isAllowedSuiteName(name) {
                return "\(flag) '\(name)' refused: only \(prefix)<8-64 letters, digits, hyphens> "
                    + "is allowed; use --preferences-file for isolated runs"
            }
        }
        for flag in fileFlags {
            guard let index = arguments.firstIndex(of: flag) else { continue }
            guard index + 1 < arguments.count, arguments[index + 1].hasPrefix("/") else {
                return "\(flag) needs an absolute path"
            }
            let path = arguments[index + 1]
            if !PreferenceSandbox.isAllowedPreferencesFile(URL(fileURLWithPath: path), homes: homes) {
                return "\(flag) '\(path)' refused: a preferences file may not lie under "
                    + "Library/Preferences or be named after a protected domain"
            }
        }
        let usesSuite = suiteFlags.contains(where: arguments.contains)
        let usesFile = fileFlags.contains(where: arguments.contains)
        if usesSuite && usesFile {
            return "--preferences-file and --preferences-suite cannot be combined"
        }
        if arguments.contains("--legacy-preferences-file")
            && !arguments.contains("--preferences-file")
        {
            return "--legacy-preferences-file needs --preferences-file"
        }
        if arguments.contains("--legacy-preferences-suite")
            && !arguments.contains("--preferences-suite")
        {
            return "--legacy-preferences-suite needs --preferences-suite"
        }
        return nil
    }
}
