#!/bin/bash
# Measures Codex and Kimi child-artefact structure, parent linkage,
# append cadence, and whether child work continues after the parent turn.
#
# Reads only structural fields:
#   Codex rollout JSONL: `timestamp`, `type`, `payload.type`, `payload.id`,
#     `payload.parent_thread_id`, presence of `payload.source.subagent`
#   Kimi `agents/agent-N/wire.jsonl` and `agents/main/wire.jsonl`: `time`,
#     `type` (type only to recognise `turn.prompt` for the continuation check)
# Never prints paths, prompts, answers, window titles, or line content.
#
# Usage: scripts/measure-provider-child-activity.sh
# Optional: AISM_CODEX_SESSIONS=/path/to/sessions
#           AISM_KIMI_CODE=/path/to/.kimi-code
#           AISM_PYTHON=/path/to/python3
#             (default: /opt/anaconda3/bin/python3)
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
from collections import Counter
from datetime import datetime, timezone
from pathlib import Path


MAX_HEADER_BYTES = 64 * 1024


def parse_iso(value: object) -> float | None:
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


def parse_epoch_ms(value: object) -> float | None:
    if isinstance(value, bool) or value is None:
        return None
    if isinstance(value, (int, float)):
        number = float(value)
        if number > 1e12:
            return number / 1000.0
        if number > 1e9:
            return number
        return None
    return None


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


def cadence_from_stamps(stamps: list[float]) -> dict:
    result = {
        "empty": 0,
        "single": 0,
        "twoplus": 0,
        "gaps": [],
        "zero_gaps": 0,
        "nonmonotonic": 0,
        "spans": [],
        "files_with_gap_over_90": 0,
        "files_with_one_gap_over_90": 0,
        "files_with_two_plus_gaps_over_90": 0,
    }
    if not stamps:
        result["empty"] = 1
        return result
    if len(stamps) == 1:
        result["single"] = 1
        result["spans"].append(0.0)
        return result
    result["twoplus"] = 1
    result["spans"].append(stamps[-1] - stamps[0])
    over_90 = 0
    previous = stamps[0]
    for stamp in stamps[1:]:
        delta = stamp - previous
        previous = stamp
        if delta < 0:
            result["nonmonotonic"] += 1
            continue
        if delta == 0:
            result["zero_gaps"] += 1
        if delta > 90:
            over_90 += 1
        result["gaps"].append(delta)
    if over_90:
        result["files_with_gap_over_90"] = 1
        if over_90 == 1:
            result["files_with_one_gap_over_90"] = 1
        else:
            result["files_with_two_plus_gaps_over_90"] = 1
    return result


def merge_cadence(into: dict, piece: dict) -> None:
    for key in (
        "empty",
        "single",
        "twoplus",
        "zero_gaps",
        "nonmonotonic",
        "files_with_gap_over_90",
        "files_with_one_gap_over_90",
        "files_with_two_plus_gaps_over_90",
    ):
        into[key] += piece[key]
    into["gaps"].extend(piece["gaps"])
    into["spans"].extend(piece["spans"])


def empty_cadence() -> dict:
    return {
        "empty": 0,
        "single": 0,
        "twoplus": 0,
        "gaps": [],
        "zero_gaps": 0,
        "nonmonotonic": 0,
        "spans": [],
        "files_with_gap_over_90": 0,
        "files_with_one_gap_over_90": 0,
        "files_with_two_plus_gaps_over_90": 0,
    }


