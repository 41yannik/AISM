# Provider-Integrationen

## Grundsatz

AISessionMonitor fragt weder Modellkonten noch bestehende Cloud-Chats ab. Anbieter-APIs erzeugen Antworten, kennen aber nicht zuverlässig den lokalen Zustand eines konkreten Agent-Fensters. Der Monitor übernimmt deshalb ausschließlich inhaltsfreie Lifecycle-Ereignisse des lokalen Clients:

```text
lokaler Agent-Client -> Hook oder Adapter -> aism relay/emit
                     -> Unix-Socket -> Reducer -> Menüleiste/Panel
```

Prompt, Antwort, Toolargumente und Transcriptpfade werden an der Relay-Grenze verworfen. Unterstützte IDs und Abdeckungsstufen zeigt:

```bash
aism providers
```

## Kanäle

`aism providers` listet pro Provider ehrlich die implementierten Kanäle (tab-getrennt nach Coverage):

| Spalte | Bedeutung |
|---|---|
| installer (`yes`/`no`) | Auto-Installer in InstallerKit vorhanden |
| source (`none`/`declared`/`paths`/`verified`) | Tiefe der lokalen Sessionquelle (Deklaration; Reader folgen separat) |
| relay-flag (`yes`/`no`) | Standard-Relay braucht `--provider <id>` |
| detected (`yes`/`no`) | Client auf dieser Maschine erkannt (CLI-Executable oder Editor-Extension-Verzeichnis), ohne ihn zu starten |

Die Werte spiegeln den Ist-Stand im Katalog (`ProviderChannels`), nicht die
angestrebte Roadmap. `aism tracking status --json` ergänzt pro Provider die
live gescannte `localSource`-Zeile und additive kanalgenaue Gesundheit unter
`channelHealth`. Für Codex sind das `hooks`, `otel`, `controlledRuntime`,
`localRecovery` und `processLiveness`, jeweils mit Zustand, Grund, letzter
Beobachtung und Evidenzanzahl.

## Abdeckungsmatrix

| ID | Client / Hersteller | Automatisch ableitbarer Status | Integrationsweg |
|---|---|---|---|
| `claude-code` | Claude Code / Anthropic | vollständiger Lifecycle; Abo-Fenster über die Status-Line | integrierter Hook-Installer; `statusLine` → `aism statusline` (fremde Status-Line wird umschlossen) |
| `codex` | Codex / OpenAI | Lifecycle, Freigabe, Frage, Fehler, Ende und Recovery | automatisch verwaltete native Hooks; kontrollierter App Server; lokales OTLP; Rollout-/Prozess-Recovery |
| `gemini-cli` | Gemini CLI / Google | Agentstart und Agentende, beobachtet als `BeforeAgent` und `AfterAgent` und auf Prompt und Stop abgebildet. `SessionStart` und `SessionEnd` sind installiert und wurden nie beobachtet; Beginn und Ende der ganzen Sitzung bleiben abgeleitet. Meldungen laufen über `Notification`. | automatisch verwaltete Client-Hooks + OTel |
| `grok` | Grok / xAI | Claude-kompatible Lifecycle-Hooks | automatisch verwaltete Hooks in `~/.grok/hooks/aism-session-monitor.json` (`relay --provider grok`); future copies live in `~/.grok/aism-hook-backups` outside autoload; historical adjacent copies are not auto-moved |
| `kimi-code` | Kimi Code / Moonshot AI | vollständiger Lifecycle einschließlich Permission/Interrupt | automatisch verwaltete TOML-Hooks; optional kontrolliertes ACP |
| `qwen-code` | Qwen Code / Alibaba | vollständiger Lifecycle; strukturierter Modellkandidat auf `SessionStart` und als zweite Quelle das Top-Level-Feld `model` des neuesten Assistant-Records im Transkript (pro Turn) | automatisch verwaltete Hooks in `~/.qwen/settings.json` (`relay --provider qwen-code`); `disableAllHooks` wird respektiert und nie überschrieben; `PreToolUse` und `MessageDisplay` werden nie geschrieben; lokale Turn-Phase aus `~/.qwen/projects/<slug>/chats/<id>.jsonl` |
| `opencode` | OpenCode / SST | Lifecycle über den Plugin-Event-Bus; structured model candidate on `SessionStart`, `UserPromptSubmit` and `Stop`; Chat-Titel aus der lokalen Session-Datenbank (`~/.local/share/opencode/opencode.db`, Spalte `session.title`) | automatisch verwaltete Plugin-Datei `~/.config/opencode/plugins/aism-session-monitor.js` (AISM-eigene Datei, `relay --provider opencode` über stdin); fremde Plugin-Dateien am verwalteten Pfad werden als `configurationConflict` gemeldet und nie überschrieben oder gelöscht |
| `mimo-code` | MiMo Code / Xiaomi | wie OpenCode: derselbe Plugin-Vertrag (MiMo Code ist ein OpenCode-Fork; Hooknamen am Binary 0.1.15 am 2026-10-01 geprüft); das Modellfeld bleibt bis zur Live-Abnahme geschlossen (`mimo-*` wird in anderen Clients als Xiaomi erkannt); Chat-Titel aus `~/.local/share/mimocode/mimocode.db`, Spalte `session.title`. Reale Turn-Abnahme steht aus | automatisch verwaltete Plugin-Datei `~/.config/mimocode/plugins/aism-session-monitor.js` (`relay --provider mimo-code`), nur wenn `~/.config/mimocode` bereits existiert, auch bei expliziter Installation |
| `cline` | Cline / Cline Bot Inc. | Start, Prompt, Abschluss und Abbruch über ausführbare Hook-Skripte (`TaskStart`, `UserPromptSubmit`, `TaskComplete`, `TaskCancel`) | automatisch verwaltete Hook-Skripte (`0700`) in `~/.cline/hooks/` mit Backups außerhalb des Autoload-Ordners (`~/.cline/aism-hook-backups`); verwirft Inhalte, begrenzt stdin auf 64 KB und Relay-Laufzeit auf 5 s (`adapterAvailable`, Live-Abnahme offen) |
| `kilo-code` | Kilo Code | kein beobachteter Hookvertrag | Deklarierter Katalogeintrag; Status ausschließlich über `aism emit`, Client wird automatisch erkannt |
| `droid` | Droid / Factory | Claude-kompatible Lifecycle-Hooks (`SessionStart`, `UserPromptSubmit`, `PermissionRequest`, `PostToolUse`, `Stop`, `SessionEnd`) | automatisch verwaltete Hooks in `~/.factory/settings.json` (`relay --provider droid`, `disableAllHooks` wird respektiert; `adapterAvailable`, Live-Abnahme offen) |
| `deepseek` | DeepSeek | kein eigenständig beobachteter Client | Legacy-Katalogeintrag ohne Installer/Reader; DeepSeek ist für neue Pfade nur eine Modellidentität innerhalb eines belegten Host-Clients |
| `glm` | GLM / Zhipu AI | kein eigenständig beobachteter Client | Legacy-Katalogeintrag ohne Installer/Reader; GLM ist für neue Pfade nur eine Modellidentität innerhalb eines belegten Host-Clients |
| `mistral-vibe` | Vibe / Mistral AI | verlässliches Turn-Ende über `post_agent` | automatisch verwalteter `[[hooks]]`-Block (`event = "post_agent"`) in `~/.vibe/config.toml` (`relay --provider mistral-vibe`, fail-closed bei fremden Hook-Einträgen); übrige Zustände via `emit` |
| `llama` | Llama / Meta | kein universeller lokaler Agent-Lifecycle | expliziter Hostadapter via `emit` |
| `muse-code` | Muse Code / Meta | Claude-kompatible Lifecycle-Hooks: Start, Prompt, Freigabe, Werkzeugende, Stop, Fehler, Ende; Modellfeld auf `SessionStart`, `UserPromptSubmit` und `Stop` (`muse-*`); lokale Roster-Präsenz über `muse sessions --json` (`indeterminate`) | automatisch verwaltete Hooks in `~/.config/muse/settings.json` (`relay --provider muse-code`, `timeout 5`, `schema_version` 1 wird nie verändert); nur wenn `muse` installiert ist. Kontingent über `muse usage --json` (fällt sonst auf `/usage`-Hinweis zurück). Adapter vorhanden, mit keinem echten Client abgenommen (`adapterAvailable`) |
| `cursor` | Cursor / Anysphere | lokale IDE-Sitzungen über `~/.cursor/hooks.json` (`sessionStart`, `beforeSubmitPrompt`, `stop`, `sessionEnd`); Freigabewarten wird nicht beobachtet, Cloud-Agents werden nicht erfasst | automatisch verwaltete Hooks in `~/.cursor/hooks.json` (`relay --provider cursor`); nur wenn `.cursor` existiert, das Verzeichnis wird nie angelegt. Kontingent: keine Quelle (`UsageAccountCatalog.unsupported`). Adapter vorhanden, mit keinem echten Client abgenommen (`adapterAvailable`) |
| `antigravity` | Antigravity / Google | lokale Sitzungen über `~/.gemini/config/hooks.json` sowie strukturelle `brain/<id>/.system_generated/logs/transcript.jsonl`-Metadaten (inklusive exakter Subagent-Verknüpfung über `invoke_subagent`/`send_message`, ohne Textfelder); `PreInvocation` ist die Arbeitskante, `Stop` zählt mit `fullyIdle: true` (`model_stop` beendet den Turn, `error` meldet `StopFailure`), während `fullyIdle: false` bei `error` oder `terminal_custom_hook` auf `StatusUnknown` abbildet. `ask_permission` wartet auf eine Freigabe, `ask_question` auf eine Antwort | automatisch verwaltete Hooks in `~/.gemini/config/hooks.json` (`relay --provider antigravity --hook-event <Event>`, Marker `aism-session-monitor`) sowie `statusLine`-Bridge in `~/.gemini/antigravity-cli/settings.json` (`stack_with_default: true`, fremdes Kommando wird über `--wrap` erhalten, Kontingentdatei `~/.config/ai-session-monitor/quota/antigravity.json` mit `0600`). Anmeldung über `agy acp --login`. Adapter und Installer vorhanden, mit keinem echten Client abgenommen (`adapterAvailable`) |

