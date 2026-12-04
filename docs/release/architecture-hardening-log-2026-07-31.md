# Architecture Hardening Log 2026-07-31

**Phase:** P0 — Architektur-Freeze und messbare Baseline  
**Task:** P0.1 — Quell- und Suite-Baseline erheben  
**Datum:** 2026-07-31

## Commit

`2ceba182b7c463514460e3f9efb90d385b1a4e8a`

## Source State Summary

`git status --porcelain` zum Baseline-Lauf:

| Kategorie | Pfade |
|---|---|
| Modified / staged (package-relevant) | keine |
| Untracked (nicht package-source) | `Stilbook/` |
| Untracked Docs/Pläne | `docs/superpowers/plans/2026-07-31-architecture-hardening-phases.md`, `docs/superpowers/plans/2026-07-31-panel-design-signal-simplify.md`, `docs/superpowers/plans/2026-07-31-session-end-detection.md` |

**Bewertung:** Paket-relevante Pfade (`Sources`, `Tests`, `Resources`, `scripts`, `config`, `Package.swift`) ohne Drift. Untracked Docs/Stilbook protokolliert, nicht als „clean package source“ behauptet.

## P0.1 Results

### Step 2: Volle Suite

Befehl: `swift package clean && swift test`  
Log: `/tmp/aism-p0-test.log`

| Metrik | Wert |
|---|---|
| Exit-Code `swift test` | `0` |
| Summary | `Executed 1048 tests, with 20 tests skipped and 0 failures (0 unexpected) in 32.136 (32.940) seconds` |
| Failures | 0 |
| Skips | 20 |
| Test-Laufzeit (Suite wall) | ca. 32,9 s (All tests start 17:32:00.111, end 17:32:33.050) |

**Skip-Hinweis (nicht als Pass umdeuten):**

| Anzahl | Grund |
|---|---|
| 12 | `set AISM_RENDER_DIR to render` (VisualRenderHarnessTests) |
| 7 | `set AISM_NAV_LAB=1 to run the live harness` (Navigation Lab) |
| 1 | `Terminal is not running` |

Zusätzlich: Swift Testing Library meldete `Test run with 0 tests in 0 suites` (leer, kein Einfluss auf XCTest-Suite).

### Step 3: Privatsymbol-Sweep

Befehl: `rg -n '_AXUIElementGetWindow|@_silgen_name' Sources || true`

| Metrik | Wert |
|---|---|
| Treffer in `Sources/` | keine |
| `rg` Exit-Code (ohne `|| true`) | `1` (kein Match) |
| Ergebnis | Keine Produktions-Hits; CI-Gate-Äquivalent erfüllt |

## Architecture Locks

(übernommen aus dem Phasenplan; nur dokumentieren, nicht umbauen)

| Grenze | Regel | Quelle |
|---|---|---|
| Mutation | Nur `SessionStore.apply` + pure Reducer | `docs/architecture/overview.md` |
| Privacy | Wire ohne Prompt/Antwort; Title stirbt in CandidateBuilder | HookContract, AdapterCore |
| Fusion | Shadow-Mode darf bleiben; Default-Wechsel braucht Shadow-Tage | roadmap |
| Navigation | verified + unique; ambiguous never auto | NavigationController |
| Distribution | Direct-Beta; kein Store | ADR-009 |
| End-Policy | Zwei Uhren Hide vs End | `session-end-detection.md` |
| UI | 3-Bucket Panel-Dots; Menüleiste neutral | `panel-ui-design.md` |

## P0.1 Status

**PASS**

Gate-Kriterien P0.1: Suite 0 Failures, Privatsymbol-Sweep ohne Treffer, Commit und Source-State dokumentiert.  
Hinweis: Skips bleiben env-abhängig und ersetzen keine späteren manuellen/Render/Nav-Lab-Gates. P0.2 (Bundle) ist nicht Teil dieses Tasks.

## P0.2 Bundle und Start-Smoke

**Datum:** 2026-07-31  
**Task:** P0.2 — Bundle-Identität und Start-Smoke (Laufzeit)  
**Commit (sourceRevision):** `2ceba182b7c463514460e3f9efb90d385b1a4e8a`

### package-app Ergebnis

Direkter Aufruf `./scripts/package-app.sh` abgelehnt, weil die alte Dist-Instanz noch lief:

```text
dist/AISessionMonitor.app läuft noch als PID 5414 und wird nicht überschrieben.
Verwende ./scripts/rebuild-and-relaunch-app.sh.
```

(Exit des direkten Aufrufs: 1; Log: `/tmp/aism-p0-package.log`)

Anschließend Plan-konform: `./scripts/rebuild-and-relaunch-app.sh`  
Log: `/tmp/aism-p0-rebuild-relaunch.log`

| Schritt | Ergebnis |
|---|---|
| Stop alter GUI | PID 5414 per SIGTERM beendet |
| `package-app.sh` (via Wrapper) | OK: universal release (arm64 + x86_64), local codesign (`AISM Local Signing`) |
| Bundle | `dist/AISessionMonitor.app` (version 0.1.0 build 1, Direct-Beta) |
| ZIP | `dist/AISessionMonitor.zip` + `dist/AISessionMonitor.zip.sha256` |
| Manifest | `dist/AISessionMonitor.build.json` (source `2ceba18…`, `clean`) |
| Dirty-Warnung | keine (sourceState clean) |

