# Lokales Dateninventar — Phase E

**Stand:** 2026-08-08, Kontingentzeilen 2026-09-23, Versandzeile korrigiert 2026-09-26, Löschpfad, Relay-Spool und Diagnosebericht 2026-10-02, geplante Kontenzeilen 2026-10-09
**Geltung:** kostenlose Direct-Beta 0.1, Laufzeitminimum macOS 14 (Audit vom
29.07.2026), automatisierte Suite zuletzt auf macOS 27.0.1 (03.11.2026), Realsystemprüfungen nur auf macOS 26
**Netzwerk:** keine Produkttelemetrie, kein Cloud-Backend. Kontingentabruf nur
für `api.deepseek.com`, `api.moonshot.ai` und `openrouter.ai` sowie, nur mit
einem vom Nutzer hinterlegten Admin- oder Management-Schlüssel,
`api.anthropic.com`, `api.openai.com` und `management-api.x.ai`, ausgelöst
wenn der Nutzer die Nutzungslimit-Übersicht oder die Einstellungen öffnet
(ADR-021, Ergänzung 2026-10-08).
Im selben Moment fragt AISM bei angemeldetem Codex das installierte
`codex app-server` nach den Limits; Codex verbindet sich dafür mit seiner
eigenen Anmeldung, AISM liest kein Token und öffnet keine Verbindung
(ADR-021, Ergänzung 2026-10-07).

## Inventar

