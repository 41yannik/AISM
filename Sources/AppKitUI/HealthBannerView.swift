import SwiftUI
import UIModel

/// Compact bottom banner for dead-tracking causes, plus the neutral recovery
/// notice, while the session list is still showing rows. Uses the same
/// EmptyStateKind copy as the empty rail so fit tests stay authoritative.
struct HealthBannerView: View {
    let presentation: HealthBannerPresentation
    let actions: PanelActions

    var accessibilityText: String { presentation.accessibilityLabel }

    var body: some View {
        HStack(spacing: 10) {
            Text(presentation.title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(PanelPalette.text)
                .lineLimit(1)
            if let title = presentation.kind.actionTitle {
                PanelButton(title, id: "panel.health.openSettings", action: action)
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(PanelPalette.text)
                    .lineLimit(1)
                    // Without this the HStack can shrink the button along with
                    // the title under width pressure — see
                    // NavigationFeedbackToastView.remedyButton, which had the
                    // identical gap.
                    .fixedSize()
                    .padding(.horizontal, 9)
                    .frame(height: 22)
                    .background(.white.opacity(0.12), in: Capsule())
                    .accessibilityLabel(title)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 30)
        .background(PanelPalette.glass.opacity(0.96), in: Capsule())
        .overlay { Capsule().stroke(.white.opacity(0.16), lineWidth: 1) }
        .shadow(
            color: presentation.usesAlarmEmphasis
                ? .orange.opacity(0.5) : .black.opacity(0.5),
            radius: presentation.usesAlarmEmphasis ? 12 : 10,
            y: 4
        )
        .padding(.horizontal, 14)
        .accessibilityLabel(accessibilityText)
    }

    private var action: () -> Void {
        switch presentation.kind {
        case .hooksMissing, .hooksDisabledGlobally:
            return actions.openSettings
        case .noSessions, .integrationPointsElsewhere, .integrationBrokenTarget,
            .stateRecovered, .hostDegraded:
            return {}
        }
    }
}
