# Roadmap

AISessionMonitor wird in kleinen, abnahmefähigen Phasen entwickelt. Nach Phase E wird zuerst die **funktionale Vollendung** abgeschlossen. Store-, Lizenz- und Veröffentlichungsaufgaben bleiben bis zum funktionalen Go bewusst nachgelagert.

## Leitprinzip

Korrektheit ist wichtiger als Integrationsbreite. Ein unsicherer oder veralteter Zustand darf nie als sicher `working` erscheinen, mehrdeutige Fenster werden nie automatisch aktiviert und Prompt-/Antwortinhalte werden weder gespeichert noch geloggt.

## Produkt-Zielbild

Das Endprodukt ist eine von anderen Nutzern herunterladbare, voll lauffähige
macOS-App: alle unterstützten lokalen KI-Sessions werden im Session Monitor
korrekt signalisiert dargestellt, der Fenstersprung in das jeweilige
Host-Fenster funktioniert verifiziert (nie ein falsches Fenster), und
Hover-Effekt samt Zusatzinformationen werden zuverlässig gezeigt, alles
innerhalb der harten Datenschutzgrenze. „Herunterladbar" heißt Developer-ID
signiert, notarisiert und per Clean-Install auf einem fremden Gerät belegt.
Der Weg dorthin mit Phasen und Abschlusskriterien wurde im internen Ordnungsplan „Weg zum Endprodukt“ (2026-08-18) festgehalten;
dieses Zielbild ist der Maßstab, an dem jede Phase gemessen wird.

Eine Phase gilt erst als vollständig abgenommen, wenn ihre automatisierten und manuellen Kriterien belegt sind. „Code gemergt“ und „Release freigegeben“ sind unterschiedliche Zustände.

## Aktueller Stand

| Phase | Scope | Implementierung | Abnahme |
|---|---|---|---|
| Plan 1 | Headless Core, Relay, IPC, Persistenz, CLI | gemergt | automatisiert belegt |
| Plan 2 | Menüleiste, Panel, Diagnose, Hotkey | gemergt | automatisiert belegt; aktuelle Smokes werden in Phase E wiederholt |
| Phase A | Reihenfolge, Recovery, Writer, Shutdown | gemergt | automatisiert belegt |
| Phase B | Product Shell, Packaging, Login-Start, Settings | gemergt | lokales ad-hoc Bundle belegt; öffentlicher Release offen |
| Phase C | State v2, Evidence, Lifecycle, CorrelationCore | gemergt | automatisiert belegt |
| Phase D | Cursor-/Terminal-AX-Slice, experimenteller VS-Code-Kandidat und Navigation | gemergt | Pure-/Stub-Tests vorhanden; reale Cursor-/Terminal-Matrix und vier VS-Code-Zusatzfälle offen |
| Optimierungslauf | gezielte Correctness-, Security-, Persistence-, Installer- und UI-Korrekturen | abgeschlossen | Clean-Baseline 349/0 (historischer Stand; aktuelle Zahlen in der [technischen Baseline](release/current-technical-baseline.md)) und Doku-Sync belegt |
| Phase E | MVP-Polish, öffentliche APIs, Performance, Signierung, Notarisierung, Release Readiness | E0–E4 umgesetzt; E5-Pipeline vorbereitet | reale QA, Credentials und externe Freigaben offen |
| Funktionsvollendung | Multi-Provider-Vertrag, Projekt-/Hookidentität, Bedien- und Healthpfade | technische Slices F0–F6 und Providergrenze umgesetzt | reale Provider-/AX-/Systemmatrix offen; funktionales Release-No-Go |
| Lokale Sessionquellen | zweite Evidenzquelle aus den Providerdateien, Integritätsreparatur, Signal-UI | SF und S0–S11 umgesetzt; Rail hält alle Signale in der Mindestgröße, die Hover-Karte hat eine feste Breite mit mittig gekürzten Pfaden, der Header trägt Titel, den Vergrößern-Knopf, das Einstellungs-Zahnrad und den Schließen-Knopf, und die Menüleiste zeigt ein neutrales App-Symbol; aktuelle Zahlen in der [technischen Baseline](release/current-technical-baseline.md); 24 Renderartefakte einzeln geprüft ([visuelles Protokoll](release/visual-acceptance-2026-07-28.md)) | A1, A2, A5, A7 real belegt; Live-VoiceOver- und Systemabnahme offen (Plan R2) |

