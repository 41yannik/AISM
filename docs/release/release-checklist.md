# Phase-E Releaseakte / Go-No-Go

> Diese Akte ist der Veröffentlichung nachgelagert. Die technische Umsetzung steht in Optimierungscodex 12; reale Systemgates bleiben offen.

Aktuelle technische Messwerte und Paket-Hashes stehen ausschließlich in der
[technischen Baseline](current-technical-baseline.md) beziehungsweise dem dort
zugeordneten Buildmanifest. Den aktuellen Launch-Stand mit offenen Gates und
nächsten Schritten führt launch-readiness-2026-10-06.md.

## Artefaktidentität

- Version: `0.1.0`
- Build: `1`
- Kanal: `Direct-Beta`
- Quelle: `config/release.env`
- Commit und aktuelles Entwicklungsartefakt: siehe
  `dist/AISessionMonitor.build.json`; ein RC muss `sourceState=clean` tragen
- finale Developer-ID-Prüfsumme: offen
- Notary Submission ID: offen

## Automatisierte Gates

- [x] Clean Build und vollständige Suite ohne bekannte Warnungen
- [x] Privatsymbol-Sweep (`_AXUIElementGetWindow`, `@_silgen_name`)
- [x] WindowToken-Registry und Missing-Reference-Degradation
- [x] AX-Worker blockiert MainActor nicht; Generation-Gate getestet
- [x] Credential-freies Bundle, Plist, Ressourcen, Signatur, ZIP, SHA-256 und Buildmanifest
- [x] Paket-Start, Socket, Status und SIGTERM-Shutdown
- [x] Secret-/Titel-Redaction und lokale Datenlöschung inklusive Sidecars
- [ ] Developer-ID-Signatur mit Timestamp
- [ ] Notary-Accept, Stapling und Gatekeeper auf Quarantäneartefakt
- [ ] macOS-14-Untergrenze: belegt ist nur, dass der Compiler die Quellen gegen das Deployment-Target 14.0 annimmt (`Package.swift` `.macOS("14.0")`, Verfügbarkeitsprüfung im lokalen Gate mit dem macOS-27.2-SDK auf macOS 27.0.1). Einen Lauf der Suite unter macOS 14 gibt es nicht: der frühere CI-Job `Tests (macOS 14)` ist in keinem geprüften Lauf grün geworden (Runs 37132532762 und 37138309958 rot an Buildfehlern; in 37307590109, 37313297041 und 37328372868 wurde der Job abgebrochen; in 38085356308, 38979540597, 40067962846 auf `4f1959e` und 40308703528 auf `7911f3f` endete er mit failure ohne einen ausgeführten Schritt, weil die GitHub-Abrechnung den Start blockierte; Stand 2026-11-03), und GitHub stellt das `macos-14`-Image seit 2026-11-02 nicht mehr bereit. Der Job ist deshalb aus `ci.yml` entfernt, statt ihn auf ein neueres System umzubiegen. Der Nachweis braucht eine eigene macOS-14-Maschine (R6); bis dahin nennt die Website macOS 14 als Build-Untergrenze, nicht als getestetes System

## Reale Produktgates

- [x] lokal automatisierbare Restlücken und Multi-Provider-Adaptergrenze umgesetzt
- [ ] reale Provider-Client-Abnahme für jede beworbene automatische Integration
- [ ] Cursor-/Terminal-Matrix plus vier VS-Code-1.130-Zusatzfälle mit 0 Fehlaktivierungen
- [ ] Hook-to-UI, AX-Frische, Panelöffnung, 5-min-Idle-CPU/RSS vollständig gemessen (Hook-to-visible-UI, Panelöffnung, Panel-offen-Idle und Relaybudget am 16.08.2026 bestanden; AX-Frische/Klick bis verifiziertes Ziel bleibt mit R4 offen)
- [ ] Clean Install und Update von Vorversion auf Testkonto
- [ ] Sleep/Wake, Trust grant/revoke, Hostupdate und beschädigter State manuell
- [ ] Beta-Smoke durch Testnutzer ohne Entwicklungsumgebung

## v0.1 (ad-hoc DMG)

Owner-Entscheidung 2026-10-23: v0.1 erscheint als ad-hoc signiertes DMG für
Tester. Developer ID und Notarisierung sind vorbereitet, nicht gelaufen.
Stand: `release/v0.1-prep` am 2026-10-24.
RC-Probelauf auf `b319e40` mit Exit-Codes je Schritt: [v0.1-rc-dry-run-2026-10-24.md](v0.1-rc-dry-run-2026-10-24.md).

Automatisierte Gates mit Beleg:

- [x] Vollständiges Gate `swift build --build-tests && swift test` ohne
  Warnungen und ohne Fehler; Zahlen nur in der
  [technischen Baseline](current-technical-baseline.md), Abschnitt „Current
  verification, 2026-11-03“ (erster Lauf: `3737f96` plus Datenschutztext-Commit)
- [x] `scripts/check-current-docs.sh` mit Exit 0 auf dem Paket-Fingerprint der
  Baseline
- [x] Session Deck entfernt, alte Präferenzschlüssel bleiben lesbar
  liegen: Commit `efe5d1b`, `Tests/UIModelTests/RetiredDeckPreferencesTests.swift`
- [x] Browser-first-Anmeldung, jede Katalogzeile hat einen offiziellen Weg,
  Seiten nur aus `UsageAccountCatalog.signInPageHosts`: Commit `9cf2cea`,
  `Tests/AppCoreTests/KeyPageSignInTests.swift`,
  `Tests/DomainCoreTests/UsageAccountCatalogInvariantTests.swift`,
  `Tests/AccountKitTests/NetworkBoundaryPinningTests.swift`
- [x] Ad-hoc-DMG gebaut und geprüft: `AISM_VERIFICATION_RUN=1 scripts/make-dmg.sh`
  mit Exit 0, SHA-256 im
  [Sandbox-Protokoll](fresh-mac-check-2026-10-24.md); Skripte aus Commit
  `5d7ad5a`, Selbsttest `scripts/test-make-dmg.sh` (sein Laufergebnis steht
  nicht im Repository)
- [x] Frischer Mac in der Sandbox: `scripts/fresh-machine-check.sh` Exit 0,
  10 von 11 installergestützten Anbietern eingerichtet, Relay-Rundlauf,
  Deinstallation, echtes HOME unverändert; Vertragstest
  `scripts/test-fresh-machine-check.sh` Exit 0
  ([Protokoll](fresh-mac-check-2026-10-24.md), Commit `13ddc63`)
- [x] Grok-Session endet, wenn ihr Terminal schließt (B7): Commit `b42e26f`,
  `Tests/SessionSourceKitTests/B7GrokTerminalCloseTests.swift`
- [x] Keine persönlichen Pfade in Testfixtures: `git grep -n "/Users/<username>"`
  über `Sources`, `Tests` und `scripts` ohne Treffer (2026-10-24)

Schritte nur für den Owner, in dieser Reihenfolge:

1. [ ] DMG in einem neuen macOS-Benutzerkonto testen, Abschnitte 0 bis 7 des
   [Fresh-Mac-Runbooks](fresh-mac-runbook.md), Rückmeldung nach „What to send
   back“.
2. [ ] Live-Anmeldung je Anbieter aus den Einstellungen: Claude, Codex, Grok,
   Xiaomi MiMo (Hintergrund), Qwen, Kimi, Gemini, Kilo Code, Mistral, Meta
   Muse (Terminal), DeepSeek und Z.ai (Browserseite plus Einfügefeld);
   OpenRouter ist seit 2026-10-21 live geprüft. Wege in
   [provider-integrations.md](../guides/provider-integrations.md), Abschnitt
   „Browser-first sign-in audit“.
3. [ ] Apple Developer Program und Zertifikat „Developer ID Application“
   anlegen.
4. [ ] Notarisierung nach [distribution.md](distribution.md), Abschnitt
   „Notarization“: Zugangsdaten mit `notarytool store-credentials` im
   Schlüsselbund, `make-dmg.sh --developer-id … --notarize`, Prüfung auf einem
   zweiten Mac, Submission ID oben unter „Artefaktidentität“ eintragen.
5. [ ] Hosting von DMG und `.sha256` festlegen und Prüfsumme in den Release
   Notes wiederholen ([release-notes-0.1.0-beta.md](release-notes-0.1.0-beta.md)).
6. [ ] `release/v0.1-prep` nach `main` mergen und das geprüfte Bundle
   deployen (`scripts/rebuild-and-relaunch-app.sh`).

## Externe Gates

Siehe legal-approvals.md. Betreiber-, Privacy-, Anbieter-, Marken-, Support- und Credentialfreigaben sind offen.

## Aktuelle Entscheidung

**NO-GO für öffentliche Veröffentlichung.** Der Quellstand ist eine technische Beta. Zuerst ist das funktionale Gate offen; danach folgen Developer ID/Notarisierung, reale Release-/Installationsmatrix und externe Freigaben. Ein einzelner Fehlaktivierungsfall, UI-Hänger, Privatsymbol, unklare Datenverarbeitung oder offener P1 hält das No-Go aufrecht.
