import Foundation
import CoreGraphics
import DomainCore

/// Compact rail, expanded multi-column board, or the account usage
/// overview, all in the same panel.
public enum PanelPresentationMode: String, Equatable, Sendable {
    case compact
    case board
    case usage
}

/// Every rule that depends on which presentation mode the panel is in.
///
/// It lives here rather than inside `PanelController` because no test in this
/// suite ever builds a `PanelController`: an `NSPanel` needs a window server, a
/// model and a run loop, so the controller has always been covered through pure
/// statics instead. Keeping the mode rules pure is what makes the spec's
/// expand/collapse/hide cases testable at all.
public enum PanelPresentationPolicy {
    /// Board size is fixed and deliberately independent of the session count;
    /// compact stays content-sized.
    public static func size(
        for mode: PanelPresentationMode,
        sessionCount: Int,
        availableWidth: CGFloat,
        availableHeight: CGFloat = .greatestFiniteMagnitude,
        emptyState: EmptyStateKind? = nil
    ) -> CGSize {
        switch mode {
        case .board:
            return SessionBoardLayout.size
        case .usage:
            return UsageOverviewLayout.size
        case .compact:
            return HorizontalPanelLayout.size(
                sessionCount: sessionCount,
                maximumWidth: availableWidth,
                emptyState: emptyState)
        }
    }

    /// Hiding the panel always drops the board and the usage overview.
    /// Reopening into a large window the user last saw minutes ago would be a
    /// surprise, not a restored state.
    public static let modeAfterHide: PanelPresentationMode = .compact

    /// One control per mode: the compact rail offers expand, the board offers
    /// collapse. Never both, so the header cannot claim two directions at once.
    public static func showsExpand(_ mode: PanelPresentationMode) -> Bool {
        mode == .compact
    }

    public static func showsCollapse(_ mode: PanelPresentationMode) -> Bool {
        mode == .board
    }

    /// The usage gauge opens the usage overview from the compact rail only.
    public static func showsUsage(_ mode: PanelPresentationMode) -> Bool {
        mode == .compact
    }

    /// The hover card is the rail's way of saying more than a dot can. The
    /// board already shows all of it in columns, so a card floating over it
    /// would only cover the table.
    public static func showsHoverCards(_ mode: PanelPresentationMode) -> Bool {
        PanelHoverPolicy.showsHoverCards(mode)
    }
}

/// Fixed geometry for the expanded session board (not user-resizable).
///
/// The board is a floating overlay, not a document window: it should be as
/// large as its content needs and no larger. At 920x560 the session column
/// alone was around 480 points wide for a project name and a subtitle that
/// rarely need half of that, so the table read as four narrow columns adrift in
/// a field of empty space.
///
/// The column widths live here rather than in the view because the header row
/// and the data rows are laid out separately and have to agree; two hand-kept
/// copies of the same numbers is exactly how a table's header drifts off its
/// body. `SessionBoardLayoutTests` checks the fixed columns still leave the
/// flexible one room.
public enum SessionBoardLayout {
    public static let width: CGFloat = 760
    public static let height: CGFloat = 440
    /// Wide enough for the longest state noun plus its count. The board stays
    /// fixed at 760 pt; the session column still keeps its 180 pt floor.
    public static let sidebarWidth: CGFloat = 190
    public static let headerHeight: CGFloat = HorizontalPanelLayout.headerHeight
    public static let cornerRadius: CGFloat = 14

    /// Fixed table columns. SESSION is the only flexible one and takes the rest.
    public static let statusColumnWidth: CGFloat = 118
    public static let windowColumnWidth: CGFloat = 120
    public static let timeColumnWidth: CGFloat = 56
    /// Trailing column holding the "Öffnen" button.
    public static let actionColumnWidth: CGFloat = 70
    /// Padding at both ends of a table row (header and data rows alike).
    public static let rowHorizontalPadding: CGFloat = 12
    public static let rowHeight: CGFloat = 42
    public static let columnHeaderHeight: CGFloat = 26

    /// What SESSION gets once the fixed columns and the sidebar are paid for.
    public static var sessionColumnWidth: CGFloat {
        width - sidebarWidth - 1 - 2 * rowHorizontalPadding
            - statusColumnWidth - windowColumnWidth - timeColumnWidth - actionColumnWidth
    }

    public static var size: CGSize { CGSize(width: width, height: height) }
}

/// One row in the expanded board table.
///
/// `canNavigate` is false only for a structural provenance gap: an aggregated
/// child status whose selected member binding is not retained. Ordinary stale
/// window resolution still degrades through the normal click feedback path.
public struct SessionBoardRow: Equatable, Identifiable, Sendable {
    public let id: String
    public let signalState: SessionSignalState
    public let statusLabel: String
    public let sessionTitle: String
    public let sessionSubtitle: String
    public let windowLabel: String
    public let durationText: String
    public let canNavigate: Bool
    public let canAcknowledge: Bool
    public let isSubagentDerived: Bool
    public var blockedNavigationLabel: String {
        NavigationBlockCopy.label(
            canNavigate: canNavigate, isSubagentDerived: isSubagentDerived)
    }
    /// Aged finished session; board beacon dims without recoloring.
    public let isResting: Bool
    /// What the row speaks for its status. Equal to `statusLabel` unless the
    /// row carries a qualifier the narrow status column has no room for
    /// (`ActivityLabel.backgroundCompletionUnverified`).
    public var spokenStatusLabel: String

