# claudestat — Übernahmeprüfung für Kostenkontrolle & Nutzungslimit

- Datum: 2026-08-23
- Quelle: github.com/DeibyGS/claudestat (MIT-Lizenz, 27 Stars, aktiv)
- Gelesen: `src/quota-tracker.ts`, `src/config.ts`, `hooks/event.js`, README.md
- Zweck: Prüfen, welche claudestat-Funktionen sich in AISessionMonitor (AISM) übernehmen lassen

## Zusammenfassung

claudestat ist ein Node.js-Live-Monitor für Claude Code und OpenCode, der Kosten,
Quota und Nutzungslimits sichtbar macht. Für AISM sind vier Bausteine
übernehmenswert: das Quota-Modell (5h-Cycle + Wochenlimit), die
Schwellwert-Stufen, der Kill-Switch und die Burn-Rate.

AISM zeigt heute bereits Live-Tokenverbrauch aus lokalen Provider-Dateien plus
eine statische Preistabelle, hat Budgets, Limits und Historie aber bewusst als
Non-Goal ausgeklammert. Der Einbau dieser Funktionen ist daher ein bewusster
Scope-Wechsel, kein einfaches Add-on.

## Was claudestat macht

- Hook-basiert: `SessionStart`, `PreToolUse`, `PostToolUse`, `Stop` posten Events an einen lokalen Daemon (`localhost:7337`).
- Der Daemon legt Events in SQLite ab und reichert sie mit Token-Daten aus den Claude-Code-JSONL-Dateien (`~/.claude/projects/**/*.jsonl`) an.
- Oberflächen: Web-Dashboard (7 Tabs), CLI (`claudestat status/top/watch`), MCP-Server (9 Tools), TypeScript-Library-API.
- Alles lokal, keine Cloud-Abhängigkeit.

## Übernehmbare Bausteine (Swift-Port, kein Copy)

| Mechanismus | claudestat-Umsetzung | AISM-Ziel |
|---|---|---|
| **Quota-Modell** | 5h-Rolling-Cycle (epoch-aligned) + Wochenstunden pro Modell; `PLAN_LIMITS`-Tabelle (free/pro/max5/max20 mit prompts5h, tokens5h, weeklyHours) | Neues `QuotaModel` in `DomainCore`, Plan-Limits neben die bestehende Preistabelle |
| **Schwellwert-Stufen** | `warnThresholds [70,85,95]` → gelb/orange/rot; wöchentlich `[50,75,90]` | Alerts im bestehenden `HealthSnapshot`-Kanal, sichtbar im Panel |
| **Kill-Switch** | `PreToolUse`-Hook prüft `pause.signal`-Datei; bei `killSwitchForce` `exit(2)` blockiert den Tool-Call | Gleiches Muster im bestehenden `PreToolUse`-Pfad des Relays, ohne zusätzlichen Node-Prozess |
| **Burn-Rate** | Tokens/min über die letzten 30 Minuten | Zusätzliche Spalte im Session-Board |
| **Plan-Erkennung** | config → Keychain → Inferenz aus JSONL-Historie | Für AISM: statische Preistabelle existiert, nur Limits je Plan ergänzen |

## Nicht übernehmen

- Den ganzen Node/TypeScript-Daemon und das Web-Dashboard: AISM hat eigenes Swift-UI (Menu-Bar + Panel).
- Den MCP-Server: außerhalb des AISM-Scope.
- Den Loop-Detektor (Context-Thrashing): niedrigere Priorität, eigener Kandidat.
- Die Anthropic-Usage-API (OAuth) für exakte Quota-Prozente: kollidiert mit AISMs Privacy-Prinzip; wenn überhaupt als opt-in Schalter, nie als Default.
- Den Kostenprojektor (lineare Regression): nice-to-have, später.

## Konkrete Einbauorte (Modul-Ebene)

- Quota-/Limit-Logik: `DomainCore` (rein, testbar).
- Schwellwert-Bewertung + Alert-Zustand: bestehender `HealthSnapshot`-Pfad in `UIModel`.
- Kill-Switch: im `PreToolUse`-Pfad von `RelayKit`/`HookContract`, Exit-Code statt Signal-Datei (AISM läuft nativ, kein Datei-Roundtrip nötig).
- Budget-Historie (Monat/Projekt): `Persistence` (V4-State erweitern oder separater Cost-Store).
- Anzeige: der bestehende Usage-Strip im Session-Board um Limit-Balken ergänzen.

## Scope-Änderung (bewusst machen)

AISMs README nennt „History, monthly reports, budgets and cross-session
aggregation remain out of scope" ausdrücklich als Non-Goal, und `docs/roadmap.md`
führt die drei geprüften, bewusst zurückgestellten Änderungen. Die Übernahme der
claudestat-Funktionen hebt dieses Non-Goal auf. Das ist legitim, sollte aber
explizit im Roadmap-Eintrag vermerkt werden, damit es nicht später als
versehentliche Scope-Erweiterung wirkt.

## Offene Entscheidungen

1. Welche Limits gelten? claudestats `PLAN_LIMITS` sind Claude-spezifisch; AISM ist Multi-Provider (Codex, Gemini, Kimi, Grok, Qwen). Pro Provider eine eigene Limit-Tabelle nötig.
2. Kill-Switch hart (Block) oder weich (Warnung)? claudestat defaultet auf Warnung, `killSwitchForce` erst auf Wunsch.
3. Historie: ja/nein. Ohne Historie kein Monatsbudget; nur der 5h-Cycle ist ohne Historie möglich.

## Lizenz / Rechtliches

MIT. Ein Port einzelner Konzepte ist unproblematisch. Bei wörtlicher Übernahme von
Logik Quellverweis auf claudestat angeben.