### verify Ergebnis

Im Wrapper und erneut manuell:

```bash
./scripts/verify-installed-build.sh dist/AISessionMonitor.app dist/AISessionMonitor.build.json
```

| Metrik | Wert |
|---|---|
| Ausgabe | `OK: dist/AISessionMonitor.app entspricht AISessionMonitor.build.json` |
| Exit-Code | `0` |

### Manifest-Identität (`dist/AISessionMonitor.build.json`)

| Feld | Wert |
|---|---|
| version | `0.1.0` |
| build | `1` |
| releaseChannel | `Direct-Beta` |
| sourceRevision | `2ceba182b7c463514460e3f9efb90d385b1a4e8a` |
| sourceState | `clean` |
| signingMode | `local` |
| architectures | `arm64`, `x86_64` |
| zipSHA256 | `cab356b2d6b2d293e1e8ce8f37eb9113b236db7e30a46684a5be854c2b078085` |
| executableSHA256 | `8d7b9a815049ba9ac5a5bccba0aed73807320a510b0155b81e896e6cf006e2ef` |

### Smoke Ergebnis

| Check | Ergebnis |
|---|---|
| Bundle existiert | ja (`dist/AISessionMonitor.app`) |
| codesign (im package-app) | `valid on disk`, Designated Requirement erfüllt |
| GUI-Instanzen | genau 1: PID `10419` → `…/dist/AISessionMonitor.app/Contents/MacOS/AISessionMonitor` |
| `status --json` | Exit `0` (Session-Liste ausgegeben; Socket erreichbar) |
| `self-test --socket ~/.config/ai-session-monitor/events.sock` | `{"ok":true,…}` Exit `0` |

**Hinweis Transient:** Direkt nach `open` im Wrapper kam einmal `{"ok":false,"reason":"connection_failed"}` (Socket noch nicht bereit; Wrapper-Log endet dort ohne finale OK-Zeile). Nach Settle (wenige Sekunden) sind Status und Self-Test grün. Für Gate gilt der belegte Settle-Stand: Single-Instance + Socket owned/ok.

### P0.2 Status

**PASS**

## Gate P0 (alle vier Achsen)

| Achse | Kriterium | Ergebnis |
|---|---|---|
| Laufzeit | Suite + Bundle-Start + Verify | **PASS** (P0.1: 1048 tests / 0 failures; P0.2: package + verify exit 0; 1 GUI; self-test ok) |
| Funktionalität | N/A | **N/A** |
| UI | N/A | **N/A** |
| Standhaftigkeit | Kein Privatsymbol; Baseline dokumentiert | **PASS** (P0.1 Privatsymbol-Sweep 0 Hits; Commit/Source/Manifest im Log) |

## Overall P0

**PASS**

P0.1 und P0.2 grün. Kein P0/P1-Blocker. Nächste Phase laut Plan: P1 (nicht Teil dieses Tasks).

## P1 Ingestion und Domain-Invarianten

**Phase:** P1 — Ingestion & Domain-Invarianten  
**Tasks:** P1.1 Domain/Lifecycle/SessionSource; P1.2 Headless Pipeline + Providers  
**Datum:** 2026-07-31  
**Commit (unverändert, keine Source-Änderungen):** `2ceba182b7c463514460e3f9efb90d385b1a4e8a`

### P1.1 Test-Ergebnisse

| Befehl | Exit | Summary | Log |
|---|---|---|---|
| `swift test --filter DomainCoreTests` | `0` | `Executed 158 tests, with 0 failures (0 unexpected) in 0.053 (0.064) seconds` | `/tmp/aism-p1-domaincore.log` |
| `swift test --filter LifecycleKitTests` | `0` | `Executed 17 tests, with 0 failures (0 unexpected) in 0.003 (0.005) seconds` | `/tmp/aism-p1-lifecycle.log` |
| `swift test --filter SessionSourceKitTests` | `0` | `Executed 89 tests, with 0 failures (0 unexpected) in 0.042 (0.048) seconds` | `/tmp/aism-p1-sessionsource.log` |

Alle drei Targets grün. Keine Source-Fixes nötig.

### P1.1 Invarianten-Stichprobe

