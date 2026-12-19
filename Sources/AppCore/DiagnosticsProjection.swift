import Foundation
import DomainCore
import InstallerKit
import Persistence
import UIModel

/// Builds the diagnostics window's sections from live app state.
///
/// A pure function of plain values, not a method that reaches into `AppModel`
/// — the same reasoning `SessionBoardProjection` already established for the
/// board: a render harness can only photograph a view whose input it can hand
/// -build, and a formatting bug is only unit-testable if reaching it does not
/// require constructing a live model, a socket and a run loop first.
///
/// Moved out of `DiagnosticsView` verbatim where the logic is concerned: this
/// is the same eight helper functions the view used to carry, now returning
/// structured rows instead of building `Text` views directly.
public enum DiagnosticsProjection {
    public static func sections(
        diagnostics: DiagnosticsModel,
        fusion: FusionDiagnostics,
        navigationOutcomes: NavigationOutcomeSummary,
        rolloutMode: FusionRolloutMode,
        shadow: ShadowFusionDiagnostics,
        telemetry: TelemetryDiagnostics,
        providerIntegrations: [ProviderIntegrationResult],
        health: HealthSnapshot?,
        axHostLines: [HostStatusLine],
        now: Date
    ) -> [DiagnosticsSection] {
        [
            DiagnosticsSection(
                id: "server", title: "Server & Produkt",
                rows: diagnostics.displayLines(now: now).map(DiagnosticsRow.init)),
            DiagnosticsSection(
                id: "fusion", title: "Fusion & Shadow",
                rows: fusionRows(
                    fusion: fusion, navigationOutcomes: navigationOutcomes,
                    rolloutMode: rolloutMode, shadow: shadow, telemetry: telemetry)),
            DiagnosticsSection(
                id: "sensors", title: "Sensoren",
                rows: sensorSectionRows(providerIntegrations, now: now)),
            DiagnosticsSection(
                id: "health", title: "Gesundheit",
                rows: health.map { $0.displayLines().map(DiagnosticsRow.init) } ?? [],
                emptyNotice: health == nil ? "Noch nicht geprüft." : nil),
            DiagnosticsSection(
                id: "windows", title: "Fensterintegration",
                rows: axHostLines.map { DiagnosticsRow(label: $0.label, value: $0.value) },
                emptyNotice: axHostLines.isEmpty
                    ? "Keine Hosts erkannt oder Bedienungshilfen nicht erteilt." : nil),
        ]
    }

    static func visibilitySection(_ counts: [String: [String: Int]]) -> DiagnosticsSection {
        let rows = counts.keys.sorted().flatMap { provider -> [DiagnosticsRow] in
            let name = AIProviderCatalog.descriptor(for: provider)?.displayName ?? "Weitere"
            let reasons = counts[provider] ?? [:]
            return reasons.keys.sorted {
                (visibilityLabel($0).order, $0) < (visibilityLabel($1).order, $1)
            }.compactMap { reason in
                guard let count = reasons[reason] else { return nil }
                return DiagnosticsRow(label: "\(name) · \(visibilityLabel(reason).title)", value: String(count))
            }
        }
        return DiagnosticsSection(
            id: "visibility", title: "Sitzungen im Panel", rows: rows,
            emptyNotice: rows.isEmpty ? "Keine Sitzungen erfasst." : nil)
    }

    private static func visibilityLabel(_ reason: String) -> (order: Int, title: String) {
        switch reason {
        case "visible": return (0, "Sichtbar")
        case "unusedPrompt": return (1, "Ohne Eingabe")
        default: break
        }
        guard let hidden = SessionSort.HiddenReason(rawValue: reason) else {
            return (8, "Weiterer Grund")
        }
        switch hidden {
        case .confirmedProcessLoss: return (2, "Prozess beendet")
        case .processMissing: return (3, "Prozess fehlt")
        case .finishedTimeout: return (4, "Antwort abgeschlossen")
        case .unverifiable: return (5, "Nicht prüfbar")
        case .expired: return (6, "Signal veraltet")
        case .closed: return (7, "Geschlossen")
        }
    }

