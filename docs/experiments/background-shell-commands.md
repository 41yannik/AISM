# Background shell commands: measurement

Date: 2026-10-01. Machine: reference Mac (macOS 26.6, Apple Silicon).
Clients: Claude Code 2.1.286 (CLI and VS Code extension), Codex CLI 0.159.2,
Grok CLI with `~/.grok/long-running-background-tasks`.
Decision record: [ADR-022](../architecture/adr-022-background-shell-commands.md).
Plan: shell command signal.

## Problem

A Claude Code session showed "fertig" while a command it had started with
`run_in_background` was still running. The main turn had ended (`Stop`), and
ADR-018 only watches sub-agent transcripts, not background shells. The display
claimed a completion the evidence did not support (core rule 1).

## Hooks

The official hook reference lists no event for the start or end of a
background Bash command. `TaskCreated` and `TaskCompleted` belong to the
`TaskCreate` tool, not to shells. `PreToolUse`/`PostToolUse` fire for the
Bash call itself, and the call returns immediately when the command is sent to
the background. Hooks therefore cannot say whether a background shell is still
running.

## Claude Code: output file and holder

Each background command writes stdout and stderr to

```text
/private/tmp/claude-<uid>/<cwd-slug>/<sessionId>/tasks/<taskId>.output
```

The session ID is part of the path. The binary also honours
`CLAUDE_CODE_TMPDIR` (45 references) and `CLAUDE_TMPDIR`, so the root is not
fixed.

Experiment: `sleep 45` started in the background from this session.

| Moment | `lsof` holders of the output file | Ancestry of the holder |
|---|---|---|
| running | `zsh` (fd 1w, 2w), `sleep` (fd 1w, 2w) | `sleep` < `zsh` < `claude` < `zsh` |
| finished | none | none |

The file stays on disk after the command ends (22 bytes here), so its
existence and mtime say nothing about liveness. Its holders do.

Inventory across all sessions on the machine at the same time:

- 35 `tasks` directories, 100 files, all named `b<id>.output` (no other kind of task
  file observed).
- Follow-up the same day: a session running background sub-agents also had
  30 `a<id>.output` entries. These are symlinks to
  `~/.claude/projects/<slug>/<sessionId>/subagents/agent-<id>.jsonl`, already
  covered by ADR-018, and none was held open. `lsof` reports the resolved
  `.jsonl` target, so the shell probe (only `*.output` directly inside
  `tasks`) never counts them.
- Three sessions with live holders. Each holder chain leads to a `claude`
  process; in two of them the next ancestor is VS Code's
  `Code Helper (Plugin)`, so the same mechanism covers the extension-hosted
  Claude Code.
- One of the three was the measuring session itself: **foreground** tool
  commands also write to `tasks/*.output` while they run. A holder alone does
  not mean "background". It only means something is running; after `Stop` no
  foreground command can exist, so the signal is meaningful exactly when the
  main turn is finished.

## Codex

First look: the binary contains `unified_exec`, "background terminal(s)" and
`exec_command_begin`, and four recent rollouts held no persisted exec begin
or end edge.

S5 measurement (2026-10-01, Codex CLI 0.159.2 in Terminal.app, sandbox
`workspace-write`, approval `never`, `unified_exec` and `unified_exec_tty`
enabled):

| Attempt | What the model ran | Outlived the command? |
|---|---|---|
| shell job | `sleep 180 >/dev/null 2>&1 &` (`nice(5) failed` in the sandbox) | no |
| `nohup` job | `nohup sleep 240 >/dev/null 2>&1 &` | no, gone within a minute |
| exec tool left running | `sleep 300`, tool yielded, turn ended | yes; the TUI showed "1 background terminal running" |

Process facts while the background terminal ran after the turn:

| Child of the Codex process | Controlling TTY | stdin | stdout/stderr |
|---|---|---|---|
| background terminal (`sleep 300`) | none | `/dev/null` | pipes |
| MCP server (`python3`) | the session's TTY | pipe | pipes |
| `codex-code-mode-host` | the session's TTY | not measured | not measured |

- The rollout recorded `custom_tool_call:exec` items with a status and no
  event when the background terminal ended.
- The process ended when the Codex session quit.
- The binary contains App Server notifications `process/exited` and
  `process/closed`; whether they cover background terminals is unverified.

Decision: **no product package yet.** One sample cannot make "child without a
controlling TTY and with `/dev/null` stdin" an exact rule: other MCP
launchers or the VS Code App Server tree may look the same. Two candidate
paths, each needing its own measurement: the controlled App Server
(`aism launch --provider codex`) and its `process/*` notifications, or a
process-tree rule proven on a corpus that includes the VS Code extension.

