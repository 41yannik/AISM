# Installation, Update und Deinstallation — Direct Beta 0.1

## Aktueller Freigabestatus

Es gibt derzeit **keinen öffentlichen Download**. Der Quellstand ist ein
technischer Pre-RC; reale Provider-, Accessibility-, AppKit- und
macOS-Versionsabnahmen sind offen. Das lokal erzeugte, ad-hoc oder mit einer
selbstsignierten Entwicklungsidentität signierte Bundle darf nicht öffentlich
verteilt werden. Erst ein Developer-ID-signiertes, notarisiertes und auf einem
sauberen System geprüftes Artefakt kann die folgenden Release-Schritte
erfüllen. Ausnahme seit der Owner-Entscheidung 2026-11-03: eingeladene
Beta-Tester erhalten das ad-hoc signierte DMG direkt vom Betreiber, mit der
Tester-Anleitung
(friends-beta-plan-draft.md Abschnitt 0).

## Installation eines künftig freigegebenen Builds

Öffentlich erscheint ein Build als DMG mit veröffentlichter SHA-256
(Owner-Entscheidung 2026-10-23 in [distribution.md](distribution.md), für den
öffentlichen Download am 2026-11-03 bestätigt). `scripts/make-dmg.sh` erzeugt beides
zusammen mit Buildmanifest und Standalone-Verifier
([distribution.md](distribution.md)).

1. DMG und `.sha256` nur von der Downloadseite verwenden.
2. Prüfsumme vergleichen:
   `shasum -a 256 -c AISessionMonitor-0.1.0.dmg.sha256`.
3. DMG öffnen und `AISessionMonitor.app` auf den Ordner „Applications“
   im Fenster ziehen.
4. Optional für technische Nutzer: Bundle und Manifest mit dem Verifier
   zuordnen, sofern beide mit dem Release veröffentlicht sind:

   ```bash
   ./verify-installed-build.sh \
     /Applications/AISessionMonitor.app \
     AISessionMonitor.build.json
   ```

   Der Verifier prüft die elf eigenständig beobachtbaren Manifestfelder,
   darunter Bundlewerte, beide Executable-Hashes, Architekturen, Signaturmodus
   und Designated Requirement; Details stehen im
   [Packaging-Leitfaden](../guides/packaging.md).
5. App starten. Der wiederaufnehmbare Erststart richtet die lokale Statusquelle
   ein, lässt Accessibility für den Fenstersprung ausdrücklich optional und
   führt einen sessionfreien Systemcheck aus. Dieser startet den gebündelten
   `aism-relay self-test`, sendet nur eine zufällige Health-Nonce durch den
   lokalen Unix-Socket, nutzt kein Netzwerk und legt keine Session an.
6. In Einstellungen → Anbieter je Tool die Zeile „Statusquelle“ prüfen.
   Unlesbare, unbekannte oder global deaktivierte Providerkonfiguration wird
   nicht überschrieben.

## Lokaler Entwicklungsbuild

Für lokale Arbeit baut `./scripts/rebuild-and-relaunch-app.sh` aus einem
eingecheckten paket-relevanten Quellstand, verifiziert zuerst unter
`dist/.staging`, beendet die alte Instanz geordnet und bestätigt anschließend
genau eine laufende `dist`-Instanz samt Socket-Selbsttest. Dieser Ablauf ist
kein Ersatz für Developer ID, Notarisierung oder Clean-Device-Abnahme.

## Manuelles Update 0.1.x

1. Neues freigegebenes DMG und seine Prüfsumme wie oben prüfen.
2. App beenden.
3. App unter `/Applications` ersetzen und starten.
   Bei einem ad-hoc signierten Build gilt die Bedienungshilfen-Freigabe nur
   für genau diesen Build ([distribution.md](distribution.md)): unter
   Systemeinstellungen → Datenschutz & Sicherheit → Bedienungshilfen prüfen,
   ob AISM noch erlaubt ist, und die Freigabe bei Bedarf neu erteilen. Ohne
   sie bleibt der Fenstersprung aus.
4. Einstellungen → Anbieter → „Statusquelle“ prüfen. Zeigt die Einbindung
   auf den alten Bundle-Pfad, repariert AISM sie bei der nächsten
   Statusprüfung selbst (`AppModel.refreshHealth`). Ein bewusst gesetzter
   Provider-Setup-Opt-out bleibt wirksam und wird nicht unbeaufsichtigt
   zurückgenommen.