Die App verwaltet ausschließlich eindeutig mit `aism-session-monitor`
beziehungsweise einem AISM-Block markierte Einträge. Fremde Hooks bleiben
erhalten; ein fremder Codex-OTel-Exporter wird als `blocked` gemeldet und nie
überschrieben. Dieser Konflikt blockiert die unabhängige Installation der
Codex-Hooks nicht. Änderungen sind atomisch, die Providerverzeichnisse bleiben
`0700`, Dateien und Backups `0600`, und jeder Eingriff erhält einen
strukturellen Audit-Eintrag. Für Codex prüft jeder Abgleich `~/.codex`,
`config.toml` und `hooks.json` auch ohne Schreibvorgang, denn dort liegen
das OTLP-Token und die Relay-Befehlszeile: Ein zu offener Modus wird auf die
Eigentümerbits verengt, und der Abgleich meldet das als `configured`. Ein
Symlink zählt über seine Zieldatei; deren Verzeichnis gehört dem Nutzer und
bleibt unverändert, denn der Modus `0600` der Datei schützt das Token auch
dort. Eine reine Modusreparatur verbraucht kein Budget der automatischen
Schreibbremse, damit ein Werkzeug, das die Modi bei jedem Abgleich wieder
öffnet, keine Hook-Reparatur aussperrt. Jeder Schreibvorgang des
Integrationsmanagers, `config.toml` und `hooks.json` eingeschlossen, legt die
neue Datei vor dem ersten Byte mit `0600` an und ersetzt sie mit einem
`rename`; einen Symlink schreibt er bis zur Zieldatei durch, der Link bleibt
also erhalten. Einen Link ohne Ziel oder auf eine Datei, die nicht dem Nutzer
gehört, schreibt er nicht, und der betroffene Kanal meldet `blocked` mit Grund
`unsafePermissions`. Claudes `settings.json` und die OpenCode-Plugin-Datei
schreiben ihre Installer weiter mit dem Foundation-Schreibweg, der einen Link
durch eine Datei ersetzt und den Modus erst danach verengt. Liegt die
Zieldatei von `config.toml` in einem Git-verwalteten Dotfile-Repository,
ändern Start und Beenden des Empfängers dort das Token in einer versionierten
Datei; wer diese Datei committet oder pusht, veröffentlicht ein Token, das
gilt, solange der Empfänger läuft. Bricht der Prozess zwischen Anlegen und
`rename` ab, bleibt eine Temp-Datei `.<Name>.<UUID>` mit Modus `0600` neben
dem Ziel liegen. Gehört ein Objekt
einem anderen Nutzer, ist es kein reguläres Objekt der erwarteten Art oder
scheitert `chmod`, meldet Codex `degraded` mit Grund `unsafePermissions`. Der
Status liest nur und meldet einen zu offenen Modus bis zum nächsten Abgleich. Unbekannte Schemas oder unlesbare Dateien werden
nicht in einer Reparaturschleife überschrieben.

Für JSON-Hooks gilt eine gemeinsame Strukturprüfung in Status, Installation,
Reparatur und Deinstallation. Ein fremder Hook bleibt erhalten, wenn er als
`type: "command"` mit nichtleerem `command` strukturell lesbar ist. Fehlender
oder unbekannter `type`, fehlender Befehl, falsche Arrays und ungültige
Argumentlisten werden als `malformedConfiguration` gemeldet; kein Pfad schreibt
eine solche Datei zurück. I/O- und JSON-Lesefehler bleiben davon als
`unreadableConfiguration` unterscheidbar.

## Relay-Vertrag

Clients, deren Hook-JSON mindestens `session_id`, `cwd` und `hook_event_name` enthält, können ihre Standardeingabe direkt weiterreichen. Für Groks nativen Vertrag akzeptiert der Mapper gezielt die offiziellen Aliase `sessionId`, `hookEventName` und `workspaceRoot`:

```bash
/Applications/AISessionMonitor.app/Contents/MacOS/AISessionMonitor relay \
  --provider kimi-code
```

Akzeptierte kanonische Ereignisse sind `SessionStart`, `UserPromptSubmit`,
`Notification`, `PermissionRequest`, `PermissionResult`, `Stop`,
`StopFailure`, `Interrupt`, `CwdChanged` und `SessionEnd`. Zusätzlich werden
`BeforeAgent`/`AfterAgent` für Gemini sowie `post_agent` für Mistral
normalisiert.

Antigravity liest eine Antwort des Hook-Handlers auf stdout. Der Relay
antwortet nur auf die im Hook-Befehl deklarierten Ereignisse `PreToolUse` und
`Stop` mit `{"decision":"allow"}`, auf jedes andere Ereignis mit `{}`, auch
wenn der Payload nicht lesbar ist. Laut Vertrag (antigravity.google/docs/hooks,
abgerufen 2026-11-09) lässt `allow` bei `PreToolUse` den Aufruf weiterlaufen
und gibt die Entscheidung an den nächsten Hook und die Standardrichtlinie ab;
nur `auto_approve` würde eine Rückfrage überspringen, und AISM sendet es nie.
Bei `Stop` beendet jeder Wert außer `continue` den Turn normal. Namen, die
Antigravity nicht definiert (`StopFailure`, `PermissionRequest`), bekommen
keine Entscheidung, weil ein `allow` dort in anderen Hook-Verträgen eine
Freigabe erteilt. Ein Hook ohne `--hook-event` bekommt `{}`; der Ereignisname
im Payload entscheidet nicht. Andere Provider bekommen keine Ausgabe.

