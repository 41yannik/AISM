import Foundation

/// Observable state of the SMAppService login item, mirrored here so
/// HealthSnapshot can carry it without a module cycle. AppCore's
/// LoginItemControlling adapter produces these values.
public enum LoginStartState: Equatable, Sendable {
    case enabled
    case disabled
    case requiresApproval
    case notSupported
}

/// On-demand aggregate for the diagnostics window's health section. Built by
/// AppModel.refreshHealth from filesystem-backed sources, deliberately NOT on
/// the 1 s panel timer.
/// UIModel mirror of one automatic integration repair. AppCore maps
/// Persistence's `IntegrationRepairRecord` onto this so UIModel keeps its
/// single DomainCore dependency.
public struct RepairNotice: Equatable, Sendable {
    public var at: Date
    public var repaired: Bool
    public var reason: String?
    public var backupFileName: String?

    public init(at: Date, repaired: Bool, reason: String?, backupFileName: String?) {
        self.at = at
        self.repaired = repaired
        self.reason = reason
        self.backupFileName = backupFileName
    }
}

public struct HealthSnapshot: Equatable, Sendable {
    public var persistence: PersistenceHealthLevel
    public var persistenceDetail: String?
    public var hooks: HookHealth
    public var missingHookEvents: [String]
    public var integration: IntegrationHealth
    public var installedRelayPath: String?
    public var loginStart: LoginStartState
    /// Last unattended repair of settings.json, so a write the app made to a
    /// file it does not own is always visible to the user.
    public var lastRepair: RepairNotice?
    /// Set when the state file had to be quarantined. Recovery used to be
    /// folded into persistenceDetail, where a suspected data loss looked like
    /// a generic degradation (OBS-002).
    public var recovery: String?

    public init(
        persistence: PersistenceHealthLevel, persistenceDetail: String?,
        hooks: HookHealth, missingHookEvents: [String],
        integration: IntegrationHealth, installedRelayPath: String?,
        loginStart: LoginStartState,
        lastRepair: RepairNotice? = nil,
        recovery: String? = nil
    ) {
        self.persistence = persistence
        self.persistenceDetail = persistenceDetail
        self.hooks = hooks
        self.missingHookEvents = missingHookEvents
        self.integration = integration
        self.installedRelayPath = installedRelayPath
        self.loginStart = loginStart
        self.lastRepair = lastRepair
        self.recovery = recovery
    }

    public func displayLines(now: Date = Date()) -> [(label: String, value: String)] {
        var lines: [(label: String, value: String)] = [
            ("Persistenz", persistenceText),
            ("Hooks", hooksText),
            ("Integration", integrationText),
            ("Start bei Anmeldung", loginStartText),
        ]
        if let repairText = repairText(now: now) {
            lines.append(("Automatische Reparatur", repairText))
        }
        if let recovery {
            lines.append(("Wiederherstellung", Self.recoveryText(recovery)))
        }
        return lines
    }

    private func repairText(now: Date) -> String? {
        guard let lastRepair else { return nil }
        let age = DurationFormatter.string(since: lastRepair.at, now: now)
        guard lastRepair.repaired else {
            return "nicht möglich (\(lastRepair.reason ?? "unbekannt")), vor \(age)"
        }
        guard let backup = lastRepair.backupFileName else { return "vor \(age)" }
        return "vor \(age) (Backup: \(backup))"
    }

    static func recoveryText(_ reason: String) -> String {
        switch reason {
        case "corruptStateQuarantined":
            return "Beschädigte Zustandsdatei in Quarantäne, leer neu gestartet"
        case "unreadableStateQuarantined":
            return "Unlesbare Zustandsdatei in Quarantäne, leer neu gestartet"
        case "newerSchemaQuarantined":
            // Not damage, and nothing is lost: the file a newer AISM wrote
            // lies unchanged next to state.json. Saying "Quarantäne" alone
            // read like corruption and left the empty session list unexplained.
            return "Zustandsdatei stammt von einer neueren AISM-Version und wurde unverändert "
                + "als state.newer-schema-….json neben state.json aufbewahrt; "
                + "diese Version startet ohne die bisherigen Sessions"
        case "invalidSessionsDropped":
            return "Einzelne ungültige Sessions entfernt, übrige Sessions erhalten; Sicherung angelegt"
        case "sessionCapExceeded":
            return "Älteste beendete oder veraltete Sessions entfernt (Obergrenze 2048), übrige Sessions erhalten; Sicherung angelegt"
        case "invalidSessionsDroppedAndSessionCapExceeded":
            return
                "Einzelne ungültige Sessions entfernt und älteste beendete oder veraltete Sessions entfernt (Obergrenze 2048), übrige Sessions erhalten; Sicherung angelegt"
        default:
            return reason
        }
    }

    private var persistenceText: String {
        switch persistence {
        case .healthy: return "in Ordnung"
        case .degraded: return "eingeschränkt (\(persistenceDetail ?? "unbekannt"))"
        case .unavailable: return "nicht verfügbar (\(persistenceDetail ?? "unbekannt"))"
        }
    }

    private var hooksText: String {
        switch hooks {
        case .complete: return "vollständig"
        case .incomplete:
            let missing = missingHookEvents.joined(separator: ", ")
            return missing.isEmpty ? "unvollständig" : "unvollständig (fehlend: \(missing))"
        case .disabledGlobally: return "global deaktiviert"
        case .unreadable: return "nicht lesbar"
        }
    }

    private var integrationText: String {
        switch integration {
        case .ok: return "in Ordnung"
        case .pointsElsewhere:
            return "zeigt auf anderen Pfad: \(installedRelayPath ?? "unbekannt")"
        case .brokenTarget:
            return "Zielprogramm fehlt oder ist nicht ausführbar: \(installedRelayPath ?? "unbekannt")"
        case .notInstalled: return "nicht installiert"
        }
    }

    private var loginStartText: String {
        switch loginStart {
        case .enabled: return "aktiv"
        case .disabled: return "aus"
        case .requiresApproval: return "wartet auf Genehmigung in den Systemeinstellungen"
        case .notSupported: return "nicht verfügbar (kein signiertes App-Bundle)"
        }
    }
}
