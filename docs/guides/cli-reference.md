# CLI reference — `aism`

The single binary dispatches on its first argument. This page documents every subcommand and flag. The implementation is [AISMCLI](../modules/cli-aism.md).

```
usage: aism <command> [options]
```

If the first argument is not a known command, `aism` prints usage to **stderr** and exits non-zero. With **no argument** (or `app`) it launches the menu-bar app.

## Shared options

| Flag | Meaning | Default |
|---|---|---|
| `--socket PATH` | the Unix socket to send to / listen on / probe | `~/.config/ai-session-monitor/events.sock` |
| `--state PATH` | the persisted state file | `~/Library/Application Support/AISessionMonitor/state.json` |
| `--settings PATH` | Claude Code's settings file (install/uninstall) | `~/.claude/settings.json` |
| `--preferences-file PATH` | isolated app preferences in one plist file outside CFPreferences (absolute path). Use this for every isolated run. A path under `Library/Preferences` of the account or of `HOME` (after resolving `..` and symlinks), or a file named after a protected domain (`de.yannik.AISessionMonitor`, `.dev`, `aism`, `NSGlobalDomain`, `.GlobalPreferences` plus `.plist`), exits `2` | `de.yannik.AISessionMonitor` domain |
| `--legacy-preferences-file PATH` | isolated stand-in for the legacy CLI domain; needs `--preferences-file`, same path rule | none; no legacy domain is read when a file isolates a run |
| `--preferences-suite ID` | named CFPreferences suite, only for acceptance against a packaged bundle. Only `aism.sandbox.` followed by 8 to 64 letters, digits or hyphens is accepted; anything else exits `2`. cfprefsd ignores `HOME`, so the suite becomes a file in `~/Library/Preferences`: remove it afterwards with `scripts/cleanup-preference-sandboxes.sh` | `de.yannik.AISessionMonitor` |
| `--legacy-preferences-suite ID` | isolated stand-in for the legacy CLI domain, same prefix rule; needs `--preferences-suite`, otherwise the run exits `2` instead of recording into the real domain | `aism`; omitted when `--preferences-suite` isolates a run |
| `--provider-home PATH` | provider configuration root; useful for isolated acceptance | current user home |
| `--otlp-port PORT` | loopback OTLP/HTTP listener. `0` disables it and logs that; it is not an error | `43183` |
| `--relay-command CMD` | the hook command to install/remove | `<this binary path> relay` |
| `--provider ID` | provider identity for `relay`/`emit` | `claude-code` for `relay`; required for `emit` |
| `--codex-hook-response` | after a relay attempt, write Codex' required empty JSON response (`{}\n`) | off |
| `--session ID` | stable provider session identity for `emit` | required |
| `--event EVENT` | normalized lifecycle event for `emit` | required |
| `--cwd PATH` | current working directory for `emit` | optional |
| `--workspace-root PATH` | stable project/worktree root for `emit` | optional |

Flags may appear in any position **after** the subcommand (e.g. `aism serve --socket …`). Putting a flag before the subcommand makes it the "command" and triggers the usage error.

## Commands

### `aism` *(no argument)* / `aism app`

Launches the menu-bar application (accessory policy, no Dock icon). The app runs the socket receiver in-process (single-instance guarded), so this is all you need to start monitoring. Blocks until you Quit. Honours `--socket`/`--state`/`--settings`. `--settings` isolates Claude's hook file, not the app's own preferences; use `--preferences-file /tmp/aism-run/preferences.plist` as well when testing hotkey or onboarding outside a separate macOS test account. An explicitly named file or suite that cannot be read never falls back to the real preferences; a file and a suite together exit `2`.

### `aism relay`

Reads **one** hook payload (JSON) from **stdin**, redacts it to the allowlisted wire format, enriches it with workspace/process metadata and sends it over the socket. Input size and read time are bounded. **Always exits 0**, fast, even if no server is listening.

```bash
printf '{"session_id":"s1","cwd":"/tmp/proj","hook_event_name":"UserPromptSubmit"}' | aism relay
```

Use `--provider codex|gemini-cli|grok|kimi-code|qwen-code|llama|mistral-vibe|deepseek|glm` for another client. See [provider integrations](provider-integrations.md).

Managed Codex hooks use `--provider codex --codex-hook-response`. That mode
still performs one bounded best-effort delivery and always exits 0, then writes
exactly `{}` plus one newline. Without the flag the existing relay stdout
contract remains completely silent.