def render_cadence(cadence: dict, valid_timestamps: int, skipped: int) -> list[str]:
    gaps = cadence["gaps"]
    spans = cadence["spans"]
    gap_count = len(gaps)
    over_60 = sum(1 for gap in gaps if gap > 60)
    over_90 = sum(1 for gap in gaps if gap > 90)
    over_120 = sum(1 for gap in gaps if gap > 120)
    over_300 = sum(1 for gap in gaps if gap > 300)
    tail = [gap for gap in gaps if gap > 90]
    lines = [
        "Inter-append gaps (seconds)",
        f"  files without timestamps:   {cadence['empty']}",
        f"  files with 1 timestamp:     {cadence['single']}",
        f"  files with ≥2 timestamps:   {cadence['twoplus']}",
        f"  valid timestamps:           {valid_timestamps}",
        f"  skipped lines:              {skipped}",
        f"  gaps (non-negative):        {gap_count}",
        f"  of which exact 0 s:         {cadence['zero_gaps']}",
        f"  non-monotonic excluded:     {cadence['nonmonotonic']}",
    ]
    if gap_count < 30:
        lines.append(
            "  corpus < 30 gaps: no cadence conclusion (report only)."
        )
    lines.extend(percentile_block(gaps))
    lines.extend(
        [
            "  share > 60 s:   " + fmt_share(over_60, gap_count),
            "  share > 90 s:   " + fmt_share(over_90, gap_count),
            "  share > 120 s:  " + fmt_share(over_120, gap_count),
            "  share > 300 s:  " + fmt_share(over_300, gap_count),
            "  files with ≥1 gap > 90 s: "
            + fmt_share(
                cadence["files_with_gap_over_90"], cadence["twoplus"]
            ),
            f"    of those, exactly 1:      {cadence['files_with_one_gap_over_90']}",
            f"    of those, 2 or more:      {cadence['files_with_two_plus_gaps_over_90']}",
            "",
            "Tail of gaps > 90 s (seconds)",
        ]
    )
    lines.extend(percentile_block(tail))
    lines.extend(
        [
            "",
            "File span (last − first timestamp, seconds)",
            f"  files in distribution:      {len(spans)}",
        ]
    )
    lines.extend(percentile_block(spans))
    if spans:
        lines.extend(
            [
                "  share > 60 s:   "
                + fmt_share(sum(1 for span in spans if span > 60), len(spans)),
                "  share > 90 s:   "
                + fmt_share(sum(1 for span in spans if span > 90), len(spans)),
                "  share > 300 s:  "
                + fmt_share(sum(1 for span in spans if span > 300), len(spans)),
                "  share > 600 s:  "
                + fmt_share(sum(1 for span in spans if span > 600), len(spans)),
                "  share > 3600 s: "
                + fmt_share(sum(1 for span in spans if span > 3600), len(spans)),
            ]
        )
    return lines


def render_diffs(label: str, values: list[float], positive_label: str) -> list[str]:
    lines = [
        label,
        f"  pairs compared:             {len(values)}",
        f"  {positive_label}: "
        + fmt_share(sum(1 for value in values if value > 0), len(values)),
    ]
    if values:
        lines.append(f"  min  {fmt_seconds(min(values))} s")
    lines.extend(percentile_block(values))
    return lines


def session_id_from_rollout_name(name: str) -> str | None:
    if not name.startswith("rollout-") or not name.endswith(".jsonl"):
        return None
    stem = name[len("rollout-") : -len(".jsonl")]
    parts = stem.split("-")
    if len(parts) < 5:
        return None
    uuid = "-".join(parts[-5:])
    return uuid if len(uuid) == 36 else None


def classify_codex_header(
    first_line: str, expected_session_id: str
) -> tuple[str, str | None]:
    """Return (kind, parent_id) with kind in top_level / child / unclassified."""
    try:
        obj = json.loads(first_line)
    except json.JSONDecodeError:
        return "unclassified", None
    if not isinstance(obj, dict) or obj.get("type") != "session_meta":
        return "unclassified", None
    payload = obj.get("payload")
    if not isinstance(payload, dict):
        return "unclassified", None
    header_id = payload.get("id")
    if not isinstance(header_id, str):
        return "unclassified", None
    if header_id.lower() != expected_session_id.lower():
        return "unclassified", None
    raw_parent = payload.get("parent_thread_id")
    parent = None
    if isinstance(raw_parent, str):
        trimmed = raw_parent.strip()
        if trimmed:
            parent = trimmed
    source = payload.get("source")
    source_subagent = isinstance(source, dict) and "subagent" in source
    if source_subagent or (parent is not None and parent.lower() != expected_session_id.lower()):
        return "child", parent.lower() if parent else None
    if parent is not None and parent.lower() == expected_session_id.lower():
        return "unclassified", parent.lower()
    return "top_level", None


