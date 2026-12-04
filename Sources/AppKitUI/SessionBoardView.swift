import AppKit
import SwiftUI
import AppCore
import UIModel

/// Expanded multi-column overview of all sessions (same panel as the compact rail).
///
/// It takes a projected snapshot rather than the `AppModel`, for the same reason
/// `PanelHeaderView` is its own type: the render harness has to be able to
/// photograph the real board, and a view that reaches into a live model can only
/// be photographed through a hand-built copy of itself.
struct SessionBoardView: View {
    let snapshot: SessionBoardSnapshot
    let emptyState: EmptyStateKind?
    /// False while the panel is hidden, so the signal dots stop breathing.
    let animates: Bool
    let actions: PanelActions
    var onCollapse: () -> Void = {}
    var onClose: () -> Void = {}

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var accessibilityContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Forwarded to the row dots: a mode whose purpose is to make states
    /// distinguishable without hue must not stop at the rail.
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    var body: some View {
        VStack(spacing: 0) {
            PanelHeaderView(
                showsExpand: PanelPresentationPolicy.showsExpand(.board),
                showsCollapse: PanelPresentationPolicy.showsCollapse(.board),
                onExpand: {},
                onCollapse: onCollapse,
                onSettings: actions.openSettings,
                onClose: onClose,
                controlNamespace: "board"
            )
            .frame(height: SessionBoardLayout.headerHeight)

            HStack(spacing: 0) {
                sidebar
                    .frame(width: SessionBoardLayout.sidebarWidth)
                Rectangle()
                    .fill(.white.opacity(0.08))
                    .frame(width: 1)
                mainColumn
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(panelBackground)
        .clipShape(RoundedRectangle(cornerRadius: SessionBoardLayout.cornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: SessionBoardLayout.cornerRadius, style: .continuous)
                .stroke(.white.opacity(accessibilityContrast == .increased ? 0.34 : 0.15), lineWidth: 1)
        }
        .preferredColorScheme(.dark)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("AI Session Monitor Board")
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("STATUS")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(PanelPalette.secondaryText)
                .tracking(0.6)
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 12)

            VStack(alignment: .leading, spacing: 10) {
                ForEach(snapshot.legend) { line in
                    HStack(spacing: 10) {
                        Circle()
                            .fill(
                                Self.legendColor(for: line.state)
                                    .opacity(line.count == 0 ? 0.35 : 1)
                            )
                            .frame(width: 9, height: 9)
                        Text(line.label)
                            .font(.system(size: 12.5, weight: line.count > 0 ? .semibold : .medium))
                            .foregroundStyle(
                                line.count > 0
                                    ? Self.legendColor(for: line.state)
                                    : PanelPalette.secondaryText.opacity(0.55)
                            )
                            .lineLimit(1)
                            .minimumScaleFactor(0.72)
                        Spacer(minLength: 6)
                        Text("\(line.count)")
                            .font(.system(size: 18, weight: .bold).monospacedDigit())
                            .foregroundStyle(
                                line.count > 0
                                    ? Self.legendColor(for: line.state)
                                    : PanelPalette.secondaryText.opacity(0.4)
                            )
                            .frame(minWidth: 28, alignment: .trailing)
                            .accessibilityLabel("\(line.label): \(line.count)")
                    }
                    .padding(.vertical, 2)
                    .opacity(line.count == 0 ? 0.72 : 1)
                }
            }
            .padding(.horizontal, 14)

            Spacer(minLength: 12)

            VStack(alignment: .leading, spacing: 8) {
                Divider().overlay(.white.opacity(0.1))
                Text(sessionCountText)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(PanelPalette.text)
                bucketBar
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 12)
        }
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(PanelPalette.void.opacity(0.35))
    }

    private var sessionCountText: String {
        let n = snapshot.sessionCount
        if n == 1 { return "überwacht \(n) Session" }
        return "überwacht \(n) Sessions"
    }

