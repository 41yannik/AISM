#!/usr/bin/env python3
"""Splits the DevKit production readiness plan into requirement IDs.

Readiness runs against the DevKit catalog start with the same mechanical work:
pull every ID that `90-minimal-baseline-und-roadmap.md` references and put the
catalog text beside each one. This script does exactly that, so two runs
cannot end up with different ID sets.

It reads sections 1 to 4: the six hard gates, the prioritized plan with its
three horizons, the "do not build" list and the time-pressure list. Ranges
such as "BIL-001 through BIL-007" resolve through the catalog file. Prefixes
that carry digits (A11Y, I18N) are read too.

The script writes only into the output directory, never into the repository.
It changes neither the plan nor the catalog.

Usage:  scripts/collect-readiness-plan-ids.py [--out DIR]
Env:    AISM_DEVKIT_KATALOG, else ~/Developer/Anwendungen/Orchestrator/devkit/katalog
Output: roadmap-ids.txt (one ID per line)
        roadmap-requirements.jsonl (one catalog row per ID)
Exit:     0 erfolgreich, 1 Plan oder Katalog fehlen bzw. eine ID ist unbekannt
"""

import argparse
import json
import os
import re
import sys
import tempfile
from pathlib import Path

DEFAULT_KATALOG = Path(
    os.environ.get(
        "AISM_DEVKIT_KATALOG",
        Path.home() / "Developer" / "Anwendungen" / "Orchestrator" / "devkit" / "katalog",
    )
)

# Any prefix that starts with a letter and carries at most five characters,
# digits included: A11Y and I18N are catalog prefixes.
PREFIX_SHAPE = r"[A-Z][0-9A-Z]{1,4}"
MENTION_RE = re.compile(rf"`({PREFIX_SHAPE}-\d{{3}})`")
THROUGH_RE = re.compile(
    rf"`({PREFIX_SHAPE})-(\d{{3}})`\s+through\s+`({PREFIX_SHAPE})-(\d{{3}})`"
)

# Section anchors in order. The last one runs to the end of the file.
SECTIONS = (
    ("## 1. Minimal production baseline", "## 2. Prioritized roadmap"),
    ("## 2. Prioritized roadmap", "## 3. Do not build yet"),
    ("## 3. Do not build yet", "## 4. If there isn't enough time"),
    ("## 4. If there isn't enough time", None),
)


def cut(lines, start_prefix, end_prefix):
    start = next(
        (i for i, l in enumerate(lines) if l.startswith(start_prefix)), None
    )
    if start is None:
        raise SystemExit(f"section not found: {start_prefix}")
    if end_prefix is None:
        return "\n".join(lines[start:])
    end = next(
        (i for i, l in enumerate(lines) if l.startswith(end_prefix)), None
    )
    if end is None:
        raise SystemExit(f"section not found: {end_prefix}")
    return "\n".join(lines[start:end])


def expand_range(requirements, prefix_from, prefix_to, first, last, path):
    if prefix_from != prefix_to:
        raise SystemExit(
            f"{path}: a range across two prefixes ({prefix_from}..{prefix_to}) "
            "cannot be resolved, check it by hand"
        )
    family = sorted(r["id"] for r in requirements if r["id"].startswith(prefix_from + "-"))
    if not family:
        raise SystemExit(f"{path}: no catalog entry for prefix {prefix_from}")
    picked = [
        i for i in family if first <= int(i.split("-")[1]) <= last
    ]
    if not picked:
        raise SystemExit(
            f"{path}: range {prefix_from}-{first} through {prefix_from}-{last} "
            "matches no requirement"
        )
    return picked


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument(
        "--katalog",
        type=Path,
        default=DEFAULT_KATALOG,
        help=f"directory holding katalog.json (default: {DEFAULT_KATALOG})",
    )
    parser.add_argument(
        "--out",
        type=Path,
        default=Path(tempfile.gettempdir()) / "aism-readiness-plan",
        help="output directory, created if absent (default: a temp directory)",
    )
    args = parser.parse_args()

    plan = args.katalog / "90-minimal-baseline-und-roadmap.md"
    catalog = args.katalog / "katalog.json"
    for path in (plan, catalog):
        if not path.is_file():
            raise SystemExit(f"missing: {path}")

    requirements = json.loads(catalog.read_text(encoding="utf-8"))["anforderungen"]
    by_id = {r["id"]: r for r in requirements}
    lines = plan.read_text(encoding="utf-8").splitlines()

    ordered = []
    seen = set()

    def add(ids, where):
        for i in ids:
            if i not in by_id:
                raise SystemExit(f"{where}: {i} is not in the catalog")
            if i not in seen:
                seen.add(i)
                ordered.append(i)

    for start_prefix, end_prefix in SECTIONS:
        block = cut(lines, start_prefix, end_prefix)
        where = f"{plan.name} {start_prefix}"
        for m in THROUGH_RE.finditer(block):
            add(
                expand_range(
                    requirements,
                    m.group(1),
                    m.group(3),
                    int(m.group(2)),
                    int(m.group(4)),
                    where,
                ),
                where,
            )
        add(MENTION_RE.findall(block), where)

    args.out.mkdir(parents=True, exist_ok=True)
    (args.out / "roadmap-ids.txt").write_text(
        "\n".join(ordered) + "\n", encoding="utf-8"
    )
    (args.out / "roadmap-requirements.jsonl").write_text(
        "\n".join(
            json.dumps(by_id[i], ensure_ascii=False) for i in sorted(ordered)
        )
        + "\n",
        encoding="utf-8",
    )

    by_prefix = {}
    for i in sorted(ordered):
        by_prefix.setdefault(i.split("-")[0], []).append(i)

    print(f"roadmap IDs: {len(ordered)} of {len(requirements)} catalog requirements")
    for p in sorted(by_prefix):
        print(f"  {p}: {len(by_prefix[p])} -> {' '.join(by_prefix[p])}")
    print(f"written to {args.out}")


if __name__ == "__main__":
    main()
