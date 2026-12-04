# AI Engineering Coach — Übernahmeprüfung für AISM (VS Code als Haupt-Stack)

- Datum: 2026-08-23
- Quelle: github.com/microsoft/AI-Engineering-Coach (MIT-Lizenz, 3.649 Stars)
- Gelesen: README.md, Verzeichnisstruktur
- Zweck: Prüfen, welche Funktionsweisen sich für AISessionMonitor (AISM) übernehmen lassen

## Zusammenfassung

AI Engineering Coach (AIEC) parst lokale AI-Coding-Session-Logs und baut daraus
Coaching-Dashboards: Practice-Scores, 45 Anti-Pattern-Regeln, Code-Output,
Skill-Finder, Context-Health. Mit VS Code als Yanniks Haupt-Stack entfällt der
frühere Blocker „VS Code nicht primäre Oberfläche". Für AISM sind nur
metadata-basierte Signale übernehmbar; prompt-basierte Signale kollidieren mit
AISMs Privacy-Modell (keine Prompt-Inhalte).

## Was es macht und wie es funktioniert

- Liest **lokale Session-Logs** der AI-Coding-Tools (eigener Claude-Code-Parser vorhanden), read-only, keine Telemetrie.
- **45 Anti-Pattern-Regeln** über fünf Bereiche: Prompt-Qualität, Session-Hygiene, Code Review, Tool-Mastery, Context Management.
- **Practice-Scores** mit Wochen-Trends, Aktivitäts-Charts, Code-Output-Volumen pro Sprache/Modell/Harness.
- **Skill-Finder**: erkennt wiederholte Prompts und schlägt wiederverwendbare Skills vor.
- **Context Health**: Agentic-Readiness-Checks, Audit der Instruction-Dateien, Context-Map.
- Läuft als VS-Code-Extension oder als Canvas in der GitHub-Copilot-App.

## VS-Code-Kontext (Blocker entfällt)

Die frühere Vault-Bewertung („Warum AI-Engineering-Coach vorerst nicht installiert
wird") nannte als Blocker 3 „Setzt VS Code als primäre Oberfläche voraus".
Yanniks Haupt-Stack ist VS Code; dort arbeitet er in seinen Repos mit
unterschiedlichen KIs. Damit ist genau der Mehrkunden-/Multi-Harness-Fall
gegeben, für den AIEC gebaut ist („any harness, one dashboard"). Der Blocker ist
aufzuheben. Verbleibende Einschränkungen: kein Marketplace-Release (`.vsix` selbst
bauen) und einzelne Features „temporarily disabled" (Burndown, Token-Aufschlüsselung).

## Was für AISM übernehmbar ist

Nur Signale, die ohne Prompt-/Antwort-Inhalte auskommen (AISMs Privacy-Kern):

1. **Session-Hygiene-Regeln** (Dauer, Wartezeiten, Stale/Idle-Muster): AISM hat diese Zustände bereits, AIEC liefert zusätzlich die Coaching-Bewertung (z. B. „zu viele Leerlauf-Fenster").
2. **Context-Management-Signale** aus Token-Zahlen (Kontext-Auslastung, Sättigung): AISM hat Token-Verbrauch bereits; AIEC ergänzt die Bewertung gegen das Kontextfenster.
3. **Tool-Mastery-Signale** (Tool-Häufigkeit, Fehler-Wiederholungen) aus Metadaten, nicht aus Inhalt.
4. **Practice-Score-Idee**: eine aggregierte Qualitätskennzahl pro Session/Projekt.

## Was NICHT übernehmbar ist (Privacy-Grenze)

- Prompt-Qualitäts-Regeln und der Skill-Finder brauchen den Prompt-Inhalt. AISM
  persistiert bewusst keine Prompts/Antworten. Diese AIEC-Funktionen sind für
  AISM tabu und bleiben der AIEC-Extension vorbehalten.

## Verhältnis AISM zu AIEC (komplementär, nicht redundant)

- AISM: **live** Status „arbeitet/wartet/fertig" im Moment, korrekt-first, ohne Inhalt.
- AIEC: **nachträgliches** Coaching „wie gut arbeitest du mit KI", inhaltlich reichhaltiger.
- Beide lesen dieselben lokalen Logs, beantworten aber verschiedene Fragen. Kein
  Ersatz in eine Richtung; sinnvoll kombinierbar.

## Konkrete Optionen

1. **AISM um metadata-basierte Coaching-Signale erweitern** (Hygiene, Kontext-Auslastung, Tool-Muster) als eigenes Modul. Empfohlen, respektiert Privacy.
2. **AIEC parallel als VS-Code-Extension nutzen** für die inhaltlichen Signale (Prompt-Qualität, Skill-Finder), ohne AISM anzufassen. Da VS Code Haupt-Stack ist, direkt möglich.
3. Beides: AISM für Live-Status + leichte Coaching-Signale, AIEC für tiefes Post-hoc-Coaching.

## Fakten / Existenz

- Existiert: ja, aktiv (Push 21.08.2026). Aber laut README-Disclaimer „not an official Microsoft product" (Community-Projekt von Microsoft-Mitarbeitern).
- Kein Marketplace-/Releases-Eintrag: `.vsix` selbst bauen (`npm ci && npm run package`).
- VS Code 1.115+ erforderlich.

## Lizenz / Rechtliches

MIT. Konzepte sind frei übernehmbar. Kein direkter Swift-Port möglich
(TypeScript/VS-Code-Extension); die Übernahme ist konzeptionell.
