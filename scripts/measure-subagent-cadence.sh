#!/bin/bash
# Measures inter-append gaps of Claude Code sub-agent transcripts.
#
# Reads every matching agent-*.jsonl under the Claude projects tree and
# extracts only each line's `timestamp` field. Prints corpus-wide aggregates.
# Never prints paths, prompts, answers, or line content.
#
# Usage: scripts/measure-subagent-cadence.sh
# Optional: AISM_CLAUDE_PROJECTS=/path/to/projects  (default: ~/.claude/projects)
#           AISM_PYTHON=/path/to/python3            (default: /opt/anaconda3/bin/python3)
set -euo pipefail

PYTHON="${AISM_PYTHON:-/opt/anaconda3/bin/python3}"
if [[ ! -x "$PYTHON" ]]; then
    PYTHON="$(command -v python3 || true)"
fi
if [[ -z "$PYTHON" ]]; then
    echo "python3 not found (looked at AISM_PYTHON and PATH)." >&2
    exit 2
fi

exec "$PYTHON" - <<'PY'
from __future__ import annotations

import json
import os
import sys
from datetime import datetime, timezone
from pathlib import Path


def parse_timestamp(value: object) -> float | None:
    if not isinstance(value, str):
        return None
    text = value.strip()
    if not text:
        return None
    if text.endswith("Z"):
        text = text[:-1] + "+00:00"
    try:
        moment = datetime.fromisoformat(text)
    except ValueError:
        return None
    if moment.tzinfo is None:
        moment = moment.replace(tzinfo=timezone.utc)
    return moment.timestamp()


