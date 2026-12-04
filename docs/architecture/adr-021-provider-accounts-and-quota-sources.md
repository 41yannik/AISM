# ADR-021 — Provider accounts and quota sources

**Status:** accepted
**Date:** 2026-09-23
**Scope:** AccountKit, AppCore accounts model, settings sign-in, panel usage
overview. Amends the "local provider files only (no network)" decision of
ADR-020 for account-level quota.
**Amended:** the amendments dated 2026-10-09 at the end of this ADR are
accepted (operator go 2026-10-09). Implemented since: the per-account sign-in
capabilities (`backgroundCLI`, `terminalCLI`, `none(reason)`) and key
capabilities (`verifiedBy`, `handedToClient`, `storedOnly`), and the
account-instance model (`UsageAccountInstanceSupport`, `AccountInstanceID`, the
`instance` field on `Account`), and OpenRouter OAuth PKCE (`oauthPKCE`,
amendment 2026-10-20, built 2026-10-20, live-checked 2026-10-21). Still open:
the second-instance launch wiring (nothing reads `rootVariable` to start
instance 2 yet). Until that lands,
decisions 1 to 6 and the earlier amendments describe the code.

## Context

ADR-020 kept usage display local: Claude windows from the status-line
bridge, Codex windows from rollout files. That covers two providers, and
only while a session is live. Users want one overview of every account's
remaining limit, with sign-in in the settings, similar to tools that run the
provider agents themselves.

Two constraints decide how far this can go:

- Anthropic's Claude Code terms do not allow third-party applications to
  offer Claude.ai login or to collect, store or intermediate Claude.ai
  credentials or session tokens. Sign-in must complete through Anthropic's
  own flow. Signing in to the unmodified Claude Code binary is allowed.
- Most subscription quota endpoints (Gemini, Grok, Kimi Code, Kilo, ChatGPT
  web) are undocumented and change without notice.

## Decision

1. **Sign-in always runs through the provider's own client or an API key the
   user enters.** For CLI accounts AISM runs the provider's documented login
   command (`claude auth login`, `codex login`, `grok login`,
   `kilo auth login`, `mimo providers login --provider xiaomi`) in the
   background, attached to a pseudo-terminal but without a window (since
   2026-10-01; before, a Terminal window that stayed open), started in the
   user's home directory (2026-10-02: MiMo exits at once in `/`, a GUI app's
   working directory). The CLI opens the provider's sign-in page in the
   browser and stores its own credential. AISM discards the CLI's output,
   never reads, stores or forwards the tokens those clients keep, and ends
   the process after 10 minutes or when the user cancels. A login counts as
   successful only when the command exits 0 and, for a credential-file
   account, the file is new or changed (existence, size, modification time
   and inode via `stat`, never the contents); an unchanged file is reported
   as "keine neue Anmeldung erkannt".
   **Abmelden (2026-10-02):** the detail sheet offers it only for a CLI
   account whose `--help` documents a non-interactive logout (`claude auth
   logout`, `codex logout`, `grok logout`), after a confirmation. AISM starts
   the provider's own command like the login (pty, home directory, 20 s
   timeout) and never deletes a credential itself. It counts as done only when
   the command exits 0 and the check afterwards agrees (credential file gone,
   or the status command says signed out); otherwise the message says what is
   left. MiMo has no button because `mimo providers logout` has no
   `--provider` (a picker nobody can answer in the hidden terminal), Kilo
   because no logout is documented.
2. **Signed-in state is checked with documented status commands** where they
   exist (`claude auth status`, `codex login status`, since 2026-10-06
   `mimo providers whoami --pure`). Where none exists, the presence of the
   client's credential file is reported as "Angemeldet (lokal erkannt)"
   (until 2026-10-06 "Anmeldung erkannt, nicht geprüft"), never as a verified
   login. The file is not read.
3. **API keys live only in the macOS Keychain** (generic password, service
   `de.yannik.AISessionMonitor.accounts`, one item per account). They never
   enter preferences, logs, diagnostics or the relay.
   Amended 2026-10-08: one item per account and slot. The bare account id
   stays the default slot; the organization method uses `<id>#admin` and
   `<id>#admin.team` (amendment "organization keys" below).
4. **Network access is limited to documented balance endpoints**, one fixed
   host per account: `openrouter.ai`, `api.deepseek.com`, `api.moonshot.ai`;
   since 2026-10-08 also `api.anthropic.com`, `api.openai.com` and
   `management-api.x.ai` for the opt-in organization method (amendment
   below). Requests use an ephemeral session, a 10 s timeout, refuse redirects to
   another host, send only the user's key, and are made only when the user
   opens the overview or the settings. Response bodies are parsed into
   numbers and dropped. `NetworkBoundarySweepTests` (AccountKitTests) guards
   this: it fails the build when a networking API or an http(s) URL literal
   appears in any `Sources` file outside a per-file allowlist with a stated
   reason (balance client, loopback OTLP receiver, browser-opened links), and
   when the client's host allowlist differs from the hosts of the catalog
   quota sources. `NetworkBoundaryPinningTests` tightens the per-file
   allowances to what each file may do: `NWConnection` only as the accepted
   inbound connection and `NWListener` only bound to 127.0.0.1 through
   `requiredLocalEndpoint`; one `URLSession`, one request site behind the host
   check, ephemeral configuration, no trust or ATS override; no remote
   `contentsOf:`; `NSWorkspace.open` and `Link` only for System Settings and the
   named browser links; subprocesses allowlisted per file with a count and no
   network tool or ad-hoc server; no networking in JavaScript embedded in Swift
   (the OpenCode plugin may only spawn the relay) or in any non-Swift file that
   ships; and the entitlement set is pinned (no `network.client`). Accepted residuals of this lexical check: a remote URL passed into `Data(contentsOf:)` as a function parameter is not traced (only `URL(string:)` bindings within a short window and inline `URL(string:)` arguments are), and shell strings that come from user configuration (the Claude status-line command) cannot be inspected.
5. **Accounts without an official quota source can still be signed in** and
   then read "Angemeldet (lokal erkannt). Der Anbieter stellt kein
   Kontingent bereit." (the first part is the settings wording of that state;
   an API key reads "API-Schlüssel hinterlegt"). The overview shows such an
   account as a card, never hides it. Unofficial
   endpoints are out of scope; a later opt-in must be labelled as such and
   never covers Claude.
6. **Provider-reported values only, no quota derived from tokens or
   balances.** Amended 2026-10-01 (operator decision): a signed-in account
   always shows its last reported limit, not only for 15 minutes. The
   overview prints its age ("Stand: heute 10:37") once it is older than five
   minutes, and a window past its reset reads "Zurückgesetzt" instead of the
   old percentage. A limit the provider reports as fully used (remaining
   at or below zero, balance at or below zero, credit fully used) reads
   "Aufgebraucht" instead of "0 % übrig" (judged on the displayed 0.1 %
   rounding), on the overview and the hover
   card alike. Its detail line gives the reset ("Zurücksetzung am ...") when
   the reset is known and still ahead, otherwise "Neuer Stand mit der
   nächsten Nachricht"; balances and credits have no reset line. A balance listing several
   currencies reads "Aufgebraucht" (one row) only when every amount is at or
   below zero; otherwise only the funded currencies are shown. Past the
   reset time the old reading proves nothing, so "Zurückgesetzt" wins over
   "Aufgebraucht". Codex limits come from Codex itself through `codex
   app-server` (amendment 2026-10-07 below); when that read fails, from a
   live session or, without one, from the last `rate_limits` entry in
   Codex's own session logs (`CodexQuotaFile`: the 30 most recently
   modified rollouts of the newest 14 day folders, newest sample wins, last
   256 KB each, numbers only). The
   hover card keeps the 15-minute rule, because it describes a running
   session.
   Amended 2026-10-06 (owner decision): a used-up limit reads "0 % übrig"
   over an empty bar instead of "Aufgebraucht"; an all-empty balance shows
   its zero amount, an exhausted credit limit "0,00 … von … übrig". There is
   no "Zurückgesetzt": a window past its reset keeps an empty dimmed bar
   with "Unbekannt" and "Neues Fenster seit HH:MM, Stand folgt", never the
   old share and never 100 %. A window value older than 15 minutes stays
   visible but dimmed, and a stale Claude or Codex card says how it gets
   refreshed. Every quota window keeps its bar.
   The hover card no longer keeps the 15-minute rule: it shows the same
   metrics, age line and hint as the overview (ADR-020, amendment
   2026-10-06).

## Consequences

- AISM makes outbound HTTPS requests for the first time, and only for
  accounts the user connected with a key. Privacy documentation and the data
  inventory list the hosts and the stored Keychain items.
- Claude quota needs no session: a signed-in Claude Code answers its
  `get_usage` control request (amendment 2026-10-08); the status-line
  snapshot remains the fallback. Codex quota needs no session either: a signed-in Codex CLI answers
  `account/rateLimits/read` through `codex app-server` (amendment
  2026-10-07). The local rollout sources remain the fallback.
- Removing a key in AISM deletes only AISM's Keychain item. Signing out of a
  CLI stays in that CLI.

