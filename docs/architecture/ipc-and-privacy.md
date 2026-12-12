# IPC, privacy & security

How events travel from a hook to the app, and the guarantees that keep your prompts private and the channel safe. The relevant code is [RelayKit](../modules/relay-kit.md), [HookContract](../modules/hook-contract.md), [ServerKit](../modules/server-kit.md), and [ServerHost](../modules/server-host.md).

## The privacy boundary is structural, not a filter

The single most important property of the whole system: **your prompts and the assistant's answers never leave the relay process, are never sent over the socket, and are never persisted or logged.**

This is guaranteed by *construction*, not by trying to strip sensitive fields:

- The only thing that crosses the socket is a `WireEvent`. Look at its fields ([hook-contract.md](../modules/hook-contract.md)): session id, provider, hook name, an optional bounded opaque parent-session ID, an optional notification *classification token*, cwd, tty, pid, process tree, timestamps. **There is no field that can hold prompt or answer text or a transcript path.**
- The relay builds a `WireEvent` by reading *named allowlisted keys* from the hook JSON. Unknown fields (including the prompt, the message body, the transcript path) are simply never read. A new field added upstream can't leak, because nothing copies it.
- For `Notification` events, the relay classifies the message locally (e.g. "this looks like a permission prompt") and forwards *only the classification*, never the message text.

Because `MonitorState` (what gets persisted) is likewise built only from these metadata fields, `state.json` structurally cannot contain your content either. The smoke run confirms this end-to-end: a relayed event carrying a secret prompt shows up as 🔴, and the secret appears **zero** times in the state file.

The optional parent-session ID is retained as ordered metadata evidence. It is
length- and control-character-bounded but otherwise intentionally opaque; AISM
does not parse content from it or infer it from local transcript structure. V4
also persists a conflict bit so incompatible exact links remain ungrouped.

## The path an event takes

```mermaid
sequenceDiagram
    participant CC as Local agent client
    participant R as aism-relay (short-lived)
    participant S as EventSocketServer
    participant ST as SessionStore actor
    CC->>R: run hook, pipe JSON to stdin
    R->>R: HookEventMapper.wireEvent → allowlist redaction + PID/TTY enrichment
    R->>S: one NDJSON WireEvent line over the 0600 unix socket (hard 1s deadline)
    R-->>CC: exit 0 (always, bounded, fast)
    S->>S: bound size · rate-limit · decode · re-validate schema
    S->>ST: store.apply(SessionEvent)
    ST->>ST: reduce → revise → yield to UI stream
    ST-->>ST: coalesced write-behind (flush on shutdown)
```

Two things worth noting: the relay **always returns 0 fast** (offline, garbage input, no server — never blocks Claude Code), and the receiver **re-validates** everything even though the relay already did (defence in depth on an untrusted channel).

## Channel security

