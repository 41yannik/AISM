import SwiftUI
import UIModel

/// The panel's glass surface: background, corner and hairline. One definition
/// for the live panel and every preview of it, so a picture of the panel
/// cannot drift away from the panel itself.
struct PanelSurface: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var accessibilityContrast

    func body(content: Content) -> some View {
        content
            .background(background)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(
                        .white.opacity(accessibilityContrast == .increased ? 0.34 : 0.15),
                        lineWidth: 1)
            }
    }

    @ViewBuilder private var background: some View {
        if reduceTransparency {
            PanelPalette.void
        } else {
            Rectangle().fill(.ultraThinMaterial)
            LinearGradient(
                colors: [PanelPalette.glass.opacity(0.96), PanelPalette.void.opacity(0.92)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing)
        }
    }
}

extension View {
    func panelSurface() -> some View { modifier(PanelSurface()) }
}

extension PanelActions {
    /// Actions that do nothing: previews show the panel, they do not act.
    static var inert: PanelActions {
        PanelActions(
            openSettings: {},
            navigate: { _ in }, markSeen: { _ in }, openAccessibilitySettings: {})
    }
}

/// The real panel parts (header, signal slots, empty state) on the real
/// surface, without an AppModel or a window. Used by the welcome page's
/// miniature and by the render harness. It never acts: every action is inert.
struct PanelPreviewView: View {
    let rows: [SessionRowModel]
    var showsUsage: Bool = true
    var showsExpand: Bool = false
    var showsCollapse: Bool = false
    /// When set, the preview draws the empty-state card instead of the dot
    /// rail, exactly as `PanelContentView` does.
    var emptyState: EmptyStateKind?

    var body: some View {
        VStack(spacing: 0) {
            PanelHeaderView(
                showsUsage: showsUsage && !showsCollapse,
                showsExpand: showsExpand, showsCollapse: showsCollapse,
                onExpand: {}, onCollapse: {},
                onSettings: {}, onClose: {})
            if let emptyState {
                PanelEmptyStateView(kind: emptyState, actions: .inert)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(.horizontal, HorizontalPanelLayout.horizontalPadding)
                    .padding(.bottom, HorizontalPanelLayout.bottomPadding)
            } else {
                HStack(spacing: HorizontalPanelLayout.slotSpacing) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        SessionCard(
                            row: row, actions: .inert, animates: false,
                            isHovered: false,
                            onHoverChanged: { _, _, _ in }
                        )
                        .frame(width: HorizontalPanelLayout.slotWidth)
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.horizontal, HorizontalPanelLayout.horizontalPadding)
                .padding(.bottom, HorizontalPanelLayout.bottomPadding)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .panelSurface()
        .preferredColorScheme(.dark)
    }
}

/// The welcome page's miniature: the rail at its real size with four sample
/// sessions, and the hover card of one of them at its real width. Fixed sample
/// data only (`OnboardingPanelSample`), never the user's sessions. A picture:
/// no hit testing, no recorded controls; the rail and card read as one
/// label, the legend stays readable state by state. The words
/// come from the caller, which owns the onboarding strings.
struct OnboardingPanelMiniature: View {
    var signalPresentation: SignalPresentation = .dot
    let caption: String
    let accessibilityText: String
    let legendText: (SessionSignalState) -> String

    static var railSize: CGSize {
        HorizontalPanelLayout.size(
            sessionCount: OnboardingPanelSample.rows.count, maximumWidth: 2000)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                // The picture of the rail speaks as one label; the card it
                // describes is part of that label.
                PanelPreviewView(rows: OnboardingPanelSample.rows, showsUsage: false)
                    .frame(width: Self.railSize.width, height: Self.railSize.height)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(accessibilityText)
                legend
            }
            SessionInfoView(
                detail: OnboardingPanelSample.hoverDetail,
                title: OnboardingPanelSample.hoveredRow.name,
                signalState: OnboardingPanelSample.hoveredRow.signalState,
                signalPresentation: signalPresentation,
                width: HorizontalPanelLayout.hoverCardWidth
            )
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityHidden(true)
            Text(caption)
                .font(BrandTypography.body(12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .environment(\.signalPresentation, signalPresentation)
        // A picture of the panel, not the panel: its buttons must not count as
        // controls of the setup page.
        .environment(\.controlRecorder, nil)
        .allowsHitTesting(false)
    }

    private var legend: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(OnboardingPanelSample.rows) { row in
                HStack(spacing: 8) {
                    SignalButton(
                        style: BeaconStyleFactory.style(
                            for: row.signalState, confidence: row.confidence, reduceMotion: true),
                        diameter: 10, label: "",
                        symbol: SignalSymbolFactory.spec(
                            for: row.signalState, confidence: row.confidence,
                            reduceMotion: true, contrast: .standard))
                    Text(legendText(row.signalState))
                        .font(BrandTypography.label(12, weight: .medium))
                }
                // Readable like the old legend: one element per state.
                .accessibilityElement(children: .combine)
            }
        }
    }
}
