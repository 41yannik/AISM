# Plattformübergreifendes AI-Session-Tracking: Analyse und A/B-Entscheidung

Stand: 9. August 2026

Die Tabellen in diesem Dokument werden erzeugt, nicht geschrieben:
`scripts/update-tracking-report.sh` führt das Lab aus und ersetzt den
markierten Ranking-Block durch die Ausgabe von `report.md`.

## Ergebnis

Für AISMs passives Beobachtungsmodell ist ein **provider-nativer
Event-first-Hybrid** die stärkste Qualitätsarchitektur:

1. native Lifecycle-Hooks als primärer passiver Live-Kanal,
2. strukturierte Runtime-Events in einem ausdrücklich von AISM gestarteten und
   kontrollierten Client,
3. OpenTelemetry als standardisierter Ereignis-/Metrikkanal,
4. lokale Session-Artefakte ausschließlich als Recovery- und
   Reconciliation-Layer.

MCP bleibt eine Negativ-/Kostenkontrolle außerhalb des Produktionspfads. Der
gewichtete Gesamtscore bevorzugt zwar die Ablation ohne Artefakte, weil sie
weniger Ressourcen benötigt. Der vollständige Event-first-Pfad erreicht aber
die höhere Genauigkeit und deckt Start-vor-AISM sowie Recovery ab. Deshalb
bleiben Artefakte im Produkt enthalten, dürfen frische exakte Evidenz jedoch
nie überschreiben.

### Vollständiges Ranking des mitgelieferten Contract-/Chaos-Laufs

Jede Zeile weist ihre **Engine** aus. Das ist keine Kosmetik: `productionAISM`
läuft durch den ausgelieferten `Reducer` und `SessionProjector`,
`weightedFusion` ruft nur die pure `FusionEngine`. Zeilen unterschiedlicher
Engines sind ohne diese Angabe nicht vergleichbar, und genau daran hat die
frühere Fassung dieses Dokuments gekrankt.

<!-- BEGIN ranking (generiert) -->

