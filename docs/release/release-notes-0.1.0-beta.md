# AISessionMonitor 0.1.0 Beta: Entwurf der Release Notes

> **ENTWURF für den Betreiber, nicht freigegeben.** Stand: Quellstand `main`
> (2026-11-25). Jede Aussage nennt ihre Quelle im Repository. Das aktuell
> erzeugbare Artefakt ist ein ad-hoc signiertes DMG; Developer-ID und
> Notarisierung sind vorbereitet, aber nicht gelaufen (siehe
> [distribution.md](distribution.md), legal-approvals.md,
> launch-runbook.md und
> [release-checklist.md](release-checklist.md), Abschnitt „v0.1 (ad-hoc
> DMG)“). Die Notes werden erst zusammen mit den finalen
> [Known Limitations](known-limitations.md) veröffentlicht. Die
> Veröffentlichung bleibt NO-GO.

## Installation

- `AISessionMonitor-0.1.0.dmg` für Apple silicon (`arm64`), gebaut mit
  `scripts/make-dmg.sh`, dazu `AISessionMonitor-0.1.0.dmg.sha256`
  ([distribution.md](distribution.md)). Die Prüfsumme des veröffentlichten
  Images: offen, sie wird hier eingetragen, sobald das Image feststeht.
- Ad-hoc signiert: macOS blockiert den ersten Start. macOS 14: Rechtsklick auf
  die App, „Öffnen“. Ab macOS 15: Systemeinstellungen > Datenschutz &
  Sicherheit > „Dennoch öffnen“ (README, Abschnitt „Install the v0.1 disk
  image“).
- Nach jedem Update ist die Freigabe „Bedienungshilfen“ neu zu erteilen.

## Was die App ist

- Lokaler Menüleistenmonitor für KI-Coding-Sessions mit einem Panel aus
  Statuspunkten, einer Detailkarte pro Session und dem Session Board
  (README "Current capabilities"). Das Session Deck ist nicht enthalten; der
  Owner hat es am 2026-10-23 gestrichen (Commit `efe5d1b`).
- Zustände: arbeitet, wartet auf Eingabe, fertig, inaktiv, Fehler, unsicher
  (stale) und geschlossen; eine fertige Session mit laufender Hintergrundarbeit
  zeigt "Hintergrundarbeit" (ADR-018, ADR-022).
- Globaler Hotkey `⌥⌘M` für das Panel (README).
- Optionaler Start bei der Anmeldung über `SMAppService.mainApp`
  (`Sources/AppKitUI/SMAppServiceLoginItem.swift`).
- Optionaler Fenstersprung zu Cursor und Terminal, nur bei eindeutiger, frischer
  und verifizierter Zuordnung; braucht die Freigabe "Bedienungshilfen". Die reale
  Host-Matrix ist offen ([known-limitations.md](known-limitations.md)).
- Öffentliche Accessibility-APIs; keine privaten Apple-Symbole (Privatsymbol-Sweep,
  [release-checklist.md](release-checklist.md)).

## Unterstützte Tools

Aus dem Produktkatalog (`Sources/DomainCore/ProviderIdentity.swift`) und dem
Installer (`ProviderIntegrationManager`, `SettingsModel.removalProviderIDs`).
"Eingerichtet" heißt: AISM kann die Integration automatisch und
eigentumssicher einrichten. Es heißt nicht, dass der Client live abgenommen ist.

