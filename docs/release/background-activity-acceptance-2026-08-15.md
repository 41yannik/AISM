# Background-activity acceptance — 2026-08-15

Semi-real end-to-end check of the background-agent signal
([ADR-018](../architecture/adr-018-background-activity-signal.md), issue B1).

**Synthetic provider files, real pipeline. The real AppKit follow-up passed on
2026-08-16.**

## Verdict

**PASS (pipeline).** Headless `aism serve` ingested a live dummy process plus
synthetic Claude roster/transcript/sub-agent files through the real
Scanner → Reducer → Persistence → Projection path. The session presented as
🔵 (`turnFinished` + fresh `metadata.backgroundActivityAt`) while the
sub-agent file kept growing, then fell back to 🟢 within 89 s of the last
append, without any new main-transcript line.

The pipeline run was followed by a real AppKit check on 2026-08-16; see below.

## Real AppKit follow-up — 2026-08-16

**PASS.** The freshly packaged, locally signed app from commit `cf02e39`
displayed a real Claude Code parent with fresh background-agent appends as a
sky-blue chip in the compact rail. The CLI projection independently showed the
same background-active role. After the final content-free
`backgroundActivityAt` stamp at `13:37:01Z`, the row was green at `13:38:34Z`
(93 s later), consistent with the unchanged 90 s window plus scan scheduling.

No provider content, screenshot, window title, prompt or answer is retained in
the repository. Full evidence and the boundaries of this focused acceptance:
[B1–B6 real-machine acceptance](b1-b6-real-acceptance-2026-08-16.md).

## Environment

| Item | Value |
|---|---|
| Date (UTC) | 2026-08-15 |
| Host | macOS 26.5.2 (25F84), arm64 |
| Swift | Apple Swift version 6.3.3 (swiftlang-6.3.3.1.3 clang-2100.1.1.101) |
| Branch | `feat/background-agent-signal` |
| Commit under test | `8fd3629` (`fix: honor --provider-home for the live local-source pipeline`) |
| Path | headless `aism serve` (same `ServerHost` / `LocalSourceDriver` / `SessionStore` as the app) |
| Isolation | isolated socket, state file, Claude settings, `--provider-home`, OTLP port `43717` |
| Provider files | synthetic under `<isolated-root>/home/.claude/…` |
| Dummy process | `/bin/sleep 900`, pid recorded in the roster with matching `startedAt` |
| Binary | isolated debug `aism` (not the installed app) |
| Login home | not used (`~/.claude`, `~/Library`, `~/.aism` untouched) |
| Harness | `scripts/background-activity-acceptance.sh` |

Isolation flags match the 2026-08-11 hover acceptance and
Optimierungscodex 13:
`--socket`, `--state`, `--settings`, `--provider-home`. GUI start was not used;
the composition root is the same `ServerHost.start` the app calls.

### Prerequisite defect

Before this run, `serve` and `app` ignored `--provider-home` for the live
scanner (`LocalSourceRegistry.default()` always used the login home). An
isolated fixture would have been invisible; enabling local sources would have
read real `~/.claude`. That is a real defect for this acceptance. It was
fixed in `8fd3629` (scanner + directory watchers) and pinned by
`testServeHonorsProviderHomeForBackgroundActivity` before the run below.

## Steps

1. Create `<isolated-root>/home/.claude/sessions/<pid>.json` for a started
   `/bin/sleep` child (`pid`, `sessionId`, `cwd`, `startedAt` in epoch ms).
2. Write `<slug>/<sid>.jsonl` whose last line is `assistant` / `end_turn`
   (synthetic text `SYNTHETIC-ACCEPTANCE`, never persisted).
3. Write `<sid>/subagents/agent-x.jsonl` (content unused; mtime is the
   evidence).
4. Start `aism serve --socket … --state … --settings … --provider-home …`.
5. Append one JSON line to the sub-agent file every 2 s.
6. Poll `aism status --state … --socket …` and the isolated `state.json`.
7. Stop the appends. Do not touch the main transcript. Wait ≤ 180 s for 🟢.

