# Core function review, 2026-11-25

Baseline: `main` at `e0a302f0`, gate exit 0 (3,828 tests passed, 39 skipped, 0 failed, no warnings). Fix branch: `fix/core-signals-navigation-signin`. No login, app start or deploy was part of this review.

## How it was checked

- Seven read-only Sonnet 5.5 packages: recent core diff (A), signals (B), navigation (C), sign-in and quota (D), provider research (E1, E2), documents against target (F).
- Fable 5.1 cross-checked 42 research claims against raw vendor pages (E1, E2) and reviewed the fix diff cold.
- Antigravity Neon (`gemini-4-neon-high`) ran four times. The `devkit` route gives it no file or web access. Its first three runs (A+D, B+C, E1+E2) could therefore only test the reports for consistency. A fourth run received code excerpts and the diff: it agreed or partly agreed with B-02, C1, C3, C5, D-03, A-02, A-05 and A-06, refuted none, and had too little code for D-05. Package F was not checked by Neon.
- "Proven live" below means observed in the state of the running app or in a real client's output. Everything else is read from code or tested with fakes.

## Answers to the three questions

| Question | Answer |
| --- | --- |
| Are session signals reliable? | Hook events from Claude Code, Codex and Antigravity arrive in the running app. Grok arrives through local files only, with no hook event in the state. The other ten integrations have no session in the state, so their delivery is unknown. Claude has a confirmed gap after ESC (B-02). |
| Does window switching work for every AI? | No, and nothing is recorded for the current build. The host decides, not the AI. Recorded hosts are VS Code only, and the newest record (2026-11-19) predates the running build (2026-11-21). Of 8 November records 3 are verified, 4 refused, 1 failed. All 59 editor-CLI records date from August. |
| Does sign-in show quota for every provider? | No. 7 of 16 accounts have a quota source, 9 have none. For four of them (Qwen, Kimi, Gemini, Mistral) the sign-in itself cannot be detected. The only live sign-in on record is OpenRouter (2026-10-21). |

## Signals per provider

W works in code, B best effort, M missing, U unknown, L seen live.

| Provider | Working / finished | Waiting | Abort | End after kill | Main gap |
| --- | --- | --- | --- | --- | --- |
| claude-code | W L | W | **M (ESC)** | B | B-02 |
| codex | W L | W | W | B | OTLP channel rejected (B-01) |
| antigravity | W L | W | W | B | none found |
| grok | B L (local files) | B | U | B | hooks installed, no hook event seen |
| qwen-code, muse-code | W | W | U | B | no live session |
| opencode, mimo-code, kimi-code | W | W | W | B | no live session |
| cursor, cline, droid | W | M / M / W | W / W / U | B | unclear after 20 min without events (B-04) |
| gemini-cli | W | M (suspected) | U | B | permission wait invisible (B-03), B-04 |
| mistral-vibe | M / W | M | M | M | `post_agent` only |

Resume is unverified for every provider. Subagents and background shell commands are best effort or missing outside Claude, Codex, Grok and Antigravity.

## Window switching per host

| Host | Result | Evidence |
| --- | --- | --- |
| VS Code | exact window if the folder name is unique, else chooser | older builds only |
| Cursor, Antigravity, Windsurf | same path as VS Code | code only |
| Apple Terminal | window today; exact tab with the C1 fix | code and test, live run open |
| iTerm2, Ghostty, Warp | window at best, marked seen without a tab check (C3) | code only, iTerm2 and Ghostty not installed |
| Zed | window menu, unverified | code only |
| cmux, JetBrains, kitty, WezTerm, Alacritty, Claude Desktop, Codex app | no jump; "Fenster auswählen" only hides the panel (C7) | traced |
| tmux, ssh | no exact jump | traced |

Accessibility: the bundle is ad-hoc signed and the Mac has no signing identity. A rebuild is expected to invalidate the Accessibility, Automation and Screen Recording grants. Whether the running app is trusted now is unknown.

## Sign-in and quota per provider

Third-party OAuth: only OpenRouter offers it without registration (PKCE). Anthropic and Google forbid reuse of their consumer logins by other software, so AISM hands those sign-ins to the vendor's CLI. OpenAI's program is a limited trial.

