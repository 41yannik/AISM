import Foundation

/// What a host-window adapter can actually do on this host version.
/// Diagnostics shows active and degraded capabilities per host, so a host
/// update degrades features instead of failing the whole integration.
public struct HostCapabilities: OptionSet, Equatable, Sendable {
    public let rawValue: UInt

    public init(rawValue: UInt) {
        self.rawValue = rawValue
    }

    public static let enumerateWindows = HostCapabilities(rawValue: 1 << 0)
    public static let distinguishTabs = HostCapabilities(rawValue: 1 << 1)
    public static let observeFocus = HostCapabilities(rawValue: 1 << 2)
    public static let raiseWindow = HostCapabilities(rawValue: 1 << 3)
    public static let readWorkspace = HostCapabilities(rawValue: 1 << 4)
    /// The host can be driven without Accessibility, through its own CLI, URL
    /// scheme or scripting dictionary. Diagnostics needs this to be able to say
    /// "no Accessibility, still jumpable", which for the VS Code family is the
    /// only true statement: AX cannot raise their windows at all.
    public static let remoteControl = HostCapabilities(rawValue: 1 << 5)

    public static let all: HostCapabilities = [
        .enumerateWindows, .distinguishTabs, .observeFocus, .raiseWindow,
        .readWorkspace, .remoteControl,
    ]
}