The relay and explicit event sender allow up to 250 ms for the local
receiver to answer a readiness probe. This time counts toward the total
delivery budget. A zero exit code does not confirm delivery. If the
receiver misses that deadline, the sender drops the event. Use
`aism self-test` to check the connection independently.

### `aism emit`

Submits one explicit content-free lifecycle event for a host that cannot forward compatible hook JSON:

```bash
aism emit --provider llama --session s1 --event working \
  --cwd /tmp/proj --workspace-root /tmp/proj
```

Events: `start`, `working`, `permission`, `permission-resolved`,
`needs-input`, `finished`, `interrupt`, `error`, `cwd-changed`, `ended`.

### `aism serve`

Runs the headless socket receiver and blocks (`dispatchMain`). Single-instance: if a server (or the app) already holds the socket, it exits with an error. Mostly for testing/scripting — normally the app is the server. Local session sources read from `--provider-home` (default `~`).

Provider hook setup at startup runs only when `--provider-home` is given or `--reconcile-providers` is passed, so a development build never repoints the real providers' hooks at itself by accident. An existing opt-out still wins.

```bash
aism serve --socket /tmp/aism.sock --state /tmp/aism-state.json --provider-home /tmp/isolated-home
```

### `aism self-test`

Sends a bounded `healthProbe` with a random nonce to the local Unix socket and requires a matching `healthProbeResult` within one second. It creates no provider event, session, event counter or persisted state entry and performs no network request.

```bash
aism self-test --socket ~/.config/ai-session-monitor/events.sock
# {"nonce":"…","ok":true}
```

Exit `0` returns the success JSON. Exit `1` returns machine-readable JSON with `ok: false` and a reason such as `connection_failed`, `timeout`, `invalid_response` or `nonce_mismatch`.

### `aism doctor [--json]`

Read-only self-check of one installation, for a user or a CI job. Honours
`--socket`, `--state`, `--settings`, `--provider-home`, `--preferences-file`,
`--legacy-preferences-file`, `--preferences-suite` and
`--legacy-preferences-suite`. Exit `0` only when every check passes,
otherwise `1`.

| Check id | What it reads | Passes with |
|---|---|---|
| `hooks.<provider>` (every supported provider) | the provider's managed hook configuration | `configured`, `providerNotDetected`; absent hooks pass as `optedOut` after `uninstall-hooks` or as `consentPending` before first-run setup asked for consent |
| `relay.path` | the relay command in Claude's settings against this installation (`RelayPathCheck`) | `matches`, `notApplicable` (no Claude settings), `optedOut`/`consentPending` when no entry exists |
| `relay.stableCopy` | the stable relay copy in `bin/` beside the socket | `present`; `optedOut`/`consentPending` while no provider has hooks configured |
| `relay.process` / `relay.socket` | the relay's own `self-test` child against the socket, the same path onboarding runs | `started` / `answered` |
| `state.compatibility` | `--state` through the read-only inspection | `missing`, `readable`, `readableWithRepair` |
| `socket.permissions` | the socket node: a socket, owned by the user, no group or other bits | `ownerOnly` |
| `spool.directory` | the socket's directory and, if present, the host overflow file, both owner-only | `ownerOnly` |
| `settings.preferences` | the app preference domain and every consulted legacy domain are readable (the fail-closed cases) | `readable` |
| `client.<provider>` | client presence on `PATH` or as an editor extension, without launching it | `clientDetected`, `clientNotDetected`; fails with `clientMissing` only when that provider's hooks are configured |

A deliberate choice is never reported as a fault: an opt-out or a pending
consent excuses only absent hooks. A malformed, blocked or misdirected
configuration still fails.

Every failing check names a typed reason such as `hooksMissing`,
`brokenTarget`, `stableCopyMissing`, `connectionFailed`, `corrupt`,
`socketMissing`, `notOwnerOnly` or `legacyDomainUnreadable`.

```bash
aism doctor --json --socket /tmp/aism-ci/s.sock --state /tmp/aism-ci/state.json \
  --settings /tmp/aism-ci/home/.claude/settings.json --provider-home /tmp/aism-ci/home \
  --preferences-file /tmp/aism-ci/preferences.plist
# {"checks":[{"id":"hooks.claude-code","ok":true,"reason":"configured"},…],"ok":true,"schemaVersion":1}
```

Without `--json` it prints one `ok`/`FAIL` line per check and a verdict line.
The output holds check ids, booleans and reasons only: no session id, title,
prompt, key, provider or child output and no path.

It is strictly read-only. It reports the stable relay copy but never installs
or syncs it, writes no state, settings, hook or preference value, and makes no
network request; its only child process is this installation's relay
`self-test`. It does not repair anything, and the app has no matching button.

