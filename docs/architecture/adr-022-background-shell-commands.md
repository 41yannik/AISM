# ADR-022: Background shell commands as background-activity evidence

**Status:** accepted for Claude Code (2026-10-01, isolated live run); Grok implemented (G1, 2026-10-02), live acceptance open; Codex open
**Date:** 2026-10-01
**Scope:** Claude Code local source first; Codex and Grok only after their
own measurement. Extends [ADR-018](adr-018-background-activity-signal.md).
Measurement: [background shell commands](../experiments/background-shell-commands.md).

## Context

ADR-018 keeps a finished Claude turn from reading "fertig" while sub-agents
still append to their transcripts. Background shell commands
(`run_in_background`, Ctrl+B) are not covered: no hook marks their start or
end, and their output files stay on disk after they exit. The measurement of
2026-10-01 shows one exact, content-free signal: while a background command
runs, a live process holds
`<tmp>/claude-<uid>/<cwd-slug>/<sessionId>/tasks/<taskId>.output` open for
writing, and that process descends from the session's `claude` process.
After the command exits, no process holds the file.

## Decision

1. **Holder, never content.** The Claude local source asks which processes
   hold `*.output` files in the `tasks` directories of the live sessions it
   already tracks (the bounded `lsof` helper runner already used by the Codex
   and Kimi locators). Files are never opened, their mtime is not
   evidence, and no command name, argument or output is retained.
2. **Ownership by ancestry.** A holder counts only if its ancestry contains
   the session's own process (PID plus start time, so PID reuse cannot
   match). If the session's process is unknown, the result is "no evidence",
   never a guess from the directory name. Unlike the session-file locators,
   several holders are normal here (shell plus children) and are not
   ambiguity; ambiguity would be holders that descend from *different*
   sessions, which counts as no evidence.
3. **Same channel as ADR-018.** While at least one owned holder exists, the
   scanner emits `.localBackgroundActive` stamped with the time the `lsof`
   call actually ran (a cached result keeps its original time, never "now"),
   throttled to the existing 60 s heartbeat. The reducer, the 90 s
   `backgroundActiveWindow`, the persisted `backgroundActivityAt` field and
   the "Hintergrundarbeit" presentation stay unchanged. No new event kind, no
   new persisted field, no migration.
4. **Only after the main turn.** Foreground commands also write to
   `tasks/*.output`. The scanner therefore accepts a shell stamp only while
   the session's local phase is `turnFinished` **and** the stamp is later
   than that finish. A holder seen at or before the finish may be the last
   foreground command (for example through the 5 s probe cache) and is
   dropped. ADR-018's projection additionally limits the state to live
   `turnFinished` sessions. It never touches liveness, attention, an ended
   session or a stale suspicion.
5. **Bounded cost.** Only sessions that are live and finished are checked.
   Their `tasks` directories go to one `lsof +d` call per scan with the
   existing 250 ms deadline and 5 s cache. There is no per-file cap, for the
   reason ADR-018 gives: a truncated sample could miss the one file still
   held. A timeout is "no evidence".
6. **Temp root.** `CLAUDE_CODE_TMPDIR`/`CLAUDE_TMPDIR` can move the root.
   AISM does not read another process's environment. It checks the default
   root (`/private/tmp/claude-<uid>`); a relocated root is a documented gap
   and reads as "fertig", the current behaviour.

## Consequences

- A long build, test run or dev server started in the background keeps the
  session in "Hintergrundarbeit" for as long as it runs, plus at most 90 s.
- A dev server that runs for hours keeps the session in that state for hours.
  That is true: the session has running work. Whether the UI later shows a
  quieter variant for long-lived servers is a presentation question outside
  this ADR.
- A command that detaches and closes its stdout (daemonizes) has no holder
  and reads "fertig". That gap is in the safe direction and matches today.
- If Claude Code exits while a background command keeps running, the
  orphaned holder no longer descends from a live session, and an ended
  session is never revived.
- Codex and Grok were measured on 2026-10-01 (experiments note, S5/S6).
  Codex background terminals have no persisted edge and no exact process
  rule yet, so Codex stays out. Grok writes exact `background_tasks` status
  edges into `updates.jsonl`; it joins through its own structural reader
  (plan package G1), not through file holders, because Grok keeps the
  output log open after the task ends.

## Grok (G1, implemented 2026-10-02, live acceptance open)

Rule, chosen because Grok keeps the task output file open itself (holders
cannot tell running from finished, S6) and the task process holds no file:

1. **Snapshot.** `GrokLocalSource` reads `updates.jsonl` incrementally (byte
   offset and newest snapshot state per session, at most 1 MiB per scan,
   first contact starts at most 16 MiB before the end). The newest snapshot
   sits hundreds of lines and up to megabytes before the end, so a tail
   window misses it. A truncated or replaced file resets to no evidence.
   Only lines with `method == "_x.ai/session/update"` and
   `params.update.sessionUpdate == "background_tasks"` count. Decoded:
   `tasks[].status` and `tasks[].started_at`. Never read: `command`,
   `description`, `cwd`, `output_file`, `task_id`, `kind`.
2. **Corroboration.** A `running` snapshot counts only with live evidence
   tied to this Grok process: the Grok pid (pid plus start time from the
   roster) started no later than the tasks' `started_at` (2 s slack), and
   every running task pairs with its own distinct child or grandchild of the
   Grok pid (the measured shape is grok, shell, task) that started within
   `[started_at - 2 s, started_at + 5 s]`. One process per task, never a
   count, so a later MCP, LSP or foreground child falls out of the window. The
   process table is read once per scan and only while a running snapshot
   exists. A snapshot nobody completed (killed task, Grok crashed or resumed
   in a new pid) ends with its processes; a daemonized task reparented to
   launchd is no evidence. A chain counts once, at its top (the shell and the
   task of one command both start inside the window), so one live task cannot
   cover a second, dead one. Residuals: an unrelated child spawned inside the
   window that is still alive is a false positive, and several tasks started
   from one shell collapse into one chain and read as no evidence.
3. **Gate.** The stamp is the scan time and goes through the same scanner gate
   as the Claude shell stamp (turn finished, stamp after `phaseAt`).
   Unreadable, garbled, uncorroborated or still-catching-up reads are no
   evidence.

## Amendment, 2026-10-09: start-time ownership and unverified completion

- **Point 2 is now enforced.** `BackgroundTaskOwnership.ownedHolderCount`
  takes the roster-verified session start time and a start-time reader. The
  session PID must still carry that start time, otherwise it was reused and
  nothing counts. A holder counts only if its own start time is readable and
  no earlier than the session's start: a real descendant cannot predate its
  ancestor, so an older or unreadable holder is no evidence. The Claude local
  source passes both; callers without them keep the ancestry-only check.
- **Holder gone is not completion.** When the holder disappears (the output
  file closes, the probe returns nothing or times out, the task root moved),
  the scanner simply stops stamping. Since the ADR-018 amendment of the same
  date, a session whose shell stamp arrived after its finish then reads
  "fertig · Hintergrundstatus unklar" after the 90 s window instead of a
  plain "fertig". A closed output file proves nothing about the command's
  outcome, and a detached command has no holder at all.

## Note, 2026-10-09 (P5): Codex stays out of every background set

Codex persists no child or background edge a scan could read: a sub-agent
rollout is a separate file whose header names its parent, and nothing in the
parent's own rollout says that child work started or ended. The Codex source
therefore sets neither `backgroundActivityAt` nor `backgroundShellObservedAt`,
the scanner never emits `.localBackgroundActive` for a Codex key, and
`Reducer.providersWithoutBackgroundCompletionEdge` lists only `claude-code`.
A finished Codex turn is a plain finish, never "Hintergrundstatus unklar".
Evidence, all in `Tests/SessionSourceKitTests` unless noted:

- `CodexLocalSourceTests.testChildAppendedAfterTheParentFinishNeverFeedsTheParent`
  (A1), `testChildCompletionNeverClaimsTheParentsCompletion` (A2),
  `testChildOfAnUnknownParentIsStillExcluded` (A3),
  `testTwoCodexProcessesOnOneRolloutLeaveTheSessionWithoutIdentity` (A5).
- `CodexBackgroundContractTests` (A4): scanner, reducer and projection never
  produce a background claim for Codex.
- `Tests/DomainCoreTests/BackgroundActivityTests.testOnlyClaudeCodeRecordsUnverifiedBackgroundCompletion`
  (A6): the provider set is exactly `["claude-code"]`, and a Codex key with
  a background event behind a finish records no unverified completion.

Grok keeps its G1 stamp, now gated on the roster binding: the stamp is
reported only when the roster pid demonstrably holds the session's events
file (`GrokBackgroundTasksTests.testStampRequiresTheRosterPidToHoldTheEventsFile`).
An unbound Grok session therefore shows a plain finish while a background
task may still run; the binding itself is not live-certified
([known limitations](../release/known-limitations.md)).

## Revisit

When Claude Code ships a hook for background-task start/end, or when the
temp layout changes. The plan's acceptance step re-measures the layout per
Claude Code version.
