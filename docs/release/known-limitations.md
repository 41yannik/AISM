# Known Limitations — 0.1 Beta

Aktuelle Build- und Testmesswerte stehen ausschließlich in der
[technischen Baseline](current-technical-baseline.md).

## v0.1 als Ad-hoc-DMG (Stand 2026-10-24)

Grundlage sind die Owner-Entscheidungen vom 2026-10-23 und die Commits der
Nacht auf `release/v0.1-prep`.

- **Kein Session Deck.** Board, Layout, Start und Fortsetzen aus dem Deck
  sind entfernt (Commit `efe5d1b`, ADR-024 und ADR-025 abgelehnt). Das Panel
  zeigt Signale, Kontingent und Einstellungen. Alte Präferenzschlüssel des
  Decks bleiben ungelesen in bestehenden Dateien liegen
  (`Tests/UIModelTests/RetiredDeckPreferencesTests.swift`).
- **Nur ad-hoc signiert.** Das Image aus `scripts/make-dmg.sh` trägt keine
  Developer-ID-Signatur und kein Notarisierungsticket. Gatekeeper lehnt die
  App beim ersten Öffnen ab; unter macOS 14 hilft Rechtsklick und „Öffnen“,
  ab macOS 15 nur Systemeinstellungen > Datenschutz & Sicherheit > „Dennoch
  öffnen“ ([distribution.md](distribution.md), Abschnitt „Gatekeeper
  behaviour“). Nach jedem Update muss die Freigabe „Bedienungshilfen“ neu
  erteilt werden, weil sie an die genaue Ad-hoc-Signatur gebunden ist.
- **Nur `arm64` als Standard.** Das Standard-Image enthält keinen
  Intel-Slice, weil der universelle Release-Build gegen das Host-SDK eine
  Deprecation-Warnung für `x86_64` druckt und Warnungen als Fehler gelten.
  `make-dmg.sh --arch "arm64 x86_64"` baut auf Anfrage ein universelles Image;
  auf einem Intel-Mac ist es nicht geprüft.
- **Anmeldewege je Anbieter.** Jedes „Anmelden“ führt in einen offiziellen
  Weg (Commit `9cf2cea`, Tabelle „Browser-first sign-in audit“ in
  [provider-integrations.md](../guides/provider-integrations.md)):
  - im Hintergrund über die eigene CLI, die den Browser öffnet: Claude
    (`claude auth login`), Codex (`codex login`), Grok (`grok login --oauth`),
    Xiaomi MiMo (`mimo providers login --provider xiaomi`);
  - in einem sichtbaren Terminal-Fenster: Qwen (`qwen`, dann `/auth`), Kimi
    (`kimi`, dann `/login`),
    Kilo Code (`kilo`, dann `/connect`); bei Mistral (`vibe --setup`),
    Meta Muse (`muse login`) und Antigravity (`agy acp --login`) öffnet AISM
    nur das Fenster und zeigt den Befehl zum Kopieren;
  - Schlüsselseite im Browser plus Einfügefeld: DeepSeek
    (`platform.deepseek.com/api_keys`); Z.ai öffnet eine Anleitung, weil keine
    direkte Schlüsselseite belegt ist;
  - OAuth PKCE im Browser: OpenRouter.
- **Live-Anmeldung je Anbieter nicht geprüft.** Live geprüft ist nur der
  OpenRouter-PKCE-Weg (2026-10-21). Für alle anderen Anbieter hat niemand eine
  echte Anmeldung aus AISM heraus bis zum Ende durchlaufen. Die CLIs von
  Gemini, Mistral (`vibe`), MiMo, Kimi und Kilo waren am 2026-10-24 nicht
  installiert, ihre `--help`-Ausgabe ist ungelesen. Die Schlüsselseiten von
  DeepSeek, Kimi, Gemini und Mistral beruhen auf der Erreichbarkeitsprüfung
  vom 2026-10-01.
- **Frischer Mac nur in der Sandbox belegt.** `scripts/fresh-machine-check.sh`
  hat das DMG mit leerem Temp-HOME geprüft: 10 von 11 installergestützten
  Anbietern eingerichtet (Muse Code braucht sein Programm), 10 Sessions über
  das Relay, Deinstallation, echtes HOME unverändert
  ([fresh-mac-check-2026-10-24.md](fresh-mac-check-2026-10-24.md)). GUI-Setup,
  Gatekeeper, Bedienungshilfen, Fenstersprung und echte Provider-CLIs in einem
  neuen macOS-Benutzerkonto stehen aus ([Runbook](fresh-mac-runbook.md)).
- **Developer ID und Notarisierung nie erfolgreich gelaufen.** Die
  Skriptstufen und ihre Ablehnungen sind getestet (`scripts/test-make-dmg.sh`),
  der Erfolgsweg gegen Apples Dienst ist mangels Developer ID nie gelaufen.
- **Kein Hosting, kein Updater.** Das Image liegt nirgends öffentlich; Updates
  laufen manuell über ein neues Image.

## DevKit-Kompatibilität

Keine zweite Hostmatrix. Die offenen realen Fälle bleiben in den bestehenden
Plänen; ein grüner Unittest schließt sie nicht.