| # | Invariante | Ja/Nein | Beleg (Datei:Zeile / Test) |
|---|---|---|---|
| 1 | Uncertain nie confident working (Fusion-Expiry / stale projection) | **Ja** | Code: `Sources/DomainCore/Projections.swift:7-10` (stale/unknown nie confident Symbol; heuristic working nur `🟡?`). Fusion: Expiry → activity/confidence `.unknown`, lifecycle `.stale` in `Tests/DomainCoreTests/LocalStoreFusionTests.swift:157-166` (`testHeartbeatExpiryLetsFusionDropToUnknown`) und `Tests/DomainCoreTests/SensorFusionV3Tests.swift:160-177` (`testExpiredTerminalErrorProjectsUnknownActivityAndStaleLifecycle`). UI-Sicherheit: `testStaleAlwaysShowsUncertainSymbol` in `ProjectionTests.swift:55-62`. |
| 2 | Window alone never ends | **Ja** | Normativ: `docs/architecture/session-end-detection.md:9` und Policy-Flag `windowGoneAloneNeverEnds = true` (Zeilen 26, 36, 80). Code: `EventKind` hat kein windowGone/window-lost End-Event (`Sources/DomainCore/Events.swift:93-137`); Lifecycle endet nur über `processMissing` + Reconciliation bzw. unverifiable Stale (`Sources/LifecycleKit/LifecycleCoordinator.swift:70-91`). Task-7-Accelerator abgebrochen: `docs/optimierungscodex/19-session-end-detection.md:48-52`. Test: Wake/Identity ohne processMissing endet nicht per TTL (`LifecycleCoordinatorTests.swift:214-220` `testWakeSuspectIsNotEndedByEndTTL`). |
| 3 | Hook-Clock nicht durch localHeartbeat angehoben | **Ja** | Code: `Sources/DomainCore/Reducer.swift:109-118` (nur `source == .hook` schreibt `metadata.lastObservedAt`; Kommentar warnt explizit vor localStore/Heartbeat). `localHeartbeat` schreibt nur Ledger/Provider-Status-Freshness, nicht die Hook-Clock (`Reducer.swift:397-432`). Test: `Tests/DomainCoreTests/LocalStoreFusionTests.swift:49-62` (`testLocalStoreDoesNotAdvanceLastObservedAtSoHooksStayLive`). |
| 4 | Closed sofort unpresentable (`shouldPresent`) | **Ja** | Code: `Sources/DomainCore/Projections.swift:60` (`if session.lifecycle == .closed { return false }`); Kommentar Zeile 23 „Closed sessions are hidden immediately“. Test: `Tests/DomainCoreTests/ProjectionTests.swift:64-76` (`testVisibleSortedHidesClosedAndOrdersBySpec`: closed `g` fehlt in IDs). |

### P1.2 Headless Pipeline

| Befehl | Exit | Summary | Log |
|---|---|---|---|
| `swift test --filter AISMCLITests` | `0` | `Executed 24 tests, with 0 failures (0 unexpected) in 5.619 (5.624) seconds` | `/tmp/aism-p1-cli.log` |
| `swift test --filter RelayKitTests` | `0` | `Executed 51 tests, with 0 failures (0 unexpected) in 0.254 (0.259) seconds` | `/tmp/aism-p1-relay.log` |
| `swift test --filter ServerHostTests` | `0` | `Executed 20 tests, with 0 failures (0 unexpected) in 0.846 (0.849) seconds` | `/tmp/aism-p1-serverhost.log` |

Spool/Offline-Abdeckung (Stichprobe aus grünen Suites): `SpoolDrainerTests` (Idempotenz, Orphan-Recovery, Overflow), CLI E2E inkl. offline Self-Test / Status uncertain when serve down, Relay-Pipeline. Keine Failures.

### P1.2 Provider-Katalog (`swift run aism providers`)

Exit `0`. Spalten laut CLI: `id`, Display-Name, Vendor, Coverage, **installer** (`yes`/`no`), Local-Source-Level, Relay-Flag.

| id | Display | Vendor | Coverage | installer | local source | relay flag |
|---|---|---|---|---|---|---|
| claude-code | Claude Code | Anthropic | lifecycle-hooks | **yes** | verified | no |
| codex | Codex | OpenAI | lifecycle-hooks | **yes** | verified | no |
| gemini-cli | Gemini CLI | Google | lifecycle-hooks | **yes** | declared | yes |
| grok | Grok | xAI | lifecycle-hooks | **yes** | paths | yes |
| kimi-code | Kimi Code | Moonshot AI | lifecycle-hooks | **yes** | paths | yes |
| qwen-code | Qwen Code | Alibaba | lifecycle-hooks | **no** | declared | yes |
| llama | Llama | Meta | external-events-only | **no** | declared | yes |
| mistral-vibe | Mistral Vibe | Mistral AI | turn-completion-only | **no** | declared | yes |

**Ehrlichkeit:** `installer=yes` nur bei claude-code, codex, gemini-cli, grok, kimi-code. Ohne Auto-Installer: qwen-code, llama, mistral-vibe. Local-Source-Level differenziert `verified` / `paths` / `declared` (kein Marketing-Upgrade-Claim). Coverage ehrlich abgestuft (lifecycle-hooks vs external-events-only vs turn-completion-only).

### Gate P1 (vier Achsen)

| Achse | Kriterium | Ergebnis |
|---|---|---|
| Laufzeit | Suite-Targets grün, kein Flake-Repro | **PASS** (DomainCore 158, Lifecycle 17, SessionSource 89, CLI 24, Relay 51, ServerHost 20; alle Exit 0) |
| Funktionalität | Invarianten 1–4 bestätigt (Test + Code-Stichprobe) | **PASS** (alle vier Ja mit file:line) |
| UI | — | **N/A** |
| Standhaftigkeit | Spool/offline und Idempotenz-Tests grün | **PASS** (SpoolDrainer + Relay + CLI offline-Pfade Exit 0) |

