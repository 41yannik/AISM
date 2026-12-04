#!/bin/bash
# Exit-code contract of scripts/lint-swift.sh: 0 clean, 1 rule findings,
# 2 when swift-format exits non-zero (even with a rule finding) or prints output
# that does not parse as a diagnostic. A broken lint run must never read as clean.
set -euo pipefail
cd "$(dirname "$0")/.."

FIXTURE_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/aism-lint-swift.XXXXXX")"
trap 'rm -rf "$FIXTURE_ROOT"' EXIT

# One fixture tree per case: scripts/lint-swift.sh, Sources/, Tests/.
make_tree() {
    local tree="$FIXTURE_ROOT/$1"
    mkdir -p "$tree/scripts" "$tree/Sources/Module" "$tree/Tests/ModuleTests"
    cp scripts/lint-swift.sh "$tree/scripts/"
    printf 'let value = 1\n' > "$tree/Sources/Module/Value.swift"
    printf 'let check = 1\n' > "$tree/Tests/ModuleTests/Check.swift"
    printf '{ "version": 1, "indentation": { "spaces": 4 } }\n' > "$tree/.swift-format"
    echo "$tree"
}

# A shim `xcrun` first on PATH that prints $2 and exits with $1.
make_shim() {
    local dir="$FIXTURE_ROOT/shim-$3"
    mkdir -p "$dir"
    printf '#!/bin/bash\nprintf "%%b" %q\nexit %d\n' "$2" "$1" > "$dir/xcrun"
    chmod +x "$dir/xcrun"
    echo "$dir"
}

expect() {
    local want=$1 name=$2 tree=$3 path=$4 got=0
    PATH="$path" "$tree/scripts/lint-swift.sh" > "$FIXTURE_ROOT/$name.out" 2>&1 || got=$?
    if [ "$got" -ne "$want" ]; then
        echo "FAIL: $name: expected exit $want, got $got" >&2
        cat "$FIXTURE_ROOT/$name.out" >&2
        exit 1
    fi
    echo "ok: $name (exit $got)"
}

layout='Sources/Module/Value.swift:1:4: warning: [Spacing] remove 1 space\n'
rule='Sources/Module/Value.swift:1:1: warning: [OneVariableDeclarationPerLine] split this variable declaration\n'

tree=$(make_tree silent)
expect 2 "tool exits 1 with no output" "$tree" "$(make_shim 1 '' silent):$PATH"

tree=$(make_tree layout-then-error)
expect 2 "tool exits 1 after layout warnings only" "$tree" \
    "$(make_shim 1 "${layout}x.swift:1:8: error: expected ')'\n" layout-then-error):$PATH"

tree=$(make_tree rule-then-exit)
expect 2 "tool exits 1 with a rule diagnostic" "$tree" "$(make_shim 1 "$rule" rule-then-exit):$PATH"

tree=$(make_tree rule)
expect 1 "rule finding" "$tree" "$(make_shim 0 "$rule" rule):$PATH"

tree=$(make_tree layout-only)
expect 0 "layout warnings only" "$tree" "$(make_shim 0 "$layout" layout-only):$PATH"

tree=$(make_tree unparsed)
expect 2 "tool exits 0 with output in an unknown format" "$tree" \
    "$(make_shim 0 'Sources/Module/Value.swift:1:5: warning: [Naming/AlwaysUseLowerCamelCase] rename\n' unparsed):$PATH"

# The real toolchain: an unreadable config, a known rule violation, a clean tree.
# The violation pins the diagnostic format and the layout/rule split to the
# installed swift-format.
tree=$(make_tree invalid-config)
printf '{ "version": 1, "lineLength": \n' > "$tree/.swift-format"
expect 2 "invalid .swift-format" "$tree" "$PATH"

tree=$(make_tree violation)
printf 'let A = 1\n' > "$tree/Sources/Module/Value.swift"
expect 1 "AlwaysUseLowerCamelCase violation" "$tree" "$PATH"
grep -q '\[AlwaysUseLowerCamelCase\]' "$FIXTURE_ROOT/AlwaysUseLowerCamelCase violation.out" || {
    echo "FAIL: the violation run did not report [AlwaysUseLowerCamelCase]" >&2
    cat "$FIXTURE_ROOT/AlwaysUseLowerCamelCase violation.out" >&2
    exit 1
}

tree=$(make_tree clean)
expect 0 "clean run" "$tree" "$PATH"

# The repository's own .swift-format must load: a tiny clean tree with it may
# report findings but must never come back as a broken run (exit 2).
tree=$(make_tree repo-config)
cp .swift-format "$tree/.swift-format"
got=0
"$tree/scripts/lint-swift.sh" > "$FIXTURE_ROOT/repo-config.out" 2>&1 || got=$?
if [ "$got" -eq 2 ]; then
    echo "FAIL: the repository .swift-format did not load (exit 2)" >&2
    cat "$FIXTURE_ROOT/repo-config.out" >&2
    exit 1
fi
echo "ok: repository .swift-format loads (exit $got)"

echo "OK: lint-swift.sh fails closed when swift-format does not complete."
