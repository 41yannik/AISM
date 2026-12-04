# ADR-013 — Local Unix-socket IPC and structural privacy boundary

**Status:** accepted for the technical pre-RC
**Date:** 2026-08-13
**Scope:** Relay, socket, spool, local session sources and the persisted state

## Context

Hooks and OTLP are received from processes the user runs on their own Mac.
Prompts and answers must never leave the relay, and the channel must stay safe
against every other local process of the same user. A filter that tries to
strip sensitive fields is the wrong guarantee: it fails when a new field
appears upstream.

## Decision

1. The privacy boundary is structural, not a filter. `WireEvent` has no field
   that can hold prompt, answer or transcript text; the relay reads only named
   allowlisted keys, so unknown fields are never copied. `MonitorState` is
   built from the same fields and therefore cannot contain content either.
2. The transport is a Unix domain socket, not TCP. The socket defaults to
   `~/.config/ai-session-monitor/events.sock`; since 2026-08-03 installed hook
   commands pass the path explicitly as `--socket <path>`, and the installer
   refuses a path that does not fit `sockaddr_un.sun_path`.
3. The socket is owner-only: bound under `umask(0o077)` then `chmod 0600`,
   with a `0700` parent directory.
4. Input is bounded with loss-aware overflow: payload size, hard attempts,
   valid processing rate and per-connection read time are capped. Schema-valid
   overflow is deferred to the owner-only spool; diagnostics separate
   `deferred`, `droppedInvalid`, `droppedCapacity` and `applied`.
5. Only the eight normalized lifecycle events, canonical provider IDs and
   schema version 2 are accepted; anything else is dropped and counted.
6. A separate health frame (`healthProbe` nonce) is answered before the event
   path and cannot create sessions, increment counters or write state.
7. Single writer is guaranteed: the app is the server and takes an atomic
   `flock` on the lock file before binding. Teardown drains ingestion, quiesces
   pumps, flushes the store and only then releases the lock.
8. There is deliberately no circuit breaker. Every dependency is a local file,
   socket or macOS API; the equivalent protection is a hard deadline plus the
   spool, with the business-level fallback of degrading to `unknown`/`ambiguous`.

## Privacy boundary

Local session sources read only bounded allowlisted fields: the Claude
`pid`/`sessionId`/`cwd`/`startedAt`, a 64 KB bounded transcript tail, the first
bounded Codex `session_meta` line, and the Kimi session index. They never read
`~/.claude/ide/*.lock` (contains an access token) or the registry `name` field.

## Consequences

- A new field added upstream cannot leak, because nothing copies it.
- A relay always exits 0 quickly and never blocks the calling client.
- Corrupt or wrong-version state is preserved to a sidecar and replaced by an
  empty store that re-reconciles from live evidence.

## Revisit

Revisit the allowlist and socket derivation if a provider adds a lifecycle
channel with a genuinely new metadata field.
