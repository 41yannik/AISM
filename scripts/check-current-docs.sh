#!/bin/bash
# Guards documentation that describes the current source and the last built
# artifact. Historical specs/plans are intentionally not reinterpreted.
set -euo pipefail
cd "$(dirname "$0")/.."

BASELINE="docs/release/current-technical-baseline.md"
CURRENT_DOCS=(
    "README.md"
    "docs/README.md"
    "docs/roadmap.md"
    "docs/architecture/concurrency.md"
    "docs/architecture/ipc-and-privacy.md"
    "docs/architecture/overview.md"
    "docs/experiments/load-and-scalability.md"
    "docs/experiments/window-navigation-method-analysis.md"
    "docs/modules/accessibility-kit.md"
    "docs/modules/app-core.md"
    "docs/modules/app-kit-ui.md"
    "docs/modules/cli-aism.md"
    "docs/modules/installer-kit.md"
    "docs/modules/persistence.md"
    "docs/modules/relay-kit.md"
    "docs/modules/server-host.md"
    "docs/modules/server-kit.md"
    "docs/modules/session-store-kit.md"
    "docs/modules/ui-model.md"
    "docs/release/known-limitations.md"
    "docs/release/performance-2026-07-27.md"
    "docs/release/release-checklist.md"
    "docs/release/system-acceptance-2026-07-27.md"
    "docs/release/visual-acceptance-2026-07-28.md"
    "$BASELINE"
)
PACKAGE_PATHS=(
    "Sources"
    "Resources"
    "scripts"
    "config"
    "Package.swift"
    "Package.resolved"
)

for file in "${CURRENT_DOCS[@]}"; do
    if [[ ! -f "$file" ]]; then
        echo "Aktuelles Statusdokument fehlt: $file" >&2
        exit 1
    fi
done

for file in README.md docs/README.md docs/roadmap.md \
    docs/release/known-limitations.md docs/release/performance-2026-07-27.md \
    docs/release/release-checklist.md \
    docs/release/system-acceptance-2026-07-27.md \
    docs/release/visual-acceptance-2026-07-28.md; do
    if ! grep -q "current-technical-baseline.md" "$file"; then
        echo "$file verweist nicht auf die aktuelle technische Baseline." >&2
        exit 1
    fi
done

# The test registers promise that every test they cite exists and runs. Nothing
# held them to that: a renamed or deleted test left a row pointing at nothing.
# Each citation `Target/Type.testMethod` must name a type declared (class or
# extension) in Tests/Target and a `func testMethod(` in one of those files; a
# bare `Target/Type` must name a declared type and `Target/File.swift` an
# existing file. Plain grep over the sources: the Linux docs job has no Swift
# toolchain, so `swift test --list-tests` is not available there.
TEST_REGISTERS=(
    "docs/release/acceptance-test-register.md"
    "docs/release/cli-ipc-test-coverage.md"
)
check_test_citation() {
    local citation="$1"
    local target="${citation%%/*}"
    local rest="${citation#*/}"
    local dir="Tests/$target"
    if [[ ! -d "$dir" ]]; then
        echo "Testtarget fehlt: $dir"
        return 1
    fi
    if [[ "$rest" == *.swift ]]; then
        [[ -f "$dir/$rest" ]] || { echo "Testdatei fehlt: $dir/$rest"; return 1; }
        return 0
    fi
    local type="${rest%%.*}"
    local method=""
    [[ "$rest" == *.* ]] && method="${rest#*.}"
    local declaring
    declaring="$(grep -lE "^[[:space:]]*(@[A-Za-z]+[[:space:]]+)*((final|public|private|fileprivate|internal)[[:space:]]+)*(class|extension)[[:space:]]+${type}([^A-Za-z0-9_]|$)" \
        "$dir"/*.swift 2>/dev/null || true)"
    if [[ -z "$declaring" ]]; then
        echo "Testtyp $type fehlt in $dir"
        return 1
    fi
    if [[ -n "$method" ]]; then
        # shellcheck disable=SC2086 # one path per line, no spaces in Tests/.
        if ! grep -qE "func[[:space:]]+${method}[[:space:]]*\(" $declaring; then
            echo "Testmethode $type.$method fehlt in $dir"
            return 1
        fi
    fi
}
register_failed=0
for register in "${TEST_REGISTERS[@]}"; do
    if [[ ! -f "$register" ]]; then
        echo "Testregister fehlt: $register" >&2
        exit 1
    fi
    citations="$(grep -oE '`[A-Za-z0-9]+Tests/[A-Za-z0-9_+]+(\.[A-Za-z0-9_]+)?`' "$register" \
        | tr -d '`' | sort -u || true)"
    if [[ -z "$citations" ]]; then
        echo "$register nennt keine einzige Testmethode." >&2
        register_failed=1
        continue
    fi
    while IFS= read -r citation; do
        if ! reason="$(check_test_citation "$citation")"; then
            echo "$register: \`$citation\` zeigt ins Leere ($reason)." >&2
            register_failed=1
        fi
    done <<< "$citations"
