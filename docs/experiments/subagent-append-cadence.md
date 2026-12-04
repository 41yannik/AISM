# Sub-agent append cadence (ADR-018 window)

Date: 2026-08-15
Machine: Referenzmaschine
Script: [`scripts/measure-subagent-cadence.sh`](../../scripts/measure-subagent-cadence.sh)

This measurement answers the ADR-018 revisit question: how often a running
Claude Code sub-agent pauses longer than 90 s between two transcript appends
(a signal flap back to "fertig"), and how quickly appends typically follow
each other. It does not retune the window unless the numbers clearly demand
a different constant.

## Method

The script reads every file matching
`$HOME/.claude/projects/*/*/subagents/agent-*.jsonl` and extracts only each
line's `timestamp` field. No prompt text, answer text, window title, or file
path is printed. A gap is the delta between consecutive valid timestamps in
one file. Negative deltas (one on this machine) are counted and dropped, not
folded with `abs()`. Percentiles use nearest rank, the same method as
`scripts/measure-idle-cpu.py`. File span is last timestamp minus first.

Override the tree with `AISM_CLAUDE_PROJECTS` if you need a fixture; the
default run never names the home directory.

```bash
scripts/measure-subagent-cadence.sh
```

## Corpus (2026-08-15, Referenzmaschine)

| Quantity | Value |
|---|---:|
| Files matched | 434 |
| Unreadable / empty / single-line files | 0 / 0 / 0 |
| Files with ≥2 timestamps | 434 |
| Valid timestamps | 29 817 |
| Skipped lines | 0 |
| Non-negative gaps | 29 382 |
| Exact 0 s gaps | 89 |
| Non-monotonic gaps excluded | 1 |

Every matching file on the machine contributed at least two timestamps. This
is a large enough corpus to judge typical cadence and the thin tail. It is
still one user's Claude Code history on one Mac, not a provider matrix.

## Inter-append gaps

| Percentile | Seconds |
|---|---:|
| p50 | 1.052 |
| p75 | 2.786 |
| p90 | 6.722 |
| p99 | 63.146 |
| max | 1 061.406 |

| Threshold | Gaps | Share of 29 382 |
|---|---:|---:|
| > 60 s | 313 | 1.07 % |
| > 90 s | 185 | 0.63 % |
| > 120 s | 110 | 0.37 % |
| > 300 s | 27 | 0.09 % |

128 of 434 files (29.49 %) contain at least one gap > 90 s: 90 files have
exactly one such pause, 38 have two or more.

Those 185 long gaps are not barely over the line. Their own distribution:

| Percentile of gaps > 90 s | Seconds |
|---|---:|
| p50 | 124.529 |
| p75 | 182.934 |
| p90 | 395.117 |
| p99 | 1 051.326 |
| max | 1 061.406 |

## File spans (last − first timestamp)

| Percentile | Seconds | Clock time |
|---|---:|---|
| p50 | 194.775 | 3.2 min |
| p75 | 355.052 | 5.9 min |
| p90 | 580.471 | 9.7 min |
| p99 | 1 719.179 | 28.7 min |
| max | 3 466.182 | 57.8 min |

| Span | Files | Share of 434 |
|---|---:|---:|
| > 60 s | 397 | 91.47 % |
| > 90 s | 351 | 80.88 % |
| > 300 s | 135 | 31.11 % |
| > 600 s | 42 | 9.68 % |
| > 3 600 s | 0 | 0.00 % |

No recorded agent ran longer than an hour. Most files last several minutes,
so they have room for a long tool-call pause inside a single life.

## Conclusion: the 90 s window holds

The measurement **supports** `backgroundActiveWindow = 90 s`. It does not
justify changing the constant.

Typical appends are about one second apart (p50 1.05 s, p90 6.72 s). The
99th percentile of all gaps is 63.1 s, still inside the window. Only
0.63 % of intervals would flap the signal. That is the per-append answer to
the review question.

The file-level view is harsher: nearly three in ten agents pause more than
90 s at least once. ADR-018 already named that case (a long tool call) as a
coverage gap in the safe direction. Widening the window does not absorb it
cheaply:

- 120 s still leaves 0.37 % of gaps (110 intervals) and most of the same
  files, because the tail's own median is 125 s.
- 300 s leaves 27 gaps (0.09 %) and would hold a finished agent as
  "arbeitet im Hintergrund" for five minutes after its last append. Median
  file span is only 195 s, so that hang is a large share of a typical
  agent's life.
- Covering the observed max (1 061 s) would need about 18 minutes of
  post-finish false activity.

No alternative number is clearly better. 90 s remains the emit-cadence
derivation (1.5× the 60 s background re-emit, one missed tick tolerated)
and now also sits above the measured p99 of real appends. The constant in
`Sources/DomainCore/Projector.swift` is unchanged.

Still open, and not answered here: live acceptance on this machine (watch a
row turn blue, then fall back), and whether Codex or Kimi deserve the same
attributes-only detector ([ADR-018](../architecture/adr-018-background-activity-signal.md)
revisit).