## Bereits gelieferter Produktpfad

Der aktuelle Entwicklungsstand kann:

- Lifecycle-Events unterstützter lokaler Agent-Clients über einen owner-only Unix-Socket empfangen,
- Events geordnet in einen versionierten State überführen,
- ein neutrales App-Symbol in der Menüleiste und alle Session-Signale im Panel
  anzeigen,
- dasselbe Panel auf das Session Board vergrößern (feste 760×440, Statuslegende
  mit Zählern und Sessiontabelle mit Fenster- und Zeitspalte) und wieder
  zusammenklappen; Nutzungswerte stehen ausschließlich in den Hoverkarten,
- Recovery, Sleep/Wake und Prozessende konservativ behandeln,
- Cursor- und Terminal-Fenster über Accessibility beobachten, Electron-AX mit
  fehlenden WindowServer-Fenstern ergänzen und VS Code 1.130.x als
  experimentellen Prüfkandidaten erkennen,
- eindeutige Fenster transaktional aktivieren und erst nach Verifikation als gesehen markieren,
- ohne Accessibility als Statusmonitor weiterarbeiten (die Sessionanzeige
  hängt nicht an `AccessibilityKit`; ohne Freigabe entfallen Fensterlabels
  und der Sprung zu Hosts, die sie brauchen) und
- ein lokales ad-hoc signiertes `.app`-Bundle erzeugen.

## Was die lokalen Sessionquellen geändert haben

Der Statusweg hängt nicht mehr allein an den Hooks. Die Provider schreiben ihren Sessionzustand selbst auf Platte, und AISessionMonitor liest ihn strukturell. Damit gilt:

- eine laufende Session ist auch ohne funktionierenden Hook sichtbar (belegt: A1),
- ein langer Turn bleibt als arbeitend erkennbar, statt nach zehn Minuten auf „unsicher" zu verfallen (belegt: 9 min 45 s in A2),
- ein kaputter Relay-Pfad wird erkannt und selbst repariert (belegt: A5),
- ein Ereignis während App-Ausfall überlebt im Spool (belegt: A7).

Hooks bleiben die exakte Quelle für die Zustände, die eine Datei nicht kennt: Freigabewunsch, Rückfrage, Fehler.

## Offene Produktmängel (2026-08-15)

Sechs am laufenden System beobachtete Mängel wurden im internen
Issue-Register 2026-08-15 erfasst und nach dem Open-Product-Fixes-Plan (2026-08-15) umgesetzt.

B1–B6 sind im Code geschlossen und wurden am 16.08.2026 auf der
Referenzmaschine fokussiert real abgenommen: sichtbares Blau→Grün, Ruhe- und
Gestenprüfung, lokales `orderOut`, echte Qwen-Hook-Zustellung sowie
Pointer-Hover nach Fremd-App und Space-Wechsel. Protokoll:
[B1–B6-Realfunktionsabnahme](release/b1-b6-real-acceptance-2026-08-16.md).
Diese fokussierte Abnahme ersetzt nicht die vollständigen R4–R6-Matrizen.

## Produktmängel aus dem Laufbetrieb (Stand 2026-09-03)

