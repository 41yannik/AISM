# ADR-020 — Session usage and cost display channel

**Status:** accepted for the technical pre-RC
**Date:** 2026-08-18; amended 2026-08-28 and 2026-10-09
**Scope:** SessionSourceKit usage extraction, DomainCore cost model, session
hover usage, per-provider account-mode setting
**Amended:** the amendment "payer per session" dated 2026-10-09 at the end
is accepted (operator go 2026-10-09) and not yet implemented.

The 2026-08-28 amendment moves usage out of the expanded board and into each
compact-rail session hover card. It also changes subscription presentation
from token consumption to fresh provider-owned remaining quota where locally
available, while keeping exact tokens as the non-API fallback.

## Context

Users running several AI sessions in parallel had no visibility into what
those sessions consume: API spend accrues invisibly, subscription
consumption shows up only inside each CLI. The Session Board's bottom strip
(the Activity log of the last twenty status changes) answered a question
nobody acted on, while the question users actually ask — "what is this
session costing?" — required switching into every terminal.

The feature's design spec
(`2026-08-18-session-usage-and-cost-display-design.md`)
records the operator decisions: local provider files only (no network),
Usage replaces Activity without a toggle, subscription sessions show
consumption plus the existing limit signal, and the first scope is Claude
Code plus Codex.

The architectural question was where the data flows. Routing it through
`MonitorState` would have meant schema V5, an explicit migration
(core rule 5), and per-scan persistence churn: usage counters change on
every scan while sessions are active, and each state change costs a full
state encode. All of that for display data that is derived, in-memory, and
recomputable from the provider files at any time.

## Decision

1. **Derived display data on its own channel.** Usage never enters
   `MonitorState`, the relay wire contract, the OTLP allowlist, or
   persistence. `LocalSourceDriver` owns a `UsageLedger` beside the existing
   `ObservationLedger` (same NSLock discipline) and publishes
   `[storageKey: SessionUsageSample]` per poll through a closure;
   `ServerHost` bridges it to `RunningServer.usageStream`
   (`bufferingNewest(1)`), and `AppModel` consumes it on the MainActor and
   joins it with the compact session rows. This is a deliberate, documented deviation
   from the "all mutable state through the store" wording of core rule 3:
   the channel is read-only from the product's point of view, derived from
   provider files, and no other component claims the same fact, so it can
   disagree with nothing. Precedent: the Activity feed it replaces was
   already `AppModel`-local in-memory data.
