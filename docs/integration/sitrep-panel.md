# sitrep-panel — Übernahmeprüfung für AISM

- Datum: 2026-08-23
- Quelle: github.com/dbl8005/sitrep-panel (MIT-Lizenz, 16 Stars, ~22h alt)
- Zweck: prüfen, ob die Live-Status-Board-Idee in AISessionMonitor (AISM) übernommen werden sollte

## Zusammenfassung

sitrep-panel pflegt während einer Agent-Session eine lokale statische HTML-Seite
und liefert sie per Python-stdlib-Server auf localhost aus: Vier-Spalten-Board
(todo/progress/done/blocked), Fließtext-Status, Screenshot-Galerie, Log mit
2s-Live-Reload. Kein Cloud-Anteil, keine Dependencies. Für AISM ist nur die
Browser-Live-Ansicht als ergänzende Idee relevant, nicht das Tool selbst.

## Was es macht und wie es funktioniert

- Ein Claude-Code-Plugin/Skill schreibt während der Session Markdown-Status.
- Ein Python-stdlib-Server rendert ihn als statische HTML-Seite mit Live-Reload.
- Vier Spalten: todo / progress / done / blocked.

## Verhältnis zu AISM (komplementär, nicht redundant)

- AISM: projektübergreifender Live-Status im Menü-Bar-Panel, korrekt-first, ohne Inhalt.
- sitrep-panel: Einzel-Session-Board im Browser-Tab, mit Screenshots und Narrativ.
- Einzige plausible Nische für AISM: optionale Browser-Live-Ansicht eines
  `nachtlauf`-Laufs statt Log-Pollen.

## Einschätzung

**Revisit.** Das Konzept (Browser-Board als Zweitansicht) ist billig selbst
nachbaubar; das Tool selbst ist mit ~22 Stunden zu jung für eine Abhängigkeit.
Kein Adopt, keine Abhängigkeit entsteht.

## Offen

Neu bewerten, wenn das Repo Track Record aufbaut oder ein konkreter Wunsch nach
einer Browser-Live-Ansicht eines Nachtlaufs entsteht.