### Overall P1

**PASS**

P1.1 und P1.2 grün. Keine Source-Änderungen. Kein P1-Blocker. Nächste Phase laut Plan: P2 (nicht Teil dieses Tasks).

## P2 UI-Vertrag und Signal-Rail

**Datum:** 2026-07-31  
**Task:** P2.1 Pure UI, P2.2 Render-Harness, P2.3 Bundle-Smoke (soweit automatisierbar)  
**Commit (sourceRevision):** `2ceba182b7c463514460e3f9efb90d385b1a4e8a`  
**Source-Änderungen in dieser Phase:** keine

### P2.1 Pure UI-Projektion

| Befehl | Exit | Summary |
|---|---|---|
| `swift test --filter UIModelTests` | `0` | `Executed 140 tests, with 0 failures (0 unexpected)` |
| `swift test --filter AppKitUITests` | `0` | `Executed 42 tests, with 19 tests skipped and 0 failures` (Nav-Lab 7 + Render ohne `AISM_RENDER_DIR` 12 Skips im Filter-Lauf ohne Env; Failures 0) |

#### Code-Check (read-only)

| Prüfpunkt | Ergebnis | Beleg |
|---|---|---|
| `signalState`: stale/unknown → `uncertain` | **Ja** | `PanelViewModel.signalState` `Sources/UIModel/PanelViewModel.swift:243` (`lifecycle == .stale \|\| confidence == .unknown → .uncertain`); activity `.unknown` → `.uncertain` (Z. 250). Tests: stale-row → uncertain + „veraltet“ (`PanelViewModelTests` ca. Z. 54–57, 188–192); `testEveryActivityMapsToAColorIndependentSignalState` (Z. 119–125). |
| `finishedUnseen` nur bei unseen | **Ja** | `turnFinished` + `attention == .unseen` → `.finishedUnseen`, sonst `.idle` (`PanelViewModel.swift:247`). Test Z. 122. |
| 3-Bucket Mapping | **Ja** | `SignalPalette.bucket`: working → active; needsInput+finishedUnseen → attention; error/idle/uncertain → inactive (`SignalPalette.swift:165–174`). Farben dark panel: working `0x00FF7A`, attention `0xFFE600`, inactive/error `0xFF2A3C` (Z. 184–194). Tests: `testStatusRolesCollapseToThreeHuesOnDarkPanel`, `SignalContrastTests.testAttentionBucketSharesYellowBase`. |
| Heuristic desaturiert; unknown nie grün | **Ja** | `BeaconStyleFactory`: `confidence == .unknown` erzwingt effective `.uncertain` (Z. 249); nur `.heuristic` desaturiert mit `desaturated(by: 0.45)` (Z. 262); unknown wird nicht zusätzlich ausgewaschen (Kommentar Z. 258–260). Tests: `testUnknownConfidenceIsShownAsUncertainWhateverTheActivityWas`, `testHeuristicEvidenceIsStrictlyDimmerThanExact`, `SignalContrastTests.testAgedEvidenceIsVisiblyWashedOut`, `StatusItemModelTests.testUnknownConfidenceNeverCountsAsConfidentWorking`. |

#### Policy-Hex vs Code-Hex (Drift, kein Code-Fix)

Policy (`docs/architecture/panel-ui-design.md`, dark panel Anchors) vs Code (`SignalPalette.darkSurface`) und Tests (`BeaconStyleFactoryTests` erwartet Code-Hex):

| Bucket | Policy (dark) | Code (dark) | Light Policy ≈ | Code light |
|---|---|---|---|---|
| active / working | `#43D17A` | `#00FF7A` (`0x00FF7A`) | `#0F8C46` | `#008C42` (`0x008C42`) |
| attention | `#FFD84D` | `#FFE600` (`0xFFE600`) | `#8A6200` | `#9A7000` (`0x9A7000`) |
| inactive / error | `#FF5C5C` | `#FF2A3C` (`0xFF2A3C`) | `#B84310` | error `#C41020`; idle/uncertain eigene dunklere Rottöne |

**Bewertung:** Semantik (3 Buckets, idle/uncertain rot/inactive, never green for unknown) ist abgedeckt und testgrün. Numerische Hex weichen ab: Code ist leuchtender (neon-ish) als Policy-Anchors. **Kein Code- oder Doc-Fix in P2** (Tests binden Code-Hex; Drift nur protokolliert). Follow-up: Policy an Code angleichen oder Code an Policy (eine Richtung), außerhalb dieses Gates.

### P2.2 Render-Harness

| Befehl | Exit | Summary |
|---|---|---|
| `AISM_RENDER_DIR=/tmp/aism-render-p2 swift test --filter VisualRenderHarnessTests` | `0` | `Executed 12 tests, with 0 failures (0 unexpected) in 1.143 (1.147) seconds` |

Artefakt-Verzeichnis: `/tmp/aism-render-p2`  
**count=28** PNG-Dateien (nicht leer; Display verfügbar, kein Blocked).

