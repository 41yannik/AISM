# Performanceprotokoll — 2026-07-29

Die übergreifenden Build- und Suitewerte stehen in der
[aktuellen technischen Baseline](current-technical-baseline.md).
Vorgänger: [Performanceprotokoll 2026-07-27](performance-2026-07-27.md).

## Referenz

- System: MacBook Air (Mac14,2), Apple M2, 8 GB
- Messbundle: 0.1.0 (1), Direct-Beta, lokale stabile Identität
- Revision: `d25908cd86062e2cb926993bf95cfd03f176ad42`
- Quellzustand: `dirty` (parallele Session mit `Sources/`-Änderungen während
  des Paketbaus); der Lauf ist ein Entwicklungsnachweis, kein eingefrorener
  Abnahmelauf
- Executable-SHA-256:
  `51d83de1ee206bf6b70ca8e6d85ce9420255c3de79f02be4372cafe0e72f6e25`
- Perzentile: Nearest Rank

Dieses Bundle enthält erstmals die Core-Animation-Signale (`c5a2b09`), den
minimalen `aism-relay`-Helper sowie die Navigations-/Persistenzänderungen.
Die Messung entscheidet, ob PERF-002 (Leerlauf-CPU) geschlossen werden kann.

## T8.3 Leerlauf-CPU und RSS (neue Messung)

- Zielwerte: CPU p95 < 1 %; kein stetig wachsender RSS
- Aufbau wie 2026-07-27: synthetisches leeres Home, isolierter State und
  Preferences, geschlossenes Panel, 60 s Aufwärmzeit, 30 Messpunkte im
  Abstand von 10 s
- Messwerkzeug: `scripts/measure-idle-cpu.py` (reproduzierbar, unter
  Versionskontrolle). Anders als 2026-07-27 wird pro Intervall die real
  verbrauchte CPU-Zeit über `proc_pid_rusage(2)` gemessen
  (Nanosekundenauflösung) statt eines lebenslangen Prozessdurchschnitts,
  damit periodische Spitzen sichtbar bleiben. Dadurch sind die Werte
  strikter als die der alten Reihe.

### Reihe 1 (Panel geschlossen)

- n = 30
- CPU p50 = 0,02 %
- CPU p95 = 0,04 %
- CPU max = 0,06 %
- RSS Start = 31,95 MiB
- RSS Ende = 26,73 MiB
- RSS Minimum = 16,27 MiB
- RSS Maximum = 32,73 MiB
- stetig wachsender RSS: nein
- Ergebnis: **bestanden** (Ziel p95 < 1 % mit Faktor 25 unterschritten)

### Reihe 2 (Bestätigung, identischer Aufbau)

- n = 30
- CPU p50 = 0,01 %
- CPU p95 = 0,05 %
- CPU max = 0,06 %
- RSS Start = 28,22 MiB
- RSS Ende = 24,14 MiB
- RSS Minimum = 14,70 MiB
- RSS Maximum = 35,48 MiB
- stetig wachsender RSS: nein
- Ergebnis: **bestanden** — die Bestätigungsreihe reproduziert Reihe 1

### Panel offen

- offen: Im isolierten Headless-Aufbau lässt sich das Panel nicht zuverlässig
  öffnen (globaler Hotkey-Konflikt mit einer parallel installierten Instanz).
  Der Offen-Wert wird in der realen Performance-Matrix (Plan R6) erhoben und
  hier als eigene Zeile nachgetragen. Das PERF-002-Soll bezieht sich
  ausdrücklich auf das geschlossene Panel.

## Bewertung PERF-002

Historischer Verlauf desselben Gates: 14,30 % → 4,90 % (2026-07-27, nach
Entfernung des Host-Inventarlaufs bei null Sessions) → **0,04 % p95**
(2026-07-29, dieses Bundle mit Core-Animation-Signalpulsen). Der Befund aus
dem Optimierungsregister wird nach der Bestätigungsreihe geschlossen; die
formale Offen-/Geschlossen-Matrix auf dem finalen Releasepaket bleibt Teil
der realen Abnahme.

Die temporären Messdaten lagen ausschließlich unter `/tmp`; sie enthielten
keine Prompts, Fenstertitel oder realen Projektpfade.
