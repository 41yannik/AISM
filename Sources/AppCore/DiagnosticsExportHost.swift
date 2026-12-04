import Foundation

/// Host facts for the diagnostics export header. Kept out of UIModel so the
/// export projection stays a pure function of the values handed to it.
public enum DiagnosticsExportHost {
    /// The account's real home directory from the user database, not
    /// `$HOME`, so a changed environment cannot smuggle the username past the
    /// `~` substitution.
    public static var homeDirectory: String {
        if let entry = getpwuid(getuid()), let directory = entry.pointee.pw_dir {
            return String(cString: directory)
        }
        return NSHomeDirectory()
    }

    public static var operatingSystem: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "macOS \(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
    }

    public static var architecture: String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "unbekannt"
        #endif
    }
}