- **Unix domain socket, not TCP.** The socket defaults to `~/.config/ai-session-monitor/events.sock`. There is no network port, no remote access. Since 2026-08-03 the installed hook commands carry the path explicitly as `--socket <path>` instead of relying on both sides deriving the same default: sender and receiver used to compute it independently from the same formula and agreed only by coincidence, so any configuration that moved the socket separated them silently. The installer refuses a path that does not fit `sockaddr_un.sun_path` (`UnixSocketPath.fits`, 104 bytes) rather than writing a hook that can never connect.
- **Owner-only, created that way.** The socket is bound under `umask(0o077)` and then `chmod 0600`, so there is no window where another user could connect. Its parent directory is `0700`.
- **Bounded input with loss-aware overflow.** The receiver caps payload size, hard attempts, valid processing rate and per-connection read time. Schema-valid overflow is deferred to the owner-only spool; diagnostics separate `deferred`, `droppedInvalid`, `droppedCapacity` and `applied`.
- **Known types only.** Only the eight normalized lifecycle events, canonical provider IDs and schema version 2 are accepted; anything else is dropped and counted in diagnostics.
- **Loopback OTLP receiver, authenticated from the headers.** The optional OTLP/HTTP channel (`OTLPHTTPReceiver.swift`) binds `127.0.0.1` only, on the fixed port 43183 (`--otlp-port`, `0` disables it). It holds at most 16 connections (`maxConnections`), gives each 5 s to finish its headers and 15 s in total, and closes an overrun connection without an answer. When all 16 are open, the oldest one still waiting for its headers gives its slot to the newcomer; only when every slot is past its headers is the newcomer closed. Both cases count as `droppedCapacity`. Idle connections without the token therefore cannot lock the exporter out. Residual risk: a local process that reconnects faster than the exporter can still crowd it out between two of its own evictions; it never gets a request through without the token. It reads at most 16 KiB of request line and headers and decides method, path, bearer token, content type and declared length from them alone; only an accepted request has its body read, and only up to the declared length, which may not exceed the parser's 1 MiB. A missing Content-Length is answered `411`; a repeated, list-valued or non-numeric one is ambiguous framing and answered `400` (RFC 7230 §3.3.2), never resolved by last-writer-wins. A wrong token is answered `401` without a body byte being buffered. The token is compared in constant time (`constantTimeEquals`), so response timing does not reveal how much of a guess was right. The token lives as long as one bind: each start makes a fresh value and writes `otlp-install-token` only once the listener is ready. Quit, SIGTERM/SIGINT and a listener failure after ready stop the receiver, take AISM's managed `[otel]` block out of Codex's `config.toml` (`ProviderIntegrationManager.removeCodexOTelBlock`, which touches no hooks and leaves a foreign `[otel]` table alone) and delete the token file; a reconcile without a live receiver removes the block as well. `stop()` also closes every open connection and accepts none afterwards; a request whose body had fully arrived before it may still finish its write into the store. `aism serve` withdraws the same way as the app, on its signal exit and on a listener lost after ready. Every start holds the state lock before it touches OTLP (`ServerHost` takes it first), so a token file beside the state belongs to an AISM that is gone: app and CLI delete it at once, before any bind, whether the port is `0`, the bind fails or the app's automatic provider setup is off, and a reconcile without a receiver takes the stale block out. The lock covers one state file while the token file sits in its directory, so two AISM hosts with different state files in one directory are unsupported. Residual risks: a crash skips the cleanup, so the old block stays until the next start that reconciles (with automatic provider setup off it stays, pointing at a dead token); Codex sessions started before an AISM restart keep the old token, and the new receiver refuses their records (lost evidence, never a wrong status). The port is per machine, not per user. Under fast user switching the second user's AISM cannot bind it, starts without the OTLP channel and removes the managed block from that user's Codex configuration at its next reconcile, so it does not keep posting to the first user's receiver. Moving to a per-user port changes the endpoint already written into existing provider configurations and needs a migration decision.
- **Separate health frame.** `healthProbe`/`healthProbeResult` carry only a random nonce. They are answered before the provider-event path and cannot create sessions, increment event counters or write state.

## Running provider CLIs

AISM starts a provider's own CLI for version probes, status commands
(`claude auth status`, `codex login status`), the Codex limit read
(`codex app-server`, `account/rateLimits/read`, only during a usage refresh,
5 s to answer, its whole process group always terminated within about 3 s more; ADR-021 amendment
2026-10-07) and the browser
sign-in (`grok login`, `mimo providers login`, ...). A binary planted in a shared user
directory must not win over the provider's own install and run as a child of
AISM, so resolution is a vetted policy (`ExecutableResolutionPolicy`,
`Sources/InstallerKit`; X1 review, finding 2):

- The provider's own directory is searched first (for example
  `~/.mimocode/bin`, `~/.grok/bin`), then the process `PATH`, then the shared
  install locations. Empty and relative `PATH` entries are ignored.
- A candidate must be a regular file after following every symlink, owned by
  the user or root, writable by nobody else, in directories that are owned by
  the user or root and not writable by others.
- The child's `PATH` is the executable's directory, the vetted directory of the
  runtime a `#!/usr/bin/env <runtime>` script needs (npm CLIs use `node`) and
  `/usr/bin:/bin:/usr/sbin:/sbin`. Shared user directories are not on it.
- A login that ignores SIGTERM is killed (SIGKILL after a 2 s grace) on timeout
  and on cancel. The balance response body is read as a stream and cut at 64 KB.

Residual risks, accepted on purpose:

1. Only the immediate directory of the executable and the directory of its
   symlink target are vetted, not every ancestor. Realistic Mac layouts are safe
   (home, `/opt/homebrew`, `/usr/local`); a sticky world-writable ancestor such
   as `/tmp` or a shared `/Users/Shared` tree would not be caught.
2. The gap between resolving a path and executing it is closed only by the
   directory rules: changing the file in between needs write access to a
   directory the policy already requires to be closed to others.
3. A directory may be group-writable if its group is `admin` (gid 80). Homebrew
   creates `/opt/homebrew/bin` as `drwxrwxr-x user:admin`, so refusing it would
   drop every Homebrew-installed CLI. Any other group-writable directory is
   refused. Admin users are already trusted on a single-user Mac.
