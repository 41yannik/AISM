import AppKit
import SwiftUI
import UIModel

/// The rail/board title bar: title, optional usage/expand/collapse, settings,
/// close.
struct PanelHeaderView: View {
    var showsUsage: Bool = false
    var showsExpand: Bool = false
    var showsCollapse: Bool = false
    var onUsage: () -> Void = {}
    var onExpand: () -> Void = {}
    var onCollapse: () -> Void = {}
    let onSettings: () -> Void
    let onClose: () -> Void
    /// Prefix of the recorded control ids: `panel` on the compact rail,
    /// `board` on the session board (ControlCatalog).
    var controlNamespace = "panel"

    var body: some View {
        // Always the short name (operator decision 2026-10-01): the long one
        // made the rail 69 pt wider than its signals for four icons' sake.
        row(title: "AISM")
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: HorizontalPanelLayout.headerHeight)
            .padding(.horizontal, HorizontalPanelLayout.headerHorizontalPadding)
            .background(PanelDragRegion())
    }

    private func row(title: String) -> some View {
        HStack(spacing: 0) {
            Text(title)
                .font(
                    .system(
                        size: HorizontalPanelLayout.headerTitleFontSize,
                        weight: .medium)
                )
                .foregroundStyle(PanelPalette.secondaryText)
                .lineLimit(1)
                .fixedSize()

            // The title and actions are the two stable anchors of the header.
            // Session growth lengthens only the space between them, so expand,
            // settings and close remain against the trailing edge in both the
            // compact rail and the expanded board.
            Spacer(minLength: HorizontalPanelLayout.headerItemSpacing)

            HStack(spacing: HorizontalPanelLayout.headerItemSpacing) {
                if showsUsage {
                    usageButton
                }
                if showsExpand {
                    expandButton
                }
                if showsCollapse {
                    collapseButton
                }
                settingsButton
                PanelIconButton(
                    systemImage: "xmark", title: "Panel schließen",
                    id: "\(controlNamespace).close", fontSize: 8, side: 15, action: onClose)
            }
        }
    }

    private var usageButton: some View {
        PanelIconButton(
            systemImage: UsageOverviewView.symbolName, title: "Nutzungslimits anzeigen",
            id: "\(controlNamespace).usage", fontSize: 9.5, action: onUsage)
    }

    private var expandButton: some View {
        PanelIconButton(
            systemImage: "arrow.up.left.and.arrow.down.right", title: "Session Board vergrößern",
            id: "\(controlNamespace).expand", fontSize: 9, action: onExpand)
    }

    private var collapseButton: some View {
        PanelIconButton(
            systemImage: "arrow.down.right.and.arrow.up.left", title: "Kompakte Ansicht",
            id: "\(controlNamespace).collapse", fontSize: 9, action: onCollapse)
    }

    private var settingsButton: some View {
        PanelIconButton(
            systemImage: "gear", title: "Einstellungen öffnen",
            id: "\(controlNamespace).settings", fontSize: 9.5, action: onSettings)
    }
}
