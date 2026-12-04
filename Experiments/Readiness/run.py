#!/usr/bin/env python3
"""Repeat the finding tests without mistaking expected defects for acceptance.

Build tests first. Logs and JSON go only to the explicitly supplied directory.
Acceptance mode returns nonzero while any desired contract is unmet.
"""

import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import time


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--mode", choices=("characterize", "acceptance"), required=True)
    parser.add_argument("--repetitions", type=int, default=3)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--scratch-path", type=Path)
    parser.add_argument("--filter", default="Readiness.*EvidenceTests")
    args = parser.parse_args()
    if not 1 <= args.repetitions <= 20:
        parser.error("repetitions must be between 1 and 20")
    root = Path(__file__).resolve().parents[2]
    args.output.mkdir(parents=True, exist_ok=True)
    env = os.environ.copy()
    env["AISM_READINESS_STRICT"] = "1" if args.mode == "acceptance" else "0"
    command = ["swift", "test"]
    if args.scratch_path:
        command.extend(["--scratch-path", str(args.scratch_path.resolve())])
    command.extend(["--skip-build", "--filter", args.filter])
    runs = []
    for iteration in range(1, args.repetitions + 1):
        log = args.output / f"{args.mode}-{iteration}.log"
        started = time.monotonic()
        with log.open("w") as stream:
            try:
                result = subprocess.run(
                    command,
                    cwd=root, env=env, stdout=stream, stderr=subprocess.STDOUT,
                    timeout=600, check=False,
                )
                exit_code = result.returncode
            except subprocess.TimeoutExpired:
                stream.write("\nReadiness test process exceeded its 600-second budget.\n")
                exit_code = 124
        text = log.read_text()
        summaries = re.findall(
            r"Executed (\d+) tests?, with (?:(\d+) tests? skipped and )?(\d+) failures?", text)
        summary = summaries[-1] if summaries else None
        expected = re.findall(r"Expected failure in .*?Reason: \((RF-[^\n]+)\)", text)
        failed_tests = re.findall(r"Test Case '([^']+)' failed", text)
        run = {
            "iteration": iteration,
            "exit_code": exit_code,
            "seconds": round(time.monotonic() - started, 3),
            "tests": int(summary[0]) if summary else None,
            "skipped": int(summary[1] or 0) if summary else None,
            "failures": int(summary[2]) if summary else None,
            "expected_failures": expected,
            "failed_tests": failed_tests,
            "log": log.name,
        }
        runs.append(run)
        print(json.dumps(run), flush=True)
    valid = all(run["tests"] and run["skipped"] == 0 for run in runs)
    successful = valid and all(run["exit_code"] == 0 and run["failures"] == 0 for run in runs)
    report = {
        "mode": args.mode,
        "filter": args.filter,
        "runs": runs,
        "successful": successful,
        "product_accepted": args.mode == "acceptance" and successful,
        "note": "Repeated fixtures do not constitute live provider or host acceptance.",
    }
    (args.output / f"{args.mode}.json").write_text(json.dumps(report, indent=2) + "\n")
    return 0 if successful else 1


if __name__ == "__main__":
    raise SystemExit(main())