4. `aism launch` (`Sources/AISMCLI/main.swift`, the `codex app-server` and
   `kimi acp` launcher) keeps the user's full environment on purpose: the
   operator starts the provider interactively and expects their own `PATH`,
   proxy and credentials variables. It still resolves the executable through the
   vetted policy; only the child environment is the user's own.

## Diagnostics report export

The diagnostics window (menu, Option held: "Diagnosebericht (Support)…") can
copy its report to the pasteboard or save it to a file the user picks. Neither
happens without that click, and nothing is sent anywhere. The text is not a
dump of the window: `DiagnosticsExport` (`Sources/UIModel`) builds it from an
explicit allowlist of sections and row labels, and a row or section that is not
listed stays out. The header carries only app version, build, source revision
and state, OS version and architecture. Every exported value is redacted: the
user's home directory is written as `~`, other `/Users/<name>` paths, e-mail
addresses, `Bearer` credentials and unbroken runs of 32 or more key-like
characters are replaced by `<entfernt>`. Prompt and response text, window
titles, session working directories, tokens, API keys and account names are not
inputs of the export at all.

## Single instance & clean lifecycle

- **One writer, guaranteed.** The app *is* the server. [ServerHost](../modules/server-host.md) takes an atomic `flock` on a lock file before binding; a second app (or a stray `aism serve`) on the same socket/state fails with `alreadyRunning`. This makes "two processes clobbering `state.json`" impossible — not merely unlikely.
- **Clean teardown.** App and signal paths close and drain socket ingestion, quiesce all host pumps, flush the store and only then release the writer lock. A failed flush produces a non-clean shutdown result instead of a silent exit 0.
- **Revisioned write-behind persistence.** UI publication does not wait for encoding. The default two-tier coalescing window (30 s for routine updates, 0.25 s for critical transitions) is closed by explicit maintenance and shutdown flushes; a hard kill can lose at most 30 s of routine freshness (0.25 s for critical transitions) and startup marks recovered live sessions stale. Retries use 1–60 second backoff.

## Failure & recovery posture

- **Corrupt persistence is preserved, not trusted.** An unreadable/undecodable `state.json` is backed up to a `…corrupt-<uuid>.json` sidecar and replaced by an empty store, which re-reconciles from live hooks. A `state.json` written by a newer AISM is not damage: it is moved aside unchanged as `…newer-schema-v<N>-<uuid>.json` and reported as such. Sidecars are bounded to the newest five per kind. See [persistence.md](../modules/persistence.md).
- **Nothing from disk poses as live.** On startup every loaded `live` session is downgraded to `stale` until re-confirmed (see [state-model.md](state-model.md), rule 7).
- **The relay degrades to a no-op, never an error.** A dropped status update is corrected by the next event; it never surfaces to the calling agent client.

### Error strategy per external dependency

Every boundary AISM depends on is local, and each one has an explicit time
bound plus a defined fallback. The table names the code that enforces it.

| Dependency | Timeout | Retry / fallback | Degradation |
|---|---|---|---|
| Provider → relay executable | n/a, the provider's own `exec` | hooks name the stable copy beside the socket, synced on every health check and restored from a held descriptor if the bundle is deleted (`StableRelay.swift`); an ineffective repair is recorded once per day (`IntegrationGuardian.swift`) | without a target no hook evidence arrives; health reports `brokenTarget` above any visible rows |
| Relay → event socket | one `MonotonicDeadline`, 1 s total, covers the listener check, input and send (`Relay.swift`, `SocketClient.swift`) | on failure the helper drops the event without writing it | relay always exits 0; the agent client is never blocked |
| Event socket → server | `SO_RCVTIMEO`/`SO_SNDTIMEO`, default 5 s per connection (`EventSocketServer.swift`) | only the running receiver can spool valid overflow | stalled reads release the worker, counted in diagnostics |
| Spool → store | per-drain budget, host pump every 60 s (`HostPumps.swift`, `SpoolDrainer.swift`) | atomic rename plus a 512-entry dedup window, so a crash mid-drain cannot double-apply | events arrive late, never twice, never as live |
| Health probe | absolute deadline, default 1 s across connect/write/read (`HealthProbe.swift`) | none; the probe is a status question, not a data path | reports `timeout`/`connection_failed` instead of guessing `ok` |
| Local OTLP receiver (loopback) | 2 s bind readiness, 16 KiB header cap checked before any body byte, at most 16 open connections, 5 s header and 15 s connection deadline, per-connection cancel (`OTLPHTTPReceiver.swift`) | none; the channel is optional and additive | absent receiver simply yields no OTLP evidence |
| Accessibility / WindowServer | 50 ms per call, 500 ms per scan, depth-5 cap (`AXTypes.swift`, `AXClient.swift`) | no retry; `cannotComplete` maps to `.timedOut` | correlation returns `ambiguous`, which never auto-activates a window |
| Local session files | bounded reads (64 KB tail, first `session_meta` line only) | none; unreadable or unparsable files are skipped | the session keeps its hook-derived status instead of a guessed one |
| `state.json` write-behind | 30 s routine / 0.25 s critical coalescing window | retry backoff 1, 2, 4, 8, 15, 30, 60 s (`SessionStore.swift`) | a hard kill loses at most 30 s routine / 0.25 s critical freshness (startup marks recovered live sessions stale); a failed flush produces a non-clean shutdown result, not a silent exit 0 |
| Account balance lookup (ADR-021) | 10 s request and resource timeout, 64 KiB body cap (`AccountBalanceClient.swift`) | one delayed retry per failed pass while a surface is open, no budget and no jitter (`AccountsModel.swift`); HTTPS only, six allowlisted hosts, redirects refused | a failed check reports `checkFailed` and the row keeps the last-known value, never a guessed live number |