def nearest_rank(values: list[float], pct: int) -> float:
    ordered = sorted(values)
    rank = max(1, -(-pct * len(ordered) // 100))
    return ordered[rank - 1]


def fmt_seconds(value: float) -> str:
    return f"{value:.3f}"


def fmt_share(count: int, total: int) -> str:
    if total == 0:
        return "n/a"
    return f"{count} ({100.0 * count / total:.2f}%)"


def percentile_block(values: list[float], indent: str = "  ") -> list[str]:
    if not values:
        return [f"{indent}p50/p75/p90/p99/max: n/a (no samples)"]
    return [
        f"{indent}p50  {fmt_seconds(nearest_rank(values, 50))} s",
        f"{indent}p75  {fmt_seconds(nearest_rank(values, 75))} s",
        f"{indent}p90  {fmt_seconds(nearest_rank(values, 90))} s",
        f"{indent}p99  {fmt_seconds(nearest_rank(values, 99))} s",
        f"{indent}max  {fmt_seconds(max(values))} s",
    ]


root = Path(
    os.environ.get(
        "AISM_CLAUDE_PROJECTS",
        str(Path.home() / ".claude" / "projects"),
    )
).expanduser()

files = sorted(root.glob("*/*/subagents/agent-*.jsonl")) if root.is_dir() else []

files_unreadable = 0
files_with_two_plus = 0
single_line_files = 0
empty_files = 0
valid_timestamps = 0
skipped_lines = 0
gaps: list[float] = []
nonmonotonic = 0
zero_gaps = 0
spans: list[float] = []
files_with_gap_over_90 = 0
files_with_one_gap_over_90 = 0
files_with_two_plus_gaps_over_90 = 0

for path in files:
    stamps: list[float] = []
    try:
        handle = path.open("r", encoding="utf-8")
    except OSError:
        files_unreadable += 1
        continue
    with handle:
        for raw in handle:
            line = raw.strip()
            if not line:
                continue
            try:
                obj = json.loads(line)
            except json.JSONDecodeError:
                skipped_lines += 1
                continue
            if not isinstance(obj, dict):
                skipped_lines += 1
                continue
            stamp = parse_timestamp(obj.get("timestamp"))
            # Drop the parsed object immediately; only the stamp is kept.
            del obj
            if stamp is None:
                skipped_lines += 1
                continue
            stamps.append(stamp)
            valid_timestamps += 1

    if not stamps:
        empty_files += 1
        continue
    if len(stamps) == 1:
        single_line_files += 1
        spans.append(0.0)
        continue

    files_with_two_plus += 1
    spans.append(stamps[-1] - stamps[0])
    over_90_in_file = 0
    previous = stamps[0]
    for stamp in stamps[1:]:
        delta = stamp - previous
        previous = stamp
        if delta < 0:
            nonmonotonic += 1
            continue
        if delta == 0:
            zero_gaps += 1
        if delta > 90:
            over_90_in_file += 1
        gaps.append(delta)
    if over_90_in_file:
        files_with_gap_over_90 += 1
        if over_90_in_file == 1:
            files_with_one_gap_over_90 += 1
        else:
            files_with_two_plus_gaps_over_90 += 1

total_files = len(files)
gap_count = len(gaps)
over_60 = sum(1 for gap in gaps if gap > 60)
over_90 = sum(1 for gap in gaps if gap > 90)
over_120 = sum(1 for gap in gaps if gap > 120)
over_300 = sum(1 for gap in gaps if gap > 300)
tail_over_90 = [gap for gap in gaps if gap > 90]
span_over_60 = sum(1 for span in spans if span > 60)
span_over_90 = sum(1 for span in spans if span > 90)
span_over_300 = sum(1 for span in spans if span > 300)
span_over_600 = sum(1 for span in spans if span > 600)
span_over_3600 = sum(1 for span in spans if span > 3600)

today = datetime.now(timezone.utc).date().isoformat()

lines = [
    "=== Subagent append cadence ===",
    f"Date (UTC): {today}",
    "Tree: $HOME/.claude/projects/*/*/subagents/agent-*.jsonl"
    if "AISM_CLAUDE_PROJECTS" not in os.environ
    else "Tree: AISM_CLAUDE_PROJECTS/*/*/subagents/agent-*.jsonl",
    "",
    "Corpus",
    f"  files matched:              {total_files}",
    f"  files unreadable:           {files_unreadable}",
    f"  files without timestamps:   {empty_files}",
    f"  files with 1 timestamp:     {single_line_files}",
    f"  files with ≥2 timestamps:   {files_with_two_plus}",
    f"  valid timestamps:           {valid_timestamps}",
    f"  skipped lines:              {skipped_lines}",
    f"  gaps (non-negative):        {gap_count}",
    f"  of which exact 0 s:         {zero_gaps}",
    f"  non-monotonic excluded:     {nonmonotonic}",
    "",
    "Inter-append gaps (seconds)",
]
lines.extend(percentile_block(gaps))
lines.extend(
    [
        "  share > 60 s:   " + fmt_share(over_60, gap_count),
        "  share > 90 s:   " + fmt_share(over_90, gap_count),
        "  share > 120 s:  " + fmt_share(over_120, gap_count),
        "  share > 300 s:  " + fmt_share(over_300, gap_count),
        "  files with ≥1 gap > 90 s: "
        + fmt_share(files_with_gap_over_90, files_with_two_plus),
        f"    of those, exactly 1:      {files_with_one_gap_over_90}",
        f"    of those, 2 or more:      {files_with_two_plus_gaps_over_90}",
        "",
        "Tail of gaps > 90 s (seconds)",
    ]
)
lines.extend(percentile_block(tail_over_90))
lines.extend(
    [
        "",
        "File span (last − first timestamp, seconds)",
        f"  files in distribution:      {len(spans)}",
    ]
)
lines.extend(percentile_block(spans))
lines.extend(
    [
        "  share > 60 s:   " + fmt_share(span_over_60, len(spans)),
        "  share > 90 s:   " + fmt_share(span_over_90, len(spans)),
        "  share > 300 s:  " + fmt_share(span_over_300, len(spans)),
        "  share > 600 s:  " + fmt_share(span_over_600, len(spans)),
        "  share > 3600 s: " + fmt_share(span_over_3600, len(spans)),
        "",
        "Percentiles: nearest rank, same method as scripts/measure-idle-cpu.py.",
        "A gap is the delta between consecutive valid timestamps in one file.",
        "Negative deltas are counted and dropped; they are not abs()-folded.",
    ]
)
sys.stdout.write("\n".join(lines) + "\n")
PY
