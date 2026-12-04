# Manuelle AX-Testmatrix (Phase D)

Voraussetzung: dist/AISessionMonitor.app gebaut (`./scripts/package-app.sh`),
Hooks installiert. Für die vollständige Matrix werden die Freigaben getrennt
erfasst: Bedienungshilfen für Terminal und den exakten VS-Code-Fenstermenüpfad,
Bildschirmaufnahme für fremde WindowServer-Projekttitel und Automation nur für
die Terminal-Tabwahl. Der Editor-CLI-Versuch benötigt keine dieser Freigaben,
zählt aber erst nach exakter Zielverifikation als Erfolg; eine reine
App-Aktivierung ist kein Navigationskanal.

Die drei Nachweisstufen werden getrennt protokolliert:

1. **Berechtigung auf diesem Mac:** aktueller TCC-/Systembefund.
2. **Berechtigung für das konkrete Bundle:** `AXIsProcessTrusted()` zusammen
   mit Manifest, Revision und Signatur des unveränderten Prüfbundles.
3. **Bestandene Navigationsmatrix:** ausschließlich die vollständig
   ausgefüllten realen Fälle unten.

Kernkriterien für JEDE Zeile:
- Fehlaktivierungen = 0 (nie das falsche Fenster angesprungen)
- "Mehrere mögliche Fenster" springt NIE automatisch
- Seen erscheint nur nach tatsächlich sichtbarem Fensterwechsel
- Protokolliert werden nur Erwartung, Ergebnis, Seen und Zähler; rohe
  Fenstertitel oder reale Projektpfade werden nicht gespeichert.
- Ein expliziter Klick führt bei einem zwischengespeicherten mehrdeutigen,
  ungebundenen, veralteten oder unvollständigen Ergebnis genau einen frischen
  Auflösungslauf aus. AX- und fehlende WindowServer-Fenster werden dabei
  zusammengeführt; die Bewertungs- und Sicherheitsgrenzen bleiben identisch.

| # | Host | Szenario | Erwartung | Tatsächlich | Seen | Fehlaktivierungen |
|---|------|----------|-----------|-------------|------|-------------------|
| 1 | Cursor | 1 Fenster, 1 Session, Klick auf Zeile | Fenster kommt nach vorn, Zeile wird gesehen | | | |
| 2 | Terminal | 1 Fenster, 1 Session, Klick | wie 1 | | | |
| 3 | Cursor | 2 Fenster, 2 Projekte, je 1 Session | Klick springt jeweils ins richtige Fenster | | | |
| 4 | Cursor | 2 gleichnamige Worktrees (~/wt-a/p, ~/wt-b/p) | "Mehrere mögliche Fenster", KEIN Sprung, nicht gesehen | | | |
| 5 | beide | Zielfenster auf zweitem Monitor | Sprung wechselt Monitorfokus korrekt | | | |
| 6 | beide | Zielfenster in anderem Space | Sprung wechselt Space, verifiziert, gesehen | | | |
| 7 | Cursor | Zielfenster im Fullscreen | Sprung in den Fullscreen-Space oder sauberer Fehlerhinweis, KEIN Falschsprung | | | |
| 8 | beide | Stage Manager aktiv | wie 6/7 | | | |
| 9 | beide | Zielfenster minimiert | Sprung deminimiert ODER "Fenster reagiert nicht"; nie falsches Fenster gesehen | | | |
| 10 | beide | Host beendet, Session-Zeile geklickt | "Kein Fenster gefunden" bzw. "Die Ziel-App läuft nicht mehr", nicht gesehen | | | |
| 11 | - | AX in Systemeinstellungen entziehen (App läuft) | Panel-Hinweis erscheint ohne Neustart; Navigation bleibt getrennt, individueller „Als gesehen markieren“-Button funktioniert | | | |
| 12 | - | AX wieder erteilen (App läuft) | Hinweis verschwindet, Navigation funktioniert wieder ohne Neustart | | | |
| 13 | beide | Cursor UND Terminal offen, Sessions in beiden | jede Zeile springt zum richtigen Host | | | |
| 14 | VS Code 1.130.x | 1 Fenster, 1 Session, Klick | Fenster kommt nach vorn, Zeile wird erst nach Verifikation gesehen | | | |
| 15 | VS Code 1.130.x | 2 Fenster, 2 Projekte, je 1 Session | Klick springt jeweils ins richtige Fenster | | | |
| 16 | VS Code 1.130.x | 2 gleichnamige Worktrees | „Mehrere mögliche Fenster“, KEIN Sprung, nicht gesehen | | | |
| 17 | alle drei | Cursor, Terminal und VS Code offen, Sessions in allen Hosts | jede Zeile springt ausschließlich zum richtigen Host | | | |

## Ausführungshistorie

### 2026-08-16 — R4 resolver and panel-runner follow-up (no matrix closure)