## Provider quota sources (verified 2026-10-02)

| Account | ID | Quota source | Documentation |
|---|---|---|---|
| Claude | `claude` | Status-line snapshot | not applicable (local source) |
| Codex | `codex` | `codex app-server` `account/rateLimits/read`, else session `rate_limits` | https://learn.chatgpt.com/docs/app-server (the CLI labels app-server experimental) |
| Grok | `grok` | none (local usage facts, see the addendum below) | none documented |
| Qwen | `qwen` | none (old OAuth cache named only, amendment 2026-10-08 Qwen) | none documented |
| DeepSeek | `deepseek` | `GET /user/balance` | https://api-docs.deepseek.com/api/get-user-balance/ |
| Kimi | `kimi` | `GET /v1/users/me/balance` | https://platform.kimi.ai/docs/api/balance |
| Gemini | `gemini` | none | none documented |
| Mistral | `mistral` | none | none documented |
| Xiaomi MiMo | `mimo` | no documented source | https://mimo.mi.com/docs/en-US/api/guidance/rate-limit |
| Z.ai (GLM) | `zai` | no documented source | https://docs.z.ai/devpack/faq.md |
| Kilo Code | `kilo` | none | none documented |
| OpenRouter | `openrouter` | `GET /api/v1/key` | https://openrouter.ai/docs/api/reference/limits |
| Muse | `muse` | none (MSP `usage/read` observes nothing without a model frame; probe 2026-10-13) | none documented |
| Cursor | `cursor` | none | none documented |
| Antigravity | `antigravity` | none | none documented |

Xiaomi MiMo signs in through its own CLI (`mimo providers login --provider xiaomi`;
the flag skips MiMo's interactive provider picker), like Grok. Its sign-in
state comes from `mimo providers whoami --pure` (amendment 2026-10-06 below);
AISM never reads `~/.local/share/mimocode/auth.json` itself. Z.ai signs in
with an API key that is stored and never sent.

## Amendment 2026-10-06: MiMo status command, Codex plan, wording

Owner feedback on the provider settings page.

- **MiMo.** `mimo providers whoami` is documented in `mimo providers --help`
  ("show current logged-in user info"). In mimo 0.1.15 it looks up the
  `xiaomi` entry of MiMo's own credential store (the same `auth.json`, a
  multi-provider store, so the file's presence alone did not prove a MiMo
  sign-in) without a network call, and prints "Provider: MiMo" plus a user id
  or the credential type, or "Not logged in. …". AISM runs it like the other
  status commands (`--pure`, no external plugins; 5 s timeout) and parses the
  output in memory into one state: "Not logged in" is signed out, exit 0 with
  "Provider: MiMo" is signed in ("Angemeldet", no plan), anything else is a
  failed check, without falling back to the file. The user id and every other
  line are never kept, logged, shown or sent. Like `claude auth status` and
  `codex login status` this proves the provider's client considers itself
  signed in, not that the token is still valid on the server.
- **Grok and Kilo** have no status command; a found credential file reads
  "Angemeldet (lokal erkannt)", which says where the sign-in was seen and
  claims no check. The login and logout messages use "(lokal erkannt)" too.
- **Codex plan.** Codex writes `rate_limits.plan_type` into its session logs.
  The value is mapped at parse time onto a fixed allowlist (Free, Plus, Pro,
  Team, Business, Enterprise, Edu); any other value shows no plan and the raw
  string is dropped. When `codex login status` reports a ChatGPT sign-in, the
  row reads "Angemeldet · Pro" and the overview "Plan: Pro", but only when the
  newest report (from the same bounded log tails as `CodexQuotaFile`, its own
  timestamp, never a fallback time) is newer than the modification time of
  `~/.codex/auth.json` (`stat`, never the contents). Otherwise the row keeps
  "Angemeldet über ChatGPT". Residual: Codex rewrites `auth.json` when it
  refreshes its token, so the plan disappears until the next Codex session
  reports it again. A Codex session that was started before an account switch
  and keeps running can still report the old account's plan after the new
  `auth.json` was written; AISM cannot tell these apart.
- **Version.** The settings details and onboarding show only the version
  number of a provider CLI's `--version` line (first version-like token, else
  the raw line); the provider row no longer shows it. Diagnostics keep the
  raw line.

## Amendment 2026-10-07: Codex limits through `codex app-server`

**Decision (owner, 2026-10-07).** AISM reads Codex's current 5-hour and
weekly windows through Codex's own `codex app-server` JSON-RPC method
`account/rateLimits/read`, although the CLI still labels app-server
"[experimental]". Before, the overview knew Codex windows only from a running
session or the session logs, and an old log once showed a wrong weekly reset
date.

- **Codex's credential, Codex's connection.** AISM starts the vetted `codex`
  binary (same resolution and child `PATH` as the status command, `HOME` set
  to the provider home, working directory the provider home) and talks to it
  over stdin/stdout. Codex uses the credential it stores itself and makes the
  request to its own service. AISM reads no token and opens no connection;
  the network allowlist of §4 is unchanged.
- **Protocol** (codex-cli 0.160.0, probed 2026-10-07, answered in 1.1 s):
  `initialize` (client name `aism`), `initialized`, then
  `account/rateLimits/read` with id 1. Notifications and other ids are
  ignored. stderr is drained and discarded.
- **Numbers only.** From `result.rateLimits` AISM keeps `primary` and
  `secondary` (`usedPercent`, `windowDurationMins`, `resetsAt`) through the
  same fail-closed `UsageWindow` validation as the rollout reader, plus `planType` mapped onto the
  Codex plan allowlist of the 2026-10-06 amendment (any other value is
  dropped). The plan shown is the newer of this answer and the log report,
  under the same newer-than-`auth.json` rule; a newer answer without an
  allowlisted plan beats an older known plan and shows "ChatGPT" again.
  `JSONSerialization` parses the answer line transiently; `accountId`,
  `rateLimitsByLimitId`, credit, upsell and every other field are never
  kept, stored, logged or shown. Values live in memory only, like every
  other quota state.
- **Bounded.** One read per refresh pass, only inside the existing refresh
  that runs while the overview or the settings are open or on "Aktualisieren"
  (no polling, no launch-time call), at most one attempt a minute unless
  forced, whether the last attempt was answered or not. Codex gets 5 s to
  answer; ending the process group afterwards takes up to 2 s more (the
  SIGTERM grace) plus up to 1 s to reap the killed leader, so one launch
  returns within about 8 s at worst. stdout is cut at 1 MiB and read in
  slices of at most 64 KiB per wakeup, so a fast writer cannot hold the
  read past its deadline. `codex` starts as the leader of its own process group
  (`posix_spawn` with `POSIX_SPAWN_SETPGROUP`; `Process` cannot set that),
  so the npm wrapper and the native binary it starts end together: stdin
  closed, SIGTERM to the group, SIGKILL to the group after 2 s. stdout and
  stderr are read with `poll` against a deadline, so a descendant that keeps
  a pipe open cannot hold the read; every pipe is closed exactly once, also
  after a timeout or an error. A result whose refresh revision is no longer
  current is dropped. An answer during which `~/.codex/auth.json` changed
  (another `codex login` could make the old account's answer look newer
  than the new sign-in; Codex also rewrites the file when it refreshes its
  token, typically on the first start after idle) is retried once at once,
  inside the same attempt; the retry counts only if the file stays
  unchanged across it, otherwise the read falls back. The plan is
  forgotten only when Codex reports signed out or the CLI is missing,
  never on a failed status check. An answer with two windows of the same
  length is invalid.
- **Precedence and fail-closed.** A valid answer (observed now) fully
  replaces older windows. An absent or null `primary` or `secondary` is
  allowed (some plans report one window), but the answer needs at least one
  valid window. A window that is present but invalid (mistyped or
  out-of-range percentage, `windowDurationMins` missing or not positive,
  `resetsAt` unreadable or not positive) makes the whole answer invalid. An
  error answer, an invalid answer, a timeout or a missing CLI falls back to
  the live rollout sample, then the session logs, and never replaces a newer
  value already shown with an older one. Without any value the card says "Noch kein Limit von Codex.
  „Aktualisieren“ in der Nutzungsübersicht fragt Codex."; a value older
  than 15 minutes reads "Älterer Stand. „Aktualisieren“ in der
  Nutzungsübersicht fragt Codex erneut." Both texts also appear on the
  session hover card, which never refreshes, so they claim no failed read.
- **Guarded** by the subprocess budget in `NetworkBoundaryPinningTests`
  (since 2026-10-08 `SessionSourceKit/QuotaChildProcess.swift`, shared with
  the Claude reader, one `posix_spawn(`, no `posix_spawnp`). Tests never start the real `codex` binary.
- **Residual risk.** The interface is experimental and may change; any change
  that breaks the parser fails closed to the local sources. A descendant
  that leaves the process group (`setsid`) escapes the group signals; the
  read still ends on time and closes its pipes, but that descendant is not
  waited for.

## Amendment 2026-10-08: Claude limits through Claude Code `get_usage`