Codex nutzt den nativen `~/.codex/hooks.json`-Vertrag. AISM besitzt dort nur
Command-Handler mit `name: "aism-session-monitor"` und verwaltet
`SessionStart`, `UserPromptSubmit`, `PermissionRequest`, `PostToolUse`,
`Interrupt`, `Stop` und `SessionEnd`. Codex kennt kein `PostToolUseFailure`
(Eventliste von Codex CLI 0.159.2, geprüft 2026-10-01); ein von älteren Builds
dort eingetragener AISM-Handler wird bei der nächsten Reparatur entfernt,
fremde Handler bleiben. `Interrupt` liefert das exakte Ende eines
unterbrochenen Turns. Geänderte Hooks muss der Nutzer in Codex einmal als
vertrauenswürdig bestätigen; AISM trifft diese Entscheidung nicht selbst.
Der installierte Aufruf endet auf
`relay --provider codex --codex-hook-response`; dieser Modus antwortet nach
jedem begrenzten, nicht blockierenden Verarbeitungsversuch exakt mit `{}\n`.
Der normale Relay-Modus bleibt still. Freitext aus `Notification`, Prompt,
Antwort, Werkzeugargumenten oder Transcriptpfaden wird nicht übernommen.

Structured model identity is accepted from Qwen `SessionStart.model`, from the
top-level `model` field of the newest assistant record in the Qwen chat
transcript, and from OpenCode `SessionStart`, `UserPromptSubmit` and `Stop`.
The transcript reader reads only that field (never message parts), bounds and
normalizes it like the relay, and drops rejected values. OpenCode may attach its
model after session creation, so its first working event must also carry it.
The relay bounds and normalizes the model token, retaining only vendor/model
identity; other provider/event combinations cannot inject it. Fresh exact
evidence is required, and a conflict degrades to unknown. A newer exact
identity from the same sensor replaces the older one (a `/model` switch);
exact identities from different sensors that disagree (hook versus
transcript) stay a sticky conflict. A transcript identity counts only when a
scan reads its assistant record within `authoritativeFreshness` (10 s) of that
record's timestamp, so a record found at app start is ignored until the next
answer; each newer assistant record is sent again, which lets the transcript
take the fact back after a hook confirmed it. The row and hover card show an accepted
identity beside the client ("Qwen Code · DeepSeek V4 Pro"); the client name
itself never changes. The
[September 14 live acceptance](../release/readiness-2026-09-05/provider-acceptance-2026-09-14.md)
observed Qwen, GLM and DeepSeek identities through those two clients. It also
records failed inference and lifecycle cases; model recognition alone does
not establish full client acceptance.

Die Installation läuft nur bei erkanntem Codex. `[features] hooks = false`,
unlesbare Konfiguration und verwaltete Einschränkungen werden angezeigt und
nicht überschrieben. Da Codex geänderte Hookdefinitionen zur Vertrauensprüfung
vorlegen kann, bedeutet `configuredUnverified` nur „korrekt konfiguriert“.
Erst tatsächlich im V3-Ledger beobachtete Hook-Evidenz setzt den Kanal auf
`observed`; AISM manipuliert keine Vertrauensentscheidung.

Die Binärerkennung berücksichtigt die eingeschränkte Finder-/Login-Item-
Umgebung. Sie sucht Codex auch in bekannten lokalen Installationsverzeichnissen
und startet `--version` mit einem deduplizierten Runtime-`PATH`, damit
npm-Wrapper über `#!/usr/bin/env node` funktionieren. Nur Exitcode 0 und eine
kurze, gültige stdout-Zeile gelten als Version; stderr ist kein Erkennungswert.

## Lokale Nutzungs- und Abo-Erkennung

Die Nutzungsanzeige ist kein Netz- oder Credentialkanal. Sie erscheint nur in
der kompakten Session-Hoverkarte und übernimmt ausschließlich lokal vorhandene,
strukturelle Providerwerte:

| Provider | Exakte lokale Grundlage | Darstellung |
|---|---|---|
| Claude Code | `message.usage` je Assistant-Zeile, ab Beobachtungsstart; `rate_limits.five_hour`/`.seven_day` aus der Status-Line via `~/.config/ai-session-monitor/quota/claude-code.json` | Session-Tokens; im Abo beide gemeldeten Fenster als „% übrig“ mit Balken |
| Codex | kumulative `token_count`-Summe; `rate_limits.primary` und `.secondary` | Tokens; im Abo alle frischen Fenster als „% übrig“ mit Balken (keine Preise) |
| Grok | neuester `turn_completed`-Eintrag in `updates.jsonl` einer laufenden Session: Session-Gesamtsumme (inklusive übernommenem Verlauf) und `costUsdTicks` (ADR-021, Zusatz 2026-10-02) | Session-Tokens; „Kosten (laut Grok)“ nur, wenn Grok einen endlichen, nicht negativen Wert mit vollständigen Summen meldet; nie ein Kontingent, kein „übrig“, kein Prozentwert |
| Kimi, Qwen und übrige | keine verifizierte lokale Konto-Usage-Struktur | keine Nutzungszahl |

Die Nutzungslimit-Übersicht im Panel (Tacho-Symbol `gauge.with.dots.needle.33percent`) und die Anmeldung
unter Einstellungen → Anbieter folgen [ADR-021](../architecture/adr-021-provider-accounts-and-quota-sources.md):