Sieben weitere am laufenden System beobachtete Mängel und Verbesserungen wurden im
internen Issue-Register 2026-08-22
erfasst: hängengebliebener „unklar"-Status nach geschlossenem Terminal (B7,
beobachtet bei Grok, providerübergreifend zu prüfen), Nutzungslimit ohne
Prozentangabe (B8), Token-Verbrauch je Session in der Sessionzeile und
verständlich unter „Mehr Informationen" (B9), verbleibendes Kontingent je
Anbieter im Nutzungsbereich der Großansicht (B10) sowie eine
Erreichbarkeitsprüfung der Statuslegende (B11). B8–B10 sind durch
[ADR-020](architecture/adr-020-session-usage-channel.md) entschieden: bekannte,
frische Provider-Kontingente und exakte Sessionwerte erscheinen in der
Session-Hoverkarte; die Großansicht aggregiert sie bewusst nicht. B12, die
fehlende Isolation der Hook-CLI-Tests, ist im Quellbaum geschlossen und nach
dem Gesamtlauf auch gegen die reale Konfiguration lesend geprüft. B13 now has composed tracking/refresh/rail-placement coverage and a bounded
scrollable card viewport. The September 6 follow-up tests card entry, stale
exits, scroll preservation and overflow reachability. Physical pointer,
keyboard/VoiceOver, display/Spaces and installed-bundle acceptance remain open.
The original B7 incident and B11 reachability analysis retain their own gates.
B7's characterized gap (a record without process identity had no end path
other than the 4 h unverifiable clock, or none at all under an unreadable
roster) is closed in the source tree for Grok by the
[unbound record end path](architecture/b7-unbound-record-end-path.md): a
listed entry whose PID the kernel reports gone ends 5 min after its missing
mark, an unreadable roster marks unbound records stale(recovery) once. Since
2026-10-23 a removed entry whose last-listed PID generation the kernel no
longer runs (the shape of a closed terminal) takes the same 5 min end; removal
while that process still runs keeps the 4 h clock until R5 measures Grok's
removal semantics. The
original three-hour incident stays unreproduced; live acceptance is pending.

## Noch kein funktionales Go

The September 5 finding dossier
provides per-finding current-state analyses, repeatable tests and a
go-live gate matrix.
It preserves the distinction between reproduced defects and the still
unreproduced original B7 incident. Characterization success is not acceptance.

Die lokal automatisierbaren Lücken wurden im internen Umsetzungsprotokoll (Optimierungscodex 12) geschlossen. Vor jeder Veröffentlichungsarbeit bleiben reale Nachweise erforderlich:

1. reale Freigabe des installierten Cursor und Terminalpfads sowie Entscheidung über den experimentellen VS-Code-Kandidaten,
2. echte Provider-/Lifecycle-Abnahme je beworbenem Client,
3. vollständige AppKit-, VoiceOver-, AX-, Plattform- und Performance-End-to-End-Matrix und
4. Clean-Install/Login-Start auf einem Testkonto.

Die Durchführung dieser vier Nachweise ist in die Abnahmepakete R4 (reale AX- und Navigationsmatrix), R5 (Provider-Livematrix) und R6 (System-, Bedien- und Performancematrix) zerlegt.

## Abbau des V2-/V3-Doppelmodells

`SessionEvidence` führt weiterhin den einzelnen Legacy-Slot `providerStatus` **und**
das V3-Sensor-Ledger. Der Legacy-Slot ist der Rollback-Pfad und aktuell die
sichtbare Projektion (`AISM_FUSION_MODE` steht auf `shadow`). Beide Modelle
gleichzeitig zu pflegen verdoppelt die Semantikfläche, deshalb der Abbau in drei
messbaren Schritten:

Im Shadow-/Legacy-Pfad bleiben exakt verknüpfte Child-Sessions bis zum
Fusion-Rollout als eigene Zeilen sichtbar. Der Legacy-Slot kann abgeleitete
Child-Evidenz nicht verlustfrei darstellen; ein vorzeitiges Zusammenklappen
wäre daher kein gültiger Shadow-Vergleich.

