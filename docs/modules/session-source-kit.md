# SessionSourceKit

Liest den Sessionzustand, den die Provider selbst auf Platte schreiben, und wandelt ihn in `SessionEvent`s. Reines Modul, hängt nur von `DomainCore` ab.

## Warum es existiert

Hooks waren die einzige Statusquelle. Brachen sie, hatte die App keine Möglichkeit, das zu bemerken oder sich zu erholen, und Sessions, die vor ihr gestartet waren, blieben unsichtbar. Zwischen `UserPromptSubmit` und `Stop` kam außerdem gar keine Evidenz, sodass ein Turn über 10 Minuten auf „unsicher" verfiel, während er nachweislich arbeitete.

## Typen

| Typ | Zweck |
|---|---|
| `TurnPhase` | `toolRunning`, `modelCallInFlight`, `userTurnStarted`, `turnFinished`, `sessionLimitReached`, `awaitingUserPermission`, `indeterminate` |
| `BlockShape` | OptionSet der Content-Block-**Typen**, nie ihr Inhalt |
| `ObservedSession` | eine Session, wie die Providerdateien sie beschreiben |
| `ObservationBasis` | `structural`, `growthOnly`, `rosterOnly`: wie viel eine Beobachtung wirklich weiß |
| `LocalSourceScanner` | reiner Differ, Ledger rein, Ereignisse raus |
| `LocalSourceDriver` | eine Scan-und-Anwenden-Runde, über Closures statt über den State-Stream |
| `DirectoryWatcher` | vnode-Quellen, isoliert mit `start`/`stop` und fd-schließendem `deinit` |
| `CodexOpenSessionProcessLocator` | entdeckt bis zu 256 offen gehaltene Rollouts und ordnet bestätigte Top-Level-Dateien content-frei ihrem Codex-PID und Editor-Prozessbaum zu |
| `SessionDisplayLabel` / `SessionDisplayLabelSanitizer` | allowlisted hover chat title (separate from turn phase); max 80, no controls |
| `ClaudeSessionLabelReader` | last transcript `ai-title` → `aiTitle` only |
| `GrokSessionLabelReader` | `summary.json` `generated_title` only |
| `CodexSessionLabelReader` | `session_index.jsonl` `thread_name` by exact `id` |

## Datenschutzgrenze

Gelesen werden ausschließlich `type`, `timestamp`, `stop_reason`, `role`, `isSidechain` und die Typen der Content-Blöcke. Der Rückgabetyp kann Text nicht ausdrücken; `SchemaShapeTests` erzwingt das per `Mirror` und hat dafür einen eigenen Selbsttest.

**Session display labels (hover chat line)** are a separate allowlisted path:
dedicated provider title fields only (`aiTitle`, `generated_title`,
`thread_name`), hard sanitizer bounds, never `firstPrompt` / history `display`
/ message bodies. Readers (`ClaudeSessionLabelReader`,
`GrokSessionLabelReader`, `CodexSessionLabelReader`) decode only those keys and
return `SessionDisplayLabel?`. Normative policy:
[session-display-label.md](../architecture/session-display-label.md). Those
types must not widen the structural turn-phase vocabulary above.

**Usage extraction (session hover card)** is a third allowlisted path
([ADR-020](../architecture/adr-020-session-usage-channel.md)):
`UsageReportingSource`-konforme Quellen lesen ausschließlich allowlistete
Strukturen: Claude Code `message.usage`/`message.model`, Codex
`token_count`/`turn_context` sowie primäre und sekundäre `rate_limits`, Grok
den jüngsten vollständigen Billing-Snapshot aus dem begrenzten Tail von
`~/.grok/logs/unified.jsonl`. Codex-Plan und Grok-Abo-Tier werden beim Parsen
auf payloadfreie Zustände abgebildet und der Rohtext verworfen. Die Typen (`SessionUsageSample`,
`UsageAccumulator`) trägt der `SchemaShapeTests`-Walk; ein End-to-End-
Leak-Test belegt, dass kein Inhalt aus den Dateien in den Usage-Kanal
gelangt. Der Kanal ist abgeleitete Anzeige: kein `MonitorState`, keine
Persistenz, kein Relay/OTLP. Gelesen wird nur über das begrenzende
`readAppended`-Primitiv oder einen begrenzten Tail, nie über ein
Voll-Lese-Primitiv. Abo-Snapshots altern nach 15 Minuten aus; AISM errechnet
kein Kontingent aus Tokenzahlen.

`~/.claude/ide/*.lock` wird **nicht** gelesen: die Datei enthält einen `authToken`, und jeder Parse würde ihn materialisieren.

Für Codex liest ein eigenes, auf 64 KiB begrenztes Header-Primitive die erste
vollständige `session_meta`-Zeile und dekodiert ausschließlich `id`, `cwd`,
`timestamp`, `parent_thread_id` sowie das Vorhandensein von
`source.subagent`. Unbekannte Felder können im Rückgabetyp nicht ausgedrückt
werden. Der aktuelle Turn-Status wird davon getrennt weiterhin nur aus dem
begrenzten Dateiende gelesen.