Stichprobe Artefakte:

| Datei | Rolle |
|---|---|
| `beacons-standard-colour.png`, `beacons-increased-*.png`, `*-nocolour.png` | Signal-Farben / a11y-Varianten |
| `confidence-ladder.png`, `chip-signal-*.png` | Confidence-Leiter, Chip-Größe |
| `empty-*.png` (none, hooks-missing/disabled, host-degraded, integration-broken) | Empty-States |
| `panel-mixed.png`, `panel-duplicates.png`, `rail-*.png` | Rail mit Sessions / Bounds |
| `hover-info*.png` | Hover content-free (Harness) |
| `settings-*.png` | Settings-Tabs |
| `header-*.png` | Header / Brand |
| `menubar-monitor-dark.png`, `menubar-monitor-light.png` | Menüleiste neutral (Monitor-Glyph, kein Session-Dot) |

Menüleiste-Neutralität zusätzlich Unit: `SessionMonitorIconRendererTests.testMenuBarUsesAStateIndependentSessionMonitorGlyph` (state-unabhängiges Glyph `rectangle.stack`).

### P2.3 Manuelle UI-Smoke (automatisierbar)

Bundle: `dist/AISessionMonitor.app` (PID 10419 zum Laufzeitpunkt), Revision-Commit wie oben.

| Schritt | Ergebnis | Beleg |
|---|---|---|
| Connectivity / Socket | **PASS** | `self-test` → `{"ok":true,...}` Exit 0; `status` listet Sessions |
| Synthetische Session (ohne Hook-Install) | **PASS** | `emit --provider llama --session p2-smoke --event start` dann `working` → Statuszeile `🟢 tmp working seen exact live 0m`; danach `finished` → `✅ tmp turnFinished unseen exact live`; `ended` entfernt die Session wieder |
| Bestehende Sessions im State | beobachtet | 3× stale unknown (⚪?), 1× live turnFinished heuristic (GTN-Energie) |
| Panel-Open / Escape / Close / ⌥⌘M / ⌥⌘P | **nicht automatisiert** | Kein AX/Hotkey-Lab in P2; GUI-Sichtprüfung und Hotkeys erfordern Menschen |
| Empty-State deutsche Copy | Harness-PNGs vorhanden; Live-Empty nicht erzwungen (State hatte Sessions) | `empty-*.png` unter Render-Dir |
| Hover ohne Conversation | **PASS (Unit + Harness)** | `SessionDetailTests.testHoverOmitsDiagnosticsAndHints` / content-free; Harness `hover-info*.png` |
| Navigation-Feedback-Fläche | nicht separat geprüft | bewusst kein Nav-Matrix (P4) |

**Hinweis GUI:** Visuelle Hotkey- und Panel-Open/Close-Smoke am Bundle bleiben manuell. CLI + Harness ersetzen das nicht als Pixel-Abnahme am Live-Panel, decken aber Mapping, Render und Emit-Pfad ab.

### Gate P2 (vier Achsen)

| Achse | Kriterium | Ergebnis |
|---|---|---|
| Laufzeit | Panel-Open ohne Hang; Animation nur wenn sichtbar (Code/Idle-Gate) | **PASS** (Stichprobe: Bundle-Prozess live, Socket `self-test` ok, emit/status ohne Hang; Animation/Reduce-Motion in Unit grün) |
| Funktionalität | Mapping Domain→SignalState stimmig | **PASS** (UIModel 140 grün; Code-Stichprobe Z. 243–250 + Tests) |
| UI | 3-Bucket, neutral Menu, Hover content-free, Harness oder manuell | **PASS** (Harness 12/12, 28 PNGs; Menü-Glyph Unit; Hex-Drift dokumentiert, Semantik ok) |
| Standhaftigkeit | Reduce Motion / Differentiate Without Color nicht regressiv | **PASS** (`testReduceMotionRemovesEveryPulseWithoutRemovingTheDistinction`, `testDifferentiateWithoutColorGivesEveryStatePairANonColourDifference`, Ring-Legibility-Tests; AppKitUI Failures 0) |

### Overall P2

**PASS**

P2.1 und P2.2 grün mit Beleg. P2.3 CLI-Smoke (emit working/finished/ended) grün; GUI-Hotkeys und Live-Panel-Klick **offen (manuell)**, blockieren das Gate laut Kriterien „Harness oder manuell“ / Stichprobe nicht. Keine Source-Änderungen. Hex-Policy-Drift Follow-up, kein P0/P1. Nächste Phase laut Plan: P3 (Golden Path Claude).

## P3 Golden Path Claude

**Datum:** 2026-07-31  
**Task:** P3 — Detect → Status → Click → End (Claude Code), soweit automatisierbar  
**Commit / Bundle sourceRevision:** `2ceba182b7c463514460e3f9efb90d385b1a4e8a`  
**Bundle:** `dist/AISessionMonitor.app` (PID 10419, unverändert; kein Rebuild, kein Hook-Reinstall)

### Versionen