1. **Fusion als Default** (`shadow` → `fusion`). Vorbedingungen: mindestens 100
   reale, redigierte Referenzläufe und sieben konfliktfreie Shadow-Tage. Letztere
   sind seit dem Clean-Marker im Shadow-Log ablesbar: `aism tracking shadow --json`
   liefert `conflictFreeDays` gegen die geforderten sieben. Das Kriterium zählt
   Status-, Lebenszyklus- und Konfliktabweichungen; Vertrauensabweichungen werden
   informativ berichtet, weil V2 und V3 dort seit dem Heartbeat-Fix
   absichtsvoll auseinanderlaufen.

   > **Die Zählung beginnt am 18.08.2026 neu.** Bis dahin verglich der
   > Shadow-Lauf die aggregierte Datensatzmenge, während der Panel im
   > Shadow-Modus die separaten Zeilen zeigt: gezählt wurde also über eine
   > Population, die niemand sieht. Seit der Korrektur messen Vergleich und
   > Anzeige dieselbe Menge, weshalb frühere Tage nicht fortgeschrieben werden
   > dürfen (Betreiberentscheidung E4, interner Ordnungsplan „Weg zum Endprodukt“ 2026-08-18).
   > Der Zähler stand ohnehin bei 0 von 7, es geht also kein gemessener
   > Fortschritt verloren.
2. **Legacy-Slot entfernen** einen Release nach Schritt 1: `providerStatus`,
   `projectLegacy`, `FusionRolloutMode` und der Shadow-Vergleich entfallen; die
   Write-Gates G2–G4 verlieren damit ihren Gegenstand (siehe
   [state-model.md](architecture/state-model.md)).
3. **Ledger-only-Folgeschema** nach Entfernen des Legacy-Slots, mit dem üblichen
   Ein-Release-Fenster für den Rückweg auf die vorherige Version. State V4
   führte geordnete Parent-Link-Evidenz ein, V5 ergänzte Modellidentität.
   Current state V6 adds ordered process-identity evidence with explicit
   V1–V5 migration; it does not remove the legacy rollback projection.

## Fenstersprung: Kanäle statt eines Mechanismus

Der Sprung läuft nicht mehr ausschließlich über Accessibility. Gemessen am
28. Juli 2026 (siehe
[window-navigation-method-analysis.md](experiments/window-navigation-method-analysis.md)):

- **VS-Code-Familie**: `kAXRaiseAction` scheitert 0/4. Die
  berechtigungsfreie Editor-CLI wird zuerst versucht, ihr erfolgreicher Exit
  belegt den Zielwechsel aber nicht. Der exakte Accessibility-Fenstermenüpfad
  schloss den erneuten vollen Realtest 2/2 verifiziert ab.
- **Terminal**: Accessibility 6/6, zusätzlich Tab-Genauigkeit über das TTY per
  AppleScript (3/3).

Folge für die Distribution: Der Editor-CLI-Versuch bleibt berechtigungsfrei,
zählt aber erst nach exakter Zielverifikation; reine App-Aktivierung ist kein
Fallback mehr. Der aktuell zuverlässige Editor-Fensterweg braucht jedoch
Bedienungshilfen; fremde WindowServer-Titel können zusätzlich
Bildschirmaufnahme benötigen. Eine spätere Mac-App-Store-Variante muss diesen
Funktionsumfang separat neu belegen. Der Direktvertrieb behält den vollen
Umfang.

Offen bleibt der reale Nachweis für tmux, kitty, WezTerm und iTerm2: die
Kanal-Abstraktion trägt sie, auf dieser Maschine ist keiner installiert.

## Noch keine Releasefreigabe

Die folgenden Punkte verhindern derzeit einen öffentlichen RC:

1. fehlende reale Cursor-/Terminal-Abnahmematrix und vier offene Zusatzfälle für VS Code 1.130.x,
2. unvollständige reale Hook-to-UI-/AX-/Panel-Performancebaseline; technische
   Teilreihen stehen im [Performanceprotokoll](release/performance-2026-07-29.md)
   (Vorgängerwerte: [2026-07-27](release/performance-2026-07-27.md)) — das
   Idle-CPU-Gate bei geschlossenem Panel ist seit dem 29.07.2026 bestanden,
   die übrigen realen Reihen bleiben offen,
