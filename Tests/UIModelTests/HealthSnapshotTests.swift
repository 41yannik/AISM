import XCTest
@testable import UIModel

final class HealthSnapshotTests: XCTestCase {

    func snapshot(
        persistence: PersistenceHealthLevel = .healthy,
        persistenceDetail: String? = nil,
        hooks: HookHealth = .complete,
        missing: [String] = [],
        integration: IntegrationHealth = .ok,
        installedPath: String? = nil,
        loginStart: LoginStartState = .disabled,
        recovery: String? = nil
    ) -> HealthSnapshot {
        HealthSnapshot(
            persistence: persistence, persistenceDetail: persistenceDetail,
            hooks: hooks, missingHookEvents: missing,
            integration: integration, installedRelayPath: installedPath,
            loginStart: loginStart, recovery: recovery)
    }

    func value(_ s: HealthSnapshot, _ label: String) -> String? {
        s.displayLines().first { $0.label == label }?.value
    }

    func testHealthyLines() {
        let s = snapshot()
        XCTAssertEqual(value(s, "Persistenz"), "in Ordnung")
        XCTAssertEqual(value(s, "Hooks"), "vollständig")
        XCTAssertEqual(value(s, "Integration"), "in Ordnung")
        XCTAssertEqual(value(s, "Start bei Anmeldung"), "aus")
    }

    func testDegradedPersistenceShowsDetail() {
        let s = snapshot(persistence: .degraded, persistenceDetail: "diskFull")
        XCTAssertEqual(value(s, "Persistenz"), "eingeschränkt (diskFull)")
    }

    func testUnavailablePersistenceShowsDetail() {
        let s = snapshot(persistence: .unavailable, persistenceDetail: "permissionDenied")
        XCTAssertEqual(value(s, "Persistenz"), "nicht verfügbar (permissionDenied)")
    }

    func testIncompleteHooksListMissingEvents() {
        let s = snapshot(hooks: .incomplete, missing: ["Stop", "SessionEnd"])
        XCTAssertEqual(value(s, "Hooks"), "unvollständig (fehlend: Stop, SessionEnd)")
    }

    func testDisabledAndUnreadableHooks() {
        XCTAssertEqual(value(snapshot(hooks: .disabledGlobally), "Hooks"), "global deaktiviert")
        XCTAssertEqual(value(snapshot(hooks: .unreadable), "Hooks"), "nicht lesbar")
    }

    func testIntegrationPointsElsewhereShowsPath() {
        let s = snapshot(integration: .pointsElsewhere, installedPath: "/old/aism relay")
        XCTAssertEqual(value(s, "Integration"), "zeigt auf anderen Pfad: /old/aism relay")
    }

    func testIntegrationBrokenTargetNamesTheMissingExecutable() {
        let s = snapshot(integration: .brokenTarget, installedPath: "/gone/aism relay")
        XCTAssertEqual(
            value(s, "Integration"),
            "Zielprogramm fehlt oder ist nicht ausführbar: /gone/aism relay")
    }

    func testIntegrationNotInstalled() {
        XCTAssertEqual(value(snapshot(integration: .notInstalled), "Integration"), "nicht installiert")
    }

    func testLoginStartStates() {
        XCTAssertEqual(value(snapshot(loginStart: .enabled), "Start bei Anmeldung"), "aktiv")
        XCTAssertEqual(
            value(snapshot(loginStart: .requiresApproval), "Start bei Anmeldung"),
            "wartet auf Genehmigung in den Systemeinstellungen")
        XCTAssertEqual(
            value(snapshot(loginStart: .notSupported), "Start bei Anmeldung"),
            "nicht verfügbar (kein signiertes App-Bundle)")
    }

    /// With no recovery, the row is absent entirely — not a bare "nil" or
    /// empty value, so a healthy panel never mentions "Wiederherstellung".
    func testNoRecoveryOmitsTheRow() {
        XCTAssertNil(snapshot().displayLines().first { $0.label == "Wiederherstellung" })
    }

    /// Every `PersistenceRecovery` raw value this project has ever produced,
    /// named in German rather than shown as the raw enum string a user cannot
    /// act on.
    func testEveryRecoveryReasonHasGermanText() {
        XCTAssertEqual(
            value(snapshot(recovery: "corruptStateQuarantined"), "Wiederherstellung"),
            "Beschädigte Zustandsdatei in Quarantäne, leer neu gestartet")
        XCTAssertEqual(
            value(snapshot(recovery: "unreadableStateQuarantined"), "Wiederherstellung"),
            "Unlesbare Zustandsdatei in Quarantäne, leer neu gestartet")
        XCTAssertEqual(
            value(snapshot(recovery: "newerSchemaQuarantined"), "Wiederherstellung"),
            "Zustandsdatei stammt von einer neueren AISM-Version und wurde unverändert "
                + "als state.newer-schema-….json neben state.json aufbewahrt; "
                + "diese Version startet ohne die bisherigen Sessions")
        XCTAssertEqual(
            value(snapshot(recovery: "invalidSessionsDropped"), "Wiederherstellung"),
            "Einzelne ungültige Sessions entfernt, übrige Sessions erhalten; Sicherung angelegt")
    }

    /// A cap eviction removed VALID sessions, so the text must not call them
    /// invalid; and when both happened, the text says both.
    func testCapEvictionTextsNameTheCauseHonestly() {
        XCTAssertEqual(
            value(snapshot(recovery: "sessionCapExceeded"), "Wiederherstellung"),
            "Älteste beendete oder veraltete Sessions entfernt (Obergrenze 2048), übrige Sessions erhalten; Sicherung angelegt")
        XCTAssertEqual(
            value(snapshot(recovery: "invalidSessionsDroppedAndSessionCapExceeded"), "Wiederherstellung"),
            "Einzelne ungültige Sessions entfernt und älteste beendete oder veraltete Sessions entfernt (Obergrenze 2048), übrige Sessions erhalten; Sicherung angelegt"
        )
        XCTAssertFalse(
            value(snapshot(recovery: "sessionCapExceeded"), "Wiederherstellung")?.contains("ungültig") ?? true,
            "a cap-only eviction never claims the sessions were invalid")
    }

    /// An unrecognized reason still shows something rather than nothing — the
    /// raw value itself — so a future case added upstream without matching
    /// text here degrades to visible-but-untranslated, not silently dropped.
    func testUnknownRecoveryReasonFallsBackToTheRawValue() {
        XCTAssertEqual(
            value(snapshot(recovery: "somethingFuture"), "Wiederherstellung"),
            "somethingFuture")
    }
}
