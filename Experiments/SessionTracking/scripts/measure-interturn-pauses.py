#!/usr/bin/env python3
"""Measure inter-turn resume pauses in real provider session files.

For each session transcript, find 'turn finished' -> 'next user turn start'
gaps: how long does a chat rest before the user writes again. This is the
empirical basis for the rest/hide thresholds (Ziel C).
"""
import json, os, glob, sys
from datetime import datetime, timezone

def parse_ts(v):
    if v is None:
        return None
    if isinstance(v, (int, float)):
        # epoch ms or s
        if v > 1e12:
            return v / 1000.0
        return float(v)
    if isinstance(v, str):
        try:
            return datetime.fromisoformat(v.replace("Z", "+00:00")).timestamp()
        except ValueError:
            return None
    return None

def lines(path):
    try:
        with open(path, "r", errors="replace") as f:
            for line in f:
                line = line.strip()
                if not line:
                    continue
                try:
                    yield json.loads(line)
                except json.JSONDecodeError:
                    continue
    except OSError:
        return

def gaps_from_pairs(events):
    """events: list of (ts, kind) with kind in {'end','start'}; returns resume gaps."""
    out = []
    last_end = None
    for ts, kind in events:
        if ts is None:
            continue
        if kind == "end":
            last_end = ts
        elif kind == "start" and last_end is not None:
            gap = ts - last_end
            if 0 < gap:
                out.append(gap)
            last_end = None
    return out

home = os.path.expanduser("~")
results = {}

# Grok: events.jsonl, turn_ended -> turn_started
grok_gaps = []
grok_files = glob.glob(os.path.join(home, ".grok/sessions/*/*/events.jsonl"))
for p in grok_files:
    ev = []
    for o in lines(p):
        t = o.get("type")
        ts = parse_ts(o.get("ts") or o.get("timestamp"))
        if t == "turn_ended":
            ev.append((ts, "end"))
        elif t == "turn_started":
            ev.append((ts, "start"))
    grok_gaps.extend(gaps_from_pairs(ev))
results["grok"] = (len(grok_files), grok_gaps)

# Codex: rollout jsonl, event_msg/task_complete -> event_msg/user_message or task_started
codex_gaps = []
codex_files = glob.glob(os.path.join(home, ".codex/sessions/*/*/*/rollout-*.jsonl"))
for p in codex_files:
    ev = []
    for o in lines(p):
        t = o.get("type")
        payload = o.get("payload") or {}
        kind = payload.get("type")
        ts = parse_ts(o.get("timestamp"))
        if t == "event_msg" and kind == "task_complete":
            ev.append((ts, "end"))
        elif t == "event_msg" and kind in ("user_message", "task_started"):
            ev.append((ts, "start"))
    codex_gaps.extend(gaps_from_pairs(ev))
results["codex"] = (len(codex_files), codex_gaps)

# Claude Code: project transcripts; assistant (turn end approximation: last
# assistant msg) -> next real user prompt (content not tool_result)
claude_gaps = []
claude_files = glob.glob(os.path.join(home, ".claude/projects/*/*.jsonl"))
for p in claude_files:
    ev = []
    for o in lines(p):
        t = o.get("type")
        ts = parse_ts(o.get("timestamp"))
        if o.get("isSidechain"):
            continue
        if t == "assistant":
            ev.append((ts, "end"))
        elif t == "user":
            msg = o.get("message") or {}
            content = msg.get("content")
            is_tool = isinstance(content, list) and any(
                isinstance(c, dict) and c.get("type") == "tool_result" for c in content)
            if not is_tool:
                ev.append((ts, "start"))
    claude_gaps.extend(gaps_from_pairs(ev))
results["claude"] = (len(claude_files), claude_gaps)

# Kimi: wire.jsonl, step.end/turn end approx -> turn.prompt
kimi_gaps = []
kimi_files = glob.glob(os.path.join(home, ".kimi-code/sessions/*/agents/main/wire.jsonl"))
if not kimi_files:
    kimi_files = glob.glob(os.path.join(home, ".kimi-code/**/wire.jsonl"), recursive=True)
for p in kimi_files:
    ev = []
    for o in lines(p):
        t = o.get("type")
        ts = parse_ts(o.get("time"))
        etype = (o.get("event") or {}).get("type") if isinstance(o.get("event"), dict) else None
        if t == "context.append_loop_event" and etype == "step.end":
            ev.append((ts, "end"))
        elif t == "turn.prompt":
            ev.append((ts, "start"))
    kimi_gaps.extend(gaps_from_pairs(ev))
results["kimi"] = (len(kimi_files), kimi_gaps)

def pct(sorted_v, q):
    if not sorted_v:
        return None
    i = min(len(sorted_v) - 1, int(round(q * (len(sorted_v) - 1))))
    return sorted_v[i]

def fmt(s):
    if s is None:
        return "-"
    if s < 60:
        return f"{s:.0f}s"
    if s < 3600:
        return f"{s/60:.1f}m"
    return f"{s/3600:.1f}h"

all_gaps = []
print(f"{'provider':<8} {'files':>5} {'gaps':>6} {'p50':>8} {'p75':>8} {'p90':>8} {'p95':>8} {'p99':>8} {'max':>8}")
for name, (nfiles, g) in results.items():
    g = sorted(g)
    all_gaps.extend(g)
    print(f"{name:<8} {nfiles:>5} {len(g):>6} "
          f"{fmt(pct(g,0.50)):>8} {fmt(pct(g,0.75)):>8} {fmt(pct(g,0.90)):>8} "
          f"{fmt(pct(g,0.95)):>8} {fmt(pct(g,0.99)):>8} {fmt(g[-1] if g else None):>8}")
all_gaps.sort()
g = all_gaps
print(f"{'ALL':<8} {'':>5} {len(g):>6} "
      f"{fmt(pct(g,0.50)):>8} {fmt(pct(g,0.75)):>8} {fmt(pct(g,0.90)):>8} "
      f"{fmt(pct(g,0.95)):>8} {fmt(pct(g,0.99)):>8} {fmt(g[-1] if g else None):>8}")

# Survival view: of resumes, what fraction happen within X minutes
for minutes in (2, 5, 10, 15, 20, 30, 45, 60, 90, 120, 240):
    within = sum(1 for x in g if x <= minutes * 60)
    print(f"resumes within {minutes:>3} min: {within:>5} / {len(g)} = {within/len(g)*100:.1f}%")
