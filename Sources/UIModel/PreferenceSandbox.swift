import Foundation

/// Which explicitly named preference suites and files a run may use.
///
/// A named suite goes through cfprefsd, which ignores `HOME`, so it always
/// becomes a real file in `~/Library/Preferences`. Only names under one prefix
/// are allowed, so every such file can be found and removed by
/// `scripts/cleanup-preference-sandboxes.sh`. A preferences file is written
/// directly, outside cfprefsd, so it must never be a file cfprefsd owns: not
/// under the account's `Library/Preferences`, and never named after a
/// protected domain.
///
/// The checks apply only to names and files a caller asks for explicitly. The
/// domains `SettingsStore.persisted` picks on its own (the product domain and
/// the legacy `aism` domain of a plain run) stay exempt.
public enum PreferenceSandbox {
    public static let suitePrefix = "aism.sandbox."

    /// Domains no explicit suite or file may ever address.
    public static let protectedDomains = [
        PreferenceDomains.appBundle,
        PreferenceDomains.appBundle + ".dev",
        PreferenceDomains.commandLineToolLegacy,
        "NSGlobalDomain",
        ".GlobalPreferences",
    ]

    /// True for `aism.sandbox.` followed by 8 to 64 letters, digits or hyphens.
    public static func isAllowedSuiteName(_ name: String) -> Bool {
        guard name.hasPrefix(suitePrefix) else { return false }
        let tail = name.dropFirst(suitePrefix.count)
        guard (8...64).contains(tail.count) else { return false }
        return tail.unicodeScalars.allSatisfy {
            ($0.isASCII && CharacterSet.alphanumerics.contains($0)) || $0 == "-"
        }
    }

    /// The home directories whose `Library/Preferences` a file may not lie
    /// under: the account's own home, whatever `HOME` says, and Foundation's
    /// view of the current user.
    public static func defaultHomes() -> [URL] {
        var paths: [String] = []
        if let home = NSHomeDirectoryForUser(NSUserName()) { paths.append(home) }
        if let home = ProcessInfo.processInfo.environment["HOME"], !home.isEmpty {
            paths.append(home)
        }
        paths.append(NSHomeDirectory())
        return paths.map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    /// True when `url` is an absolute file that is neither under any home's
    /// `Library/Preferences` (after resolving `..` and symlinks) nor named
    /// after a protected domain.
    public static func isAllowedPreferencesFile(_ url: URL, homes: [URL] = defaultHomes()) -> Bool {
        guard url.isFileURL, url.path.hasPrefix("/") else { return false }
        let fileForms = pathForms(of: url)
        let protectedNames = Set(protectedDomains.map { ($0 + ".plist").lowercased() })
        for path in fileForms {
            let name = (path as NSString).lastPathComponent.lowercased()
            if protectedNames.contains(name) { return false }
        }
        let preferenceDirectories = homes.flatMap { home in
            directoryForms(of: home.appendingPathComponent("Library/Preferences", isDirectory: true))
        }
        for path in fileForms {
            let lowered = path.lowercased()
            for directory in preferenceDirectories {
                let prefix = directory.lowercased()
                if lowered == prefix || lowered.hasPrefix(prefix + "/") { return false }
            }
        }
        return true
    }

    /// The standardized path and the symlink-resolved path. The parent is
    /// resolved separately, because the file itself may not exist yet.
    private static func pathForms(of url: URL) -> [String] {
        let standardized = url.standardizedFileURL
        let parent = standardized.deletingLastPathComponent()
        let resolvedParent = resolvedDirectory(parent)
        let resolved = URL(fileURLWithPath: resolvedParent, isDirectory: true)
            .appendingPathComponent(standardized.lastPathComponent).path
        return unique([standardized.path, resolved, standardized.resolvingSymlinksInPath().path])
    }

    private static func directoryForms(of url: URL) -> [String] {
        let standardized = url.standardizedFileURL
        return unique([
            trimmed(standardized.path), resolvedDirectory(standardized),
            trimmed(standardized.resolvingSymlinksInPath().path),
        ])
    }

    /// `realpath` keeps `/private` on paths like `/var`, which
    /// `resolvingSymlinksInPath` strips, so both forms compare equal to the
    /// forms of the file.
    private static func resolvedDirectory(_ url: URL) -> String {
        if let real = realpath(url.path, nil) {
            defer { free(real) }
            return trimmed(String(cString: real))
        }
        return trimmed(url.resolvingSymlinksInPath().path)
    }

    private static func trimmed(_ path: String) -> String {
        path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    private static func unique(_ paths: [String]) -> [String] {
        var seen = Set<String>()
        return paths.filter { seen.insert($0).inserted }
    }
}
