# B1: account root isolation per provider client (2026-10-10)

Evidence for the `instanceSupport` rows of `UsageAccountCatalog` (plan P8, ADR-021
amendment A2). B1 asked one question per client: does the documented root variable
make the client read and write its configuration, status and credential files under
a directory of AISM's choosing, so that a second account can live in its own root?

## Method

Every probe ran through a small wrapper (`B1-probe.py`, kept outside the repository)
that started the installed client in a fresh temporary home:

- `HOME`, `CFFIXED_USER_HOME`, `XDG_CONFIG_HOME` and `TMPDIR` pointed into
  `<temp-home>`; the real home was never passed.
- The provider's root variable pointed at `<temp-root>`, a child of `<temp-home>`.
- stdin was `/dev/null`, the process group was killed after 25 s (no `gtimeout` on
  the host).
- Only status and help commands ran. No sign-in, no sign-out, no credential file was
  read; the record below lists file and directory names and their existence only.

One base run per client without the variable established where the client writes
when only `HOME` is redirected; the variable run then checked whether the same files
moved under `<temp-root>`.

Not available on the host, therefore not probed: Gemini (`GEMINI_CLI_HOME`), Kimi
(`KIMI_CODE_HOME`), Mistral (`VIBE_HOME`). Their catalog rows stay `.unsupported`.

## Results

| Client | Version | Variable | Observed | Outcome |
|---|---|---|---|---|
| Claude Code | 2.1.287 | `CLAUDE_CONFIG_DIR` | Base run wrote `<temp-home>/.claude/` and `<temp-home>/.claude.json`. Variable run wrote `<temp-root>/.claude.json`, its lock file and `<temp-root>/backups/` and nothing under `<temp-home>/.claude`. `claude auth status` returned JSON with `configDirectory` = `<temp-root>` and `loggedIn` false. | Verified for config and status, layout `.direct`. Whether the OAuth Keychain item is separated per directory is unknown; only a real sign-in can tell (P8b entry condition, operator check). |
| Codex CLI | 0.160.0 | `CODEX_HOME` | Base run wrote `<temp-home>/.codex/`. Variable run wrote `<temp-root>/tmp/` and nothing under `<temp-home>/.codex`. `codex login status` printed "Not logged in". The root directory must exist before the call, otherwise Codex errors. | Verified for status, layout `.direct`. Keyring separation with `cli_auth_credentials_store` = keyring or auto is unknown (P8b entry condition). |
| Grok CLI | 1.0.50 | `GROK_HOME` | Base run wrote `<temp-home>/.grok/` (docs tree). Variable run wrote `<temp-root>/docs/` and nothing under `<temp-home>/.grok`. Grok has no status command; its documented credential file is `<root>/auth.json`, so the HOME-relative `.grok/auth.json` catalog check does not apply to a further root (catalog follow-up, ADR-021). | Verified for the root, layout `.direct`. |
| MiMo Code | 0.1.15 | `MIMOCODE_HOME` | Base run wrote `<temp-home>/.config/mimocode/`, `<temp-home>/.cache/mimocode/`, `<temp-home>/.local/share/mimocode/` (SQLite database and logs) and `<temp-home>/.local/state/mimocode/`. Variable run wrote `<temp-root>/config/`, `<temp-root>/cache/`, `<temp-root>/data/` (database and logs) and `<temp-root>/state/`, and nothing under the home. `mimo providers whoami --pure` printed "Not logged in". | Verified for status and the data tree, layout `.direct`: the same bar as Codex (a signed-out status answer inside the root). The credential location per root is documented, not verified. |

## Open: token separation per root

| Client | Token separation per root | Status |
|---|---|---|
| Claude Code | OAuth Keychain item per `CLAUDE_CONFIG_DIR` | unverified, P8b entry condition |
| Codex CLI | `auth.json` under `CODEX_HOME`, keyring with `cli_auth_credentials_store` = keyring or auto | unverified (path documented only), P8b entry condition |
| Grok CLI | `<root>/auth.json` | unverified (path documented only), P8b entry condition |
| MiMo Code | credential store under `MIMOCODE_HOME` | unverified, P8b entry condition |

Only a signed-in run per client can close a row. That run is an operator check with a
real account and is not part of B1.

## Consequences

- One bar for every provider: `.signInRoot(variable:layout:)` means "the config and
  status root relocates in an isolated run (B1-verified)". It claims token separation
  for no provider. Rows: claude, codex, grok, mimo. Gemini, Kimi and Mistral stay
  `.unsupported` because no run exists; the DomainCore test
  `testOnlyVerifiedRootVariablesAllowSignInInstances` freezes this list.
- P8b opens only after the token separation row is recorded for the client in question.
- The plan table in
  `docs/superpowers/plans/2026-10-09-session-status-navigation-keychain-hover.md`
  carries the same outcome per row.

## Next acceptance run for multiple accounts

Keep `tokenSeparationVerifiedProviders` empty until each client passes its own
check. Use two disposable profiles with distinct sign-ins and no production
credentials. The operator completes both sign-ins in the provider's CLI.
Record client version, storage backend and pass/fail only. Never copy secrets,
account identifiers or command output into a fixture.

| Client | Profile selector | Evidence required before enablement |
|---|---|---|
| Claude Code | `CLAUDE_CONFIG_DIR` | Confirm independent Keychain sessions and route each status-line sample to its own account instance. |
| Codex | `CODEX_HOME` | Verify each supported credential backend separately. Match a rollout to its root before attributing quota. |
| Grok | `GROK_HOME` | Verify the direct root layout and isolated sign-out. Leave quota unavailable when no supported source identifies the account. |

1. Exercise the existing instance registry with two labels. Reject aliases of
   the same directory and keep the original account's key stable.
2. Run both clients concurrently. Verify that changing the active terminal,
   quitting AISM and restarting cannot swap samples or duplicate totals.
   Show unknown when ownership is ambiguous.
3. Sign out of the second account and verify the first still works. Reverse
   the test. Remove a managed instance and check that user-owned roots survive.
4. Repeat the closed-host and write-volume checks with both accounts. Share
   the host's scheduling policy across instances. Do not start per-account
   polling while the app is closed.