| Konto | Anmeldung | Quelle |
|---|---|---|
| Claude | `claude auth login`, Status über `claude auth status` | Claude Code selbst über die Steueranfrage `get_usage` (ADR-021, Ergänzung 2026-10-08); scheitert das, der Status-Line-Snapshot, nur wenn er nach der ersten `claude auth status`-Antwort dieses App-Laufs mit „angemeldet“ geschrieben wurde (ein neuer Plan, eine neue Methode oder eine Rückkehr aus „abgemeldet“ verschiebt diesen Zeitpunkt; ADR-021, Ergänzung 2026-10-20 §3). Meldet `get_usage` ausdrücklich `rate_limits_available: false` (JSON-Boolean), steht „Claude Code meldet für diese Anmeldung kein Abo-Limit.“ |
| Codex | `codex login`, Status über `codex login status`; der ChatGPT-Plan (Free, Plus, Pro, Team, Business, Enterprise, Edu) aus der jüngeren Quelle von `codex app-server` (`planType`) und dem letzten `rate_limits.plan_type` der Session-Logs, nur wenn jünger als `~/.codex/auth.json` (nur Änderungszeit) | Codex selbst über `codex app-server` (`account/rateLimits/read`, eigene Codex-Anmeldung, 5 s Antwortfrist, danach endet die ganze Prozessgruppe in höchstens etwa 3 s, höchstens ein Versuch pro Minute außer beim Aktualisieren, nur beim Öffnen der Übersicht oder Einstellungen und beim Aktualisieren; ADR-021, Ergänzung 2026-10-07); scheitert das, `rate_limits` der laufenden Session, sonst der letzte `rate_limits`-Eintrag aus Codex' eigenen Session-Logs (`CodexQuotaFile`: die 30 zuletzt geänderten Rollouts der neuesten 14 Tagesordner, je die letzten 256 KB, nur Zahlen); beide Rückfallquellen zählen nur, wenn jünger als die letzte Änderung von `~/.codex/auth.json` (ADR-021, Ergänzung 2026-10-20 §3, [Codex quota after a sign-in change](#codex-quota-after-a-sign-in-change)) |
| Grok | `grok login --oauth`, Status über die Anmeldedatei `~/.grok/auth.json` (nur Existenz) | keine offizielle CLI-Kontingentquelle (`grok 1.0.92`: `grok usage --json` lehnt Plan-Kontingente ab und verweist auf `/usage` in Grok, `grok leader list` hat keinen Hintergrunddienst; AISM ruft weder `grok usage` noch `grok leader` auf); die Übersicht zeigt Grok-eigene lokale Werte: Session-Gesamtsumme, „Kosten (laut Grok)“ und „Rate-Limit: Erreicht“, solange der neueste `retry_state` einer laufenden Session als Rate-Limit fehlgeschlagen ist (Zusatz 2026-10-02), sowie optional Team-Prepaid-Guthaben über Management-Schlüssel + Team-ID |
| DeepSeek | API-Schlüssel im Schlüsselbund | `GET https://api.deepseek.com/user/balance` |
| Kimi | `kimi` im Terminal, dann `/login` (Kimi-Code-Anmeldung ohne Schlüssel), oder API-Schlüssel im Schlüsselbund | `GET https://api.moonshot.ai/v1/users/me/balance` |
| OpenRouter | API-Schlüssel im Schlüsselbund, eingetippt oder im Detaildialog über „Im Browser bei OpenRouter anmelden“ (OAuth PKCE: `https://openrouter.ai/auth` mit Rückruf an einen Listener nur auf `127.0.0.1`, eine Anfrage, höchstens 10 Minuten; den ausgegebenen Schlüssel liefert `POST https://openrouter.ai/api/v1/auth/keys`, AISM speichert ihn wie einen eingetippten) | `GET https://openrouter.ai/api/v1/key`; für einen per PKCE ausgegebenen Schlüssel live abgenommen am 2026-10-21 in der installierten App (die Zeile zeigte ein Restlimit oder Guthaben, das AISM nur aus einer Antwort mit `limit_remaining` anzeigt) |
| Qwen | `qwen` im Terminal, dann `/auth`, oder API-Schlüssel im Schlüsselbund; ohne Schlüssel nur die Existenz von `~/.qwen/oauth_creds.json` als „Alte Qwen-OAuth-Anmeldung erkannt“ (nicht angemeldet, nie geprüft, Datei nie gelesen; Qwen OAuth seit 2026-04-15 eingestellt, ADR-021, Ergänzung 2026-10-08 Qwen) | keine offizielle Quelle |
| Mistral | `vibe --setup` im Terminal, oder API-Schlüssel im Schlüsselbund (gespeichert, nicht gesendet) | keine offizielle Quelle |
| Xiaomi MiMo | `mimo providers login --provider xiaomi`, Status über `mimo providers whoami --pure` (nur „angemeldet“ oder „nicht angemeldet“, die ausgegebene Nutzer-ID wird verworfen) | keine dokumentierte Quelle |
| Z.ai (GLM) | API-Schlüssel im Schlüsselbund, wird gespeichert und nicht gesendet | keine dokumentierte Quelle |
| Kilo Code | `kilo` im Terminal, dann `/connect`; Status über die Anmeldedatei (nur Existenz). `kilo auth login` bleibt unverifiziert, weil die Live-Prüfung ohne installierte Kilo-CLI nicht laufen konnte | keine offizielle Quelle |
| Meta Muse | `muse login` im Terminal, Status über die Anmeldedatei `~/.config/muse/auth.json` (nur Existenz; `MUSE_AUTH_PATH` verschiebt die Datei und ist dann unerkannt) | `muse usage --json` (begrenzter lokaler Aufruf ohne Token-Auslesen, nur Zahlen; bei `schemaVersion == 1`, `allowance: null` und `reason: "no_allowance"` meldet AISM ausdrücklich, dass Muse für dieses Konto kein Abo-Kontingent meldet) |
| Antigravity | `agy acp --login` im Terminal, Status über `agy models`, Kontingent über `agy -p "/usage" --output-format json` (nur nach bestätigter Anmeldung) | Status-Line-Bridge (`~/.gemini/antigravity-cli/settings.json` schreibt Zahlen und Resetzeiten nach `~/.config/ai-session-monitor/quota/antigravity.json`, `0600`; kein Connect-RPC, kein Auslesen von OAuth-Tokens) |
| OpenCode | `opencode auth login` im Terminal, Status über `opencode auth list`; optional OpenCode-Go-API-Schlüssel im Schlüsselbund (`opencode#key`) | `GET https://opencode.ai/inference/go/v1/usage` (nur mit hinterlegtem Go-API-Schlüssel, exakter Pfad ohne Query/Fragment, Weiterleitungen abgelehnt, 5-Stunden-, Wochen- und Monatslimit; Live-Abnahme mit echtem Go-API-Schlüssel noch offen; ADR-021, Ergänzung 2026-11-25) |

Cursor ist seit 2026-11-21 (`f11a2cfd`) wieder ein Nutzungskonto:
`cursor-agent login`, `cursor-agent status` und optional Team Spend mit einem
Admin-Schlüssel (`api.cursor.com`, nur Enterprise; eine Antwort mit mehreren
Seiten gilt als Fehler, nie als Summe; Zeitraum ist der Abrechnungszyklus).
ADR-021-Ergänzung 2026-11-25. Antigravity wurde mit `agy acp --login` und der offiziellen
`statusLine`-Bridge wieder in `UsageAccountCatalog.all` aufgenommen.

Eine Anmeldung, die AISM nicht prüfen kann (`notCheckable`, etwa ein
Client, der sich nur in seiner TUI anmeldet), heißt in den Einstellungen
„Anmeldung nicht prüfbar“. Scheitert die Prüfung (`checkFailed`), steht dort
„Status nicht ermittelbar“. Die Einstellungen führen beide in der Gruppe
„Anmeldung unklar“, nie unter „Nicht angemeldet“. Die Nutzungslimit-Übersicht
zeigt für beide eine Karte ohne Werte mit dem Hinweis „Anmeldung nicht
prüfbar.“ oder „Anmeldung konnte nicht geprüft werden.“.

Optional und getrennt von der Anmeldung: ein Admin- oder Management-Schlüssel
der Organisation (ADR-021, Ergänzung 2026-10-08), im Detaildialog des Kontos
unter „Organisation“ hinterlegt, eigener Schlüsselbund-Eintrag `<id>#admin`.
Er ersetzt weder die Anmeldung noch das eigene Limit; die Übersicht zeigt
seine Zahl als „Organisation (API)“ unter den eigenen Werten.

| Konto | Organisationsquelle | Zahl |
|---|---|---|
| Claude | `GET https://api.anthropic.com/v1/organizations/cost_report` (Admin-Schlüssel als `x-api-key`) | API-Kosten der Organisation im laufenden Monat |
| Codex | `GET https://api.openai.com/v1/organization/costs` (Admin-Schlüssel) | API-Kosten der Organisation im laufenden Monat |
| OpenRouter | `GET https://openrouter.ai/api/v1/credits` (Management-Schlüssel) | gekauftes und genutztes Guthaben des Kontos |
| Grok | `GET https://management-api.x.ai/v1/billing/teams/<team>/prepaid/balance` (Management-Schlüssel plus Team-ID) | Prepaid-Guthaben des Teams |

Die Hintergrund-Anmeldungen (Claude, Codex, Grok, Xiaomi MiMo) startet AISM
seit 2026-10-01 an einem Pseudo-Terminal ohne Fenster, im Home-Verzeichnis
des Nutzers. Die CLI öffnet die Anmeldeseite des Anbieters im Browser und
speichert ihre eigenen Zugangsdaten; AISM verwirft die Ausgabe und beendet
den Prozess nach 10 Minuten oder beim Abbrechen. Qwen, Kimi, Mistral,
Meta Muse und Kilo Code melden sich im sichtbaren Terminal an (eigene TUI,
`vibe --setup` oder `muse login`); dafür öffnet AISM ein Terminal (ADR-021,
geänderte Entscheidung 1). „Abmelden“ gibt es nur für Claude, Codex, Grok und
Meta Muse, deren `--help` einen nicht interaktiven Logout-Befehl dokumentiert;
MiMo und Kilo haben keinen Abmelden-Knopf (ADR-021 Entscheidung 1,
„Abmelden (2026-10-02)“, für Muse ergänzt in Ergänzung 2026-10-20 §4).