| Lücke | Plan / Vertrag | Katalog |
| --- | --- | --- |
| Cursor- und Terminal-Fenstersprung real | R4 (reale AX- und Navigationsmatrix) | Produktabnahme, nicht D17-Store |
| Provider-Livematrix | R5 (Provider-Livematrix) | D01 / D10 |
| AppKit, VoiceOver, macOS-14-Matrix, sauberes Testkonto | R6 (System-, Bedien- und Performancematrix) | D18, D15 analog, `ENV-001` |
| Athelas + Vanguard eingebettet | [Typography](../design/typography.md) | Marken-Gate, keine Katalog-ID |

UTF-8 und deutsche UI sind entschieden (`I18N-005`, [ADR-010](../architecture/adr-010-mvp-language.md)). Zeitstempel liegen als ISO-8601 in UTC und werden lokal angezeigt (`I18N-004`). Keine zweite Sprache.

| Host | Implementiert | Real geprüft | Aktuelle Freigabestufe |
|---|---|---|---|
| Cursor 3.9.x | ja | nein, Matrix offen | navigierbarer Prüfkandidat |
| Terminal 2.14–2.15 | ja | nein, Matrix offen | navigierbarer Prüfkandidat |
| VS Code 1.130.x | ja | nein, Zusatzmatrix offen | experimenteller navigierbarer Prüfkandidat |
| Antigravity 2.1–2.3.x | ja | nein, Matrix offen | experimenteller navigierbarer Prüfkandidat |
| Windsurf | ja | nein, Matrix offen | experimenteller navigierbarer Prüfkandidat |
| Zed | ja | nein, Matrix offen | experimenteller navigierbarer Prüfkandidat |
| iTerm2 | ja | nein, Matrix offen | experimenteller navigierbarer Prüfkandidat |
| Ghostty | ja | nein, Matrix offen | experimenteller navigierbarer Prüfkandidat |
| Warp | ja | nein, Matrix offen | experimenteller navigierbarer Prüfkandidat |

- **Hover: automated lifecycle and overflow fixes, real acceptance still open (B13).**
  Instance-keyed ownership, live rail placement, offscreen measurement and
  explicit hosting sizing are covered by the composed AppKit harness, including
  stationary-pointer refresh and replaced tracking views. The card now uses a
  bounded native scrolling viewport when its natural document cannot fit.
  Card entry retains hover ownership during the crossing grace; same-session
  refresh retains scroll position. Synthetic wheel/document scrolling and
  rendered top/bottom controls verify overflow reachability. Existing single-line
  truncation policies still apply. Physical pointer travel, keyboard/VoiceOver,
  Spaces, display changes and the installed bundle remain real acceptance gates.
  See RF-03 and
  issue B13 (live hover card detaches, clips, or flickers).
- **Unbound Grok records: only the kernel legs end early (B7).** A Grok
  session the file-holder locator could not bind carries no process identity.
  Since 2026-10-05 such a record ends 5 min after its roster entry is still
  listed with a PID the kernel does not run, and an unreadable Grok roster
  marks it stale(recovery) once. Since 2026-10-23 a closed terminal ends it
  the same way: Grok removes the entry and the kernel no longer runs the PID
  generation the roster last listed for it (hidden 90 s after the missing
  mark, ended 5 min after it). Two cases still wait the 4 h unverifiable
  clock, hidden after 90 s: a removal while that process keeps running
  (`/new`, `/resume`, concurrent writers; semantics unmeasured, R5), and a
  removal the monitor never saw listed, because it was not running when the
  terminal closed. After a monitor restart such a record shows "unklar"
  (stale recovery) for up to 30 min before it hides; the roster-to-PID
  memory lives only in memory. The whole path on a real installation belongs
  to the R5 live acceptance. Codex, Kimi and Qwen unbound records are
  unchanged. See [B7 end path](../architecture/b7-unbound-record-end-path.md).
- **Subagent-Aggregation ist nicht provider-zertifiziert.** Der Fusion-Kern
  gruppiert nur unabhängig identifizierte Sessions mit frischer, exakter,
  widerspruchsfreier Parent-Evidenz desselben Providers. Shadow/Legacy zeigen
  Kinder getrennt; divergierende Liveness, Konflikte und Topologieüberläufe
  ebenfalls. Lokale Quellen lesen keine internen Claude-/Kimi-Sidechains;
  Codex-Rollouts mit providerdeklariertem `parent_thread_id` oder
  `source.subagent` werden ebenfalls als interne Ausführungen ausgeschlossen.
  Kein ausgelieferter Provider besitzt bislang eine reale Parent-ID-E2E-Abnahme.
  Ein abgeleiteter Child-Status ist gekennzeichnet und kann weder den Root als
  gesehen markieren noch zu dessen Fenster navigieren.
