import Foundation
import DomainCore

/// Classified AX failure; AccessibilityKit maps raw AXError values here so
/// no ApplicationServices type crosses this module boundary.
public enum AXFailure: Error, Equatable, Sendable {
    case notTrusted
    case timedOut
    case apiError(Int32)
    case noValue
    case appGone
    /// More than one window of the process carries the title the token was
    /// stored with, so the token cannot name one of them. Refused rather than
    /// guessed, and kept apart from `noValue` because retrying cannot help.
    case ambiguousWindow
    /// The token no longer maps to a window title this process remembers, so
    /// a route that addresses the window through that title has nothing to
    /// search for. In memory only, never persisted.
    case staleBinding
    /// A menu walk could not read every item it had to see, so a duplicate or
    /// the target itself may be hidden in what it missed. Nothing is pressed.
    /// Kept apart from `noValue` (an item that was read and does not match)
    /// so the user hears that the menu, not the window, was the problem. In
    /// memory only, never persisted.
    case menuUnreadable
}

/// Time budgets for AX access; a slow host must never stall the app.
public struct AXBudget: Equatable, Sendable {
    public var perCall: TimeInterval
    public var perScan: TimeInterval

    public init(perCall: TimeInterval = 0.05, perScan: TimeInterval = 0.5) {
        self.perCall = perCall
        self.perScan = perScan
    }
}

/// Raw, unnormalized facts about one host window. The title is consumed by
/// WindowCandidateBuilder and discarded there; it never travels further.
public struct RawWindowFacts: Equatable, Sendable {
    public var pid: Int32
    public var processStartTimeMicros: Int64?
    public var windowToken: WindowToken
    public var title: String?
    public var workspacePath: String?
    /// The project's folder name when the host names it but not its path.
    /// VS Code and Cursor put "file — folder" in the title and expose an empty
    /// AXDocument, so the name is the only thing that tells two of their
    /// windows apart.
    public var projectName: String?
    public var isFocused: Bool
    /// Structurally validated opaque window locator token reported by the host.
    public var windowLocatorToken: String?
    /// Validated TTY device path reported by the host, when exposed.
    public var tty: String?

    public init(
        pid: Int32, processStartTimeMicros: Int64?, windowToken: WindowToken,
        title: String?, workspacePath: String?, projectName: String? = nil,
        isFocused: Bool, windowLocatorToken: String? = nil, tty: String? = nil
    ) {
        self.pid = pid
        self.processStartTimeMicros = processStartTimeMicros
        self.windowToken = windowToken
        self.title = title
        self.workspacePath = workspacePath
        self.projectName = projectName
        self.isFocused = isFocused
        self.windowLocatorToken = windowLocatorToken
        self.tty = tty
    }
}

/// Permission-free facts for one host. AccessibilityKit produces this from the
/// WindowServer; AppCore consumes it without depending on AppKit APIs.
public struct PermissionFreeWindowInventory: Equatable, Sendable {
    public var host: HostDescriptor
    public var windows: [RawWindowFacts]

    public init(host: HostDescriptor, windows: [RawWindowFacts]) {
        self.host = host
        self.windows = windows
    }
}