| Rang | Variante | Engine | Gate | Gesamt | Qualität | Effizienz | Genauigkeit | Macro-F1 | Transition-Recall | p50-Latenz | p95-Latenz | Resource Units |
|---:|---|---|:---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 1 | Event-first ohne Artefakte (`event-first-no-artifacts`, productionCandidate) | `weightedFusion` | ✓ | 77.237 | 89.921 | 26.502 | 89.7 % | 92.5 % | 98.5 % | 0.41 s | 22.99 s | 268.705 |
| 2 | Produktionspfad: Event-first ohne Artefakte (`prod-event-first-no-artifacts`, productionCandidate) | `productionAISM` | ✓ | 76.962 | 89.341 | 27.447 | 88.8 % | 92.0 % | 98.5 % | 0.41 s | 27.91 s | 256.141 |
| 3 | B – Runtime Event-first Hybrid (`event-first`, productionCandidate) | `weightedFusion` | ✓ | 76.504 | 91.859 | 15.083 | 91.6 % | 94.7 % | 100.0 % | 0.33 s | 23.19 s | 521.338 |
| 4 | Produktionspfad: Runtime Event-first Hybrid (`prod-event-first`, productionCandidate) | `productionAISM` | ✓ | 76.107 | 91.177 | 15.827 | 90.7 % | 94.0 % | 100.0 % | 0.33 s | 28.11 s | 485.008 |
| 5 | Event-first ohne OTel (`event-first-no-otel`, productionCandidate) | `weightedFusion` | ✓ | 76.055 | 89.831 | 20.952 | 90.9 % | 91.7 % | 94.6 % | 0.25 s | 22.80 s | 384.906 |
| 6 | Produktionspfad: Event-first ohne OTel (`prod-event-first-no-otel`, productionCandidate) | `productionAISM` | ✓ | 75.384 | 88.761 | 21.877 | 89.6 % | 90.0 % | 94.6 % | 0.25 s | 27.73 s | 360.141 |
| 7 | Event-first ohne Runtime (`event-first-no-runtime`, productionCandidate) | `weightedFusion` | ✓ | 73.851 | 87.871 | 17.769 | 87.1 % | 90.4 % | 96.5 % | 0.77 s | 27.93 s | 468.723 |
| 8 | A – AISM heute (`current-aism`, productionCandidate) | `productionAISM` | ✓ | 73.835 | 85.181 | 28.449 | 85.6 % | 85.7 % | 91.2 % | 0.36 s | 29.84 s | 308.525 |
| 9 | Produktionspfad: Event-first ohne Runtime (`prod-event-first-no-runtime`, productionCandidate) | `productionAISM` | ✓ | 73.553 | 87.274 | 18.669 | 86.1 % | 89.9 % | 96.5 % | 0.77 s | 33.16 s | 433.393 |
| 10 | Hooks + MCP-Heartbeat (`mcp-fallback`, productionCandidate) | `weightedFusion` | ✓ | 73.250 | 86.193 | 21.478 | 86.9 % | 87.2 % | 91.2 % | 0.36 s | 24.61 s | 376.408 |
| 11 | Hooks only (`hooks-only`, productionCandidate) | `productionAISM` | – | 75.713 | 71.517 | 92.500 | 72.7 % | 72.8 % | 79.7 % | 0.10 s | 33.30 s | 79.658 |
| 12 | Lokale Artefakte only (`artifacts-only`, productionCandidate) | `productionAISM` | – | 53.695 | 55.213 | 47.624 | 56.6 % | 41.6 % | 58.8 % | 2.75 s | 34.00 s | 228.867 |
| 13 | ACP-Bridge (`acp-bridge`, researchOnly) | `weightedFusion` | ✓ | 80.627 | 95.796 | 19.954 | 95.0 % | 93.1 % | 98.5 % | 0.25 s | 0.50 s | 428.043 |
| 14 | Engine-Kontrolle: current-aism-Sensoren in der FusionEngine (`engine-control-weighted-current`, researchOnly) | `weightedFusion` | ✓ | 74.403 | 86.192 | 27.249 | 86.9 % | 87.2 % | 91.2 % | 0.36 s | 24.61 s | 332.291 |
| 15 | Lokaler Provider-Proxy (`local-proxy`, researchOnly) | `weightedFusion` | – | 62.088 | 73.273 | 17.351 | 76.6 % | 62.1 % | 74.2 % | 0.69 s | 22.97 s | 462.273 |
| 16 | Full Hybrid + MCP (`full-hybrid`, negativeControl) | `weightedFusion` | ✓ | 76.105 | 91.787 | 13.378 | 91.6 % | 94.7 % | 100.0 % | 0.33 s | 23.19 s | 565.455 |
| 17 | Usage-/Account-API only (`usage-only`, negativeControl) | `weightedFusion` | – | 19.969 | 10.714 | 56.989 | 0.0 % | 0.0 % | 0.0 % | – | – | 129.750 |

Sieger: `prod-event-first-no-artifacts`. Produktionsbereit: nein. Offene Gates: accuracy-below-98, macro-f1-below-97, transition-recall-below-100, actionable-recall-below-100, persistent-false-confident-above-zero, false-flaps-above-zero, real-support-matrix-not-attested, real-reference-runs-0-of-100, conflict-free-shadow-days-0-of-7.

<!-- END ranking (generiert) -->

### Was dieser Lauf gegenüber der ersten Fassung klärt

1. **Der Sieger läuft jetzt auf dem ausgelieferten Codepfad.**
   `prod-event-first-no-artifacts` und sein Lab-Zwilling
   `event-first-no-artifacts` liegen in derselben Qualitätsklasse; der
   Produktionspfad bleibt innerhalb eines Prozentpunkts bei Genauigkeit und
   Macro-F1 und erreicht denselben Transition-Recall. Die Architektur trägt
   also, und nicht nur die Lab-Abstraktion. Ein Test hält das fest
   (`testReferenceDecisionSelectsEventFirstAndKeepsACPResearchOnly`).
2. **Der Engine-Effekt ist klein, der Sensor-Effekt groß.** Die Kontrolle
   `engine-control-weighted-current` fährt denselben Sensorumfang wie
   `current-aism` durch die andere Engine, mit nahezu gleichem Ergebnis. Der
   Abstand zum Sieger kommt aus Runtime-Events und OTel, nicht aus der
   Fusionslogik.