- Eingebaute Konfigurationsinstaller existieren für Claude Code, Codex, Gemini
  CLI, Kimi Code, Grok, Qwen Code, OpenCode, MiMo Code, Muse Code, Cursor,
  Antigravity (Hooks plus Antigravity-CLI-`statusLine`), Cline, Factory Droid
  und Mistral Vibe sowie unabhängig davon für Codex OTel. Qwen wird
  automatisch konfiguriert, wenn `~/.qwen` existiert; die natürliche
  Hook-Zustellung bleibt R5. Codex gilt bis zum realen Trust-/Delivery-Smoke nur
  als `configuredUnverified`. Die übrigen Provider
  nutzen die gemeinsame Relay-/Emit-Grenze und gelten erst nach einem realen
  Smoke der jeweiligen Clientversion als automatisch integrierbar.
  <!-- Quellliste: ProviderIntegrationManager.supportedProviders. Bei Änderung dort mitziehen. -->
  Keiner der neuen Clients ist mit einem echten Client abgenommen; Muse Code,
  Cursor, Antigravity, Cline, Factory Droid und Mistral Vibe stehen auf
  `adapterAvailable`.
  Bei Cursor und Grok verwirft das Relay zwar fremd ausgelöste Claude-Hooks
  anhand des unmittelbaren Elternprozesses (`isForeignClaudeHookAncestor`),
  eine reale Abnahme gegen echte Cursor- und Grok-Läufe (einschließlich
  `beforeSubmitPrompt`) steht aber weiter in Task G / R5 aus.
- **OpenCode has an implemented managed plugin and metadata-only integration.**
  It is present in the production provider catalog and installer. Focused OC4
  evidence does not certify every lifecycle transition, host or client version;
  the advertised-client matrix remains R5. See
  [provider integrations](../guides/provider-integrations.md).
- **Grok-Status primär über Local Source.** Turn-Phase kommt aus strukturellen
  `~/.grok/sessions/.../events.jsonl`-Feldern (`type`/`phase`/`ts`); Fensterhost
  aus Prozessancestry. Die managed Hook-Datei unter `~/.grok/hooks/` und der
  Relay-Pfad mit `--provider grok` sind installiert und per manuellem Relay-Inject
  belegbar. Natürliche Hook-Events des Grok-Clients (UserPromptSubmit/Stop u. a.)
  waren im Live-Smoke 2026-08-03 in der Session-History nicht sichtbar und gelten
  daher als unbestätigt, nicht als „Hook-live grün“.
- **Ohne Accessibility bleibt der Statusmonitor, die Fensterzuordnung nicht.**
  Die Sessionanzeige hängt nicht an `AccessibilityKit` (`AppCore` und `UIModel`
  importieren es nicht) und arbeitet ohne Freigabe weiter. Was ohne sie
  entfällt, sind Fensterlabels und der Sprung zu Electron-Hosts, soweit sie
  Accessibility brauchen. Die berechtigungsfreie WindowServer-Inventur bleibt
  seit dem 18.08.2026 auch bei entzogener Freigabe erhalten; vorher leerte der
  Entzugspfad sie mit (Befund B-2).
- **„Sessiondaten löschen" removes owned diagnostic logs next to `state.json`.**
  `FileStateStore.clearRetainedSessionData` deletes the state file's migration
  sidecars and the exact basenames `integration-audit.json`,
  `fusion-shadow.json`, `fusion-shadow-codex.json` and
  `navigation-outcomes.json` when they are regular files. Symlinks, panel
  position, quota files, hooks and preferences stay. The logs still hold only
  closed vocabulary, counters and timestamps. Felder und Grenzen stehen im
  [Dateninventar](data-inventory.md).

- **Kimi Code: Prozessidentität ist implementiert, aber nicht real verifiziert.**
  Die Turn-Phase kommt aus `<sessionDir>/agents/main/wire.jsonl`. Der
  `KimiOpenSessionProcessLocator` mappt diese Datei fail-closed über `lsof` auf
  den Prozess, der sie offen hält, und liefert damit PID + Startzeit + Ancestry,
  sodass LifecycleKit Kimi-Sessions reconciliert und eine offene Session ihr
  15-Minuten-Frischefenster überlebt. Ob der reale Kimi-Prozess die Datei
  tatsächlich offen hält, ist noch nicht live belegt; ohne Treffer bleibt die
  recency-only-Liveness unverändert. Ein Turn-Ende ist weiterhin unbelegt:
  `step.end` und `usage.record` markieren nur das Ende eines Modellschritts.

  **Seit 18.08.2026 muss der Halter belegt sein, und das kostet bewusst
  Abdeckung.** Die Abfrage filtert auf Prozesse namens `kimi` (`-a -c kimi`,
  wobei `-a` zwingend ist, sonst verodert `lsof` die Selektoren), und zwei
  verschiedene Halter derselben `wire.jsonl` liefern gar keine Identität mehr
  statt der zuletzt ausgegebenen. Vorher wurde jeder beliebige Halter, etwa ein
  Editor, ein `tail` oder ein Backup-Werkzeug, zur Sessionidentität samt PID,
  Startzeit und Ancestry, und diese Werte gingen in die Fensterkorrelation ein.
  Heißt der reale Kimi-Prozess anders als `kimi`, liefert der Locator jetzt
  nichts, und die Session fällt auf recency-only zurück. Das ist der von
  Kernregel 1 gedeckte Tausch: lieber keine Identität als eine falsche. Welchen
  Namen der reale Prozess trägt, ist Teil von R5.
