import Foundation

/// UIModel mirrors of cross-module health facts. AppCore maps
/// InstallerKit/Persistence types onto these so UIModel keeps its single
/// DomainCore dependency (same pattern as DiagnosticsInputs -> DiagnosticsModel).
public enum HookHealth: Equatable, Sendable {
    case complete, incomplete, disabledGlobally, unreadable
}

public enum IntegrationHealth: Equatable, Sendable {
    case ok, pointsElsewhere, notInstalled
    /// The installed command is ours but its executable is gone or not
    /// runnable: hooks fire and fail silently. Treated as at least as severe
    /// as `pointsElsewhere` everywhere.
    case brokenTarget
}

public enum PersistenceHealthLevel: Equatable, Sendable {
    case healthy, degraded, unavailable
}

/// Why the panel would otherwise be empty, most severe cause first.
public enum EmptyStateKind: Equatable, Sendable {
    case noSessions
    /// Persistence recovered safely in this launch. This is informational,
    /// not an outage, but must remain visible until the next launch so a
    /// quarantined state file never looks like an ordinary empty workspace.
    case stateRecovered
    case hooksMissing
    case hooksDisabledGlobally
    /// The client's hook command points at a relay that is not this
    /// installation's: exact events go to another bundle or install.
    case integrationPointsElsewhere
    /// The installed command is ours but its executable is missing or not
    /// runnable, so hooks fire and fail silently.
    case integrationBrokenTarget
    case hostDegraded

    public static let all: [EmptyStateKind] = [
        .noSessions, .stateRecovered, .hooksMissing, .hooksDisabledGlobally,
        .integrationPointsElsewhere, .integrationBrokenTarget, .hostDegraded,
    ]

    public var title: String {
        switch self {
        case .noSessions: return "Keine Sessions"
        case .stateRecovered: return "Zustand wiederhergestellt"
        case .hooksMissing: return "Statusquelle nicht verbunden"
        case .hooksDisabledGlobally: return "Hooks sind deaktiviert"
        case .integrationPointsElsewhere: return "Statusquelle veraltet"
        case .integrationBrokenTarget: return "Statusanbindung defekt"
        case .hostDegraded: return "Zustand nicht verfügbar"
        }
    }

    /// At most two lines: the empty rail is narrow rather than wide, so the
    /// fit tests measure each message against a two-line budget. The text says
    /// what the consequence is; the title names the state and the button names
    /// the fix, so repeating either of them wastes the little room there is.
    public var detail: String {
        switch self {
        case .noSessions: return "Neue KI-Sessions erscheinen hier automatisch."
        case .stateRecovered: return "Daten sicher bereinigt."
        case .hooksMissing: return "Freigaben und Fehler fehlen."
        case .hooksDisabledGlobally: return "Der Client meldet nichts."
        case .integrationPointsElsewhere, .integrationBrokenTarget:
            return "Exakte Statusmeldungen fehlen."
        case .hostDegraded: return "Speichern schlägt fehl."
        }
    }

    /// Whether the panel draws `detail` under the title.
    ///
    /// False only where the title already says everything the state knows:
    /// "Keine Sessions" needs no sentence explaining that sessions will show
    /// up here. Every state that reports a *problem* keeps its detail, because
    /// there the second line is the diagnosis, not decoration — dropping it
    /// would trade a smaller panel for a user who cannot tell why nothing is
    /// arriving.
    public var showsDetail: Bool {
        switch self {
        case .noSessions: return false
        case .stateRecovered, .hooksMissing, .hooksDisabledGlobally,
            .integrationPointsElsewhere, .integrationBrokenTarget, .hostDegraded:
            return true
        }
    }

    /// The state has nothing to show beyond its title: no detail line and no
    /// action. The rail draws such a state in its dot row at the populated
    /// rail's size (`HorizontalPanelLayout.emptyStateSize`); every other
    /// state keeps the taller card so its diagnosis and button have room.
    public var isTitleOnly: Bool {
        !showsDetail && actionTitle == nil
    }

    /// Label of the action button, nil when the state offers none.
    ///
    /// No state offers a diagnose tool (operator decision 2026-10-01).
    /// Integration faults offer none either: the app
    /// repairs them itself before every health read, so one that is still on
    /// screen is one automatic repair could not fix, and a button promising
    /// otherwise was a dead end. The notice stays because hiding a dead
    /// tracker would present stale rows as live.
    public var actionTitle: String? {
        switch self {
        case .noSessions, .integrationPointsElsewhere, .integrationBrokenTarget,
            .stateRecovered, .hostDegraded:
            return nil
        case .hooksMissing, .hooksDisabledGlobally: return "Einstellungen"
        }
    }

    /// The tracker is not seeing anything, as opposed to there being nothing to
    /// see. Only these causes are worth interrupting a populated list for.
    ///
    /// The distinction is the whole point of the state: transcript tailing
    /// keeps filling the rail while the hook chain is dead, so without this a
    /// broken install and a healthy idle one look identical.
    public var indicatesDeadTracking: Bool {
        switch self {
        case .hostDegraded, .hooksDisabledGlobally,
            .integrationPointsElsewhere, .integrationBrokenTarget:
            return true
        case .stateRecovered, .hooksMissing, .noSessions: return false
        }
    }

    /// Beacon style for empty-state cards. An empty list is not a finished
    /// session, so it uses the neutral grey dot rather than the ready green.
    /// Problem causes use the same grey; the title says which is which.
    public var beaconSignalState: SessionSignalState {
        switch self {
        case .noSessions: return .uncertain
        case .stateRecovered, .hooksMissing, .hooksDisabledGlobally,
            .integrationPointsElsewhere, .integrationBrokenTarget, .hostDegraded:
            return .uncertain
        }
    }
}

public enum EmptyStateProjection {
    /// Selects a health cause or neutral recovery notice for the panel. Dead-tracking causes
    /// (`hostDegraded`, `hooksDisabledGlobally`, `integrationBroken`) surface
    /// regardless of visible rows, because SessionSourceKit's transcript
    /// tailing can keep filling the list while the hook chain is dead.
    /// Merely-partial signals (`incomplete` hooks, `notInstalled`) stay quiet
    /// while rows are visible so a healthy-looking session list is not
    /// interrupted by incomplete-setup noise. Priority among dead causes:
    /// hostDegraded > hooksDisabledGlobally > integrationBroken > recovery;
    /// among empty lists the tail is recovery > hooksMissing > noSessions.
    ///
    /// There is no "everything is done" state any more: a finished session is
    /// never hidden, so an empty list now means the list is genuinely empty.
    public static func emptyState(
        visibleSessionCount: Int,
        hooks: HookHealth,
        integration: IntegrationHealth,
        persistence: PersistenceHealthLevel,
        recovery: Bool = false
    ) -> EmptyStateKind? {
        if persistence != .healthy { return .hostDegraded }
        if hooks == .disabledGlobally { return .hooksDisabledGlobally }
        if integration == .pointsElsewhere { return .integrationPointsElsewhere }
        if integration == .brokenTarget { return .integrationBrokenTarget }
        if recovery { return .stateRecovered }
        guard visibleSessionCount == 0 else { return nil }
        // A broken setup still outranks this: not seeing anything is worse
        // news than having nothing left to do.
        if hooks != .complete || integration == .notInstalled { return .hooksMissing }
        return .noSessions
    }
}