Zusätzlich wird einmal pro Scan die Betriebssystem-Zuordnung „welcher
`codex`-Prozess hält welche `rollout-…<session-id>.jsonl` offen?“ abgefragt.
Damit können alte, aber noch offene Sessions außerhalb des schnellen
Heute-/Gestern-Scans wiedergefunden werden. Es werden höchstens 256 Kandidaten
akzeptiert; jeder muss kanonisch und symlinkfrei strikt unter
`~/.codex/sessions/YYYY/MM/DD/` liegen, einen gültigen UUID-Dateinamen besitzen
und dieselbe begrenzte `session_meta`-Prüfung bestehen. `lsof`-Fehler,
Zeitüberschreitung oder ungültige Ausgabe fallen ohne Statusbehauptung auf den
schnellen Scan zurück. Das Ergebnis liegt fünf Sekunden im RAM; persistiert
werden nur die ohnehin inventarisierten PID-/Startzeit-/Prozessbaumfelder.

## Grenzen, die kein Kommentar sind, sondern Code

- Es gibt keine Voll-Lese-Primitive. `LocalFileSystem` bietet nur `readTail`,
  `readFirstLine` und ein gedeckeltes `readSmallFile`. Das größte gemessene
  Transkript ist 66 MB.
- Verzeichnisscans sind nicht-rekursiv, damit Subagent-Transkripte (`<sessionId>/subagents/`) nie dem Elternteil zugerechnet werden. Zusätzlich werden `isSidechain`-Zeilen verworfen.
- PID-Reuse wird abgewiesen, indem die `sysctl`-Startzeit gegen `startedAt` aus der Registry geprüft wird. `procStart` wird nie geparst: es hat Sekundenauflösung, `LibprocProcessProbe` verlangt Mikrosekundengleichheit.
- Eine unlesbare Registry meldet `rosterReadable: false`. Der Differ liest das nie als „nichts läuft".
- Exakte Hook-Prozessketten dürfen durch eine kürzere lokale Beobachtung nie
  wieder auf `[Agent-PID]` reduziert werden. Der Reducer nimmt von
  `.localStore` nur fehlende oder reichere Prozessketten an.
- Der Codex-Prozessfinder ist auf 250 ms begrenzt und schlägt geschlossen fehl:
  kein Treffer bedeutet weiterhin die sichere 15-Minuten-Frischelogik, nie
  eine erfundene PID.
- Pfade außerhalb der Codex-Sessionwurzel, Symlinks, ungültige Datumsstruktur,
  ungültige UUID-Dateinamen und mehr als 256 offene Kandidaten werden verworfen.
- Codex-Rollouts mit exaktem `parent_thread_id` oder `source.subagent` sind
  interne Child-Ausführungen und werden nicht als Top-Level-Sessions gemeldet.
  Ein unlesbarer oder unbekannter Header wird nicht geraten, sondern gezählt
  und ausgelassen. Bereits früher persistierte Child-Zeilen werden sofort über
  den geordneten Reconciliation-Pfad geschlossen.

## Adapter

| Adapter | Stufe | Beitrag |
|---|---|---|
| `ClaudeCodeLocalSource` | `verifiedOnReferenceMachine` | Existenz, Identität, Prozess, Turn-Phase |
| `CodexLocalSource` | `verifiedOnReferenceMachine` | Top-Level-Identität, Startzeit und Projekt aus der ersten `session_meta`-Zeile; interne `parent_thread_id`-/`source.subagent`-Rollouts werden ausgeschlossen. Turn-Phase aus `event_msg` und den Werkzeugkanten in `response_item` (`function_call` → `toolRunning`, `*_output` → `modelCallInFlight`); unveränderte Rollouts überspringen den Tail-Read; nur bei klassifiziertem offenem Top-Level-Rollout exakte PID/Editor-Ancestry, sonst 15-min-Frischefenster |
| `GrokLocalSource` | `pathsVerifiedOnly` | Roster `active_sessions.json` plus Turn-Phase aus strukturellen `events.jsonl`-Kanten (`type`/`phase`/`ts` only); ohne Events `rosterOnly`/`indeterminate`. Eine unbeantwortete Freigabeanfrage wird `awaitingUserPermission` (siehe unten). Prozessancestry folgt separat. |
| `KimiCodeLocalSource` | `pathsVerifiedOnly` | Identität und Arbeitsverzeichnis aus `session_index.jsonl`, Turn-Phase aus `<sessionDir>/agents/main/wire.jsonl` (`type`/`event.type`/`time` only, `time` in Epoch-Millisekunden). Nie `turnFinished`: `step.end` wird immer von `usage.record` gefolgt und dieses Paar in 518 von 619 Fällen von einem neuen `step.begin`, das Turn-Ende ist also nicht belegt. Keine PID (Prozessidentität ungeprüft). Subagenten unter `agents/agent-N` werden nicht gelesen. |
| `DeclaredUnverifiedSource` | `declaredUnverified` | liest nichts, nimmt keine Pfade an |

