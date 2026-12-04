# AISessionMonitor: Agent-Leitfaden

Privacy-first macOS-Menüleisten-App, die lokale KI-Coding-Sessions überwacht und
anzeigt, welche arbeiten, auf Eingabe warten, fertig, veraltet oder unsicher
sind, ohne Prompts oder Antworten zu speichern. Technischer Pre-RC: die lokal
automatisierbaren Teile sind umgesetzt, echte Provider-, Accessibility-, AppKit-
und macOS-Versions-Abnahmen stehen aus. Signing und Notarisierung kommen danach.

## Pflichtlektüre (nach Aufgabe)

- Vor jeder Code-Änderung: **[.github/copilot-instructions.md](.github/copilot-instructions.md)**,
  die Produkt- und Architektur-Invarianten in Kurzform. Wer nur eine Datei liest,
  liest diese.
- Bei Architektur- und Modulfragen: [docs/architecture/overview.md](docs/architecture/overview.md),
  Abhängigkeitskarte und vollständiger Datenfluss
- Bei Branch-, Test- und PR-Fragen: [CONTRIBUTING.md](CONTRIBUTING.md),
  Branch-Präfixe, Qualitätsgate, PR-Anforderungen
- Bei Fragen zum Reifegrad und zur Reihenfolge: [docs/improvement-and-mvp-plan.md](docs/improvement-and-mvp-plan.md)
  und die Statustabelle in [README.md](README.md)
- Bei Provider-Anbindung: [docs/guides/provider-integrations.md](docs/guides/provider-integrations.md)
- Bei Messwerten: [docs/release/current-technical-baseline.md](docs/release/current-technical-baseline.md)
- Bei Marken-, UI- oder Asset-Arbeit: [docs/design/typography.md](docs/design/typography.md)
  für das verbindliche Athelas-Vanguard-System
- Vor sicherheits- oder architekturrelevanter Arbeit: zuerst
  [docs/release/oss-release-decision-2026-12-04.md](docs/release/oss-release-decision-2026-12-04.md).

## Kernregeln

1. **Korrektheit vor Abdeckung.** Unsichere, mehrdeutige oder veraltete Evidenz
   darf nie als exakter Live-Status erscheinen. Das ist die oberste Regel des
   Projekts: eine Änderung, die die Abdeckung erhöht und diese Regel verletzt,
   hat das Produkt kaputt gemacht, auch wenn alle Tests grün sind. Im Zweifel
   `unknown` ausgeben, nicht raten.
2. **Die Datenschutzgrenze ist hart.** Prompttext, Antworttext, roher
   Benachrichtigungstext und dauerhaft gespeicherte vollständige Fenstertitel
   überschreiten die allowlisted Relay-Grenze nie. Keine Telemetrie, keine
   Cloud-Abhängigkeit, kein Auslesen fremder Anbieter-Tokens. Sessionverarbeitung
   bleibt auf dem Mac. Produkt-Netzaufrufe beschränken sich auf genau zwei
   explizit erlaubte, opt-in ausgelöste Flächen: erstens der in
   [ADR-021](docs/architecture/adr-021-provider-accounts-and-quota-sources.md)
   begrenzte Kontingentabruf (dokumentierte Balance- und Organisations-Endpunkte,
   nur mit einem vom Nutzer hinterlegten Schlüssel, nur wenn die
   Nutzungslimit-Übersicht oder die Einstellungen geöffnet sind, sowie der
   einmalige OpenRouter-OAuth-PKCE-Schlüsseltausch) und zweitens die in
   [ADR-027](docs/architecture/adr-027-zero-dependency-update-check.md)
   begrenzte, ausschließlich manuell ausgelöste Update-Prüfung gegen
   `https://aisessionmonitor.yannik-h-huber.de/latest.json` (ephemere HTTPS-Sitzung ohne
   Cookies, Cache, Version-, OS- oder Sprachkennungen, Ed25519-verifiziert,
   kein Hintergrund-Polling). Neue Anbieter kommen über den Katalog dazu,
   wenn Anmeldung und Kontingentquelle dokumentiert sind. Inoffizielle Endpunkte
   bleiben draußen. Ein Konto ohne dokumentierte Quelle darf angemeldet sein
   und zeigt dann, dass der Anbieter kein Kontingent bereitstellt. Sein
   Schlüssel wird gespeichert und nicht gesendet.
3. **Schichten bleiben getrennt.** `DomainCore` bleibt rein, deterministisch und
   frei von AppKit und Nebenläufigkeits-Infrastruktur. `UIModel` importiert kein
   AppKit. `AppCore` koordiniert auf dem Main Actor ohne eigene Plattform-UI.
   `AppKitUI` bleibt dünn. Veränderlicher Zustand fließt ausschließlich über den
   `SessionStore`-Actor und den geordneten Ingestion-Pfad.
4. **Schwächere oder ältere Evidenz überschreibt nie frischere, stärkere.**
   Mehrdeutige Fenstertreffer aktivieren nie automatisch ein Fenster.