Die Übersicht zeigt für ein angemeldetes Konto immer den zuletzt gemeldeten
Wert mit Balken und ab fünf Minuten Alter seinen Stand („Stand: heute
10:37“). Ab 15 Minuten Alter ist der Wert gedimmt, und die Karte sagt, wie er
wo der Anbieter erneut gefragt wird: „Aktualisieren“ in der Übersicht. Claude
fragt AISM über die Steueranfrage `get_usage` von Claude Code, Codex über
`codex app-server`; beide brauchen keine laufende Session (ADR-021, Änderungen
2026-10-07 und 2026-10-08). Solange die Übersicht offen ist, aktualisiert sie
sich alle 75 Sekunden selbst. Nach seiner Resetzeit zeigt ein Fenster einen leeren,
gedimmten Balken mit „Unbekannt“ und „Neues Fenster seit HH:MM, Stand folgt“,
nie den alten Wert und nie 100 %. Ein vollständig verbrauchtes Limit heißt
„0 % übrig“ mit leerem Balken (ADR-021 §6, Änderung 2026-10-06). Der Knopf
„Aktualisieren“ zeigt während des Abrufs einen Fortschrittskreis; kommt
nichts Neueres zurück, steht kurz „Keine neueren Daten“ neben dem Stand. Das
Zahnrad im Kopf öffnet die Anbieter-Einstellungen. Für die Hoverkarte gilt die
15-Minuten-Regel: Abo-Snapshots sind dort höchstens 15 Minuten live und werden
nach ihrer gemeldeten Resetzeit nicht weiterverwendet. Aus Tokenzahlen wird
weder ein Kontingent noch eine Resetzeit geschätzt. Ein manuell gewählter Abo-Modus ohne exakten Snapshot
zeigt „nicht verfügbar“ und behält bekannte Session-Tokens als getrennte Zeile;
API-Modus zeigt immer die exakten Session-Tokens. Preise gibt es nicht (ADR-020,
Zusatz 2026-09-05).

Die Status-Line-Bridge: `install-hooks` und die automatische Reparatur tragen
`statusLine` → `'<App-Binary>' statusline` in `~/.claude/settings.json` ein.
Existiert bereits eine fremde Status-Line, wird ihr Kommando als Base64-Token
(`--wrap`) angehängt; die Bridge führt es mit demselben stdin aus und reicht
seine Ausgabe unverändert durch. Deinstallation stellt das Kommando exakt
wieder her. Ohne fremde Status-Line druckt die Bridge `[Modell] ctx n %`.

## Account capabilities (accepted 2026-10-09)

Contract of the ADR-021 amendments of 2026-10-09 (accepted by the
operator the same day). Implemented: every catalog account carries a sign-in
capability (`backgroundCLI`, `terminalCLI`, `oauthPKCE`, `apiKeyPage(URL)` since
2026-10-24, before that `none(reason)`) and a key
capability (`verifiedBy(source)`, `handedToClient(command)`, `storedOnly`), and
the account-instance model is in place. OpenRouter's `oauthPKCE` sign-in is
built (`AccountsModel.signInWithBrowser`): it stores the issued key like a
typed one (`saveAPIKey`), which checks it with `GET /api/v1/key`; a verified
key reads "Angemeldet · API-Schlüssel". Cursor and Antigravity were no usage
accounts from 2026-10-20 to 2026-11-21 (decision D1); both are in
`UsageAccountCatalog.all` again. Still open: the second-instance launch wiring. The payer column
lists the only
facts that may name who pays for a session (ADR-020, amendment 2026-10-09).

States: "verified 2026-10-09 against installed version X" means the P0 account
matrix ran the named commands (`--help`, `--version`, status and list only, no
real login) in an isolated home with a root distinct from `HOME`. "unavailable
(client not installed)" means P0 could not run the client. "docs only" means
the row rests on the provider's docs and nothing was run. A verified row covers
only the commands P0 ran; a signed-in outcome was never exercised.