def read_codex_rollout(path: Path) -> dict | None:
    session_id = session_id_from_rollout_name(path.name)
    if session_id is None:
        return None
    try:
        handle = path.open("r", encoding="utf-8")
    except OSError:
        return {"unreadable": True}
    stamps: list[float] = []
    skipped = 0
    last_task_complete: float | None = None
    task_complete_count = 0
    kind = "unclassified"
    parent: str | None = None
    header_read = False
    with handle:
        for raw in handle:
            if not header_read:
                header_read = True
                if len(raw.encode("utf-8")) > MAX_HEADER_BYTES:
                    return {"unreadable": True}
                kind, parent = classify_codex_header(raw.strip(), session_id)
            line = raw.strip()
            if not line:
                continue
            try:
                obj = json.loads(line)
            except json.JSONDecodeError:
                skipped += 1
                continue
            if not isinstance(obj, dict):
                skipped += 1
                continue
            stamp = parse_iso(obj.get("timestamp"))
            payload = obj.get("payload")
            is_complete = (
                obj.get("type") == "event_msg"
                and isinstance(payload, dict)
                and payload.get("type") == "task_complete"
            )
            del obj
            if stamp is None:
                skipped += 1
                continue
            stamps.append(stamp)
            if is_complete:
                last_task_complete = stamp
                task_complete_count += 1
    parts = path.parts
    try:
        index = parts.index("sessions")
        day = f"{parts[index + 1]}-{parts[index + 2]}-{parts[index + 3]}"
    except (ValueError, IndexError):
        day = None
    try:
        facts = path.stat()
        mtime = facts.st_mtime
    except OSError:
        return {"unreadable": True}
    return {
        "unreadable": False,
        "session_id": session_id.lower(),
        "kind": kind,
        "parent": parent,
        "stamps": stamps,
        "skipped": skipped,
        "last_task_complete": last_task_complete,
        "task_complete_count": task_complete_count,
        "mtime": mtime,
        "day": day,
    }


def walk_codex(root: Path) -> list[Path]:
    if not root.is_dir():
        return []
    return sorted(root.glob("*/*/*/rollout-*.jsonl"))


def walk_kimi_sessions(root: Path) -> list[dict]:
    """Each item: {main: Path|None, children: [Path], session_ok: bool}."""
    sessions_root = root / "sessions"
    found: list[dict] = []
    if not sessions_root.is_dir():
        return found
    try:
        workspaces = list(sessions_root.iterdir())
    except OSError:
        return found
    for workspace in workspaces:
        if not workspace.is_dir():
            continue
        try:
            session_dirs = list(workspace.iterdir())
        except OSError:
            continue
        for session_dir in session_dirs:
            if not session_dir.is_dir() or not session_dir.name.startswith("session_"):
                continue
            agents = session_dir / "agents"
            if not agents.is_dir():
                continue
            main = agents / "main" / "wire.jsonl"
            children: list[Path] = []
            try:
                agent_dirs = list(agents.iterdir())
            except OSError:
                continue
            for agent_dir in agent_dirs:
                if not agent_dir.is_dir() or not agent_dir.name.startswith("agent-"):
                    continue
                wire = agent_dir / "wire.jsonl"
                if wire.is_file():
                    children.append(wire)
            found.append(
                {
                    "main": main if main.is_file() else None,
                    "children": sorted(children),
                }
            )
    return found


