import Foundation
import DomainCore

/// One counted signal in the menu-bar summary.
///
/// The status icon stays the neutral glyph. These values feed the spoken
/// summary and the tooltip, not a drawn badge.
public struct StatusBadge: Equatable, Sendable {
    public let role: SignalRole
    public let count: Int
    /// nil means static: reduce motion, or a state that never animates.
    public let pulsePeriod: TimeInterval?
    /// Every session behind this badge rests on aged evidence, so the badge is
    /// drawn dimmer rather than at full strength (STATE-001).
    public let dimmed: Bool
    /// Collapsed remainder when more categories are occupied than fit.
    public let isOverflow: Bool

    public init(
        role: SignalRole, count: Int, pulsePeriod: TimeInterval?,
        dimmed: Bool, isOverflow: Bool = false
    ) {
        self.role = role
        self.count = count
        self.pulsePeriod = pulsePeriod
        self.dimmed = dimmed
        self.isOverflow = isOverflow
    }
}

/// Menu-bar content.
///
/// The icon is the constant session-monitor glyph, orange only when tracking
/// is dead. `badges` is the counted summary behind `accessibleLabel` and the
/// tooltip. Colour stays in the panel.
public struct StatusItemModel: Equatable {
    public let badges: [StatusBadge]
    public let accessibleLabel: String
    /// The tracker cannot see anything right now (dead hook chain, unusable
    /// state store). The icon stays neutral about individual sessions, as the
    /// product promises, but it must be able to say that it is blind: a broken
    /// install is a statement about the app, not about a session, and the menu
    /// bar is the only surface that is always on screen.
    public let trackingIsDead: Bool

    /// True when there is nothing to count; the controller then shows a
    /// persistent neutral glyph so the item stays visible and clickable.
    public var showsPlaceholderGlyph: Bool { badges.isEmpty }

    public init(
        badges: [StatusBadge],
        accessibleLabel: String,
        trackingIsDead: Bool = false
    ) {
        self.badges = badges
        self.accessibleLabel = accessibleLabel
        self.trackingIsDead = trackingIsDead
    }

    /// Same content, re-stamped with a health verdict computed elsewhere.
    public func markingTrackingDead(_ dead: Bool) -> StatusItemModel {
        StatusItemModel(
            badges: badges,
            accessibleLabel: dead ? "\(accessibleLabel), Tracking gestört" : accessibleLabel,
            trackingIsDead: dead)
    }
}

public enum StatusItemProjection {

    /// Most urgent first, so a crowded menu bar drops the least important.
    ///
    /// `inactive` sits last: nothing is wrong and nothing is wanted, it is the
    /// first thing a crowded menu bar should drop. It is counted rather than
    /// omitted so the menu bar never claims "Keine aktiven Sessions" while the
    /// panel is showing rows, which is what an omission produced.
    ///
    /// `backgroundActive` ranks right after `working`: delegated work is still
    /// work in progress, but nothing there blocks or awaits the user.
    public static let severityOrder: [SignalRole] = [
        .needsInput, .error, .working, .backgroundActive, .finished, .uncertain,
        .inactive,
    ]