## Observed status sequence (UTC)

Redacted `aism status` lines. Column 1 is the derived symbol; later columns
are the persisted record (`turnFinished` stays stored while 🔵 is projected).

| UTC | Status (redacted) | `metadata.backgroundActivityAt` |
|---|---|---|
| 15:01:51 | serve up; first poll `no sessions` | absent |
| 15:01:52 | `🔵  project  turnFinished  seen  heuristic  live  0m` | `2026-08-15T15:01:51Z` |
| 15:02:12–15:02:16 | still 🔵 while appends continue | `2026-08-15T15:01:51Z` (heartbeat not yet due) |
| 15:02:18 | appends stopped | `2026-08-15T15:01:51Z` |
| 15:03:02 | still 🔵; heartbeat emits the last append | `2026-08-15T15:02:17Z` |
| 15:03:47 | `🟢  project  turnFinished  seen  heuristic  live  1m` | `2026-08-15T15:02:17Z` (age > 90 s) |

Elapsed:

- first scan to 🔵: **1 s**
- appends stopped → 🟢: **89 s** (≤ 3 min)
- last persisted stamp (`15:02:17Z`) → 🟢: **90 s**, which is exactly
  `backgroundActiveWindow`

No new line was added to the main transcript after step 2. Isolated
`state.json` did not contain `SYNTHETIC-ACCEPTANCE`.

### Redacted excerpt

```text
=== environment ===
commit  8fd3629e1b652e2465547adf47c35e9f9c173cdd
branch  feat/background-agent-signal
binary  <build>/debug/aism
root    <isolated-root>
ProductName:		macOS
ProductVersion:		26.5.2
BuildVersion:		25F84
arm64
swift   Apple Swift version 6.3.3 (swiftlang-6.3.3.1.3 clang-2100.1.1.101)

2026-08-15T15:01:51.000Z  starting dummy process
2026-08-15T15:01:51.000Z  dummy pid=<pid> startedAtMs=<epoch-ms>
2026-08-15T15:01:51.000Z  starting isolated serve
2026-08-15T15:01:51.000Z  serve listening pid=<pid>
2026-08-15T15:01:51.000Z  append loop start (every 2s)
2026-08-15T15:01:51.000Z  status  no sessions  backgroundActivityAt=absent
2026-08-15T15:01:52.000Z  status  🔵  project  turnFinished  seen  heuristic  live  0m  backgroundActivityAt=2026-08-15T15:01:51Z
2026-08-15T15:01:52.000Z  observed 🔵; keep appending for ~20 s
2026-08-15T15:02:12.000Z  status  🔵  project  turnFinished  seen  heuristic  live  0m  backgroundActivityAt=2026-08-15T15:01:51Z
2026-08-15T15:02:18.000Z  stopping appends
2026-08-15T15:03:02.000Z  status  🔵  project  turnFinished  seen  heuristic  live  1m  backgroundActivityAt=2026-08-15T15:02:17Z
2026-08-15T15:03:47.000Z  status  🟢  project  turnFinished  seen  heuristic  live  1m  backgroundActivityAt=2026-08-15T15:02:17Z
2026-08-15T15:03:47.000Z  observed 🟢; no new main-transcript line was written
2026-08-15T15:03:47.000Z  privacy  state.json does not contain SYNTHETIC-ACCEPTANCE

=== result ===
path            headless serve (LocalSourceDriver + SessionStore)
first_blue      2026-08-15T15:01:52.000Z
appends_stopped 2026-08-15T15:02:18.000Z
first_green     2026-08-15T15:03:47.000Z
verdict         PASS
```

## What the original pipeline run did not close

- Human AppKit check: **closed by the 2026-08-16 follow-up above**.
- Codex / Kimi layout extension (ADR-018 revisit).
- A live Claude Code `run_in_background` session on the reference machine:
  **closed by the 2026-08-16 follow-up above** (the original run itself used
  synthetic files and a dummy PID).

Reproduce:

```bash
swift build --build-tests
bash scripts/background-activity-acceptance.sh --bin .build/debug/aism
```
