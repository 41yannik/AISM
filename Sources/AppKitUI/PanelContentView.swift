import AppKit
import SwiftUI
import AppCore
import UIModel

/// Compact horizontal instrument rail. Color is reserved for the real session
/// signal; all navigation, typography and chrome stay monochrome.
struct PanelContentView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var chrome: PanelChromeModel
    let actions: PanelActions
    /// Identified enter/exit events let the controller ignore a stale exit from
    /// an overlapping neighbor. The detail window lives outside this view.
    let onHoverChanged: (SessionRowModel, HoverSourceID, Bool) -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
                .frame(height: HorizontalPanelLayout.headerHeight)
            sessionRail
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.horizontal, HorizontalPanelLayout.horizontalPadding)
                .padding(.bottom, HorizontalPanelLayout.bottomPadding)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .panelSurface()
        .preferredColorScheme(.dark)
        .accessibilityElement(children: .contain)
    }

    private var header: some View {
        PanelHeaderView(
            showsUsage: PanelPresentationPolicy.showsUsage(.compact) && chrome.showsUsageButton,
            showsExpand: PanelPresentationPolicy.showsExpand(.compact),
            showsCollapse: PanelPresentationPolicy.showsCollapse(.compact),
            onUsage: chrome.showUsage,
            onExpand: chrome.expand,
            onCollapse: {},
            onSettings: actions.openSettings,
            onClose: chrome.hide)
    }

    @ViewBuilder private var sessionRail: some View {
        if model.rows.isEmpty {
            PanelEmptyStateView(kind: model.emptyState ?? .noSessions, actions: actions)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: HorizontalPanelLayout.slotSpacing) {
                    ForEach(model.rows) { row in
                        SessionCard(
                            row: row, actions: actions, animates: chrome.isVisible,
                            isHovered: chrome.hoveredRowID == row.id
                                && PanelHoverPolicy.showsHoverHighlight(
                                    chrome.presentationMode),
                            onHoverChanged: onHoverChanged
                        )
                        .frame(width: HorizontalPanelLayout.slotWidth)
                    }
                }
                .frame(height: HorizontalPanelLayout.chipHeight)
            }
            .frame(height: HorizontalPanelLayout.chipHeight)
        }
    }

}

/// Navigation failed. The toast says why and, when there is something to
/// acknowledge, offers that as the fallback so the session is not stuck
/// unseen just because its window could not be found (FUNC-004).
///
/// Its own type, not a method on `PanelContentView`, so the render harness can
/// photograph the real toast at the real message/remedy combinations
/// `NavigationController` can produce — the same reason `PanelEmptyStateView`
/// is its own type.
struct NavigationFeedbackToastView: View {
    let feedback: NavigationFeedback
    let actions: PanelActions

    var body: some View {
        HStack(spacing: 10) {
            Text(feedback.message)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(PanelPalette.text)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            if let primary = feedback.primary {
                remedyButton(primary, id: "panel.toast.primary")
            }
            if let secondary = feedback.secondary {
                remedyButton(secondary, id: "panel.toast.secondary")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(minHeight: 30)
        .background(PanelPalette.glass.opacity(0.96), in: Capsule())
        .overlay { Capsule().stroke(.white.opacity(0.16), lineWidth: 1) }
        .shadow(color: .black.opacity(0.5), radius: 10, y: 4)
        .padding(.horizontal, 14)
        .accessibilityLabel(feedback.message)
    }

    private func remedyButton(_ remedy: NavigationRemedy, id: String) -> some View {
        PanelButton(remedy.title, id: id) { actions.performNavigationRemedy(remedy) }
            .buttonStyle(.plain)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(PanelPalette.text)
            .lineLimit(1)
            // Without this, the HStack shrinks the button along with the
            // message text under width pressure — a label that reads "Erneut
            // ve…" is a button nobody can act on. Only the message may wrap.
            .fixedSize()
            .padding(.horizontal, 9)
            .frame(height: 22)
            .background(.white.opacity(0.12), in: Capsule())
            .accessibilityLabel(remedy.title)
    }
}

/// The jump worked and took the screen away from wherever the user was.
/// Offering the way back for a few seconds is what makes a single click safe:
/// requiring a double click would tax every correct jump to guard against the
/// rare wrong one, and would still not undo it.
///
/// Its own type for the same reason as `NavigationFeedbackToastView`.
struct ReturnToastView: View {
    let origin: String
    let actions: PanelActions

    var body: some View {
        PanelButton(
            title: "Zurück zu \(origin)", id: "panel.toast.return",
            action: { actions.returnToOrigin() }
        ) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.uturn.backward")
                    .font(.system(size: 10, weight: .semibold))
                Text("Zurück zu \(origin)")
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(PanelPalette.text)
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background(PanelPalette.glass.opacity(0.96), in: Capsule())
            .overlay { Capsule().stroke(.white.opacity(0.16), lineWidth: 1) }
            .shadow(color: .black.opacity(0.5), radius: 10, y: 4)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 14)
    }
}

/// The panel with no sessions in it, including the states that say why the
/// status source is not delivering.
///
/// Its own type rather than a method on PanelContentView so the render harness
/// can photograph it: it is the first thing a new user sees and had never been
/// looked at. It stays in this file so PanelPalette can remain private.
///
/// A title-only state (`EmptyStateKind.isTitleOnly`, today "Keine Sessions")
/// is drawn in the dot row like the rail it stands in for: the beacon in the
/// first slot, the title beside it, no card. The window keeps the populated
/// rail's size. Every other state keeps the card, because its detail line and
/// button need the room.
struct PanelEmptyStateView: View {
    let kind: EmptyStateKind
    let actions: PanelActions

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        if kind.isTitleOnly {
            idleRow
        } else {
            card
        }
    }