### `aism status`

Prints the current sessions to stdout, one per line: `symbol  project  activity  attention  confidence  lifecycle  age`. It reads the state file and probes the socket — if no server is reachable, it downgrades displayed `live` sessions to stale, so a standalone `status` after a crash never shows a dead session as confidently working. Prints `no sessions` when empty.

```bash
aism status
# 🔴  my-project  working  seen  exact  live  2m
```

### `aism state-compatibility`

Performs the read-only state preflight used before replacing a running build.
It never migrates, quarantines, backs up or rewrites `--state`.

```bash
aism state-compatibility --state ~/Library/Application\ Support/AISessionMonitor/state.json
# {"compatible":true,"state":"readable","supportedSchema":6}
```

Exit `0` means the file is missing or safely readable by this build. Exit `3`
means the file uses a newer schema and must not be opened by this build. Exit
`4` means compatibility cannot be proven because the file is corrupt or
unreadable.

### `aism tracking status --json`

Prints a content-free machine-readable snapshot of receiver state, provider
configuration (hook state, catalog `channels`, additive `channelHealth`, live `localSource` scan),
detected session versions and every fusion decision including reason, score,
supporting sensors, age and conflicts.

### `aism tracking self-test --provider …`

Checks the Unix receiver, installed provider version, managed configuration
and available recovery sensor for one of `claude-code`, `codex`,
`gemini-cli`, or `kimi-code`. It creates no session.

### `aism tracking shadow [--provider codex] [--json]`

Reads the shadow-comparison log next to the state file and reports how many
consecutive conflict-free days the V3 fusion has accumulated against the
required seven. A day counts as conflict-free when it was observed and
produced no activity, lifecycle or conflict difference. Confidence differences
are reported separately and do not block the rollout: after the V3 heartbeat
fix the two projections diverge there by design during long turns. Exits `0`
only once the criterion is met, so it can gate a release script. With
`--provider codex`, the command reads the Codex-only post-hardening shadow log
and reports status, lifecycle, conflict and trust/confidence differences.
Other provider filters fail closed until they have their own isolated log.

### `aism tracking resolve [--json] [--debug]`

Answers the question a failed click leaves behind: why. Runs the same adapters,
builder and scorer the app runs, and prints per session whether its window
binding is `unique`, `ambiguous`, `unbound` or `unavailable`, with the score and
the matched reasons. `--debug` additionally lists every candidate with its owner
pid, ancestry and project name, which is what tells a missing signal apart from
a genuinely ambiguous one.

### `aism tracking hosts [--json]`

Lists the hosts the window-jump layer currently sees: profile, family, detected
version, whether it takes part in correlation, degraded capabilities, window
count and the cause when enumeration failed.

### `aism tracking nav-capture [--out PATH]`

Writes the currently open windows as a navigation-lab fixture. Only normalised
values leave: bundle id, pid, process start time, folder label, focus. Window
titles cannot come along.

### `aism launch --provider codex|kimi --cwd …`

Runs the controlled Codex App-Server or Kimi ACP stdio mode. JSON-RPC is
forwarded unchanged while fixed lifecycle methods are emitted as
`runtimeAPI` sensor evidence.

### `aism providers`

Lists all canonical provider IDs, display names, vendors and honest coverage levels (`lifecycle-hooks`, `turn-completion-only`, `external-events-only`).

### `aism install-hooks`

Installs or reconciles AISM-owned provider integrations for Claude Code, Codex,
Gemini CLI, Grok, Kimi Code and Qwen Code. Claude receives ten managed events
(`SessionStart`, `UserPromptSubmit`, `Notification`, `PermissionRequest`,
`Stop`, `StopFailure`, `CwdChanged`, `SessionEnd`, `PostToolUse`,
`PostToolUseFailure`). Other settings and foreign hooks are preserved; existing
files are backed up, legacy managed entries migrate, and repeat runs are
idempotent. A malformed, unreadable or globally disabled configuration is
never overwritten.

```bash
aism install-hooks --relay-command "/Applications/AISessionMonitor.app/Contents/MacOS/AISessionMonitor relay"
```

Prints `hooks installed` / `hooks already installed`, and the backup path if one was made.

An explicit install also withdraws a prior provider-setup opt-out. Withdrawal
is fail closed: every canonical or legacy representation must be readable
before the hook file is touched. Readable legacy `true` values become `false`;
an absent legacy key stays absent.

### `aism uninstall-hooks`

