# System- und Bedienabnahme — 2026-07-27

Die übergreifenden Build- und Suitewerte stehen in der
[aktuellen technischen Baseline](current-technical-baseline.md).

## Nachweisstatus

Die lokal automatisierbaren Verträge sind umgesetzt: vierwertige
Hotkey-Diagnose, deterministische Panelmutationen, Buildzuordnung,
Paketprüfung und der inhaltsfreie Performance-Messpfad. Der aktuelle Rechner
belegt macOS 26.5.2. Da kein realer Lauf auf macOS 13–15 vorliegt, wurde die
öffentlich behauptete Mindestversion auf macOS 26 angehoben.

## Automatisiert belegt

| Bereich | Ergebnis |
|---|---|
| Hotkeydiagnose | `registriert`, `deaktiviert`, `Konflikt`, `Fehler` getrennt getestet |
| Escape und Ebenenmodell | AppKit-/UIModel-Tests vorhanden und grün |
| Panelposition und Größenpersistenz | Projektions-/Persistenztests vorhanden und grün |
| Sleep/Wake, beschädigter/neuer State, Zweitinstanz | bestehende Core-/Hosttests grün |
| Relaybudget | 50 Prozessstarts, siehe [Performanceprotokoll](performance-2026-07-27.md) |
| Buildidentität | Manifest und Bundleprüfung grün |
| Leerlauf-RSS | keine monotone Zunahme, bestanden |
| Leerlauf-CPU | p95 4,90 % statt < 1 %, P1 offen |

## Reale Bedienfälle

| Fall | Status | Grund/Nachweis |
|---|---|---|
| Standardhotkeys und deaktivierte Hotkeys | offen | isoliertes Testkonto und unverändertes Prüfbundle erforderlich |
| Reale Hotkeykollision | offen | darf bestehende Nutzerbelegung nicht verändern |
| Tastaturreihenfolge, Escape, Ebenenwechsel | offen | manueller AppKit-Lauf erforderlich |
| Spaces, Fullscreen, Stage Manager, mehrere Monitore | offen | aktuelle Umgebung bildet nicht alle Fälle sicher ab |
| Sleep/Wake und Hostabsturz live | offen | manueller Systemlauf erforderlich |
| Login-Start | offen | verändert Benutzerkonto; nur im separaten Testkonto |
| Clean Install, Update, Uninstall | offen | separates Testkonto und ältere signierte Ausgangsversion fehlen |
| VoiceOver | offen | vollständige reale Reihenfolge noch nicht ausgeführt |

Leere beziehungsweise offene Felder werden nicht als bestanden interpretiert.
Der aktuelle Stand ist daher ein technischer Fortschritt, aber noch kein
funktionales Gesamt-Go und kein öffentliches RC-Artefakt.