| Daten | Zweck/Quelle | Speicherort | Aufbewahrung | Löschpfad |
|---|---|---|---|---|
| Provider- und Sessionkennung | Zuordnung eines lokalen Client-/Adapterereignisses | `state.json` | live; geschlossene Sessions werden nach 24 h entfernt: beim Start, bei jedem angewandten Ereignis und im Maintenance-Lauf alle 30 min | Einstellungen → Info & Datenschutz → Sessiondaten löschen |
| Optionale Parent-Sessionkennung, Evidenzquelle und Konfliktmarker | ausschließlich provider-gemeldete, geordnete Subagent-Zuordnung; opaque, längenbegrenzt, keine Inhaltsableitung | `state.json` | wie Session | gleicher Löschpfad |
| Status, Attention, Liveness, Confidence, feste Ereignisart | erklärbarer Sessionstatus; allowlisted Hooks/Systemereignisse | `state.json` | wie Session; History max. 32 Einträge | gleicher Löschpfad |
| CWD/Projektpfad, TTY | Projektanzeige und Korrelation; Hookmetadaten | `state.json` | wie Session | gleicher Löschpfad |
| PID, Parent-PID, Prozessbaum, Prozessstartzeit | PID-reuse-sichere Liveness/Korrelation | `state.json` | wie Session; Prozessbaum max. 64 PIDs | gleicher Löschpfad |
| Ereignis-ID, Zeitstempel, Apply-Sequenz | Idempotenz, Reihenfolge, Dauer | `state.json` | Event-ID-FIFO max. 512; übrige Werte wie Session | gleicher Löschpfad |
| WindowToken, Workspace-Hash, AX-Element | sichere Live-Fensterzuordnung | nur RAM; rohes AX-Element nur AccessibilityKit | bis Hostende, Trust-Entzug oder Appende | automatisch; nicht persistiert |
| Session-Anzeigelabel | vom Provider selbst vergebener Chat-/Thread-Titel (z. B. Claude `aiTitle`), nie Prompt- oder Antworttext | nur RAM (`SessionLabelCache`); nie in `state.json` | bis Prozessende | automatisch; nicht persistiert |
| Socketdiagnostik/Health | lokaler Betriebszustand | RAM; Diagnoseansicht | bis Prozessende | App beenden |
| Diagnosebericht (Support-Export) | nur auf Klick „Kopieren“ oder „Sichern …“ im Diagnosefenster; allowlistete Zeilen (`DiagnosticsExport.swift`): App-Version, Build, Quellstand, OS-Version, Architektur, Kanalzustände, Zähler, Pfade mit `~` statt Home-Verzeichnis. Andere Nutzerpfade, E-Mail-Adressen, Bearer-Werte und schlüsselartige Zeichenfolgen werden durch `<entfernt>` ersetzt; keine Prompts, Antworten, Fenstertitel, Session-Arbeitsverzeichnisse, Tokens oder Kontonamen | Zwischenablage oder die vom Nutzer gewählte Datei; AISM behält keine Kopie | liegt beim Nutzer | Zwischenablage überschreiben, Datei löschen |
| Panelposition und Display-UUID | gewünschte Panelposition | `panel-position.json` neben State | bis manueller Dateilöschung | App beenden, Datei entfernen |
| Hotkey, Hotkey deaktiviert, Onboarding-Seite (drei Seiten, Schlüssel unverändert, alte Werte werden beim Lesen migriert), Onboarding abgeschlossen | Nutzereinstellungen | UserDefaults-Domain `de.yannik.AISessionMonitor` | bis Reset der App-Einstellungen | `defaults delete de.yannik.AISessionMonitor` |
| Claude-Hookkonfiguration | lokale Ereignisweiterleitung | `~/.claude/settings.json` | bis „Hooks entfernen“ | Einstellungen → Integration → Entfernen |
| Hook-Backups, vor dem 18.08.2026 angelegt | sichere Wiederherstellung vor Installeränderung | `~/.claude/settings.backup-<stamp>-<uuid>.json` | keine automatische Löschung; ausdrücklich außerhalb der Kappung (Entscheidung E3) | nach manueller Prüfung manuell entfernen |
| Hook-Backups, seit dem 18.08.2026 angelegt | dasselbe | `~/.claude/settings.aism-backup-<stamp>-<uuid>.json` und je Provider analog | die fünf jüngsten je Zieldatei; ältere werden beim nächsten ändernden Schreibvorgang entfernt | automatisch, plus manuell |
| Claude-Abo-Fenster | Restlimit-Balken in der Hoverkarte; ausschließlich `minutes`, `usedPercent`, `resetsAt` und `observedAt` als Zahlen, geschrieben von `aism statusline` aus der offiziellen Claude-Code-Status-Line | `~/.config/ai-session-monitor/quota/claude-code.json` (`0600`) | wird bei jedem Status-Line-Update ersetzt; die Nutzungslimit-Übersicht zeigt den zuletzt gemeldeten Wert unabhängig vom Alter und nennt ab fünf Minuten den Stand (`AccountsModel.swift:405-411`, ADR-021 Entscheidung 6), die Hoverkarte zeigt ihn höchstens 15 min nach `observedAt` (`AppModel.swift:193`, `:693-695`) | **nicht** vom Sessiondaten-Löschpfad erfasst; Datei manuell entfernen oder Hooks deinstallieren |
| API-Schlüssel für Konten | vom Nutzer in Einstellungen → Anbieter eingegeben (DeepSeek, Kimi, OpenRouter, Qwen, Gemini, Mistral, Z.ai). Gesendet wird nur der Schlüssel von DeepSeek, Kimi und OpenRouter, und nur als Bearer-Header an den jeweils dokumentierten Endpunkt (`api.deepseek.com/user/balance`, `api.moonshot.ai/v1/users/me/balance`, `openrouter.ai/api/v1/key`, ADR-021). Qwen, Gemini, Mistral und Z.ai haben keinen dokumentierten Endpunkt; ihr Schlüssel bleibt im Schlüsselbund und wird nicht gesendet | macOS-Schlüsselbund, generisches Passwort, Dienst `de.yannik.AISessionMonitor.accounts`, Konto-Attribut gleich der Konto-ID, nur dieses Gerät | bis „Entfernen“ im Schlüsseldialog | Einstellungen → Anbieter → Schlüssel ändern → Entfernen; nicht vom Sessiondaten-Löschpfad erfasst |
| Admin- und Management-Schlüssel für Organisationen (optional) | vom Nutzer im Detaildialog eines Kontos hinter „Admin-Schlüssel hinterlegen …“ eingegeben (Claude, Codex, OpenRouter, Grok), bei Grok zusätzlich die Team-ID. Gesendet wird nur der Schlüssel an den dokumentierten Endpunkt des Anbieters (`api.anthropic.com/v1/organizations/cost_report` als `x-api-key`, `api.openai.com/v1/organization/costs`, `openrouter.ai/api/v1/credits` und `management-api.x.ai/v1/billing/teams/<team>/prepaid/balance` als Bearer-Header), nur solange Übersicht oder Einstellungen offen sind. Antworten werden zu Beträgen reduziert; Rechnungs- und Zahlungsfelder werden verworfen (ADR-021, Ergänzung 2026-10-08) | macOS-Schlüsselbund, derselbe Dienst, Konto-Attribut `<id>#admin` und bei Grok `<id>#admin.team`, nur dieses Gerät | bis „Entfernen“ im Abschnitt Organisation des Detaildialogs | Einstellungen → Anbieter → Details bzw. Verbinden → Organisation → Entfernen; löscht nur diese beiden Einträge, nicht vom Sessiondaten-Löschpfad erfasst |
| Kontingentwerte und Anmeldestatus | Nutzungslimit-Übersicht im Panel; nur Zahlen (Prozent, Beträge, Resetzeit) und feste Planlabels, keine E-Mail oder Organisation aus `claude auth status` | nur RAM (`AccountsModel`) | bis Prozessende | automatisch; nicht persistiert |
| Anmeldeskripte | startet die Login-Befehle der Anbieter-CLIs im Terminal | temporäres Verzeichnis `AISessionMonitor-login/login-<konto>.command` (`0700`), enthält nur CLI-Pfad und Login-Befehl | bis zur Bereinigung des temporären Verzeichnisses | automatisch durch macOS |
| State-Migrations-/Quarantäne-Sidecars | Recovery beschädigter, alter oder von einer neueren Version geschriebener States | neben `state.json` (`state.v…-backup-…json`, `state.corrupt-…json`, `state.repaired-…json`, `state.newer-schema-v…-…json`) | die fünf jüngsten je Art; ältere derselben Art werden beim nächsten Anlegen einer Sicherung entfernt (`BackupRetentionPolicy`) | werden vom Sessiondaten-Löschpfad mit entfernt |
| Relay-Spool | Überlauf-Puffer: Hookereignisse, die die laufende App nicht erreichen konnten oder über dem Verarbeitungsbudget lagen; dieselbe allowlistete Wire-Zeile wie über den Socket, keine Prompt- oder Antwortdaten | `<socketpfad>.spool.ndjson` (Modus `0600`), während des Leerens `<socketpfad>.spool.ndjson.draining` | gedeckelt auf 1 MiB (`EventSpool.swift`, `maxBytes`); bei Überlauf wird die neueste Zeile verworfen. Der Host leert es beim Start und danach alle 60 s (`HostPumps.swift`, `startInitialSpoolDrain`); die `.draining`-Datei wird nach dem Leeren entfernt (`EventSpool.finishDraining`) | Sessiondaten löschen (`EventSpool.removeAll`, `ServerHost.swift:258-259`) |
| Integrations-Auditsätze | Nachvollziehbarkeit jeder unbeaufsichtigten Reparatur; feste Zustands- und Ergebniskennungen (`brokenTarget.missing`, `repaired`, `failed.<grund>`), Auslöser, Zeitstempel und der reine Dateiname einer Sicherungskopie | `integration-audit.json` neben `state.json` | Ringpuffer, max. 20 Sätze | Sessiondaten löschen (regular file, exact basename) |
| Shadow-Vergleichssätze | Rollout-Gate für die Fusion-Projektion; ausschließlich Zähler (verglichene Sessions, Abweichungen je Klasse) und Zeitstempel | `fusion-shadow.json` und `fusion-shadow-codex.json` neben `state.json` | Ringpuffer, max. 100 Sätze | Sessiondaten löschen (regular file, exact basename) |
| Navigationsergebnisse | Diagnose des Fenstersprungs; stabile Hostprofil- und Kanalkennung, Ergebnis- und Fehlerklasse, roher AX-Fehlercode, Latenz und Versuchszahl | `navigation-outcomes.json` neben `state.json` | Ringpuffer | Sessiondaten löschen (regular file, exact basename) |

