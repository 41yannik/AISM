import Foundation

/// The public Accessibility operation used after the target application has
/// been activated. This is deliberately separate from capabilities: an editor
/// can support exact Window-menu selection without claiming raw AX raise.
public enum AccessibilityNavigationRoute: Equatable, Sendable {
    case raiseWindow
    case selectWindowMenuItem
}

/// Selects a host-family-specific, public Accessibility route. Keeping this
/// policy pure makes the production channel choice testable without AX access.
public enum AccessibilityNavigationRoutePolicy {
    public static func route(for family: HostFamily) -> AccessibilityNavigationRoute {
        switch family {
        case .vsCodeFamily:
            return .selectWindowMenuItem
        case .appleTerminal, .terminalEmulator:
            return .raiseWindow
        }
    }
}