**Decision (owner, 2026-10-08).** AISM reads Claude's current 5-hour and
weekly windows by asking Claude Code itself, through the stream-json control
request `get_usage` that Claude Code's own IDE extension uses. Before, the
only source was the status-line snapshot `aism-relay statusline` writes.
The VS Code extension never runs the status line, so on 2026-10-07 the
overview kept a snapshot from the end of the last terminal session (weekly
53 % used) for the rest of the day while Claude Code reported 63 %, and the
card claimed a terminal session was required.

- **Claude Code's credential, Claude Code's connection.** AISM starts the
  vetted `claude` binary (same resolution and child `PATH` as the status
  command, `HOME` set to the provider home) and talks to it over
  stdin/stdout. AISM reads no token, does not call `/api/oauth/usage` and
  opens no connection; the network allowlist of §4 is unchanged.
- **Protocol** (probed 2026-10-08, answered in 3.3 s cold): arguments
  `--input-format stream-json --output-format stream-json --verbose
  --settings {"disableAllHooks":true} --strict-mcp-config`, stdin
  `initialize` (request id `aism-init`) and `get_usage` (`aism-usage`).
  No prompt is sent, so no model turn starts, no usage is spent and no
  transcript is written. Hooks are disabled so the user's `SessionStart`
  hooks, AISM's relay among them, never see the probe; MCP servers are not
  started.
- **Not a session.** Claude Code lists the probe in its live roster
  `~/.claude/sessions/<pid>.json`. The probe runs with the working directory
  `~/.config/ai-session-monitor/claude-usage` (created with mode 0700), and
  `ClaudeCodeLocalSource` skips roster entries with exactly that directory
  (`SourceDiagnostics.skippedUsageProbe`).
- **Numbers only.** From `response.rate_limits` AISM keeps `five_hour` and
  `seven_day` (`utilization` 0 to 100, `resets_at` ISO 8601) through the
  fail-closed `UsageWindow` validation. Only an answer with
  `rate_limits_available: true` counts. An absent or null window is
  allowed, a present but invalid one (mistyped or boolean share, out of
  range, unreadable reset) invalidates the whole answer. Cost, extra usage,
  model-scoped limits and every other field are parsed transiently and never
  kept, stored, logged or shown.
- **Bounded** like the Codex read, through the same launcher
  (`QuotaChildProcess`: own process group, `poll` against a deadline, 1 MiB
  output cap, SIGTERM then SIGKILL to the group). Claude Code gets 10 s to
  answer. At most one attempt a minute unless forced, answered or not.
- **Precedence.** A valid answer (observed now) replaces the shown value.
  Without one, the status-line snapshot, but never an older value over a
  newer one already shown. A newer snapshot always replaces an older value.
- **Refresh while open.** The overview and the settings refresh every 75 s
  while one of them is open, through the same refresh queue, and stop when
  the last one closes. This replaces the "no polling" rule of the
  2026-10-07 amendment for both providers; quota requests still run only
  while a surface is open (§4). A start of the app reads live on the first
  open, so quitting and reopening always recovers a current value.
- **Wording.** The cards no longer claim that a terminal session is needed:
  without a value "Noch kein Limit von Claude. „Aktualisieren“ in der
  Nutzungsübersicht fragt Claude.", stale "Älterer Stand. „Aktualisieren“
  in der Nutzungsübersicht fragt Claude erneut."
- **Residual risk.** `get_usage` is an internal control request of Claude
  Code and may change or vanish; any change fails closed to the status-line
  snapshot. A running app needs a rebuild to pick up this reader.

## Amendment 2026-10-08: Qwen, stored key first, old OAuth cache as fallback

Operator decision on plan P5
(`docs/superpowers/plans/2026-10-08-accounts-verification-and-deepseek-usage.md`).

- **Source.** Qwen Code caches its OAuth login in `~/.qwen/oauth_creds.json`
  (qwen-code `docs/users/qwen-serve.md`, and
  `packages/core/src/qwen/qwenOAuth2.ts`, both at commit `bb213cd`). Its own
  auth guide (`docs/users/configuration/auth.md` at `bb213cd`,
  https://github.com/QwenLM/qwen-code/blob/bb213cd05d972223ad2793bd6575aa5779983a42/docs/users/configuration/auth.md)
  says: "**Qwen OAuth** is no longer a selectable dialog entry — its free
  tier was discontinued on 2026-04-15." Every current Qwen sign-in (Coding
  Plan, Token Plan, API key, third-party or custom provider) is a key in
  `~/.qwen/settings.json`, a `.env` file or the environment; `qwen auth` was
  removed. AISM reads none of these.