    public static func make(
        _ sessions: [EffectiveSession],
        now: Date,
        reduceMotion: Bool = false,
        maxBadges: Int = 3,
        policy: ProjectionPolicy = ProjectionPolicy()
    ) -> StatusItemModel {
        var counts: [SignalRole: Int] = [:]
        var aged: [SignalRole: Int] = [:]
        var completionUnverified = 0

        // Badge counts the rows the panel presents: shouldPresent is the same
        // filter PanelViewModel uses via visibleSorted, and carriesSignal is
        // the same product predicate. That resolves the previous asymmetry
        // where the badge dropped a session the instant lifecycle flipped
        // stale while the panel kept it up to 30 min. Never-used idle carries
        // no role, but SignalVisibility already hides it; prompted idle counts
        // as finished, matching the panel row. An aged finish keeps its own
        // counted role, so the menu bar cannot report "Keine aktiven
        // Sessions" while the panel is showing rows.
        for session in sessions
        where SessionSort.shouldPresent(session, now: now, policy: policy)
            && SignalVisibility.carriesSignal(session)
        {
            guard let role = role(for: session, now: now, policy: policy) else { continue }
            counts[role, default: 0] += 1
            if session.confidence != .exact { aged[role, default: 0] += 1 }
            // Same predicate and guard order as the panel row's qualifier.
            if role != .uncertain,
                SessionSort.isBackgroundCompletionUnverified(session, now: now, policy: policy)
            {
                completionUnverified += 1
            }
        }

        let occupied = severityOrder.filter { (counts[$0] ?? 0) > 0 }
        var badges: [StatusBadge] = []
        for role in occupied.prefix(maxBadges) {
            let count = counts[role] ?? 0
            badges.append(
                StatusBadge(
                    role: role, count: count,
                    pulsePeriod: reduceMotion
                        ? nil
                        : BeaconStyleFactory.style(for: state(for: role)).pulse?.period,
                    dimmed: aged[role] == count))
        }
        let remainder = occupied.dropFirst(maxBadges)
        if !remainder.isEmpty {
            badges.append(
                StatusBadge(
                    role: .idle, count: remainder.reduce(0) { $0 + (counts[$1] ?? 0) },
                    pulsePeriod: nil, dimmed: false, isOverflow: true))
        }

        var accessibleLabel = label(counts: counts, aged: aged)
        // "1 fertig" alone would claim whole-session completion for a
        // session whose observed background work nothing verified.
        if completionUnverified > 0 {
            accessibleLabel +=
                ", \(completionUnverified) "
                + ActivityLabel.backgroundCompletionUnverified
        }
        return StatusItemModel(badges: badges, accessibleLabel: accessibleLabel)
    }

    // MARK: Helpers

    private static func role(
        for session: EffectiveSession,
        now: Date,
        policy: ProjectionPolicy
    ) -> SignalRole? {
        // Mirror PanelViewModel.signalState, guard order included: stale or
        // unknown confidence is always "unklar", never a confident activity
        // colour, and the age check sits below it for the same reason.
        if session.lifecycle == .stale || session.confidence == .unknown {
            return .uncertain
        }
        // Fresh background evidence beats the age statement, matching
        // PanelViewModel.signalState by construction.
        if SessionSort.isBackgroundActive(session, now: now, policy: policy) {
            return .backgroundActive
        }
        // An aged finish is still a session the user has open, so it keeps a
        // counted role of its own rather than dropping out of the menu bar.
        if SessionSort.isInactive(session, now: now, policy: policy) { return .inactive }
        switch session.activity {
        case .working: return .working
        case .needsInput: return .needsInput
        case .turnFinished: return .finished
        case .error: return .error
        case .idle:
            return SessionSort.presentsFinishedTurn(session) ? .finished : nil
        // The panel shows such a row as "unklar"; the menu bar must count
        // it too, or it could say "Keine aktiven Sessions" beside it.
        case .unknown: return .uncertain
        }
    }

    public static func state(for role: SignalRole) -> SessionSignalState {
        switch role {
        case .working: return .working
        case .needsInput: return .needsInput
        case .finished: return .finished
        case .error: return .error
        case .uncertain: return .uncertain
        case .inactive: return .inactive
        case .backgroundActive: return .backgroundActive
        default: return .idle
        }
    }

    static func word(for role: SignalRole) -> String {
        switch role {
        case .working: return "arbeiten"
        case .needsInput: return "braucht Eingabe"
        case .finished: return "fertig"
        case .error: return "Fehler"
        case .uncertain: return "Status unklar"
        case .inactive: return "inaktiv"
        case .backgroundActive: return "Hintergrundarbeit"
        default: return "weitere"
        }
    }

    private static func label(counts: [SignalRole: Int], aged: [SignalRole: Int]) -> String {
        let parts = severityOrder.compactMap { role -> String? in
            guard let count = counts[role], count > 0 else { return nil }
            return "\(count) \(word(for: role))"
        }
        guard !parts.isEmpty else { return "Keine aktiven Sessions" }
        let uncertain = severityOrder.contains { role in
            let count = counts[role] ?? 0
            return count > 0 && aged[role] == count && role != .uncertain
        }
        return parts.joined(separator: ", ") + (uncertain ? ", Status unklar" : "")
    }
}