| Account | Best sign-in | Documented quota source | State here | Verdict |
| --- | --- | --- | --- | --- |
| Claude | `claude auth login` | status line `rate_limits` | status shape checked live | keep; `get_usage` is undocumented, accepted 2026-10-08; check D-01 |
| Codex | `codex login` | app-server `account/rateLimits/read` | shapes match 0.171.0 | keep |
| Antigravity | `agy acp --login` | status-line JSON | quota file fresh | keep; sign-in check wrong file (D-05) |
| Muse | `muse login` | `muse usage --json` (client help only) | answers `no_allowance` | card wording wrong (D-02) |
| OpenRouter | OAuth PKCE | `/api/v1/key` | sign-in live 2026-10-21 | keep |
| DeepSeek | API key | `/user/balance` | fakes only | keep |
| Kimi | `kimi`, `/login`; platform key | Moonshot balance, platform key only | not installed | keep |
| Grok | `grok login --oauth` | none | command changed here | one live login needed |
| OpenCode | `opencode auth login` | Go plan: `GET opencode.ai/inference/go/v1/usage` | not used by AISM | candidate, needs ADR-021 amendment |
| Cursor | `cursor-agent login` | Team Spend, Enterprise admin key | not installed | amend ADR-021; keep binary name |
| Qwen | `qwen`, `/auth` | none | installed | wording stale: Plus/Pro OAuth is back |
| Gemini | `gemini` in Terminal | none (TUI only) | not installed | keep |
| Mistral | `vibe --setup` | none | not installed | keep |
| MiMo | `mimo providers login` | none | not installed | `whoami` is client help, not docs |
| Z.ai | key guide | none | stored only | keep |
| Kilo | `kilo`, `/connect` | none | not installed | keep |
| GitHub Copilot | `copilot login` | user billing endpoint, "Plan" read permission | not in catalog | candidate |

`~/.local/bin/agent` on this Mac is Grok. Do not add an `agent` fallback for Cursor; Cursor's installer removes that link.

Sources, all retrieved 2026-11-25: code.claude.com `legal-and-compliance` and `statusline`; google-gemini/gemini-cli `docs/resources/tos-privacy.md`; antigravity.google `terms`, `docs/cli/acp`, `docs/cli/statusline`, `docs/install`; learn.chatgpt.com `docs/auth`, `docs/app-server`; developers.openai.com `siwc/quickstart`; openrouter.ai `docs/guides/overview/auth/oauth`; api-docs.deepseek.com `api/get-user-balance`; platform.kimi.ai `docs/api/balance`; opencode.ai `docs/go`; QwenLM/qwen-code `docs/users/configuration/auth.md`; cursor.com `docs/api`; docs.z.ai `legal-agreement/subscription-terms`; docs.github.com `rest/billing/usage`; dev.meta.ai `docs/muse-code/auth`; kilo.ai and docs.mistral.ai CLI references. Not opened: Kimi help centre, Aliyun `bl`, Cline API auth, Factory quickstart.

## Fixed on the branch

| ID | Change | Test |
| --- | --- | --- |
| C1 | In a plain Apple Terminal the relay takes the tty from the agent process; never under tmux, screen or another host | `ProcessInspectorTTYTests` |
| C5 | A terminal emulator's title no longer becomes a workspace root | `ElectronWorkspaceFallbackTests` |
| D-03 | Grok signs in with `--oauth` | catalog pin |
| D-04 | OpenCode has no "Abmelden" button; its logout opens a picker nobody can answer | catalog pin |
| A-05 | A disabled Antigravity status line stays disabled, also on repair | `AntigravityStatusLineInstallerTests` |
| A-02 (part) | A multi-page Cursor spend answer fails instead of showing a partial sum | `AccountOrganizationFetchTests`, confirmed by mutation |
| F-04 (part) | Guide: Cursor, Antigravity and Grok rows match the code | none |

C1 side effect: a click on a Terminal session now uses the tab channel, so macOS may ask for Automation once.

## Decisions for the owner

1. **B-02, Claude ESC.** 157 exact interrupt markers were found in local transcripts, and the classifier reads each as a new user turn. Most carry no structural flag, so the fix must compare one text value with a fixed literal. The code promises never to read that value. Recommendation: allow the literal comparison, record it in an ADR.
2. **D-02, Muse.** Needs the key `reason` in the privacy sweep's allowlist, plus `AppDelegate.swift:1452` and `AccountsModel.swift:2414`.
3. **D-05, Antigravity.** ADR-021 (2026-11-21, A1) names the Gemini file; Antigravity documents the OS keyring. Recommendation: no check, show "nicht prüfbar".
4. **Cursor network host.** `api.cursor.com` went in without an ADR-021 amendment. Approve and amend, or remove.
5. **OpenCode Go usage.** New network host, documented endpoint. Recommendation: add as opt-in.
6. **C3, tabbed terminals.** Recommendation: show "Sprung nicht bestätigt" instead of seen.
7. **Local signing identity.** Without it every rebuild costs the grants.
8. **B-01, Codex config.** `~/.codex/config.toml` holds a damaged AISM block and an outdated receiver token. Repair edits a user file.
9. **GitHub billing and push.** Five local commits never ran in CI.

