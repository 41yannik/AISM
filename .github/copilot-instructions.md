# AISessionMonitor review instructions

Review pull requests for functional correctness, privacy, concurrency safety, migration safety, and test coverage. Prefer actionable findings over style-only comments.

## Product invariants

- Correctness is more important than integration breadth. Never present uncertain, ambiguous, or stale evidence as an exact live status.
- Prompt text, answer text, raw notification text, and persistent full window titles must never cross the allowlisted relay boundary.
- Session processing stays local. Product network calls are restricted to two explicit opt-in surfaces: (1) the ADR-021 balance allowlist (`AccountBalanceEndpoint.allowedHosts`): `api.deepseek.com`, `api.moonshot.ai`, `openrouter.ai`, `opencode.ai` (exact path `/inference/go/v1/usage`, no query/fragment, redirects refused), and for the opt-in organization method `api.anthropic.com`, `api.openai.com`, `management-api.x.ai`, `api.cursor.com` plus the OpenRouter management key on `openrouter.ai` (amendments 2026-10-08 and 2026-11-25), plus the one-time OpenRouter OAuth PKCE key exchange (`openrouter.ai/api/v1/auth/keys`), using a user-entered key only while the usage overview or settings is open; and (2) the ADR-027 opt-in, strictly user-triggered update check (`UpdateCheckEndpoint.allowedHost` = `aisessionmonitor.yannik-h-huber.de`, exact path `/latest.json`, ephemeral HTTPS with fixed neutral `User-Agent` and suppressed `Accept-Language`, no cookies/cache/telemetry/version/OS headers, Ed25519 signature verification, fail-closed, no launch or background polling). Flag any other network call, telemetry, analytics, or cloud dependency. Keys for accounts without a documented endpoint are stored and not sent.
- Ambiguous window matches must never activate a window automatically. The one exception (owner decision 2026-10-16): a click may raise the window the user picked for that session earlier, after that jump was verified, while it is still among the fresh candidates. The pick lives in memory only and any other verdict drops it (docs/architecture/overview.md).

## Architecture invariants

- `DomainCore` remains pure, deterministic, and independent of AppKit and concurrency infrastructure.
- `UIModel` contains testable presentation logic and must not import AppKit.
- `AppCore` coordinates application state on the main actor without owning platform UI.
- `AppKitUI` remains thin and delegates behavior to lower layers.
- Mutable monitor state flows through the `SessionStore` actor and the ordered ingestion path.
- Weaker or older evidence must not override fresher, stronger evidence.
- Persistence format changes require an explicit migration and backward-compatibility tests.

## Review focus

- Look for event reordering, actor-isolation violations, detached tasks, races during shutdown, and non-idempotent lifecycle transitions.
- Check timestamp precision, monotonic tie-breaking, PID reuse, sleep/wake recovery, stale-state handling, and source-fusion precedence.
- Check file and socket permissions, unbounded input, unsafe logging, sensitive fixtures, and accidental user-specific paths.
- Require tests for changed behavior. Source changes under `Sources/` should normally include corresponding changes under `Tests/`.
- Require documentation updates when public behavior, commands, architecture, persistence, packaging, or privacy guarantees change.
- Treat build warnings as failures and verify the complete Swift test suite remains green.