**Why there is no circuit breaker.** A circuit breaker exists to stop hammering
a shared remote service that is failing for everyone. Every dependency above is
local except the account-balance lookup: one authenticated GET to an
allowlisted host, issued only while the usage overview or settings is open and
gated by that surface. A breaker adds nothing there, because the call is
user-gated rather than looped, already carries a 10 s deadline, retries once,
and fails closed to the last-known value. The equivalent protection everywhere
else is a deadline. The helper drops an undeliverable event. The business-level fallback throughout is the project's first rule,
degrade to `unknown`/`ambiguous` rather than present a guessed state as live.

## Everything is local

No telemetry and no cloud backend. Session processing happens on your machine. Logs and persistence never contain prompts, answers, secrets, or full observed text. The only product requests are the documented account-balance lookups in [ADR-021](adr-021-provider-accounts-and-quota-sources.md): six fixed hosts (`api.deepseek.com`, `api.moonshot.ai`, `openrouter.ai`, and for the opt-in organization method of the amendment 2026-10-08 `api.anthropic.com`, `api.openai.com`, `management-api.x.ai`), the user's own key, and only while the usage overview or settings is open. Keys for accounts without such an endpoint stay in the Keychain and are not sent. The explicit Support button opens the public issue page in the default browser.

## Lokale Sessionquellen

Was gelesen wird: `~/.claude/sessions/<pid>.json` (nur `pid`, `sessionId`, `cwd`, `startedAt`), `~/.claude/projects/<slug>/<id>.jsonl` (nur die letzten 64 KB, davon nur `type`, `timestamp`, `stop_reason`, `role`, `isSidechain` und Content-Block-Typen), `~/.codex/sessions/**/rollout-*.jsonl` (erste begrenzte `session_meta`-Zeile: nur `id`, `cwd`, `timestamp`, `parent_thread_id` und Vorhandensein von `source.subagent`; getrennt davon begrenzter Tail für Ereignistypen) und `~/.kimi-code/session_index.jsonl`.

Was **nicht** gelesen wird: `~/.claude/ide/*.lock`. Die Datei enthält ein Zugriffstoken; jeder JSON-Parse würde es in den Speicher holen. Ebenso wird das `name`-Feld der Sessionregistry nicht dekodiert, weil seine Herkunft nicht vertraglich zugesichert ist.

Die Grenze ist typgetragen: die Parsefunktionen geben Werte zurück, die Text strukturell nicht ausdrücken können, und ein `Mirror`-basierter Test schlägt fehl, sobald jemand ein freies Textfeld ergänzt.

## Quit and restart

Closing the panel leaves the monitor running. Quitting stops the listener.
Providers may still invoke installed commands. The session relay checks the
listener before reading hook input. A missing or unresponsive host means
the relay drops that event. Status-line integrations can still run an
existing user command without recording AISM usage while the host is down.
Without a wrapped command, AISM leaves the footer blank until the host
returns. Producing the usual minimal line would require reading session input.
A quit between the health reply and delivery may drop an in-flight hook.
The helper never saves it for later delivery.

The running host retains its owner-only overflow file
(`<socket>.spool.ndjson`, mode 0600, default limit 1 MiB) for accepted
events beyond its processing budget. Startup can drain entries left by
older helpers. A fresh listener accepts new events without reinstalling
hooks. Recovery may also observe current provider-maintained local state.
An offline hook event has no delivery guarantee. The UI must treat
unconfirmed recovered sessions as stale. Clearing data commits the empty
primary state before sidecar cleanup.