done
if [[ "$register_failed" != "0" ]]; then
    exit 1
fi

# Package drift is checked against CONTENT, not against a revision. A revision
# pin cannot survive a squash merge: the branch commit the baseline named is
# gone from `main` afterwards, so the gate failed on every merge instead of on
# real drift. The revision line in the baseline is informational and is
# deliberately NOT verified here — do not reinstate a check on it.
BASELINE_FINGERPRINT="$(
    sed -n 's/^- Paket-Fingerprint: `\([0-9a-f]\{64\}\)`$/\1/p' "$BASELINE"
)"
if [[ -z "$BASELINE_FINGERPRINT" ]]; then
    echo "$BASELINE enthält keinen gültigen Paket-Fingerprint (64 Hexzeichen)." >&2
    exit 1
fi
# The fingerprint hashes tracked files only, so a new unstaged file would slip
# through it. A dirty package tree can never be a baseline anyway.
PACKAGE_STATUS="$(git status --porcelain -- "${PACKAGE_PATHS[@]}")"
if [[ -n "$PACKAGE_STATUS" ]]; then
    echo "Uncommittete paket-relevante Änderungen können keine technische Baseline bilden." >&2
    echo "$PACKAGE_STATUS" >&2
    exit 1
fi
CURRENT_FINGERPRINT="$(./scripts/package-fingerprint.sh)"
if [[ "$CURRENT_FINGERPRINT" != "$BASELINE_FINGERPRINT" ]]; then
    echo "Paket-Fingerprint weicht von der Baseline ab." >&2
    echo "  Baseline: $BASELINE_FINGERPRINT" >&2
    echo "  Aktuell:  $CURRENT_FINGERPRINT" >&2
    exit 1
fi

BASELINE_COUNT_LINES="$(grep -Ec '^- Automatisierte Tests: \*\*[0-9]+\*\*$' "$BASELINE" || true)"
BASELINE_SKIP_LINES="$(
    grep -Ec '^- Übersprünge im normalen Lauf: höchstens \*\*[0-9]+\*\*$' "$BASELINE" || true
)"
if [[ "$BASELINE_COUNT_LINES" != "1" || "$BASELINE_SKIP_LINES" != "1" ]]; then
    echo "$BASELINE muss genau eine aktuelle Test- und Skipobergrenze enthalten." >&2
    exit 1
fi

# grep, not ripgrep: the macOS runner has no `rg`, and `if rg …; then` swallows
# the resulting exit 127 as a false condition. This guard silently did nothing
# in CI until run 30707883718 printed "rg: command not found" out loud.
if grep -nE '[0-9]+[[:space:]]+(automatisierte[[:space:]]+)?(Tests|Testfälle)' \
    README.md docs/README.md docs/roadmap.md \
    docs/release/known-limitations.md docs/release/release-checklist.md \
    "${TEST_REGISTERS[@]}"; then
    echo "Aktuelle Testzahlen dürfen nur in $BASELINE stehen." >&2
    exit 1
fi

# Wording that describes controls the product no longer has.
#
# Until now this script checked that the current documents exist, point at the
# baseline, carry no test numbers and have no dead links. It never read a
# sentence. That is how six statements survived the panel change describing a
# layer toggle and a ⌥⌘P hotkey that had been deleted, in one case inside a
# NORMATIVE list of controls that must stay visible.
#
# Checked in the documents that describe how the product is OPERATED today.
# Deliberately not the baseline and not the historical plans, specs or
# acceptance records: their job is to say what changed and what was true when
# they were written, which they cannot do without naming the thing that went.
OPERATING_DOCS=(
    "README.md"
    "docs/README.md"
    "docs/roadmap.md"
    "docs/architecture/panel-ui-design.md"
    "docs/architecture/overview.md"
    "docs/guides/getting-started.md"
    "docs/guides/cli-reference.md"
    "docs/modules/app-kit-ui.md"
    "docs/modules/app-core.md"
    "docs/modules/ui-model.md"
    "docs/release/known-limitations.md"
    "docs/release/release-checklist.md"
)
RETIRED_TERMS=(
    '⌥⌘P'
    'Ebenen-Umschalter'
    'Ebenen-Hotkey'
    'defaultLayerToggle'
    'layerHotkey'
    'panelLayerMode'
)
retired_found=0
for term in "${RETIRED_TERMS[@]}"; do
    if grep -nF -- "${term}" "${OPERATING_DOCS[@]}"; then
        echo "Zurückgebauter Begriff ${term} steht noch in einem Bedien-Dokument." >&2
        retired_found=1
    fi
