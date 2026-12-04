import AppKit
import Foundation
import AdapterCore
import DomainCore

/// The Accessibility path, wrapped as a channel so it can be ranked against
/// and fall back from the permission-free ones.
///
/// It stays in every plan even when a better channel exists: the better one may
/// fail, and on hosts where AX works it works well (Terminal 2.15 verified 6/6
/// in the live harness).
public struct AccessibilityChannel: NavigationChannel {
    public let id = NavigationChannelID.accessibility
    public let precision = NavigationPrecision.window
    public let permission = NavigationPermission.accessibility
    /// It raises a token AISM minted, so the window really must be confirmed.
    public let addressesWindowExactly = false

    private let budget: AXBudget
    private let sequence: RaiseSequence
    private let isTrusted: @Sendable () -> Bool
    private let isRaisable: @Sendable (WindowFingerprint) -> Bool

    public init(
        budget: AXBudget = AXBudget(),
        sequence: RaiseSequence = .raiseAndFocus,
        isTrusted: @escaping @Sendable () -> Bool = { AXTrust.isTrusted() }
    ) {
        self.init(
            budget: budget, sequence: sequence, isTrusted: isTrusted,
            isRaisable: { WindowNavigator.isRaisable(target: $0) })
    }

    /// Lets tests decide whether the target's token is still known, without
    /// a running host or Accessibility.
    init(
        budget: AXBudget = AXBudget(),
        sequence: RaiseSequence = .raiseAndFocus,
        isTrusted: @escaping @Sendable () -> Bool,
        isRaisable: @escaping @Sendable (WindowFingerprint) -> Bool
    ) {
        self.budget = budget
        self.sequence = sequence
        self.isTrusted = isTrusted
        self.isRaisable = isRaisable
    }

    public func canHandle(_ target: NavigationTarget) -> Bool {
        // Any host, as long as we have the permission and a window token
        // captured in this process. VS Code 1.130 rejects AXRaise, but its
        // exact Window-menu item is a separate public-AX fallback.
        isTrusted() && !target.fingerprint.windowToken.rawValue.isEmpty
    }

    /// Whether a failed raise may put the previously frontmost app back. Only
    /// while this attempt is still current (not cancelled by a newer
    /// navigation) and the target app it activated is still in front: if
    /// anything else took focus since, restoring would steal it back.
    static func shouldRestoreFocus(
        failed: Bool, cancelled: Bool,
        previousBundle: String, targetBundle: String,
        currentFrontmostBundle: String?
    ) -> Bool {
        failed && !cancelled
            && previousBundle != targetBundle
            && currentFrontmostBundle == targetBundle
    }

    /// Exposed so the chosen production route has deterministic test coverage
    /// without performing Accessibility work.
    public static func route(for target: NavigationTarget) -> AccessibilityNavigationRoute {
        AccessibilityNavigationRoutePolicy.route(for: target.family)
    }

    /// A raise needs a token this process still knows. Refusing before the
    /// actuation starts keeps a stale token from bringing the app forward and
    /// then failing. The Window-menu route is not checked here: it still
    /// depends on the token, because it looks up the title the registry
    /// remembers for it, and it refuses a token without one as `.staleBinding`
    /// itself (`WindowMenuMatching.wantedTitle`).
    /// The refusal reads as a stale binding, not a refused activation: the
    /// host refused nothing, and a retry rescans the windows.
    static func staleTokenFailure(
        for target: NavigationTarget,
        isRaisable: (WindowFingerprint) -> Bool
    ) -> NavigationChannelFailure? {
        guard route(for: target) == .raiseWindow,
            !isRaisable(target.fingerprint)
        else { return nil }
        return .staleBinding
    }

    /// How an Accessibility failure reads to the controller. Ambiguity stays
    /// its own case so the user is not offered a retry that cannot work.
    static func channelFailure(for failure: AXFailure) -> NavigationChannelFailure {
        switch failure {
        case .notTrusted: return .permissionDenied
        case .appGone: return .appGone
        case .timedOut: return .timedOut
        case .apiError(let code): return .apiError(code)
        case .ambiguousWindow: return .ambiguousWindow
        case .staleBinding: return .staleBinding
        case .menuUnreadable: return .menuUnreadable
        case .noValue: return .commandFailed("\(failure)")
        }
    }

    public func start(
        _ target: NavigationTarget
    ) async -> Result<NavigationActuation, NavigationChannelFailure> {
        guard isTrusted() else { return .failure(.permissionDenied) }
        if let stale = Self.staleTokenFailure(for: target, isRaisable: isRaisable) {
            return .failure(stale)
        }
        let fingerprint = target.fingerprint
        let budget = budget
        let sequence = sequence
        let task = Task.detached {
            let previous = WindowNavigator.observeFrontmost(budget: budget)
            // That lookup can block on a slow host; a newer navigation may
            // have cancelled this one meanwhile and must keep the focus.
            guard !Task.isCancelled else {
                return Result<NavigationEvidence, NavigationChannelFailure>.failure(.cancelled)
            }
            guard WindowNavigator.activateApp(target: fingerprint, budget: budget) else {
                return Result<NavigationEvidence, NavigationChannelFailure>.failure(.appGone)
            }
            let result: Result<Void, AXFailure>
            switch Self.route(for: target) {
            case .selectWindowMenuItem:
                result = WindowNavigator.selectWindowMenuItem(
                    target: fingerprint, budget: budget,
                    exactTitleOnly: target.requiresExactWindowIdentity)
            case .raiseWindow:
                result = WindowNavigator.raise(
                    target: fingerprint, budget: budget, sequence: sequence)
            }
            let failed: Bool
            if case .failure = result { failed = true } else { failed = false }
            // Read the frontmost app without any AX lookup and check
            // cancellation after it, right before restoring, so neither check
            // can go stale behind a blocking call.
            let frontmostNow =
                failed
                ? NSWorkspace.shared.frontmostApplication?.bundleIdentifier : nil
            if let bundle = previous.bundleID,
                Self.shouldRestoreFocus(
                    failed: failed, cancelled: Task.isCancelled,
                    previousBundle: bundle, targetBundle: fingerprint.hostBundleID,
                    currentFrontmostBundle: frontmostNow)
            {
                _ = WindowNavigator.activateApp(
                    target: WindowFingerprint(
                        hostBundleID: bundle,
                        hostPID: nil,
                        windowToken: previous.focusedWindowToken ?? WindowToken(rawValue: ""),
                        workspaceToken: nil,
                        capturedAt: Date()), budget: budget)
            }
            switch result {
            case .success:
                return .success(
                    NavigationEvidence(
                        commandAccepted: true, appActivated: true))
            case .failure(let failure):
                return .failure(Self.channelFailure(for: failure))
            }
        }
        return .success(NavigationActuation(completion: task))
    }
}

public enum NavigationChannels {
    /// Every channel this build knows, in no particular order: ranking is the
    /// planner's job, not the registry's.
    public static func all() -> [any NavigationChannel] {
        [
            AccessibilityChannel(),
            EditorCLIChannel(),
            AppleScriptTerminalChannel(),
        ]
    }
}