3. **Erst der Zwilling machte einen echten Produktionsfehler sichtbar.** Vor
   dem Fix lag der Produktionspfad bei 6,27 % false-confident gegen 4,65 % im
   Lab, bei identischen Zuständen. Ursache: `EventSource` verdrahtete jede
   OTel-Aufzeichnung hart auf `exact`. Ein gebatchter oder nachgereichter
   Datensatz beschreibt aber die Vergangenheit. `SessionEvent` trägt jetzt eine
   optionale, ausschließlich abschwächende `evidenceConfidence`, und der
   OTLP-Parser stuft Datensätze mit mehr als 30 s Zustellverzug auf
   `heuristic` herunter.
4. **Hooks allein bleiben deutlich schwächer als jeder Hybrid.** Der neue
   vollständige native Codex-Hook-Lifecycle verbessert den Hook-Arm sichtbar;
   `otel-batch-delay`, `lost-stop-hook` und der verlorene Endevent-Fall zeigen
   dennoch, warum Bestätigung und Recovery erforderlich bleiben.
5. **Die Arbitrierung war der größte Einzelfehler, nicht die Sensorwahl.**
   `authoritativeFreshness` war spezifiziert, aber nie gelesen, sodass ein
   Hook-Zeuge von vor Minuten frische widersprechende Evidenz jedes anderen
   Sensors überstimmte. Vor dem Fix lagen alle Varianten mit Hook auf
   `lost-stop-hook` bei identischen 33,2 % Genauigkeit, unabhängig davon, wie
   viele weitere Sensoren aktiv waren; zusätzliche Sensoren halfen also
   überhaupt nicht. Details in [state-model.md](../architecture/state-model.md).

ACP erreicht in derselben synthetischen Suite die höchste Rohqualität, ist aber
kein passiver Drop-in-Sensor: AISM müsste als ACP-Client/Bridge die Agents
starten. Darum ist ACP `researchOnly` und nicht Produktsieger. Dasselbe gilt für
den lokalen Provider-Proxy wegen Auth-, Datenschutz-, ToS- und Wartungsrisiko.

Diese Zahlen sind die Referenz-Fixture, nicht die Behauptung einer bereits
abgeschlossenen realen Provider-Abnahme. Das Produktions-Release-Gate ist
weiterhin **nicht bestanden**: 98 % Genauigkeit, 97 % Macro-F1, 100 %
Actionable Recall und 0 % zustellbereinigte false-confident werden noch nicht
erreicht; außerdem fehlen 100 reale Referenzläufe, die vollständige
Supportmatrix und sieben konfliktfreie Shadow-Tage. Der ausführbare Report weist
diese Grenze maschinenlesbar aus.

## Implementierter V3-Produktpfad

Der aktuelle Produktpfad ist nach dieser Umsetzung:

```text
Runtime/App-Server -> aism launch -> strukturfreier JSON-RPC-Observer --+
Provider-Hook      -> aism relay -> WireEvent --------------------------+--> SessionEvent
OTLP/HTTP-Protobuf -> Loopback + Bearer -> feste Attribut-Allowlist ----+
Provider-Datei     -> verifizierter Recovery-Adapter -------------------+

SessionEvent -> DomainCore.Reducer -> V3 Evidence Ledger
             -> produktive FusionEngine -> EffectiveSession -> Panel/Diagnose
```

Genau dieser Pfad wird gemessen: die `prod-*`-Varianten schicken Runtime-,
Hook- und OTLP-Beobachtungen durch den echten `Reducer` und `SessionProjector`.
Die `weightedFusion`-Varianten bleiben als Vergleichsarm bestehen, weil sie die
Fusionsregeln ohne Reducer-Semantik isolieren. `current-aism` bleibt als
V2-Kontroll- und Rollbackprojektion einen Release lang erhalten.

Umgesetzt sind:

- ein V3-Ledger pro Sensor für Status und Liveness samt V1/V2-Backupmigration;
- deterministische Autorität, TTL, Provenienz, feste Reason-Codes und
  `unknown + conflict` bei widersprüchlicher exakter Evidenz;
