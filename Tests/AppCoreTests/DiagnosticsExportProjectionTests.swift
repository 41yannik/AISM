import XCTest
import DomainCore
import InstallerKit
import Persistence
import SessionStoreKit
import ServerKit
import UIModel
@testable import AppCore

/// The export against the real `DiagnosticsProjection` labels: a renamed label
/// would otherwise drop out of the report silently, and a new channel would
/// never reach support.
@MainActor
final class DiagnosticsExportProjectionTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_754_000_000)
    private let home = "/Users/fixture-user"

    /// `withRepair` stays off for the snapshot: `HealthSnapshot.displayLines`
    /// ages the repair against the wall clock, not the injected `now`.
    private func fixtureSections(withRepair: Bool = false) -> [DiagnosticsSection] {
        let diagnostics = DiagnosticsModel(
            accessibilityTrusted: true, hooksInstalled: true,
            socketPath: "\(home)/Library/Application Support/AISessionMonitor/events.sock",
            listening: true, acceptedEvents: 482, droppedEvents: 2,
            lastEventAt: now.addingTimeInterval(-4), lastSocketError: "ingestion backpressure",
            hotkeyStatus: .registered, signing: .locallySigned,
            sourceRevision: "1603b52f3632920f8d2e168727fe1b826a34ad41", sourceState: .clean)
        let health = HealthSnapshot(
            persistence: .healthy, persistenceDetail: nil,
            hooks: .complete, missingHookEvents: [],
            integration: .pointsElsewhere,
            installedRelayPath: "\(home)/Library/Application Support/AISessionMonitor/aism-relay",
            loginStart: .enabled,
            lastRepair: withRepair
                ? RepairNotice(
                    at: now.addingTimeInterval(-3_600), repaired: true,
                    reason: nil, backupFileName: "settings.backup.json")
                : nil)
        return DiagnosticsProjection.sections(
            diagnostics: diagnostics,
            fusion: FusionDiagnostics(
                suppressedOverrides: 2, decayedStatuses: 0, expiredBindings: 0,
                activeConflicts: 0, observedSensors: 7),
            navigationOutcomes: NavigationOutcomeSummary(records: []),
            rolloutMode: .shadow,
            shadow: ShadowFusionDiagnostics(),
            telemetry: TelemetryDiagnostics(
                acceptedRequests: 40, rejectedRequests: 1, parserErrors: 0,
                acceptedEvents: 118, lastSuccessfulObservation: now, lastError: "unauthorized"),
            providerIntegrations: [
                ProviderIntegrationResult(
                    provider: "codex", state: .configured,
                    detectedVersion: "codex-cli 0.144.1", capabilities: ["hooks", "otel"],
                    lastSuccessfulObservation: now, observedSensors: 3,
                    channels: ProviderIntegrationChannel.allCases.map {
                        ProviderChannelHealth(channel: $0, state: .observed, evidenceCount: 1)
                    })
            ],
            health: health,
            axHostLines: [HostStatusLine(label: "Host Terminal", value: "2.14")],
            now: now)
    }

    private func context() -> DiagnosticsExportContext {
        DiagnosticsExportContext(
            product: ProductIdentity(
                version: "0.9.0", build: "42", bundleIdentifier: "de.yannik.AISessionMonitor",
                releaseChannel: "Entwicklung",
                sourceRevision: "1603b52f3632920f8d2e168727fe1b826a34ad41", sourceState: .clean),
            operatingSystem: "macOS 15.6.1", architecture: "arm64",
            homeDirectory: home, generatedAt: now)
    }

    /// Every row the projection can produce for this fixture is on the
    /// allowlist: nothing the window shows is lost by accident.
    func testEveryProjectedRowIsExported() {
        let sections = fixtureSections(withRepair: true)
        let text = DiagnosticsExport.text(context: context(), sections: sections)
        for section in sections {
            XCTAssertTrue(text.contains("[\(section.title)]"), section.title)
            for row in section.rows {
                XCTAssertTrue(
                    text.contains("\(row.indented ? "  " : "")\(row.label): "),
                    "\(section.id)/\(row.label) missing:\n\(text)")
            }
        }
    }

    func testEveryProviderChannelIsOnTheAllowlist() {
        XCTAssertEqual(
            Set(ProviderIntegrationChannel.allCases.map(\.rawValue)),
            DiagnosticsExport.exportedChannelLabels)
    }

    /// The redaction snapshot: the full report for a fixture whose paths sit
    /// in the user's home.
    func testRedactedExportSnapshot() {
        let text = DiagnosticsExport.text(context: context(), sections: fixtureSections())
        XCTAssertEqual(text, Self.snapshot, "\n" + text)
        XCTAssertFalse(text.contains("fixture-user"))
    }

    /// End to end through `AppModel`: session content in the store and a
    /// token in the socket error never reach the report.
    func testAppModelExportCarriesNoSessionContent() async {
        let event = SessionEvent(
            eventID: UUID().uuidString, schemaVersion: 1, source: .hook,
            observedAt: now, receivedAt: now,
            observation: SessionObservation(
                key: SessionKey(provider: "claude-code", providerSessionID: "SECRET-SESSION"),
                cwd: "\(home)/SECRET-PROMPT-project"),
            kind: .userPromptSubmit)
        let store = SessionStore(persistence: MemoryStore(), now: { self.now })
        var server = ServerDiagnostics()
        server.lastError = "Bearer SECRET-TOKEN-0123456789abcdef0123456789abcdef"
        let inputs = DiagnosticsInputs(
            socketPath: "\(home)/s.sock", listening: { true },
            serverDiagnostics: { server }, accessibilityTrusted: { true },
            hooksInstalled: { true }, hotkeyStatus: { .registered })
        let model = AppModel(store: store, diagnostics: inputs, now: { self.now })
        await model.start()
        await store.apply(event)
        for _ in 0..<400 where model.rows.isEmpty {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertFalse(model.rows.isEmpty, "the planted session is loaded")
        model.refresh()

        let text = model.diagnosticsExportText(homeDirectory: home)
        for secret in ["SECRET", "fixture-user"] {
            XCTAssertFalse(text.contains(secret), "\(secret) leaked:\n\(text)")
        }
        XCTAssertTrue(text.contains("Server lauscht: ja (~/s.sock)"), text)
        XCTAssertTrue(text.contains("Letzter Socketfehler: Bearer <entfernt>"), text)
        model.stop()
    }

    private final class MemoryStore: StatePersisting, @unchecked Sendable {
        private let lock = NSLock()
        private var stored: MonitorState?
        func loadForWriter() -> MonitorState? { lock.lock(); defer { lock.unlock() }; return stored }
        func save(_ state: MonitorState) throws { lock.lock(); defer { lock.unlock() }; stored = state }
    }

    private static let snapshot = """
        AISessionMonitor Diagnosebericht
        Erstellt: 2025-07-31T22:13:20Z
        Version: 0.9.0
        Build: 42
        Quellstand: 1603b52f3632 (sauber)
        Betriebssystem: macOS 15.6.1
        Architektur: arm64

        [Server & Produkt]
        Instanz: AISM Dev
        Server lauscht: ja (~/Library/Application Support/AISessionMonitor/events.sock)
        Hooks installiert: ja
        Accessibility: erteilt
        Signatur: lokal signiert — Freigabe überlebt Neubauten
        Quellstand: 1603b52f3632 (sauber)
        Hotkey: registriert
        Events akzeptiert: 482
        Events verworfen: 2
        Letztes Event: vor 4s
        Letzter Socketfehler: ingestion backpressure

        [Fusion & Shadow]
        Fusionskonflikte: keine (2 Legacy-Overrides unterdrückt)
        Statussensoren: 7 beobachtet
        Fenstersprung: noch kein Versuch
        Fusionsmodus: shadow · Anzeige: Legacy-Projektion, V3 wird verglichen
        Shadow-Vergleich: 0 verglichen · 0 Status, 0 Lebenszyklus, 0 Konflikt, 0 Vertrauen
        Status-Frische: aktuell
        OTLP-Empfänger: 118 Ereignisse · 1 verworfen · 0 Parserfehler · unauthorized

        [Sensoren]
        Sensor codex: codex-cli 0.144.1 · configured · hooks, otel · 3 Evidenzen · zuletzt vor 0 s
          hooks: observed · 1 Evidenzen
          otel: observed · 1 Evidenzen
          controlledRuntime: observed · 1 Evidenzen
          localRecovery: observed · 1 Evidenzen
          processLiveness: observed · 1 Evidenzen
        Sensor claude-code: nicht verbunden
        Sensor gemini-cli: nicht verbunden · kein messbares Dateilayout
        Sensor grok: nicht verbunden
        Sensor kimi-code: nicht verbunden
        Sensor qwen-code: nicht verbunden
        Sensor opencode: nicht verbunden
        Sensor mimo-code: nicht verbunden
        Sensor muse-code: nicht verbunden
        Sensor cline: nicht verbunden · kein messbares Dateilayout
        Sensor kilo-code: nicht verbunden · kein messbares Dateilayout
        Sensor droid: nicht verbunden · kein messbares Dateilayout
        Sensor deepseek: nicht verbunden · kein messbares Dateilayout
        Sensor glm: nicht verbunden · kein messbares Dateilayout
        Sensor llama: nicht verbunden · kein messbares Dateilayout
        Sensor mistral-vibe: nicht verbunden · kein messbares Dateilayout
        Sensor cursor: nicht verbunden
        Sensor antigravity: nicht verbunden

        [Gesundheit]
        Persistenz: in Ordnung
        Hooks: vollständig
        Integration: zeigt auf anderen Pfad: ~/Library/Application Support/AISessionMonitor/aism-relay
        Start bei Anmeldung: aktiv

        [Fensterintegration]
        Host Terminal: 2.14

        """
}