| Tool | Von AISM eingerichtet | Live-Abnahme laut Repository |
|---|---|---|
| Claude Code | Hooks | lokale Quelle auf dem Referenz-Mac beobachtet; volle Livematrix offen ([provider-acceptance-2026-08-16.md](provider-acceptance-2026-08-16.md)) |
| Codex | Hooks und OTel | zweimal nativ-headless bestanden am 2026-09-21 (codex-headless-closure-2026-09-21.md); interaktiver Betrieb und Hook-Zustellung offen |
| Gemini CLI | Hooks | Client auf dem Referenz-Mac nicht installiert, nicht abgenommen |
| Grok | Hooks | Teilpfad bestanden am 2026-09-14 (grok-terminal-closure-2026-09-14.md); natürliche Hook-Events unbestätigt ([known-limitations.md](known-limitations.md)) |
| Kimi Code | Hooks | nur strukturelle Pfadevidenz |
| Qwen Code | Hooks | fokussierter Lauf bestanden, volle Matrix offen |
| OpenCode | Plugin | fokussierte Evidenz, nicht für jeden Übergang zertifiziert ([known-limitations.md](known-limitations.md)) |
| MiMo Code | Plugin | reale Turn-Abnahme steht aus ([provider-integrations.md](../guides/provider-integrations.md)) |
| Muse Code | Hooks, nur wenn `muse` installiert ist | mit keinem echten Client abgenommen ([provider-integrations.md](../guides/provider-integrations.md)) |
| Cursor | Hooks, nur wenn `~/.cursor` existiert | mit keinem echten Client abgenommen; Freigabewarten und Cloud-Agents nicht erfasst ([provider-integrations.md](../guides/provider-integrations.md)) |
| Antigravity | Hooks, nur wenn ein Antigravity-Verzeichnis unter `~/.gemini` existiert | mit keinem echten Client abgenommen ([provider-integrations.md](../guides/provider-integrations.md)) |
| Cline | Hooks (`~/.cline/hooks/`) | Adapter vorhanden, mit keinem echten Client abgenommen ([provider-integrations.md](../guides/provider-integrations.md)) |
| Droid | Hooks (`~/.factory/settings.json`) | Adapter vorhanden, mit keinem echten Client abgenommen ([provider-integrations.md](../guides/provider-integrations.md)) |
| Mistral Vibe | Hooks (`~/.vibe/config.toml`) | Adapter vorhanden, mit keinem echten Client abgenommen ([provider-integrations.md](../guides/provider-integrations.md)) |

Weitere Clients (Kilo Code, Llama) sind nur als Adapter deklariert und nutzen
die Relay-/Emit-Grenze (`aism relay --provider <id>` oder `aism emit`); es gibt
keinen Installer und keine Live-Abnahme. DeepSeek und GLM sind inerte
Katalogeinträge (Modellidentitäten, kein belegter Client).

## Anmeldung bei Anbietern

Jedes „Anmelden“ in den Einstellungen führt in einen offiziellen Weg, zuerst
über den Browser (Commit `9cf2cea`, ADR-021 Ergänzungen 2026-10-24 und
2026-11-25, [provider-integrations.md](../guides/provider-integrations.md)):

- OpenRouter: OAuth PKCE im Browser, Rückruf nur auf 127.0.0.1; live geprüft
  am 2026-10-21.
- Claude, Codex, Grok, Xiaomi MiMo: die eigene CLI-Anmeldung im Hintergrund,
  die den Browser öffnet.
- Qwen, Kimi, Kilo Code, Mistral, Meta Muse, Antigravity (`agy acp --login`),
  OpenCode (`opencode auth login`): ein Terminal-Fenster mit der Anmeldung der
  jeweiligen CLI (für direkte Unterbefehle startet AISM den Befehl im neuen
  Terminal-Fenster automatisch).
- DeepSeek: die Schlüsselseite im Browser plus Einfügefeld; Z.ai: eine
  Anleitung, weil keine direkte Schlüsselseite belegt ist.

Außer OpenRouter ist kein Weg live bis zum Ende geprüft
([known-limitations.md](known-limitations.md)). Schlüssel liegen ausschließlich
im macOS-Schlüsselbund.

## Nutzungslimits

- Die Hoverkarte zeigt frische, vom Anbieter gemeldete Abo-Fenster (Claude Code
  über die offizielle Statuszeile, Codex aus den eigenen Rollouts), sonst die
  Token der Session. Es gibt keine Preise und keinen Netzzugriff in der Karte.
