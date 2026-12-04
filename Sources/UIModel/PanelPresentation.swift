import Foundation
import CoreGraphics

/// The two window levels a panel could sit at.
///
/// This used to be a user setting with a header switch, a persisted value and
/// its own hotkey. The panel now always floats, so what is left is the mapping
/// itself, which `PanelController` still reads to configure the window and to
/// state in a test what each level means. The display names, the accessibility
/// descriptions and `toggled` went with the switch that used them.
public enum PanelLayerMode: String, CaseIterable, Codable, Equatable, Sendable {
    case overlay
    case currentDesktop
}

public enum HealthBannerScope: Equatable, Sendable {
    case globalTrackingLoss
    case providerScopedLoss
}

/// Complete rendering contract for a populated-panel health banner. The view
/// receives this value intact so it cannot accidentally collapse a scoped
/// provider failure into a global outage by re-reading only the cause.
public struct HealthBannerPresentation: Equatable, Sendable {
    public let kind: EmptyStateKind
    public let scope: HealthBannerScope

    /// nil for every cause that cannot raise this banner.
    ///
    /// Dead-tracking causes interrupt a populated list. The one neutral
    /// exception is `stateRecovered`, which makes a same-launch repair visible
    /// without claiming an outage. `noSessions` and `hooksMissing` never reach
    /// the banner; the latter is a partial signal while rows are arriving.
    public init?(kind: EmptyStateKind, scope: HealthBannerScope) {
        if kind == .stateRecovered {
            guard scope == .globalTrackingLoss else { return nil }
        } else {
            guard kind.indicatesDeadTracking else { return nil }
        }
        self.kind = kind
        self.scope = scope
    }

    /// A global outage names the cause; a provider-scoped one names the
    /// provider.
    ///
    /// The global copy used to be one sentence for all four causes ("Keine
    /// Meldungen mehr"). That is true but useless: it reads the same whether
    /// the state file cannot be written, the client's hooks are switched off,
    /// or the installed command points at another build — three different
    /// problems with three different fixes, and the button beside it already
    /// differs. Scoped copy stays scoped: there the provider IS the news,
    /// because the other providers keep delivering.
    public var title: String {
        switch scope {
        case .providerScopedLoss:
            return "Claude Code ist stumm"
        case .globalTrackingLoss:
            switch kind {
            case .stateRecovered: return "Zustand wiederhergestellt"
            case .hostDegraded: return "Speichern schlägt fehl"
            case .hooksDisabledGlobally: return "Hooks sind deaktiviert"
            case .integrationPointsElsewhere: return "Statusquelle veraltet"
            case .integrationBrokenTarget: return "Statusanbindung defekt"
            // Unreachable by construction; `init?` refuses these kinds.
            case .noSessions, .hooksMissing: return kind.title
            }
        }
    }

    public var accessibilityLabel: String {
        switch scope {
        case .globalTrackingLoss:
            if kind == .stateRecovered {
                return "Hinweis: \(kind.title)"
            }
            return "Gesamtes Tracking gestört: \(kind.title)"
        case .providerScopedLoss:
            return "Claude Code meldet nichts: \(kind.title)"
        }
    }

    public var usesAlarmEmphasis: Bool {
        scope == .globalTrackingLoss && kind != .stateRecovered
    }
}