done
if [[ "$retired_found" != "0" ]]; then
    exit 1
fi

# Pin the active UI contracts semantically, not just through dead-term sweeps.
# Historical plans/specs are intentionally absent from OPERATING_DOCS and from
# these required locations, so their period measurements remain valid records.
require_current_contract() {
    local file="$1"
    local text="$2"
    local label="$3"
    if ! grep -qF -- "$text" "$file"; then
        echo "$file dokumentiert den aktuellen UI-Vertrag nicht: $label" >&2
        exit 1
    fi
}

require_current_contract README.md \
    'fixed 760×440 overview' 'Board 760×440'
require_current_contract README.md \
    'panel always floats above other windows across all Spaces' \
    'Panel immer schwebend'
require_current_contract docs/architecture/panel-ui-design.md \
    '| Hover usage | No usage strip in the board.' 'Nutzung nur in Hoverkarten'
require_current_contract docs/modules/app-kit-ui.md \
    'Every empty state uses the same 270 pt width and `headerHeight + 72` height' \
    'invariante Empty-State-Geometrie'
require_current_contract docs/modules/app-kit-ui.md \
    'separate borderless, non-activating child `NSPanel`' \
    'separates Status-/Feedback-Accessory'
require_current_contract docs/modules/app-kit-ui.md \
    'resizable dark-glass window (820×600 initial, 720×480' \
    'Settings 820×600 (min. 720×480)'
require_current_contract docs/modules/app-kit-ui.md \
    'only a structurally unbindable subagent aggregate' \
    'Navigation nur für strukturell unbindbare Aggregate deaktiviert'

STALE_UI_LABELS=(
    'altes Boardmaß 920×560'
    'altes Settingsmaß 560×540'
    'alter Activity-Bereich 120 pt'
    'zurückgebauter Activity-Streifen 96 pt'
    'alte Empty-State-Breite 260 pt'
    'wählbare Panel-Ebene'
    'frei skalierbarer Panel'
    'zurückgebauter Hover-Generation-Zustand'
    'unbedingt angebotene Board-Navigation'
    'zurückgebauter Usage-Streifen 96 pt'
)
STALE_UI_PATTERNS=(
    '920[[:space:]]*[x×][[:space:]]*560'
    'fixed[[:space:]]+560[[:space:]]*[x×][[:space:]]*540'
    '[Aa]ctivity[^|]*120[[:space:]-]*(pt|point)'
    '\|[[:space:]]*Activity[[:space:]]*\|[[:space:]]*96'
    '[Ee]mpty state[^.]*260[[:space:]-]*pt'
    '(can either float|remain at normal level)'
    'user-resizable within'
    'hoverGeneration'
    '(always offered|never disabled from a resolution)'
    '\|[[:space:]]*Usage[[:space:]]*\|[[:space:]]*96'
)
stale_ui_found=0
for index in "${!STALE_UI_PATTERNS[@]}"; do
    if grep -nE -- "${STALE_UI_PATTERNS[$index]}" "${OPERATING_DOCS[@]}"; then
        echo "Veralteter UI-Vertrag in einem Bedien-Dokument: ${STALE_UI_LABELS[$index]}" >&2
        stale_ui_found=1
    fi
done
if [[ "$stale_ui_found" != "0" ]]; then
    exit 1
fi

# AISM_SKIP_TEST_COUNT=1 runs only the static documentation gates (existence,
# links, retired wording, package fingerprint) and skips the swift-test-count
# synchronization below. The Linux docs job has no Swift toolchain; the
# test-count comparison belongs to the macOS CI job, which owns the real
# `swift test` log passed via AISM_TEST_LOG. Default remains the full check.
if [[ "${AISM_SKIP_TEST_COUNT:-0}" == "1" ]]; then
    echo "Hinweis: Testzahl-Synchronisation übersprungen (AISM_SKIP_TEST_COUNT=1)."