## Grok

First look: `~/.grok/long-running-background-tasks/` held five logs named
after the command, none held open, no session ID in the name.

S6 measurement (2026-10-01, Grok 1.0.46 TUI in Terminal.app, session-wide
"always-approve" from the user's configuration, `sleep` allowed):

- After the turn the TUI showed "1 command still running". Process chain
  `grok` → `/bin/zsh` (no TTY) → `sleep`, stdin `/dev/null`, output via a
  pipe to Grok. The MCP server child also had no TTY, so the TTY rule from
  Codex does not carry over.
- Grok writes the output to `<session dir>/terminal/<call>.log`. The holder
  is the Grok process itself, and it still held the file after the command
  ended, so holders cannot tell running from finished for Grok.
- **Exact edges exist.** The session's `updates.jsonl` carries
  `_x.ai/session/update` entries: at the start `task_backgrounded` and
  `background_tasks` with the task's `status: running`; at the end
  `task_completed` and `background_tasks` with `status: completed`, exactly
  300 s apart for `sleep 300`. Per task the structural fields are `task_id`,
  `kind`, `status` and `started_at`; `command`, `description`, `cwd` and
  `output_file` are content and must never be read.
- The `long-running-background-tasks/` logs are not this mechanism; they were
  redirections chosen by the model in earlier sessions.

Decision: **go for a Grok package**, reading only the `sessionUpdate` type
and `tasks[].status` from a bounded tail of `updates.jsonl`. While any task
is `running` after `turn_ended`, the session feeds the ADR-018 channel; the
completed snapshot is the exact end edge.

## Live acceptance of the implementation (2026-10-01)

Branch `feat/shell-command-signal`, debug build, isolated `aism serve`
(own state file, socket, OTLP port and preference suite, no provider
reconcile, detached so it held no task file itself). Subject: `sleep 300`
started with `run_in_background` from a Claude Code session in VS Code at
15:46:25, ending 15:51:25.

| Check | Result |
|---|---|
| Stamp while the turn was finished and `sleep` ran | `backgroundActivityAt` 15:47:57, advancing to 15:51:12 |
| Projection while the turn was finished | not observed for this session (every read happened during a new active turn); the stamp feeds the unchanged ADR-018 projection |
| Stamp after `sleep` exited (idle until 15:54:06) | stays 15:51:12, no later stamp |
| Same session during an active turn | shown as working; shell holders of foreground commands ignored |
| Other session with only sub-agent activity | stamp equals its newest `agent-*.jsonl` mtime (ADR-018 path), not the shell path |

Not covered by this run: the packaged app UI, the Claude Code CLI outside
VS Code, and an explicit timing of the return to "fertig" (projection rule
of ADR-018, unchanged).

## Live acceptance in the installed app (2026-10-01)

Packaged bundle of `31e083d` (clean, local signing, verified against its
manifest) copied to `/Applications` and launched from there; previous bundle
kept as a backup. Subject: Claude Code CLI 2.1.283 in Terminal.app, outside
VS Code, started with a clean environment, `sleep 240` via
`run_in_background`, turn ended at 17:00.

| Time | Claude Code | Installed app (`status`) |
|---|---|---|
| 17:00 | turn ended, "1 shell still running" | |
| 17:02:10 | still running | 🔵 `turnFinished`, live |
| 17:04:54 | `sleep` exits; Claude starts a short wake-up turn for the completion notice | 🔴 working, `exact` |
| 17:05:01 | wake-up turn ended | 🔵 `turnFinished` |
| 17:06:41 | idle | 🟢 `turnFinished` |

Also confirmed in the same run: the app installed the MiMo Code plugin
(`--provider mimo-code`) on launch and `providers` lists MiMo Code as
detected. The panel itself was not captured: the hotkey did not open it in
the automated run and the status item was not visible in the screenshot.

**Known tail.** Between 17:05:01 and about 17:06:15 the app showed 🔵 although
the command had ended. The scanner emitted no new stamp (correct), but the
projection keeps the stored stamp of 17:04:4x alive for the 90 s window even
across the newer wake-up turn. This is ADR-018's documented "up to 90 s past
the true end" tail; with shell commands it becomes visible after every
completed background command, because Claude Code always takes a wake-up
turn. Fixed 2026-10-02 (plan T1): the reducer clears the stamp when a new turn
starts, so the wake-up turn's finish reads "fertig"; sub-agents spanning a
turn re-stamp at their next heartbeat.

## Content rule

Output files contain raw command output, which may include secrets, paths and
anything a build prints. They must never be opened. Only directory listing,
`stat` and the holder list are allowed.