/// A compact rail: one small chip per session, sized to its content.
///
/// The earlier layout reserved a 196x148 pt card per session and padded the
/// window out to three slots, so two sessions left a third of the panel empty
/// and each card had a large hole between its top and bottom rows. A session is
/// a dot and a name; the status and its duration appear on hover.
///
/// The panel is a short horizontal overview: width always matches the current
/// signal count (capped for overview scroll), height is fixed chrome. The user
/// cannot free-drag the size; the session count changes the length and, with
/// zero sessions, the empty-state kind picks the box (rail or card).
public enum HorizontalPanelLayout {
    /// A slot is the dot and nothing else. The session name moved into the
    /// hover window, which is the only place with room to say more than one
    /// thing, and the rail became a row of signals rather than a list.
    public static let slotWidth: CGFloat = 22
    public static let slotSpacing: CGFloat = 4
    public static let horizontalPadding: CGFloat = 10
    /// Header chrome has two stable anchors: title at the leading edge and the
    /// three controls at the trailing edge. This is the minimum gap between
    /// them; any width added by more sessions grows only in the middle.
    public static let headerHorizontalPadding: CGFloat = 11
    public static let headerItemSpacing: CGFloat = 8
    public static let headerTitleFontSize: CGFloat = 10.5
    public static let headerHeight: CGFloat = 24
    public static let chipHeight: CGFloat = 22
    /// Below the dots only, nothing above them: the header already separates
    /// them from the top edge.
    public static let bottomPadding: CGFloat = 6
    public static let height: CGFloat = headerHeight + chipHeight + bottomPadding
    /// A state with nothing to say beyond its title (`EmptyStateKind.isTitleOnly`,
    /// today only `noSessions`) is drawn in the dot row itself: the beacon in
    /// the first slot and the title beside it. Its box is the populated rail's
    /// box, so the panel with no sessions is as small as the panel with one.
    /// The width is the header floor; `EmptyStateFitTests` proves the title
    /// fits beside the beacon with headroom, so a longer title fails a test
    /// instead of ellipsizing.
    public static let idleStateWidth: CGFloat = max(headerMinimumWidth, absoluteMinimumWidth)
    /// Type size of the in-rail title. It sits in the 22 pt chip row, so it
    /// stays below the card title's 13 pt.
    public static let idleStateFontSize: CGFloat = 11
    /// Every other empty state is a card under the header: a title over a
    /// detail line and sometimes an action button. That needs a floor so the
    /// message has room. Narrow on purpose: the detail line wraps to two lines
    /// instead of forcing the old 420-point floor.
    ///
    /// This width holds the longest card title
    /// ("Statusquelle nicht verbunden") on one line plus a two-line detail.
    /// 270 rather than the previous 260 because the beacon occupies twice its
    /// diameter (`SignalButton` frames the dot at `diameter * 2` for the halo).
    /// The fit test modelled it as one diameter, so the longest title actually
    /// had 0.6 pt of slack while the test claimed 10 — one font revision from
    /// ellipsizing. The width now carries real headroom.
    public static let emptyStateCardWidth: CGFloat = 270
    /// The card needs more height than a row of dots: a title over a wrapped
    /// detail line (and sometimes an action button) does not fit into 22 points.
    public static let emptyStateCardHeight: CGFloat = headerHeight + 72
    /// Two boxes, chosen by what the state has to say. A title-only state gets
    /// the rail's box; a state with a detail line or an action keeps the card,
    /// so a diagnosis is never clipped to fit a smaller window. Switching
    /// between the two at zero sessions resizes the panel. `nil` means no
    /// health cause, which the panel draws as `noSessions`.
    public static func emptyStateSize(for kind: EmptyStateKind?) -> CGSize {
        (kind ?? .noSessions).isTitleOnly
            ? CGSize(width: idleStateWidth, height: height)
            : CGSize(width: emptyStateCardWidth, height: emptyStateCardHeight)
    }
    /// Horizontal padding inside the empty-state card; the card itself sits
    /// inside the rail's `horizontalPadding`.
    public static let emptyStateCardPadding: CGFloat = 12
    /// Gap between the beacon and the text column.
    public static let emptyStateContentSpacing: CGFloat = 10
    /// Diameter of the empty-state beacon dot.
    public static let emptyStateBeaconDiameter: CGFloat = 10
    /// Empty-state card type scale. Shared with the fit tests, which measure
    /// the real German copy against `emptyStateCardWidth` using these sizes.
    public static let emptyStateTitleFontSize: CGFloat = 13
    public static let emptyStateDetailFontSize: CGFloat = 11.5
    public static let emptyStateActionFontSize: CGFloat = 11
    /// Reference load used by the render harness (not a visibility cap).
    public static let referenceSessionCount = 8