    private static func fusionRows(
        fusion: FusionDiagnostics,
        navigationOutcomes: NavigationOutcomeSummary,
        rolloutMode: FusionRolloutMode,
        shadow: ShadowFusionDiagnostics,
        telemetry: TelemetryDiagnostics
    ) -> [DiagnosticsRow] {
        [
            DiagnosticsRow(
                label: "Fusionskonflikte",
                value: fusion.activeConflicts == 0
                    ? "keine (\(fusion.suppressedOverrides) Legacy-Overrides unterdrückt)"
                    : "\(fusion.activeConflicts) aktiv"),
            DiagnosticsRow(label: "Statussensoren", value: "\(fusion.observedSensors) beobachtet"),
            DiagnosticsRow(label: "Fenstersprung", value: navigationText(navigationOutcomes)),
            DiagnosticsRow(label: "Fusionsmodus", value: fusionModeText(rolloutMode)),
            DiagnosticsRow(
                label: "Shadow-Vergleich",
                value: "\(shadow.comparedSessions) verglichen · "
                    + "\(shadow.activityDifferences) Status, "
                    + "\(shadow.lifecycleDifferences) Lebenszyklus, "
                    + "\(shadow.conflictDifferences) Konflikt, "
                    + "\(shadow.confidenceDifferences) Vertrauen"),
            DiagnosticsRow(
                label: "Status-Frische",
                value: fusion.decayedStatuses == 0
                    ? "aktuell" : "\(fusion.decayedStatuses) Session(s) veraltet"),
            DiagnosticsRow(
                label: "OTLP-Empfänger",
                value: "\(telemetry.acceptedEvents) Ereignisse · "
                    + "\(telemetry.rejectedRequests) verworfen · "
                    + "\(telemetry.parserErrors) Parserfehler"
                    + (telemetry.droppedCapacity > 0
                        ? " · \(telemetry.droppedCapacity) über Kapazität" : "")
                    + (telemetry.lastError.map { " · \($0)" } ?? "")),
        ]
    }

    private static func sensorSectionRows(
        _ providerIntegrations: [ProviderIntegrationResult],
        now: Date
    ) -> [DiagnosticsRow] {
        var rows = providerIntegrations.flatMap { sensorRows($0, now: now) }
        let present = Set(providerIntegrations.map(\.provider))
        for descriptor in AIProviderCatalog.all where !present.contains(descriptor.id) {
            rows.append(
                DiagnosticsRow(
                    label: "Sensor \(descriptor.id)",
                    value: catalogFallbackDetail(descriptor.channels)))
        }
        return rows
    }

    private static func catalogFallbackDetail(_ channels: ProviderChannels) -> String {
        if channels.localSource == .declared {
            return "nicht verbunden · kein messbares Dateilayout"
        }
        if !channels.autoInstaller {
            return "nicht verbunden · kein Auto-Installer"
        }
        return "nicht verbunden"
    }

    private static func sensorRows(_ integration: ProviderIntegrationResult, now: Date) -> [DiagnosticsRow] {
        var rows = [
            DiagnosticsRow(
                label: "Sensor \(integration.provider)", value: providerDetail(integration, now: now))
        ]
        rows += integration.channels.map { channel in
            DiagnosticsRow(
                label: channel.channel.rawValue, value: channelDetail(channel, now: now), indented: true)
        }
        return rows
    }

    /// Jump attempts, so a failure is diagnosable after the fact instead of
    /// vanishing with the four-second toast.
    private static func navigationText(_ summary: NavigationOutcomeSummary) -> String {
        guard summary.attempts > 0 else { return "noch kein Versuch" }
        var parts = [
            "\(summary.verified)/\(summary.attempts) verifiziert"
        ]
        if let median = summary.medianLatencyMillis {
            parts.append("\(median) ms median")
        }
        let dominant = summary.byFailureClass
            .sorted { ($0.value, $0.key.rawValue) > ($1.value, $1.key.rawValue) }
            .first
        if let dominant {
            parts.append("häufigste Ursache: \(failureText(dominant.key)) (\(dominant.value)x)")
        }
        return parts.joined(separator: " · ")
    }

