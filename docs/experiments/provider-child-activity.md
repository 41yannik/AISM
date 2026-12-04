# Codex and Kimi child activity (ADR-018 extension)

Date: 2026-08-15
Machine: Referenzmaschine
Script: [`scripts/measure-provider-child-activity.sh`](../../scripts/measure-provider-child-activity.sh)

This measurement answers the ADR-018 revisit: can the background-activity
signal (newest child-file mtime, 90 s window, live `turnFinished` parent)
extend from Claude Code to Codex and Kimi? It records four facts per
provider on this machine: whether child artefacts exist, whether a child
binds to a parent without reading content, the child's append cadence, and
whether any child kept moving after the parent's last write. It does not
implement the signal.

The script prints corpus-wide aggregates only. No path, prompt, answer,
window title, or line content is written.

```bash
scripts/measure-provider-child-activity.sh
```

Override the trees with `AISM_CODEX_SESSIONS` and `AISM_KIMI_CODE` for a
fixture. The default run never names the home directory.

## Recommendation

**Do not extend the signal. Revisit only after X.**

| Provider | Extend now? | X (what would change the decision) |
|---|---|---|
| Codex | **no** | A corpus where a child appends *after* the parent's last `task_complete` (this machine: 0/14 children, 0/4 top-level sessions). Structure and cadence would already support a 90 s attributes-after-header detector. |
| Kimi | **no** | (1) A corpus where `agents/agent-N/wire.jsonl` keeps growing after the main wire's last event (this machine: 0/21 children, 0/5 sessions; children finish 12–55 h earlier). (2) A real `turnFinished` (or equivalent). ADR-018's presentation state is defined only for a finished main turn; Kimi still has none. |

The product case that justified Claude's signal is a main turn that ends
while background agents keep working (`run_in_background`). That case is
structurally absent here for both providers. Shipping the state without it
would add a signal that cannot light up honestly.

Cadence is large enough on both providers to judge (≥ 30 gaps). The 90 s
window is *not* the blocker.

---

## Codex

### 1. Child artefacts

| Quantity | Value |
|---|---:|
| Rollouts on disk | 158 |
| Child headers (`source.subagent` or foreign `parent_thread_id`) | 14 |
| Top-level headers | 144 |
| Unclassified / unreadable | 0 / 0 |
| Immediate parent IDs | 6 (2 of those are themselves children) |
| Top-level ancestor sessions | 4 |
| Child day / mtime span (UTC) | 2026-08-01 .. 2026-08-15 |

All 14 children also carry `source.subagent`. Every referenced parent ID
exists as another rollout on disk. Children sit in
`$HOME/.codex/sessions/YYYY/MM/DD/rollout-<ts>-<child-uuid>.jsonl`. On this
machine every child shares its parent's calendar-day directory; that is an
observation, not a join key.

### 2. Parent binding

The path names the **child**. The date folder is the child's start date and
the trailing UUID is the child's own session id. The parent UUID lives only
in the first `session_meta` line as `payload.parent_thread_id`.

That is the same bounded 64 KiB first-line read `CodexLocalSource.classifyHeader`
already performs to *exclude* these rollouts from the top-level roster.
Extending ADR-018 would reuse that read, then stat the child file and
attribute the newest mtime to the parent. It is not a Claude-style
attributes-only walk of a known subdirectory: without the header, a child
cannot be attached to a parent. `forked_from_id` is not the discriminator
(10 of 14 children have it; 4 do not).

### 3. Append cadence (child rollouts only)

2 034 gaps from 14 files (all files had ≥ 2 timestamps; 2 048 valid
timestamps; 0 skipped; 0 non-monotonic). Well above the 30-gap floor.

| Percentile | Seconds |
|---|---:|
| p50 | 0.070 |
| p75 | 1.919 |
| p90 | 4.787 |
| p99 | 11.015 |
| max | 856.039 |

| Threshold | Gaps | Share of 2 034 |
|---|---:|---:|
| > 60 s | 4 | 0.20 % |
| > 90 s | 3 | 0.15 % |
| > 120 s | 1 | 0.05 % |
| > 300 s | 1 | 0.05 % |

2 of 14 files (14.29 %) contain at least one gap > 90 s. 757 gaps are
exact 0 s (burst writes). Typical cadence is tighter than Claude's (p99
11.0 s vs 63.1 s). A 90 s window would flap on 0.15 % of intervals. File
span p50 is 197 s (max 1 061 s); no child ran longer than an hour.

### 4. Does child work continue after the parent turn?

**No. Not on this machine.**

Every child started inside its immediate parent's timestamp span and ended
at or before that parent's last timestamp (14/14). The same holds against
the parent's last `task_complete` (every immediate parent has at least one)
and against file mtime. No top-level ancestor is outlived by any
descendant (0/4).