| Account | Sign-in capability | Key capability | Status command | Root variable | Payer evidence | State | Source |
|---|---|---|---|---|---|---|---|
| Claude (`claude`) | `backgroundCLI`: `claude auth login` (flags `--claudeai`, `--console`, `--email`, `--sso` present); `--console` for API billing | `storedOnly` (`ANTHROPIC_API_KEY`, `ANTHROPIC_AUTH_TOKEN`, `apiKeyHelper` are the client's own; AISM hands nothing over) | `claude auth status`: JSON with `loggedIn`, `authMethod`, `apiProvider`, `configDirectory` and more; exit 1 when signed out (`authMethod` "none"); signed-in values not exercised | `CLAUDE_CONFIG_DIR`, honored (files only under the root); keyless Console sign-ins per root untested | status-line sample per `session_id` with or without `rate_limits`; `claude auth status` `authMethod` per root; relay presence bits | verified 2026-10-09 against installed version 2.1.287 | https://code.claude.com/docs/en/statusline (status line); https://code.claude.com/docs/en/cli-reference (`auth login`, `auth status`) |
| Codex (`codex`) | `backgroundCLI`: `codex login`, `--device-auth` present | `handedToClient(codex login --with-api-key)`, key on stdin (flag present); `--with-access-token` also exists, unused | `codex login status`: "Not logged in" on stderr, empty stdout, exit 1 when signed out | `CODEX_HOME`, honored (files only under the root) | rollout `plan_type` per session; app-server `account/read` per root (docs only, not run) | verified 2026-10-09 against installed version 0.160.0 | https://learn.chatgpt.com/docs/app-server (app-server); https://learn.chatgpt.com/docs/auth (`login`, `--with-api-key` on stdin, `login status`) |
| Grok (`grok`) | `backgroundCLI`: `grok login --oauth` (since 2026-11-25, client help 1.0.92; live login open) | `storedOnly` (`XAI_API_KEY` is env only) | none; `grok inspect` shows env, project and "Login Policy", no signed-in state. Check stays the credential file `.grok/auth.json`, existence only | `GROK_HOME`, honored; the HOME-relative `.grok/auth.json` does not follow it and must resolve per root in P8 (file name inside the root not verified) | none documented | verified 2026-10-09 against installed version 1.0.50 | https://docs.x.ai/build/overview (browser sign-in on first launch, `XAI_API_KEY`); `grok login` and `GROK_HOME` are not in the docs, only in the installed client's help |
| Qwen (`qwen`) | `terminalCLI`: `/auth` inside the TUI; `qwen auth` is listed as removed; Qwen OAuth ended 2026-04-15 | `storedOnly` | none (`/doctor` interactive); result "Anmeldung nicht prüfbar" | none documented; a `QWEN_HOME` test created nothing. Key instances only | none | verified 2026-10-09 against installed version 0.24.7 (`qwen auth` removed, no status command); `/auth` docs only | https://github.com/QwenLM/qwen-code/blob/bb213cd05d972223ad2793bd6575aa5779983a42/docs/users/configuration/auth.md |
| DeepSeek (`deepseek`) | `apiKeyPage`: no client, no OAuth; "Anmelden" opens `https://platform.deepseek.com/api_keys` (browser-first audit 2026-10-24) | `verifiedBy(GET https://api.deepseek.com/user/balance)` | n/a | n/a, key instances | none | docs only (no client exists) | https://api-docs.deepseek.com/api/get-user-balance/ |
| Kimi (`kimi`) | `terminalCLI`: `/login` (verification-code OAuth) inside the TUI | `verifiedBy(GET https://api.moonshot.ai/v1/users/me/balance)` for a platform key; none for Kimi Code OAuth | none | `KIMI_CODE_HOME`, documented, unverified (client not installed) | none | unavailable (client not installed) | https://platform.kimi.ai/docs/api/balance (balance); https://www.kimi.com/en/help/kimi-code/cli-getting-started (`/login` verification-code flow, `KIMI_CODE_HOME`) |
| Mistral (`mistral`) | `terminalCLI`: browser sign-in on first run of `vibe` or `vibe --setup` | `storedOnly` (`MISTRAL_API_KEY`, `~/.vibe/.env` are the client's own) | none | `VIBE_HOME`, documented as home, unverified | none (session log fields undocumented) | unavailable (client not installed) | https://github.com/mistralai/mistral-vibe (`vibe --setup`, `MISTRAL_API_KEY`, `VIBE_HOME`) |
| Xiaomi MiMo (`mimo`) | `backgroundCLI`: `mimo providers login --provider xiaomi`; `providers` is an alias of `auth`, so this equals `mimo auth login`; the `xiaomi` provider id is not verified | `storedOnly` (manual key in the client config, env names undocumented) | `mimo providers whoami --pure`: prints "Not logged in. …" and exits 0 when signed out, so only the text decides | `MIMOCODE_HOME`, honored (first run migrates a SQLite database inside the root) | none | verified 2026-10-09 against installed version 0.1.15 | https://mimo.xiaomi.com/mimocode/cli-subcommands (`mimo auth login`), https://mimo.xiaomi.com/mimocode/config-overrides (`MIMOCODE_HOME`); the `providers` alias only in the installed client's help |
| Z.ai (`zai`) | `apiKeyPage`: no documented sign-in; "Anmelden" opens `https://docs.z.ai/devpack/quick-start` and the Coding Tool Helper takes a key (browser-first audit 2026-10-24) | `storedOnly` | n/a | n/a, key instances | none | docs only (no client exists) | https://docs.z.ai/devpack/faq.md (quota: none documented); https://docs.z.ai/devpack/quick-start (key under Plan Overview), https://docs.z.ai/devpack/extension/coding-tool-helper (helper) |
| Kilo Code (`kilo`) | `terminalCLI`: `kilo`, then `/connect`, one instance only (operator 2026-10-09). Kilo also documents `kilo auth login`; it stays unverified because the sandbox check (plan P2) could not run without an installed client, so the row stays on the Terminal path (ADR-021 amended decision 1) | `storedOnly` (`KILO_API_KEY` is the client's own) | none verified (`kilo profile` unverified); catalog file `.local/share/kilo/auth.json` is HOME-relative and must resolve per root | none usable: `KILO_CONFIG` names a config file, not a home | none | unavailable (client not installed) | https://kilo.ai/docs/code-with-ai/platforms/cli (`kilo`, `/connect`; `KILO_API_KEY` is the generic `KILO_<FIELD>` mapping) |
| OpenRouter (`openrouter`) | `oauthPKCE`, built: `https://openrouter.ai/auth` with `callback_url` on a one-request listener bound to 127.0.0.1 only (`OAuthLoopbackListener`, at most 10 minutes), key from `POST https://openrouter.ai/api/v1/auth/keys`, stored in the Keychain like a typed key (operator decision D3) | `verifiedBy(GET https://openrouter.ai/api/v1/key)` | `GET /api/v1/key` | n/a, one key per account, key instances | none locally | live check passed 2026-10-21: OpenRouter accepted the 127.0.0.1 callback and redirected with `code` and the expected `state`; the exchange returned a key (the flow reached the Keychain write); in the deployed app the row showed a remaining limit or balance, which AISM shows only from a `GET /api/v1/key` answer with `limit_remaining`; `lsof` showed the listener only on 127.0.0.1 and only while a sign-in was pending | https://openrouter.ai/docs/api/reference/limits (key); https://openrouter.ai/docs/guides/overview/auth/oauth (PKCE, `POST /api/v1/auth/keys`) |
| Muse (`muse`) | `terminalCLI`: `muse login` opens a browser device-code flow; `muse logout` is documented and non-interactive | `storedOnly` | none; the check is the credential file `.config/muse/auth.json`, presence only and never read | none documented; `~/.config/muse` is the XDG default | none | docs only (Meta's pages and the client's own help; no client run, catalog row `adapterAvailable`) | https://dev.meta.ai/docs/muse-code (config directory, `schema_version` 1, `muse login`); https://meta-models.github.io/muse-code-sdk/1.4/generated/msp/methods/usage-read/ (no quota without a model frame) |
| Cursor (`cursor`) | no usage account since 2026-10-20 (`UsageAccountCatalog.unsupported`): Cursor signs in inside the app, and AISM has no documented status command. Status-source integration only; the row reads "Nutzungskonto nicht unterstützt: <reason>" and offers only "Gespeicherten Schlüssel entfernen …" for a key stored before | none | none | none documented | none | docs only (no client run, catalog row `adapterAvailable`) | https://cursor.com/docs/hooks |
| Antigravity (`antigravity`) | `terminalCLI`: `agy acp --login`, check `agy models` | `storedOnly` | `agy -p "/usage" --output-format json`, else the status-line snapshot (ADR-021, 2026-11-25) | none |

Facts from the P0 matrix that bind P7 and P8:

- Grok has no status command; its sign-in stays "Angemeldet (lokal erkannt)"
  from the credential file at best.
- `mimo providers` is an alias of `mimo auth`, and `whoami` exits 0 when
  signed out; the exit code proves nothing, only the parsed text does.
- `claude auth status` and `codex login status` exit 1 when signed out. The
  Claude JSON carries `authMethod` and `configDirectory`; P7 keeps only a
  content-free method enum and drops email and organization at parse time.
- The root variables of Claude, Codex, Grok and MiMo isolate the client's
  files from `HOME`. HOME-relative credential paths in the catalog
  (`.grok/auth.json`, `.local/share/kilo/auth.json`,
  `.qwen/oauth_creds.json`) do not follow a root variable and must resolve
  per root in P8.
- Gemini, Kilo, Kimi and Mistral are not installed on the reference machine.
  Their rows stay "unavailable" and their UI sections stay "nicht verfügbar"
  or on the Terminal path until a check with the installed client exists.

## Browser-first sign-in audit (2026-10-24)

Owner decision of 2026-10-23: every "Anmelden" of every catalog account
starts a sign-in, in this order of preference: (a) a documented OAuth or
PKCE flow, else (b) the provider's own CLI sign-in (background where its
`--help` proves a non-interactive login, otherwise in a visible Terminal),
else (c) the provider's official API-key page opened in the browser plus
the paste field of the sheet. No dead or disabled button, no unofficial
endpoint, no foreign OAuth client, no reading of another tool's tokens.
The route sits in the catalog (`UsageAccountSignInCapability.route`); the
pages a sign-in may open are listed in `UsageAccountCatalog.signInPageHosts`
(https only) and the row's button runs `AccountsModel.startKeyPageSignIn`
through an injected opener. A Terminal route whose program is missing shows
"Details": the sheet names the missing program and takes a key. Evidence
codes follow the research matrix (`VD`, `VDr`, `VC`) plus `H` for an
installed CLI's `--help` read on 2026-10-24 in a temporary home.

| Account | Row before | Route | Command or page | Evidence |
|---|---|---|---|---|
| `claude` | "Anmelden", background login | (b) background | `claude auth login` (`--claudeai`, `--console`, `--email`, `--sso`) | H, matrix row claude (VC) |
| `codex` | "Anmelden", background login | (b) background | `codex login` | H, matrix row codex (VC) |
| `grok` | "Anmelden", background login | (b) background | `grok login --oauth` (`--device-auth` unused) | H, matrix L7 (VD) |
| `qwen` | "Verbinden" opened the sheet | (b) Terminal | `qwen`, then `/auth` | H (`qwen auth` listed as removed), matrix L15/L16 (VD, VDr); deviation from the tentative mapping (key page): owner decision D1 keeps the Terminal route and the matrix verifies no key page |
| `deepseek` | "Verbinden" opened the sheet; sheet said "keine Anmeldung" | (c) key page | `https://platform.deepseek.com/api_keys` | matrix L13 (VD) for "key only"; the page URL rests on the AISM check of 2026-10-01, the matrix verifies no key-page URL |
| `kimi` | "Verbinden" opened the sheet | (b) Terminal | `kimi`, then `/login` | matrix L14/L14b (VD): Kimi Code's device OAuth is for Kimi's own client; deviation from the tentative mapping (key page) per owner decision D1; key link `https://platform.kimi.ai/console/api-keys` (AISM check 2026-10-01) |
| `mistral` | "Verbinden" opened the sheet | (b) Terminal | fresh Terminal instance (`open -n -a Terminal`), user types `vibe --setup` (shown with a copy button; `open` passes no arguments to a file, so AISM never starts `vibe` bare) | matrix L10 (VD); CLI not installed; key link `https://console.mistral.ai/api-keys` (AISM check 2026-10-01) |
| `mimo` | "Anmelden", background login | (b) background | `mimo providers login --provider xiaomi` | matrix L19 (VC for the command, researcher found no CLI docs); CLI not installed on 2026-10-24 |
| `muse` | "Verbinden" opened the sheet | (b) Terminal | fresh Terminal instance (`open -n -a Terminal`), user types `muse login` (shown with a copy button; AISM never starts `muse` bare) | H ("approve a code in your browser"), matrix L34 (VD) |
| `zai` | "Verbinden" opened the sheet; sheet said "keine Anmeldung" | (c) guide, not a key page | "Anleitung öffnen": `https://docs.z.ai/devpack/quick-start`, the documented guide that names where the key is created (Plan Overview); the sheet says no direct key page is verified and takes the pasted key | matrix L17 (VDr, VD for the terms): key only, no key-page URL; quota: "stellt kein Nutzungslimit bereit" |
| `kilo` | "Verbinden" opened the sheet | (b) Terminal | `kilo`, then `/connect` | matrix L33 (VD); `kilo auth login` in the background waits for the live check of plan P2 |
| `openrouter` | sheet button "Im Browser anmelden" | (a) PKCE | `https://openrouter.ai/auth` with a 127.0.0.1 callback | matrix L23 (VD, live 2026-10-21) |

Gaps: the matrix verifies no key-page URL for any provider; the DeepSeek,
Kimi, Gemini, Mistral and OpenRouter pages rest on AISM's reachability check
of 2026-10-01 and Z.ai opens a guide, labelled as one. For a Terminal route
whose login is a command line (`muse login`, `vibe --setup`) AISM opens only
the Terminal window and shows the command: `open -a Terminal` runs a file
without arguments, and a shell or AppleScript indirection stays out (network
and process pins). TUI routes (`qwen`, `kimi`, `kilo`) run the
program and the sheet shows the in-TUI command. Qwen has no verified key page and
therefore no key link. The `gemini`, `vibe`, `mimo`, `kimi` and `kilo` CLIs
were not installed on 2026-10-24, so their `--help` was not read.

## Hintergrundarbeit

Eine Claude-Code-Session, deren Haupt-Turn beendet ist, zeigt „Hintergrundarbeit“, solange Subagents in ihre Transkripte schreiben ([ADR-018](../architecture/adr-018-background-activity-signal.md)) oder ein Hintergrund-Shellbefehl läuft ([ADR-022](../architecture/adr-022-background-shell-commands.md)). Für Shellbefehle prüft AISM nur, welcher Prozess `/private/tmp/claude-<uid>/<projekt>/<sessionId>/tasks/*.output` offen hält und ob er vom Session-Prozess abstammt; die Dateien werden nie geöffnet. `aism sources` zeigt die Spalte `bg-shell`, `aism tracking status --json` den Zähler `backgroundShellHolders`. Grok-Hintergrundaufgaben erkennt AISM seit 2026-10-02 aus den `background_tasks`-Snapshots in `updates.jsonl`, nur mit einem passenden lebenden Kindprozess der Grok-Session (ADR-022, Abschnitt Grok; Live-Abnahme offen). Codex ist noch nicht abgedeckt.

## Subagent- und Parent-Vertrag

Der generische Hook-Mapper akzeptiert optional `parent_session_id` beziehungsweise
`parentSessionId`; OTLP akzeptiert `parent.session.id` beziehungsweise
`parent_session_id`. Das ist eine technische Eingangsgrenze, keine bestätigte
Providerzusage. Lokale Quellen, Runtime-Bridge und `aism emit` erzeugen derzeit
keine Parent-Verknüpfung für die Fusion. Claude-`subagents/`-/Sidechain- und
Kimi-`agent-N`-Dateien werden absichtlich nicht gelesen. Codex liest die erste
begrenzte `session_meta`-Zeile und schließt Rollouts mit exaktem
`parent_thread_id` oder `source.subagent` als interne Child-Ausführungen aus;
sie werden nicht als unabhängige Provider-Sessions aggregiert.

| Providerpfad | Stabile Child-ID belegt | Exakte Parent-ID belegt | Reale E2E-Abnahme |
|---|---:|---:|---:|
| generischer Hook | adapterabhängig | Feld akzeptiert | nein |
| lokales OTLP | adapterabhängig | Attribut akzeptiert | nein |
| lokale Sessionquellen | Codex-Child-ID strukturell belegt und ausgefiltert | Codex-Parentmarker nur zur Exklusion | Live-Shape 2026-08-08, kein Aggregations-E2E |
| Runtime-Bridge / `aism emit` | Session-ID ja | kein Feld | nein |

Nur ein frischer, exakter und widerspruchsfreier Link derselben Provider-ID darf
im Fusion-Modus aggregieren. Shadow/Legacy halten die Zeilen getrennt. Bei
fehlender, schwacher, alter oder widersprüchlicher Zuordnung sowie abweichender
Liveness bleiben beide Sessions sichtbar. Aus CWD, Pfad, PID oder Zeitnähe wird
niemals eine Beziehung geraten. Eine Providerfreigabe braucht zusätzlich eine
redigierte Fixture und einen realen Lauf vom Payload bis zur Standard-UI.

## Lokaler OTLP-Kanal

Der eingebettete Empfänger bindet ausschließlich an `127.0.0.1`, akzeptiert
nur `POST /v1/logs` als OTLP/HTTP-Protobuf und verlangt das lokale
Installationstoken. Der Decoder besitzt keine Domänenfelder für Log-Body,
Prompt, Antwort, Toolargumente, Trace-/Span-ID, E-Mail oder Token. Nur feste
Lifecycle-, Provider-, Session-, Versions- und Workspace-Schlüssel können
eine `SensorEvidence` erzeugen. Unbekannte Events werden verworfen.

## Kontrollierter Runtime-Modus

```bash
aism launch --provider codex --cwd /pfad/zum/projekt
aism launch --provider kimi --cwd /pfad/zum/projekt
```

Der Befehl startet `codex app-server --stdio` beziehungsweise `kimi acp`,
reicht JSON-RPC bytegetreu durch und beobachtet nur Methodenname, Request-ID,
Session-ID und festen Ergebnisstatus. Der passive Hook-/OTel-/Recovery-Pfad
bleibt der Standard.

Für Codex werden `thread/status/changed`, `turn/completed`, die strukturierten
Approval-Requests, `item/tool/requestUserInput`,
`mcpServer/elicitation/request` und `serverRequest/resolved` fail-closed
dekodiert. Offene Eingaben sind nach JSON-RPC-ID, Thread und Requesttyp
getrennt. Command, Reason, Message, URL, Formularschema und Pfade aus
Berechtigungsdetails können den Observer-Rückgabetyp nicht erreichen.

Grok liest zusätzlich vorhandene Claude-Code-Hooks. Vor einem Grok-Smoke muss deshalb in `/hooks` beziehungsweise `grok inspect` belegt werden, dass kein AISessionMonitor-Claude-Eintrag ohne `--provider grok` mitläuft. Im isolierten Abnahmekonto werden die Claude-Hooks vor dem Grok-Lauf entfernt und danach bei Bedarf neu installiert. Sonst wäre die Provideridentität nicht belastbar.

Die Relay-Laufzeit ist begrenzt. Stdin wird nicht unbegrenzt gelesen, der Socket verwendet eine monotone Deadline und ein nicht erreichbarer Monitor blockiert den Agent-Client nicht.

## Explizite Adaptergrenze

Ein Host ohne kompatiblen Hookvertrag meldet ausschließlich Statusmetadaten:

```bash
aism emit \
  --provider llama \
  --session local-session-42 \
  --event working \
  --cwd /Users/me/project \
  --workspace-root /Users/me/project
```

Mögliche Ereignisse: `start`, `working`, `permission`, `needs-input`, `finished`, `error`, `cwd-changed`, `ended`.

Der Aufrufer muss eine innerhalb seines Clients stabile Session-ID liefern. Ein Modellname allein ist keine Sessionidentität. Für den Workspace gilt: aktuelles `cwd` und stabiler Projekt-/Worktree-Root werden getrennt übertragen.

## Verifikation pro Client

Eine Providerintegration gilt erst als real freigegeben, wenn alle folgenden Punkte mit der eingesetzten Clientversion geprüft sind:

1. Start, Prompt/Arbeitsbeginn, Eingabebedarf, Abschluss, Fehler und Ende treffen – soweit vom Client angeboten – mit derselben Session-ID ein.
2. Die UI zeigt den richtigen Provider, wechselt nicht vorzeitig auf „fertig“ und degradiert fehlende Signale sichtbar zu unbekannt/veraltet.
3. Ein Pfad mit Leerzeichen funktioniert.
4. Ein offline geschalteter Monitor blockiert den Client nicht.
5. Markierte Prompt-/Antworttexte tauchen weder im Wire-Event noch in State, Diagnose oder Logs auf.
6. Falls Subagent-Aggregation beworben wird: stabile Child-ID, exakte Parent-ID,
   Konfliktfall, Liveness-Abweichung und Standard-UI sind separat belegt.

The automated contract gate derives its providers from `AIProviderCatalog.all`,
which is the single source of truth, so no count is written down here. It checks
independent sessions through work, permission/question
waits, continuation, finish, interruption, error, end and explicit reopen over
the real socket path. Privacy and structured model admission cover the same
catalog. This proves the shared relay/emit boundary, not the actual events an
installed client emits. DeepSeek and GLM remain legacy inert client entries;
their real model identities belong to the observed host session. Llama and
Kilo Code remain without automatically managed client integrations.

## Offizielle Vertragsquellen

- [Claude Code Hooks](https://code.claude.com/docs/en/hooks)
- [Codex Hooks](https://learn.chatgpt.com/docs/hooks)
- [Codex App Server](https://learn.chatgpt.com/docs/app-server)
- [Codex configuration reference](https://learn.chatgpt.com/docs/config-file/config-reference)
- [Gemini CLI Hook-Konfiguration](https://github.com/google-gemini/gemini-cli/blob/main/docs/reference/configuration.md)
- [Grok Skills, Plugins und Hooks](https://docs.x.ai/build/features/skills-plugins-marketplaces)
- [Kimi Code Hooks](https://moonshotai.github.io/kimi-cli/en/customization/hooks.html)
- [Qwen Code Hooks](https://qwenlm.github.io/qwen-code-docs/en/users/features/hooks/)
- [OpenCode Plugins](https://opencode.ai/docs/plugins/)
- [Cursor Hooks](https://cursor.com/docs/hooks)
- [Antigravity Hooks](https://antigravity.google/docs/hooks/)
- [Muse Code (Meta)](https://dev.meta.ai/docs/muse-code)
- [Droid Hooks](https://docs.factory.ai/cli/configuration/hooks-guide)
- [Mistral Vibe Hooks](https://docs.mistral.ai/fr/vibe/code/cli/hooks)
- [Meta Llama API SDK](https://github.com/meta-llama/llama-api-python)

Codex-Hooks sind aktuell stabil und standardmäßig aktiv; geänderte
Command-Hooks können dennoch eine Vertrauensfreigabe benötigen. Der aktuelle
Vertrag umfasst auch `SessionEnd`. Dieses Ereignis kann beim dokumentierten
30-Minuten-Idle-Limit verzögert auftreten und ersetzt deshalb weder
Prozess-Liveness noch Recovery. Der Monitor erklärt die Integration weiterhin
erst nach einem realen Client-Smoke als real verifiziert.

## Lokale Sessionquellen

Neben den Hooks liest AISessionMonitor den Sessionzustand, den die Clients selbst auf Platte schreiben. Das macht Sessions sichtbar, die vor dem App-Start begannen, und hält einen laufenden Turn als solchen erkennbar, auch wenn zwischen Start und Ende kein Hookereignis kommt.

Die Abdeckung ist gestuft und wird als solche angezeigt (`aism sources`):

| Stufe | Provider | Bedeutung |
|---|---|---|
| `verifiedOnReferenceMachine` | Claude Code, Codex | Dateilayout und Turn-Semantik real gemessen |
| `pathsVerifiedOnly` | Kimi Code, Grok, Qwen Code, Antigravity, OpenCode, MiMo Code, Muse Code | Pfade und Strukturfelder eingebunden. Kimi liest Turn-Phase, Identität, Titel und Token-Summen aus `wire.jsonl`. Grok liest Turn-Phase und `GROK_HOME`-Pfade aus `events.jsonl`/`updates.jsonl` und bindet offene Sessions über `lsof`. Qwen liest Turn-Phase und Modell aus `chats/<id>.jsonl`. Antigravity liest nur Strukturfelder (`type`, `status`, `created_at`, Toolnamen und Subagent-IDs) aus `brain/<id>/.system_generated/logs/transcript.jsonl`. OpenCode und MiMo Code lesen Titel, Modell, Token-Summen und Parent-IDs schreibgeschützt aus `opencode.db`/`mimocode.db` (`part`-Inhalte bleiben geschlossen). Muse Code liest aktive Session-Metadaten über `muse sessions --json` (`indeterminate`). |
| `declaredUnverified` | Gemini CLI, Llama, Mistral Vibe, DeepSeek, GLM, Cline, Kilo Code, Droid | Deklariert, liest nichts und nimmt keine Pfade an |

Gelesen werden ausschließlich Strukturfelder: Zeilentyp, Zeitstempel, Stop-Grund, Rolle, Phasenname und die Typen der Content-Blöcke. Prompt, Antwort, Toolargumente und Dateinamen verlassen die Parsefunktion nie. `~/.claude/ide/*.lock` wird bewusst gar nicht gelesen, weil die Datei ein Zugriffstoken enthält. Grok-`chat_history.jsonl` wird nicht geöffnet.

OpenCode und MiMo Code tragen zusätzlich einen reinen Titel-Pfad bei: die Spalte `session.title` aus `~/.local/share/opencode/opencode.db` beziehungsweise `~/.local/share/mimocode/mimocode.db`, schreibgeschützt und per Session-ID abgefragt. Die Spalte ist ein dediziertes Titelfeld des Clients (gleiche Vertrauensstufe wie Groks `generated_title`); Nachrichten-, Part- und Historientabellen werden nie geöffnet, und ein Fehler beim Datenbankzugriff fällt auf „kein Titel“ zurück, nie auf eine Vermutung.

Mit `aism serve --no-local-sources` bleibt der Host auf Hookverkehr beschränkt.

## Session visibility and recovery

A stop event completes a turn. An explicit session end closes the row.
For Antigravity, the lifecycle probe can also hide a row on the first
confirmed loss of the exact hook-bound PID and start time. A denied process
lookup alone cannot trigger that shortcut. A fresh conflicting provider
report postpones it. The record remains reversible until reconciliation
closes it. A running editor hub alone cannot establish that a specific
conversation is active.

The local scanner skips closed records before allocating its 64 slots.
Under load, it favors work and permission requests and reserves a quarter
of the next pass for deferred records. A deferred entry retains its
previous evidence without a new activity timestamp. Antigravity polls
inspect up to 32 transcripts per pass and reuse up to 256 parsed structural
results during overload. With both queues full, the scanner reads 24
changed transcripts and eight waiting transcripts per pass. It also checks
previous file metadata for changes after cache eviction. A known child
can keep a quiet parent eligible while the child awaits inspection.
File presence alone cannot reopen a closed session.

An exact provider end can arrive after a later process heartbeat. AISM
closes the session unless newer authoritative evidence contradicts the end.
The recorded end time follows the accepted lifecycle decision.

### Codex quota after a sign-in change

AISM compares file metadata (inode, size and modification time) across a
refresh and across sign-ins. It never reads credential contents. On a
detected change, AISM clears the previous quota and plan. Local log and
rollout samples must be newer than both the file timestamp and the time AISM
noticed the change. Without a readable timestamp, neither local source
can supply a quota. A stable live response can supply a new value directly.

For a quiet Codex turn, recent proof that the same process generation
holds the exact rollout open can keep an expired row visible as unknown.
This proof does not establish that the agent is working. A fresh provider
session start can reopen a closed record. A stale local transcript cannot.