## Geplant, nicht umgesetzt (Ergänzungen 2026-10-09, freigegeben)

Die Ergänzungen 2026-10-09 von ADR-021 (zwei Methoden pro Konto, mehrere
Konten pro Anbieter, OpenRouter-PKCE) und ADR-020 (Abrechnung pro Session)
hat der Betreiber am 2026-10-09 freigegeben. Der Code speichert noch nichts davon.
Mit der Umsetzung kommen diese Zeilen in die Tabelle oben:

| Daten | Zweck/Quelle | Speicherort | Aufbewahrung | Löschpfad |
|---|---|---|---|---|
| API-Schlüssel neben einer CLI-Anmeldung | vom Nutzer eingegeben für Claude, Codex, Grok, MiMo, Kilo; nur der Codex-Schlüssel wird auf ausdrücklichen Wunsch per stdin an `codex login --with-api-key` übergeben, kein anderer wird gesendet | macOS-Schlüsselbund, derselbe Dienst, Konto-Attribut `<id>#key` | bis „Entfernen“ | Detaildialog → Entfernen; nicht vom Sessiondaten-Löschpfad erfasst |
| Schlüssel weiterer Konten | wie die Zeilen oben, je Konto | Konto-Attribut `<id>@<n>` plus Slot (`claude@2#key`, `claude@2#admin`, `deepseek@2`) | bis „Entfernen“ oder Entfernen des Kontos | Entfernen des Kontos löscht nur dessen eigene Einträge |
| OpenRouter-Schlüssel aus der PKCE-Anmeldung | Austausch des Codes bei `POST https://openrouter.ai/api/v1/auth/keys`; der Code-Verifier liegt nur im RAM während der Anmeldung | Schlüsselbund, Konto-Attribut `openrouter` bzw. `openrouter@<n>` | bis „Entfernen“ | wie API-Schlüssel |
| Kontenregister | Anbieter-ID, Kontonummer, vom Nutzer getippte Bezeichnung, Kontoordner, Herkunft (von AISM angelegt oder übernommen) | UserDefaults-Domain `de.yannik.AISessionMonitor`, versionierter Schlüssel | bis Entfernen des Kontos | Entfernen des Kontos; `defaults delete` |
| Kontoordner | von AISM angelegte Wurzel für die Anmeldung eines weiteren Kontos; enthält die eigenen Dateien des Anbieter-Clients, die AISM nicht liest | `~/.config/ai-session-monitor/accounts/<anbieter>-<n>` | bis Entfernen des Kontos | Entfernen des Kontos bietet das Löschen nur für von AISM angelegte Ordner an |
| Konto-Hash und Präsenzbits | Zuordnung einer Session zu einem Konto und Beleg, ob eine Schlüssel-Umgebungsvariable gesetzt war: `SHA-256(Kontoordner)` auf 16 Hex gekürzt und je Variable ein Bit, nie ein Wert, Pfad oder Schlüssel | Wire-Ereignis und `state.json` (Metadatenevidenz) | wie Session | Sessiondaten löschen |
| Abrechnungsbeleg pro Claude-Session | `hasRateLimits` und die Fenster als Zahlen je `session_id`, von `aism statusline` geschrieben | Kontingentverzeichnis der jeweiligen Kontowurzel | wird bei jedem Status-Line-Update ersetzt | Datei entfernen oder Hooks des Kontos deinstallieren |