The latest VS Code 1.133.0 source-harness collision run opened two owned
same-basename worktrees and sent the observed facts through the production
`WindowResolutionService`. The result was `ambiguous`; no exact channel was
invoked. Cursor and Antigravity selection runs were explicitly skipped because
the requested host was not installed and running.

`NavigationPanelE2EAcceptanceTests` now exercises the actual product surface
when explicitly supplied with a frozen signed bundle: isolated socket, state,
and preferences; owned relay session; status-item AX press; panel-row AX press;
exact frontmost token, content-free outcome record and Seen projection. It
also checks that a same-name ambiguous row is disabled and remains unseen. The
available signed bundle could not be launched by the runner because a
pre-existing instance shared its identifier; the runner left that process
untouched and both cases were skipped. No row is filled by this follow-up.

### 2026-08-16 — current signed-bundle live harness (partial matrix)

**Environment:** macOS 26.5.2 (25F84), Terminal 2.15, VS Code 1.133.0,
Accessibility granted for the signed `dist/AISessionMonitor.app`. Cursor was
not installed and only the built-in display was available.

`AISM_NAV_LAB=1 swift test --filter NavigationLiveHarnessTests` executed seven
tests: five passed, two were environment-skipped and none failed.

| Evidence | Result |
|---|---|
| Terminal real raise, `raiseOnly` | 8/8 verified; median 171 ms |
| Terminal real raise, `raiseAndFocus` | 8/8 verified; median 170 ms |
| VS Code pure AX, `raiseOnly` | 2/4; refused/unverified failures, no invented `seen` |
| VS Code pure AX, `raiseAndFocus` | 2/4; refused/unverified failures, no invented `seen` |
| Editor-CLI and full-click two-window paths | skipped because only one eligible harness window was present |

The VS Code result is not a regression in the advertised production path:
capability detection does not grant any VS Code-family host the unsupported
direct `raiseWindow` capability; the public Window-menu fallback remains
experimental until its own matrix passes. This partial run does not populate the
unexecuted manual rows and does not close `TEST-002`; Cursor, multi-window,
second-display, Spaces, Fullscreen, Stage Manager and AX revoke/regrant remain
open.

### 2026-08-12 — R4 Task 1 plus Terminal-Probe (kein Matrix-Go)

**Umgebung:** macOS 26.5.2 (25F84). Bundle `/Applications/AISessionMonitor.app`
0.1.0 (1), Direct-Beta, lokale Signatur
`leaf = H"3498f37eec2efd74cb4edb619f4fd89a526608bb"`, Quelle `b20720c`, clean.
Isolierter Lauf: Socket/State unter `/tmp/aism-ax`, Suite
`--preferences-suite de.example.ax-acceptance`. Suite vorher: 1451 Tests,
27 Übersprünge, 0 Fehler.

| Nachweis | Ergebnis |
|---|---|
| `tracking hosts` Accessibility | `granted` |
| Terminal 2.15 | `resolvable`, zeitweise 1 Fenster |
| VS Code 1.133.0 | `resolvable`, 2 Fenster; Prefix-Tabelle bleibt `1.130`, also experimentell |
| Cursor | **nicht installiert** |
| `self-test` gegen Isolationssocket | `ok` |
| Terminal-Ancestry `SessionStart`/`Stop` via `relay` | Zeile `proj-b`, `turnFinished`, `unseen`, `exact`, `live` |
| Panel-Klick / Raise / Seen | **nicht ausgeführt** |

**Matrix-Zeilen:** alle `OK?`-Felder bleiben leer. Kein Fall aus dem Gedächtnis
geschlossen. Fälle 1, 3, 4, 7, 13, 17 bleiben durch fehlendes Cursor blockiert.
Fall 2 braucht noch den sichtbaren Klick auf dem installierten Bundle.

**Entscheidung:** Prüfbundle steht, TCC für dieses Bundle ist `granted`.
Keine Versionsfreigabe bestätigt oder zurückgenommen. Kein funktionales Go.

### 2026-07-31 — P4 Hardening-Lauf (begrenztes Go)

**Umgebung:** macOS 26.5.2, Accessibility granted, Bundle `dist/AISessionMonitor.app`
(local signing, dirty package during run; source later committed). Cursor **nicht**
installiert. Terminal 2.15, VS Code 1.131.0.

| Nachweis | Ergebnis |
|---|---|
| Offline Korrelationslab (`aism-navigation-lab`, 17 Szenarien) | **100 %** Entscheidungsgenauigkeit, **0 %** Fehlaktivierung, Gate bestanden |
| Live Terminal raise (erster `AISM_NAV_LAB=1`-Lauf) | raiseOnly **8/8**, raiseAndFocus **8/8** verified |
| Live Editor-CLI (VS Code-Familie) | **2/2** accepted; pure AX raise **0/2** (bekannt) |
| Live full click path VS Code | partiell (1/2 verified, `wrongWindowInFront` ohne erfundenes seen); Harness soft-skip bei 1 Fenster / Timing |
| Live Harness Gesamtlauf (nach Harness-Fix) | **0 Failures** (env-bedingte Skips erlaubt) |
| `tracking resolve` real | Claude/Kimi unique score 70; Grok AISM ambiguous (korrekt verweigert) |

