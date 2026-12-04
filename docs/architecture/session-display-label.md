# Session display label (chat under project)

Normative privacy and product policy for the optional **chat / thread label**
shown under the project name in the rail hover card. Implementation lives in a
separate allowlisted path (named provider title fields only), not in the
structural SessionSourceKit turn-phase vocabulary.

Related: [panel-ui-design](panel-ui-design.md), [SessionSourceKit](../modules/session-source-kit.md),
[UIModel](../modules/ui-model.md), plan
2026-08-07-hover-chat-title.

## Principles

1. **Correctness over coverage.** If the title is missing, ambiguous, fails
   bounds, or fails join, show nothing. Never invent a title from the first
   user message. Never guess across sessions in the same project.
2. **Dedicated title fields only.** The label is allowlisted operational
   metadata (like a truncated workspace path), not conversation content,
   **iff** the field is a dedicated title key and the value passes the
   sanitizer.
3. **Never use as Chat:**
   - `firstPrompt` / first user message / chat bodies
   - `history.jsonl` `display` (raw prompt / command)
   - full `session_summary` narratives
   - Claude roster `name` when `nameSource` is `derived` (e.g. folder-N shapes)
   - window-title scraping or session UUID as the chat line
4. **Structural vocabulary stays string-free.** Title readers and
   `SessionDisplayLabel` types must not widen `TurnPhase` / `ObservedSession`
   phase types so `SchemaShapeTests` stay meaningful.
5. **Privacy boundary hard.** No prompt/answer/tool_input/transcript body for
   this feature. Persistence (if any later) stores only the sanitized string
   plus provider session id, never home-directory paths in user-visible UI.

## Assignment rule

```text
SessionKey(provider, providerSessionID)
  → provider-specific allowlisted reader
  → optional SessionDisplayLabel { text, source, observedAt }
  → only if validate(text): length 1…80, single line, no control chars
  → cache[storageKey]
  → hover: one line directly under the project name, capped at 48 characters (middle cut)
```

## Sanitizer bounds

| Rule | Value |
|---|---|
| Max length | **80** (UTF-16 units; product default for implementation) |
| Empty after trim | reject (`nil`) |
| Newlines / multiline | reject |
| Control characters | reject |
| Over max | reject (no silent mid-title clip in v1 policy) |
| Accept | single-line, non-empty, within max after trim |

## Allowed fields (v1)

| Provider | Source | Field | Join key | Notes |
|---|---|---|---|---|
| **Claude Code** | `~/.claude/projects/<slug>/<sessionId>.jsonl` | last event `type == "ai-title"` → `aiTitle` | `sessionId` == `providerSessionID` | Model-generated short title; **not** raw prompt. Prefer **last** title in the bounded tail window. Decode only `type` / `aiTitle`. |
| **Grok** | `~/.grok/sessions/<url-encoded-cwd>/<session_id>/summary.json` | `generated_title` | `session_id` == active roster id | Dedicated generated title field. Decode only that key; ignore `session_summary`. |
| **Codex** | `~/.codex/session_index.jsonl` | `thread_name` | index `id` == `providerSessionID` (exact) | Short thread labels; same sanitizer. Prefer index only; do not open rollout bodies for titles. |

## Forbidden fields / sources

| Provider | Source / field | Why forbidden |
|---|---|---|
| Claude Code | `sessions-index.json` → `firstPrompt` | Raw prompt |
| Claude Code | `~/.claude/history.jsonl` → `display` | Raw prompt / command |
| Claude Code | roster `name` with `nameSource == derived` | Folder-N style, not chat title |
| Claude Code | roster `name` without proven user/ai title source | Provenance not contractual (local source already leaves `name` undeclared) |
| Grok | `session_summary` | Free-text narrative |
| Grok / Claude / Codex | message bodies, tool inputs, transcript content blocks | Conversation content |
| Codex | rollout `*.jsonl` bodies for titles | Prefer index; no body scan for v1 |
| Any | Window title scrape | Not a dedicated title field; privacy risk |

## Join keys (summary)

| Provider | Join |
|---|---|
| Claude Code | Transcript `sessionId` / path segment equals `providerSessionID` |
| Grok | Directory / summary `session_id` equals active roster session id |
| Codex | `session_index.jsonl` row `id` equals `providerSessionID` **exactly** (no fuzzy UUID join) |

## Hover placement

As shipped (2026-09-05), without and with a known label:

```text
AISM
STATUS  arbeitet | fertig …
KI / Sitzung / Fenster
```

```text
AISM
Chat-Titel hier, eine Zeile, ≤ 48 Zeichen, Mitte gekürzt  ← only if known
STATUS …
```

| Rule | Value |
|---|---|
| UI label | **Chat** (German user-facing copy) |
| Placement | Immediately under the project name, one line, `PanelViewModel.chatTitleCharacterCap` = 48 with a middle cut |
| Missing title | **Omit the whole line** (no “—”, no UUID, no placeholder that looks like a chat name) |
| Parallel ordinals | Existing `· 1` hints remain separate; they are not the human chat title |
| Board table | Optional follow-up; out of v1 unless trivial once hover works |

`PanelViewModel` keeps free-text chat ids and unallowlisted hints out of the
hover. Project remains the last path component of `workspaceRoot ?? cwd`.

## Discovery (measured on reference install)

Counts from research evaluation **2026-08-07**, re-checked same day after
filter refinement (top-level Claude session transcripts only, no `subagents/`).

| Provider | Metric | Plan baseline | Re-check |
|---|---|---|---|
| Claude Code | top-level `projects/<slug>/*.jsonl` with ≥1 `ai-title` | 144 / 203 (~70.9%) | **145 / 204 (~71.1%)** |
| Grok | non-empty `generated_title` in `summary.json` | 84 / 84; p50 length ~43 | **85 / 85**; p50 length ~43 |
| Codex | named `thread_name` in `session_index.jsonl` | 91 named threads | **91 / 91** rows with non-empty `thread_name` |
| Claude Code live roster | `nameSource` | sample `derived` (folder-N) | **2** live files, all `nameSource=derived` (redacted shapes: folder-N) |

Implications:

- Claude historical coverage is partial (~71% of top-level transcripts). Sessions
  without `ai-title` omit the Chat line; no fallback to prompt fields.
- Grok titles are reliably present when a summary exists on this install.
- Codex titles depend on exact index join; mismatch returns nil.

Non-sensitive field examples for tests/docs (not live user data):
`Refactor hover card`, `Letzte Optimierungen und Dokumentation Überblick`,
short task-like Codex thread names.

## Module responsibilities (preview)

| Layer | Responsibility |
|---|---|
| SessionSourceKit | `SessionDisplayLabel`, sanitizer, per-provider readers (allowlisted fields only) |
| UIModel / AppCore | Cache by `SessionKey.storageKey`, inject into detail projection (like `HostWindowLabelCache`) |
| AppKitUI | Render Chat under project in hover; omit when absent |

Structural phase observation remains content-free; see
[session-source-kit.md](../modules/session-source-kit.md).

## Status

| Item | State |
|---|---|
| Policy (this document) | **Normative for v1** |
| Implementation (readers, cache, hover UI) | **Implemented** — see hover-chat-title plan |
| Persistence of labels in `MonitorState` | Out of v1 default (re-read at projection time; Task 6 skipped) |

Coverage and field limits are recorded in
[known-limitations](../release/known-limitations.md) (titles only when providers
write dedicated fields; Claude ~70% historical coverage; derived roster names
unused).
