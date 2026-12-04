import XCTest
@testable import UIModel

final class DiagnosticsModelTests: XCTestCase {
    func testDisplayLines() {
        let model = DiagnosticsModel(
            accessibilityTrusted: false,
            hooksInstalled: true,
            socketPath: "/tmp/events.sock",
            listening: true,
            acceptedEvents: 12,
            droppedEvents: 1,
            lastEventAt: Date(timeIntervalSince1970: 1000),
            lastSocketError: nil,
            hotkeyStatus: .registered,
            signing: .adHoc,
            sourceRevision: "2ad4a12327ec3d5f9fcbae5ef1f0cc32274f5794",
            sourceState: .clean
        )
        let lines = model.displayLines(now: Date(timeIntervalSince1970: 1000 + 65))
            .map { "\($0.label): \($0.value)" }
        XCTAssertEqual(
            lines,
            [
                "Instanz: AISM Dev",
                "Server lauscht: ja (/tmp/events.sock)",
                "Hooks installiert: ja",
                "Accessibility: nicht erteilt",
                "Signatur: ad hoc — Freigabe gilt nur für diesen Build",
                "Quellstand: 2ad4a12327ec (sauber)",
                "Hotkey: registriert",
                "Events akzeptiert: 12",
                "Events verworfen: 1",
                "Letztes Event: vor 1m",
                "Letzter Socketfehler: keiner",
            ])
    }

    /// The signature decides whether a granted permission survives the next
    /// build, so the diagnostics view has to name it.
    func testSigningLineNamesEveryCase() {
        func line(_ signing: SigningStatusValue) -> String? {
            DiagnosticsModel(
                accessibilityTrusted: true, hooksInstalled: true, socketPath: "/s",
                listening: true, acceptedEvents: 0, droppedEvents: 0, lastEventAt: nil,
                lastSocketError: nil, hotkeyStatus: .registered, signing: signing
            )
            .displayLines(now: Date(timeIntervalSince1970: 0))
            .first { $0.label == "Signatur" }?.value
        }
        XCTAssertEqual(line(.adHoc), "ad hoc — Freigabe gilt nur für diesen Build")
        XCTAssertEqual(line(.locallySigned), "lokal signiert — Freigabe überlebt Neubauten")
        XCTAssertEqual(line(.team("ABC123")), "Team ABC123")
        XCTAssertEqual(line(.unknown), "unbekannt")
    }

    func testHotkeyLineNamesEveryRuntimeState() {
        func line(_ status: HotkeyDiagnosticsStatus) -> String? {
            DiagnosticsModel(
                accessibilityTrusted: true, hooksInstalled: true, socketPath: "/s",
                listening: true, acceptedEvents: 0, droppedEvents: 0, lastEventAt: nil,
                lastSocketError: nil, hotkeyStatus: status
            )
            .displayLines(now: Date(timeIntervalSince1970: 0))
            .first { $0.label == "Hotkey" }?.value
        }

        XCTAssertEqual(line(.registered), "registriert")
        XCTAssertEqual(line(.disabled), "deaktiviert")
        XCTAssertEqual(line(.conflict), "Konflikt")
        XCTAssertEqual(line(.failed), "Registrierung fehlgeschlagen")
    }

    func testHotkeyRuntimeStatusSeparatesDisabledConflictAndFailure() {
        XCTAssertEqual(
            HotkeyDiagnosticsStatus.resolve(
                disabled: true, isRegistered: false, lastRegistrationResult: .unavailable),
            .disabled)
        XCTAssertEqual(
            HotkeyDiagnosticsStatus.resolve(
                disabled: false, isRegistered: true, lastRegistrationResult: .success),
            .registered)
        XCTAssertEqual(
            HotkeyDiagnosticsStatus.resolve(
                disabled: false, isRegistered: true, lastRegistrationResult: .conflict),
            .conflict,
            "a rejected rebind must remain visible even when the old chord was restored")
        XCTAssertEqual(
            HotkeyDiagnosticsStatus.resolve(
                disabled: false, isRegistered: false, lastRegistrationResult: .unavailable),
            .failed)
    }

    func testNeverReceivedEvent() {
        let model = DiagnosticsModel(
            accessibilityTrusted: true, hooksInstalled: false, socketPath: "/s",
            listening: false, acceptedEvents: 0, droppedEvents: 0,
            lastEventAt: nil, lastSocketError: "bind failed", hotkeyStatus: .failed
        )
        let dict = Dictionary(
            uniqueKeysWithValues:
                model.displayLines(now: Date(timeIntervalSince1970: 2000)).map { ($0.label, $0.value) })
        XCTAssertEqual(dict["Server lauscht"], "nein")
        XCTAssertEqual(dict["Letztes Event"], "noch nie")
        XCTAssertEqual(dict["Letzter Socketfehler"], "bind failed")
        XCTAssertEqual(dict["Accessibility"], "erteilt")
        XCTAssertEqual(dict["Instanz"], "AISM Dev", "a model built without an environment is a development one")
    }

    func testTheInstanceLineNamesTheEnvironment() {
        let model = DiagnosticsModel(
            accessibilityTrusted: true, hooksInstalled: true, socketPath: "/s",
            listening: true, acceptedEvents: 0, droppedEvents: 0,
            lastEventAt: nil, lastSocketError: nil, hotkeyStatus: .registered,
            environment: .production)
        let dict = Dictionary(
            uniqueKeysWithValues:
                model.displayLines(now: Date(timeIntervalSince1970: 0)).map { ($0.label, $0.value) })
        XCTAssertEqual(dict["Instanz"], "AISM")
    }
}

final class DiagnosticsRowTests: XCTestCase {
    /// A `ForEach` over rows keys on `id`; a provider named the same as one of
    /// its own channels (unusual, but the vocabularies are not statically
    /// disjoint) must not collide just because `indented` differs.
    func testIndentedAndUnindentedRowsWithTheSameLabelHaveDistinctIDs() {
        let provider = DiagnosticsRow(label: "hooks", value: "a")
        let channel = DiagnosticsRow(label: "hooks", value: "b", indented: true)
        XCTAssertNotEqual(provider.id, channel.id)
    }

    func testTwoIndentedRowsWithTheSameLabelShareAnID() {
        // Not a goal in itself, just documents the actual behavior: `id`
        // disambiguates indentation, not repeated channel names within one
        // provider (ProviderIntegrationChannel is already unique per provider).
        let a = DiagnosticsRow(label: "hooks", value: "a", indented: true)
        let b = DiagnosticsRow(label: "hooks", value: "b", indented: true)
        XCTAssertEqual(a.id, b.id)
    }
}
