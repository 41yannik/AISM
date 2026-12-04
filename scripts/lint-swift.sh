#!/bin/bash
# Swift lint gate (MNT-002). Uses the swift-format that ships with Xcode.
#   scripts/lint-swift.sh          rule mode: fails on any rule-pipeline finding,
#                                  reports pretty-print layout findings as a count
#   scripts/lint-swift.sh --full   strict mode for after the one-time format commit
# Exit codes: 0 clean, 1 rule findings, 2 the run cannot be trusted: swift-format
# exited non-zero (with or without rule findings), or printed output of which no line
# parses as a diagnostic (raw output shown). Tested by scripts/test-lint-swift.sh.
set -euo pipefail
cd "$(dirname "$0")/.."
mode=${1:-rules}
paths=(Sources Tests)
if [ "$mode" = "--full" ]; then
    exec xcrun swift-format lint --strict --parallel --recursive "${paths[@]}"
fi
# Pretty-printer categories: layout only, cleared by the format commit.
layout='\[(Indentation|AddLines|RemoveLine|LineLength|Spacing|TrailingComma|TrailingWhitespace)\]'
diagnostic='^[^ ].*:[0-9]+:[0-9]+: (warning|error): \[[A-Za-z]+\]'
rc=0
out=$(xcrun swift-format lint --parallel --recursive "${paths[@]}" 2>&1) || rc=$?
diagnostics=$(printf '%s\n' "$out" | grep -E "$diagnostic" || true)
findings=$(printf '%s\n' "$diagnostics" | grep -vE "$layout" || true)
layout_count=$(printf '%s\n' "$diagnostics" | grep -cE "$layout" || true)
# Non-strict lint exits 0 on warnings, so a non-zero exit means the run broke
# (missing tool, bad config, unparsable file). Show what is not a diagnostic.
if [ "$rc" -ne 0 ]; then
    printf '%s\n' "$out" | grep -vE "$diagnostic" >&2 || true
    echo "swift-format: exited ${rc}; the run did not complete" >&2
fi
echo "swift-format: ${layout_count} layout findings (not gated until the format commit)"
if [ -n "$findings" ]; then
    printf '%s\n' "$findings"
    echo "swift-format: $(printf '%s\n' "$findings" | wc -l | tr -d ' ') rule findings" >&2
fi
# A broken run is never reported as clean or as mere rule findings: the
# findings it printed may be incomplete.
if [ "$rc" -ne 0 ]; then
    exit 2
fi
if [ -n "$findings" ]; then
    exit 1
fi
# Output that does not parse (say, a changed diagnostic format) is not clean either.
if [ -n "$out" ] && [ -z "$diagnostics" ]; then
    printf '%s\n' "$out" >&2
    echo "swift-format: output without a parsable diagnostic; the parser needs updating" >&2
    exit 2
fi
echo "swift-format: 0 rule findings"