def read_kimi_wire(path: Path, collect_prompts: bool = False) -> dict | None:
    try:
        handle = path.open("r", encoding="utf-8")
    except OSError:
        return None
    stamps: list[float] = []
    skipped = 0
    last_prompt: float | None = None
    with handle:
        for raw in handle:
            line = raw.strip()
            if not line:
                continue
            try:
                obj = json.loads(line)
            except json.JSONDecodeError:
                skipped += 1
                continue
            if not isinstance(obj, dict):
                skipped += 1
                continue
            stamp = parse_epoch_ms(obj.get("time"))
            is_prompt = collect_prompts and obj.get("type") == "turn.prompt"
            del obj
            if stamp is None:
                skipped += 1
                continue
            stamps.append(stamp)
            if is_prompt:
                last_prompt = stamp
    try:
        mtime = path.stat().st_mtime
    except OSError:
        return None
    return {
        "stamps": stamps,
        "skipped": skipped,
        "mtime": mtime,
        "last_prompt": last_prompt,
    }


def top_ancestor(session_id: str, records: dict[str, dict]) -> str:
    seen: set[str] = set()
    current = session_id
    while True:
        record = records.get(current)
        if record is None or record["kind"] != "child" or not record["parent"]:
            return current
        if record["parent"] in seen:
            return current
        seen.add(current)
        current = record["parent"]


# ---------------------------------------------------------------------------
# Codex
# ---------------------------------------------------------------------------

codex_override = "AISM_CODEX_SESSIONS" in os.environ
codex_root = Path(
    os.environ.get(
        "AISM_CODEX_SESSIONS",
        str(Path.home() / ".codex" / "sessions"),
    )
).expanduser()
codex_files = walk_codex(codex_root)
codex_unreadable = 0
codex_records: list[dict] = []
for path in codex_files:
    parsed = read_codex_rollout(path)
    if parsed is None:
        continue
    if parsed.get("unreadable"):
        codex_unreadable += 1
        continue
    codex_records.append(parsed)

codex_by_id = {record["session_id"]: record for record in codex_records}
codex_children = [record for record in codex_records if record["kind"] == "child"]
codex_top_level = [record for record in codex_records if record["kind"] == "top_level"]
codex_unclassified = sum(1 for record in codex_records if record["kind"] == "unclassified")

codex_child_days = [record["day"] for record in codex_children if record["day"]]
codex_child_mtimes = [record["mtime"] for record in codex_children]
immediate_parents = Counter(
    record["parent"] for record in codex_children if record["parent"]
)
immediate_parent_is_child = sum(
    1
    for parent_id in immediate_parents
    if codex_by_id.get(parent_id, {}).get("kind") == "child"
)
parent_present = sum(
    1 for record in codex_children if record["parent"] and record["parent"] in codex_by_id
)
parent_missing = sum(
    1
    for record in codex_children
    if not record["parent"] or record["parent"] not in codex_by_id
)
top_parents = Counter(
    top_ancestor(record["session_id"], codex_by_id) for record in codex_children
)
top_present = sum(
    1
    for parent_id in top_parents
    if codex_by_id.get(parent_id, {}).get("kind") == "top_level"
)
same_day_as_parent = 0
different_day_from_parent = 0
for record in codex_children:
    parent = codex_by_id.get(record["parent"]) if record["parent"] else None
    if parent is None or not record["day"] or not parent["day"]:
        continue
    if record["day"] == parent["day"]:
        same_day_as_parent += 1
    else:
        different_day_from_parent += 1

codex_cadence = empty_cadence()
codex_valid = 0
codex_skipped = 0
for record in codex_children:
    codex_valid += len(record["stamps"])
    codex_skipped += record["skipped"]
    merge_cadence(codex_cadence, cadence_from_stamps(record["stamps"]))