5. **Persistenzformat nur mit Migration.** Formatänderungen brauchen eine
   explizite Migration plus Rückwärtskompatibilitätstests.
6. **Keine Fremdpakete.** `Package.swift` bleibt ohne Drittabhängigkeiten.
7. **Tests gehören dazu.** Änderungen unter `Sources/` brauchen normalerweise
   entsprechende Änderungen unter `Tests/`.
8. Lint/Build/Test muss vor jedem Commit grün sein:
   `scripts/lint-swift.sh --full && swift build --build-tests && swift test`.
   **Build-Warnungen gelten als Fehler.**
9. Sprache: Code, Kommentare, Dokumentation und Commit-Messages auf Englisch,
   Conventional Commits (`feat:`, `fix:`, `improve:`, `docs:`, `chore:`, …).
   Branch-Präfixe nach CONTRIBUTING.md, ein Branch pro zusammenhängendem Ergebnis.
10. **Niemals committen:** Prompts, Antworten, erfasste Fenstertitel, persönliche
    Pfade, Zugangsdaten, Signaturmaterial, generierte Build-Ausgaben, echter
    Nutzerzustand.
11. **Markentypografie ist Athelas + Vanguard.** Vanguard führt Marke, Titel,
    Navigation und Aktionen; Athelas trägt Kontext und Erklärung; System Mono
    ist technischen Werten vorbehalten. Keine Ersatzschrift als eine der beiden
    Familien ausgeben. Fontdateien erst nach dokumentierter Lizenz- und
    Einbettungsprüfung hinzufügen. Dasselbe gilt für Fremdmarken als
    Bilddateien, siehe [docs/design/provider-marks.md](docs/design/provider-marks.md).

## Beiträge und Pull Requests

- Arbeite in einem eigenen Feature- oder Fix-Branch nach [CONTRIBUTING.md](CONTRIBUTING.md)
  (ein Branch pro zusammenhängendem Ergebnis).
- Führe vor jedem Commit das vollständige Qualitätsgate aus Regel 8 aus
  (`scripts/lint-swift.sh --full && swift build --build-tests && swift test`)
  und stelle sicher, dass alle Checks grün und frei von Warnungen sind.
- Änderungen gelangen ausschließlich über reguläre Pull Requests und Reviews auf `main`.

## Grenzen für Worker-Sessions

Diese Bereiche fasst kein Agent unaufgefordert an:

- `scripts/create-local-signing-identity.sh` und der gesamte Distributionsweg.
  Signing und Notarisierung sind bewusst zurückgestellte Release-Gates.
- `scripts/deploy.sh`-artige Abläufe und alles, was ein Artefakt veröffentlicht.
- Die reale Host-Matrix für die Fenster-Korrelation lässt sich nicht am
  Schreibtisch abnehmen, sie braucht echte Systeme.
- Kein App-Start aus einem Worktree gegen die echten Provider-Konfigurationen.
  Manuelle Prüfungen laufen mit `--socket`, `--provider-home` und
  `--preferences-file` in einem Temp-Verzeichnis. `HOME` und
  `CFFIXED_USER_HOME` müssen ebenfalls ins Temp-Verzeichnis zeigen, denn die App
  ruft beim Start die installierten Provider-CLIs mit `--version` auf
  (`refreshProviderVersions`, `ProviderVersionDetector.detectAll`), und diese
  schreiben Nebendateien nach `$HOME`. Hooks zeigen seit
  2026-10-01 auf die feste Relay-Kopie neben dem Socket
  ([Relay-Pfad-Resilienz](docs/architecture/relay-path-resilience.md)), aber
  ein Worktree-Build übernimmt sonst trotzdem Login-Item, Bedienungshilfen und
  den Socket der echten Installation. Ein Worktree, aus dem noch ein Prozess
  läuft, wird nicht gelöscht.
- Präferenzen in Tests und manuellen Läufen gehen über `--preferences-file`
  in ein Temp-Verzeichnis, nie über cfprefsd. cfprefsd ignoriert `HOME` und
  `CFFIXED_USER_HOME`: jede Suite landet als echte Datei in
  `~/Library/Preferences`, und `removePersistentDomain` lässt sie leer liegen.
  `--preferences-suite` nur noch für Abnahmen am gepackten Bundle, nur mit dem
  Präfix `aism.sandbox.` (die CLI verweigert jeden anderen Namen) und danach
  `scripts/cleanup-preference-sandboxes.sh --apply`. Kein `rm` auf
  `~/Library/Preferences`, solange cfprefsd die Domäne hält, und nie eine
  Domäne, die ein laufender Prozess noch nutzt.

## Stand

Der maßgebliche Stand steht in der Statustabelle in [README.md](README.md),
in der [technischen Baseline](docs/release/current-technical-baseline.md) und
in der [OSS-Release-Entscheidung](docs/release/oss-release-decision-2026-12-04.md).
Keine `PLAN.md` mit erfundenen Coding-Tasks.

<!-- Keine Secrets, keine API-Keys, keine Zugangsdaten in diese Datei. -->