Kontobezeichnung und Kontoordner verlassen die App nie: nicht im Wire, nicht in
`state.json`, nicht in Logs oder im Diagnosebericht. Die Präsenzbits werden eine
zweite Ausnahme mit fester Form neben dem Host-Locator (siehe unten).

## Strukturell ausgeschlossene Inhalte

Das Wire- und State-Modell besitzt keine Felder für Prompts, Antworten, Transcriptinhalte, Umgebungsvariablen, API-Schlüssel oder rohe Fenstertitel. Ein roher Fenstertitel darf ausschließlich flüchtig im prozesslokalen `AXWindowRegistry` liegen, um eine WindowServer-ID später mit dem fokussierten AX-Element beziehungsweise einem exakten Fenstermenüeintrag zu verbinden; er wird bei Trust-Entzug, Hostende oder Appende verworfen.

Der Codex-Lokaladapter fragt transient ab, welcher lokale `codex`-Prozess eine
der bereits eingegrenzten Rollout-Dateien offen hält. Dabei wird kein
Transkriptinhalt gelesen und kein zusätzlicher Dateipfad persistiert; aus der
Zuordnung überleben ausschließlich PID, Prozessstartzeit und Prozessbaum in
den oben inventarisierten Feldern. Die Zuordnung wird höchstens fünf Sekunden
im RAM gehalten.

