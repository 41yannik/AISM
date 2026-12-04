# Funktionale Abnahme — 2026-07-22

## Referenzsystem

- Gerät/Chip/RAM: Apple Silicon, arm64, 8 GiB
- macOS/Build: 26.5.2 / 25F84
- Xcode/Swift: Xcode 26.6 (17F113) / Swift 6.3.3
- App-Version/Build/Kanal: 0.1.0 / 1 / Direct-Beta
- App-ZIP-SHA-256: `487fd214627f2a66aceaa1ed2a40e2a61b3b3384bb4d4bf7b7268dafadb3b74f`
- ZIP-Größe: 896145 Bytes
- Signatur: ad hoc, Hardened Runtime, arm64, Bundle-ID `de.yannik.AISessionMonitor`
- CodeDirectory-Hash: `dc1a7e9417687cdba4657539ed3acfe30eaf7ae7`
- getesteter Git-Commit/Branch: `2f40785311ea2061a216e07ff77ebcefce639a8b` / `codex/phase-e-functional-acceptance`
- Worktree beim T1-Start und nach Paketierung sauber: ja
- Cursor-Version/Pfad: 3.9.16 / `/Applications/Applications/Cursor.app`
- Terminal-Version: 2.15 (Build 470.2)
- installierte Provider-CLIs: Claude Code 2.1.211, Codex 0.144.1, Kimi Code 0.27.0
- nicht installierte Provider-CLIs: Gemini, Grok, Qwen, Mistral Vibe
- freier Speicher zu T0: 26 GiB
- AX erteilt: nicht für dieses neu gebaute Referenzbundle verifiziert
- Tester: Codex im angemeldeten Benutzerkonto; kein separates lokales Testkonto

## Ergebnis

- Technisches Gate: **bestanden**; sauberer Commit, Clean-Build, Suite, Paket und statische Prüfungen grün
- Providergate: **begrenzt**; Claude und Codex teilweise real verifiziert, weitere Provider nur Adapterstufe oder blockiert
- Navigationsgate: **Blocked**; keine reale AX-/Hostmatrix im separaten Testkonto
- UI-/Accessibility-Gate: **Blocked**; keine vollständige manuelle UI-, VoiceOver-, Login-Start- und Darstellungsabnahme
- Performancegate: **teilweise bestanden**; Offline-Relay deutlich im Ziel, Hook-to-UI/AX/Idle-Ressourcen nicht vollständig gemessen
- Gesamtentscheidung: **No-Go für ein vollständiges funktionales Go**; belastbarer technischer Zwischenstand ohne im Lauf gefundenen P0/P1 im automatisierten und isolierten Umfang

## Durchgeführte Korrekturen

1. Der Grok-Mapper akzeptiert die nativen camelCase-Felder `hookEventName`, `sessionId`, `workspaceRoot` und `notificationType`, nur für Provider `grok`. Widersprüchliche Doppelbelegungen werden verworfen; Prompt-/Transcript-Inhalte bleiben redigiert.
2. App-Präferenzen können über `--preferences-suite` vollständig isoliert werden. `--settings` bleibt eindeutig der Claude-Konfigurationspfad.
3. Zweitinstanz- und Startfehler werden in der App über einen lokalisierten, sichtbaren Dialog gemeldet statt nur auf `stderr`.
4. Die Ausführungsanleitung erzwingt Testkonto, saubere Quellbaseline, Ad-hoc-Referenzpaket, Hash-Neustart nach Änderungen und aktuelle statt fest codierter Clientversionen.
5. Der ungültige Permissiontest mit einem eigenen `0500`-Verzeichnis wurde durch echte Start- und Laufzeitfehlerfälle ersetzt.
6. Codex- und Grok-Hookverträge sowie deren Grenzen wurden an den aktuellen offiziellen Dokumentationsstand angepasst.

## Fallprotokoll

### T0 — Umgebung

- Ergebnis: **Pass**
- Tatsächlich installiert und versioniert: Claude, Codex, Kimi, Cursor und Terminal.
- Blockiert: Gemini, Grok, Qwen und Vibe sind nicht installiert; für Llama ist kein konkreter lokaler Host festgelegt.
- Ein separates lokales Testkonto fehlt. Alle Fälle, die produktive Preferences, Hooks, AX, Login-Start oder Datenlöschung verändern würden, bleiben deshalb blockiert.

### T1 — Build, Tests und Paket

