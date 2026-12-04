# Session-Abschluss 2026-08-28: OpenCode-Kette, Anbieterkatalog, Erkennung, Hover

Umfang dieser Session auf `feat/opencode-plugin-installer`, gemergt nach `main`.
Alle Commits: Build ohne Warnungen, volle Testsuite grün (1854 Tests),
verifizierte App-Bundles in `dist/` und `/Applications`.

## OpenCode sichtbar machen (Voraussetzung: Quellrevision ab OC4)

- Der Defekt war nicht der Code, sondern die Maschine: die installierte App
  vom 21.08. kannte OpenCode nicht. Neubau über
  `scripts/rebuild-and-relaunch-app.sh`, Launch-Reconcile installiert die
  verwaltete Plugin-Datei, `/Applications` wird je Stand synchronisiert und
  mit `verify-installed-build.sh` gegen das Build-Manifest geprüft.

## Chat-Titel und Projektname für OpenCode

- `OpenCodeSessionLabelReader` (SessionSourceKit): liest schreibgeschützt die
  Spalte `session.title` aus `~/.local/share/opencode/opencode.db`
  (SQLite-Systembibliothek, Primary-Key-Lookup mit `LIMIT 1`,
  Sanitizer-Grenze 80 UTF-16-Einheiten, fail-closed zu „kein Titel").
  Nachrichten-, Part- und Historientabellen werden nie geöffnet; gleiche
  Vertrauensstufe wie Groks `generated_title`. Verdrahtet in
  `SessionLabelResolver` (Case `opencode`).
- Plugin v4: `session.status` und `session.idle` tragen laut SDK-Typ nur die
  Session-ID. Das Plugin merkt sich das letzte `info.directory` je Session
  und reitet es auf jedem späteren Lifecycle-Send — derselbe Mechanismus wie
  beim Modellfeld. Ein verpasster `session.created` führt nicht mehr zur
  rohen `ses_…`-Kennung als Projektname.

## Anbieterkatalog: acht ehrliche Statuszeilen

- Neu: `cline`, `roo-code`, `kilo-code`, `aider`, `goose`, `crush`, `amp`,
  `droid` — ohne Installer, lokale Quelle `declared`, Anbindung nur über die
  explizite `aism emit`-Adaptergrenze, inklusive Aliase (`claude-dev`,
  `roo code`, `sourcegraph`, `factory`, …).
- Verträge recherchiert und dokumentiert: Goose (Open-Plugins-Hooks,
  `~/.agents/plugins/<name>/hooks/hooks.json`) und Droid
  (`~/.factory/settings.json`, Claude-kompatible Ereignisse) haben
  Lifecycle-Hook-Verträge; deren Installer sind der nächste Ausbauschritt
  und brauchen eine reale Client-Abnahme. Cline, Roo, Kilo, Aider, Crush und
  Amp haben aktuell keinen beobachtbaren Vertrag — Sessions ohne Vertrag zu
  zeigen wäre Raten und bleibt gesperrt.

## Automatische Client-Erkennung

- `ProviderVersionDetector.isClientDetected`: CLI-Binaries (aider, goose,
  crush, amp, droid), Editor-Extension-Verzeichnisse (cline, roo-code,
  kilo-code in VS Code, Cursor, Windsurf) und Config-Home-Signale, die die
  Installer-Gates spiegeln (u. a. `~/.gemini/settings.json`,
  `~/.factory/settings.json`).
- Live-Audit-Korrektur: gemini-cli war konfiguriert, wurde aber ohne
  auffindbares Binary als abwesend gemeldet; Config-Home-Signale schließen
  diese Klasse falsch-negativ. `aism providers` führt die Spalte
  `detected`, `tracking status --json` das Feld `clientDetected`.

## Hover-Defekt behoben

- Chip-Hover lebte bisher ausschließlich von `mouseEntered`/`mouseExited`.
  Wurde eine Tracking-View neu erzeugt (Zeilenänderung) oder das Panel
  ausgeblendet, gingen Übergänge verloren — Hover blieb tot bis zum
  Neustart. `TrackingView.syncHoverState()` leitet den Zustand jetzt bei
  jedem Layout- und Update-Ereignis aus der echten Mausposition ab
  (übergangsgesichert) und heilt sich selbst. Restrisiken und die
  Abnahme-Matrix stehen in „Restarbeiten" unten.

## Tests und Doku

- Neue Tests: OpenCode-Label-Reader (echte SQLite-Datenbank im Temp-Verzeichnis),
  Katalog-Fähigkeiten und Aliase, Erkennung (Extension-Wurzeln,
  Config-Homes, Grenzfälle), `clientDetected` im CLI-End-to-End,
  Plugin-Inhalt v4.
- Aktualisiert: `docs/guides/provider-integrations.md` (Matrix, Spalten,
  Vertragssquellen, Titel-Pfad), Commit-Historie folgt Conventional Commits.

## Restarbeiten

1. Goose- und Droid-Installer (Vertrag dokumentiert, Real-Abnahme nötig).
2. `clientDetected` in der Einstellungs-UI sichtbar machen.
3. Erkennung optional gegen Falsch-Positive schärfen (Config-Homes überleben
   Deinstallationen; Signal „Dateialter" als Option).
4. Hover 100 %: Die Selbstheilung ist implementiert; die verbleibenden
   Fälle (Display-Wake, Spaces während Hover, Sperre) brauchen die reale
   Host-Matrix-Abnahme — bewusstes R5-Restgate, kein Schreibtisch-Nachweis.
5. OpenCode-Roster aus der lokalen Datenbank (Sessions vor App-Start) als
   mögliche spätere `localSource`-Stufe.