**Ausnahme mit fester Form: der Host-Locator.** Zwei Felder leiten sich aus
Umgebungsvariablen ab, ohne eine davon zu speichern:

- `hostProgram` ist eine **Klassifikation** aus einem geschlossenen Vokabular
  (`appleTerminal`, `iterm`, `vsCodeFamily`, `wezterm`, `kitty`, `tmux`,
  `ghostty`, `alacritty`, `warp`). Ein unbekannter Wert wird abgelehnt, nicht
  gespeichert.
- `hostWindowToken` ist entweder `"<klasse>:<16 Hex>"` aus dem SHA-256 der
  hostseitigen Sessionvariable, oder `"<klasse>:<Ziffern>"` für eine Pane-ID,
  die eine Host-CLI wörtlich braucht. `VSCODE_IPC_HOOK_CLI` ist ein lebender
  IPC-Socketpfad und `TMUX` enthält einen Serversocket: beide sind Handles und
  werden **ausschließlich gehasht** übertragen. Der Hash erhält die
  Unterscheidungskraft (gleiches Fenster, gleiches Token) ohne den Handle.
  Die Pane-Form ist auf höchstens zehn Ziffern begrenzt und kann dadurch
  strukturell weder Pfad noch Geheimnis tragen.

Beides wird an der Wire-Grenze in `HookEventMapper` gegen diese Formen geprüft;
alles andere wird abgelehnt. Aufbewahrung wie die übrige Sessionmetadaten:
bis zum Purge der beendeten Session. Der Relay liest eine benannte Allowlist. Ein Fenstertitel existiert nur flüchtig innerhalb von AccessibilityKit; außerhalb davon überlebt höchstens ein Hash eines bestätigten lokalen Verzeichnispfads. Der lokale Selbsttest überträgt nur eine zufällige Nonce und persistiert sie nicht.

Das Hoverfenster erzeugt keine zusätzlichen Daten. Es projiziert ausschließlich
bereits vorhandene Status- und Metadaten: Statusdauer, Provider, Sitzungsalter,
letzte Bestätigung, gekürzte Sessionkennung, Projekt,
optionales TTY, ungesehene Aufmerksamkeit und Verlässlichkeit. Es kann daher
keine Gesprächsinhalte „nachladen“ oder anzeigen.

## Löschpfad der Diagnosedateien (Stand 2026-10-02, aus dem Code geprüft)

