# AISM Session Tracking Lab

Dieses Verzeichnis enthält eine vom Produktzustand getrennte A/B-Testumgebung
für Session-Tracking-Sensoren. Sie liest ausschließlich die angegebene
Fixture-Datei. Provider-Homes, Credentials, AISM-State, Unix-Sockets und
Netzwerkdienste werden nicht geöffnet.

## Ausführen

Vom Repository-Root:

```sh
swift run -c release aism-tracking-lab \
  --suite Experiments/SessionTracking/suite.json \
  --output .build/aism-tracking-lab \
  --iterations 200
```

Erzeugt werden:

- `report.md`: lesbarer Gesamt- und Szenariobericht
- `results.json`: vollständiges maschinenlesbares Ergebnis
- `ranking.csv`: kompakte Ranking-Tabelle

Die Suite kann kopiert und verändert werden. Jede Variante definiert eine
Engine, eine Rolle und ihre Sensoren. Jedes Szenario enthält eine
Ground-Truth-Zeitachse und die unabhängig davon zugestellten
Sensorbeobachtungen. `observedAt` ist die Providerzeit, `deliveredAt` die
Ankunftszeit im Monitor. Dadurch sind Verzögerung, Duplikate, Ausfälle und
Out-of-order-Zustellung explizit und reproduzierbar.

## Rollen

- `productionCandidate`: kann bestehende Sessions passiv beobachten und darf
  Produktsieger werden.
- `researchOnly`: bleibt messbar, verändert aber das Ausführungsmodell oder
  trägt ein wesentliches Sicherheits-/Policy-Risiko.
- `negativeControl`: absichtlich ungeeignete Vergleichsvariante.

`productionAISM` führt die ausgewählten Signale durch den echten
`DomainCore.Reducer` und `SessionProjector`. Damit ist `current-aism` keine
Nachbildung, sondern die Kontrollgruppe der heutigen Fusionsregeln.
`weightedFusion` verwendet direkt dieselbe pure `DomainCore.FusionEngine` wie
der V3-Produktionspfad. Die Bezeichnung bleibt aus Kompatibilitätsgründen im
Suite-Schema erhalten; es existiert keine zweite Simulations-Fusionslogik.

## Was das Lab bei Freigaben misst und was nicht

Das Szenario `grok-permission-file-only` bildet den Fall ab, in dem der
Hookvertrag eines Providers kein Ereignis für eine offene Freigabe kennt (Grok
kennt nur `PermissionDenied`). Der Hookkanal schweigt dort für die gesamte
Wartezeit; nur die lokale Datei kennt sie. Die 3 Sekunden zwischen `observedAt`
und `deliveredAt` der ersten `needsPermission`-Beobachtung sind die
Verweildauerschwelle, mit der die Produktion eine automatische Freigabe von
einem wartenden Menschen trennt.

Das Lab kennt diese Schwelle selbst **nicht**: es misst, was Fusion und Reducer
mit einem gemeldeten Wartezustand tun, nicht ob er hätte gemeldet werden
dürfen. Die Schwelle belegen die Unit-Tests in `LocalSourceScannerTests` und
der Live-Smoke, nicht diese Suite.

Codex-Hook-Beobachtungen modellieren den aktuellen nativen Vertrag:
`SessionStart`, `UserPromptSubmit`, `PermissionRequest`, die inhaltsfreie
Auflösung nach `PostToolUse`/`PostToolUseFailure`, `Stop` und `SessionEnd`.
`codex-native-hook-lifecycle` enthält jede dieser sichtbaren Statuskanten.
`codex-lost-sessionend-recovery` ist ausdrücklich ein Zustellfehler-Szenario;
es behauptet nicht, dass Codex keinen End-Hook besitzt. Strukturdetails wie
parallele JSON-RPC-Requests werden in den Runtime-Bridge-Unit-Tests geprüft,
nicht durch frei erfundene Felder in dieser status-only Fixture.

## Quality Gate und Entscheidung

Ein Produktionskandidat besteht nur bei:

- mindestens 80 % mittlerer Zustandsgenauigkeit,
- mindestens 80 % Transition-Recall,
- höchstens 5 % selbstsicher falschen Samples.

Dieses Gate entscheidet ausschließlich das Ranking im synthetischen Lab. Das
strengere **Produktions-Release-Gate** verlangt zusätzlich mindestens 98 %
Genauigkeit, 97 % Macro-F1, 100 % Transition- und Actionable-Recall, 0 %
false-confident, 0 Flaps, die reale Supportmatrix, 100 redigierte
Referenzläufe und sieben konfliktfreie Shadow-Tage. Es steht in
`results.json` unter `releaseGate` und darf nicht durch das Ranking-Gate ersetzt
werden.

Der Qualitätsscore kombiniert Genauigkeit, Macro-F1, Transition-Recall,
Actionable Recall, false-confident-Fehler und p95-Erkennungslatenz. Der
Effizienzscore bewertet deterministisch Event-/Byte-Aufwand, Setup,
Wartungsrisiko und Datenschutzrisiko. Gemessene Nanosekunden je Beobachtung
werden berichtet, entscheiden wegen ihrer Maschinen-/Buildabhängigkeit aber
nicht über das Ranking. Der Gesamtscore gewichtet Qualität mit 80 % und
Effizienz mit 20 %.

## Kalibrierung mit realen Traces

Die mitgelieferte Suite ist ein Contract-/Chaos-Benchmark, kein Ersatz für
Provider-E2E-Abnahmen. Für eine belastbare Produktentscheidung:

1. Je Provider dieselbe Zustandsfolge manuell markieren.
2. Nur Statusklasse, Providerzeit, Ankunftszeit, Payloadgröße und Sensorart
   aufzeichnen; keine Prompts, Antworten, Transkriptpfade oder Tokens.
3. Geheimnisse und Identifikatoren vor Aufnahme in Fixtures ersetzen.
4. Mindestens Hook-Ausfall, App-Neustart, langen Turn, Permission/Input,
   Fehler, Session-Ende, Duplikate und Out-of-order-Zustellung wiederholen.
5. Die synthetischen Beobachtungen in einer Kopie von `suite.json` durch die
   gemessenen Timings ersetzen und die Entscheidung erneut ausführen.

Die ausführliche Analyse steht in
[`docs/experiments/session-tracking-method-analysis.md`](../../docs/experiments/session-tracking-method-analysis.md).