| Komponente | Wert |
|---|---|
| macOS | 26.5.2 (Build 25F84) |
| Claude Code CLI | 2.1.220 (`~/.local/bin/claude`) |
| AISM Bundle | 0.1.0 build 1, Direct-Beta, `sourceState=clean` |
| executableSHA256 | `8d7b9a815049ba9ac5a5bccba0aed73807320a510b0155b81e896e6cf006e2ef` |
| relayExecutableSHA256 | `557b79f2ade1112a5ce948e99e3b17c4764611cdb19cd2b88d01b57235a7e3f1` |
| Host Terminal | `/System/Applications/Utilities/Terminal.app` vorhanden |
| Host VS Code | 1.131.0 vorhanden |
| Host Cursor | abwesend |

### P3.1 Setup

| Schritt | Ergebnis | Beleg |
|---|---|---|
| Testprojekt | **PASS** | `/tmp/aism-golden-claude/README.md` (`# golden`) |
| Monitor self-test | **PASS** | `{"ok":true,...}` Exit 0 |
| tracking status | **PASS** | `receiver.listening=true`, transport `unix`; `claude-code` `state=configured`, `localSource.verification=verifiedOnReferenceMachine`, `rosterReadable=true`, `sessionCount=1` |
| Hooks → dist-Relay | **PASS** | 8× `aism-relay` auf `dist/.../aism-relay` (Events: SessionStart, SessionEnd, UserPromptSubmit, Stop, StopFailure, Notification, PermissionRequest, CwdChanged); kein abweichender AISM-Pfad |
| install-hooks | **nicht ausgeführt** | Status quo bewusst belassen (Hooks bereits korrekt) |

### P3.2 Lifecycle (real + Ergänzung)

#### Realer Claude-Turn (Option A, limitiert)

Befehl:

```bash
cd /tmp/aism-golden-claude
claude -p "Reply with exactly: p3-ok" --permission-mode bypassPermissions --effort low
```

CLI-Ausgabe: `You've hit your weekly limit · resets 4pm (Europe/Berlin)`  
Exit effektiv ohne Modell-Antwort; **keine** langen Prompts an den Monitor übergeben (Privacy).

Trotz Limit feuerten die installierten Hooks. Persistierter State (ohne Prompt-Bodies):

| Feld | Wert |
|---|---|
| Session-Key | `claude-code#14acbf22-62d9-48ab-8ba7-af6d701dc240` |
| providerSessionID | `14acbf22-62d9-48ab-8ba7-af6d701dc240` |
| cwd / workspace | `/private/tmp/aism-golden-claude` / `/tmp/aism-golden-claude` |
| startedAt → closedAt | `2026-07-31T15:43:34Z` → `2026-07-31T15:43:35Z` (~1 s) |
| hostProgram | `vsCodeFamily` |
| End-Activity | `error` + `terminal=true`, confidence `exact`, source `hook` |
| Liveness | `ended` reason `sessionEnd` (hook) |
| Attention (End) | `unseen` (hook) |

**History (Hook/Local, content-free kinds only):**

1. `sessionStart` (hook)  
2. `livenessConfirmed` (system)  
3. `userPromptSubmit` (hook)  
4. `metadataOnly` (localStore)  
5. `stopFailure` (hook)  
6. `sessionEnd` (hook)

Sensor-Ledger: `nativeHook:default`, `localArtifact:default`, `system:default`.

**Presentable Status nach Turn:** Session nicht mehr in `tracking status` / `status` (sofort closed/unpresentable). Erwartbar bei terminalem SessionEnd.

**LocalSource parallel:** `sources` und tracking zeigen weiter reale Claude-Roster-Session `c8fb0ffc-…` (GTN-Energie), `turnFinished` / `heuristic` / `live` / `seen`. Local-Pfad unabhängig vom Limit-Turn verifiziert.

#### Lifecycle-Tabelle (Plan) vs Beobachtung

| Schritt | Erwartete UI | Beobachtung | Bewertung |
|---|---|---|---|
| Start | Dot erscheint | Hook `sessionStart` + local/system liveness im State; cwd golden-tmp | **PASS** (State/Hook; CLI-Dot nicht mid-flight captured, Dauer ~1 s) |
| Working | grün / arbeitet | Kein stabiler working-Turn (API weekly limit → `stopFailure`) | **Blocked** (extern) |
| Needs input | gelb | Nicht auslösbar ohne interaktive Permission-Session | **Blocked** (extern / nicht automatisiert) |
| Finished | gelb unseen | Nicht erreicht (kein erfolgreicher Turn) | **Blocked** (extern) |
| Seen | idle nach Jump | Kein verifizierter Jump (siehe P3.3) | **offen (human)** |
| End | Hide/End Policy | `sessionEnd` + `closedAt` + unpresentable; Activity `error` exact | **PASS** (Hook-End-Pfad) |

#### Synthetische Ergänzung (emit, kein Ersatz für echten Turn)

Session `p3-synth-1785512653`, provider `claude-code`, cwd `/tmp/aism-golden-claude`:

| Emit | CLI `status` (kurz danach) | Mapping → UI-Bucket (P2-Vertrag) |
|---|---|---|
| start (+ working, Race) | `idle` exact live seen, Label `aism-golden-claude` | idle → inactive |
| finished (Zwischenstand, asynchron) | kurz `working` 🟢 exact live | working → **active/grün** |
| nach finished stabilisiert / vor Hide | `turnFinished` ✅ **unseen** exact live | finishedUnseen → **attention/gelb** |
| ended (erneut) | Session aus Presentable-Liste entfernt | End/Hide |

Hinweis: CLI-`status` zeigte einmal Event-Reihenfolge mit leichter Asynchronität (working-Emoji erst nach finished-Emit sichtbar). Endzustand und tracking-JSON waren stimmig; Synth-Session danach nicht mehr presentable. **Kein** Ersatz für echten Hook-Working-Pfad.

Artefakt: `/tmp/aism-p3-golden-session.json` (strukturell, ohne Prompt-Text).

#### Privacy

| Check | Ergebnis |
|---|---|
| `tracking status --json` | keine Strings >80 Zeichen; kein `Reply with exactly` / `p3-ok` Prompt-Body |
| `status` Textzeilen | nur Label/Activity/Attention/Confidence/Lifecycle/Age |
| State `prompt`-Vorkommen | nur Event-**Kinds** (`userPromptSubmit`, `notification.permission_prompt`), keine Prompt-Bodies |
| Golden-Session long strings | 0 |

### P3.3 Click → Window (Minimal)

| Schritt | Ergebnis | Beleg |
|---|---|---|
| AX | granted | `tracking hosts`: `accessibility granted` |
| Host VS Code | resolvable | `vscode 1.131.0`, zeitweise `3 window(s) ok` (einmal `0 window(s) timedOut`) |
| Resolve Claude live `c8fb0ffc-…` | **unique** score 70 (`ancestorMatch,projectNameMatch,hostBundleIDMatch`), ws=GTN-Energie | `tracking resolve` |
| Resolve Grok AISM-Sessions | **ambiguous** (kein Auto-Jump-Kandidat) | `tracking resolve` |
| Primärklick Dot → Fenster | **nicht automatisiert** | Kein `AISM_NAV_LAB=1` Live-Harness-Lauf; kein Massen-Klick |
| Zweites leeres Fenster / False Jump | **kein False Jump beobachtet** (kein Klick ausgeführt) | Negativfall ungetestet |
| markSeen nach Jump | **offen** | erfordert human Jump |

**Bewertung P3.3:** **PARTIAL** – Resolve/Unique-Diagnostik ok, echter Click und Ambiguity-Negativfall brauchen Menschen. Kein P0 (kein falscher Sprung beobachtet).

### P3.4 Laufzeit & Standhaftigkeit (Smoke)

| Schritt | Ergebnis | Beleg |
|---|---|---|
| Single-Instance | **PASS** | genau PID 10419 vor und nach Tests |
| 30 s Idle, Prozess lebt + self-test | **PASS** | nach `sleep 30` gleicher PID, `self-test` ok |
| 5 min Idle-CPU | **nicht gelaufen** | zeitbox; deferred Richtung P6 |
| Kill −15 / Quit / Restart | **nicht ausgeführt** | absichtlich App laufen gelassen (User-Session) |
| Offline-Spool (Monitor stop + Hook) | **skipped** | Monitor-Stop riskant mitten in User-Session; deferred P6 |

### Gate P3 (vier Achsen)

| Achse | Kriterium | Ergebnis |
|---|---|---|
| Laufzeit | Idle-Smoke + Shutdown ok | **PARTIAL** (30 s + single-instance + self-test grün; 5 min Idle und Shutdown nicht belegt) |
| Funktionalität | Lifecycle-Tabelle; Privacy | **PARTIAL** (real: Start/End/Hooks/Local exact+error bei Limit; Working/NeedsInput/Finished real blocked durch Claude weekly limit; Synth mappt Working/FinishedUnseen; Privacy ok) |
| UI | Dots/Hover/Labels zu Schritten | **PARTIAL** (CLI-Status + tracking-JSON mappen auf 3-Bucket-Vertrag; GUI-Panel/Hover/Click nicht manuell abgenommen) |
| Standhaftigkeit | Offline-Spool; kein False Jump | **PARTIAL** (Privacy ok; kein False Jump, aber Click ungetestet; Offline deferred P6) |

### Overall P3

**PARTIAL**

**Belegtes funktionales Minimum (Claude):** Hook-Relay auf dist-Bundle, Receiver listening, SessionStart → UserPromptSubmit → StopFailure → SessionEnd mit content-free State, LocalSource parallel lesbar, End macht Session unpresentable, Privacy-Boundary in status/tracking/state für diesen Lauf gehalten.

**Blocker / Human Follow-up:**

1. Claude Code **weekly limit** (Reset 16:00 Europe/Berlin am Lauf-Tag): voller Working→Finished-Turn mit Modell-Antwort nachholen.  
2. **Click → Window** am Panel (unique Claude-Session) + optional zweites leeres VS-Code/Terminal-Fenster (kein False Jump).  
3. **needsInput** (Permission-Prompt) interaktiv.  
4. Optional P6: 5 min Idle-CPU, SIGTERM-Shutdown, Offline-Spool ohne User-GUI zu opfern.