else
    TEST_LOG="${AISM_TEST_LOG:-}"
    REMOVE_TEST_LOG=0
    if [[ -z "$TEST_LOG" ]]; then
        TEST_LOG="$(mktemp -t aism-doc-tests.XXXXXX)"
        REMOVE_TEST_LOG=1
    fi
    cleanup() {
        if [[ "$REMOVE_TEST_LOG" == "1" ]]; then rm -f "$TEST_LOG"; fi
    }
    trap cleanup EXIT

    if [[ ! -s "$TEST_LOG" ]]; then
        if ! swift test >"$TEST_LOG" 2>&1; then
            cat "$TEST_LOG" >&2
            echo "Aktueller Testlauf fehlgeschlagen." >&2
            exit 1
        fi
    fi

    # `swift test` prints one "Test Suite 'All tests' passed|failed" block per
    # test bundle, each followed by its own "Executed N tests ..." line. The
    # same totals also appear after every .xctest and nested suite line, and the
    # last "Executed" line of the log is only the final bundle. The run total
    # is therefore the sum of the line directly after each 'All tests' block.
    read -r CURRENT_TESTS CURRENT_SKIPS < <(
        awk '
            /^Test Suite .All tests. (passed|failed)/ { want = 1; next }
            want && /Executed [0-9]+ tests?, with / {
                line = $0
                match(line, /Executed [0-9]+/)
                tests += substr(line, RSTART + 9, RLENGTH - 9)
                if (match(line, /with [0-9]+ tests? skipped/)) {
                    skipped = substr(line, RSTART, RLENGTH)
                    gsub(/[^0-9]/, "", skipped)
                    skips += skipped
                }
                blocks++
            }
            { want = 0 }
            END { if (blocks > 0) print tests, skips + 0 }
        ' "$TEST_LOG"
    ) || true
    CURRENT_SKIPS="${CURRENT_SKIPS:-0}"
    BASELINE_TESTS="$(sed -n 's/^- Automatisierte Tests: \*\*\([0-9][0-9]*\)\*\*$/\1/p' "$BASELINE")"
    BASELINE_SKIPS="$(
        sed -n 's/^- Übersprünge im normalen Lauf: höchstens \*\*\([0-9][0-9]*\)\*\*$/\1/p' \
            "$BASELINE"
    )"
    if [[ -z "$CURRENT_TESTS" ]]; then
        echo "Testzahl konnte aus $TEST_LOG nicht gelesen werden." >&2
        exit 1
    fi
    if [[ "$CURRENT_TESTS" != "$BASELINE_TESTS" ]]; then
        echo "Baseline $BASELINE_TESTS Tests stimmt nicht mit Testlauf $CURRENT_TESTS überein." >&2
        exit 1
    fi
    # The executed count is the invariant; the skip count is not. Which env-gated
    # cases skip depends on the machine: the CI runner has no Terminal and no VS
    # Code, this repository's dev machines do. An exact skip number therefore could
    # only ever be green in one of the two places, so it is an upper bound. That
    # still catches the failure mode that matters: a test that quietly stops running.
    if [[ "$CURRENT_SKIPS" -gt "$BASELINE_SKIPS" ]]; then
        echo "Testlauf überspringt $CURRENT_SKIPS Fälle, Baseline erlaubt höchstens $BASELINE_SKIPS." >&2
        exit 1
    fi
fi

# Link targets from current documentation, excluding fenced code. Historical
# plans/specs and example templates deliberately keep their period wording.
LINK_DOCS=(README.md docs/*.md docs/architecture/*.md docs/experiments/*.md \
    docs/guides/*.md docs/modules/*.md docs/release/*.md)
failed=0
for source in "${LINK_DOCS[@]}"; do
    [[ -f "$source" ]] || continue
    while IFS= read -r target; do
        target="${target#<}"
        target="${target%>}"
        target="${target%%#*}"
        target="${target%%\\?*}"
        case "$target" in
            ""|\#*|http://*|https://*|mailto:*) continue ;;
        esac
        resolved="$(dirname "$source")/$target"
        if [[ ! -e "$resolved" ]]; then
            echo "Toter Link in $source: $target" >&2
            failed=1
        fi
    done < <(
        perl -ne '
            if (/^\s*(```|~~~)/) { $fenced = !$fenced; next }
            next if $fenced;
            while (/(?<!!)\[[^]]*\]\(([^)]+)\)/g) { print "$1\n" }
        ' "$source"
    )
done

if [[ "$failed" != "0" ]]; then
    exit 1
fi

echo "OK: Paket-Fingerprint, Tests, Skips und Links stimmen mit der technischen Baseline überein."