- **Check.** `storedAPIKeyThenLegacyCredentialFile`: a key in AISM's own
  Keychain item wins and reads exactly as before ("API-Schlüssel
  hinterlegt"). Only without one does AISM ask whether
  `~/.qwen/oauth_creds.json` exists (existence only, no fingerprint, no
  read). A found file is `legacyCredentialFound`: "Alte Qwen-OAuth-Anmeldung
  erkannt", grouped under "Nicht angemeldet", not connected, never verified,
  no check, no card in the usage overview. With neither key nor file the
  account is `signedOut`. Removing the stored key falls back the same way.
- **Home.** The path is relative to the provider home AISM already uses for
  Grok's `~/.grok/auth.json`. Qwen's `QWEN_HOME` override is not honoured:
  the account environment has no environment-variable lookup.

## Amendment 2026-10-08: organization keys

**Status:** accepted (operator go 2026-10-08, plan P4 in
`docs/superpowers/plans/2026-10-08-accounts-verification-and-deepseek-usage.md`).
**Scope:** AccountKit (secret store, balance client), DomainCore account
catalog and quota model, AppCore accounts model, settings detail sheet,
usage overview card. Amends decision 3 (one Keychain item per account),
decision 4 (host allowlist) and decision 5 (opt-in wording). Keeps the
ADR-020 amendment of 2026-09-05 (no price table, no computed cost).

### Context

Decision 4 allowed exactly three balance endpoints, each answered by the key
the user already uses for inference (DeepSeek, Kimi, OpenRouter). For
Anthropic, OpenAI and OpenRouter the only documented figures beyond that
are organization-wide and need a key of a different type: an admin or
management key that is created by an organization admin or owner and that
can also create API keys, manage members and read audit data. Research on
2026-10-08 (official pages, fetched):

| Provider | Endpoint | Auth | Key type | Returns | Limits stated |
|---|---|---|---|---|---|
| Anthropic | `GET https://api.anthropic.com/v1/organizations/cost_report?starting_at=…&limit=31` | `x-api-key: sk-ant-admin01-…` plus `anthropic-version: 2023-06-01` | Admin API key (Claude Console, admin role, no scopes, full Admin API access; unavailable for individual accounts; workspace keys refused) | daily buckets, `results[].amount` as decimal string in cents, `currency` always `USD`; `has_more`/`next_page` | `bucket_width` only `1d`, `limit` 1 to 31, data lag about 5 min, polling once per minute supported |
| OpenAI | `GET https://api.openai.com/v1/organization/costs?start_time=…&limit=31` | `Authorization: Bearer sk-admin-…` | Admin API key (organization owner creates it under Settings > Organization > Admin keys) | daily buckets, `results[].amount.value` (number) and `amount.currency`; `has_more`/`next_page` | `bucket_width` only `1d`, `limit` 1 to 180 (default 7); no polling guidance |
| OpenRouter | `GET https://openrouter.ai/api/v1/credits` | `Authorization: Bearer <management key>` | Management key (Settings > Management keys; cannot call completion endpoints; can create, edit and delete API keys and manage members and budgets) | `data.total_credits`, `data.total_usage` (numbers, USD credits) | 403 "Only management keys can perform this operation" for a normal key; no rate limit stated |
| xAI | `GET https://management-api.x.ai/v1/billing/teams/{team_id}/prepaid/balance` | `Authorization: Bearer <management key>` | Management key with ACLs (xAI Console > Settings > Management keys); the team id is copied by hand from the console, no endpoint lists it | `total.val` as a USD-cents string, negative means credit; `changes[]` with invoice ids and payment processor data | none stated; the required billing ACL is not documented; usage is `POST …/usage` only and stays out (GET-only transport) |

Sources: https://platform.claude.com/docs/en/manage-claude/usage-cost-api,
https://platform.claude.com/docs/en/api/beta/organization/cost_report/retrieve,
https://platform.claude.com/docs/en/manage-claude/admin-api-keys,
https://developers.openai.com/api/reference/cli/resources/admin/subresources/organization/subresources/usage/methods/costs,
https://developers.openai.com/api/reference/resources/organization/subresources/admin_api_keys/methods/create,
https://openrouter.ai/docs/api/api-reference/credits/get-remaining-credits,
https://openrouter.ai/docs/guides/overview/auth/management-api-keys,
https://docs.x.ai/developers/rest-api-reference/management/billing,
https://docs.x.ai/developers/rest-api-reference/management/auth.

What these figures are not: none of them is the user's own subscription
limit. Anthropic and OpenAI report API spend of the whole Console or
platform organization, in dollars, with a lag. The Claude Max plan and the
ChatGPT plan that Claude Code and Codex use are not in these reports.
OpenRouter's credits are account-wide across every key. xAI's prepaid
balance belongs to an API team, not to the Grok CLI sign-in (addendum
2026-10-02).

### Decision

1. **A second, optional method per account: "Organisation".** The catalog
   gains `organizationSource` on the accounts `claude`, `codex`, `grok` and
   `openrouter` (`UsageAccountOrganizationSource`). The default method (CLI
   sign-in or inference key) stays as it is and keeps its state, its check
   mark and its card metrics. The organization method is opt-in: the detail
   sheet shows it as its own section "Organisation" behind one button
   ("Admin-Schlüssel hinterlegen …") that opens the field after the
   disclosure of decision 7. It never replaces the default method and never
   counts as the account's sign-in.
2. **Keychain slot names.** Decision 3 "one item per account" becomes "one
   item per account and slot" (`AccountSecretSlot`). The default slot keeps
   the bare account id as `kSecAttrAccount` (existing items keep working
   without migration); the organization slot uses `<id>#admin`, and the xAI
   team id, which the request path needs, is its own item `<id>#admin.team`
   (Keychain only, no preferences format change). `#` cannot occur in a
   catalog id. `AccountSecretSlotTests` proves that a bare item written
   before this change is read as the default slot and that removing one slot
   leaves the other.
3. **Host allowlist grows by `api.anthropic.com`, `api.openai.com` and
   `management-api.x.ai`.** Still one fixed host per source, HTTPS only,
   ephemeral session, 10 s timeout, 64 KiB body cap, no cross-host redirect,
   GET only. The transport gains an auth scheme
   (`AccountRequestAuthorization`: `bearer` or `anthropicAPIKey`), because
   Anthropic reads `x-api-key` and `anthropic-version` instead of a Bearer
   header; the request site stays one function behind the host check
   (`NetworkBoundaryPinningTests`). xAI uses only the documented
   `GET …/prepaid/balance`; the team id is typed by the user next to the
   management key, accepted only as 1 to 64 characters from
   `A-Z a-z 0-9 _ -` (path-segment safe, `AccountTeamIDValidation`), and
   still percent-encoded when the path is built. The `POST …/usage`
   endpoint is not called. Which ACL the key needs for the balance is
   undocumented: a 403 is shown as a key without permission, nothing else is
   tried.
4. **Only the user's own key, only while a surface is open.** Same gate as
   decision 4: the request runs inside the existing refresh pass (open
   overview or settings, 75 s auto refresh, "Aktualisieren"), throttled to
   one call per source per minute unless forced (`balanceRefreshInterval`).
   Anthropic documents once per minute as supported. No launch-time call, no
   background call.
5. **Provider-reported amounts only, labelled as organization figures.**
   The reading is a new `AccountQuotaReading` case per shape:
   - `.organizationSpend(amount: AccountMoney, from: Date, to: Date)` for
     Anthropic and OpenAI: the sum of the provider's own daily `amount`
     values for the current calendar month (UTC), converted from cents only
     where the provider documents cents. Adding the provider's own daily
     amounts in one currency is the same class of arithmetic as the balance
     difference of ADR-020 amendment 2026-10-08; no price, rate or model
     table is involved. A page with `has_more: true` after the 31-bucket
     request, a bucket with a second currency, a non-numeric amount or a
     missing `currency` makes the whole answer invalid (fail closed, nothing
     shown).
   - `.organizationCredits(purchased: AccountMoney, used: AccountMoney)` for
     OpenRouter. Both numbers are shown as reported, plus their difference
     labelled "Differenz" (two values the provider reported, no rate or
     price).
   - `.organizationPrepaidBalance(AccountMoney)` for xAI: `total.val`, an
     integer string in USD cents whose documented sign convention is
     "negative means credit", so the shown balance is the negated value in
     USD. A non-integer string, a missing `total` or a missing `val` fails
     closed.
   Everything else in the bodies (`workspace_id`, `project_id`,
   `api_key_id`, `description`, `line_item`, `quantity`, invoice and payment
   fields) is parsed transiently and never kept, logged, shown or sent.
   `AccountOrganizationFetchTests` covers every fail-closed case.
6. **Card and row wording.** The usage card of the account shows the
   organization reading as its own metric group under the user's own
   metrics: label "Organisation (API)", value the amount, detail "Kosten laut
   Anthropic, 1.10. bis heute, gesamte Organisation" (OpenAI: "laut OpenAI";
   OpenRouter: "Guthaben gekauft", "Guthaben genutzt" and "Differenz", detail
   "laut OpenRouter, gesamtes Konto"; xAI: value the balance, detail
   "Prepaid-Guthaben laut xAI, gesamtes Team"). Its age follows the same
   "Stand: …" rule as every other reading. A card with only an organization
   figure counts as a card with numbers (ordering of 2026-10-08). The row in
   the settings keeps the default method's status text; a stored
   organization key adds a second line "Organisation: Admin-Schlüssel
   geprüft" after a current reading, "Organisation: Admin-Schlüssel
   abgelehnt" after 401, "Organisation: Schlüssel ohne Berechtigung" after
   403 (wrong key type), "Organisation: Abruf fehlgeschlagen" otherwise,
   "Organisation: Admin-Schlüssel wird geprüft …" while loading. The green
   check of P2 stays bound to the default method.
7. **The user is told what the key can do before saving it.** The
   disclosure text in the sheet: "Ein Admin- oder Management-Schlüssel kann
   in deiner Organisation Schlüssel anlegen und Mitglieder verwalten. AISM
   sendet ihn nur an <Anbieter>, um die Kosten der Organisation zu lesen,
   und speichert ihn nur im macOS-Schlüsselbund. Lege ihn beim Anbieter mit
   Ablaufdatum an." The link opens the provider's admin-key page in the
   browser (Anthropic `platform.claude.com/settings/admin-keys`, OpenAI
   `platform.openai.com/settings/organization/admin-keys`, OpenRouter
   `openrouter.ai/settings/management-keys`, xAI `console.x.ai`); AISM never
   requests those pages. The stored key shows as a fixed mask and is never
   read back; "Entfernen" asks first.
8. **Decision 5 stays.** This is not the "later opt-in" for unofficial
   endpoints that decision 5 reserves; every endpoint here is the provider's
   documented Admin or Management API. Claude.ai credentials are still never
   touched: an Anthropic Admin API key is a Console key the user creates for
   this purpose, not a Claude.ai session token.

### Consequences

- Three more hosts in the network allowlist, the data inventory, the
  privacy page text ("Einzige Netzwerkverbindung …"), the processing record
  and `ipc-and-privacy.md`.
- AISM holds keys with organization-wide write permissions in the login
  Keychain. The items carry `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`,
  an accessibility class of the data protection keychain; the login keychain
  is the file-based one, which guards an item with its access list (Apple
  TN3137), and AISM does not rely on that attribute there. AISM never writes
  into an item it did not create: saving a key deletes whatever matches the
  service and item name and adds a fresh item, so an item another process
  planted under that name never receives a key (security audit 2026-11-09,
  lead 2). The provider pages let an admin set an expiration (Anthropic,
  OpenRouter); the sheet says to use one. AISM cannot narrow a key's scope: Anthropic Console
  admin keys carry no selectable scopes.
- `PrivacyLoggingSweepTests` and `ContentKeyReadSweepTests` already fail on
  any log or decode of `apiKey`, `token`, `bearer`, `body` and content keys
  in `AccountBalanceClient.swift`; the new parsers stay in that file with
  the same allowance budget of zero.
- Removing the organization key deletes only the `<id>#admin` item (and
  `<id>#admin.team` for xAI). The default slot is untouched.
- A rejected or wrong-type key never changes the default method's state:
  Claude stays "Angemeldet · Max" with a rejected admin key beside it
  (`AccountsModelTests`, `ProviderSettingsProjectionTests`).
- The organization section is reachable through the detail sheet, which the
  providers page opens for a signed-in CLI account ("Details") or a key
  account ("Verbinden"). A CLI account that is not signed in has no sheet
  and therefore no organization key until it is signed in.

### Organization sources (verified 2026-10-08)

| Account | Source | Auth | Figure |
|---|---|---|---|
| Claude | `GET api.anthropic.com/v1/organizations/cost_report` | `x-api-key` + `anthropic-version` | month-to-date API cost of the organization |
| Codex | `GET api.openai.com/v1/organization/costs` | Bearer | month-to-date API cost of the organization |
| OpenRouter | `GET openrouter.ai/api/v1/credits` | Bearer (management key) | credits purchased and used, account-wide |
| Grok | `GET management-api.x.ai/v1/billing/teams/{team_id}/prepaid/balance` | Bearer (management key) + team id | prepaid balance of the team |

### Residual risks

- The Anthropic cost report is served under the beta admin surface
  (`/docs/en/api/beta/organization/...`); a shape change fails closed.
- OpenAI's `/v1/organization/costs` has user reports of 404 for some
  organizations (community thread 1365618); AISM shows "Abruf
  fehlgeschlagen" in that case and nothing else.