    /// Same slot, gap and dot as `SessionCard`, so the empty rail reads as the
    /// rail with no signal in it rather than as a different surface. The title
    /// is context, not a control: regular weight, secondary colour. Athelas
    /// is the brand face for that role; it stays the system face until the
    /// font embedding gate in docs/design/typography.md is complete.
    private var idleRow: some View {
        HStack(spacing: HorizontalPanelLayout.slotSpacing) {
            SignalButton(
                style: BeaconStyleFactory.style(for: kind.beaconSignalState, reduceMotion: true),
                diameter: HorizontalPanelLayout.emptyStateBeaconDiameter, label: ""
            )
            .frame(
                width: HorizontalPanelLayout.slotWidth,
                height: HorizontalPanelLayout.chipHeight)
            Text(kind.title)
                .font(.system(size: HorizontalPanelLayout.idleStateFontSize, weight: .regular))
                .foregroundStyle(PanelPalette.secondaryText)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: HorizontalPanelLayout.chipHeight)
    }

    private var card: some View {
        HStack(spacing: HorizontalPanelLayout.emptyStateContentSpacing) {
            SignalButton(
                style: BeaconStyleFactory.style(for: kind.beaconSignalState, reduceMotion: true),
                diameter: HorizontalPanelLayout.emptyStateBeaconDiameter, label: "")
            VStack(alignment: .leading, spacing: 4) {
                Text(kind.title)
                    .font(
                        .system(
                            size: HorizontalPanelLayout.emptyStateTitleFontSize, weight: .semibold)
                    )
                    .foregroundStyle(PanelPalette.text)
                    .lineLimit(1)
                if kind.showsDetail {
                    Text(kind.detail)
                        .font(
                            .system(
                                size: HorizontalPanelLayout.emptyStateDetailFontSize,
                                weight: .regular)
                        )
                        .foregroundStyle(PanelPalette.secondaryText)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                action
                    .padding(.top, 2)
            }
            // Left-aligned via the frame rather than a trailing Spacer: as an
            // HStack element the spacer also claimed a second `spacing` gap, so
            // ten points of the text column were spent on a gap before an empty
            // view. Same alignment, ten points more room for the title.
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, HorizontalPanelLayout.emptyStateCardPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(.white.opacity(0.1), lineWidth: 1)
        }
    }

    /// Wording lives in UIModel next to the state it belongs to, so the fit of
    /// each message against the rail's width is testable without SwiftUI.
    @ViewBuilder private var action: some View {
        switch kind {
        case .noSessions, .integrationPointsElsewhere, .integrationBrokenTarget,
            .stateRecovered, .hostDegraded:
            EmptyView()
        case .hooksMissing, .hooksDisabledGlobally:
            quietAction(kind.actionTitle ?? "", action: actions.openSettings)
        }
    }

    private func quietAction(_ title: String, action: @escaping () -> Void) -> some View {
        PanelButton(title, id: "panel.emptyState.openSettings", action: action)
            .buttonStyle(ChromeButtonStyle())
            .font(.system(size: 11, weight: .medium))
    }

    private var cardBackground: some ShapeStyle {
        reduceTransparency ? AnyShapeStyle(PanelPalette.glass) : AnyShapeStyle(.white.opacity(0.045))
    }
}

/// One session: a glowing dot and its name, with no container around it.
///
/// A box per session competed with the signal it framed. The dot is the
/// message; hover deepens the row's own text and opens the detail window, so
/// nothing but the signal is drawn by default.
///
/// Internal rather than private so the render harness can photograph the real
/// chip. A copy of the arrangement would hide exactly the drift the pictures
/// are taken to find.
struct SessionCard: View {
    let row: SessionRowModel
    let actions: PanelActions
    /// False while the panel is hidden: nobody can see a hidden panel breathe,
    /// and SwiftUI otherwise keeps driving the animation forever.
    let animates: Bool
    let isHovered: Bool
    let onHoverChanged: (SessionRowModel, HoverSourceID, Bool) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.colorSchemeContrast) private var contrast