# Continuation: one row per parent group (immediate and top-level).
codex_imm_mtime: list[float] = []
codex_imm_ts: list[float] = []
codex_imm_tc: list[float] = []
codex_child_mtime: list[float] = []
codex_child_ts: list[float] = []
codex_child_tc: list[float] = []
codex_started_during = 0
codex_ended_at_or_before = 0
codex_comparisons = 0
for record in codex_children:
    parent = codex_by_id.get(record["parent"]) if record["parent"] else None
    if parent is None:
        continue
    codex_child_mtime.append(record["mtime"] - parent["mtime"])
    if record["stamps"] and parent["stamps"]:
        codex_comparisons += 1
        codex_child_ts.append(record["stamps"][-1] - parent["stamps"][-1])
        if parent["stamps"][0] <= record["stamps"][0] <= parent["stamps"][-1]:
            codex_started_during += 1
        if record["stamps"][-1] <= parent["stamps"][-1]:
            codex_ended_at_or_before += 1
    if record["stamps"] and parent["last_task_complete"] is not None:
        codex_child_tc.append(record["stamps"][-1] - parent["last_task_complete"])

for parent_id, _count in immediate_parents.items():
    parent = codex_by_id.get(parent_id)
    kids = [record for record in codex_children if record["parent"] == parent_id]
    if parent is None or not kids:
        continue
    last_child_mtime = max(kid["mtime"] for kid in kids)
    codex_imm_mtime.append(last_child_mtime - parent["mtime"])
    child_lasts = [kid["stamps"][-1] for kid in kids if kid["stamps"]]
    if child_lasts and parent["stamps"]:
        codex_imm_ts.append(max(child_lasts) - parent["stamps"][-1])
    if child_lasts and parent["last_task_complete"] is not None:
        codex_imm_tc.append(max(child_lasts) - parent["last_task_complete"])

codex_top_mtime: list[float] = []
codex_top_ts: list[float] = []
codex_top_tc: list[float] = []
for parent_id, _count in top_parents.items():
    parent = codex_by_id.get(parent_id)
    kids = [
        record
        for record in codex_children
        if top_ancestor(record["session_id"], codex_by_id) == parent_id
    ]
    if parent is None or not kids:
        continue
    last_child_mtime = max(kid["mtime"] for kid in kids)
    codex_top_mtime.append(last_child_mtime - parent["mtime"])
    child_lasts = [kid["stamps"][-1] for kid in kids if kid["stamps"]]
    if child_lasts and parent["stamps"]:
        codex_top_ts.append(max(child_lasts) - parent["stamps"][-1])
    if child_lasts and parent["last_task_complete"] is not None:
        codex_top_tc.append(max(child_lasts) - parent["last_task_complete"])


# ---------------------------------------------------------------------------
# Kimi
# ---------------------------------------------------------------------------

kimi_override = "AISM_KIMI_CODE" in os.environ
kimi_root = Path(
    os.environ.get("AISM_KIMI_CODE", str(Path.home() / ".kimi-code"))
).expanduser()
kimi_sessions = walk_kimi_sessions(kimi_root)
kimi_with_children = [item for item in kimi_sessions if item["children"]]
kimi_with_both = [
    item for item in kimi_sessions if item["children"] and item["main"] is not None
]
kimi_child_files = [path for item in kimi_sessions for path in item["children"]]

kimi_cadence = empty_cadence()
kimi_valid = 0
kimi_skipped = 0
kimi_unreadable = 0
kimi_child_reads: list[dict] = []
kimi_child_mtimes: list[float] = []
for path in kimi_child_files:
    parsed = read_kimi_wire(path)
    if parsed is None:
        kimi_unreadable += 1
        continue
    kimi_child_reads.append(parsed)
    kimi_child_mtimes.append(parsed["mtime"])
    kimi_valid += len(parsed["stamps"])
    kimi_skipped += parsed["skipped"]
    merge_cadence(kimi_cadence, cadence_from_stamps(parsed["stamps"]))