- **Qwen Code: Hooks automatisch, Turn-Phase aus den Chat-Transkripten,
  Prozessidentität noch lückenhaft.** Existiert `~/.qwen`, schreibt der
  Installer markierte Lifecycle-Hooks in `~/.qwen/settings.json` (`relay
  --provider qwen-code`) und respektiert `disableAllHooks`. Natürliche
  Hook-Zustellung des Clients bleibt R5. Gelesen wird
  `~/.qwen/projects/<slug>/chats/<id>.jsonl`
  (`type` ∈ `user`/`assistant`/`tool_result`/`system` plus die Art des letzten
  Assistant-Parts: `text` → fertig, `functionCall` → Werkzeug läuft, `thought`
  → Modell arbeitet) und, wenn vorhanden, `<id>.runtime.json` (`pid`,
  `work_dir`, `started_at`). Qwen Code 0.21.13 schreibt die `.runtime.json`
  nur aus dem interaktiven UI-Bootstrap; im Headless-Modus (`--prompt`)
  entsteht absichtlich kein Sidecar. Eine Headless-Session erscheint deshalb
  nur als ungebundenes, frisches Transkript (15-Minuten-Fenster der
  `.jsonl`-mtime) und nie als gebundener Prozess; eine Closure-Abnahme ist auf
  diesem Pfad nicht möglich und wird nicht behauptet
  (Befund 2026-09-17).
  Die reale Turn-Semantik- und Closure-Abnahme im interaktiven Modus steht
  noch aus (R5).
- **DeepSeek und GLM sind Modellidentitäten, keine belegten Host-Clients.**
  Qwen Code kann sie strukturiert für eine `SessionStart`-Evidenz melden; die
  Session bleibt trotzdem eine `qwen-code`-Session. Die historischen
  Providerdeskriptoren `deepseek` und `glm` bleiben für Kompatibilität inert:
  kein Installer, kein Reader und keine eigenständige Statuszusage.
- **Qwen-Modellname folgt `/model` erst eine Antwort später.** Zeile und
  Hover-Karte zeigen das Modell als zweites Element neben dem Client („Qwen
  Code · DeepSeek V4 Pro“). Die Quelle ist neben `SessionStart.model` das
  Top-Level-Feld `model` des neuesten Assistant-Records im Chat-Transkript.
  Nach einem Wechsel per `/model` gibt es dieses Feld erst mit der ersten
  Antwort des neuen Modells; bis dahin steht der alte Name da. Ein Wechsel
  ersetzt den alten Namen nur, wenn derselbe Sensor (das Transkript) ihn
  meldet. Wechselt der Nutzer vor der ersten Antwort, widerspricht das
  Transkript dem Hook-Wert vom Sessionstart; dieser Konflikt zwischen zwei
  Sensoren bleibt bestehen und die Session zeigt bis zum Ende kein Modell
  (Kernregel 1). Das Transkript zählt nur, wenn ein Scan den Assistant-Record
  höchstens 10 s nach dessen Zeitstempel liest. Qwen-Transkripte erzeugen kein
  Verzeichnisereignis, ohne andere Aktivität scannt die App sie im 15-s-Takt;
  ein Record verpasst das Fenster deshalb in etwa einem Drittel bis der Hälfte
  der Fälle, und erst der nächste Assistant-Record bringt den Namen. Nach dem App-Start fehlt
  der Name bis zur nächsten Antwort. Verpasst ein Record mit unverändertem
  Modell das Fenster, nachdem ein Hook das Modell bestätigt hat, und meldet der
  nächste Record ein anderes Modell, entsteht derselbe Konflikt zwischen zwei
  Sensoren. Reale Abnahme mit einem echten Qwen-Transkript steht aus (R5).
- Codex besitzt einen nativen `SessionEnd`-Hook. Er kann beim dokumentierten
  30-Minuten-Idle-Fall verzögert eintreffen, verloren gehen oder mangels
  Hook-Vertrauen unzugestellt bleiben. Deshalb bleibt die End-Recovery über
  Prozess-Identity aktiv (Grace 60 s, Panel-Hide 90 s, State-End 5 min), ohne
  bei einem Sessionwechsel ein sofortiges Ende zu erfinden.
- Mistral Vibe liefert über seinen aktuellen Hookvertrag nur einen sicheren Turn-Abschluss; Meta/Llama benötigt einen konkreten Hostadapter für explizite Statusereignisse.
- Der Fenstersprung zielt auf die im Code begrenzten Cursor-/Terminal-Versionen. Die VS-Code-Familie nutzt für den Accessibility-Fallback den exakten Eintrag im öffentlichen Window-Menü; sie behauptet ausdrücklich kein direktes AX-Anheben. VS Code 1.130.x und Antigravity bleiben bis zur realen Zusatzmatrix experimentell und keine öffentliche Unterstützungszusage.
- **Fenstersprung ist strikt klick- und verifikationsgebunden.** Nur ein
  Sessionzeilen- oder separat geklickter Remedy-Aufruf darf einen Host bewegen.
  Mehrdeutige, veraltete, ungebundene oder falsche Fensterergebnisse aktivieren
  nie ersatzweise nur die Anwendung. `markSeen` folgt ausschließlich einem
  exakten Fenstertreffer. Die enge Terminal-Ausnahme verlangt eine nachweislich
  lebende Session, ein plausibles TTY und den unabhängigen Read-back genau
  dieses ausgewählten TTY. Ein bereits fokussiertes Ziel ist ein verifizierter
  No-op. Feedback liegt in einem eigenen nicht-aktivierenden Accessory-Panel
  und verändert die Hauptfenstergeometrie nicht. Die reale Hostmatrix bleibt
  offen; deterministische Fixtures ersetzen sie nicht.