- keine Hochstufung mehrerer Heuristiken zu „exakt“;
- exakte Parent-ID-basierte Subagent-Aggregation ohne geratenes Zusammenführen;
- Shadow-, Legacy- und Fusion-Modus über `AISM_FUSION_MODE`;
- automatische, eigentumssichere Claude-/Gemini-/Kimi-Konfiguration sowie
  native Codex-Hooks und eine davon unabhängige, konfliktblockierende
  Codex-OTel-Konfiguration;
- ein authentifizierter, nur an `127.0.0.1` gebundener
  OTLP/HTTP-Protobuf-Empfänger für `/v1/logs`;
- kontrollierte Runtime-Bridges für Codex und Kimi über `aism launch`;
- kanalgenaue Codex-Gesundheit und Status-, Konflikt-, Sensor-, Parser-, Drop-
  und Versionsdiagnose in CLI/UI;
- ein neuer, Codex-only Shadow-Log, abrufbar über
  `aism tracking shadow --provider codex --json`, damit frühere Shadow-Tage
  nicht in das Aktivierungsgate eingehen.

Aktuelle Sensorabdeckung:

| Provider | Hooks | lokale Quelle | aktueller Beweisgrad |
|---|---|---|---|
| Claude Code | Lifecycle-Hooks | OTel + verifizierte Artefakte | automatisch verwaltet; reale Versionsmatrix offen |
| Codex | native Lifecycle-Hooks; kontrollierter App Server | OTel + begrenzte Rollout-/Prozess-Recovery | automatisch verwaltet, aber bis zum realen Trust-/Delivery-Smoke `configuredUnverified` |
| Gemini CLI | Lifecycle-Hooks | OTel | automatisch verwaltet; reale lokale Schemaabnahme offen |
| Kimi Code | vollständige Hook-Kette, optional ACP | `state.json`/`wire.jsonl` nur Recovery | Loopback-/Auth-Grenzen implementiert; reale Versionsmatrix offen |

Die V2-Kontrollvariante verfehlt das strenge Gate hauptsächlich in drei
Chaosfällen:

- Codex-Hooks brechen innerhalb eines Turns: Dateien erkennen
  `working/finished`, aber kein `needsPermission` und kein zeitnahes `closed`.
- Gemini `SessionStart/SessionEnd` fehlen: aktuelle lokale Gemini-Abdeckung ist
  absichtlich null.
- AISM startet mitten im laufenden Turn: Claude-Dateien stellen Aktivität und
  Abschluss wieder her, ein Session-Ende braucht aber spätere
  Prozessreconciliation.

## Einordnung der beiden Research-Berichte

Beide Berichte stimmen in den zentralen Punkten überein:

- Es gibt kein universelles Provider-Account-API für Live-Liveness.
- Hooks/Runtime-Events sind die stärksten Lifecycle-Signale.
- lokale Artefakte sind für Recovery unverzichtbar, aber allein zu schwach;
- OTel ist der beste vendor-neutrale Backbone, seine GenAI-Schemata bleiben
  beweglich;
- Usage-/Billing-Endpunkte gehören in Kosten-/Quota-Enrichment, nicht in den
  Aktivitäts-Reducer;
- ACP ist strukturiert, aber ohne Observer-Rolle kein passiver Sensor;
- Proxy-/PTY-/AX-/EndpointSecurity-Lösungen haben höhere Betriebs- oder
  Distributionskosten.

Die Priorisierung unterscheidet sich:

- Der Compass-Bericht empfiehlt kurzfristig Hook-first, danach MCP und OTel.
- Der Deep-Research-Bericht priorisiert OTel und provider-native Runtime-APIs
  früher.

Das Lab löst diesen Widerspruch messbar auf: MCP liefert keine zusätzlichen
verlässlichen Turn-Grenzen. Runtime-Events und OTel erhöhen insbesondere bei
Codex/Kimi die Transition-Vollständigkeit. Ein zusätzliches MCP-Signal
verbessert die Referenzqualität nicht und erhöht nur Aufwand; `full-hybrid`
bleibt deshalb Negativ-/Kostenkontrolle.

## Gegenprüfung am lokalen Stand

Die installierten CLIs wurden ausschließlich read-only geprüft:

- Claude Code `2.1.220`: `claude agents --json` ist vorhanden. Der lokale
  Output enthielt die Schlüssel `cwd`, `kind`, `name`, `pid`, `sessionId`,
  `startedAt`, aber keine typisierten `status`-/`waitingFor`-Felder. Das Lab
  behandelt Claude deshalb nicht als vollwertige Runtime-Status-API.
- Codex CLI `0.144.1`: `codex app-server` unterstützt stdio, Unix-Socket und
  WebSocket. Ein am 2026-08-09 mit `generate-json-schema --experimental`
  erzeugter Satz umfasst 337 Dateien; die beiden aggregierten Schemas haben
  SHA-256 `85ea836927d6cfdd3c68a9bda17dba48d2573bbc282ab2d5775a5005e40bc9c3`
  und `df88139347be556f1a8cb8b7177b2f7a111ffe345b2c272efaeef24b70be20e7`.
  Enthalten sind `thread/status/changed`, Stringlisten-`activeFlags`,
  `turn/completed`, die Approval-/User-Input-/MCP-Elicitation-Requests und
  `serverRequest/resolved`. Das generierte Gesamtschema wird nicht eingecheckt.
- Kimi Code `0.27.0`: CLI bietet `server`/`web` (REST + WebSocket), `acp` und
  aktuelle Beta-Hooks. Damit ist die Aussage des ersten Berichts „Kimi hat
  keine Hooks“ für den installierten Stand überholt; der zweite Bericht und
  die aktuelle offizielle Dokumentation entsprechen dem lokalen CLI.
- Gemini CLI ist auf der Referenzmaschine nicht installiert. Hooks, Dateien
  und OTel bleiben daher bis zum realen Matrixlauf unbestätigt.

Offizielle aktuelle Dokumentation stützt Codex-Hooks einschließlich
`SessionEnd`, die Vertrauensprüfung geänderter Hooks,
App-Server-Status-/Requestereignisse und Codex-OTel sowie
Claude-Hooks/`StopFailure`, Gemini-OTel und Kimi-Hooks. Die konkreten
installierten Versionen bleiben dennoch die maßgebliche Kompatibilitätsgrenze.

## Bewertungsmodell

Jedes Szenario hat eine Ground-Truth-Zeitachse. Sensorereignisse besitzen
getrennte `observedAt`- und `deliveredAt`-Zeitpunkte. Der Runner sampelt den
sichtbaren Zustand alle 0,1 s und misst:

- Zustandsgenauigkeit und bekannte Coverage;
- Macro-F1 über alle im Szenario vorkommenden Zustände;
- Recall und Precision je Zustand plus Konfusionsmatrix;
- Recall für `needsPermission`, `needsInput`, `finished` und `error`;
- Transition-Recall sowie p50/p95-Erkennungslatenz;
- false-confident- (roh und zustellbereinigt) und false-active-Rate;
- falsches Status-Flapping;
- ausgewählte Ereignisse, Payloadbytes, Duplikate und verspätete Events;
- dieselben Gate-Metriken zusätzlich je Provider;
- modellierten Verarbeitungs-/Setup-/Wartungs-/Datenschutzaufwand;
- reale Nanosekunden je Beobachtung als informativer Microbenchmark.

### Sampling-Auflösung

Das Sampling-Intervall lag bis 2026-08-02 bei 1 s und hat damit sowohl Latenz
als auch false-confident-Rate systematisch überzeichnet: ein um 0,1 s später
zugestelltes Ereignis wurde erst beim nächsten Sample sichtbar und erzeugte
eine volle Sekunde gemessener Verzögerung. Eine Messreihe über 1,0 / 0,5 /
0,25 / 0,1 / 0,05 s konvergiert bei 0,1 s; darunter ändert sich keine Metrik
mehr. Der Wechsel auf 0,1 s ist deshalb eine Messkorrektur, keine
Produktverbesserung.

### Zustellbereinigte false-confident-Rate

