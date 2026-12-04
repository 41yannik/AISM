import Foundation

/// Events that can invalidate `NSTrackingArea` on the non-activating rail.
public enum HoverTrackingEvent: Equatable, Sendable {
    case appDeactivated
    case spaceChanged
    case panelResized
    case panelShown
}

/// Pure rules for rail hover. AppKitUI must not invent a second mode table.
/// Ownership arbitration lives in `PanelHoverOwnershipReducer`.
public enum PanelHoverPolicy {
    /// The rail's dots show the detail card. The board and the usage
    /// overview already show their content in full.
    public static func showsHoverCards(_ mode: PanelPresentationMode) -> Bool {
        mode == .compact
    }

    public static func showsHoverHighlight(_ mode: PanelPresentationMode) -> Bool {
        mode == .compact
    }

    /// Bottom toasts sit on the 52 pt rail and steal hit testing from dots.
    public static func hoverBlockedByChromeOverlay(
        hasNavigationFeedback: Bool,
        hasPendingReturn: Bool
    ) -> Bool {
        hasNavigationFeedback || hasPendingReturn
    }

    public static func shouldRearmTracking(after event: HoverTrackingEvent) -> Bool {
        switch event {
        case .appDeactivated, .spaceChanged, .panelResized, .panelShown:
            return true
        }
    }
}