- Ohne Accessibility bleibt der Statusmonitor vollständig funktionsfähig.
- Für den zuverlässigen VS-Code-Mehrfenstersprung braucht der aktuelle
  Fallback Bedienungshilfen; fehlen außerdem die fremden WindowServer-Titel,
  wird Bildschirmaufnahme erst nach dem erfolglosen freien Auflösungslauf
  angefragt. Terminal-Tabgenauigkeit benötigt separat Automation.
  Permission-freie WindowServer-Korrelation und ein exakt belegter Editor-CLI-
  Sprung bleiben verfügbar; eine bloße Host-App-Aktivierung ist kein Kanal.
  AX-abhängige
  Fensterwege benötigen weiterhin die Freigabe; eine erteilte Berechtigung
  ersetzt keine bestandene Navigationsmatrix.
- „Berechtigung auf diesem Mac“ beschreibt nur den aktuellen TCC-Befund,
  „Berechtigung für das konkrete Bundle“ dessen tatsächlich geprüfte
  Codeidentität und „bestandene Navigationsmatrix“ ausschließlich die
  ausgefüllten realen Hostfälle. Keiner dieser Begriffe ersetzt einen anderen.
- Electron-Fenster aus AX und WindowServer werden zusammengeführt; die
  beobachteten nackten Workspace-Titel sowie Titel mit Editor-/Dateisegmenten
  werden ausgewertet. Ein Klick erzwingt vor einer Ablehnung genau einen
  frischen Auflösungslauf.
- Fehlt trotzdem ein belastbarer Projektbezug oder sind mehrere Fenster nach
  denselben konservativen Regeln gleichwertig, bleibt die Zuordnung
  mehrdeutig. Eine live PID-/Startzeit-geprüfte Editorprozesskette beweist nur
  die Liveness der Session; nur eine eindeutige direkte Workspace-/Fenster-
  Korrelation darf die Host-CLI den Pfad auflösen lassen. Ein Projektname allein
  reicht nie.
- Ambiguous, stale or incomplete window evidence never triggers AX/AppleScript
  or application-only activation. Without a verified exact target, navigation
  is refused and the session remains unseen; the user may choose an explicit
  supported remedy or select the window manually.
- Ein fehlendes Projektfenster wird nie implizit in ein vorhandenes Fenster
  geladen. Nur die zweite Aktion „In neuem Fenster öffnen“ darf einen neuen
  Editor-Workspace starten.
- Version 0.1 besitzt keinen eingebauten Updater; Updates erfolgen manuell.
- Hook-Backups und App-Einstellungen werden durch „Sessiondaten löschen“ bewusst nicht entfernt.
- Der aktuelle Arbeitsstand ist nicht Developer-ID-signiert/notarisiert und daher kein öffentliches RC-Artefakt.
- **Hover-Chat-Titel nur aus dedizierten Providerfeldern.** Die Zeile unter
  dem Projektnamen erscheint nur, wenn Claude `ai-title`/`aiTitle`, Grok
  `generated_title`, Codex `thread_name` oder Kimi einen **nutzergesetzten**
  Custom-Titel (`state.json.title` bei `isCustomTitle == true`) schreibt und
  der Wert den Sanitizer besteht. Kein Fallback auf `firstPrompt`, History-
  `display`, Nachrichtenrümpfe oder Fenster-Titel. Kimis automatisch gesetzter
  Titel (`isCustomTitle == false`) ist der erste Prompt und wird deshalb nie
  gelesen; Qwen, DeepSeek und GLM haben kein dediziertes Titelfeld und zeigen
  keine Chat-Zeile. Claude-Roster-`name` mit `nameSource == derived` (Folder-N)
  wird bewusst nicht genutzt. Historische Claude-Transkripte ohne `ai-title`
  haben auf der Referenzmaschine nur teilweise Abdeckung (~71 % top-level);
  dort entfällt die Chat-Zeile. Labels werden zur Projektionszeit gelesen und
  nicht in `MonitorState` persistiert.
  Policy: [session-display-label](../architecture/session-display-label.md).
