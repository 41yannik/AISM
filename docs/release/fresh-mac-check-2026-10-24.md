# Fresh-Mac sandbox check, 2026-10-24

Automated half of the fresh-Mac acceptance for v0.1 (owner decision
2026-10-23). The owner half is [fresh-mac-runbook.md](fresh-mac-runbook.md).

## Input

- Source: branch `night/w5-fresh` from `release/v0.1-prep` at `c09d33c`.
- Image: `AISM_VERIFICATION_RUN=1 scripts/make-dmg.sh` (exit 0),
  `AISessionMonitor-0.1.0.dmg`, version 0.1.0 build 1, ad-hoc signed, not
  notarized, SHA-256
  `e0af6d11c80bd76df0a407931feab29f6edfd76531f30e812dbc8d39604f7478`.
- Command: `scripts/fresh-machine-check.sh --dmg <image>`, exit 0.
- Sandbox: `env -i`, `HOME` and `CFFIXED_USER_HOME` on an empty `mktemp`
  directory under `/tmp`, `PATH=/usr/bin:/bin:/usr/sbin:/sbin`, `--socket`,
  `--state`, `--settings`, `--provider-home` and `--preferences-file` inside
  it, OTLP on a free loopback port from 49152 to 65151. No provider CLI was
  reachable from the sandbox `PATH`.

## Output

```text
==> checksum ok: e0af6d11c80bd76df0a407931feab29f6edfd76531f30e812dbc8d39604f7478
==> real HOME snapshot: 27 guarded paths
==> copied from image: AISessionMonitor-0.1.0.dmg
==> phase 1: empty home, no provider installed
  ok   providers: 18 catalog rows, 11 installer-backed, all notDetected/none
  ok   sources: 18 of 18 local sources report unreadable (unknown, not 'nothing running')
  ok   status: no sessions
  ok   self-test without receiver: refused honestly ({"ok":false,"reason":"connection_failed"})
  ok   doctor without receiver: exit 1, JSON report
  ok   home still empty after the read-only commands
==> phase 2: provider configuration homes present, unattended setup via serve
  ok   serve listening on the sandbox socket
  ok   stable relay copy present, identical to the bundled aism-relay, bin/ mode 700
  info configured (10): claude-code codex gemini-cli grok kimi-code qwen-code opencode mimo-code cursor antigravity
  info not configured: muse-code=notDetected
  ok   reconcile configured 10 of 11 installer-backed providers (all but muse-code, which needs its executable)
  ok   install-hooks: hooks already installed;status line already installed;
  ok   every relay reference names the stable copy; files: .claude/settings.aism-backup-<id>.json .claude/settings.json .codex/hooks.json .config/mimocode/plugins/aism-session-monitor.js .config/opencode/plugins/aism-session-monitor.js .cursor/hooks.json .gemini/config/hooks.json .gemini/settings.json .grok/hooks/aism-session-monitor.json .kimi-code/config.toml .qwen/settings.json
  ok   no provider file names the bundle, /Applications or the real HOME
  ok   app self-test through the socket: ok
  ok   stable copy self-test (onboarding system check path): ok
  ok   installed Claude SessionStart hook ran: exit 0
  ok   relay round trip: 10 of 10 sessions arrived through the socket, each exact and live
  ok   doctor with receiver: 20 of 30 checks ok; the 10 others are client.*=clientMissing (no CLI in the sandbox)
  ok   serve stopped cleanly on SIGTERM
==> phase 3: uninstall
  ok   uninstall-hooks: hooks removed: claude-code, codex, gemini-cli, grok, kimi-code, qwen-code, opencode, mimo-code, cursor, antigravity
  ok   no provider reports an installed integration after uninstall
==> containment
  ok   no symlink in the sandbox home leaves the temp directory
  info files written inside the sandbox home: 22
  ok   real HOME unchanged: 27 guarded paths identical (type, mtime, size)
fresh-machine-check: OK
```

The backup file name carries a timestamp and a UUID; `<id>` replaces them
here. Afterwards no `/tmp/aism-fresh.*` directory, no mount and no process of
the run remained.

## What this proves

- A fresh home with no provider: every provider reads honestly as not
  installed, every local source as unreadable (unknown), and the read-only
  commands write nothing.
- Unattended setup from the DMG copy configures every installer-backed
  provider whose configuration directory exists, with one named exception:
  Muse Code also needs its executable. Any other provider left unconfigured
  fails the run by name. Hooks land only inside the sandbox HOME and name the
  fixed relay copy next to the socket, never the app bundle.
- The relay path works end to end: the exact command written into the Claude
  hook file, and one event per other configured provider, reach the receiver,
  and `status` lists each of the 10 sessions with confidence `exact` and
  lifecycle `live`. The check reads the start event only; activity changes
  within a turn are not covered.
- Uninstall removes every AISM entry from the active provider files. The
  `*.aism-backup-*` copies of the files AISM changed remain by design.
- The real HOME stayed untouched across the run: preference files matching
  `aism*`, `AISessionMonitor*` and `de.yannik.AISessionMonitor*`, the
  provider settings files AISM writes, and the real socket directory.

## What it does not prove

- GUI onboarding, Gatekeeper and quarantine, Accessibility and the window
  jump: owner, [runbook](fresh-mac-runbook.md) sections 2, 3 and 6.
- Real provider CLIs and their events: the sandbox simulates a provider by
  its configuration directory. Muse Code also needs its executable and stays
  `notDetected`; the `client.*` doctor checks fail by design without a CLI.
- The real-HOME guard covers the listed paths only. The installed app's own
  `state.json` and its quota and usage subdirectories are excluded, because
  the running installation writes them during the run.

## Contract tests

`scripts/test-fresh-machine-check.sh` (no real build or image) covers the
refusals (exit 2 before any work directory or `hdiutil` call), the snapshot
scope, the comparison on mtime, size, new and removed files, and three full
runs with fake bundles: one that writes the fixture real HOME fails with
"real HOME changed"; one that leaves it alone and configures every provider
but Muse Code passes both checks; one that leaves Qwen Code `notDetected`
fails with "not configured: qwen-code". All three clean up. Three runs stopped
by TERM (fake image mounted, during a successful detach, receiver up) exit 143
and leave no mount, no work directory and no receiver behind; the one stopped
during the detach makes exactly one detach call.
Result on 2026-10-24: exit 0, 42 of 42 cases ok.