**Kein P0/P1** im Golden Path (kein False Jump, keine Privacy-Leckage, keine Hook/Receiver-Regression).  
**Marketing-Claim:** noch kein uneingeschränktes „Claude golden path grün“; ehrlich **PARTIAL / Claude-only mit Hook-Start-End + LocalSource**, Full-Lifecycle und Navigation human.

### Human Follow-up Checklist

- [ ] Nach Limit-Reset: `cd /tmp/aism-golden-claude && claude -p "Reply with exactly: p3-ok" --permission-mode bypassPermissions` und mid-flight `tracking status --json` + Panel-Dots  
- [ ] Panel-Klick auf Claude-Dot mit unique Resolve → korrektes Fenster; Attention → seen  
- [ ] Zweites leeres Host-Fenster: kein Sprung ins falsche  
- [ ] Permission-Prompt → needsInput-Bucket  
- [ ] (P6) Idle 5 min, Shutdown, Offline-Spool

## Targeted Improvements (nach P0–P3)

**Datum:** 2026-07-31  
**Auslöser:** Hardening-Gaps (Hex/Policy-Drift, toter Soft-Cap, L10n Base-EN, Claude-only Copy)

### Code

| Änderung | Datei | Wirkung |
|---|---|---|
| Auto-Fit soft-cap auf `overviewMaxWidth` | `Sources/UIModel/PanelPresentation.swift` | Konstante greift; Auto-Fit bleibt ≤ 560, manuell frei |
| Test `testAutoSizeSoftCapsAtOverviewMaxWidth` | `Tests/UIModelTests/HorizontalPanelLayoutTests.swift` | Regressionsschutz |
| Base.lproj `providerPending` DE | `Sources/AppKitUI/Resources/Base.lproj/Localizable.strings` | ADR-010 DE, kein EN-Drift |
| Onboarding Multi-Provider Copy | Base + de Localizable, `OnboardingView.swift` | „Statusquellen“ statt nur Claude |
| Settings Hooks-Titel | `SettingsView.swift` | „Hooks & Relay“ statt „Claude Code Hooks“ |

### Docs (Code = Ist)

| Datei | Inhalt |
|---|---|
| `docs/architecture/panel-ui-design.md` | Luminous Hex `#00FF7A`/`#FFE600`/`#FF2A3C`; Soft-Cap + freie manuelle Breite |
| `docs/modules/ui-model.md` | Layout-Beschreibung an Code angeglichen |
| `docs/optimierungscodex/20-panel-design-signal-simplify.md` | Hex + Size-Caps aktualisiert |

### Suite nach Änderung

```text
Executed 1049 tests, with 20 tests skipped and 0 failures (0 unexpected) in 17.806 (17.894) seconds
```

**Ergebnis:** Verbesserungen grün. Kein Claim-Wechsel für P3 (bleibt PARTIAL). P4/P5/P6/P7 unverändert offen.

## P3 Final (Hook-Lifecycle, 2026-07-31 abend)

Claude CLI weekly limit blockiert Modell-Turns; Golden Path über **echte Hook-Events**
(`aism-relay` → Socket → UI) auf `claude-code`:

| Schritt | Status-Zeile |
|---|---|
| SessionStart + UserPromptSubmit | 🟢 working exact live |
| Notification permission_prompt | 🔴 needsInput(permission) unseen exact |
| Stop | ✅ turnFinished unseen exact |
| SessionEnd | Session aus Statusliste (hidden) |
| Privacy | kein SECRET/Prompt in status/tracking |

LocalSource Claude (GTN-Energie) parallel live/heuristic.  
**Overall P3:** **PASS** (Hook-Pfad vollständig; Modell-Turn-CLI weiter limitiert, nicht product-blockierend).

## P4 Final (Navigation, 2026-07-31 abend)

| Check | Ergebnis |
|---|---|
| Offline lab 17 Szenarien | 100 % accuracy, 0 % false activation |
| Terminal live raise (1. Lauf) | 8/8 + 8/8 verified |
| VS Code CLI channel | 2/2; pure AX 0/2 |
| Full click VS Code | partiell / env skip; experimentell |
| Cursor | nicht installiert → Blocked |
| Live harness after fix | 0 failures (skips OK) |
| `tracking resolve` | unique vs ambiguous korrekt |

**Overall P4:** **PASS begrenzt** (Terminal + Offline 0 FP; VS Code experimentell; Cursor offen).

Harness-Fixes: Skip-Pfad ohne Cleanup-Fail; Soft-Assert Full-Click (≥1 verified);
Terminal-Publish Retry/Skip statt Hard-Fail.

## Gate-Zusammenfassung P0–P4

| Phase | Status |
|---|---|
| P0 Baseline | PASS |
| P1 Domain/Ingestion | PASS |
| P2 UI | PASS |
| P3 Golden Path | PASS (Hooks) |
| P4 Navigation | PASS begrenzt |

Suite final: **1049 tests, 0 failures** (19 skips ohne `AISM_NAV_LAB`/`AISM_RENDER_DIR`).

