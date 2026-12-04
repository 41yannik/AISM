import Foundation
import DomainCore

/// How precisely a channel can land. Higher is better, and it is the first
/// ordering criterion: a channel that hits the exact tab beats one that only
/// brings the app forward.
public enum NavigationPrecision: Int, Comparable, Codable, Sendable, CaseIterable {
    case application = 1
    case window = 2
    case tab = 3

    public static func < (lhs: NavigationPrecision, rhs: NavigationPrecision) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var label: String {
        switch self {
        case .application: return "App"
        case .window: return "Fenster"
        case .tab: return "Tab"
        }
    }
}

/// What a channel costs the user before it can be used at all. Ordering
/// criterion after precision: given equal precision, never make the user grant
/// something when a free path exists.
public enum NavigationPermission: Equatable, Sendable {
    case none
    case accessibility
    /// AppleEvents to one specific target application.
    case automation(bundleID: String)

    public var cost: Int {
        switch self {
        case .none: return 0
        case .accessibility: return 1
        case .automation: return 2
        }
    }
}

/// Fixed channel identifiers. Free text would end up in the outcome log.
public enum NavigationChannelID: String, Codable, Sendable, CaseIterable {
    case accessibility
    case editorCLI
    case appleScriptTerminal
    case applicationActivation
}

/// What a channel actually PROVED, as opposed to what it attempted.
///
/// This is what keeps the "seen only after a verified switch" rule honest once
/// more than one channel exists: a channel that merely issued a command has not
/// proved anything, and must not be allowed to mark a session as seen.
public struct NavigationEvidence: Equatable, Sendable {
    /// The channel addressed the window by a host-resolved identifier. This is
    /// useful actuation evidence, but `seen` still requires a separately
    /// observed target-window match.
    public var exactlyAddressed: Bool
    /// The command was issued and reported success. Proves nothing on its own.
    public var commandAccepted: Bool
    /// The target app is frontmost.
    public var appActivated: Bool
    /// The target WINDOW is the focused one. This is the only grade that earns
    /// `seen`.
    public var windowVerified: Bool
    /// The channel selected a tab. Not verifiable through AX on any host here,
    /// so it is reported, never trusted.
    public var tabSelectedUnverified: Bool

    public init(
        exactlyAddressed: Bool = false,
        commandAccepted: Bool = false,
        appActivated: Bool = false,
        windowVerified: Bool = false,
        tabSelectedUnverified: Bool = false
    ) {
        self.exactlyAddressed = exactlyAddressed
        self.commandAccepted = commandAccepted
        self.appActivated = appActivated
        self.windowVerified = windowVerified
        self.tabSelectedUnverified = tabSelectedUnverified
    }

    public static let none = NavigationEvidence()
}

public enum NavigationChannelFailure: Error, Equatable, Sendable {
    /// The channel cannot serve this target at all (wrong host, missing CLI).
    case unavailable
    /// The address exists but nothing is currently open at it, so issuing the
    /// command would not navigate anywhere. Its own case because the honest
    /// answer to the user is "no window holds this project", which is a
    /// different problem from a channel that is missing or was refused.
    case targetNotOpen
    /// The permission this channel needs has not been granted.
    case permissionDenied
    /// The command ran and failed.
    case commandFailed(String)
    /// A platform API returned a numeric error. Kept as its own case so the
    /// raw code survives into the outcome log: a systematic API failure is
    /// indistinguishable from a slow window without it.
    case apiError(Int32)
    /// The channel could not tell the target from a sibling window with the
    /// same title and refused to raise either. Not a refused activation: the
    /// same request fails the same way until one of the windows changes.
    case ambiguousWindow
    /// The channel's handle on the target window is gone (the window closed
    /// or the token was never bound in this process). On the raise route
    /// nothing was started. On the Window-menu route the app may already have
    /// been brought forward, but no menu item was pressed. In memory only: it
    /// is recorded as the existing persisted `staleBinding` class.
    case staleBinding
    /// The Window-menu route could not read the whole menu and pressed
    /// nothing. The app may already have been brought forward. In memory
    /// only: it is recorded as the existing persisted `unverifiable` class.
    case menuUnreadable
    case appGone
    case timedOut
    /// The actuation was ended from outside (a newer click, or the controller
    /// giving up) before it could answer. Not a refusal by the host.
    case cancelled
}