- `swift package clean`: **Pass**
- `swift build --build-tests`: **Pass**, 24,41 s, keine Compilerwarnung
- `swift test --skip-build`: **Pass**, 385 Tests, 0 Fehler, 4,822 s
- Releasebuild/Paket: **Pass**, 13,64 s, keine Compilerwarnung
- `codesign --verify`: **Pass**; `Signature=adhoc`, Runtime aktiv
- Bundle-Metadaten: **Pass**; Version 0.1.0, Build 1, Minimum macOS 13.0
- Private-API-Suche nach `_AXUIElementGetWindow` und `@_silgen_name`: **Pass**, 0 Treffer
- `git diff --check`: **Pass**
- Formales Gate: **Pass**; der Arbeitsstand wurde ohne Reset oder Stash in getrennte Funktions-, Build- und Dokumentationscommits überführt und anschließend sauber neu geprüft.

### T2/T7 — Isolierte App-, State- und Recovery-Smokes

- Fallverzeichnis: `/tmp/aism-clean-acceptance-TPwKsn`
- Appstart mit eigenem Socket, State, Claude-Settings und Preference-Suite: **Pass**
- Socketmodus: `srw-------`; Statemodus: `-rw-------`
- Synthetischer Pfad mit Leerzeichen: **Pass**; Projektname `Projekt Alpha` wurde abgeleitet
- Beenden: **Pass**; isolierter Socket wurde entfernt
- syntaktisch beschädigter State: **Pass**; `state.corrupt-<UUID>.json`, Modus `0600`, neuer leerer Schema-v2-State
- State mit `schemaVersion: 999`: **Pass**; separates `0600`-Sidecar und konservativer leerer Schema-v2-State
- Startpfad wirklich nicht beschreibbar: **Blocked**, da dafür das separate, administrativ vorbereitete Testkonto fehlt
- sichtbarer Laufzeitfehler `atomicReplaceFailed`: **Blocked**; automatisierte Storetests bestehen, die vorgeschriebene reale Diagnoseansicht wurde nicht ersetzt
- sichtbarer Zweitinstanzdialog: **Blocked**; Serverexklusivität ist automatisiert grün, der neue Modalzustand wurde ohne UI-Testkonto nicht als manueller Pass gewertet
- Temporäre Preference-Domains wurden nach den Läufen gezielt gelöscht. Das Fallverzeichnis bleibt zur Sichtprüfung erhalten.

### T3 — Claude Code 2.1.211

- Konfiguration: ausschließlich `/tmp/aism-clean-acceptance-TPwKsn/config/claude-provider.json`
- Relay: temporärer Wrapper auf das eingefrorene Bundle und den isolierten Socket
- Hookinstallation: **Pass**; acht verwaltete Ereignisse, `disableAllHooks=false`, keine Benutzerdatei verändert
- Realer Promptlauf: **Pass**, Exit 0, Antwort `OK`
- Real beobachteter Pfad: `SessionStart` → `UserPromptSubmit` → `Stop` → `SessionEnd`
- State: Provider `claude-code`, exakte Hookevidenz, Turn beendet, Session durch `sessionEnd` geschlossen
- Privacy-Marker: **Pass**, 0 Treffer im isolierten und normalen AISM-State
- Permission-, Fehler-, Unterordner-, Parallelitäts-, Offline- und Drei-Minuten-Fälle: **Blocked** beziehungsweise nicht in diesem sicheren Teillauf angeboten
- Behauptungsstufe: **B teilweise real verifiziert**, noch kein vollständiges T3-Gate

### T4 — Codex 0.144.1

- Hooks-Feature: stabil und standardmäßig aktiv; für den Lauf explizit aktiviert
- Konfiguration: ausschließlich Session-Overrides mit dem geprüften temporären Wrapper; `--ignore-user-config`, `--ignore-rules`, `--ephemeral`, Read-only-Sandbox
- Hookvertrauen: nur für diesen geprüften Lauf mit `--dangerously-bypass-hook-trust` umgangen; es wurde kein Projektvertrauen dauerhaft erteilt
- Realer Promptlauf: **Pass**, Exit 0, Antwort `OK`
- Real beobachteter Pfad: `SessionStart` → `UserPromptSubmit` → `Stop`
- State: Provider `codex`, Turn beendet, Liveness weiterhin live/stale-fähig; kein nicht angebotenes `SessionEnd` erfunden
- Privacy-Marker: **Pass**, 0 Treffer im isolierten und normalen AISM-State
- `PermissionRequest`: **Blocked**; `codex exec` lief trotz gesetzter Option mit Approval `never`, der interaktive Lauf verlangte dauerhaftes Projektvertrauen und wurde abgebrochen
- Codex gab nicht blockierende Cache-/State-DB-/Plugin-Katalog-Warnungen aus; der Hook- und Modelllauf endete erfolgreich
- Behauptungsstufe: **B teilweise real verifiziert**, noch kein vollständiges Codex-Gate