3. nur ad-hoc statt Developer-ID-Signatur und keine Notarisierung,
4. fehlende Clean-Install-/Update-/Uninstall-Abnahme auf Testkonto,
5. fehlende VoiceOver-/Accessibility-Manualläufe und
6. offene Betreiber-, Support-, Privacy-, Lizenz-/Marken- und kanalabhängige Compliancefreigaben.

Diese Veröffentlichungsgates werden erst nach dem funktionalen Go final bearbeitet.

## Phase E — MVP-Polish und Release Readiness

Phase E wurde im internen Design-Spec und Umsetzungsplan (2026-07-22) definiert.

Die Reihenfolge lautet:

1. Optimierungslauf mit Clean-Baseline und Dokumentationssync abschließen.
2. Distribution und Geschäftsmodell entscheiden.
3. private AX-Funktion durch öffentliche, prozesslokale Fenster-Tokens ersetzen.
4. AX-Erfassung vom MainActor entkoppeln.
5. Nutzerkontrolle, Datenschutz-, Support- und About-Oberflächen vervollständigen.
6. Developer-ID-signiertes und notarisiertes Artefakt erzeugen.
7. reale AX-, Performance-, Installations- und Beta-Matrix ausführen.
8. zutreffende externe Compliancegates freigeben.
9. erst danach RC-Go/No-Go entscheiden.

## Aus der Lastmessung offen geblieben

Drei Punkte sind gemessen und begründet **nicht** umgesetzt, weil jeder eine
Entscheidung verlangt, die keine Optimierungsrunde allein treffen sollte. Zahlen
und Herleitung stehen in [Last, Indexierung, Queries und Caching](experiments/load-and-scalability.md).

- **Valide Ratenüberläufe werden jetzt verlustfrei deferiert.** Der harte
  Missbrauchsschutz bleibt; darüber liegende valide Ereignisse gehen in den
  owner-only Spool. `deferred`, `droppedInvalid`, `droppedCapacity` und
  `applied` sind getrennt beobachtbar. Der Burst-Nachweis im automatisierten
  Test ersetzt noch keinen realen Dauerlauf.
- **Der Hook-Pfad besitzt jetzt ein minimales `aism-relay`-Binary** ohne
  AppKit-/SwiftUI-Linkage. `aism relay` bleibt als Übergang kompatibel; eine
  formale Kaltstartmessung des gepackten Helpers steht noch aus.
- **Die historische Messung des offenen Panels lag bei 7 bis 9 % eines
  Kerns.** Die Signalanimation läuft inzwischen über Core-Animation-Layer
  statt SwiftUI-Neuberechnung. Die Geschlossen-Hälfte der fünfminütigen
  Matrix ist seit dem 29.07.2026 bestanden (zwei Reihen, p95 0,04 %/0,05 %,
  siehe [Performanceprotokoll](release/performance-2026-07-29.md)); die
  Offen-Hälfte folgt in der realen Matrix (R6).

## Nach dem MVP

Erst nach einem freigegebenen RC folgen weitere automatisch verwaltete Integrationen und Produktbreite:

- weitere Hosts wie iTerm; zusätzliche VS-Code-Versionen erst nach eigenem Nachweis,
- zusätzliche automatische Client-Installer und Hosts wie Claude App oder Conductor,
- optionaler Updater,
- erweiterte Historie und Filter,
- App-Store-Zweig nur mit eigener Sandbox-/Integrations-Spec.

## Nutzungs- und Kostenanzeige in der Session-Hoverkarte

