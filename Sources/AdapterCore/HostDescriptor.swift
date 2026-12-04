import Foundation

/// How a host behaves, not which product it is. Two VS Code forks share every
/// window-tree property that matters here, so they share a family and a new
/// fork costs a table row instead of a code change.
public enum HostFamily: String, Equatable, Sendable, CaseIterable {
    case appleTerminal
    /// Electron editors forked from VS Code: same window tree, same AXDocument
    /// for the open folder, same `bin/<name>` CLI inside the bundle.
    case vsCodeFamily
    /// Standalone terminal emulators with their own remote-control CLI.
    case terminalEmulator

    public var defaultCapabilities: HostCapabilities {
        switch self {
        case .appleTerminal:
            // Terminal's AX tree is stable; per-tab distinction is not exposed
            // through AX, so distinguishTabs stays off here. The AppleScript
            // channel is what makes Terminal tab-precise.
            return [.enumerateWindows, .observeFocus, .raiseWindow]
        case .vsCodeFamily:
            // Forks share the observation shape. Their public Accessibility
            // route is exact Window-menu selection, not raw AX raise; see
            // AccessibilityNavigationRoutePolicy.
            return [
                .enumerateWindows, .observeFocus, .readWorkspace,
                .remoteControl,
            ]
        case .terminalEmulator:
            return [.enumerateWindows, .observeFocus, .raiseWindow]
        }
    }
}

/// Inclusive lower, exclusive upper semantic-version window for keeping core
/// capabilities active across minor host updates without marking unverified
/// builds as real-matrix verified.
public struct HostVersionRange: Equatable, Sendable {
    public var min: (Int, Int, Int)
    public var exclusiveMax: (Int, Int, Int)

    public init(min: (Int, Int, Int), exclusiveMax: (Int, Int, Int)) {
        self.min = min
        self.exclusiveMax = exclusiveMax
    }

    public static func == (lhs: HostVersionRange, rhs: HostVersionRange) -> Bool {
        lhs.min == rhs.min && lhs.exclusiveMax == rhs.exclusiveMax
    }

    public func contains(_ raw: String?) -> Bool {
        guard let parsed = Self.parse(raw) else { return false }
        return parsed >= min && parsed < exclusiveMax
    }

    private static func parse(_ raw: String?) -> (Int, Int, Int)? {
        guard var trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
            !trimmed.isEmpty
        else { return nil }
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            trimmed.removeFirst()
        }
        if let separator = trimmed.firstIndex(where: { $0 == "-" || $0 == "+" }) {
            trimmed = String(trimmed[..<separator])
        }
        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty, let major = Int(parts[0]) else { return nil }
        let minor = parts.count > 1 ? (Int(parts[1]) ?? -1) : 0
        let patch = parts.count > 2 ? (Int(parts[2]) ?? -1) : 0
        guard minor >= 0, patch >= 0 else { return nil }
        return (major, minor, patch)
    }
}

/// One supported host. `bundleIDs` is a list because a vendor may ship the same
/// product under more than one identifier.
public struct HostProfile: Equatable, Sendable {
    public var id: String
    public var displayName: String
    public var bundleIDs: [String]
    public var family: HostFamily
    /// Versions whose AX behaviour has actually been exercised. Empty means
    /// "no version pinned"; an unknown version degrades but never disappears.
    public var verifiedVersionPrefixes: [String]
    /// Safe version range over which core family capabilities remain active.
    public var safeVersionRange: HostVersionRange?

    public init(
        id: String,
        displayName: String,
        bundleIDs: [String],
        family: HostFamily,
        verifiedVersionPrefixes: [String] = [],
        safeVersionRange: HostVersionRange? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.bundleIDs = bundleIDs
        self.family = family
        self.verifiedVersionPrefixes = verifiedVersionPrefixes
        self.safeVersionRange = safeVersionRange
    }

    public func matches(bundleID: String) -> Bool {
        bundleIDs.contains(bundleID)
    }

    public func hasVerifiedVersion(_ version: String?) -> Bool {
        guard !verifiedVersionPrefixes.isEmpty else { return true }
        guard let version else { return false }
        return verifiedVersionPrefixes.contains { prefix in
            version == prefix || version.hasPrefix(prefix + ".")
        }
    }

    public func hasSafeVersion(_ version: String?) -> Bool {
        guard let safeVersionRange else { return hasVerifiedVersion(version) }
        return safeVersionRange.contains(version)
    }
}

/// The table. Adding a host is adding a row.
public enum HostCatalog {
    public static let appleTerminal = HostProfile(
        id: "apple-terminal",
        displayName: "Terminal",
        bundleIDs: ["com.apple.Terminal"],
        family: .appleTerminal,
        verifiedVersionPrefixes: ["2.14", "2.15"],
        safeVersionRange: HostVersionRange(min: (2, 0, 0), exclusiveMax: (4, 0, 0)))

    public static let vsCode = HostProfile(
        id: "vscode",
        displayName: "VS Code",
        bundleIDs: ["com.microsoft.VSCode"],
        family: .vsCodeFamily,
        verifiedVersionPrefixes: ["1.130"],
        safeVersionRange: HostVersionRange(min: (1, 80, 0), exclusiveMax: (1, 999, 0)))