- **„Hintergrundarbeit" nur für Claude Code und nur über Datei-Frische.**
  Das blaue Signal entsteht aus der mtime von
  `<sessionId>/subagents/agent-*.jsonl` (nie aus deren Inhalt) mit 90-s-Fenster
  ([ADR-018](../architecture/adr-018-background-activity-signal.md)). Ein
  Hintergrund-Agent, der länger als 90 s in einem einzelnen stillen
  Werkzeugaufruf steckt, fällt bis zum nächsten Append auf „fertig" zurück;
  umgekehrt hält der letzte Append den Zustand bis zu 90 s über das echte Ende
  hinaus. Semi-reale Pipeline-Abnahme 2026-08-15 (synthetische Claude-Dateien,
  echter Scanner → Reducer → Persistenz → Projektion): 🔵 in 1 s, Rückfall auf
  🟢 89 s nach dem letzten Append, ohne neue Hauptranskript-Zeile. Protokoll:
  [background-activity-acceptance-2026-08-15](background-activity-acceptance-2026-08-15.md).
  Die reale AppKit-Abnahme folgte am 16.08.2026: sichtbares 🔵 und Rückfall auf
  🟢 93 s nach dem letzten Stamp
  ([B1–B6-Realfunktionsabnahme](b1-b6-real-acceptance-2026-08-16.md)).
  Codex- und Kimi-Kindstrukturen sind strukturell geeignete Kandidaten, aber
  nicht vermessen.
- **Board-Modus ohne Hover-Card.** Im erweiterten Session Board gibt es keine
  Hover-Detailkarte; die Tabellenspalten ersetzen sie (`PanelHoverPolicy` /
  `PanelPresentationPolicy`). Das ist Produktregel, kein Reliability-Bug.

## Strukturelle Obergrenzen der Statuserkennung (Stand 2026-08-09)

Gemessen mit `scripts/update-tracking-report.sh`; Begründungen in
[session-tracking-method-analysis.md](../experiments/session-tracking-method-analysis.md).

- **Grok one-shot (`--single`) and the agent transports are invisible to the
  roster reader.** Grok 1.0.34 writes a full session directory in one-shot
  mode but never lists the process in `~/.grok/active_sessions.json`
  (measured at 100 ms over the whole process lifetime), and the Grok source
  reads sessions only through that roster. One-shot runs therefore produce no
  session in AISM and no lifecycle or closure evidence; running `agent stdio`
  processes were not in the roster either. Interactive TUI sessions register
  and remain the acceptance path
  (Befund 2026-09-17).
- **Grok/Qwen process binding is conservative and not live-certified.** A roster
  PID now requires a unique holder of the exact session file and an unchanged
  kernel generation across the holder query. Ambiguity, missing proof, query
  timeout or PID reuse leaves the record unbound. `opened_at`/`started_at` are
  not interpreted as kernel start times. A five-second holder cache rechecks
  the kernel generation on each hit; same-generation file closure is only
  observed at the next holder sample. The 250 ms production query budget can
  reduce coverage on a busy Mac. Real file-open lifetime and process ancestry
  remain R5; synthetic controls do not establish provider behavior. Process
  evidence authority and ordering survive restart through schema V6, with
  explicit migration from V5. See RF-02.
- **Grok usage facts have no PID-reuse guard yet.** The usage overview's Grok
  facts (newest session totals, Grok's cost, "Rate-Limit") are taken from every
  roster entry whose PID is alive. After PID reuse they may describe a dead
  session as "Neueste laufende Sitzung". Comparing the process start with
  `opened_at` would need its semantics (process start or session begin), which
  remain an R5 question on real files; requiring the holder binding would hide
  facts wherever the file-open lifetime is unproven. The fail-closed fix is
  pending the owner's live check (ADR-021 addendum, review finding F5,
  2026-10-05).
- **Codex-Ende mit Recovery.** Der native `SessionEnd`-Hook ist der exakte
  Endpfad, kann beim 30-Minuten-Idle-Fall aber verspätet sein. Für verlorene,
  nicht vertraute oder nicht zugestellte Endereignisse greift die absichtlich
  langsame Prozess-Policy: 60 s Karenz, 5 min Reconciliation und
  30-s-Treibertakt. Im Recovery-Fixture liegen zwischen Prozesstod und
  `closed` dadurch rund 440 s; `processMissingHideAfter` blendet die Zeile für
  Nutzer bereits nach 90 s aus. Das misst einen Fehlerpfad, nicht den normalen
  Codex-Hookvertrag.
- **Gemini ohne Lifecycle-Kanten.** `BeforeAgent`/`AfterAgent` werden auf
  `UserPromptSubmit`/`Stop` abgebildet; `SessionStart` und `SessionEnd` sind
  installiert, wurden aber nie beobachtet. Start und Ende sind dort
  abgeleitet, nie beobachtet (siehe
  [Provider-Integrationen](../guides/provider-integrations.md)).
- **Mistral Vibe nur Turn-Ende.** Der Beginn eines Turns ist unsichtbar, der
  `working`-Recall damit nach oben begrenzt.
- **OTel-Latenzboden.** Übergänge, die nur OTel abdeckt, erben die
  Export-Batchgröße des Providers (in der Fixture 3–4 s). p95 unter 6 s ist
  erreichbar, Subsekunde auf OTel-only nicht.
- **Zustellfenster.** Zwischen einer Zustandsänderung und der ersten
  Beobachtung darüber kann kein Beobachter richtig liegen. Die rohe
  `falseConfidentRate` enthält dieses Fenster und wird deshalb nicht gegatet;
  gegatet wird `persistentFalseConfidentRate`.