    public init(
        id: String,
        signalState: SessionSignalState,
        statusLabel: String,
        sessionTitle: String,
        sessionSubtitle: String,
        windowLabel: String,
        durationText: String,
        canNavigate: Bool = true,
        canAcknowledge: Bool = false,
        isSubagentDerived: Bool = false,
        isResting: Bool = false
    ) {
        self.id = id
        self.signalState = signalState
        self.statusLabel = statusLabel
        self.sessionTitle = sessionTitle
        self.sessionSubtitle = sessionSubtitle
        self.windowLabel = windowLabel
        self.durationText = durationText
        self.canNavigate = canNavigate
        self.canAcknowledge = canAcknowledge
        self.isSubagentDerived = isSubagentDerived
        self.isResting = isResting
        self.spokenStatusLabel = statusLabel
    }
}

/// One line in the left status legend (per signal state, three-bucket colours).
public struct StatusLegendLine: Equatable, Identifiable, Sendable {
    public var id: SessionSignalState { state }
    public let state: SessionSignalState
    public let label: String
    public let count: Int
    public let bucket: SignalBucket

    public init(state: SessionSignalState, label: String, count: Int, bucket: SignalBucket) {
        self.state = state
        self.label = label
        self.count = count
        self.bucket = bucket
    }
}

/// Full board snapshot projected for the expanded view.
public struct SessionBoardSnapshot: Equatable, Sendable {
    public var rows: [SessionBoardRow]
    public var legend: [StatusLegendLine]
    public var sessionCount: Int

    public init(
        rows: [SessionBoardRow],
        legend: [StatusLegendLine],
        sessionCount: Int
    ) {
        self.rows = rows
        self.legend = legend
        self.sessionCount = sessionCount
    }

    public static let empty = SessionBoardSnapshot(
        rows: [], legend: SessionBoardProjection.emptyLegend(),
        sessionCount: 0)
}

/// German labels and pure projections for the session board.
public enum SessionBoardLabels {
    public static func status(_ state: SessionSignalState) -> String {
        switch state {
        case .working: return "arbeitet"
        case .needsInput: return "wartet"
        case .finished: return "fertig"
        case .error: return "Fehler"
        case .idle: return "bereit"
        case .uncertain: return "unklar"
        case .inactive: return "inaktiv"
        case .backgroundActive: return ActivityLabel.backgroundActive
        }
    }

    /// Stable legend order for the left sidebar: the rail's order, left to
    /// right (`PanelOrdering`), without the never-shown idle state.
    public static let legendOrder: [SessionSignalState] = [
        .finished, .needsInput, .error, .backgroundActive, .working, .uncertain,
        .inactive,
    ]
}

public enum SessionBoardProjection {

    public static func boardRows(from rows: [SessionRowModel]) -> [SessionBoardRow] {
        rows.map { row in
            let provider = row.clientAndModelText
            let subtitle: String
            let source = row.isSubagentDerived ? " · Nebenagent" : ""
            if provider.isEmpty {
                subtitle = "\(row.activityLabel)\(source)"
            } else {
                subtitle = "\(provider) · \(row.activityLabel)\(source)"
            }
            // The row's label already went through `presentWindowLabel` in
            // `PanelViewModel`, and `HostWindowLabel.make` already covers the
            // TTY case the detail lines used to be scraped for. Re-deriving it
            // from the hover card here was a fallback that could no longer be
            // reached from the projection.
            let window = PanelViewModel.presentWindowLabel(row.windowLabel)
            var boardRow = SessionBoardRow(
                id: row.id,
                signalState: row.signalState,
                statusLabel: SessionBoardLabels.status(row.signalState),
                sessionTitle: row.name,
                sessionSubtitle: subtitle,
                windowLabel: window,
                durationText: row.durationText,
                canNavigate: row.canNavigate,
                canAcknowledge: row.canAcknowledge,
                isSubagentDerived: row.isSubagentDerived,
                isResting: row.isResting)
            // The narrow status column keeps its one word; the subtitle
            // already shows the qualifier (it carries `activityLabel`). The
            // spoken status must not claim a plain finish either.
            if row.backgroundCompletionUnverified {
                boardRow.spokenStatusLabel =
                    "\(boardRow.statusLabel), "
                    + ActivityLabel.backgroundCompletionUnverified
            }
            return boardRow
        }
    }

    /// Legend counts must sum to the session total (integrity check for UI).
    public static func legendTotal(_ legend: [StatusLegendLine]) -> Int {
        legend.reduce(0) { $0 + $1.count }
    }

    public static func legend(from rows: [SessionRowModel]) -> [StatusLegendLine] {
        var counts: [SessionSignalState: Int] = [:]
        for row in rows {
            counts[row.signalState, default: 0] += 1
        }
        return SessionBoardLabels.legendOrder.map { state in
            StatusLegendLine(
                state: state,
                label: SessionBoardLabels.status(state),
                count: counts[state, default: 0],
                bucket: SignalPalette.bucket(for: state))
        }
    }

    public static func emptyLegend() -> [StatusLegendLine] {
        legend(from: [])
    }

    public static func snapshot(rows: [SessionRowModel]) -> SessionBoardSnapshot {
        let boardRows = boardRows(from: rows)
        return SessionBoardSnapshot(
            rows: boardRows,
            legend: legend(from: rows),
            sessionCount: rows.count)
    }
}