Die große Board-Ansicht bleibt Status und Navigation vorbehalten. In der
kompakten Rail ergänzt jede Session-Hoverkarte unter den KI-Metadaten eine
Nutzungstabelle: frische, providerseitig gemeldete Abo-Fenster als
Restprozentsatz mit Balken, sonst exakte Session-Tokens. Preise gibt es seit
dem 2026-09-05 nirgends mehr. Codex liefert die Fenster aus seinen Rollouts;
Claude liefert 5-Stunden- und Wochenfenster über die offizielle Status-Line,
die der Installer neben den Hooks als `aism statusline` registriert (eine
fremde Status-Line wird umschlossen und bei Deinstallation wiederhergestellt).
Veraltete oder unvollständige Snapshots zeigen keine scheinbar exakte Zahl.
Keine neuen Netzaufrufe, keine neue Persistenz. Der Kanal läuft als abgeleitete
Anzeige bewusst nicht über `MonitorState` ([ADR-020](architecture/adr-020-session-usage-channel.md)).
Historie, Monatsberichte und Budgets bleiben dauerhaft Non-Goal. Offen:
reale Abnahme der Status-Line-Bridge auf der Referenzmaschine.

(Design-Spec und Rollout-Plan vom 2026-08-18 im internen Planarchiv.)

## Quellen

- Master-Design (2026-07-19, internes Planarchiv)
- Phase-D-Design (2026-07-21, internes Planarchiv)
- [Verbesserungs- und MVP-Plan](improvement-and-mvp-plan.md)
- Optimierungscodex (interner Prüf- und Verbesserungsplan)
- [Aktuelle technische Baseline](release/current-technical-baseline.md)
- [System- und Bedienabnahme](release/system-acceptance-2026-07-27.md)

## Geprüft und bewusst zurückgestellt (2026-08-02)

Diese drei Änderungen wurden entworfen, gegen den Code gegengeprüft und **nicht**
umgesetzt. Sie stehen hier, damit niemand sie erneut als offensichtliche
Verbesserung aufgreift, ohne den Widerspruch zu kennen.

- **`Stop` mit echtem Fensterfokus.** Ziel war, `windowFocused: false` in
  `HookEventMapper` durch ein echtes Verdikt zu ersetzen. Die Gegenprüfung
  zeigte, dass die dafür nötigen Daten in Produktion nicht existieren: von den
  fünf Übereinstimmungsgründen können drei nie feuern, weil
  `WindowCandidateBuilder.build` `sessionID: nil` und weder
  `windowLocatorToken` noch `tty` setzt. Übrig bleiben `workspaceRoot` und
  `cwd`, die für Nicht-Electron-Hosts leer sind. Dazu käme ein AX-Zugriff auf
  fremde PIDs bei jedem Frontmost-Wechsel, der ohne AX-Vertrauen die
  Fensterregistry leert und mit Vertrauen unbegrenzt UUID-Einträge anlegt. Der
  Nutzen ist zugleich klein, weil `AttentionState` nur an wenigen Stellen
  wirkt. Voraussetzung für einen neuen Anlauf: ein Fenster-Token, das für alle
  beworbenen Hosts belastbar ist.
- **Unbedingter `needsInput`-Fallback für unklassifizierte Notifications.**
  Der Fallback würde einen `blocksOnUser`-Zustand erzeugen, den laut
  Arbitrierungsregel nur exakte Evidenz zurücknehmen darf, mit der vollen
  Hook-TTL von zehn Minuten. Eine falsch geratene Eingabeanforderung bliebe
  also zehn Minuten stehen, und heuristische Konfidenz erzeugt weiterhin ein
  vollwertiges Badge (die Signalrolle degradiert erst bei `unknown`). Beide
  dokumentierten Claude-Code-Texte werden zudem heute schon klassifiziert und
  erreichen den unklassifizierten Zweig nie. Der Fallback würde damit
  hauptsächlich falsche Handlungssignale erzeugen.
- **Exakt terminierte Projektion („nächste Deadline" statt Timer).** Umgesetzt
  wurde stattdessen die kurze Fassung: der Projektionstakt geht von 30 s auf
  5 s, der Shadow-Log bleibt bei 30 s. Die exakte Variante bräuchte
  modusabhängige TTLs (Legacy und Fusion widersprechen sich bei `runtimeAPI`
  und OTel), wiederholte den O(n²)-Supersession-Scan pro Publish und führte
  einen abbrechbaren Task-Lebenszyklus in `AppModel` ein. Der verbleibende
  Gewinn wäre 5 s statt 0 s Anzeigeverzug.