5. Lokaler State und Einstellungen bleiben erhalten. Das aktuelle State-Schema
   ist V6 (`MonitorState.currentSchemaVersion`, `Sources/DomainCore/Model.swift:53`);
   Schemata V1 bis V5 werden beim Laden explizit nach V6 migriert
   (`Sources/Persistence/StateMigrator.swift:65-104`), die Originaldatei
   liegt danach als `state.v<N>-backup-<uuid>.json` neben `state.json`. Je
   historischem Schema gibt es eine eingefrorene synthetische Testdatei
   (`Tests/PersistenceTests/Fixtures/state-v1.json` bis `state-v6.json`), die
   der Matrixtest bei jedem Lauf nach V6 lädt. In 0.1 gibt es keinen
   eingebauten Updater.

## Downgrade auf eine ältere Version

Eine ältere Version kann einen State mit neuerem Schema nicht lesen
(`MigrationResult.newerSchema`). Sie verschiebt die Datei beim ersten Start
byteidentisch nach `state.newer-schema-v<N>-<uuid>.json` neben `state.json`
(`Sources/Persistence/FileStateStore.swift`, `preserveNewerSchema`) und
startet **ohne die bisherigen Sessions**; die Datei wird weder gelesen noch
verändert. Der leere Sessionstand ist also erwartbar, kein Fehler. Die Diagnose
(Einstellungen → Info, Zeile „Wiederherstellung") und `aism status` auf stderr
nennen den Grund und den Dateinamen. Wer zurück auf die neuere Version wechselt,
benennt die aufbewahrte Datei nach `state.json` zurück, solange die App
beendet ist; alternativ beginnt die neuere Version ebenfalls leer. Von jeder
Sicherungsart bleiben die fünf jüngsten Dateien erhalten, ältere werden beim
nächsten Anlegen einer Sicherung derselben Art entfernt.

Vor RC-Freigabe muss dieser Ablauf noch mit einer tatsächlich älteren
Developer-ID-Version auf einem sauberen Testkonto bestanden werden.

## Deinstallation

Die Bereiche werden bewusst getrennt und nichts davon ungefragt gekoppelt:

1. **Providerintegrationen:** Solange die App installiert ist, Einstellungen →
   Datenschutz → „Aus allen KI-Tools entfernen …“ ausführen. Vor dem Entfernen wird der Opt-out in
   der kanonischen App-Domain gespeichert, damit App und `serve` die
   Integrationen nach einem Neustart nicht wieder anlegen. Kann diese
   Entscheidung nicht sicher gespeichert werden, wird keine Providerdatei
   verändert. Entfernt werden nur AISM-markierte Einträge für Claude Code,
   Codex, Gemini CLI, Grok, Kimi Code, Qwen Code, OpenCode, MiMo Code, Muse
   Code, Cursor und Antigravity
   (`SettingsModel.removalProviderIDs`, `Sources/AppCore/SettingsModel.swift:363`);
   fremde Konfiguration bleibt erhalten.
2. **Sessiondaten:** Einstellungen → Datenschutz → „Sessiondaten
   löschen …“ ausführen.
3. **Start bei Anmeldung:** Einstellungen → Allgemein → „Beim Anmelden starten“
   ausschalten, solange die App noch installiert ist. Die App registriert sich
   als Anmeldeobjekt über `SMAppService.mainApp` und hebt die Registrierung
   dabei auf (`Sources/AppKitUI/SMAppServiceLoginItem.swift:24-27`). Bleibt nach
   dem Löschen der App trotzdem ein Eintrag stehen, lässt er sich in den
   Systemeinstellungen unter Allgemein → Anmeldeobjekte entfernen.
4. **App:** App beenden und `/Applications/AISessionMonitor.app` in den
   Papierkorb bewegen.

Optional verbleibende App-Einstellungen lassen sich mit
`defaults delete de.yannik.AISessionMonitor` entfernen. Panelposition und
Lockdatei liegen unter `~/Library/Application Support/AISessionMonitor/`.
Provider-Backups werden nie ungefragt gelöscht und sollten erst nach eigener
Prüfung entfernt werden.