kimi_sess_mtime: list[float] = []
kimi_sess_ts: list[float] = []
kimi_sess_prompt: list[float] = []
kimi_child_mtime_diffs: list[float] = []
kimi_child_ts_diffs: list[float] = []
kimi_started_during = 0
kimi_ended_at_or_before = 0
kimi_comparisons = 0
for item in kimi_with_both:
    main = read_kimi_wire(item["main"], collect_prompts=True)
    if main is None:
        continue
    child_reads: list[dict] = []
    for path in item["children"]:
        parsed = read_kimi_wire(path)
        if parsed is not None:
            child_reads.append(parsed)
    if not child_reads:
        continue
    last_child_mtime = max(child["mtime"] for child in child_reads)
    kimi_sess_mtime.append(last_child_mtime - main["mtime"])
    child_lasts = [child["stamps"][-1] for child in child_reads if child["stamps"]]
    if child_lasts and main["stamps"]:
        kimi_sess_ts.append(max(child_lasts) - main["stamps"][-1])
    if child_lasts and main["last_prompt"] is not None:
        kimi_sess_prompt.append(max(child_lasts) - main["last_prompt"])
    for child in child_reads:
        kimi_child_mtime_diffs.append(child["mtime"] - main["mtime"])
        if child["stamps"] and main["stamps"]:
            kimi_comparisons += 1
            kimi_child_ts_diffs.append(child["stamps"][-1] - main["stamps"][-1])
            if main["stamps"][0] <= child["stamps"][0] <= main["stamps"][-1]:
                kimi_started_during += 1
            if child["stamps"][-1] <= main["stamps"][-1]:
                kimi_ended_at_or_before += 1


# ---------------------------------------------------------------------------
# Report
# ---------------------------------------------------------------------------

today = datetime.now(timezone.utc).date().isoformat()
codex_tree = (
    "Tree: AISM_CODEX_SESSIONS/*/*/*/rollout-*.jsonl"
    if codex_override
    else "Tree: $HOME/.codex/sessions/*/*/*/rollout-*.jsonl"
)
kimi_tree = (
    "Tree: AISM_KIMI_CODE/sessions/*/session_*/agents/"
    if kimi_override
    else "Tree: $HOME/.kimi-code/sessions/*/session_*/agents/"
)

