import XCTest
import DomainCore
import Persistence
import InstallerKit
import UIModel
@testable import AppCore

/// `DiagnosticsProjection` used to be eight helper methods on `DiagnosticsView`
/// itself, reachable only by constructing a live `AppModel` — a session store,
/// a socket, a run loop. Moved out as a pure function so the formatting is
/// testable on its own, and the render harness can hand it a fixture instead
/// of a live model.
final class DiagnosticsProjectionTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_754_000_000)

    private func diagnostics() -> DiagnosticsModel {
        DiagnosticsModel(
            accessibilityTrusted: true, hooksInstalled: true, socketPath: "/tmp/s.sock",
            listening: true, acceptedEvents: 1, droppedEvents: 0, lastEventAt: now,
            lastSocketError: nil, hotkeyStatus: .registered)
    }

    private func sections(
        fusion: FusionDiagnostics = FusionDiagnostics(
            suppressedOverrides: 0, decayedStatuses: 0, expiredBindings: 0),
        navigationOutcomes: NavigationOutcomeSummary = NavigationOutcomeSummary(records: []),
        rolloutMode: FusionRolloutMode = .shadow,
        shadow: ShadowFusionDiagnostics = ShadowFusionDiagnostics(),
        telemetry: TelemetryDiagnostics = TelemetryDiagnostics(),
        providerIntegrations: [ProviderIntegrationResult] = [],
        health: HealthSnapshot? = nil,
        axHostLines: [HostStatusLine] = []
    ) -> [DiagnosticsSection] {
        DiagnosticsProjection.sections(
            diagnostics: diagnostics(), fusion: fusion, navigationOutcomes: navigationOutcomes,
            rolloutMode: rolloutMode, shadow: shadow, telemetry: telemetry,
            providerIntegrations: providerIntegrations, health: health, axHostLines: axHostLines,
            now: now)
    }

    // MARK: Structure

    func testFiveSectionsInAFixedOrder() {
        let ids = sections().map(\.id)
        XCTAssertEqual(ids, ["server", "fusion", "sensors", "health", "windows"])
    }

    func testVisibilitySectionIncludesAllReasonsInDeterministicOrder() {
        let counts = [
            "codex": [
                "visible": 1, "unusedPrompt": 2, "confirmedProcessLoss": 3,
                "processMissing": 4, "finishedTimeout": 5, "unverifiable": 6,
                "expired": 7, "closed": 8, "futureReason": 9,
            ]
        ]
        let section = DiagnosticsProjection.visibilitySection(counts)
        XCTAssertEqual(section.rows.map(\.value), (1...9).map(String.init))
        XCTAssertEqual(section.rows.last?.label, "Codex · Weiterer Grund")
        XCTAssertFalse(section.rows.contains { $0.label.contains("futureReason") })
    }

    func testServerSectionDelegatesToDiagnosticsModel() {
        let expected = diagnostics().displayLines(now: now)
        let rows = sections().first { $0.id == "server" }!.rows
        XCTAssertEqual(rows.map(\.label), expected.map(\.label))
        XCTAssertEqual(rows.map(\.value), expected.map(\.value))
        XCTAssertTrue(rows.allSatisfy { !$0.indented })
    }

    // MARK: Fusion & Shadow

    /// OTLP connections refused for capacity are named only when there were
    /// any, so the usual row reads as before.
    func testOTLPRowNamesConnectionsDroppedForCapacity() {
        func value(_ telemetry: TelemetryDiagnostics) -> String? {
            sections(telemetry: telemetry).flatMap(\.rows)
                .first { $0.label == "OTLP-Empfänger" }?.value
        }
        XCTAssertEqual(
            value(TelemetryDiagnostics(acceptedEvents: 2)),
            "2 Ereignisse · 0 verworfen · 0 Parserfehler")
        XCTAssertEqual(
            value(TelemetryDiagnostics(acceptedEvents: 2, droppedCapacity: 3)),
            "2 Ereignisse · 0 verworfen · 0 Parserfehler · 3 über Kapazität")
    }

    func testFusionConflictsReportsCountOrSuppressedOverrides() {
        func value(_ fusion: FusionDiagnostics) -> String {
            sections(fusion: fusion).first { $0.id == "fusion" }!
                .rows.first { $0.label == "Fusionskonflikte" }!.value
        }
        XCTAssertEqual(
            value(
                FusionDiagnostics(
                    suppressedOverrides: 3, decayedStatuses: 0, expiredBindings: 0, activeConflicts: 0)),
            "keine (3 Legacy-Overrides unterdrückt)")
        XCTAssertEqual(
            value(
                FusionDiagnostics(
                    suppressedOverrides: 0, decayedStatuses: 0, expiredBindings: 0, activeConflicts: 2)),
            "2 aktiv")
    }

    func testNavigationTextWithNoAttempts() {
        let value = sections().first { $0.id == "fusion" }!
            .rows.first { $0.label == "Fenstersprung" }!.value
        XCTAssertEqual(value, "noch kein Versuch")
    }

    /// The dominant failure class breaks ties on `rawValue` so the line is
    /// deterministic across runs, not "whichever key iteration happened to
    /// visit first" — a dictionary is unordered.
    func testNavigationTextNamesTheDominantFailureAndMedianLatency() {
        let records = [
            NavigationOutcomeRecord(
                at: now, host: "apple-terminal", channel: "accessibility", outcome: .verified,
                latencyMillis: 100),
            NavigationOutcomeRecord(
                at: now, host: "apple-terminal", channel: "accessibility", outcome: .failed,
                failureClass: .appGone, latencyMillis: 300),
            NavigationOutcomeRecord(
                at: now, host: "apple-terminal", channel: "accessibility", outcome: .failed,
                failureClass: .appGone, latencyMillis: 200),
        ]
        let value = sections(navigationOutcomes: NavigationOutcomeSummary(records: records))
            .first { $0.id == "fusion" }!.rows.first { $0.label == "Fenstersprung" }!.value
        XCTAssertEqual(value, "1/3 verifiziert · 200 ms median · häufigste Ursache: App beendet (2x)")
    }

    func testFusionModeNamesTheVisibleProjection() {
        func value(_ mode: FusionRolloutMode) -> String {
            sections(rolloutMode: mode).first { $0.id == "fusion" }!
                .rows.first { $0.label == "Fusionsmodus" }!.value
        }
        XCTAssertEqual(value(.legacy), "legacy · Anzeige: Legacy-Projektion")
        XCTAssertEqual(value(.shadow), "shadow · Anzeige: Legacy-Projektion, V3 wird verglichen")
        XCTAssertEqual(value(.fusion), "fusion · Anzeige: V3-Sensorfusion")
    }

    // MARK: Sensors — the indentation this section exists to get right

    func testProviderRowIsNeverIndentedAndChannelRowsAlwaysAre() {
        let provider = ProviderIntegrationResult(
            provider: "codex", state: .configured, detectedVersion: "0.1",
            channels: [
                ProviderChannelHealth(channel: .hooks, state: .observed, evidenceCount: 1),
                ProviderChannelHealth(channel: .otel, state: .missing),
            ])
        let rows = sections(providerIntegrations: [provider]).first { $0.id == "sensors" }!.rows
        XCTAssertGreaterThanOrEqual(rows.count, 3, "one provider row plus one row per channel")
        XCTAssertEqual(rows[0].label, "Sensor codex")
        XCTAssertFalse(rows[0].indented)
        XCTAssertEqual(rows[1].label, "hooks")
        XCTAssertTrue(rows[1].indented)
        XCTAssertEqual(rows[2].label, "otel")
        XCTAssertTrue(rows[2].indented)
    }

    func testMultipleProvidersEachKeepTheirOwnChannelsGrouped() {
        let a = ProviderIntegrationResult(
            provider: "claude-code", state: .configured,
            channels: [ProviderChannelHealth(channel: .hooks, state: .observed)])
        let b = ProviderIntegrationResult(
            provider: "codex", state: .configured,
            channels: [ProviderChannelHealth(channel: .otel, state: .missing)])
        let rows = sections(providerIntegrations: [a, b]).first { $0.id == "sensors" }!.rows
        XCTAssertEqual(
            Array(rows.map(\.label).prefix(4)),
            ["Sensor claude-code", "hooks", "Sensor codex", "otel"])
        XCTAssertEqual(Array(rows.map(\.indented).prefix(4)), [false, true, false, true])
    }

    func testEmptyIntegrationsSurfaceEveryCatalogProvider() {
        let rows = sections(providerIntegrations: []).first { $0.id == "sensors" }!.rows
        let labels = rows.map(\.label)
        for provider in AIProviderCatalog.all {
            XCTAssertTrue(labels.contains("Sensor \(provider.id)"), provider.id)
        }
        let byLabel = Dictionary(uniqueKeysWithValues: rows.map { ($0.label, $0.value) })
        XCTAssertTrue(
            byLabel["Sensor deepseek"]?.contains("kein messbares Dateilayout") == true,
            byLabel["Sensor deepseek"] ?? "missing")
        XCTAssertTrue(
            byLabel["Sensor llama"]?.contains("kein messbares Dateilayout") == true,
            byLabel["Sensor llama"] ?? "missing")
        XCTAssertEqual(byLabel["Sensor qwen-code"], "nicht verbunden")
    }

    func testChannelRemedySuggestsTheFixOnlyWhenNotObserved() {
        let missingHooks = ProviderChannelHealth(channel: .hooks, state: .missing)
        let observedHooks = ProviderChannelHealth(channel: .hooks, state: .observed)
        let provider = ProviderIntegrationResult(
            provider: "codex", state: .configured, channels: [missingHooks, observedHooks])
        let rows = sections(providerIntegrations: [provider]).first { $0.id == "sensors" }!.rows
        XCTAssertTrue(
            rows[1].value.contains("Wird automatisch eingerichtet; sonst AISM neu starten"),
            "a missing channel must suggest its remedy: \(rows[1].value)")
        XCTAssertFalse(
            rows[2].value.contains("reparieren"),
            "an observed channel must not show a remedy for a problem it does not have")
    }

    /// `channelRemedy` is a private switch over ten disjoint (channel, state,
    /// reason) tuples; the test above exercises only one of them. Without this,
    /// a transposed remedy string or a case falling through to `default: nil`
    /// would ship silently — none of the other tests construct these
    /// channel/state/reason combinations.
    func testChannelRemedyCoversEveryDistinctCase() {
        func remedy(
            _ channel: ProviderIntegrationChannel, _ state: ProviderChannelState,
            _ reason: ProviderConfigurationReason = .none
        ) -> String {
            let health = ProviderChannelHealth(channel: channel, state: state, reason: reason)
            let provider = ProviderIntegrationResult(
                provider: "codex", state: .configured, channels: [health])
            return sections(providerIntegrations: [provider])
                .first { $0.id == "sensors" }!.rows[1].value
        }

        XCTAssertTrue(
            remedy(.hooks, .configuredUnverified).contains(
                "Codex-Vertrauen bestätigen und Testlauf starten"))
        XCTAssertTrue(remedy(.hooks, .missing).contains("Wird automatisch eingerichtet; sonst AISM neu starten"))
        XCTAssertTrue(
            remedy(.hooks, .blocked, .managedPolicy).contains("[features] hooks prüfen"))
        XCTAssertTrue(
            remedy(.otel, .missing, .receiverUnavailable).contains(
                "AISM mit lokalem OTLP-Empfänger starten"))
        XCTAssertTrue(
            remedy(.otel, .blocked, .configurationConflict).contains(
                "fremden OTel-Exporter beibehalten oder bewusst entfernen"))
        XCTAssertTrue(
            remedy(.controlledRuntime, .unavailable).contains(
                "für exakte Requests über aism launch starten"))
        XCTAssertTrue(
            remedy(.localRecovery, .missing).contains("noch keine lokale Codex-Session erkannt"))
        XCTAssertTrue(
            remedy(.processLiveness, .unavailable).contains("lsof ist nicht verfügbar"))
        XCTAssertTrue(
            remedy(.hooks, .degraded, .unsafePermissions).contains(
                "Rechte von ~/.codex auf den eigenen Nutzer beschränken"))
        XCTAssertTrue(
            remedy(.otel, .degraded, .unsafePermissions).contains(
                "Rechte von ~/.codex auf den eigenen Nutzer beschränken"))
        XCTAssertTrue(
            remedy(.hooks, .blocked, .unsafePermissions).contains(
                "Link auf eine eigene Datei richten"))
        XCTAssertTrue(
            remedy(.otel, .blocked, .unsafePermissions).contains(
                "Link auf eine eigene Datei richten"))
    }

    // MARK: Health and window integration — empty notices

    func testHealthSectionShowsANoticeUntilFirstChecked() {
        let section = sections(health: nil).first { $0.id == "health" }!
        XCTAssertEqual(section.emptyNotice, "Noch nicht geprüft.")
        XCTAssertTrue(section.rows.isEmpty)
    }

    func testHealthSectionShowsTheRealSnapshotOnceChecked() {
        let health = HealthSnapshot(
            persistence: .healthy, persistenceDetail: nil, hooks: .complete,
            missingHookEvents: [], integration: .ok, installedRelayPath: nil,
            loginStart: .enabled)
        let section = sections(health: health).first { $0.id == "health" }!
        XCTAssertNil(section.emptyNotice)
        XCTAssertEqual(section.rows.map(\.label), health.displayLines().map(\.label))
    }

    func testWindowIntegrationSectionShowsANoticeWithNoHosts() {
        let section = sections(axHostLines: []).first { $0.id == "windows" }!
        XCTAssertEqual(
            section.emptyNotice, "Keine Hosts erkannt oder Bedienungshilfen nicht erteilt.")
        XCTAssertTrue(section.rows.isEmpty)
    }

    func testWindowIntegrationSectionListsEveryHost() {
        let lines = [
            HostStatusLine(label: "VS Code", value: "2 Fenster"),
            HostStatusLine(label: "Terminal", value: "1 Fenster"),
        ]
        let section = sections(axHostLines: lines).first { $0.id == "windows" }!
        XCTAssertNil(section.emptyNotice)
        XCTAssertEqual(section.rows.map(\.label), ["VS Code", "Terminal"])
    }
}