Die rohe `falseConfidentRate` zählt auch das Fenster zwischen einer
Zustandsänderung und der Zustellung der ersten Beobachtung darüber. Dort kann
kein Beobachter richtig liegen, weshalb ein Gate bei null konstruktionsbedingt
nie grün wird und damit keine Information mehr trägt. Gegatet wird deshalb
`persistentFalseConfidentRate`: sie zählt einen exakt dargestellten Fehlstatus
nur, wenn die Evidenz bereits zugestellt war, wenn die Zustandsänderung länger
als 30 s zurückliegt (derselbe Wert, den der ausgelieferte OTLP-Pfad als
`maximumExactDeliveryLag` verwendet), oder wenn zum aktuellen Wahrheitszustand
überhaupt nie eine Beobachtung eintrifft. Die rohe Rate bleibt im Bericht
sichtbar.

Das Quality Gate verlangt mindestens 80 % Genauigkeit, mindestens 80 %
Transition-Recall und höchstens 5 % false-confident Samples. Qualität zählt
80 %, Effizienz 20 %. Wall-clock-Laufzeit entscheidet wegen ihrer
Maschinen-/Buildabhängigkeit nicht über das Ranking.

Die Referenzsuite deckt ab:

1. vollständigen Claude-Lifecycle mit Permission,
2. vollständigen nativen Codex-Hook-Lifecycle einschließlich Freigabe,
   Auflösung und `SessionEnd`,
3. Gemini-Session-Hook-Regression,
4. Kimi-Beta-Hooks plus lokalen Server,
5. Appstart mitten im Claude-Turn,
6. Duplikate und Out-of-order-Zustellung,
7. langen Turn mit Confidence-Decay und Heartbeats,
8. OTel-Batch-Verzögerung,
9. verlorenen Stop-Hook bei sonst vollständiger Sensorik,
10. `needsInput`, das nur heuristisch klassifiziert werden kann,
11. Schlafphase mit Nachzüglern beim Aufwachen,
12. Codex-Recovery bei absichtlich verlorenem `SessionEnd`.

Jedes Szenario liefert Beobachtungen für alle Sensorklassen. Ein Defekt wird
ausschließlich dadurch modelliert, dass genau der betroffene Sensor die
Beobachtung auslässt oder verspätet liefert. Eine Lücke in der Fixture-Abdeckung
wäre sonst nicht von einer echten Schwäche eines Sensor-Sets zu unterscheiden.

### Latenz wird nach Übergangsart getrennt

Ein einziger p95-Schwellwert über alle Übergänge ist die falsche Form. Ein
Aktivitätswechsel muss in Sekunden sichtbar sein, das Beenden einer Session ist
dagegen **absichtlich** langsam: „Grace before death" aus
[session-end-detection.md](../architecture/session-end-detection.md) tauscht
Ende-Latenz gegen die Zusicherung, eine Session nicht bei einer kurzen
Prozesslücke zu töten. Gegatet werden deshalb `activityLatencyP95` gegen 6 s und
`terminalLatencyP95` gegen das Policy-Budget von 480 s. Zusammengefasst hätte
eine bewusste Sicherheitsmarge wie ein Latenzdefekt ausgesehen, und den
Schwellwert zu senken hieße, Sessions bei kurzen Prozesslücken zu beenden.

### Ende-Erkennung ist Teil des Messgegenstands

Die Beobachtungsart `processExit` drückt aus, dass der Agent-Prozess ab diesem
Moment weg ist. Sie ist bewusst kein Sensorwert und wird deshalb nicht nach
Sensor-Set gefiltert: jede Variante beobachtet denselben sterbenden Prozess. Der
Produktionsarm füttert damit den echten `LifecycleCoordinator` im selben
30-Sekunden-Takt wie `LifecycleDriver`; der Lab-Arm spiegelt dieselben
Schwellen.

Ohne das konnte kein Szenario `closed` erreichen, in dem ein Provider-Endevent
verloren geht oder verspätet eintrifft. Codex besitzt einen nativen
`SessionEnd`-Hook; der Recovery-Fall bleibt dennoch notwendig, unter anderem
für fehlende Hook-Vertrauensfreigabe und das dokumentierte 30-Minuten-Idle-
Verhalten. Ein Artefakt, das eine Session nicht mehr listet, schließt sie in
beiden Armen ausdrücklich nicht: Abwesenheit im Roster ist kein Endeereignis,
sondern der Einstieg in die Karenzfenster.