### T4 — weitere Provider

- Kimi Code 0.27.0: **Blocked**; installiert, aber keine sichere dokumentierte Konfigurationsisolierung im CLI-Aufruf und kein Testkonto für die reale Beta-Hookkonfiguration
- Gemini, Grok, Qwen und Vibe: **Blocked**, CLI nicht installiert
- Llama: **Blocked**, kein konkreter lokaler Host ausgewählt
- Adapterkatalog: **Pass**; acht kanonische IDs und ehrliche Coverage-Stufen werden ausgegeben
- Grok-nativer Wirepfad: **Pass auf Adapterstufe** durch Mapper- und Relay-End-to-End-Regressionstest, nicht als realer Clientlauf behauptet

### T5/T6 — Navigation, UI und Accessibility

- Ergebnis: **Blocked**
- Begründung: Für das nach der Korrektur neu erzeugte Bundle wurde weder AX im separaten Testkonto erteilt noch die 13-Fall-Hostmatrix, VoiceOver, Login-Start, Spaces/Displays oder visuelle Zustände manuell durchgeführt.
- Automatisierte AX-Vertrags-, Window-Resolution-, Panel-, Hotkey- und Settings-Tests waren Bestandteil der damaligen 385 grünen Basistests, ersetzen dieses Gate aber ausdrücklich nicht.

#### Nachprüfung Onboarding 2.0

- Folgeartefakt: ZIP-SHA-256
  `4157c032e006a702202af2fd55875780805162f89b822722632043e343e551ca`,
  CDHash `130cdd4c6c79cefca41ad5b3fd7513a7110bbd3d`.
- Clean-Build und vollständige Suite: 412 Tests, 0 Fehler. Der lokale
  Fenstercheck bestätigte 780 × 640 Punkte und die Reparaturansicht samt
  Bundle-Pfad, beiden Prüfaktionen und Skip-Aktion vollständig im sichtbaren
  443 × 372 Punkte großen Inhaltsbereich.
- Der auf den Screenshots sichtbare aktive macOS-Schalter bei gleichzeitigem
  AX-Status `false` wurde auf die wechselnde Ad-hoc-Signatur zurückgeführt:
  `TeamIdentifier=not set`, Designated Requirement nur per aktuellem CDHash
  und `0 valid identities found` im lokalen Schlüsselbund.
- Damit verweist der sichtbare Systemeintrag nach einem Neubau auf den alten
  Build. `AXIsProcessTrusted()` bleibt die einzige Systemwahrheit; ein
  vorgetäuschter manueller Grant wurde ausdrücklich nicht ergänzt.
- Das Onboarding erkennt Ad-hoc-Signaturen nun selbst, erklärt den Stale-Eintrag
  sofort und zeigt den exakten Bundle-Pfad. Eine später echte Freigabe
  überschreibt weiterhin einen gespeicherten Skip-Zustand.
- Die visuelle Nachprüfung führte zu einem Schwarz-Weiß-Glas-System ohne
  Cyan-/Grün-Akzente, Mono-Eyebrows oder Voice-/Waveform-Motiv. Rot, Gelb und
  Grün erscheinen ausschließlich in einer als Vorschau gekennzeichneten
  Session-Liste für reale Statusbedeutungen.

#### Live-Nachtest des finalen Onboarding-Builds

- Getestetes Bundle: CDHash
  `130cdd4c6c79cefca41ad5b3fd7513a7110bbd3d`, Claude Code 2.1.211.
- Der veraltete Accessibility-Eintrag wurde mit `tccutil reset Accessibility
  de.yannik.AISessionMonitor` entfernt und die aktuelle App erneut freigegeben.
  Die echte Freigabe wurde nicht aus dem sichtbaren Systemschalter abgeleitet,
  sondern durch einen anschließend verifizierten Fenstersprung bewiesen.
- Der lokale `healthProbe` antwortete in 0,01 s. Vor und nach dem Selbsttest
  blieb der State-Hash
  `8a7ac5eb3d27d48b97a87f813492ca9687afc3c38d47ca07f4073e32e54607e7`
  identisch; auch 3 Sessions, 3 History-Gruppen und 12 Evidence-Gruppen blieben
  unverändert.