    public static let cursor = HostProfile(
        id: "cursor",
        displayName: "Cursor",
        bundleIDs: ["com.todesktop.230313mzl4w4u92"],
        family: .vsCodeFamily,
        verifiedVersionPrefixes: ["0.45", "3.9"],
        safeVersionRange: HostVersionRange(min: (0, 40, 0), exclusiveMax: (10, 0, 0)))

    public static let antigravity = HostProfile(
        id: "antigravity",
        displayName: "Antigravity IDE",
        bundleIDs: ["com.google.antigravity-ide", "com.google.antigravity"],
        family: .vsCodeFamily,
        verifiedVersionPrefixes: ["2.1", "2.3"],
        safeVersionRange: HostVersionRange(min: (1, 0, 0), exclusiveMax: (4, 0, 0)))

    public static let windsurf = HostProfile(
        id: "windsurf",
        displayName: "Windsurf",
        bundleIDs: ["com.exafunction.windsurf"],
        family: .vsCodeFamily,
        verifiedVersionPrefixes: ["\u{0}never"],
        safeVersionRange: HostVersionRange(min: (1, 0, 0), exclusiveMax: (5, 0, 0)))

    public static let zed = HostProfile(
        id: "zed",
        displayName: "Zed",
        bundleIDs: ["dev.zed.Zed"],
        family: .vsCodeFamily,
        verifiedVersionPrefixes: ["\u{0}never"],
        safeVersionRange: HostVersionRange(min: (0, 100, 0), exclusiveMax: (3, 0, 0)))

    public static let iterm2 = HostProfile(
        id: "iterm2",
        displayName: "iTerm2",
        bundleIDs: ["com.googlecode.iterm2"],
        family: .terminalEmulator,
        verifiedVersionPrefixes: ["\u{0}never"],
        safeVersionRange: HostVersionRange(min: (3, 0, 0), exclusiveMax: (5, 0, 0)))

    public static let ghostty = HostProfile(
        id: "ghostty",
        displayName: "Ghostty",
        bundleIDs: ["com.mitchellh.ghostty"],
        family: .terminalEmulator,
        verifiedVersionPrefixes: ["\u{0}never"],
        safeVersionRange: HostVersionRange(min: (1, 0, 0), exclusiveMax: (3, 0, 0)))

    public static let warp = HostProfile(
        id: "warp",
        displayName: "Warp",
        bundleIDs: ["dev.warp.Warp-Stable"],
        family: .terminalEmulator,
        verifiedVersionPrefixes: ["\u{0}never"],
        safeVersionRange: HostVersionRange(min: (0, 2020, 0), exclusiveMax: (3, 0, 0)))

    public static let profiles: [HostProfile] = [
        appleTerminal, vsCode, cursor, antigravity,
        windsurf, zed, iterm2, ghostty, warp,
    ]

    public static var allBundleIDs: [String] {
        profiles.flatMap(\.bundleIDs)
    }

    public static func profile(bundleID: String) -> HostProfile? {
        profiles.first { $0.matches(bundleID: bundleID) }
    }

    /// A fork nobody has tabled yet still has a working window tree. Falling
    /// back to its family beats falling back to nothing, which is what an
    /// unknown bundle identifier used to do: no adapter, no candidate, no jump.
    public static func profile(
        bundleID: String,
        detectedFamily: HostFamily?
    ) -> HostProfile? {
        if let known = profile(bundleID: bundleID) { return known }
        guard let detectedFamily else { return nil }
        return HostProfile(
            id: "unknown-\(detectedFamily.rawValue)",
            displayName: bundleID,
            bundleIDs: [bundleID],
            family: detectedFamily,
            // No pinned version: an untabled fork is never treated as verified.
            verifiedVersionPrefixes: ["\u{0}never"])
    }
}

public struct HostDescriptor: Equatable, Sendable {
    public var profile: HostProfile
    public var bundleID: String
    /// nil = version could not be determined (treated conservatively).
    public var detectedVersion: String?

    public init(profile: HostProfile, bundleID: String, detectedVersion: String?) {
        self.profile = profile
        self.bundleID = bundleID
        self.detectedVersion = detectedVersion
    }

    public var family: HostFamily { profile.family }
    /// Stable identifier for logs and reports, never a path.
    public var hostID: String { profile.id }
    public var displayName: String { profile.displayName }
    /// Whether this exact version was exercised in the real host matrix.
    public var isRealMatrixVerified: Bool {
        CapabilityDetection.isRealMatrixVerified(for: self)
    }
}

/// Source-compatible names retained while callers migrate to `HostCatalog`.
public enum KnownHosts {
    public static let cursorBundleID = HostCatalog.cursor.bundleIDs[0]
    public static let terminalBundleID = HostCatalog.appleTerminal.bundleIDs[0]
    public static let vsCodeBundleID = HostCatalog.vsCode.bundleIDs[0]
    public static var allBundleIDs: [String] { HostCatalog.allBundleIDs }
}
