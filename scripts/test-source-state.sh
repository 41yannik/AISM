#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

FIXTURE_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/aism-source-state.XXXXXX")"
trap 'rm -rf "$FIXTURE_ROOT"' EXIT

git -C "$FIXTURE_ROOT" init -q
git -C "$FIXTURE_ROOT" config user.name "AISM Test"
git -C "$FIXTURE_ROOT" config user.email "aism-test@example.invalid"
mkdir -p "$FIXTURE_ROOT"/{Sources,Resources,scripts,config,.vscode}
touch "$FIXTURE_ROOT/Package.swift" "$FIXTURE_ROOT/Package.resolved"
touch "$FIXTURE_ROOT/Sources/tracked.swift"
git -C "$FIXTURE_ROOT" add Sources Resources scripts config Package.swift Package.resolved
git -C "$FIXTURE_ROOT" commit -qm "fixture"

test "$(./scripts/detect-source-state.sh state "$FIXTURE_ROOT")" = "clean"
touch "$FIXTURE_ROOT/.vscode/settings.json"
test "$(./scripts/detect-source-state.sh state "$FIXTURE_ROOT")" = "clean"
echo "// changed" >> "$FIXTURE_ROOT/Sources/tracked.swift"
test "$(./scripts/detect-source-state.sh state "$FIXTURE_ROOT")" = "dirty"
test "$(./scripts/detect-source-state.sh revision "$FIXTURE_ROOT")" \
    = "$(git -C "$FIXTURE_ROOT" rev-parse HEAD)"

echo "OK: Paketquellstand erkennt relevante Änderungen und ignoriert .vscode/."