/// A started jump whose potentially blocking process completion can be observed
/// without keeping the MainActor occupied.
///
/// `initialEvidence` only describes what is known when `start` returns. The
/// completion task reports a launcher/AppleScript error independently while
/// the controller verifies the visible target in parallel.
public final class NavigationActuation: @unchecked Sendable {
    public let initialEvidence: NavigationEvidence
    private let completionTask: Task<Result<NavigationEvidence, NavigationChannelFailure>, Never>
    private let cancellation: @Sendable () -> Void

    public init(
        initialEvidence: NavigationEvidence = .none,
        completion:
            Task<Result<NavigationEvidence, NavigationChannelFailure>, Never>,
        cancellation: @escaping @Sendable () -> Void = {}
    ) {
        self.initialEvidence = initialEvidence
        self.completionTask = completion
        self.cancellation = cancellation
    }

    public convenience init(completed evidence: NavigationEvidence) {
        self.init(
            initialEvidence: evidence,
            completion: Task { .success(evidence) })
    }

    public func completion() async
        -> Result<NavigationEvidence, NavigationChannelFailure>
    {
        await completionTask.value
    }

    /// Marks the task cancelled before releasing the channel's work. The other
    /// order let a released script return first and see `Task.isCancelled ==
    /// false`, so a user's cancel read as a refused command in most runs.
    public func cancel() {
        completionTask.cancel()
        cancellation()
    }
}

/// One way to bring a window forward.
///
/// This is deliberately a SIBLING of `HostWindowAdapter`, not an extension of
/// it. The two roles have different lifetimes: observation runs on a timer
/// across every host, actuation runs once per click against one target. Folding
/// actuation into the adapter would force every AX adapter to carry members it
/// cannot implement, and could not express "one host, several channels, ranked".
public protocol NavigationChannel: Sendable {
    var id: NavigationChannelID { get }
    var precision: NavigationPrecision { get }
    var permission: NavigationPermission { get }

    /// True when the channel addresses the window by an identifier the HOST
    /// resolves, not by one AISM guessed.
    ///
    /// This proves that the actuation was safe to issue. It does not replace
    /// post-actuation verification: the focused window must still match the
    /// target token before the session can become seen.
    ///
    /// It may only be true when the caller already refused every ambiguous
    /// workspace binding, which `NavigationPlanner` guarantees.
    var addressesWindowExactly: Bool { get }

    /// Can this channel serve this target right now? Cheap and side-effect
    /// free: it is called for every channel on every click.
    func canHandle(_ target: NavigationTarget) -> Bool

    /// Starts the jump and returns as soon as actuation has been issued. Process
    /// completion and verification can then run concurrently.
    func start(
        _ target: NavigationTarget
    ) async -> Result<NavigationActuation, NavigationChannelFailure>
}

/// Everything a channel may know about where the user wants to go. A channel
/// never sees a session identifier or a window title.
public struct NavigationTarget: Equatable, Sendable {
    public var fingerprint: WindowFingerprint
    public var hostProfileID: String
    public var family: HostFamily
    /// The workspace path, when one is known. The editor CLI needs it: that is
    /// how `--reuse-window` addresses a window without any AX at all.
    public var workspaceRoot: String?
    /// The session's controlling terminal, when it has one. The AppleScript
    /// terminal channel matches on it to hit the exact tab.
    public var tty: String?
    /// True only when correlation has already identified this exact existing
    /// window. The editor CLI must never infer this from a folder basename:
    /// equal names in different worktrees are not the same destination.
    public var exactExistingWindow: Bool
    /// TTY is eligible for exact Terminal actuation only while the owning
    /// session is confirmed live. Callers must set this deliberately.
    public var sessionIsLive: Bool
    /// True for a window the user picked from the chooser. A channel may then
    /// address the window only by its own identity (exact current title, AX
    /// element), never by a folder-name fallback, which could press a
    /// different window of the same project.
    public var requiresExactWindowIdentity: Bool

    public init(
        fingerprint: WindowFingerprint,
        hostProfileID: String,
        family: HostFamily,
        workspaceRoot: String? = nil,
        tty: String? = nil,
        exactExistingWindow: Bool = false,
        sessionIsLive: Bool,
        requiresExactWindowIdentity: Bool = false
    ) {
        self.fingerprint = fingerprint
        self.hostProfileID = hostProfileID
        self.family = family
        self.workspaceRoot = workspaceRoot
        self.tty = tty
        self.exactExistingWindow = exactExistingWindow
        self.sessionIsLive = sessionIsLive
        self.requiresExactWindowIdentity = requiresExactWindowIdentity
    }
}
