# Usage data source analysis — external endpoint research vs. implemented local channel

**Date:** 2026-08-18
**Status:** analysis complete; follow-up G1 (Codex window percentage and
reset) implemented the same day
**Compared against:** external analysis „KI-Nutzung programmatisch abfragen:
API-Kosten vs. Abo-Guthaben" (verified 2026-08-18 against provider docs and
tool sources; operator-provided)
**Related:** usage design spec,
[ADR-020](../architecture/adr-020-session-usage-channel.md),
rollout plan

## Question

How should AI Session Monitor display usage limits for subscriptions and
costs for API accounts? The external analysis surveys every known programmatic
source (official APIs, undocumented endpoints, local files, third-party
tools). This document reconciles it with the feature implemented on
`feat/session-usage-display` and picks the best path.

## The two approaches

**External analysis, main road (TEIL B):** call undocumented usage endpoints
with the user's OAuth/session credentials — Anthropic `/api/oauth/usage`
(Claude Pro/Max window percentages), ChatGPT `wham/usage` (Codex windows),
Grok `cli-chat-proxy` billing — cached at ≥ 300 s, with confidence/ToS-risk
fields per adapter.

**Implemented feature (ADR-020):** read only what the provider CLIs already
persist locally — Claude transcript `message.usage` lines and Codex rollout
`token_count`/`rate_limits` events — attribute them per session, price API
usage against a static versioned table, and never touch the network or any
credential store.

## Side-by-side