2. **No full-read primitive.** `LocalFileSystem` gains exactly one bounded
   primitive, `readAppended(url, offset, maxBytes)`; the full-read
   prohibition stands. Claude counters start at the file size of first
   observation (no backfill — counters are labeled "seit
   Beobachtungsstart"); Codex needs no accumulation because
   `total_token_usage` is cumulative in the rollout file, so starting at
   byte zero reads the provider's own exact session total, labeled
   "Session-Gesamt".
3. **Privacy shape.** The usage vocabulary carries numeric counters, a
   bounded map keyed by model identifier, the counter scope, and a
   payload-free `DerivedAccountMode` enum. Codex `plan_type` is mapped onto
   the enum at parse time and the raw string is dropped; free-text-shaped
   rate-limit fields stay unread. `SchemaShapeTests` walks the new types and
   gains an end-to-end leak test. Nothing crosses the relay/OTLP boundary;
   the usage scan reads only files the local sources already read.
4. **Correctness of money.** Costs are integer micro-USD arithmetic against
   a static, versioned table (`UsagePricing.bundled`, version 2026-08-18)
   and are shown only when the table covers **every** model with usage — a
   partial sum is never presented as the cost. Per-model totals exist
   because Claude sessions mix models (cheaper subagent rows); Codex reports
   one cumulative total, so a mid-session model switch prices the whole
   total at the latest model (documented known limitation). Totals are
   attributed per model and never averaged.
5. **Account mode is a setting with a derivation fallback.** Per provider:
   `auto` (default) / `subscription` / `api`, stored migration-free in
   UserDefaults. `auto` uses provider-owned account evidence where available;
   without it, the UI shows exact session tokens rather than inventing an Abo
   quota or API price. AISM never inspects credentials to guess the mode.
6. **Subscription quota is provider-owned, verified and short-lived.** Codex
   primary and secondary windows enter as bounded `UsageWindow` values. Grok's
   local billing fields remain unregistered because only synthetic fixtures,
   not a real client, have established them so far. UIModel computes only the
   exact complement `100 - usedPercent`; reset time and period length remain provider-owned.
   Snapshots older than 15 minutes or whose reset passed become unavailable.
   Claude session tokens remain supported, but its account quota stays
   unavailable until a conflict-safe official status-line bridge exists.
7. **Usage belongs to the hover card, not the board.** `SessionRowModel` carries
   an optional presentation. `SessionBoardSnapshot` deliberately has no usage
   field, and the board gets the reclaimed vertical space for session rows.

## Consequences

- The earlier Activity and Usage board strips are both absent. The fixed board
  contains status/navigation only and fits at least eight rows before scrolling.
- Composition roots without a board (`aism serve`) simply never iterate the
  usage stream; the buffering policy keeps that free.
- Adding a provider to the usage channel means conforming its source to
  `UsageReportingSource` and listing it in
  `SettingsModel.usageCapableProviders` — one protocol, no store changes.
- The price table ships with the app; updating prices is a code change, and
  unpriced models show tokens without a cost rather than a stale figure.

## Amendment 2026-09-05 — no prices, Claude quota through the status line

Operator decisions recorded in
`2026-09-04-hover-card-content-and-usage-redesign.md`:

1. **No money anywhere.** Decision 4 is retired: the price table, `Money`
   and the cost computation are removed. API and API-credit sessions show
   their exact tokens (input and output; cache tokens stay in the ledger).
   A weekly online price fetch was considered and rejected: it would be a new
   network call (core rule 2) against sources that publish no
   machine-readable price list.
2. **Claude subscription windows come from the official status line.**
   Claude Code documents `rate_limits.five_hour` and `rate_limits.seven_day`
   (`used_percentage`, `resets_at`) in the JSON it passes to a configured
   `statusLine` command. The installer registers `aism statusline` beside the
   relay hooks; an existing foreign status line is wrapped (base64 token in
   our command line) and restored on uninstall. The bridge writes the
   windows as numbers only to
   `~/.config/ai-session-monitor/quota/claude-code.json`; `spend_limit`,
   `session_id`, model names and `cost` stay unread. `ClaudeCodeLocalSource`
   reads that file on the usage clock and attaches the windows to every live
   Claude session as account evidence (`derivedAccountMode = .subscription`).
   Decision 6's "until a conflict-safe status-line bridge exists" is thereby
   fulfilled; the 15-minute freshness rule and the reset check apply unchanged.
3. **The card renders what the provider reports.** One row per window,
   sorted short to long; no per-provider window list is hard-coded. Codex
   accounts that report one window show one bar.
4. **Provenance leaves the card.** Client model, priced models and table
   version no longer exist; `SessionUsagePresentation` carries kind, context
   and metrics only.

## Amendment 2026-10-06: the hover card shows the usage overview's limits

Owner request: hovering a Claude session showed "Kontingent: nicht
verfügbar" plus session tokens while the usage overview showed both limits.

1. **Same metrics as the overview.** The hover card builds its quota rows
   with `UsageOverviewPresenter.readingMetrics`: "5-Stunden-Limit" and
   "Wochenlimit", the same bar, reset line, stale dimming, "Unbekannt" over an
   empty dimmed bar past a reset, the "Stand" line and the overview's refresh
   hint for a stale Claude or Codex card. The 15-minute drop and the reset
   filter of decision 6 no longer hide a reading; old values stay visible,
   dimmed, with their age (ADR-021 §6, amended 2026-10-06).
2. **One reading per account.** The card uses the newer of the newest live
   session sample and the reading `AccountsModel` already holds in memory for
   the overview. No file is read for the card. A timestamp more than five
   minutes in the future is refused, as in the overview.
3. **Tokens only where they are the right answer.** `api` shows this
   session's tokens, or one row "Tokens: von <Anbieter> nicht gemeldet" when
   the provider writes none. `auto` follows the provider's account evidence;
   without it a subscription provider (Claude, Codex) shows its quota or the
   unavailable row, never tokens, and a provider without a subscription quota
   (Grok) keeps its exact tokens. Decision 5's token fallback holds only for
   such providers now.
4. **Every provider in use can be configured.** The "Nutzung in der
   Hoverkarte" picker lists Claude Code and Codex plus every catalog provider
   with a live session or a stored API key. "Abo" is offered only to
   providers with a subscription quota source; a stored "Abo" for any other
   provider reads and is rewritten as "Automatisch". The preference keys are
   unchanged, so no migration is needed.

## Amendment 2026-10-08: Qwen usage, DeepSeek model join, balance difference

1. **Qwen Code reports session tokens.** `QwenCodeLocalSource` sums the
   `usageMetadata` of assistant records appended after AISM first saw the
   transcript, per model, scoped "since observation start". History is not
   backfilled, reads are bounded per round, a partial trailing line waits
   for the next round and non-numeric fields count as nothing. Mapping:
   input = `promptTokenCount` minus `cachedContentTokenCount` (never
   negative), cache read = `cachedContentTokenCount`, output =
   `candidatesTokenCount`. Thought tokens are not added to the output. A
   model id longer than 128 characters is carried as "unknown".
2. **DeepSeek tokens come from the model, not the client.** The DeepSeek
   balance card shows "Tokens seit Beobachtungsstart": the sum over live
   sessions of model rows whose id starts with `deepseek-` (ignoring case),
   whatever client ran them. Only "since observation start" counters are
   summed; a provider session total would hold history from before AISM
   looked. A routed id such as `deepseek/…` is billed by the router and does
   not count.
3. **Money is only a reported balance difference.** The first `.current`
   balance per account in an app run is the baseline, kept in memory only.
   When a later reading has the same currencies and a lower balance, the card
   shows "Verbrauch seit App-Start" as the difference, noting that it covers
   every client using this key. A top-up or currency change hides it for the
   rest of the run; a saved or removed key starts over. There is still no
   price table and no computed cost, and no extra network call.

## Amendment 2026-10-09: payer per session

**Status:** accepted by Yannik on 2026-10-09 together with the ADR-021
amendments of that date, including the `accountRootHash` and presence bits
on the wire (item 7). Implemented by plan packet P9
(`docs/superpowers/plans/2026-10-09-session-status-navigation-keychain-hover.md`);
until it merges, decisions 1 to 7 and the earlier amendments describe the code.

Context: an account may now hold a sign-in and a key at once, and a provider
may have several accounts (ADR-021, amendments 2026-10-09). The row and the
hover should say which account a session belongs to and which method pays
for it, but only from provider-owned evidence about that session.

1. **Unknown stays `nil`.** `DerivedAccountMode` gets no `unknown` case. A
   `nil` mode means "payer unknown" and is the default for every session and
   every provider. It is never filled from a setting, a stored key, a
   sign-in state or a guess. Decision 5 stands: AISM never inspects
   credentials to guess the mode.
2. **Configured methods never decide the payer.** "Both methods configured",
   "a key is stored" and "the account is signed in" are facts about the
   account, not about a session. They never produce a payer label.
3. **Evidence table.** Only these facts count, and each only for what it
   says:

   | Evidence | Meaning | Must not mean |
   |---|---|---|
   | session reported by the local source of root R, or relay event with `accountRootHash` = hash(R) | session belongs to instance R | which method pays |
   | Claude status-line sample for this `session_id` carrying `rate_limits` | this session runs on a Pro/Max subscription | anything about other sessions |
   | Claude status-line sample for this `session_id` after a response, without `rate_limits` | not a subscription session, payer otherwise unknown | API key (could be a gateway, Bedrock, a helper) |
   | relay saw `ANTHROPIC_API_KEY`, `ANTHROPIC_AUTH_TOKEN` or a cloud-provider flag set (presence bit only, never the value) | a key or third-party path outranks the subscription by Claude's documented precedence | proven API billing in interactive mode (the user may have declined the key) |
   | `claude auth status` of root R: `authMethod` | default method of that root | the method of a session that had an overriding environment |
   | Codex rollout `plan_type` for this session | ChatGPT plan pays | which account, unless the root is known |
   | Codex app-server `account/read` of root R with `workspaceRouting = null` | that root is signed in with an API key | ChatGPT credits |
   | anything else, including "both methods configured" | nothing | a payer |

4. **Decision rule.** "über Abo (Plan)" or "über API-Schlüssel" appears only
   when session-bound evidence agrees with the root's default method and no
   presence bit contradicts it. Two conflicting facts show "Abrechnung
   unklar". No evidence shows nothing in the row and "Abrechnung unbekannt"
   in the hover. Older or weaker evidence never replaces fresher, stronger
   evidence.
5. **Claude's global quota file is not payer evidence.** The 2026-09-05
   amendment attaches the machine-global status-line windows to every live
   Claude session as `.subscription`. That stays a display fallback for the
   quota rows only; the payer label needs a sample bound to the session's
   `session_id` from the session's own root. With a second Claude account the
   global file is replaced by one file per root (ADR-021, amendment A2).
6. **Codex `has_credits` narrowed.** `credits.has_credits` alone yields no
   payer. It may support "nicht über ChatGPT-Plan" only together with the
   root's `account/read` API result.
7. **Deviation from decision 1, limited to attribution.** Usage numbers stay
   off the wire and out of `MonitorState`. The attribution facts do not: the
   relay may send an optional `accountRootHash` (16 hex characters) and a
   presence bitset of named environment variables as optional `WireEvent`
   fields (wire schema stays 2, following the `modelIdentity` precedent),
   and `MetadataEvidence` may persist `AccountAttributionEvidence` and
   `PayerEvidence` with `decodeIfPresent`. Never a value, a path, a key, a
   label or an email. Whether this needs schema V7 is decided in P9 with a
   migration fixture either way.
8. **Every other provider stays unknown.** Grok, Gemini, Qwen, Kimi, DeepSeek,
   Mistral, MiMo, Z.ai, Kilo and OpenRouter document no per-session billing
   field as of 2026-10-09; their payer stays `nil` until a provider documents
   one.