## Ereignisse

| Bedingung | `EventKind` | `observedAt` |
|---|---|---|
| unbekannter Key | `.localSessionObserved` | `startedAt ?? phaseAt` |
| Übergang in eine aktive Phase | `.localTurnActive` | Zeilenzeitstempel |
| Übergang nach `turnFinished` | `.localTurnIdle` | Zeilenzeitstempel |
| `max_tokens` / Session-Limit erkannt | `.localTurnLimitReached` | Zeilenzeitstempel |
| aktive Phase hält an, Intervall abgelaufen | `.localHeartbeat` | mtime des Transkripts |
| `turnFinished` bleibt im Roster, Intervall abgelaufen | `.localTurnIdle` (Reaffirmation) | `now` |
| Session-Limit bleibt im Roster, Intervall abgelaufen | `.localTurnLimitReached` (Reaffirmation) | `now` |
| `cwd` geändert | `.metadataOnly` | `now` |
| Subagent-Transkript frischer als zuletzt gemeldet, Intervall abgelaufen | `.localBackgroundActive` | mtime der Subagent-Datei |
| eine bereits bekannte Session erhält erstmals eine PID/Prozesskette | `.metadataOnly` mit prozessstabiler ID | `now` |
| ein früher sichtbarer Key wird im Providerheader als interner Child erkannt | `.endedByReconciliation`, ohne Missing-Grace | `now` |
| Key verschwunden, Registry lesbar, **Grace 60 s** (`rosterMissingToStale` / `localRosterMissingToStale`) | erst nach Grace: `.processMissing` | `now` (nach Grace) |
| Key erstmals verschwunden (innerhalb Grace) | *(nichts; Ledger merkt `disappearedSince`)* | – |
| Registry unlesbar | *(nichts)* | – |

Roster-Verschwinden und Prozessprobe teilen dieselbe 60-s-Grace, bevor `stale(processMissing)` entsteht. Danach gelten die Hide-/End-Uhren der End-Detection-Policy (90 s Panel-Hide, 5 min State-End). Siehe [session-end-detection.md](../architecture/session-end-detection.md).

Die `turnFinished`-Reaffirmation (seit 2026-07-31) stempelt den lokalen Slot mit
Scanzeit neu, solange die Session im Provider-Roster steht. Ohne sie alterte
`localArtifact` nach 90 s aus und ein abgelaufenes terminales Hook-`error`
konnte die Zeile dauerhaft als Fehler malen, obwohl die Datei weiter
`turnFinished` sagt.

## Freigabe-Wartezustand aus lokalen Dateien

Grok schreibt Freigabevorgänge als vier Zeilen in `events.jsonl`:
`phase_changed{permission_prompt}`, `permission_requested`,
`permission_resolved`, dann die Folgephase. Steht eine Anfrage offen, ist
`permission_requested` die letzte Zeile der Datei. Weil der Tail rückwärts
gelesen wird, sieht der Klassifizierer die Auflösung immer **vor** der Anfrage,
die sie beantwortet; ein einziges Bool paart die beiden und überspringt sie. Das
genügt, weil über den gesamten gemessenen Bestand nie zwei Anfragen gleichzeitig
offen standen und Anfrage und Auflösung stets benachbart waren.

`phase_changed{permission_prompt}` wird bewusst nicht ausgewertet: es feuert
exakt einmal pro Anfrage und immer direkt darüber, sagt also nichts, was die
Anfrage nicht präziser und paarbar sagt.

Die Quelle meldet nur die Tatsache. Ob daraus ein Ereignis wird, entscheidet
`LocalSourceScanner` über die Verweildauer `permissionDwell` (3 s):

| Wartezeit bis zur Auflösung | Anteil | wird angezeigt |
|---|---|---|
| unter 500 ms | 98,95 % | nein |
| 500 ms bis 3 s | 0,54 % | nein |
| über 3 s (bis 23,4 s gemessen) | 0,51 % | ja |

Gemessen an 2958 Freigabevorgängen einer realen Installation (p50 0 ms, p90
14 ms, p99 1452 ms). Nach unten begrenzt der 1-s-Scantakt die Schwelle, nach
oben der Nutzen. Ein einmal gemeldeter Wartezustand wird alle 15 s neu
bestätigt, weil eine unbeantwortete Anfrage keine weiteren Schreibvorgänge
erzeugt und der lokale Slot sonst nach 90 s auf „unklar" zerfiele. Das Intervall
liegt bewusst über der `hookFreshness` von 10 s, damit G3 nicht jede Meldung
unterdrücken kann.

Event-IDs sind aus der Beobachtung abgeleitet, nicht zufällig. Eine erneut ausgegebene identische Beobachtung wird dadurch von `MonitorState.recentEventIDs` verworfen, ohne den Zustand erneut zu schreiben.

## Verwandt

- [domain-core.md](domain-core.md) für `EventSource.localStore` und die Schreibgates
- [server-host.md](server-host.md) für die Taktung
- Design-Spec