Nicht auf dieser Liste stehen und bleiben harte Gates: `false-flaps-above-zero`
und `persistent-false-confident-above-zero`. Für sie gibt es keine
Provider-Ausrede, weil sie nicht von der Abdeckung abhängen, sondern davon, ob
AISM Unsicherheit als Sicherheit darstellt.

## Provider-Erkennung und Autostart (Stand 2026-08-03)

- **Erkennung sucht über `PATH` hinaus.** Eine aus dem Finder oder als Login-Item
  gestartete App erbt die LaunchServices-Umgebung, deren `PATH` nur
  `/usr/bin:/bin:/usr/sbin:/sbin` umfasst. Auf der Referenzmaschine liegt keine
  einzige Provider-CLI dort (`claude` in `~/.local/bin`, `codex` in
  `~/.npm-global/bin`, `grok` in `~/.grok/bin`, `kimi` in `~/.kimi-code/bin`).
  `ProviderVersionDetector` durchsucht deshalb zusätzlich die bekannten
  Installationsorte. Für npm-/env-basierte Wrapper erweitert auch der
  Versionsprozess seinen `PATH` um diese Orte; nicht erfolgreiche Prozesse und
  stderr werden nie als Version akzeptiert. Die Liste ist notwendigerweise
  unvollständig: ein Provider an einem ungewöhnlichen Ort wird weiterhin nicht
  erkannt.
- **Erkennung ist kein Installationsgatter.** `reconcile` prüft das
  Konfigurationsverzeichnis des Providers, nicht seine Binary. Eine
  fehlgeschlagene Versionserkennung verzögert die Einrichtung also nicht, sie
  kostet nur die Versionsanzeige in der Diagnose.
- **Reconcile läuft im Minutentakt, nicht nur bei Versionswechsel.** Vorher hing
  die Reparatur an einer erkannten Versionsänderung; bei leerer Versionskarte
  wurde diese Bedingung nie wahr, und ein bei laufender App installierter
  Provider blieb bis zum nächsten Start unkonfiguriert. Der Aufruf ist
  idempotent, eine ruhige Minute schreibt und protokolliert nichts.
- **Autostart ist eine eigene Auswahl im Onboarding** (Seite „Funktionen“, Schalter
  „Beim Anmelden starten“) und ändert sich nie beim Abschluss. macOS kann eine
  Freigabe in den Systemeinstellungen verlangen (`requiresApproval`); das Onboarding
  zeigt dann „Wartet auf deine Freigabe“ mit Link, die Einstellungen erklären es ebenfalls.
- **Keine automatische Einrichtung vor der Einwilligung (seit 2026-10-02).** Solange das
  Onboarding nicht abgeschlossen und die Seite „Deine Tools“ nicht verlassen ist,
  schreibt kein unbeaufsichtigter Pfad in Provider-Konfigurationen (Start/Wake-Reconcile,
  Minuten-Tick, `IntegrationGuardian`, `aism serve`). Wer das alte Onboarding nie abgeschlossen hat,
  bekommt deshalb keine automatische Einrichtung, bis er das neue beendet; er sieht es
  bei jedem Start. Abgeschlossene Installationen sind nicht betroffen.
- **`IntegrationGuardian` installiert für abgemeldete Nutzer nicht mehr nach
  (seit 2026-10-02).** Er hat bisher auch bei einem bestehenden Opt-out
  („Aus allen KI-Tools entfernen“ oder abgelehnte Einwilligung) die Claude-Hooks
  wieder angelegt, weil seine Reparatur außerhalb der Opt-out-Prüfung lag. Jetzt gilt
  dieselbe Sperre wie für den Provider-Reconcile. Reparatur einer bestehenden,
  eingewilligten Installation bleibt unverändert.
- **Onboarding zeigt Anmeldung und Kontingente nicht.** Anmelden und API-Schlüssel
  bleiben unter Einstellungen › Anbieter, damit das Onboarding keinen Kontingentabruf
  (Netzwerk, ADR-021) auslöst.
- **Schrift im Onboarding ist die Systemschrift** (`BrandTypography`, bis die
  Lizenzprüfung aus `docs/design/typography.md` bestanden ist).
- **Vier Kopien der `sun_path`-Grenze bestehen fort** (ServerKit, ServerHost,
  RelayKit) neben dem neuen `UnixSocketPath`. Bewusst nicht zusammengeführt,
  solange `Package.swift` nicht committete Änderungen trägt; die Zusammenführung
  in ein gemeinsames Modul bleibt offen.

## Nutzungsanzeige (Stand 2026-09-05)

- **Keine Preise.** Die Preistabelle und die Kostenberechnung sind entfernt;
  API- und API-Credit-Sessions zeigen exakte Session-Tokens (Ein- und Ausgabe,
  Cache-Tokens bleiben im Ledger). Ein wöchentliches Nachladen von Preisen
  wurde geprüft und verworfen: Netzaufruf gegen Quellen ohne maschinenlesbare
  Preisliste (ADR-020, Zusatz 2026-09-05).