Removes the tool's own hook entries from **every** provider it configured, not just Claude: Claude and Qwen `settings.json`, Codex `hooks.json` plus its OTel block in `config.toml`, the Kimi TOML block, Gemini `settings.json`, and Grok's managed hook file, which AISM owns alone and therefore deletes. Only entries carrying AISM's marker are touched; a foreign hook in the same event array, foreign TOML around the managed block and a foreign file next to Grok's all survive. Managed events that become empty are dropped. Backs up first, and prints which providers changed.

Before removing anything, the command records the opt-out in the canonical app
domain. The app and `serve` read the fail-closed union of that domain and the
legacy `aism` domain: any readable `true` or unreadable domain blocks every
unattended provider write. Recording a new opt-out never rewrites the legacy
domain. If the canonical domain cannot persist the decision, uninstall refuses
before changing a provider file.

```bash
aism uninstall-hooks --relay-command "/Applications/AISessionMonitor.app/Contents/MacOS/AISessionMonitor relay"
```

Both `install-hooks` and `uninstall-hooks` write app preferences. When any of
`--socket`, `--state`, `--settings` or `--provider-home` is given without
`--preferences-file` or `--preferences-suite`, they exit `2` with a one-line
message before touching anything: a sandboxed call must not record its
decision in the real domain. After a successful write they print
`aism: preferences written to domain '<domain>'` to stderr; for a file the
domain is its path.

### `aism help` / `--help` / `-h`

Prints usage to stdout and exits 0.

## Notes

- **Leave `--relay-command` unset.** The default names the stable relay copy at `~/.config/ai-session-monitor/bin/aism-relay`, which survives a moved, rebuilt or deleted bundle or checkout. Uninstall removes every AISM-owned entry regardless of path. An override pointing into a build directory or worktree breaks every hook once that directory is deleted.
- **Exit codes:** `relay` is always 0; `self-test` is 0 only for a matching response; `doctor` is 0 only when every check passes; `serve` fails if already running; unknown commands exit non-zero; the rest exit 0 on success and non-zero on error (e.g. a malformed settings file).

### aism sources

Zeigt schreibfrei, was die lokalen Sessionquellen gerade sehen: je Provider die Verifikationsstufe und je Session die Turn-Phase, die Beobachtungsbasis und das Alter der letzten Transkriptänderung. Kein Socket, kein Zustand, keine Inhalte.

```
claude-code   verifiedOnReferenceMachine   2 Sessions
              6a6b50ea-…   7043   toolRunning     structural   5s    /Users/…/AISM
              84342cdc-…   92717  turnFinished    structural   23104s /Users/…/AISM
kimi-code     pathsVerifiedOnly            0 Sessions
gemini-cli    declaredUnverified           nicht lesbar oder keine Pfade angenommen
```

### aism serve --no-local-sources

Beschränkt den Host auf Hookverkehr. Nützlich für isolierte Abnahmeläufe und für Nutzer, die ausschließlich Hooks wollen.

### aism status: Wiederherstellungshinweis

Wurde eine beschädigte Zustandsdatei in Quarantäne verschoben, eine Datei
repariert oder die Zustandsdatei einer neueren AISM-Version unverändert zur
Seite gelegt, meldet `status` den Dateinamen auf stderr, damit ein
Datenverlust nicht als „no sessions" durchgeht:

```
aism: recovery: state.corrupt-<uuid>.json
aism: recovery: state.repaired-<uuid>.json
aism: recovery: state.newer-schema-v<N>-<uuid>.json
```

Gemeldet werden nur Dateien aus den letzten 24 Stunden; die Dateien selbst
bleiben erhalten (die fünf jüngsten je Art, siehe
[Persistence](../modules/persistence.md)).

### Interpreting tracking status JSON

- **shadowVisibility** counts records by provider and default panel decision.
  Reasons include visible, unusedPrompt, closed, finishedTimeout,
  confirmedProcessLoss, processMissing, unverifiable and expired. The counts
  expose no hidden session identifiers or paths.
- **fusionVisibility** counts the same snapshot with the fusion panel rules.
  Compare this field when the panel uses fusion. Legacy uses the same
  population and visibility rules as shadow.
- **deferredBySource** in each localSource object counts recent sessions
  outside the source read budget. Check subagentsExcluded separately.
- **scanPreview** reports selected and deferred totals after removing closed
  records. **scanPreviewBasis** is `emptyLedger`. This one-shot scan lacks the live queue and Antigravity cache.

The sessions list uses aggregated fusion. The default panel uses the
shadow rollout and suppresses unused prompts. The command reads persisted
state, so counts can lag the panel. When the receiver is offline, the
diagnostic marks live records stale for display.
