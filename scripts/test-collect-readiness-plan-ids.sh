#!/bin/bash
# Contract of scripts/collect-readiness-plan-ids.py: every requirement ID the
# DevKit plan references, including the ranges written as "BIL-001 through
# BIL-007" and the prefixes that carry digits (A11Y, I18N). A silently short
# list would let a readiness run report full coverage while never looking at
# part of the plan, so the test asserts that every literal plan ID is
# collected, a spot check from every section, and the failure mode on a
# missing catalog. It skips when the
# DevKit checkout is absent, because the plan lives outside this repository.
set -euo pipefail
cd "$(dirname "$0")/.."

KATALOG="${AISM_DEVKIT_KATALOG:-$HOME/Developer/Anwendungen/Orchestrator/devkit/katalog}"
if [ ! -f "$KATALOG/90-minimal-baseline-und-roadmap.md" ]; then
    echo "skip: DevKit catalog not present at $KATALOG" >&2
    exit 0
fi

ROOT="$(mktemp -d "${TMPDIR:-/tmp}/aism-readiness-plan-test.XXXXXX")"
trap 'rm -rf "$ROOT"' EXIT

fail=0
assert() {
    if [ "$2" != "$3" ]; then
        echo "FAIL: $1: expected [$3], got [$2]" >&2
        fail=1
    fi
}

./scripts/collect-readiness-plan-ids.py --out "$ROOT/out" >"$ROOT/stdout.txt"
assert "exit code" "$?" "0"

ids="$ROOT/out/roadmap-ids.txt"
count="$(wc -l <"$ids" | tr -d ' ')"
assert "requirement lines" \
    "$(wc -l <"$ROOT/out/roadmap-requirements.jsonl" | tr -d ' ')" "$count"

# The count follows the catalog instead of a pinned number: every ID the plan
# writes out literally must be collected (ranges only add to them), so a
# catalog edit cannot break this test and a short list still fails it.
grep -oE '\b[A-Z][0-9A-Z]{1,4}-[0-9]{3}\b' "$KATALOG/90-minimal-baseline-und-roadmap.md" \
    | sort -u >"$ROOT/literal.txt"
sort -u "$ids" >"$ROOT/ids.sorted"
missing="$(comm -23 "$ROOT/literal.txt" "$ROOT/ids.sorted")"
if [ -n "$missing" ]; then
    echo "FAIL: IDs written in the plan but not collected:" >&2
    printf '  %s\n' $missing >&2
    fail=1
fi
if [ ! -s "$ROOT/literal.txt" ]; then
    echo "FAIL: the plan yielded no literal IDs, the check would be vacuous" >&2
    fail=1
fi

# One ID per section: a gate list entry, the immediately horizon, a resolved
# range, the 90 day block and a digit-bearing prefix.
for id in CRY-001 SEC-001 IAM-003 BIL-007 A11Y-001 TST-002; do
    if ! grep -qx "$id" "$ids"; then
        echo "FAIL: $id missing from the collected IDs" >&2
        fail=1
    fi
done

# No duplicate, no ID that is not in the catalog shape.
assert "unique IDs" "$(sort -u "$ids" | wc -l | tr -d ' ')" "$count"
if grep -qvE '^[A-Z][0-9A-Z]{1,4}-[0-9]{3}$' "$ids"; then
    echo "FAIL: a collected line is not an ID" >&2
    fail=1
fi

# A missing catalog must fail loudly instead of yielding an empty list.
set +e
./scripts/collect-readiness-plan-ids.py --katalog "$ROOT/absent" >"$ROOT/absent.txt" 2>&1
rc=$?
set -e
assert "missing catalog exit code" "$rc" "1"
if [ ! -s "$ROOT/absent.txt" ]; then
    echo "FAIL: missing catalog produced no message" >&2
    fail=1
fi

if [ "$fail" -ne 0 ]; then
    exit 1
fi
echo "collect-readiness-plan-ids: contract holds ($count IDs)"
