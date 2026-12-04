import XCTest
@testable import UIModel

final class DiagnosticsExportTests: XCTestCase {
    private let home = "/Users/fixture-user"

    private func context(home: String? = nil) -> DiagnosticsExportContext {
        DiagnosticsExportContext(
            product: ProductIdentity(
                version: "0.9.0", build: "42", bundleIdentifier: "de.yannik.AISessionMonitor",
                releaseChannel: "Entwicklung",
                sourceRevision: "1603b52f3632920f8d2e168727fe1b826a34ad41", sourceState: .clean),
            operatingSystem: "macOS 15.6.1", architecture: "arm64",
            homeDirectory: home ?? self.home,
            generatedAt: Date(timeIntervalSince1970: 1_754_000_000))
    }

    func testHomeDirectoryIsWrittenAsTilde() {
        let sections = [
            DiagnosticsSection(
                id: "server", title: "Server & Produkt",
                rows: [
                    DiagnosticsRow(
                        label: "Server lauscht",
                        value: "ja (\(home)/Library/Application Support/AISessionMonitor/s.sock)")
                ])
        ]
        let text = DiagnosticsExport.text(context: context(), sections: sections)
        XCTAssertTrue(
            text.contains("Server lauscht: ja (~/Library/Application Support/AISessionMonitor/s.sock)"),
            text)
        XCTAssertFalse(text.contains("fixture-user"), text)
    }

    func testRedactHandlesTrailingSlashAndBareHome() {
        XCTAssertEqual(DiagnosticsExport.redact("\(home)", homeDirectory: home + "/"), "~")
        XCTAssertEqual(DiagnosticsExport.redact("at \(home)/x", homeDirectory: home), "at ~/x")
        // A sibling account whose name merely starts with the user's name is
        // not the user's home, and still loses its name.
        XCTAssertEqual(
            DiagnosticsExport.redact("\(home)2/x", homeDirectory: home),
            "/Users/\(DiagnosticsExport.redactedMarker)/x")
    }

    func testOtherUsersEmailsBearerAndKeysAreRedacted() {
        let value =
            "/Users/someone-else/a mail jane.doe@example.com "
            + "Bearer abc.def sk-or-v1-0123456789abcdef0123456789abcdef"
        let redacted = DiagnosticsExport.redact(value, homeDirectory: home)
        XCTAssertFalse(redacted.contains("someone-else"), redacted)
        XCTAssertFalse(redacted.contains("jane.doe"), redacted)
        XCTAssertFalse(redacted.contains("abc.def"), redacted)
        XCTAssertFalse(redacted.contains("0123456789abcdef"), redacted)
    }

    /// The allowlist is exhaustive: a section or row it does not name stays
    /// out, even when it carries a label that looks harmless.
    func testUnknownSectionsAndRowsAreExcluded() {
        let sections = [
            DiagnosticsSection(
                id: "server", title: "Server & Produkt",
                rows: [
                    DiagnosticsRow(label: "Events akzeptiert", value: "3"),
                    DiagnosticsRow(label: "Neues Feld", value: "UNLISTED-VALUE"),
                    DiagnosticsRow(label: "Events akzeptiert", value: "INDENTED-VALUE", indented: true),
                ]),
            DiagnosticsSection(
                id: "sessions", title: "UNLISTED-SECTION",
                rows: [
                    DiagnosticsRow(label: "Events akzeptiert", value: "UNLISTED-SECTION-VALUE")
                ]),
            DiagnosticsSection(
                id: "sensors", title: "Sensoren",
                rows: [
                    DiagnosticsRow(label: "Sensor codex", value: "configured"),
                    DiagnosticsRow(label: "otel", value: "observed", indented: true),
                    DiagnosticsRow(label: "futureChannel", value: "UNLISTED-CHANNEL", indented: true),
                    DiagnosticsRow(label: "otel", value: "UNINDENTED-CHANNEL"),
                ]),
        ]
        let text = DiagnosticsExport.text(context: context(), sections: sections)
        XCTAssertTrue(text.contains("Events akzeptiert: 3"), text)
        XCTAssertTrue(text.contains("Sensor codex: configured"), text)
        XCTAssertTrue(text.contains("  otel: observed"), text)
        for excluded in ["UNLISTED", "INDENTED-VALUE", "Neues Feld", "futureChannel"] {
            XCTAssertFalse(text.contains(excluded), "\(excluded) leaked:\n\(text)")
        }
    }

    /// Prompt, title and token strings planted in every input the projection
    /// sees (labels, values, titles, notices, sections it does not list, the
    /// header facts) never reach the export.
    func testPlantedPromptTitleAndTokenStringsNeverReachTheExport() {
        let token = "SECRETTOKEN" + String(repeating: "x", count: 40)
        let sections = [
            DiagnosticsSection(
                id: "server", title: "Server & Produkt",
                rows: [
                    DiagnosticsRow(label: "Prompt", value: "SECRET-PROMPT please refactor"),
                    DiagnosticsRow(label: "Fenstertitel", value: "SECRET-TITLE — main.swift"),
                    DiagnosticsRow(label: "Letzter Socketfehler", value: "Bearer \(token)"),
                    DiagnosticsRow(label: "Server lauscht", value: "ja (\(home)/SECRET-HOME/s.sock)"),
                ]),
            DiagnosticsSection(
                id: "fusion", title: "Fusion & Shadow",
                rows: [
                    DiagnosticsRow(label: "OTLP-Empfänger", value: "1 Ereignisse · \(token)"),
                    DiagnosticsRow(label: "Antwort", value: "SECRET-RESPONSE"),
                ]),
            DiagnosticsSection(
                id: "health", title: "Gesundheit", rows: [],
                emptyNotice: "SECRET-NOTICE"),
            DiagnosticsSection(
                id: "sessions", title: "SECRET-SECTION",
                rows: [
                    DiagnosticsRow(label: "cwd", value: "\(home)/SECRET-CWD")
                ]),
            DiagnosticsSection(
                id: "windows", title: "Fensterintegration",
                rows: [
                    DiagnosticsRow(label: "SECRET-TITLE window", value: "1"),
                    DiagnosticsRow(label: "Host Terminal", value: "account owner@example.com"),
                ]),
        ]
        let text = DiagnosticsExport.text(context: context(), sections: sections)
        for secret in [
            "SECRET-PROMPT", "SECRET-TITLE", "SECRETTOKEN", "SECRET-RESPONSE",
            "SECRET-NOTICE", "SECRET-SECTION", "SECRET-CWD", "owner@example.com",
            "fixture-user",
        ] {
            XCTAssertFalse(text.contains(secret), "\(secret) leaked:\n\(text)")
        }
        // The planted home path is allowlisted and survives only `~`-relative.
        XCTAssertTrue(text.contains("~/SECRET-HOME/s.sock"), text)
    }

    func testHeaderCarriesOnlyTheAllowlistedBuildFacts() {
        let text = DiagnosticsExport.text(context: context(), sections: [])
        XCTAssertEqual(
            text,
            """
            AISessionMonitor Diagnosebericht
            Erstellt: 2025-07-31T22:13:20Z
            Version: 0.9.0
            Build: 42
            Quellstand: 1603b52f3632 (sauber)
            Betriebssystem: macOS 15.6.1
            Architektur: arm64

            """)
        XCTAssertFalse(text.contains("de.yannik"), "bundle id is not on the allowlist")
    }
}