    private var bucketBar: some View {
        GeometryReader { geo in
            let total = max(1, snapshot.sessionCount)
            let ready = snapshot.legend.filter { $0.bucket == .ready }.map(\.count).reduce(0, +)
            let attention = snapshot.legend.filter { $0.bucket == .attention }.map(\.count).reduce(0, +)
            let busy = snapshot.legend.filter { $0.bucket == .busy }.map(\.count).reduce(0, +)
            let neutral = snapshot.legend.filter { $0.bucket == .neutral }.map(\.count).reduce(0, +)
            let inactive = snapshot.legend.filter { $0.bucket == .inactive }.map(\.count).reduce(0, +)
            let background = snapshot.legend.filter { $0.bucket == .background }.map(\.count).reduce(0, +)
            HStack(spacing: 2) {
                segment(width: geo.size.width * CGFloat(ready) / CGFloat(total), color: PanelPalette.ready)
                segment(width: geo.size.width * CGFloat(attention) / CGFloat(total), color: PanelPalette.attention)
                segment(width: geo.size.width * CGFloat(busy) / CGFloat(total), color: PanelPalette.busy)
                segment(width: geo.size.width * CGFloat(background) / CGFloat(total), color: PanelPalette.backgroundWork)
                segment(width: geo.size.width * CGFloat(inactive) / CGFloat(total), color: PanelPalette.inactive)
                segment(width: geo.size.width * CGFloat(neutral) / CGFloat(total), color: PanelPalette.neutral)
            }
        }
        .frame(height: 3)
        .clipShape(Capsule())
    }

    private func segment(width: CGFloat, color: Color) -> some View {
        Rectangle()
            .fill(color)
            .frame(width: max(0, width), height: 3)
    }

    // MARK: Main column

