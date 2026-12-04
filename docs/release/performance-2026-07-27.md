# Performanceprotokoll — 2026-07-27

Die übergreifenden Build- und Suitewerte stehen in der
[aktuellen technischen Baseline](current-technical-baseline.md).

## Referenz

- System: MacBook Air (Mac14,2), Apple M2, 8 GB
- macOS: 26.5.2 (25F84), arm64
- Messbundle: 0.1.0 (1), Direct-Beta, ad hoc
- Revision: `2ad4a12327ec3d5f9fcbae5ef1f0cc32274f5794`
- Quellzustand: `dirty`; der Lauf ist ein Entwicklungsnachweis, kein
  eingefrorener Abnahmelauf
- Executable-SHA-256:
  `6e95e15eab29ab11e7bf0fb1166522719e3b94f56ef7d9da67b01a841389f664`
- Perzentile: Nearest Rank

Das Messbundle ist über Revision, Quellzustand und Executable-Hash eindeutig
zugeordnet. Das danach erzeugte aktuelle Paket steht mit seinen eigenen Hashes
in der technischen Baseline; Messwerte werden nicht nachträglich einem anderen
Executable zugeschrieben.

Alle folgenden Werte bleiben eine **historische Artefakt-Baseline** für genau
dieses Bundle. Die spätere Umstellung der Panelpulse auf Core Animation, der
minimale `aism-relay`-Helper sowie Navigations- und Persistenzänderungen ändern
diese Zahlen nicht rückwirkend. Eine neue formale Messung muss auf einem
unveränderten neuen Bundle Panel offen/geschlossen, Warm-/Kalt-Navigation,
fünf Minuten CPU/RSS sowie Hook→sichtbare UI und Actuation→sichtbares Ziel
getrennt erheben.

## T8.1 Hook bis UI-Publikation

Der neue Opt-in-Messpfad `AISM_TIMING_LOG` schreibt ausschließlich Stufe,
opaque Event-ID und monotone Systemzeit in eine Datei mit Modus `0600`.
Ohne die Umgebungsvariable schreibt die App nichts.

40 synthetische Hookereignisse wurden über 40 separate Relayprozesse an eine
isolierte App-Instanz gesendet:

- n = 40
- p50 = 3,088 ms
- p95 = 121,011 ms
- max = 263,124 ms
- Zielwert: p95 < 500 ms
- Ergebnis: technischer UIModel-Publikationsproxy innerhalb des Zielwerts

Das Panel war in diesem automatisierten Lauf nicht manuell als sichtbar
bestätigt. Deshalb bleibt das eigentliche Gate „bis sichtbare UI“ offen.

## T8.2 AX bis Resolution und verifizierte Navigation

- Zielwerte: AX bis Resolution p95 < 4 s; null Fehlaktivierungen; null
  implizite Quittierungen
- Ergebnis: offen. Erfordert das unveränderte installierte Bundle,
  Accessibility für genau dieses Bundle und die reale Navigationsmatrix.

## T8.3 Leerlauf-CPU und RSS

- Zielwerte: CPU p95 < 1 %; kein stetig wachsender RSS
- Aufbau: synthetisches leeres Home, isolierter State und Preferences,
  geschlossenes Panel, 60 s Aufwärmzeit, danach 30 Messpunkte im Abstand von
  10 s
- n = 30
- CPU p50 = 1,10 %
- CPU p95 = 4,90 %
- CPU max = 7,10 %
- RSS Start = 38,50 MiB
- RSS Ende/Minimum = 29,45 MiB
- RSS Maximum = 39,02 MiB
- stetig wachsender RSS: nein
- Ergebnis: RSS bestanden; CPU **nicht bestanden**

Vor der Messreihe wurde ein unnötiger periodischer Host-/AX-Inventarlauf bei
null Sessions entfernt. Das senkte CPU p95 in gleicher isolierter Umgebung von
14,30 % auf 4,90 %, reicht aber noch nicht für das Gate. Die verbleibende
periodische Last ist ein offener P1-Performancebefund.

## T8.4 Relay einschließlich Prozessstart

50 Offline-Läufe wurden als jeweils eigener Prozess mit synthetischem Payload
gemessen; die Spool-Fallbackzeit ist enthalten:

- n = 50
- p50 = 11,079 ms
- p95 = 15,401 ms
- max = 477,158 ms
- Zielwert: höchstens 1.250 ms
- Ergebnis: bestanden

Die temporären Messdaten liegen ausschließlich unter `/tmp`; sie enthalten
keine Prompts, Antworten, Fenstertitel oder realen Projektpfade.