- Die Übersicht der Anbieterkonten (Tacho-Symbol im Panel) zeigt das zuletzt
  gemeldete Limit mit seinem Alter und nennt ausdrücklich, wenn ein Anbieter
  kein Kontingent bereitstellt (ADR-021):
  - **OpenCode Go:** Mit hinterlegtem Go-API-Schlüssel fragt AISM
    `GET https://opencode.ai/inference/go/v1/usage` ab (5-Stunden-, Wochen- und
    Monatslimit); ohne Schlüssel sendet AISM null Anfragen.
  - **Meta Muse:** Meldet `muse usage --json` ausdrücklich `no_allowance`, zeigt
    AISM dies klar als fehlendes Abo-Kontingent an.
  - **Grok Build:** Keine offizielle CLI-Kontingentquelle; AISM ruft weder
    `grok usage` noch `grok leader` auf und zeigt lokale Session-Fakten sowie
    optional das Team-Management-Guthaben.

## Datenschutz und Netz

- Keine Telemetrie, kein AISM-Konto, kein Cloud-Dienst; Prompts und Antworten
  werden nicht gespeichert (AGENTS.md Kernregeln 1 und 2, technische
  Datenschutzinformation in der App).
- Ausgehende Netzverbindungen von AISM selbst gibt es nur in den explizit
  erlaubten, opt-in ausgelösten Fällen nach ADR-021
  (`Sources/AccountKit/AccountBalanceClient.swift`) und ADR-027
  (`Sources/UpdateCheckKit/UpdateCheckClient.swift`):
  1. Dokumentierter Kontingent- oder Organisationsabruf bei OpenRouter,
     DeepSeek, Kimi und OpenCode Go (exakter Pfad `/inference/go/v1/usage`,
     Weiterleitungen abgelehnt) sowie, nur mit hinterlegtem Admin- oder
     Management-Schlüssel, bei Anthropic, OpenAI, OpenRouter, xAI und Cursor.
     Diese Abrufe laufen nur mit einem vom Nutzer im macOS-Schlüsselbund
     hinterlegten Schlüssel und nur, solange die Nutzungslimits oder die
     Anbieter-Einstellungen geöffnet sind.
  2. Einmaliger OAuth-PKCE-Schlüsseltausch bei OpenRouter
     (`POST https://openrouter.ai/api/v1/auth/keys`), wenn der Nutzer in den
     Einstellungen aktiv „Im Browser bei OpenRouter anmelden“ auslöst.
  3. Ausschließlich manuell ausgelöste Update-Prüfung gegen
     `https://aisessionmonitor.yannik-h-huber.de/latest.json` (ADR-027): ephemere
     HTTPS-Sitzung ohne Cookies, Cache, Weiterleitungen sowie ohne Versions-,
     OS- oder Sprachkennungen, Ed25519-signaturgeprüft, ohne Hintergrund-Polling.
  Die übrigen Anmeldungen laufen im Browser des Nutzers oder im eigenen Programm
  des Anbieters; die Limits von Claude Code und Codex fragen diese Programme
  mit ihrer eigenen Anmeldung ab.
- Lokale Sessiondatenlöschung in den Einstellungen; Ablauf der Installation,
  des Updates und der Deinstallation in
  [install-update-uninstall.md](install-update-uninstall.md).

## Nicht enthalten oder offen

- Kein Developer-ID-signiertes und notarisiertes Artefakt, nur ad-hoc; kein
  eingebauter Updater, kein Hosting.
- Kein Session Deck (kein Starten oder Fortsetzen von Sessions aus AISM).
- Kein Intel-Image im Standard; universell nur auf Anfrage und ungeprüft.
- Frischer Mac nur in der Sandbox belegt
  ([fresh-mac-check-2026-10-24.md](fresh-mac-check-2026-10-24.md)); der Lauf
  in einem neuen macOS-Benutzerkonto steht aus.
- Keine abgeschlossene reale Provider- und Host-Matrix (siehe oben und
  [known-limitations.md](known-limitations.md)).
- Impressum, Datenschutzerklärung und Lizenzfreigabe stehen offen beim
  Betreiber (legal-approvals.md); der Support-Kontakt
  ist seit 2026-11-03 eingerichtet.
