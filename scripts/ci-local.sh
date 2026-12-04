#!/bin/bash
# Runs the repository's CI gates on this Mac instead of on GitHub Actions.
#
#   scripts/ci-local.sh            the pull-request gates of ci.yml (Tests job)
#                                  plus the security.yml gates whose tools are
#                                  installed
#   scripts/ci-local.sh --release  additionally the main-push steps: clean
#                                  build, packaging and artifact verification
#   scripts/ci-local.sh --list     prints the steps and runs nothing
#
# Security tools (gitleaks, semgrep, zizmor) run when they are on PATH; a
# missing tool is reported as SKIPPED and makes the run "incomplete" (exit 3),
# never "green". A failing step is exit 1.
set -uo pipefail
cd "$(dirname "$0")/.."

mode=pr
case "${1:-}" in
"") ;;
--release) mode=release ;;
--list) mode=list ;;
*)
    echo "usage: $0 [--release | --list]" >&2
    exit 2
    ;;
esac

work="$(mktemp -d "${TMPDIR:-/tmp}/aism-ci-local.XXXXXX")"
trap 'rm -rf "$work"' EXIT
export AISM_TEST_LOG="$work/aism-test.log"

passed=()
failed=()
skipped=()

step() {
    local name=$1
    shift
    if [[ "$mode" == "list" ]]; then
        echo "$name: $*"
        return 0
    fi
    echo
    echo "==> $name"
    if "$@"; then
        passed+=("$name")
    else
        failed+=("$name")
    fi
}

needs() {
    if [[ "$mode" == "list" ]] || command -v "$1" >/dev/null 2>&1; then
        return 0
    fi
    echo
    echo "==> $2: SKIPPED ($1 not installed)"
    skipped+=("$2")
    return 1
}

build_without_warnings() {
    swift build --build-tests 2>&1 | tee "$work/build.log" || return 1
    if grep -n "warning:" "$work/build.log"; then
        echo "Build warnings are treated as failures." >&2
        return 1
    fi
}

run_test_suite() {
    swift test --skip-build 2>&1 | tee "$AISM_TEST_LOG"
}

no_private_symbols() {
    if grep -rnE '_AXUIElementGetWindow|@_silgen_name' Sources; then
        echo "Private Apple symbol found in production sources." >&2
        return 1
    fi
}

semgrep_project_rules() {
    local report="$work/aism-swift.json" actual
    SEMGREP_ENABLE_VERSION_CHECK=0 semgrep --test --metrics=off \
        --config .semgrep/aism-swift.yml .semgrep/aism-swift.swift || return 1
    SEMGREP_ENABLE_VERSION_CHECK=0 semgrep scan --config .semgrep/aism-swift.yml \
        --metrics=off --json Sources Tests > "$report" || return 1
    jq -e '[.errors[] | select(.level == "error")] | length == 0' "$report" > /dev/null || return 1
    actual="$(jq -r '.results[] | "\(.check_id | split(".") | last) \(.path):\(.start.line)"' "$report")"
    if [[ -n "$actual" ]]; then
        echo "Project-rule findings outside the triaged (empty) set:" >&2
        echo "$actual" >&2
        return 1
    fi
}

semgrep_registry_rules() {
    SEMGREP_ENABLE_VERSION_CHECK=0 semgrep scan \
        --config=p/secrets --config=p/owasp-top-ten --config=p/typescript \
        --config=p/python --config=p/swift --severity=ERROR --error --metrics=off
}

package_and_verify() {
    AISM_VERIFICATION_RUN=1 AISM_SIGNING_IDENTITY=- \
        AISM_DIST_DIR="$work/dist" ./scripts/package-app.sh || return 1
    ./scripts/verify-installed-build.sh \
        "$work/dist/AISessionMonitor.app" "$work/dist/AISessionMonitor.build.json" || return 1
    (cd "$work/dist" && ./verify-installed-build.sh && shasum -a 256 -c AISessionMonitor.zip.sha256) \
        || return 1
    AISM_REAL_ARTIFACT="$work/dist" ./scripts/test-verify-installed-build.sh
}

step "Swift lint (strict)" ./scripts/lint-swift.sh --full
if [[ "$mode" == "release" ]]; then
    step "Clean build" swift package clean
fi
step "Packaging rejects unverifiable sources" ./scripts/test-package-app-dirty-guard.sh
step "Disk image builder tests" ./scripts/test-make-dmg.sh
step "Fresh-Mac sandbox check tests" ./scripts/test-fresh-machine-check.sh
step "Staged artifact swap" ./scripts/test-rebuild-relaunch-swap.sh
step "Source-state detection" ./scripts/test-source-state.sh
step "Lint gate fails closed" ./scripts/test-lint-swift.sh
step "Readiness plan ID collection" ./scripts/test-collect-readiness-plan-ids.sh
step "Acceptance harness tests" \
    python3 -m unittest discover -s Tests/AcceptanceHarnessTests -p 'test_*.py' -v
step "Build tests without warnings" build_without_warnings
step "Clean-room detection tests" ./scripts/test-check-clean-room.sh
step "Clean-room check" ./scripts/check-clean-room.sh .build/debug/aism
step "Test suite" run_test_suite
step "Documentation baseline and links" ./scripts/check-current-docs.sh
step "No private Apple symbols" no_private_symbols
if [[ "$mode" == "release" ]]; then
    step "Package and verify artifact" package_and_verify
fi

if needs gitleaks "Secrets (gitleaks)"; then
    step "Secrets (gitleaks)" gitleaks git --redact --no-banner --exit-code 1 \
        --baseline-path .gitleaks-baseline.json
fi
if needs semgrep "SAST project rules" && needs jq "SAST project rules"; then
    step "SAST project rules" semgrep_project_rules
fi
if needs semgrep "SAST registry rules"; then
    step "SAST registry rules" semgrep_registry_rules
fi
if needs zizmor "Workflow hardening (zizmor)"; then
    step "Workflow hardening (zizmor)" \
        zizmor --config .github/zizmor.yml --min-severity=medium .github/workflows
fi

[[ "$mode" == "list" ]] && exit 0

echo
echo "==== ci-local: ${#passed[@]} passed, ${#failed[@]} failed, ${#skipped[@]} skipped"
for name in "${failed[@]+"${failed[@]}"}"; do echo "FAILED:  $name"; done
for name in "${skipped[@]+"${skipped[@]}"}"; do echo "SKIPPED: $name"; done
if (( ${#failed[@]} > 0 )); then
    exit 1
fi
if (( ${#skipped[@]} > 0 )); then
    echo "Incomplete: install the skipped tools for the full gate (versions in security.yml)."
    exit 3
fi
echo "OK: all local CI gates passed."