    private var mainColumn: some View {
        VStack(spacing: 0) {
            columnHeader
            if snapshot.rows.isEmpty {
                emptyBoard
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(snapshot.rows) { row in
                            boardRow(row)
                            Divider().overlay(.white.opacity(0.06))
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var columnHeader: some View {
        HStack(spacing: 0) {
            headerCell("STATUS", width: SessionBoardLayout.statusColumnWidth)
            headerCell("SESSION", flexible: true)
            headerCell("FENSTER", width: SessionBoardLayout.windowColumnWidth)
            headerCell("ZEIT", width: SessionBoardLayout.timeColumnWidth)
            Color.clear.frame(width: SessionBoardLayout.actionColumnWidth)
        }
        .padding(.horizontal, SessionBoardLayout.rowHorizontalPadding)
        .frame(height: SessionBoardLayout.columnHeaderHeight)
        .background(PanelPalette.void.opacity(0.25))
        .overlay(alignment: .bottom) {
            Rectangle().fill(.white.opacity(0.08)).frame(height: 1)
        }
    }

    private func headerCell(_ title: String, width: CGFloat? = nil, flexible: Bool = false) -> some View {
        Text(title)
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(PanelPalette.secondaryText)
            .tracking(0.5)
            .frame(width: width, alignment: .leading)
            .frame(maxWidth: flexible ? .infinity : nil, alignment: .leading)
    }

    private var emptyBoard: some View {
        let kind = emptyState ?? .noSessions
        return VStack(spacing: 10) {
            Spacer()
            Text(kind.title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(PanelPalette.text)
            if kind.showsDetail {
                Text(kind.detail)
                    .font(.system(size: 11))
                    .foregroundStyle(PanelPalette.secondaryText)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
            emptyAction(kind)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    private func emptyAction(_ kind: EmptyStateKind) -> some View {
        PanelEmptySettingsAction(
            kind: kind, id: "board.emptyState.openSettings",
            action: actions.openSettings)
    }

    private func boardRow(_ row: SessionBoardRow) -> some View {
        let open = { if row.canNavigate { actions.navigate(row.id) } }
        let markSeen = { if row.canAcknowledge { actions.markSeen(row.id) } }
        return HStack(spacing: 0) {
            statusCell(row)
                .padding(.trailing, 8)
                .frame(width: SessionBoardLayout.statusColumnWidth, alignment: .leading)
            sessionCell(row)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(row.windowLabel)
                .font(.system(size: 11.5))
                .foregroundStyle(PanelPalette.secondaryText)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(width: SessionBoardLayout.windowColumnWidth, alignment: .leading)
            Text(row.durationText)
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(PanelPalette.secondaryText)
                .frame(width: SessionBoardLayout.timeColumnWidth, alignment: .leading)
            openButton(row)
                .frame(width: SessionBoardLayout.actionColumnWidth, alignment: .trailing)
        }
        .padding(.horizontal, SessionBoardLayout.rowHorizontalPadding)
        .frame(height: SessionBoardLayout.rowHeight)
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        .recordedGesture(
            id: "board.row.\(row.id)", title: "Fenster öffnen",
            isEnabled: row.canNavigate, perform: open
        )
        .contextMenu {
            if row.canAcknowledge {
                // Also recorded on the row below: a menu entry appears only
                // once the menu opens, so the inventory would not see it here.
                PanelButton("Als gesehen markieren", id: "board.markSeen.\(row.id)", action: markSeen)
            }
        }
        .recordedGesture(
            id: "board.markSeen.\(row.id)", title: "Als gesehen markieren",
            present: row.canAcknowledge, perform: markSeen
        )
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(
            row.canNavigate
                ? "Fenster öffnen: \(row.sessionTitle), \(row.spokenStatusLabel)"
                : "\(row.blockedNavigationLabel): \(row.sessionTitle), \(row.spokenStatusLabel)"
        )
        .accessibilityAction { open() }
        .accessibilityAction(named: "Als gesehen markieren", markSeen)
    }

    private func statusCell(_ row: SessionBoardRow) -> some View {
        HStack(spacing: 7) {
            SignalButton(
                style: BeaconStyleFactory.style(
                    for: row.signalState,
                    reduceMotion: reduceMotion || !animates,
                    contrast: accessibilityContrast == .increased ? .increased : .standard,
                    differentiateWithoutColor: differentiateWithoutColor),
                diameter: 8,
                label: "",
                symbol: SignalSymbolFactory.spec(
                    for: row.signalState,
                    reduceMotion: reduceMotion || !animates,
                    contrast: accessibilityContrast == .increased ? .increased : .standard))
            Text(row.statusLabel)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Self.statusColor(for: row.signalState))
                .lineLimit(1)
                .minimumScaleFactor(0.65)
        }
    }

    private func sessionCell(_ row: SessionBoardRow) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(row.sessionTitle)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(PanelPalette.text)
                .lineLimit(1)
            Text(row.sessionSubtitle)
                .font(.system(size: 10.5))
                .foregroundStyle(PanelPalette.secondaryText)
                .lineLimit(1)
        }
    }

    private func openButton(_ row: SessionBoardRow) -> some View {
        PanelButton(
            title: row.canNavigate ? "Fenster öffnen: \(row.sessionTitle)" : row.blockedNavigationLabel,
            id: "board.open.\(row.id)",
            disabled: !row.canNavigate,
            action: { actions.navigate(row.id) }
        ) {
            HStack(spacing: 3) {
                Text("Öffnen")
                    .font(.system(size: 10.5, weight: .semibold))
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 8, weight: .semibold))
            }
            .foregroundStyle(PanelPalette.text)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(.white.opacity(0.08), in: Capsule())
            .overlay { Capsule().stroke(.white.opacity(0.12), lineWidth: 1) }
        }
        .buttonStyle(.plain)
        .help(row.canNavigate ? "Fenster öffnen" : row.blockedNavigationLabel)
        .accessibilityLabel(
            row.canNavigate
                ? "Fenster öffnen: \(row.sessionTitle)"
                : row.blockedNavigationLabel)
    }

    // MARK: Shared chrome

    @ViewBuilder private var panelBackground: some View {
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

    /// Legend lines are per state, so swatch and label carry the state's own
    /// signal colour; only the ratio bar below aggregates by bucket.
    static func legendColor(for state: SessionSignalState) -> Color {
        SignalPalette.color(SignalPalette.role(for: state)).swiftUI
    }

    private func bucketColor(_ bucket: SignalBucket) -> Color {
        switch bucket {
        case .ready: return PanelPalette.ready
        case .attention: return PanelPalette.attention
        case .busy: return PanelPalette.busy
        case .neutral: return PanelPalette.neutral
        case .inactive: return PanelPalette.inactive
        case .background: return PanelPalette.backgroundWork
        }
    }

    /// A row's status text names one state, so it takes that state's own
    /// colour like the dot beside it: "Fehler" is orange, never the yellow
    /// its attention bucket shares with "wartet".
    static func statusColor(for state: SessionSignalState) -> Color {
        legendColor(for: state)
    }
}

/// The empty-state settings action of the board.
/// `EmptyStateKind.actionTitle` carries the rule: only a missing or
/// globally disabled hook setup offers the settings; every other kind
/// renders nothing here.
struct PanelEmptySettingsAction: View {
    let kind: EmptyStateKind
    let id: String
    let action: () -> Void

    var body: some View {
        if let title = kind.actionTitle {
            PanelButton(title, id: id, action: action)
                .buttonStyle(ChromeButtonStyle())
        }
    }
}