- Month-to-date depends on the provider's bucket snapping to UTC days; the
  detail line names the period so a user in another time zone is not
  misled.
- xAI documents neither the ACL the balance read needs nor the exact sign of
  `total.val` beyond "negative means credit". A 403 shows the permission
  text; an unexpected shape shows nothing.

## Addendum 2026-10-02: Grok usage and rate-limit facts

Grok documents no quota source, so its card says "Angemeldet (lokal
erkannt). Der Anbieter stellt kein Kontingent bereit." (wording since
2026-10-06) Without a live session
it adds "Nutzungszahlen erscheinen, sobald eine Grok-Session läuft.". The
card shows for every connected account, with or without facts (fixed
2026-10-02: it used to be hidden until a live session existed, as MiMo always
was). A later opt-in could use the xAI Management API (billing endpoints with
a team management key, https://docs.x.ai/management-api), which covers API
teams, not the Grok CLI sign-in; it is not part of this decision. AISM now shows what Grok itself writes
locally, and nothing more:

- **Newest session total.** The `turn_completed` entry in a live session's
  `updates.jsonl` carries session totals (input, output, cache read, cache
  write), including history Grok inherited when the session was resumed. Only
  the newest entry counts. Totals are never summed across turns, sessions or
  days, and there is no "heute" figure.
- **Grok-reported cost.** `costUsdTicks` divided by 10^10 is US dollars
  (Grok's sessions guide documents the unit). It is shown only when finite and
  not negative, only with the complete per-model totals, and always labelled
  "Kosten (laut Grok)" with the detail "Seit Sitzungsstart, inkl. übernommenem
  Verlauf". AISM never computes a cost. This is not a revival of the price
  table removed on 2026-09-04: no price, rate or model table exists, and a
  missing or implausible figure shows nothing.
- **Rate-limit state.** The overview shows "Rate-Limit: Erreicht, Stand HH:MM"
  only while the newest `retry_state` of a live session is `failed` or
  `exhausted` with `is_rate_limited == true`, and no later `turn_completed`
  exists. The time is that entry's own instant (`params._meta.agentTimestampMs`,
  else the integer `timestamp` in Unix seconds); an unreadable instant shows no
  row. A `retrying` state, a failure without the flag, or a later turn shows
  nothing. The present tense lasts as long as the hover card's 15-minute
  freshness window (§6); an older mark reads "Rate-Limit: Zuletzt erreicht,
  Stand ..." (amended 2026-10-05).
- **Never a quota.** No "übrig", no percentage, no remaining share is derived
  from any of this.

Only numbers and one flag are read. `reason`, commands, paths and every other
string in those entries are never kept, and a line that cannot be read ends the
evidence instead of letting an older value stand in. The values live in memory
(`SessionUsageSample`, `UsageProviderFacts`) and are never persisted. One
incremental reader per session folds this together with the background-task
snapshots of ADR-022, under the same size bounds.

## Amendments 2026-10-09

**Status:** accepted by Yannik on 2026-10-09. Implemented: the per-account
capabilities and the account-instance model, and OpenRouter OAuth PKCE
(amendment 2026-10-20, built 2026-10-20, live-checked 2026-10-21). Still
open: the second-instance launch wiring. Plan
packets P7 to P9
(`docs/superpowers/plans/2026-10-09-session-status-navigation-keychain-hover.md`)
implement them. Operator answers of the same day: Qwen keeps the visible
Terminal `/auth` sign-in (result "Anmeldung nicht prüfbar", key instances
only); Kilo Code gets the Terminal `/connect` path with a single instance
until a check with an installed client exists.
**Scope:** DomainCore account catalog and account states, AccountKit (secret
store, CLI runner, balance client), AppCore accounts model and a new account
instance registry, SessionSourceKit roots, InstallerKit per root, settings
detail sheet, usage overview. Amends decisions 1, 3 and 4 and adds two
decisions. The payer of a session is recorded in ADR-020 (amendment
2026-10-09).

### Context

Operator decision 2026-10-09 (Yannik): every provider in the account catalog
gets both a sign-in (the provider's OAuth or CLI login) and a way to store an
API key. Users mix them, for example Claude over an API key and Qwen over a
sign-in with a token plan. When both are set, AISM shows which path pays for a
session. A user with several accounts of one provider (example: five Claude
accounts) can add further accounts in the provider's detail sheet and sign each
one in. This decision supersedes plan 2026-10-08 section C
(`docs/superpowers/plans/2026-10-08-accounts-verification-and-deepseek-usage.md`),
which concluded that a key field for Claude Code or Codex "does nothing" and
kept one method per account.

Today each catalog entry has exactly one `signIn` (`.providerCLI` or
`.apiKey`) and one `signInCheck`, `AccountSignInState` makes `.signedIn` and
`.keyStored` mutually exclusive, and the catalog id is the account identity
everywhere (Keychain item, id-keyed dictionaries, accessibility ids, usage
card ids). The capability facts per provider come from official docs
(2026-10-09) and the P0 account matrix run against the installed clients the
same day; the per-provider rows live in the provider guide
([provider-integrations.md](../guides/provider-integrations.md), section
"Account capabilities").

Core rule 1 still binds: a section that cannot do something says so and names
the reason, it never offers a button that only looks like it works.

### Decision A1: two methods per account

Every `UsageAccountDescriptor` declares two capabilities instead of one
`signIn` and one `signInCheck`:

- **Sign-in capability**, one of:
  - `backgroundCLI`: the provider's documented login command runs in the
    background as in decision 1 (hidden pseudo-terminal).
  - `terminalCLI`: the client signs in only inside its own TUI; AISM opens a
    visible Terminal window (amended decision 1 below).
  - `oauthPKCE`: a documented OAuth PKCE flow of the provider that yields a
    key (OpenRouter, amended decision 4 below).
  - `none(reason)`: the provider documents no sign-in outside its own app or
    console. The sign-in section shows the reason and no button.
- **Key capability**, one of:
  - `verifiedBy(source)`: a documented endpoint answers for the key
    (DeepSeek, Kimi platform, OpenRouter: the balance sources of decision 4).
  - `handedToClient(command)`: a documented client command takes the key
    (today only `codex login --with-api-key`, key on stdin, never in
    arguments, environment or logs, after an explicit confirmation that it
    replaces the ChatGPT sign-in of that root).
  - `storedOnly`: the key is kept in the Keychain and not sent; it reads
    "gespeichert, nicht geprüft", never counts as verified and never counts
    as the payer of a session. This replaces the key wording "API-Schlüssel
    hinterlegt" of decision 5 for such keys; P7 updates the tests that pin
    the old text.

The account carries two independent method states (`signIn`, `key`) instead
of the exclusive `AccountSignInState`. The account is verified when either
method is verified; a `storedOnly` key never verifies. The organization
method of the 2026-10-08 amendment stays a third, opt-in method and is
unchanged. Configured methods never decide who pays for a session (ADR-020,
amendment 2026-10-09).

### Amended decision 1: visible Terminal sign-in for TUI-only clients

A client whose sign-in runs only inside its interactive TUI (Gemini "Sign in
with Google", Qwen `/auth`, Kimi `/login`, Mistral `vibe --setup` or first
run, and Kilo `/connect` until its command is verified) may be signed in
through a visible Terminal window that runs the provider's own, unmodified
client in the account's root and names the in-client command to type
(operator decision D2). The rest of decision 1 holds: AISM never reads,
stores or forwards a token the client keeps, reads no token file, cannot
read the window and keeps nothing of it. Success is claimed only per
decision 2: a documented status command, or where none exists a new or
changed credential file (fingerprint only), reported as "Angemeldet (lokal
erkannt)". Without either the result reads "Anmeldung nicht prüfbar". Claude
and Codex keep their background sign-in through their own CLI. A launch
script, if P7 uses one, holds only the CLI path, the root variable and the
command, and is removed after use.

### Amended decision 3: Keychain slot and instance names

- A new slot `<id>#key` holds the API key only for providers whose bare
  `<id>` item is not already the key, that is the CLI-first accounts
  (`claude`, `codex`, `grok`, `mimo`, `kilo`). For key-only accounts
  (`qwen`, `deepseek`, `kimi`, `gemini`, `mistral`, `zai`, `openrouter`) the
  bare item stays the key. Every existing bare item stays readable in place,
  with the same name and bytes, and absent stays distinct from unreadable.
- Further accounts of one provider (amendment A2) use `<id>@<n>` with
  `n >= 2`, plus the existing slot suffixes: `claude@2#key`,
  `claude@2#admin`, `grok@2#admin.team`, `deepseek@2`. Instance 1 keeps the
  bare names.
- `@` and `#` never occur in a catalog id. Instance and slot names are
  account names only; they never pass through the session-id `split("#")`
  logic, and a session id never becomes a Keychain name.
- `AccountSecretSlotTests` proves names, collision freedom and the
  back-compat read of every existing bare item.

### Decision A2: account instances

- A local registry in preferences under a versioned key holds the further
  accounts of a provider: `{provider id, instance number, user label, root
  path, origin}` with origin `createdByAISM` or `adopted`. Key-only
  providers have no root path. Instance 1 is the existing account with the
  bare id and the provider's default root; it needs no registry entry, and an
  absent key means "only instance 1". `usageAccountMode.<providerID>` is read
  as instance 1's mode. A format change of the key needs a migration and
  compatibility tests (core rule 5).
- Sign-in instances exist only for providers whose client honors a root
  variable and only after an isolated check proved it. P0 (2026-10-09)
  proved `CLAUDE_CONFIG_DIR`, `CODEX_HOME`, `GROK_HOME` and `MIMOCODE_HOME`;
  `KIMI_CODE_HOME` and `VIBE_HOME` are documented, `GEMINI_CLI_HOME` is
  inferred, and all three stay unproven until the client is installed and
  checked. Qwen has no root variable and gets
  key instances only. Key-only providers get key instances.
- New roots are created under
  `~/.config/ai-session-monitor/accounts/<provider>-<n>`; an existing folder
  can be adopted (operator decision D4). Removing an instance deletes only
  its own Keychain items and registry entry, never a provider's credential,
  never a root AISM did not create, and never instance 1. Instance numbers
  are not reused while any item of that number exists.
- Every sign-in, sign-out, status and quota call of an instance passes the
  root variable through an environment overlay. Credential-file paths that
  are HOME-relative today (`.grok/auth.json`, `.local/share/kilo/auth.json`,
  `.qwen/oauth_creds.json`) resolve per root.
- Hooks and the status line are installed into an added root only as part
  of "Konto hinzufügen", which states this, and are removable with the
  instance (operator decision D5).
- **Privacy.** The root path is personal and stays in the local registry.
  The relay wire, the session state, logs and diagnostics carry at most
  `SHA-256(root path)` truncated to 16 hex characters, computed on both sides
  from the same canonical form of the path (P8 fixes the form and tests it),
  following the `hostWindowToken` precedent. User labels are free text the
  user typed; they never leave the app (no wire, no session state, no
  diagnostics). AISM never fills a label from an email address or account
  name it read from a client.

### Amended decision 4: OpenRouter sign-in through OAuth PKCE

Operator decision D3 (accepted 2026-10-09): AISM uses the provider's own
OAuth flow wherever one is documented, which today is only OpenRouter.

- The user clicks the sign-in button; AISM opens `https://openrouter.ai/auth`
  in the default browser with a loopback callback URL and a PKCE code
  challenge. The code verifier stays in memory for the pending flow only.
- The callback is received by a listener bound to 127.0.0.1 through the
  existing `requiredLocalEndpoint` pinning, on an ephemeral port, open only
  while that one sign-in is pending (at most 10 minutes, or until cancel),
  accepting one request on the callback path and nothing else.
- AISM exchanges the code at `POST https://openrouter.ai/api/v1/auth/keys`
  (host already allowed). The request sends only the code and the verifier.
  From the answer only the key is kept and written to the account's Keychain
  item (bare `openrouter` or `openrouter@<n>`); the body is dropped. The key
  is then checked through the existing `GET /api/v1/key`.
- This is the first POST and the second loopback listener. The transport's
  "GET only" rule (amendment 2026-10-08, decision 3) gains exactly this one
  request, behind the same host check, ephemeral session and timeout;
  `NetworkBoundaryPinningTests` gains the matching allowances (one listener
  file, one POST site, the browser link) and nothing broader. The host
  allowlist is unchanged.
- It runs as its own slice after P7.

### Consequences

- Every catalog provider shows a sign-in section and a key section; an
  unavailable method names its reason.
- Accounts multiply Keychain reads; P7 depends on the noninteractive
  Keychain refresh of plan packet P2.
- The data inventory and the privacy text list the new Keychain names, the
  instance registry and the root hash once the code exists; until then they
  carry them as planned.
- P0 could not exercise Gemini, Kimi, Mistral and Kilo (clients not
  installed) or any real sign-in. Those rows stay "docs only" or
  "unavailable" in the provider guide and in the UI until checked.

### Residual risks

- Keyless Claude Console sign-ins are not separated by `CLAUDE_CONFIG_DIR`
  according to Claude's docs, and P0 could not test it without a real
  login. P8 marks that combination unsupported if the isolated check fails.
- A visible Terminal sign-in cannot be observed. Where a provider documents
  neither a status command nor a credential file, AISM never learns whether
  it worked.
- OpenRouter's PKCE parameters and the shape of the key answer are taken
  from the docs and must be confirmed against the live flow in the slice.

## Amendment 2026-10-16: Muse, Cursor and Antigravity sign in without a quota source

**Status:** accepted with the three catalog accounts (Muse, Cursor,
Antigravity).

### Decision

Muse, Cursor and Antigravity are signed in but document no quota source, so
their cards say "Angemeldet. Der Anbieter stellt kein Kontingent bereit." Muse
was probed on 2026-10-13: its MSP `usage/read` observes nothing without a model
frame, and it names `/usage` inside its own session as the place to look.
Cursor and Antigravity document none. No new network call is added; the rule of
ADR-021 decision 5 stands.

## Amendment 2026-10-20: OpenRouter PKCE boundary, sign-in states, client quota gates

**Status:** accepted by Yannik on 2026-10-20 (sections 1 to 4 of the draft in
`docs/superpowers/plans/2026-10-20-provider-signin-quota/`), built on
2026-10-20 and live-checked on 2026-10-21. No section adds a host:
`AccountBalanceEndpoint.allowedHosts` is unchanged. No persisted format
changes.

### 1. OpenRouter PKCE: the concrete boundary

Amended decision 4 (2026-10-09) accepted the flow and named its allowances in
general terms. This section pins them to files and budgets. It narrows
decision 4 and does not widen it.

- **Flow values** (`AccountKit/OpenRouterPKCE.swift`, pure).
  `OpenRouterPKCE.authorizationURL(base:port:challenge:state:)` appends to the
  given base exactly `callback_url=http://127.0.0.1:<port>/callback`,
  `code_challenge`, `code_challenge_method=S256`, `state` and `key_label`.
  `OpenRouterPKCE.Flow` draws a 32-byte verifier and a 16-byte `state`, both
  base64url, held in memory for the pending flow only. Docs: OpenRouter OAuth
  PKCE guide, https://openrouter.ai/docs/use-cases/oauth-pkce, read
  2026-10-20.
- **Listener** (`AccountKit/OAuthLoopbackListener.swift`). `NWListener(using:)`
  with `requiredLocalEndpoint` on `NWEndpoint.Host("127.0.0.1")`, port chosen
  by the system. It stays open while one sign-in is pending, at most 10
  minutes (`OAuthLoopbackListener.lifetime`, the code lifetime), or until
  cancel. It serves exactly one request: it reads at most 8 KiB of the first
  request head on any connection and no body, then stops listening and
  cancels every other connection unread. Only `GET /callback` with the
  expected `state` (passed in at start, compared in constant time) and a
  `code` continues the flow; anything else ends the sign-in as failed and the
  user starts again. It logs nothing from the request.
- **Exchange** (`AccountKit/AccountBalanceClient.swift`). One `post` on the
  existing ephemeral transport, allowed only for the exact URL
  `AccountBalanceEndpoint.openRouterKeyExchange`
  (`https://openrouter.ai/api/v1/auth/keys`), behind the same `isAllowed`
  host check and body cut as `get`, without an `Authorization` header. Body
  `{code, code_verifier, code_challenge_method}` (`OpenRouterPKCE`); the
  method `S256` is the one value beyond the code and the verifier that
  amended decision 4 named, and it carries no secret. From the answer only `key`
  is kept (`OpenRouterPKCE.exchangedKey`). `AccountsModel.signInWithBrowser`
  stores it through the existing `saveAPIKey` path in the account's default
  slot, the bare item `openrouter` (amended decision 3), and the existing
  `GET /api/v1/key` check follows. Browser sign-in covers the catalog row
  only (`canSignInWithBrowser`); further instances `openrouter@<n>` keep key
  entry. This narrows amended decision 4, which also named `openrouter@<n>`.
- **Ending the flow.** "Abbrechen" (`cancelBrowserSignIn`), closing the last
  overview or settings surface (`surfaceDidClose`) or a key the user stores
  meanwhile ends a pending flow at any step. A key issued during an exchange
  that was ended by then is not stored. After a cancel or a closed surface
  the message says that OpenRouter already issued it; after a stored key the
  flow ends without a message of its own.
- **Browser open** (`AppKitUI/OpenRouterSignInOpener.swift`). The file holds
  the literal `authorizationBase = "https://openrouter.ai/auth"`, builds the
  URL from that base and passes it to its one `NSWorkspace.shared.open(`.
- **Guards.** `NetworkBoundarySweepTests.allowances` names the three new
  files (the listener with the `Network` APIs and host `127.0.0.1`, the PKCE
  values with host `127.0.0.1`, the opener with host `openrouter.ai`), and
  `testOAuthCallbackListenerStaysOnLoopback` pins the listener to loopback.
  `NetworkBoundaryPinningTests` applies the accepted-connection rule to the
  listener file, raises the `urlSessionBudget` of `AccountBalanceClient.swift`
  to `(1, 2, 2)` for the one POST site, adds the opener to `openBudget` with
  host `openrouter.ai`, and traces exactly one bound form
  (`OpenRouterPKCE.authorizationURL(base: Self.authorizationBase`) back to the
  `authorizationBase` literal.
- **Catalog.** openrouter's sign-in capability is `.oauthPKCE`; it is the
  only row with that capability.

**Live check (2026-10-21, with Yannik).** Steps 1, 2 and 4 ran in a sandbox
(`HOME`, `CFFIXED_USER_HOME`, socket, state, settings, provider home and
preferences file in a temp directory); step 3 ran in the deployed app.

1. Pass: OpenRouter accepted `callback_url=http://127.0.0.1:<port>/callback`
   and redirected the browser to it with `code` and `state`.
2. Pass: the exchange at `POST /api/v1/auth/keys` returned a key. The
   flow reached the Keychain write, which runs only with a key from a
   successful exchange; the write itself failed because the sandbox `HOME`
   has no keychain.
3. Pass (deployed app): after a browser sign-in the row showed the stored
   key with a remaining limit or balance, which AISM shows only from a
   `GET https://openrouter.ai/api/v1/key` answer with `limit_remaining`.
4. Pass: `lsof` showed the listener only on 127.0.0.1 and only while the
   sign-in was pending.

AISM has no `localhost` fallback: a `localhost` callback may resolve to
`::1`, which the listener does not serve. This result replaces the
2026-10-09 residual risk that the PKCE parameters and the key answer were
taken from the docs only.

Residual risk, found in step 2: a Keychain write that fails after a
successful exchange leaves the issued key at OpenRouter, and the message
does not say so. The user deletes such a key under openrouter.ai/settings/keys.

### 2. Sign-in states that are not "signed out"

Corrects amendment 2026-10-16, whose decision text says Cursor and
Antigravity "are signed in". The code returned `.signedOut` for them, and
neither catalog row had a sign-in check. Owner decision D1 = (b),
2026-10-20.

- Cursor and Antigravity are not usage accounts. Their rows left
  `UsageAccountCatalog.all`; `UsageAccountCatalog.unsupported` names them
  with the reason "<Name> meldet sich in der App an. AISM hat keinen
  dokumentierten Statusbefehl." The settings page keeps both as status-source
  integrations and adds the line "Nutzungskonto nicht unterstützt: <Grund>".
  AISM shows no sign-in state, no key entry and no quota for them.
- A key a user stored for either account before stays in the Keychain until
  the user removes it: the settings row offers "Gespeicherten Schlüssel
  entfernen …" while the bare item exists (noninteractive read; an item the
  Keychain will not hand over without asking counts as existing, a failed
  read does not). `removeUnsupportedKey(for:)` deletes only that item. AISM
  never sends or uses the key.
