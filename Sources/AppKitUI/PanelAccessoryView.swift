import SwiftUI
import AppCore
import UIModel

/// Mutually exclusive content of the panel's separate accessory window.
/// Priority is chosen by `PanelController`: navigation, return, then health.
enum PanelAccessoryContent: Equatable {
    case navigation(NavigationFeedback)
    case returnTo(String)
    case health(HealthBannerPresentation)

    static func select(
        feedback: NavigationFeedback?,
        returnOrigin: String?,
        health: HealthBannerPresentation?
    ) -> Self? {
        if let feedback { return .navigation(feedback) }
        if let returnOrigin { return .returnTo(returnOrigin) }
        if let health { return .health(health) }
        return nil
    }

    var preferredSize: CGSize {
        switch self {
        case .navigation:
            return CGSize(
                width: HorizontalPanelLayout.toastMinimumWidth,
                height: HorizontalPanelLayout.toastHeight)
        case .returnTo:
            return CGSize(width: 280, height: HorizontalPanelLayout.toastHeight)
        case .health:
            return CGSize(
                width: HorizontalPanelLayout.healthBannerMinimumWidth,
                height: HorizontalPanelLayout.healthBannerHeight)
        }
    }
}

/// Rendered in a borderless non-activating `NSPanel`, not as an overlay inside
/// the principal panel. Content changes therefore cannot move or resize the
/// user's compact rail.
struct PanelAccessoryView: View {
    let content: PanelAccessoryContent
    let actions: PanelActions

    var body: some View {
        Group {
            switch content {
            case .navigation(let feedback):
                NavigationFeedbackToastView(feedback: feedback, actions: actions)
            case .returnTo(let origin):
                ReturnToastView(origin: origin, actions: actions)
            case .health(let presentation):
                HealthBannerView(presentation: presentation, actions: actions)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .preferredColorScheme(.dark)
        .accessibilityElement(children: .contain)
    }
}