lines = [
    "=== Provider child activity ===",
    f"Date (UTC): {today}",
    "",
    "--- Codex ---",
    codex_tree,
    "Child rule: first-line session_meta with source.subagent or a",
    "parent_thread_id that is non-empty and ≠ the rollout UUID.",
    "Parent link: payload.parent_thread_id (bounded header read, 64 KiB).",
    "Path is the child's own date + UUID; it does not name the parent.",
    "",
    "Corpus",
    f"  rollout files matched:      {len(codex_files)}",
    f"  files unreadable:           {codex_unreadable}",
    f"  top-level headers:          {len(codex_top_level)}",
    f"  child headers:              {len(codex_children)}",
    f"  unclassified headers:       {codex_unclassified}",
    f"  immediate parent IDs:       {len(immediate_parents)}",
    f"    of those, themselves child: {immediate_parent_is_child}",
    f"  top-level ancestor IDs:     {len(top_parents)}",
    f"  children whose parent ID is on disk: {parent_present}",
    f"  children whose parent ID is missing: {parent_missing}",
    f"  top-level ancestors present: {top_present}",
    f"  child day span:             "
    + (
        f"{min(codex_child_days)} .. {max(codex_child_days)}"
        if codex_child_days
        else "n/a"
    ),
    f"  child mtime span (UTC):     "
    + (
        f"{datetime.fromtimestamp(min(codex_child_mtimes), timezone.utc).date().isoformat()}"
        f" .. {datetime.fromtimestamp(max(codex_child_mtimes), timezone.utc).date().isoformat()}"
        if codex_child_mtimes
        else "n/a"
    ),
    f"  child + parent same day dir: {same_day_as_parent}",
    f"  child + parent different day: {different_day_from_parent}",
    "  header read required to bind child → parent: yes",
    "",
]
lines.extend(render_cadence(codex_cadence, codex_valid, codex_skipped))
lines.extend(
    [
        "",
        "Continuation (child last − parent last; positive = child after parent)",
        f"  children started during parent span: "
        + fmt_share(codex_started_during, codex_comparisons),
        f"  children ended at or before parent last ts: "
        + fmt_share(codex_ended_at_or_before, codex_comparisons),
        "",
    ]
)
lines.extend(
    render_diffs(
        "  Per immediate parent (max child vs that parent)",
        codex_imm_ts,
        "child last ts > parent last ts",
    )
)
lines.extend(
    render_diffs(
        "  Per immediate parent vs last task_complete",
        codex_imm_tc,
        "child last ts > parent last task_complete",
    )
)
lines.extend(
    render_diffs(
        "  Per immediate parent, mtime",
        codex_imm_mtime,
        "child mtime > parent mtime",
    )
)
lines.extend(
    render_diffs(
        "  Per top-level ancestor (max descendant vs ancestor)",
        codex_top_ts,
        "child last ts > ancestor last ts",
    )
)
lines.extend(
    render_diffs(
        "  Per top-level ancestor vs last task_complete",
        codex_top_tc,
        "child last ts > ancestor last task_complete",
    )
)
lines.extend(
    render_diffs(
        "  Per child file vs immediate parent last ts",
        codex_child_ts,
        "child last ts > parent last ts",
    )
)
lines.extend(
    [
        "",
        "--- Kimi ---",
        kimi_tree,
        "Child rule: sibling directory agents/agent-N next to agents/main.",
        "Parent link: the session_* directory that contains agents/.",
        "No header read. Cadence reads agent-N/wire.jsonl `time` (epoch ms).",
        "",
        "Corpus",
        f"  session trees with agents/: {len(kimi_sessions)}",
        f"  sessions with ≥1 agent-N:   {len(kimi_with_children)}",
        f"  sessions with main + child: {len(kimi_with_both)}",
        f"  child wire.jsonl files:     {len(kimi_child_files)}",
        f"  files unreadable:           {kimi_unreadable}",
        f"  child mtime span (UTC):     "
        + (
            f"{datetime.fromtimestamp(min(kimi_child_mtimes), timezone.utc).date().isoformat()}"
            f" .. {datetime.fromtimestamp(max(kimi_child_mtimes), timezone.utc).date().isoformat()}"
            if kimi_child_mtimes
            else "n/a"
        ),
        "  header read required to bind child → parent: no",
        "",
    ]
)
lines.extend(render_cadence(kimi_cadence, kimi_valid, kimi_skipped))
lines.extend(
    [
        "",
        "Continuation (child last − main last; positive = child after main)",
        "  Kimi has no turnFinished marker; main last ts / last turn.prompt",
        "  / mtime are the structural stand-ins.",
        f"  children started during main span: "
        + fmt_share(kimi_started_during, kimi_comparisons),
        f"  children ended at or before main last ts: "
        + fmt_share(kimi_ended_at_or_before, kimi_comparisons),
        "",
    ]
)
lines.extend(
    render_diffs(
        "  Per session (max child vs main last ts)",
        kimi_sess_ts,
        "child last ts > main last ts",
    )
)
lines.extend(
    render_diffs(
        "  Per session vs last main turn.prompt",
        kimi_sess_prompt,
        "child last ts > last main turn.prompt",
    )
)
lines.extend(
    render_diffs(
        "  Per session, mtime",
        kimi_sess_mtime,
        "child mtime > main mtime",
    )
)
lines.extend(
    render_diffs(
        "  Per child file vs main last ts",
        kimi_child_ts_diffs,
        "child last ts > main last ts",
    )
)
lines.extend(
    [
        "",
        "Percentiles: nearest rank, same method as scripts/measure-idle-cpu.py.",
        "A gap is the delta between consecutive valid timestamps in one file.",
        "Negative deltas are counted and dropped; they are not abs()-folded.",
        "Continuation deltas are child last − parent last (mtime or timestamp).",
        "Positive means the child still moved after the parent last write.",
    ]
)
sys.stdout.write("\n".join(lines) + "\n")
PY
