import Foundation

public enum NavigationActivationTrigger: Equatable, Sendable {
    case sessionRowClick
    case remedyClick
    case axTrustBecameGranted
    case projectionTick
    case reconcileTimer
    case toastExpiry
    case pendingReturn
}

public enum AccessibilityGrantAction: Equatable, Sendable {
    case ignore
    case clearPendingOnly
}

public enum NavigationActivationPolicy {
    public static func mayActivateWindow(
        from trigger: NavigationActivationTrigger
    ) -> Bool {
        switch trigger {
        case .sessionRowClick, .remedyClick: return true
        case .axTrustBecameGranted, .projectionTick, .reconcileTimer,
            .toastExpiry, .pendingReturn:
            return false
        }
    }

    public static func onAccessibilityGranted(
        hasPendingRetry: Bool
    ) -> AccessibilityGrantAction {
        hasPendingRetry ? .clearPendingOnly : .ignore
    }
}