## Open work

| Item | Kind |
| --- | --- |
| D-01: one live `get_usage` run with Claude 2.1.325 | live |
| D-03: one live Grok login; also show login errors, the hidden terminal discards them | live, desk |
| Live pass with the seven installed clients, starting with Qwen, OpenCode, Muse and Grok hooks | live |
| Navigation on the running build: every installed host, two windows, Terminal tab, tmux | live |
| A-06: `FileStateStore.save` replaces a symlinked or foreign file that `load` refuses | desk |
| CPU: about 5 % under load; 296 KB state rewritten 44 times in 30 s, display updates not coalesced | desk, then measure |
| A-02 rest: Cursor labels the billing cycle as a calendar month; pages are not fetched | desk |
| A-05 rest: uninstall does not restore the original `stack_with_default` | desk |
| C7 and C4: catalog rows for cmux and others, and a useful answer instead of hiding the panel | desk, live |
| B-03, B-04: denied permission stays yellow; 20-minute limit for hook-only providers | desk |
| A-04: Cline legacy hook names (suspected) | needs Cline |
| D-06 to D-10: cancel message, process group, double click, Muse refresh, OpenCode parser | desk |
| `AccountInstanceRecord.isRootRemovable` returns true without an application-support path | desk |
| Baseline document: heading date, package state and fingerprint are stale; go-live plan cites an old fingerprint | desk |
| PR #66 leftovers: Keychain service default, Gemini AfterAgent wire test, `ci-local.sh` | desk |
| Licensing UI, website, Developer ID, legal approvals | external, see go-live plan |

Order: owner decisions 1, 3 and 4; live pass; A-06 and CPU; C7; then the go-live workstreams.

## Follow-up 2026-11-25: plan and result

Owner decisions: Claude ESC comparison allowed, Cursor host allowed after a documentation check, Antigravity replaces Gemini as account, sign-ins stay until removed.

| Package | Result |
| --- | --- |
| Claude ESC | Exact marker becomes "unterbrochen" ([ADR-026](../architecture/adr-026-claude-interruption-marker.md)) |
| Antigravity | Sign-in through `agy models`, limits through `agy -p "/usage"`, snapshot as fallback |
| Gemini | Account row removed, hook adapter kept, stored key kept until removed by the user |
| Sign-in stays | Failed checks keep account and value; a stated sign-out still clears; failed organization-key saves change nothing |
| Cursor | Billing cycle, exactly one page, on-demand spend only; documentation checked, no live key available |
| State file | Save and clear refuse a symlink or foreign target |

Live acceptance with AISM's own readers (`AISM_LIVE_PROBE=1 swift test --filter ZZLiveProbeTests`), two rounds each: Claude, Codex and Antigravity returned sign-in and both windows; OpenCode returned its sign-in; Muse returned no allowance; Cursor CLI is not installed.

Reviews: a cold plan review, a cold diff review and Antigravity Neon with read access to the code. Fixed from them: unchecked snapshot (both), strict `agy models` shape, organization-key rollback (both), account switch (both), stated sign-out next to an unreadable key, false loading state, Cursor seconds and missing page count, organization figure next to a failed check.

Known and not changed: a symlinked parent directory of the state file is followed as before; a stored key next to a failed client check hides the "unchecked" note and, before the first successful check of a run, asks for a sign-in; ESC at a permission prompt keeps showing the permission; Antigravity account switches that happen between two checks are not seen.

Review of the committed tree (`8dc35955`): cold diff review PASS with no finding. Independent second-model review (Gemini 4 Neon, split across accounts/UI and signals/persistence on `5197dc63..8dc35955`): PASS with one cleanup finding (`antigravitySignInSeenAtByID[id] = nil` added to `AccountsModel.clearPerInstanceState` in a follow-up commit on top of `8dc35955`, cold-reviewed by Claude Opus 5.5 with PASS). DeepSeek and OpenCode were not sent repository code because `PROJECT.yaml` restricts `allowed_models` to Claude and Gemini 4 Neon.