- **Claude-Zähler gelten erst ab Beobachtungsstart.** Transkripte haben kein
  kumulatives Feld; AISM zählt ab dem Moment, in dem es die Session erstmals
  sieht (kein Backfill). Die Hoverkarte sagt das explizit („seit
  Beobachtungsstart"). Ein App-Neustart setzt den Zähler zurück.
- **Codex-Zähler sind providerkumuliert („Session-Gesamt").**
- **Abo-Fenster: genau das, was der Anbieter meldet.** Codex schreibt seine
  Fenster in die Rollouts (`used_percent`, `window_minutes`, `resets_at`);
  Claude Code meldet `five_hour` und `seven_day` über die offizielle
  Status-Line, die AISM als `aism statusline` neben den Hooks registriert.
  Eine bereits vorhandene fremde Status-Line wird umschlossen (ihre Ausgabe
  bleibt unverändert, ihr Kommando wird bei Deinstallation wiederhergestellt).
  Die Fenster erscheinen erst nach der ersten API-Antwort einer Session und
  nur für Pro/Max-Konten; API-Konten schreiben nichts. Älter als 15 Minuten
  oder nach Reset wird der Wert „nicht verfügbar". Der Claude-Code-Footer
  zeigt mit installierter Bridge eine Minimalzeile (`[Modell] ctx n %`) statt
  seiner Tastaturhinweise; das ist Claude Codes dokumentiertes Verhalten für
  jede konfigurierte Status-Line. Groks lokale Billing-Felder sind weiterhin
  nur aus synthetischen Fixtures bekannt und nicht registriert.
  Codex-`rate_limit_reached_type` wird nicht als Signal gemappt.
- **Providerabdeckung bleibt bewusst ungleich.** Claude Code und Codex liefern
  Tokens plus Abo-Fenster. Die Nutzungslimit-Übersicht (Tacho-Symbol im Panel,
  ADR-021) zeigt zusätzlich Guthaben bzw. Key-Limit für DeepSeek, Kimi (API)
  und OpenRouter. Bei OpenRouter ist „genutzt“ nur die Zahl des gemeldeten
  Reset-Zeitraums (`usage_daily`, `usage_weekly` oder `usage_monthly`); die
  Gesamtzahl `usage` wird dafür nicht eingesetzt. Antwortet DeepSeek mit `is_available: false`, werden die
  Beträge im Body nicht angezeigt („Kontingent derzeit nicht verfügbar“).
  Grok, Qwen, Mistral und Kilo Code lassen sich anmelden, haben aber
  keine offizielle Kontingentquelle und zeigen „Kontingent vom Anbieter nicht
  bereitgestellt“. Ein dort hinterlegter API-Schlüssel wird nicht gesendet.
  Codex-Werte fragt AISM bei angemeldetem Codex über `codex app-server`
  (`account/rateLimits/read`) ab, auch ohne laufende Session (ADR-021,
  Ergänzung 2026-10-07). Die Schnittstelle ist laut Codex noch experimentell;
  scheitert der Abruf, zeigt die Übersicht die Fenster der laufenden Session
  oder aus Codex' Session-Logs mit ihrem Stand.
  Für Grok und Kilo Code bedeutet „Angemeldet (lokal erkannt)“ nur, dass die
  Anmeldedatei des Clients existiert, nicht eine geprüfte Anmeldung. Xiaomi
  MiMo prüft AISM seit 2026-10-06 mit `mimo providers whoami`; auch dieser
  Befehl schaut nur in MiMos lokalen Anmeldespeicher. Den Codex-Plan
  („Angemeldet · Pro“) liest AISM aus der jüngeren von zwei Quellen: der
  Antwort von `codex app-server` oder dem letzten `rate_limits.plan_type` der
  Codex-Session-Logs, jeweils nur, wenn sie jünger ist als Codex'
  Anmeldedatei; sonst bleibt „Angemeldet über ChatGPT“.
- **Bridge noch nicht am installierten Paket abgenommen.** Die Installation,
  das Umschließen und das Kontingentlesen sind durch Tests belegt; der
  Live-Nachweis (Balken nach der ersten Antwort einer Pro/Max-Session) steht
  aus.
- **Der Usage-Kanal ist abgeleitete Anzeige, kein Session-Zustand.** Er läuft
  bewusst nicht über `MonitorState`/Persistenz (ADR-020): keine Migration,
  keine Persistenz-Schreiblast, aber auch kein Überleben eines Neustarts.

## Configuration ownership follow-up — 2026-09-06

Status-line wrapping preserves the complete foreign command string, including
whitespace. Successful JSON writes may normalize document formatting. Only the
complete canonical command at the current executable or recognized shipped
bundle path is owned. Modified self-invocations, pipelines appended to them,
invalid wrapping tokens and ambiguous old development paths are refused without
changing the file or creating a backup. An old development install can require
manual inspection; basename equality alone is not ownership.

Hook/status-line preflight prevents known malformed configurations from causing
partial changes during combined install, repair and uninstall. The writes remain
sequential, with atomic replacement per write; a later I/O failure or concurrent
external edit is not covered by a cross-operation transaction. Backups support
recovery, but the combined result reports only one backup filename. No transaction
or byte-for-byte whole-document round trip is claimed. Malformed status lines now
surface as blocked configuration in provider diagnostics. Missing/foreign status
lines can coexist with fully configured lifecycle hooks.