- Eine echte interaktive Claude-Code-Session erschien zunächst als `idle`,
  wechselte nach einem minimalen Prompt über `userPromptSubmit` zu
  `turnFinished · unseen`, ließ sich über die getrennte Panel-Aktion mit
  `markSeen` bestätigen und verschwand nach `sessionEnd` wieder aus Panel und
  Status-CLI. Die Providerantwort verwendete 2 Output-Tokens.
- Der zweite Lauf in einem sichtbaren Terminalfenster bestätigte beide
  Navigationspfade: Zwei sichtbare Terminalfenster wurden mit „Mehrere mögliche
  Fenster, bitte manuell wechseln“ sicher abgelehnt. Bei genau einem sichtbaren
  Ziel wurde der Wechsel verifiziert und erst danach `markSeen` geschrieben.
- Nach dem Test: 5 ausschließlich geschlossene Claude-Code-Sessions, 0 live;
  Socket und State weiterhin jeweils nur für den Benutzer zugänglich
  (`srw-------` beziehungsweise `-rw-------`).

Verbleibende Produktgrenze: Der Hookprozess erbt bei Claude Code Pipes und
liefert daher aktuell keine TTY. Prozessbaum und Projektpfad reichen für den
eindeutigen Einfensterfall, aber absichtlich nicht zur Unterscheidung mehrerer
Terminalfenster. Eine Ancestor-TTY-Anreicherung wurde prototypisch geprüft,
aber nicht übernommen, weil auch der Window-Kandidat eine belastbare,
datensparsame Tab-/TTY-Identität benötigt. Bis eine solche öffentliche
Schnittstelle ohne zusätzliche Automation-Freigabe oder private API vorliegt,
bleibt die sichere Mehrdeutigkeitsablehnung das korrekte Verhalten.

### T8 — Relay-Performance

Je 25 Offline-Läufe, Messung Prozessstart bis Prozessende, alle Exit 0 und ohne Ausgabe:

| Eingabe | Median | p95 | Max | Ausgabe |
|---|---:|---:|---:|---:|
| gültiges Hook-JSON | 7,20 ms | 9,11 ms | 17,35 ms | 0/25 |
| ungültiges JSON | 6,15 ms | 6,90 ms | 7,05 ms | 0/25 |
| 1,1-MB-Payload | 6,56 ms | 6,84 ms | 6,95 ms | 0/25 |
| leere Eingabe | 6,22 ms | 6,57 ms | 7,07 ms | 0/25 |

- Offline-Relay-Grenze 1,25 s: **Pass**
- 30 reale Hook-to-UI-Messungen, 20 reale AX-Navigationen und fünf Minuten Idle-CPU/RSS: **Blocked**

## Offene Gates für den nächsten vollständigen Lauf

1. Separates macOS-Testkonto bereitstellen und dort UI, Settings, Datenlöschung, Login-Start, AX und Fehlersichten real abnehmen.
2. Claude- und Codex-Pflichtsequenzen einschließlich Permission, Parallelität, Offline, Neustart und Zeitverhalten vervollständigen.
3. Weitere Provider nur nach Installation, aktueller Vertragsprüfung und isolierter Konfiguration auf Stufe B anheben.
4. T5-, T6- und die noch offenen T8-Messreihen vollständig durchführen.

## Ergänzung: Onboarding 2.0

Der Onboarding-Slice wurde nach der ersten realen Sichtprüfung neu umgesetzt und technisch abgenommen:

- zentrierter, skalierbarer Drei-Schritt-Wizard mit 780 × 640 px Ausgangsgröße, 720 × 560 px Mindestgröße und 90-%-Bildschirmgrenze;
- persistierter aktueller Schritt, bewusster AX-Skip und einmaliger Abschluss; eine später echte AX-Freigabe verdrängt den Skip;
- automatische Installation beziehungsweise Reparatur der lokalen Claude-Statusquelle ohne Pflicht zu einer bestehenden Claude-Session;
- sofortige AX-Neuprüfung bei App-Rückkehr, niedrigfrequentes Polling und sichtbarer Reparaturpfad mit exaktem Bundle-Pfad;
- rein lokaler `aism self-test` mit nonce-geprüftem `healthProbe`/`healthProbeResult`, maximal einer Sekunde Socketbudget und maschinenlesbaren Fehlern;
- der Probe-Pfad verändert weder Sessions noch State noch Eventzähler; dies ist über reale Socket- und CLI-End-to-End-Tests belegt;
- Selbsttest-Service prüft Hookkonfiguration, aktuellen Relay-Pfad, Prozessstart, Socketantwort und Persistenzgesundheit;
- Einstellungen enthalten `Onboarding erneut öffnen`, ohne Hooks, State oder AX-Konfiguration zurückzusetzen;
- isolierter Vorschau-Start: Fenster tatsächlich 780 × 640 px und zentriert, Socket `0600`, Probe erfolgreich, State blieb bei `appliedSequence: 0` und `sessions: {}`;
- Clean-Build: **Pass**, 25,09 s, keine Compilerwarnung;
- vollständige Suite: **409 Tests, 0 Fehler**, 5,30 s;
- finales Direct-Beta-Paket: **Pass**, Releasebuild 15,71 s, ad-hoc signiert und strikt verifiziert;
- ZIP SHA-256: `57616059e15e31a666f2ccaba33d23fcf3ad991c8457900dc0c1ea72f79e609c`;
- Bundle-CDHash: `bfbe7bb5d63970b0c464126e2fcffb30da69fa65`;
- Neustart aus exakt diesem Bundle: **Pass**, PID 81852, Standardsocket `0600`, Nonce-Probe erfolgreich; Hash der realen State-Datei vor und nach der Probe identisch.

Die umfassende manuelle VoiceOver-, Reduced-Motion-/Transparency-, Mehrmonitor- und AX-Neusignierungsabnahme bleibt Teil des weiterhin offenen T5/T6-Gates und wird durch diese technische Ergänzung nicht als bestanden behauptet.

## Ergänzung: Horizontaler Session Monitor

Der horizontale Panel-Slice wurde am real gebauten Bundle lokal geprüft:

- rahmenloses Schwarz-Weiß-Glaspanel ohne leere Titelleistenfläche, tatsächlich
  `644 × 216` Punkte bei null bis drei Sessions;
- drei lokale Sessionkarten desselben Projekts zeigten `Gemini CLI`, `Codex`
  und `Claude Code` getrennt sowie Rot, Gelb und Grün ausschließlich in den
  typisierten Status-Beacons;
- der Test verwendete ausschließlich lokale `emit`-Ereignisse und keinen
  Modell- oder Netzwerkaufruf; alle drei Test-Sessions wurden anschließend mit
  `ended` geschlossen;
- `⌥⌘P` wechselte den persistierten Wert zwischen `overlay` und
  `currentDesktop`; die abschließende Einstellung wurde auf `overlay`
  zurückgesetzt;
- mit gleichzeitig registrierten Hotkeys öffnete und schloss `⌥⌘M` das Panel,
  während `⌥⌘P` ausschließlich die Ebene wechselte. Der zuvor gespeicherte
  Nutzerwert `hotkeyDisabled=true` wurde nach dem Test wiederhergestellt;
- Außerklicks ließen das Panel sichtbar. Ein synthetischer Maus-Drag über die
  freie Headerfläche verschob das Fenster exakt um 60 × 60 Punkte; der
  Ausgangsort wurde danach wiederhergestellt;
- automatisierte Projektion: alle acht Provider mit identischem Workspace
  bleiben acht getrennte IDs und Karten; automatische Einrichtung wird nur für
  Claude Code behauptet;
- vollständige Suite: **429 Tests, 0 Fehler**;
- Direct-Beta-Paket: Releasebuild, ad-hoc-Signatur und strikte
  `codesign`-Prüfung **Pass**;
- Bundle-CDHash: `81348fb3661af8b082841ec6cdeca4dacb769c81`;
- ZIP SHA-256:
  `c19bd6c9c32265b1556af5b6c5e4de7fcedba6757f4efc24044439b64c37a0f5`.

Nicht als neu bestanden behauptet werden reale Clientläufe für Gemini, Grok,
Kimi, Qwen, Vibe oder Llama sowie die vollständige Mehrmonitor-, Vollbild-,
VoiceOver- und Reduced-Transparency-Matrix. Die früher real geprüften Claude-
und Codex-Pfade bleiben davon unberührt.

## Quellen zu veränderlichen Hookverträgen

- Codex Hooks: <https://learn.chatgpt.com/docs/hooks>
- Grok Hooks: <https://docs.x.ai/build/features/hooks>
- Grok Skills, Plugins und Claude-Import: <https://docs.x.ai/build/features/skills-plugins-marketplaces>