    private static func failureText(_ value: NavigationFailureClass) -> String {
        switch value {
        case .noFailure: return "keine"
        case .ambiguous: return "mehrdeutig"
        case .unbound: return "nicht zugeordnet"
        case .staleBinding: return "veraltete Bindung"
        case .notFresh: return "Zuordnung zu alt"
        case .noResolution: return "keine Auflösung"
        case .accessibilityDenied: return "Bedienungshilfen fehlen"
        case .screenRecordingDenied: return "Fenstertitel nicht freigegeben"
        case .automationDenied: return "Terminal-Steuerung nicht freigegeben"
        case .adapterMissing: return "kein Sprungweg"
        case .lookupTooSlow: return "Abfrage zu langsam"
        case .appGone: return "App beendet"
        case .raiseFailed: return "Aktivierung abgelehnt"
        case .wrongAppInFront: return "falsche App vorn"
        case .wrongWindowInFront: return "falsches Fenster vorn"
        case .verificationTimedOut: return "Verifikation zu langsam"
        case .unverifiable: return "nicht bestätigbar (Host gibt kein Fenster preis)"
        case .channelUnavailable: return "Kanal nicht verfügbar"
        }
    }

    /// Which projection the panel is actually showing. In shadow mode the V3
    /// fusion runs but stays invisible, and without this line nobody can tell.
    private static func fusionModeText(_ mode: FusionRolloutMode) -> String {
        switch mode {
        case .legacy: return "legacy · Anzeige: Legacy-Projektion"
        case .shadow: return "shadow · Anzeige: Legacy-Projektion, V3 wird verglichen"
        case .fusion: return "fusion · Anzeige: V3-Sensorfusion"
        }
    }

    private static func providerDetail(_ value: ProviderIntegrationResult, now: Date) -> String {
        var parts = [
            value.detectedVersion ?? "Version nicht erkannt",
            value.state.rawValue,
        ]
        if value.reason != .none { parts.append(value.reason.rawValue) }
        if !value.capabilities.isEmpty {
            parts.append(value.capabilities.joined(separator: ", "))
        }
        parts.append("\(value.observedSensors) Evidenzen")
        if let last = value.lastSuccessfulObservation {
            parts.append("zuletzt vor \(Int(max(0, now.timeIntervalSince(last)))) s")
        }
        return parts.joined(separator: " · ")
    }

    private static func channelDetail(_ value: ProviderChannelHealth, now: Date) -> String {
        var parts = [value.state.rawValue]
        if value.reason != .none { parts.append(value.reason.rawValue) }
        parts.append("\(value.evidenceCount) Evidenzen")
        if let last = value.lastObservedAt {
            parts.append("zuletzt vor \(Int(max(0, now.timeIntervalSince(last)))) s")
        }
        if let remedy = channelRemedy(value), value.state != .observed {
            parts.append(remedy)
        }
        return parts.joined(separator: " · ")
    }

    private static func channelRemedy(_ value: ProviderChannelHealth) -> String? {
        switch (value.channel, value.state, value.reason) {
        case (.hooks, .configuredUnverified, _):
            return "Codex-Vertrauen bestätigen und Testlauf starten"
        case (.hooks, .missing, _):
            return "Wird automatisch eingerichtet; sonst AISM neu starten"
        case (.hooks, .blocked, .managedPolicy):
            return "[features] hooks prüfen"
        case (.otel, .missing, .receiverUnavailable):
            return "AISM mit lokalem OTLP-Empfänger starten"
        case (.otel, .blocked, .configurationConflict):
            return "fremden OTel-Exporter beibehalten oder bewusst entfernen"
        case (.controlledRuntime, .unavailable, _):
            return "für exakte Requests über aism launch starten"
        case (.localRecovery, .missing, _):
            return "noch keine lokale Codex-Session erkannt"
        case (.processLiveness, .unavailable, _):
            return "lsof ist nicht verfügbar"
        case (.hooks, .degraded, .unsafePermissions), (.otel, .degraded, .unsafePermissions):
            return "Rechte von ~/.codex auf den eigenen Nutzer beschränken"
        case (.hooks, .blocked, .unsafePermissions), (.otel, .blocked, .unsafePermissions):
            return "Link auf eine eigene Datei richten"
        default:
            return nil
        }
    }
}

private extension DiagnosticsRow {
    init(_ pair: (label: String, value: String)) {
        self.init(label: pair.label, value: pair.value)
    }
}
