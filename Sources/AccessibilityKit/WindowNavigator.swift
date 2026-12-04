import AppKit
import Foundation
import AdapterCore
import DomainCore

/// Activate + raise + observe glue for the transactional navigation flow.
/// The capture PID is part of the volatile fingerprint, so multiple running
/// instances of the same host bundle never select an arbitrary process.
public enum WindowNavigator {

    /// Total reset, for shutting down. Do not call this when a permission goes
    /// away: use `discardAccessibilityEntries()`.
    public static func reset() {
        AXClient.clearWindowRegistry()
    }

    /// Accessibility trust was lost. Forget what Accessibility told us and keep
    /// the window-server inventory.
    ///
    /// Dropping that inventory as well was the defect b59fdd2 set out to fix at
    /// three call sites inside AXClient and missed here, on the path the app
    /// actually takes when the grant disappears. The entries survive because
    /// nothing about them depended on the permission in the first place; an
    /// empty inventory would read as "there are no windows".
    public static func discardAccessibilityEntries() {
        AXClient.discardAccessibilityWindowEntries()
    }

    public static func activateApp(
        target: WindowFingerprint,
        budget: AXBudget = AXBudget()
    ) -> Bool {
        guard let app = runningApplication(for: target) else { return false }
        if app.activate(options: []) { return true }
        // Cooperative activation may decline: the panel is a `nonactivating`
        // accessory window, so it asks from a weaker position than a normal
        // foreground app would. Setting AXFrontmost is the documented way that
        // does not depend on who is currently active.
        return AXClient.makeFrontmost(pid: app.processIdentifier, budget: budget)
    }

    /// Whether a raise of this target's token has anything to resolve. False
    /// for a token this process no longer knows (stale). A missing app reports
    /// true so `activateApp` keeps owning the "app is gone" answer. No
    /// Accessibility call.
    public static func isRaisable(target: WindowFingerprint) -> Bool {
        isRaisable(
            target: target,
            hostPID: runningApplication(for: target)?.processIdentifier,
            registry: .shared)
    }

    /// The decision behind `isRaisable(target:)`, with the host lookup and the
    /// registry supplied by the caller so it is testable without a host.
    static func isRaisable(
        target: WindowFingerprint, hostPID: pid_t?, registry: AXWindowRegistry
    ) -> Bool {
        guard let hostPID else { return true }
        return AXClient.isTokenBound(
            target.windowToken, pid: hostPID, registry: registry)
    }

    public static func raise(
        target: WindowFingerprint,
        budget: AXBudget,
        sequence: RaiseSequence = .raiseAndFocus
    ) -> Result<Void, AXFailure> {
        guard let app = runningApplication(for: target) else {
            return .failure(.appGone)
        }
        return AXClient.raise(
            windowToken: target.windowToken,
            pid: app.processIdentifier, budget: budget,
            sequence: sequence)
    }

    /// Selects the exact Window-menu entry. This is the public-API fallback for
    /// Electron hosts that enumerate through WindowServer but reject AXRaise.
    public static func selectWindowMenuItem(
        target: WindowFingerprint,
        budget: AXBudget,
        exactTitleOnly: Bool = false
    ) -> Result<Void, AXFailure> {
        guard let app = runningApplication(for: target) else {
            return .failure(.appGone)
        }
        return AXClient.selectWindowMenuItem(
            windowToken: target.windowToken,
            pid: app.processIdentifier,
            budget: budget,
            exactTitleOnly: exactTitleOnly)
    }

    /// Makes the target's token comparable with what `observeFrontmost`
    /// reports. Call after ANY channel brought the app forward; without it a
    /// window-server-side token can never equal the AX token of the focused
    /// window, and every jump verifies as "wrong window in front".
    @discardableResult
    public static func bindTarget(
        _ target: WindowFingerprint, budget: AXBudget
    ) -> Bool {
        guard let app = runningApplication(for: target) else { return false }
        return AXClient.bindDeferredToken(
            target.windowToken, pid: app.processIdentifier, budget: budget)
    }

    /// Post-raise observation for the verifier: frontmost app + its focused
    /// window number (nil when unobservable within budget).
    public static func observeFrontmost(
        budget: AXBudget
    ) -> (bundleID: String?, focusedWindowToken: WindowToken?) {
        guard let frontmost = NSWorkspace.shared.frontmostApplication else { return (nil, nil) }
        let token = AXClient.focusedWindowToken(ofPID: frontmost.processIdentifier, budget: budget)
        return (frontmost.bundleIdentifier, token)
    }

    private static func runningApplication(for target: WindowFingerprint) -> NSRunningApplication? {
        let matches = NSRunningApplication.runningApplications(
            withBundleIdentifier: target.hostBundleID)
        if let pid = target.hostPID {
            return matches.first { $0.processIdentifier == pid }
        }
        // Old/fixture fingerprints without a PID are safe only when there is
        // exactly one possible host process.
        return matches.count == 1 ? matches[0] : nil
    }
}