    /// Built in UIModel so the visual rules are testable without SwiftUI.
    private var beaconStyle: BeaconStyle {
        BeaconStyleFactory.style(
            for: row.signalState,
            confidence: row.confidence,
            reduceMotion: reduceMotion || !animates,
            contrast: contrast == .increased ? .increased : .standard,
            differentiateWithoutColor: differentiateWithoutColor)
    }

    private var symbolSpec: SignalSymbolSpec {
        SignalSymbolFactory.spec(
            for: row.signalState,
            confidence: row.confidence,
            reduceMotion: reduceMotion || !animates,
            contrast: contrast == .increased ? .increased : .standard)
    }

    private var spokenDetail: String {
        row.confidenceText == "exakt"
            ? "\(row.activityLabel), seit \(row.durationText)"
            : "\(row.activityLabel), seit \(row.durationText), \(row.confidenceText)"
    }

    var body: some View {
        // Hover must stay on an outer container that is never disabled.
        // `.disabled(!canNavigate)` on the same control as hover tracking killed
        // enter/exit for non-navigable rows (subagent status without a window).
        // AppKit NSTrackingArea (.activeAlways) replaces SwiftUI `.onHover`, which
        // dies on a non-activating accessory NSPanel until orderOut/orderFront.
        // SessionChipHoverView hitTest is nil so SignalLayerNSView/Button keep clicks;
        // tracking rect is the slot plus hitSlop (invisible; layout stays 22×22).
        ZStack {
            PanelButton(
                title: row.canNavigate
                    ? "Fenster öffnen: \(row.accessibilityLabel)"
                    : "\(row.blockedNavigationLabel): \(row.accessibilityLabel)",
                id: "panel.session.\(row.id)",
                disabled: !row.canNavigate,
                action: { if row.canNavigate { actions.navigate(row.id) } }
            ) {
                SignalButton(style: beaconStyle, diameter: 10, label: "", symbol: symbolSpec)
                    .frame(
                        width: HorizontalPanelLayout.slotWidth,
                        height: HorizontalPanelLayout.chipHeight
                    )
                    // A hovered dot brightens slightly, so the pointer has a target
                    // it can be seen to be on. The name it used to sit next to is
                    // in the detail window now.
                    .background(
                        Circle()
                            .fill(.white.opacity(isHovered ? 0.10 : 0))
                            .frame(width: 20, height: 20)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .frame(
            width: HorizontalPanelLayout.slotWidth,
            height: HorizontalPanelLayout.chipHeight
        )
        .contentShape(Rectangle())
        .background(
            SessionChipHoverView { sourceID, inside in
                onHoverChanged(row, sourceID, inside)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        )
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .accessibilityLabel(
            row.canNavigate
                ? "Fenster öffnen: \(row.accessibilityLabel)"
                : "\(row.blockedNavigationLabel): \(row.accessibilityLabel)"
        )
        .accessibilityValue(spokenDetail)
        .accessibilityAction(named: "Als gesehen markieren") {
            if row.canAcknowledge { actions.markSeen(row.id) }
        }
        // Acknowledging without navigating: no second control competing with
        // the state dot. Outer container keeps option-click when navigate is off.
        .onModifierKeyClick(markSeen)
        .recordedGesture(
            id: "panel.markSeen.\(row.id)", title: "Als gesehen markieren",
            isEnabled: row.canAcknowledge, perform: markSeen)
    }

    private func markSeen() {
        if row.canAcknowledge { actions.markSeen(row.id) }
    }
}

/// Option-click as a secondary action, without adding a second control that
/// would read as another status indicator.
private extension View {
    func onModifierKeyClick(_ action: @escaping () -> Void) -> some View {
        simultaneousGesture(
            TapGesture().modifiers(.option).onEnded { action() })
    }
}

struct ChromeButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(PanelPalette.text)
            .padding(.horizontal, 8)
            .frame(minHeight: 22)
            .background(
                .white.opacity(configuration.isPressed ? 0.15 : 0.07),
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(.white.opacity(0.1), lineWidth: 1)
            }
    }
}

/// Internal so the extracted header and empty-state views can use it; it stays
/// in this file because it belongs to the panel, not to the module.
/// Session-state colours come from `SignalPalette`.
enum PanelPalette {
    static let void = SignalPalette.color(.surfaceVoid).swiftUI
    static let glass = SignalPalette.color(.surfaceGlass).swiftUI
    static let text = SignalPalette.color(.textPrimary).swiftUI
    static let secondaryText = SignalPalette.color(.textSecondary).swiftUI
    static let ready = SignalPalette.color(.finished).swiftUI
    static let attention = SignalPalette.color(.needsInput).swiftUI
    static let busy = SignalPalette.color(.working).swiftUI
    static let neutral = SignalPalette.color(.uncertain).swiftUI
    static let inactive = SignalPalette.color(.inactive).swiftUI
    static let backgroundWork = SignalPalette.color(.backgroundActive).swiftUI
    static let accent = BrandAccent.yellow.swiftUI
}

struct PanelDragRegion: NSViewRepresentable {
    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ nsView: DragView, context: Context) {}

    final class DragView: NSView {
        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }
}
