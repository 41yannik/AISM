# ADR-011 — Codex tracking channels and fail-closed activation

**Status:** accepted for the technical pre-RC
**Date:** 2026-08-09
**Scope:** Codex lifecycle ingestion, local configuration, diagnostics and fusion rollout

## Context

Codex can expose lifecycle evidence through native hooks, a controlled App
Server, OpenTelemetry, rollout files and process identity. These channels have
different authority, latency, failure modes and privacy surfaces. Treating
configuration as proof of delivery or combining all signals as equally strong
can produce a falsely confident live status. Hook and App-Server payloads may
also contain commands, messages, reasons, URLs, form schemas and transcript
paths that AISM must never retain.

The installed reference version for this decision is Codex CLI `0.144.1`. Its
locally generated experimental App-Server schema and the official Codex Hooks,
App Server and configuration documentation establish the structural contract.

## Decision

1. Native Codex hooks are the primary passive live channel. AISM owns only
   handlers named `aism-session-monitor` in `~/.codex/hooks.json`; it preserves
   all foreign data, writes atomically with owner-only permissions and never
   overrides `[features] hooks = false` or a Codex trust decision.
2. A configured hook is `configuredUnverified` until matching hook evidence is
   observed. Configuration and delivery are different facts.
3. The Codex App Server is a controlled channel only. AISM observes it when
   AISM launches the process and decodes fixed method names, IDs, thread IDs,
   enum statuses and request classes. It does not claim to passively observe
   unrelated Codex clients.
4. OTel is an independent confirmation/recovery channel. A foreign exporter is
   never overwritten and does not prevent native-hook installation.
5. Rollout files and process identity provide bounded recovery and liveness,
   never inferred approval, question or error states. Open-file discovery is
   capped, time-bounded, rooted below `~/.codex/sessions` and requires the same
   limited `session_meta` validation as the fast date scan.
6. Sensor authority is controlled runtime → native hook → OTel → local
   recovery → process liveness. Weaker or older evidence cannot erase a fresh
   exact input request. Equal-strength conflict projects to `unknown`.
7. Channel health is additive public diagnostics. The normal board retains its
   stable status vocabulary and does not expose provenance noise.
8. The persisted `MonitorState` schema does not change. The legacy and shadow
   projections remain rollback paths. Fusion cannot become the default until
   100 redacted real Codex runs, seven new conflict-free Codex shadow days, no
   falsely confident status and a passed privacy review are documented.

## Privacy boundary

Only fixed lifecycle classifications, opaque bounded IDs, provider/thread
identity, timestamps and existing allowlisted workspace metadata may cross the
ingestion boundary. Prompt and response text, tool input, command text,
messages, reasons, URLs, form schemas, permission-detail paths and transcript
paths are discarded before a domain event exists. No new network transport,
telemetry destination or third-party dependency is introduced.

## Consequences

- Codex live tracking remains available when OTel is blocked, but diagnostics
  show the missing confirmation channel as degraded.
- OTel-only tracking remains degraded because the primary passive channel is
  absent.
- Hook trust cannot be inferred from a matching file; users may need to approve
  a changed definition in Codex.
- End recovery remains necessary even though Codex has `SessionEnd`, because
  delivery may be delayed or lost and the documented idle path can defer it.
- The final fusion-default change is intentionally absent from this decision's
  implementation until the real-world gates pass.

## Revisit

Revisit after the Codex CLI/TUI, IDE and controlled App-Server acceptance
matrix is complete and the provider-filtered shadow command proves all rollout
gates on post-implementation data.