- `none(reason:)` keeps one meaning: the account has no sign-in, only a key.
- The overview shows `.notCheckable` and `.checkFailed` accounts as cards
  without metrics that name the state ("Anmeldung nicht prüfbar.",
  "Anmeldung konnte nicht geprüft werden.") instead of "Nicht angemeldet".
  Settings groups them under "Anmeldung unklar". The quota gate is
  unchanged: only a connected account reads a quota.
- Muse keeps its credential-file check. The 2026-10-16 card text
  "Angemeldet. Der Anbieter stellt kein Kontingent bereit." is corrected to
  the wording the code shows for a found credential: "Angemeldet (lokal
  erkannt). Der Anbieter stellt kein Kontingent bereit.", because a file
  found on disk is not a checked sign-in.

### 3. Quota gates for client sources

Extends amendments 2026-10-07 (Codex) and 2026-10-08 (Claude). Core rules 1
and 4: a value from before the current sign-in is not a current value.

- **Codex.** The fallback windows (live session sample and session-log
  `rate_limits`) count only when observed after the last modification of
  `~/.codex/auth.json`, read as file metadata only, the gate the plan label
  already used. Without a readable modification time there is no window. A
  value shown from before a newer sign-in is dropped when the next live read
  fails.
- **Claude.** The fallback status-line snapshot, and a value already shown,
  count only when observed after the first `claude auth status` result of
  this process that reports signed in. A changed plan or method or a return
  from signed out moves that point; a failed or unchecked status leaves it.
  The boundary lives in memory; AISM reads no Claude credential file or
  Keychain item (decision 1). After an app start the snapshot waits for the
  next `get_usage` answer or a newer status-line write.
  Residual risk: `claude auth status` gives AISM no account identity
  (`AccountCLIStatusParser.claudeStatus` keeps the plan and the method and
  drops e-mail and organization), so a direct
  switch between two Claude accounts with the same plan and method does not
  move the boundary. That snapshot stays until the next `get_usage` answer
  and dims after 15 minutes. The gate does not claim account isolation.