| External proposal | Implemented? | Verdict |
|---|---|---|
| Anthropic Admin API (usage/cost reports) | No | Correctly skipped: org-only, unusable for individual accounts (the external doc's own finding 0.1#4), and a network call against core rule 2 |
| OpenAI org cost API / xAI Management API | No | Same: network + admin/management keys; account-level figures with no per-session attribution |
| Claude OAuth usage endpoint (`/api/oauth/usage`) | No | Correctly skipped: the external doc itself documents the Feb 2026 Anthropic ToS change — consumer OAuth tokens are for Claude Code/claude.ai only. A published product cannot build on this, and AISM never reads credentials |
| Codex `wham/usage` endpoint | No | Skipped for the same structural reasons (undocumented endpoint + session token); its local equivalent is implemented instead |
| Codex **local** rate-limit parsing (external E6/B2: „der robusteste überhaupt") | **Yes** — and extended | Implemented: cumulative `total_token_usage`, `plan_type` derivation. **New finding (verified 2026-08-18, 501 events):** `rate_limits.primary` additionally carries `used_percent`, `window_minutes`, `resets_at` — the real subscription window data, locally, ToS-neutral (follow-up G1) |
| Claude local transcript parsing (ccusage-style, external B1 „ToS-unkritisch") | **Yes** | Implemented with per-model attribution; the external doc confirms this is a proxy metric for Pro/Max — exactly why the strip labels it „seit Beobachtungsstart" and never invents window percentages |
| Grok local token logs (`unified.jsonl`) | Not yet | Stage-1 scope was Claude + Codex; the external doc's local path is the candidate for the Grok provider stage (G2) |
| Passive headers (`anthropic-ratelimit-unified-*`, `x-codex-*`) | n/a | AISM performs no model calls; the persisted form of the `x-codex-*` family is exactly what the Codex extractor reads |
| Polling ≥ 300 s / cache TTL / 429 handling | n/a | Endpoint-only concerns; the local channel has none of them |

## What the external analysis confirms about the implementation

1. **Order and method:** recommendation E6 is literally the implemented
   architecture — Codex local parser first (ToS-neutral, no network), Claude
   local logs, Grok later. The external doc calls the local Codex path the
   most robust of all.
2. **Claude window percentages are not locally obtainable** (as of
   2026-08-18): the statusline `rate_limits` field was unstable (issues
   #40094/#45133), and the only real source was the ToS-conflicting OAuth
   endpoint. *Superseded 2026-09-05:* Claude Code now documents
   `rate_limits.five_hour`/`seven_day` as a regular status-line field; AISM
   reads it through the `aism statusline` bridge (ADR-020 amendment).
3. **Fallback-as-primary:** E7 wants local log parsing as the fallback layer
   for every endpoint adapter. The implemented feature makes that layer the
   only layer, which removes everything the fallback exists to survive
   (endpoint breakage, throttling, credential handling).
4. **Reset times are never computed:** the implemented channel displays a
   provider value (`resets_at`, once G1 lands) or nothing — matching their
   rule 4.

## Gaps the external analysis reveals

- **G1 — Codex window percentage and reset (implemented 2026-08-18).**
  `rate_limits.primary` in rollout `token_count` events carries
  `used_percent` (float), `window_minutes` (int, observed 300 = 5 h and
  10080 = 7 d) and `resets_at` (int, epoch seconds); verified on the
  reference machine across 501 events (`secondary` was empty for this
  account). The Codex extractor decodes the three numeric fields into a
  fail-closed `UsageWindow` (out-of-range values drop the whole window) and
  the board strip renders „x % verbraucht · Reset dd.MM. HH:mm" exactly as
  reported — no network, no credentials, no computed resets.
- **G2 — Grok local tokens (later provider stage).** `unified.jsonl`
  `shell.turn.inference_done` token fields, same local discipline; own stage
  per the rollout plan. Data is present on the reference machine
  (`~/.grok/logs/unified.jsonl`, ~3 MB verified 2026-08-18), so the stage is
  verifiable when it starts.
- **G3 — OAuth/wham/management endpoints (rejected, recorded).** They would
  deliver account-level window percentages for Claude, but they require
  network calls (core rule 2), credential reads (privacy boundary), and —
  for Anthropic — formally violate consumer ToS, which the external doc
  itself flags as „keine tragfähige Basis" for a published product. They
  remain out of scope unless those rules change by explicit operator
  decision.
- **G4 — confidence/tos_risk fields (not adopted).** The external fields
  exist to grade unreliable third-party endpoints. The local channel is
  uniform: the provenance is already communicated by the scope label
  („seit Beobachtungsstart" vs. „Session-Gesamt"), and the ToS risk is
  structurally zero. Adding fields that can only hold one value would be
  decoration.

## Efficiency and effectiveness

**Effectiveness (information value).** The endpoint road's only advantage is
the account-level Claude window percentage — bought with ToS conflict,
credential access, throttling, and endpoint fragility, and it still cannot
answer the question this product exists for: *which* of the running sessions
consumes what. The local road answers the per-session question exactly
(something no endpoint provides at all) and, with G1, also the Codex window
percentage. For Claude subscriptions the window stays server-side; the
strip says so instead of guessing.

**Efficiency (cost to run).** The local channel reuses the existing 1 s/15 s
scan clock and reads only appended bytes; it has no polling discipline, no
cache invalidation, no 429 handling, no credential storage, and works
offline. The endpoint road needs per-adapter polling ≥ 300 s, stale-cache
logic, token refresh and breakage monitoring — for strictly less
per-session information.

**Robustness.** Undocumented endpoints change without notice (the external
doc's own reliability matrix caps them at 0.7–0.9 and documents active
breakage in the statusline field). Local files are what the CLIs themselves
persist; they are as durable as the CLI's own state.

**Verdict.** The implemented local channel is both more efficient and, for
this product's per-session question, more effective. The one worthwhile
addition from the external research is G1.

## Best path

1. **Keep the implemented baseline** (`feat/session-usage-display`):
   per-session local consumption, static price table, account-mode setting
   with Codex derivation.
2. **G1, done 2026-08-18:** the Codex extractor decodes
   `rate_limits.primary.{used_percent, window_minutes, resets_at}` into a
   fail-closed `UsageWindow`; the strip shows percentage and reset time as
   reported, never computed. Spec and known-limitations are updated.
3. **G2 later:** Grok local token stage after real acceptance of the
   current scope.
4. **Keep G3 out of scope** — recorded here and in known-limitations so it
   is not re-proposed as an obvious improvement.
5. **Finish Stage 5** of the rollout plan: real acceptance on the reference
   machine, including the operator's subscription-login check.