Die Messung deckt dabei eine Latenz auf, die vorher nirgends stand. Zwischen
Prozesstod und `closed` liegen nicht die nominellen 60 s + 5 min, sondern rund
440 s, weil der Treibertakt jede Stufe quantisiert: Prozesstod bei t=160, erste
Fehlmeldung beim nächsten Takt, `processMissing` erst wenn die 60-s-Karenz
überschritten ist, Ende erst wenn danach 300 s vergangen sind. Der Nutzer sieht
die Session früher verschwinden, weil `processMissingHideAfter` (90 s) die
Anzeige steuert und nicht der Zustandsübergang.

## Umsetzungsstand und nächste Freigabeschritte

### Implementiert

- V3 Evidence Ledger, FusionEngine und kompatible `EffectiveSession`;
- Runtime-, Hook-, OTel- und Recovery-Eingangspfade;
- sichere automatische Provider-Konfiguration und Diagnose-CLI;
- Shadow-Vergleich mit ausschließlich strukturellen Abweichungen;
- A/B-Ablationen und hartes, maschinenlesbares Produktions-Release-Gate.

### Vor Aktivierung des Fusion-Modus erforderlich

- aktuelle und unmittelbar vorherige stabile Version jedes Providers gegen
  die vollständige Fehler-/Supportmatrix ausführen;
- TTLs mit vollständig redigierten realen Traces kalibrieren;
- mindestens 100 reale Referenzläufe erfassen;
- sieben konfliktfreie Shadow-Tage erreichen;
- alle im maschinenlesbaren Report genannten Metrik-Gates schließen.

### Nicht als Standardpfad

- Account-/Usage-APIs: nur Quota/Kosten/Rate-limit-Enrichment.
- ACP: Forschungsadapter für einen späteren expliziten „AISM startet den
  Agent“-Modus.
- lokaler Proxy: nur Opt-in-Forschung nach ToS-/Datenschutzprüfung.
- AX, PTY und OS-Prozesssignale: ergänzende Korrelation, nie primäre
  Lifecycle-Wahrheit.

## Distribution und Datenschutz

Die Research-Berichte benennen korrekt die wichtigste Produktgrenze:
globale Hooks, Unix-Socket-Relay, ungewählte Provider-Verzeichnisse, AX und
EndpointSecurity passen nicht in eine gewöhnliche Mac-App-Store-Sandbox.
Der bestehende Direct-Beta-Kanal ist für den vollen Sensorumfang konsistent.
Eine spätere MAS-Variante braucht Security-Scoped Bookmarks und einen bewusst
reduzierten Funktionsumfang.

Keine neue Methode rechtfertigt das Speichern von Prompts, Antworten,
Reasoning, Transkriptpfaden, OAuth-Tokens oder Provider-Keys. Das Lab modelliert
nur Statusklasse, Zeiten, Quelle, Konfidenz und Payloadgröße.

## Reproduktion

```sh
swift test --filter TrackingBenchmarkTests

# Lab ausführen UND die Ranking-Tabelle oben regenerieren.
scripts/update-tracking-report.sh 200

# Oder nur das Lab, ohne die Doku anzufassen:
swift run -c release aism-tracking-lab \
  --suite Experiments/SessionTracking/suite.json \
  --output .build/aism-tracking-lab \
  --iterations 200
```

Details zur Fixture-Erweiterung und realen Kalibrierung:
[`Experiments/SessionTracking/README.md`](../../Experiments/SessionTracking/README.md).

## Verifizierte Primärquellen

- [Claude Code Hooks](https://code.claude.com/docs/en/hooks)
- [Claude Code Statusline](https://code.claude.com/docs/en/statusline)
- [Codex Hooks](https://learn.chatgpt.com/docs/hooks)
- [Codex App Server](https://learn.chatgpt.com/docs/app-server)
- [Codex configuration reference](https://learn.chatgpt.com/docs/config-file/config-reference)
- [Gemini CLI OpenTelemetry](https://github.com/google-gemini/gemini-cli/blob/main/docs/cli/telemetry.md)
- [Gemini CLI Hooks](https://github.com/google-gemini/gemini-cli/blob/main/docs/hooks/writing-hooks.md)
- [Kimi Code Hooks](https://moonshotai.github.io/kimi-code/en/customization/hooks)
- [Kimi Code Sessions](https://moonshotai.github.io/kimi-code/en/guides/sessions.html)