    /// The health accessory shown beside the rail when tracking is dead while
    /// sessions are still listed. It has its own non-activating window so its
    /// copy cannot cover or resize the session chrome.
    public static let healthBannerHeight: CGFloat = 30
    /// Sized for the widest real banner title beside its own action button.
    ///
    /// The banner draws `HealthBannerPresentation.title`, which is per cause
    /// and per scope, NOT `EmptyStateKind.title` as the empty card does; the
    /// old note here measured the card's wording and had been stale since the
    /// banner got its own copy. `HealthBannerFitTests` measures every reachable
    /// title/button pair against this width, including the 8 pt headroom that
    /// makes a font change fail loudly instead of ellipsizing.
    public static let healthBannerMinimumWidth: CGFloat = 290

    /// The rail draws the banner exactly when rows are present and the cause
    /// says tracking is dead. Shared with `PanelRootView` so the window cannot
    /// be sized for a banner it is not drawing, or draw one it has no room for.
    public static func showsHealthBanner(
        sessionCount: Int, emptyState: EmptyStateKind?,
        otherProvidersDeliverEvidence: Bool = false
    ) -> Bool {
        healthBanner(
            sessionCount: sessionCount,
            emptyState: emptyState,
            otherProvidersDeliverEvidence: otherProvidersDeliverEvidence) != nil
    }

    public static func healthBanner(
        sessionCount: Int, emptyState: EmptyStateKind?,
        otherProvidersDeliverEvidence: Bool = false
    ) -> HealthBannerPresentation? {
        guard sessionCount > 0, let kind = emptyState else { return nil }
        let scope: HealthBannerScope =
            kind == .hooksDisabledGlobally
                && otherProvidersDeliverEvidence
            ? .providerScopedLoss
            : .globalTrackingLoss
        // The cause filter lives in the presentation's own initializer, so a
        // second caller cannot build a banner this one would refuse.
        return HealthBannerPresentation(kind: kind, scope: scope)
    }

    /// Navigation-feedback and return accessories live in their own
    /// non-activating panel below the principal panel. These values size that
    /// accessory and never participate in the principal panel's geometry.
    /// Verified against the real, exhaustively enumerated feedback text (every
    /// `NavigationController.message(for:)` case plus the inline literals) in
    /// `ToastFitTests`.
    public static let toastHeight: CGFloat = 44
    /// Remedy buttons never compress (`.fixedSize()` in
    /// `NavigationFeedbackToastView.remedyButton` — without it, a button
    /// shrunk along with the message read "Erneut ve…", a label nobody could
    /// act on). Only the message may wrap, so the width has to cover the
    /// widest real button pair (305 pt, "In neuem Fenster öffnen" + "Als
    /// gesehen markieren") plus enough for the longest real message to wrap
    /// legibly at two lines. Verified per real message/button combination in
    /// `ToastFitTests`.
    public static let toastMinimumWidth: CGFloat = 540

    /// Soft default width for auto-sized rails (not a hard product max).
    public static let overviewMaxWidth: CGFloat = 560
    /// How many signal slots the width may grow for before the rail scrolls
    /// inside the window.
    public static let overviewMaxVisibleSlots: Int = 12
    /// Absolute floor so the rounded rail never collapses into a scrap. This
    /// is deliberately the header's minimum width: five signal slots fit
    /// below it, and the sixth is the first one that lengthens the rail and
    /// therefore the space between title and trailing controls.
    public static let absoluteMinimumWidth: CGFloat = 154
    /// The hover card has its own fixed width (2026-10-02). It shows one
    /// session, so it does not follow the rail: a rail of one dot is far
    /// narrower than the card's content, and a rail of twelve far wider.
    /// 230 pt outer width, 204 pt content after 13 pt padding (2026-10-09).
    /// Long lines wrap or stack instead of shrinking, and the card stays
    /// narrow enough not to cover the neighbouring dots.
    public static let hoverCardWidth: CGFloat = 230