„Sessiondaten löschen“ entfernt neben den Sidecars auch die vier
Diagnosedateien neben `state.json`. `FileStateStore.clearRetainedSessionData`
(`Sources/Persistence/FileStateStore.swift:190`) löscht Geschwisterdateien über
den Stamm des State-Dateinamens (`state.v…-backup-…`, `state.corrupt-…`,
`state.repaired-…`, `state.newer-schema-v…-…`; `BackupRetentionPolicy.kind`)
und zusätzlich über die exakte Namensliste
`ownedDiagnosticBasenames` (`FileStateStore.swift:180-185`:
`integration-audit.json`, `fusion-shadow.json`, `fusion-shadow-codex.json`,
`navigation-outcomes.json`). Nur reguläre Dateien des eigenen Benutzers werden
entfernt, Symlinks und andere Namen bleiben unberührt. Danach folgt
`additionalCleanup` (`SessionStore.swift:325`), das im App-Host
(`ServerHost.swift:258-261`) das Relay-Spool und das Integrations-Audit
nochmals entfernt. Die Tests `PersistenceTests.swift:300-314` decken die
Namensliste und ein Lookalike (`integration-audit.json.bak`) ab.

Eine frühere Fassung dieses Abschnitts (2026-08-18) behauptete das Gegenteil
(drei Logs außerhalb des Löschpfads). Das war nach dem Code vom 2026-10-02 nicht
mehr richtig; die Zeilen der Tabelle oben sind maßgeblich.

Nicht vom Löschpfad erfasst bleibt nach dem Code alles, was weder zum
State-Dateistamm noch zur Namensliste gehört: `panel-position.json` neben dem
State, die Claude-Abo-Fenster-Datei, der Schlüsselbund-Eintrag, die
Hook-Konfiguration und ihre Backups, UserDefaults und das optionale Timing-Log.

## Löschsemantik

`SessionStore` ist der serialisierte Barrier-Punkt. Die Löschung entfernt zuerst ausschließlich eigene State-History-Sidecars, ersetzt danach `state.json` atomar durch `MonitorState.empty` und publiziert erst nach erfolgreicher Persistenz den leeren UI-State. Bereits eingereihte Events werden vor der Löschung verarbeitet; neue reale Hookevents dürfen danach wieder einen neuen State anlegen. Der Socket muss deshalb nicht unterbrochen werden. Hooks, Panelposition und UserDefaults bleiben bewusst erhalten.

## Nachweise

- `CLIEndToEndTests` injiziert `SECRET-PROMPT` und prüft, dass es nicht im State erscheint.
- Socket- und CLI-Selbsttests prüfen, dass eine Probe weder Sessionstate noch Eventzähler oder State-Datei verändert.
- `WindowCandidateBuilderTests` prüft, dass markierter Titeltext die Privacy-Grenze nicht überschreitet.
- `PersistenceTests.testClearRetainedSessionDataRemovesOnlyOwnedHistoryAndEmptiesState` prüft State und Sidecars sowie den Schutz fremder Dateien.
- `SessionStoreTests` prüft Persist-before-publish und den Fehlerfall ohne falsche UI-Erfolgsmeldung.
- Retention: `SessionStore.closedRetention == 24 * 60 * 60`; Init-, Apply- und ereignisunabhängiger Maintenance-Purge besitzen Grenztests.
- Obergrenze: `SessionCapPolicy.maxSessions == 2048` gilt für Schreiben und Laden gleich. Der Writer verdrängt zuerst beendete, dann als veraltet eingestufte Sessions; eine Datei oberhalb der Grenze wird beim Laden repariert (Sicherung, gemeldete Schlüssel), nicht mehr komplett in Quarantäne gestellt. Round-Trip-Tests bei 2047, 2048 und 2049 in `PersistenceTests`.

Diese Datei ist das technische Inventar. Sie ersetzt keine extern freizugebende Datenschutzerklärung.