| Comparison (child last − parent last) | Pairs | Child after parent | max |
|---|---:|---:|---:|
| Immediate parent, last timestamp | 6 | 0 | −0.017 s |
| Immediate parent, last `task_complete` | 6 | 0 | −0.017 s |
| Immediate parent, mtime | 6 | 0 | −0.017 s |
| Top-level ancestor, last timestamp | 4 | 0 | −0.017 s |
| Per child file vs immediate parent last ts | 14 | 0 | −0.017 s |

The closest case is 17 ms *before* the parent. The far tail is the opposite
of the product case: one parent kept writing ~14 h after its children
stopped (min −50 576 s). When a Codex parent reaches `task_complete`, its
children on this machine are already quiet. An ADR-018 detector would
never turn the parent blue.

---

## Kimi

### 1. Child artefacts

| Quantity | Value |
|---|---:|
| Session trees with `agents/` | 30 |
| Sessions with ≥ 1 `agent-N` | 5 |
| Sessions with both `main` and `agent-N` | 5 |
| Child `wire.jsonl` files | 21 |
| Unreadable | 0 |
| Child mtime span (UTC) | 2026-07-18 .. 2026-08-02 |

Layout is uniform:
`$HOME/.kimi-code/sessions/<wd_*>/session_*/agents/agent-N/wire.jsonl`
beside `…/agents/main/wire.jsonl`. Other files exist under `agent-N`;
they are not read.

### 2. Parent binding

Directory structure only. The parent of every `agents/agent-N` is the
`session_*` directory that contains `agents/`, and the main transcript is
the sibling `agents/main/wire.jsonl`. No header read, no index join. This
is the Claude-shaped attributes-only case: list `agents/`, stat each
`agent-N/wire.jsonl`, keep the newest mtime.

`KimiCodeLocalSource` already refuses to read `agent-N` so those files
cannot make an idle session look busy. An extension would stat them for
the parent and still not open them.

### 3. Append cadence (child `wire.jsonl` only)

3 042 gaps from 21 files (all files had ≥ 2 timestamps; 3 063 valid
`time` fields in epoch milliseconds; 21 skipped lines with no parseable
`time`, matching the per-file `metadata` header; 0 non-monotonic). Above
the 30-gap floor.

| Percentile | Seconds |
|---|---:|
| p50 | 0.001 |
| p75 | 0.006 |
| p90 | 2.046 |
| p99 | 95.657 |
| max | 10 510.038 |

| Threshold | Gaps | Share of 3 042 |
|---|---:|---:|
| > 60 s | 48 | 1.58 % |
| > 90 s | 33 | 1.08 % |
| > 120 s | 25 | 0.82 % |
| > 300 s | 12 | 0.39 % |

14 of 21 files (66.67 %) contain at least one gap > 90 s (11 with exactly
one, 3 with two or more). p99 is already 95.7 s, just past the Claude
window. If the product case existed, 90 s would flap more often than
Claude (1.08 % vs 0.63 % of gaps; two thirds of files vs 29 %). That is
secondary: the product case does not exist here.

One child file spans 17 872 s (~5.0 h). Typical span is 207 s.

### 4. Does child work continue after the main turn?

**No. Not on this machine.** Kimi also has no `turnFinished`: `step.end`
is not a completion claim, so ADR-018's presentation state cannot attach
even if a child were fresh.

Every child started inside its session's main-wire span and ended at or
before the main wire's last timestamp (21/21). The same holds against
mtime and against the last main `turn.prompt`. Children finish *hours*
before the main log's last write.

| Comparison (child last − main last) | Pairs | Child after main | max | min |
|---|---:|---:|---:|---:|
| Per session, last timestamp | 5 | 0 | −43 008 s (~−12.0 h) | −198 603 s (~−55.2 h) |
| Per session, last `turn.prompt` | 5 | 0 | −42 981 s | −198 603 s |
| Per session, mtime | 5 | 0 | −43 008 s | −198 603 s |
| Per child file vs main last ts | 21 | 0 | −43 008 s | −200 756 s |

Main kept moving long after every agent-N file went quiet. That is the
opposite of Claude's `run_in_background` after `Stop`.

---

## What this does not decide

- Live Codex or Kimi versions other than those that wrote this machine's
  trees. One user's history, one Mac.
- Whether a future Codex/Kimi release will grow children after the parent
  turn. The detector stays off until a corpus shows that.
- Claude's 90 s window. That measurement is unchanged
  ([subagent-append-cadence](subagent-append-cadence.md)).

## Method notes

A gap is the delta between consecutive valid timestamps in one child file.
Negative deltas are counted and dropped, not folded with `abs()`.
Percentiles use nearest rank, the same method as
`scripts/measure-idle-cpu.py`. Continuation is child last minus parent
last; a positive value is the product case. Codex parent identity is the
header `parent_thread_id`; Kimi parent identity is the `session_*`
directory. Codex `task_complete` is the structural stand-in for a finished
main turn. Kimi has no such marker; last main timestamp, last
`turn.prompt`, and mtime are reported so the absence is visible rather
than inferred.