**Matrix-Zeilen (ausgeführte Kernfälle):**

| # | Host | Ergebnis |
|---|---|---|
| 2 | Terminal | Live raise verified 8/8 (erster Lauf); später Timing-Skips möglich |
| 14 | VS Code | Editor-CLI ok; full path partiell; **experimentell** bleibt |
| 1,3,4,7,13 | Cursor | **Blocked** (nicht installiert) |
| 4/16 Ambiguity | Offline + live resolve | ambiguous never auto; Grok multi-window refuse |
| 10–12 AX revoke | nicht in diesem Lauf | offen |

**Entscheidung:** Terminal-Pfad und Offline-Korrelation freigegeben für internes Go.
VS Code bleibt experimentell. Cursor offen bis Installation. Keine Fehlaktivierung
in Offline-Gate und keinen silent wrong unique decision beobachtet.

### 2026-07-22 — nicht gestartet / Umgebungsgate

- macOS 26.5.2 (25F84), Apple M2, 8 GB
- Terminal 2.15 vorhanden
- Cursor 3.9.16 wird capability-seitig erkannt; reale AX-Freigabe bleibt trotzdem offen
- isolierter App-Smoke ohne erteilte Accessibility-Berechtigung

Die 13 Zeilen bleiben bewusst leer. Eine Capabilityfixture ist kein realer
Navigationsnachweis. Vor RC: AX bewusst für das feste Bundle erteilen und alle
Fälle mit Fehlaktivierungszähler ausführen.

### 2026-07-28 — Host-Katalog datengetrieben, Inventar neu erhoben

Der Hostbestand hat sich geändert und der Code kannte den real benutzten Editor
nicht. Befund über das neue, nicht mutierende `aism tracking hosts`:

```
accessibility	granted
vscode	1.130.0	resolvable	6 window(s)	ok
antigravity	2.1.1	resolvable	0 window(s)	ok
```

- **Cursor ist deinstalliert.** Das Profil bleibt im Katalog erhalten, die
  Zeilen 1, 3, 4, 7 und 13 sind bis zu einer Neuinstallation nicht ausführbar.
- **Antigravity IDE 2.1.1** (`com.google.antigravity-ide`) ist installiert und
  war dem Code vorher vollständig unbekannt: kein Adapter, kein Kandidat, kein
  Sprung, ohne jede Meldung. Seit dem Host-Katalog wird es als
  `vsCodeFamily` erkannt und nimmt an der Korrelation teil.
- Antigravity meldet 0 Fenster, weil aktuell keines offen ist; VS Code meldet 6.
  Das ist ein Inventarbefund, kein Navigationsnachweis.
- Zusätzlich behoben: ein unbekannter Host fiel auf `conservative` zurück, dem
  `observeFocus` fehlt, und der Auflösungsdienst verlangte genau das. Ein
  untabellierter Host lieferte dadurch still null Kandidaten. Der Dienst
  verlangt jetzt nur noch `enumerateWindows`.

Die neuen Zeilen 18 bis 21 gelten für Antigravity IDE und sind wie alle anderen
erst nach realer Ausführung auszufüllen.

| # | Host | Szenario | Erwartung | Tatsächlich | Seen | Fehlaktivierungen |
|---|------|----------|-----------|-------------|------|-------------------|
| 18 | Antigravity | 1 Fenster, 1 Session, Klick | Fenster kommt nach vorn, erst nach Verifikation gesehen | | | |
| 19 | Antigravity | 2 Fenster, 2 Projekte | Klick springt jeweils ins richtige Fenster | | | |
| 20 | Antigravity | 2 gleichnamige Worktrees | „Mehrere mögliche Fenster", KEIN Sprung | | | |
| 21 | Antigravity + VS Code | Sessions in beiden Forks | jede Zeile springt zum richtigen Fork | | | |

### 2026-07-27 — aktueller, nicht mutierender Umgebungsbefund

- Die laufende lokal signierte App meldet für ihr installiertes Bundle
  `Accessibility: erteilt`.
- Cursor 3.9.16, Terminal 2.15 und VS Code 1.130.0 sind installiert.
- Das ist ein Berechtigungs- und Inventarbefund, kein Navigationsnachweis.
- Manifest, Signatur und Quellstand müssen nach dem nächsten Neubau erneut
  protokolliert werden; das bestehende Bundle wurde für diese Ergänzung nicht
  verändert.
- Die ursprünglichen 13 Felder und die vier neuen VS-Code-Felder bleiben leer,
  bis sie im separaten Testkonto mit synthetischen Sessions ausgeführt wurden.