    /// Emergency narrow-screen fallback: title and close control only. The
    /// ordinary rail uses `headerMinimumWidth`, which is measured for the
    /// title and every control by `PanelHeaderFitTests`.
    static let compactHeaderWidth: CGFloat =
        headerHorizontalPadding + 34 + headerItemSpacing + 15 + headerHorizontalPadding
    public static let headerMinimumWidth: CGFloat = 154

    /// Content floor used when sizing the rail. Height is fixed chrome (the
    /// rail, or the empty state's own box) so the continuous corner radius
    /// cannot be crushed. Width never drops below header + one signal (and
    /// never below `absoluteMinimumWidth`).
    public static func userMinimumSize(
        sessionCount: Int,
        maximumWidth: CGFloat = userMaximumSize.width,
        emptyState: EmptyStateKind? = nil
    ) -> CGSize {
        let signalWidth = width(forVisibleSlots: 1)
        let floorWidth = max(absoluteMinimumWidth, headerMinimumWidth, signalWidth)
        let cap = max(1, maximumWidth)
        return CGSize(
            width: min(floorWidth, cap),
            height: sessionCount > 0 ? height : emptyStateSize(for: emptyState).height)
    }

    /// Upper bound for chrome height (the empty-state card, the tallest box
    /// the rail draws); width is the overview soft cap (content size never
    /// free-grows past that for auto-fit).
    public static var userMaximumSize: CGSize {
        CGSize(width: overviewMaxWidth, height: emptyStateCardHeight)
    }

    /// With sessions, `emptyState` is geometry-neutral: health is drawn in the
    /// accessory banner and cannot move the rail. With none, it picks the box
    /// (`emptyStateSize(for:)`), so the caller must resize when it changes.
    public static func size(
        sessionCount: Int,
        maximumWidth: CGFloat,
        emptyState: EmptyStateKind? = nil
    ) -> CGSize {
        // Content-sized strip: grows with signal count up to the overview cap
        // (and the available screen width), then scrolls inside.
        let cap = min(overviewMaxWidth, max(1, maximumWidth))
        guard sessionCount > 0 else {
            let empty = emptyStateSize(for: emptyState)
            return CGSize(width: min(empty.width, cap), height: empty.height)
        }
        let slots = min(sessionCount, overviewMaxVisibleSlots)
        let idealWidth = max(
            width(forVisibleSlots: slots),
            headerMinimumWidth,
            absoluteMinimumWidth)
        return CGSize(width: min(idealWidth, cap), height: height)
    }

    static func width(forVisibleSlots slots: Int) -> CGFloat {
        horizontalPadding * 2
            + CGFloat(slots) * slotWidth
            + CGFloat(max(0, slots - 1)) * slotSpacing
    }
}

/// Placement contract for the separate, non-activating accessory panel. It trails
/// the principal panel and prefers the space below it; at the screen edge it
/// flips above rather than resizing or covering the principal panel.
public enum PanelAccessoryLayout {
    public static let clearance: CGFloat = 8

    public static func frame(
        principalFrame: CGRect,
        accessorySize: CGSize,
        visibleFrame: CGRect
    ) -> CGRect {
        let minimumX = visibleFrame.minX
        let maximumX = max(minimumX, visibleFrame.maxX - accessorySize.width)
        let trailingX = principalFrame.maxX - accessorySize.width
        let x = min(max(trailingX, minimumX), maximumX)
        let below = principalFrame.minY - clearance - accessorySize.height
        let above = principalFrame.maxY + clearance
        let y: CGFloat
        if below >= visibleFrame.minY {
            y = below
        } else {
            y = min(above, visibleFrame.maxY - accessorySize.height)
        }
        return CGRect(origin: CGPoint(x: x, y: y), size: accessorySize)
    }
}