- **Claude, no subscription limit.** An explicit JSON boolean
  `rate_limits_available: false` from `get_usage` reads "Claude Code meldet
  für diese Anmeldung kein Abo-Limit." instead of "Der Anbieter stellt kein
  Kontingent bereit."; a missing, null or mistyped field is never read as
  "no subscription limit" and counts as a failed live read, so the gated
  fallback of this section applies.

### 4. Text corrections

Following this ADR's convention, the earlier text stays as written and these
corrections apply:

- Decision 1 lists `kilo auth login` among the background commands. The
  catalog runs `/connect` in a visible Terminal: Kilo signs in under amended
  decision 1 (visible Terminal sign-in). Kilo documents `kilo auth login` as
  well, but the check that it completes without TUI input could not run on
  2026-10-21 (the Kilo CLI is not installed), so the `kilo` row stays
  `terminalCLI`.
- The quota-source table names "Status-line snapshot" for Claude. Since
  amendment 2026-10-08 the source is Claude Code `get_usage`, with the
  snapshot as fallback under the gate of section 3.
- Amendment 2026-10-16: see section 2.
- Decision 1, "Abmelden (2026-10-02)", lists `claude auth logout`,
  `codex logout` and `grok logout`. Its rule, a non-interactive logout
  documented in the client's `--help`, also covers Meta Muse: the catalog
  row `muse` carries `signOut: ["logout"]` (`muse logout`), so the detail
  sheet offers "Abmelden" for Muse under the same conditions.

## Amendment 2026-10-24: browser-first sign-in for every catalog account

Owner decision of 2026-10-23, binding: sign-in is browser-first and official
only. Every "Anmelden" of every catalog account leads straight into a
sign-in, in this order of preference:

- (a) a documented OAuth or PKCE flow of the provider (OpenRouter, amended
  decision 4);
- (b) the provider's own CLI sign-in, which opens the browser itself: in the
  background where the installed `--help` proves a non-interactive login
  with a status command or credential file to check (decision 1), otherwise
  in a visible Terminal (amended decision 1);
- (c) the provider's official API-key page opened in the browser plus the
  paste field of the sheet.

No button without an action, no dead or disabled "Anmelden". Rule 2 stands:
no unofficial endpoints, no foreign OAuth clients, no reading of another
tool's tokens. An account without a documented quota source may be signed
in and says that the provider exposes no quota ("stellt kein Nutzungslimit
bereit"); its key is stored and never sent (§4).

### 1. Catalog

`UsageAccountSignInCapability.none(reason:)` is gone. Its replacement
`apiKeyPage(URL)` is route (c): the capability carries the page, so
DomainCore owns the route and the host. `UsageAccountSignInCapability.route`
names (a) `oauth`, (b) `providerCLI` or (c) `apiKeyPage` for every row.
`UsageAccountCatalog.signInPageHosts` lists every host a sign-in may open
(`openrouter.ai`, `platform.deepseek.com`, `platform.kimi.ai`,
`aistudio.google.com`, `console.mistral.ai`, `docs.z.ai`), and
`isDocumentedSignInPage` accepts only https on one of them. The PKCE
authorization page moved into the catalog
(`UsageAccountCatalog.openRouterAuthorizationPage`). A CLI or OAuth row may
carry a `keyPage` for the key method's link; a route (c) row carries its page
in the capability. These pages are opened in the browser and never requested.

### 2. Routes per provider

| Account | Route | Action | Evidence |
|---|---|---|---|
| claude, codex, grok, mimo | (b) background | `claude auth login`, `codex login`, `grok login`, `mimo providers login --provider xiaomi` | unchanged (decision 1) |
| qwen | (b) Terminal | `qwen`, `/auth` | matrix L15/L16; owner decision D1 (2026-10-20) keeps the Terminal route, no key page is verified. Deviation from the orchestrator's tentative mapping (key page) recorded |
| kimi | (b) Terminal | `kimi`, `/login` | matrix L14b: Kimi Code's device OAuth belongs to Kimi's own client; owner decision D1. Deviation from the tentative mapping (key page) recorded |
| gemini, kilo | (b) Terminal, program runs | `gemini` then "Sign in with Google", `kilo` then `/connect` | unchanged (amended decision 1); kilo background login waits for plan P2 |
| mistral, muse | (b) Terminal window, command typed | `vibe --setup`, `muse login`: the catalog's `terminalSignInCommand`; AISM opens a fresh Terminal instance (`open -n -a Terminal`, no file) and shows the command with a copy button, because `open -a Terminal` runs a file without arguments and no shell or AppleScript indirection is allowed | matrix L10, L34 (VD); the old code started the bare program |
| deepseek | (c) key page | `https://platform.deepseek.com/api_keys` | matrix L13 "key only" (VD); page from the AISM check of 2026-10-01 |
| zai | (c) guide (`UsageAccountKeyPageKind.guide`) | "Anleitung öffnen": `https://docs.z.ai/devpack/quick-start`, the documented guide that names where the key is created (Plan Overview); the sheet says no direct key page is verified | matrix L17 "key only", no key-page URL verified |
| openrouter | (a) PKCE | `https://openrouter.ai/auth` | amended decision 4, live 2026-10-21 |

### 3. Settings

The row's one primary action is "Anmelden" (`providers.signIn.<id>`) for
every route: a background login starts as before, a Terminal login opens
the program in Terminal, the PKCE flow starts from the row too, and route
(c) opens the key page and the sheet with the paste field in one step
(`AccountsModel.startKeyPageSignIn`, `detail.keyPageSignIn` in the sheet).
A Terminal route whose program is missing has no sign-in to start; its row
shows "Details" and the sheet names the missing program and takes a key.
The "Verbinden" family (`providers.connect.<id>`) is gone. Route (c) yields
the foreground to the browser and keeps the settings window where it is,
because the user comes back to paste the key (`SignInFocusPolicy`). The
row's "Anmelden" of a Terminal or key-page route opens the detail sheet as
well, so the Terminal instruction or the paste field is in view
(`ProviderDetailSheet.signInOpensDetails`).

Opening a page goes through the injected `Environment.openSignInPage`, so
tests never open a browser; the model checks the page against the catalog
allowlist before the opener sees it, and the opener
(`AppKitUI/SignInPageOpener.swift`, one `NSWorkspace.shared.open(` site)
checks it again with `UsageAccountCatalog.isDocumentedSignInPage` before the
call. `NetworkBoundaryPinningTests.openBudget` binds that site to the same
host set as `UsageAccountCatalog.signInPageHosts`; the OpenRouter opener
keeps its own `https://openrouter.ai/auth` literal for the pin, and
`SettingsControlInventoryTests` asserts it equals the catalog page. The
pasted key takes the typed-key path
(`saveAPIKey`): Keychain item of the account, one check against the row's
documented balance endpoint where `verifiedBy` names one (DeepSeek), nothing
sent otherwise (Z.ai).

### 4. Evidence and gaps

The research matrix verifies no key-page URL for any provider. The DeepSeek,
Kimi, Gemini, Mistral and OpenRouter pages rest on AISM's reachability
check of 2026-10-01; Z.ai opens a docs page; Qwen has no verified page and
no link. The `gemini`, `vibe`, `mimo`, `kimi` and `kilo` CLIs were not
installed on 2026-10-24, so their `--help` was not re-read for this
amendment. The guide
([provider-integrations.md](../guides/provider-integrations.md), "Browser-first
sign-in audit") carries the per-account audit table.

Tests: `UsageAccountCatalogInvariantTests.testEveryCatalogAccountHasABrowserFirstSignInRoute`
iterates over every catalog account, asserts its route and that every page
is https on a documented host; `KeyPageSignInTests` covers the opener, the
focus policy, the failed open and the pasted key's storage and single
documented send. `NetworkBoundarySweepTests` lists the catalog's hosts as
opened-only.

## Amendment 2026-11-21: Antigravity status-line quota, Muse CLI usage, and P8b multi-account gate

Owner decisions A1 and A2:

- **Antigravity (`antigravity`) returns to `UsageAccountCatalog.all`.** Only
  `cursor` remains in `UsageAccountCatalog.unsupported`. Antigravity signs in
  through its documented CLI route `agy acp --login` (`terminalCLI` command
  shown in a fresh Terminal window with a copy button; (superseded 2026-11-25)
  sign-in presence comes
  from `.gemini/oauth_creds.json` or `.gemini/antigravity/oauth_creds.json`
  existence only, never reading token contents). Quota and session token counts
  arrive through Antigravity CLI's official `statusLine` contract in
  `~/.gemini/antigravity-cli/settings.json` (`stack_with_default: true`,
  wrapping any foreign command via `--wrap`), writing numbers and future reset
  timestamps into `<quotaDir>/antigravity.json` (`0600`, read via `O_NOFOLLOW`).
  AISM never calls Antigravity's local `127.0.0.1` Connect-RPC server and never
  reads Google OAuth credentials.
- **Meta Muse (`muse`) quota via `muse usage --json`.** When signed in, AISM
  runs the vetted `muse` binary (`usage --json`, bounded timeout, stripped
  loader environment, no token read) and parses numeric usage windows; when
  unavailable, the detail sheet keeps the `/usage` guidance.
- **Multi-account instances (`P8b`).** `AccountsModel.addAccountInstance` and
  `removeAccountInstance` wire further instances (`<provider>@<n>`) in the
  provider detail sheet. Key-only accounts (`openrouter`, `deepseek`, `zai`,
  `qwen`) allow immediate Keychain-isolated instances. Sign-in-root accounts
  (`claude`, `codex`, `grok`, `mimo`) expose instance creation only when the
  provider is listed in `tokenSeparationVerifiedProviders` (per
  [b1-account-root-isolation-2026-10.md](b1-account-root-isolation-2026-10.md)),
  never reuse removed instance numbers or managed directories, reject symlinked
  adopted roots, and delete a directory on removal only when it is a real
  directory inside `<Application Support>/account-roots`.

## Amendment 2026-11-25: Antigravity asks its CLI, Gemini is no account, Cursor host, sign-in stays

Owner decisions of 2026-11-25.

- **Antigravity.** Replaces the credential-file check of 2026-11-21 (A1). The
  sign-in check is `agy models`: exit 0 is signed in, exit 1 with "Please sign
  in" is signed out, anything else is a failed check. After a confirmed sign-in
  AISM asks `agy -p "/usage" --output-format json`, at most once a minute unless
  forced, in its own directory. Measured with 1.5.17: no model turn, no tokens,
  no new conversation file. Signed out, that second command opens the browser,
  so it never runs without the check
  right before it; a sign-out in that instant is the accepted rest. Window lengths come from the answer. The
  status-line snapshot stays as fallback and is dropped after a stated
  sign-out, as is one from before the sign-in this run saw first. An unchecked sign-in adds none. The
  probe left no session in AISM's store (checked after several runs). AISM still reads no token and makes no network call for it.
- **Both routes compared for consumer logins.** Reusing a provider's OAuth token
  or client id was compared with asking the provider's own client. The client
  route was measured for Claude (`get_usage`), Codex
  (`account/rateLimits/read`) and Antigravity (`/usage`): each answered. It
  refreshes its own token and needs no token access by AISM, so rule 2 of
  AGENTS.md stays as it is. Token reuse was not implemented or run.
- **Gemini** is no usage account. Its row is in `UsageAccountCatalog.unsupported`;
  a stored key stays in the Keychain until the user removes it. The `gemini-cli`
  hook adapter is unchanged. `aistudio.google.com` left `signInPageHosts`.
- **Cursor** may send a team's admin key to `POST https://api.cursor.com/teams/spend`
  (added in `f11a2cfd` without this record). The documentation was read again
  on 2026-11-25: Basic auth, Enterprise teams only. AISM sums `spendCents`
  (on-demand, without included usage) over the billing cycle that starts at
  `subscriptionCycleStart`. An answer with more than one page, or without the
  cycle start, is a failure. No live call has been made.
- **A sign-in stays until the user or the provider's client ends it.** A check
  without an answer (timeout, network, crash) keeps the
  account and its last value with that value's time; it never reads as signed
  out. This changes plan F8 ("no number next to a failed check"). A failed save
  of an organization key no longer removes a working one.
- **OpenCode Go (`opencode.ai/inference/go/v1/usage`).** OpenCode's documented
  Go plan usage endpoint (`https://opencode.ai/docs/console/go/#usage`) is
  added to `AccountBalanceEndpoint.allowedHosts` pinned to the exact HTTPS path
  `/inference/go/v1/usage` with redirect-following disabled (both same-host and
  cross-host). Requests carry a user-entered OpenCode API key from Keychain
  slot `"opencode#key"` (`Authorization: Bearer <API_KEY>`) and run only while
  Usage Overview or Settings is open. All three documented meters (`rolling`,
  `weekly`, `monthly`) with status `"ok"` or `"rate-limited"` and whole-number
  percentages `0...100` must parse cleanly; any missing or malformed meter fails
  closed. `401` maps to `.unauthorized`, `403` to `.forbidden` (key-scoped copy
  without guessing workspace state), and `404` to `.failed`. Without a stored
  API key, zero network requests are made and AISM displays an explicit hint.
  Live verification against an authenticated Go API key remains open until one
  is available.
