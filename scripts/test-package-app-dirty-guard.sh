#!/bin/bash
# Proves that package-app.sh refuses a Developer-ID build from a tree whose
# package provenance is not "clean", and that it refuses it BEFORE any signing
# or build tool runs.
#
# Both non-clean states are covered, because they are different failures:
#   dirty   - a git checkout carrying uncommitted package-relevant changes
#   unknown - no git checkout at all, so nothing can attest what went in
# The second one used to fall through the guard: it tested for "dirty" only,
# which meant the case with the LEAST evidence was the one that was accepted.
#
# Section 6 covers the third way provenance can be absent, which used to defeat
# the whole gate one level lower down: a git checkout whose `git status` call
# FAILS. detect-source-state.sh read only that command's stdout, so an empty
# result from a fatal error was reported as "clean" and a Developer-ID build
# out of an unattestable tree sailed through.
#
# Sections 7 and 8 cover the other two ways a packaging run can misreport what
# it produced, both of which only become visible in the finished manifest:
#   7 - a verification/CI run that inherits AISM_SIGNING_IDENTITY and
#       AISM_NOTARY_PROFILE from the calling shell must still sign ad-hoc and
#       must not reach the notarization branch. Otherwise running a test signs
#       with a release credential and submits to Apple's notary service.
#   8 - two dirty trees on the SAME commit must be distinguishable. Version,
#       build, channel, revision and the coarse "dirty" are byte-identical
#       across every build of one commit, so only the content fingerprint can
#       tell a current dist/ from one packaged several edits ago.
#
# Same temp-git-fixture pattern as test-source-state.sh: the guard is exercised
# against throwaway repositories, never against this checkout. Real signing is
# never performed and never even reachable: codesign, security, xcrun, swift
# and lipo are replaced by shims on PATH - refusing recorders in sections 1-6,
# recorders that answer just enough to reach the manifest in 7 and 8 - and
# every assertion is made on what those shims did or did not record. The
# release tools xcrun, notarytool, stapler and spctl keep the refusing recorder
# throughout, so entering the notarization branch is fatal in every section.
set -euo pipefail
cd "$(dirname "$0")/.."

REPOSITORY_ROOT="$(pwd -P)"
FIXTURE_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/aism-package-guard.XXXXXX")"
trap 'rm -rf "$FIXTURE_ROOT"' EXIT

# Hermetic against the calling shell. AISM_NOTARY_PROFILE would make every
# non-Developer-ID case abort on the notarization precondition instead of on
# the provenance guard, and AISM_DIST_DIR would redirect the fixture's output
# into whatever directory the caller happens to have exported. Neither may
# change this test's outcome, so both are neutralised per invocation below
# rather than merely assumed to be unset.
unset AISM_NOTARY_PROFILE AISM_DIST_DIR AISM_SIGNING_IDENTITY AISM_BUILD_ARCHES

# A throwaway Developer-ID-shaped value. It never reaches a signing tool: the
# guard rejects the non-clean cases, and in the accepted cases the shimmed
# `swift` stops the run long before codesign.
FAKE_IDENTITY="Developer ID Application: AISM Fixture (TESTONLYXX)"
REJECTION="Developer-ID-Build aus lokal verändertem Quellstand abgelehnt."
UNKNOWN_REJECTION="Developer-ID-Build ohne nachweisbare Quellherkunft abgelehnt."
DIRTY_WARNING="WARNUNG: Paket enthält lokale, nicht eingecheckte Änderungen."
UNKNOWN_WARNING="WARNUNG: Quellherkunft ist unbekannt (kein Git-Checkout)."

# --- fixture repositories ---------------------------------------------------
populate_fixture() {
    # populate_fixture <directory>; a minimal tree with the package-relevant
    # paths and the four scripts under test.
    local root="$1"
    mkdir -p "$root"/{Sources,Resources,scripts,config}
    cp "$REPOSITORY_ROOT/scripts/package-app.sh" "$root/scripts/"
    cp "$REPOSITORY_ROOT/scripts/detect-source-state.sh" "$root/scripts/"
    cp "$REPOSITORY_ROOT/scripts/package-fingerprint.sh" "$root/scripts/"
    cp "$REPOSITORY_ROOT/scripts/verify-installed-build.sh" "$root/scripts/"
    cp "$REPOSITORY_ROOT/config/release.env" "$root/config/"
    # The real Info.plist template, so the fixture's manifest carries the same
    # substituted provenance fields a real run produces and `plutil -lint`
    # checks something real.
    cp "$REPOSITORY_ROOT/Resources/Info.plist" "$root/Resources/"
    # Icon generation renders through CoreGraphics and is irrelevant to every
    # assertion here, so the fixture answers with an empty placeholder instead.
    cat > "$root/scripts/generate-icon.sh" <<'ICON'
#!/bin/bash
set -euo pipefail
: > "${1:?usage: generate-icon.sh OUTPUT_DIR}/AppIcon.icns"
ICON
    chmod 755 "$root/scripts/generate-icon.sh"
    touch "$root/Package.swift" "$root/Package.resolved"
    touch "$root/Sources/tracked.swift"
}

FIXTURE_REPO="$FIXTURE_ROOT/repo"
populate_fixture "$FIXTURE_REPO"
git -C "$FIXTURE_REPO" init -q
git -C "$FIXTURE_REPO" config user.name "AISM Test"
git -C "$FIXTURE_REPO" config user.email "aism-test@example.invalid"
git -C "$FIXTURE_REPO" add Sources Resources scripts config \
    Package.swift Package.resolved
git -C "$FIXTURE_REPO" commit -qm "fixture"

# The provenance-less twin: same content, no repository. This is what an
# exported tarball or a stripped copy of the sources looks like.
NOGIT_REPO="$FIXTURE_ROOT/nogit"
populate_fixture "$NOGIT_REPO"

# --- recording shims --------------------------------------------------------
# Every tool that could sign, notarize or build is replaced by a recorder that
# refuses to do anything. Anything the packaging script tries shows up in the
# log, so "no signing happened" is asserted, not assumed.
SHIM_BIN="$FIXTURE_ROOT/bin"
mkdir -p "$SHIM_BIN"
for TOOL in codesign security xcrun notarytool stapler spctl swift; do
    cat > "$SHIM_BIN/$TOOL" <<'SHIM'
#!/bin/bash
echo "$(basename "$0") $*" >> "$AISM_SHIM_LOG"
exit 97
SHIM
    chmod 755 "$SHIM_BIN/$TOOL"
done

RUN_INDEX=0
# Extra `NAME=value` assignments for the next run_package call. Section 6 uses
# it to hand the child a corrupted GIT_INDEX_FILE; every other run leaves it
# empty.
RUN_PACKAGE_ENV=()
run_package() {
    # run_package <log-file> <signing-identity> [fixture-root]; prints combined
    # output, returns the packaging script's exit status.
    local log="$1" identity="$2" root="${3:-$FIXTURE_REPO}" status=0
    RUN_INDEX=$((RUN_INDEX + 1))
    : > "$log"
    set +e
    # `env -u` and an explicit per-run dist directory: whatever the caller
    # exported cannot reach the script under test.
    # The `${...[@]+...}` form is required for an empty array under bash 3.2's
    # `set -u`, which is what /bin/bash on macOS is.
    env -u AISM_NOTARY_PROFILE \
        AISM_SHIM_LOG="$log" \
        PATH="$SHIM_BIN:$PATH" \
        AISM_DIST_DIR="$FIXTURE_ROOT/dist-$RUN_INDEX" \
        AISM_SIGNING_IDENTITY="$identity" \
        AISM_BUILD_ARCHES="arm64" \
        ${RUN_PACKAGE_ENV[@]+"${RUN_PACKAGE_ENV[@]}"} \
        "$root/scripts/package-app.sh" 2>&1
    status=$?
    set -e
    return $status
}

assert_no_signing_tool() {
    local log="$1" label="$2"
    if grep -nE '^(codesign|security|xcrun|notarytool|stapler|spctl) ' "$log"; then
        echo "$label: ein Signaturwerkzeug wurde aufgerufen." >&2
        exit 1
    fi
}

assert_rejected_before_any_tool() {
    # assert_rejected_before_any_tool <log> <status> <expected-message>
    # <output> <label>
    local log="$1" status="$2" message="$3" output="$4" label="$5"
    if [[ "$status" == "0" ]]; then
        echo "$label: der Lauf wurde akzeptiert." >&2
        echo "$output" >&2
        exit 1
    fi
    if ! grep -qF "$message" <<<"$output"; then
        echo "$label: Ablehnung ohne die dokumentierte Meldung:" >&2
        echo "$output" >&2
        exit 1
    fi
    if ! grep -qF "(verlangt: clean)" <<<"$output"; then
        echo "$label: Ablehnung nennt den geforderten Quellstand nicht:" >&2
        echo "$output" >&2
        exit 1
    fi
    if [[ -s "$log" ]]; then
        echo "$label: der abgelehnte Lauf hat trotzdem ein Werkzeug aufgerufen:" >&2
        cat "$log" >&2
        exit 1
    fi
}

# --- 1. clean tree: a Developer-ID run passes the source-state guard ---------
# Control case. Without it, a script that rejected every Developer-ID build for
# any reason would pass the rejection tests while proving nothing about
# provenance.
test "$("$REPOSITORY_ROOT/scripts/detect-source-state.sh" state "$FIXTURE_REPO")" = "clean"
CLEAN_LOG="$FIXTURE_ROOT/clean.log"
CLEAN_OUTPUT="$(run_package "$CLEAN_LOG" "$FAKE_IDENTITY" || true)"
if grep -qF "(verlangt: clean)" <<<"$CLEAN_OUTPUT"; then
    echo "Sauberer Quellstand wurde fälschlich abgelehnt." >&2
    echo "$CLEAN_OUTPUT" >&2
    exit 1
fi
if ! grep -qE '^swift build ' "$CLEAN_LOG"; then
    echo "Sauberer Developer-ID-Lauf erreichte den Build-Schritt nicht." >&2
    echo "$CLEAN_OUTPUT" >&2
    exit 1
fi
assert_no_signing_tool "$CLEAN_LOG" "Sauberer Lauf"

# --- 2. dirty tree: a Developer-ID run is rejected before anything runs ------
echo "// local change" >> "$FIXTURE_REPO/Sources/tracked.swift"
test "$("$REPOSITORY_ROOT/scripts/detect-source-state.sh" state "$FIXTURE_REPO")" = "dirty"

DIRTY_LOG="$FIXTURE_ROOT/dirty.log"
DIRTY_STATUS=0
DIRTY_OUTPUT="$(run_package "$DIRTY_LOG" "$FAKE_IDENTITY")" || DIRTY_STATUS=$?
assert_rejected_before_any_tool "$DIRTY_LOG" "$DIRTY_STATUS" "$REJECTION" \
    "$DIRTY_OUTPUT" "Veränderter Quellstand"

# --- 3. dirty tree, ad-hoc: warned about, not rejected ----------------------
ADHOC_LOG="$FIXTURE_ROOT/adhoc.log"
ADHOC_OUTPUT="$(run_package "$ADHOC_LOG" "-" || true)"
if ! grep -qF "$DIRTY_WARNING" <<<"$ADHOC_OUTPUT"; then
    echo "Ad-hoc-Lauf aus verändertem Quellstand warnt nicht:" >&2
    echo "$ADHOC_OUTPUT" >&2
    exit 1
fi
if grep -qF "$REJECTION" <<<"$ADHOC_OUTPUT"; then
    echo "Ad-hoc-Lauf wurde wie ein Developer-ID-Build abgelehnt." >&2
    exit 1
fi
if ! grep -qE '^swift build ' "$ADHOC_LOG"; then
    echo "Ad-hoc-Lauf aus verändertem Quellstand erreichte den Build nicht." >&2
    echo "$ADHOC_OUTPUT" >&2
    exit 1
fi
assert_no_signing_tool "$ADHOC_LOG" "Ad-hoc-Lauf"

# --- 4. unknown provenance: a Developer-ID run is rejected the same way ------
# The fixture must genuinely be outside any work tree, otherwise this case
# would silently degrade into a repetition of case 1.
test "$("$REPOSITORY_ROOT/scripts/detect-source-state.sh" state "$NOGIT_REPO")" = "unknown"

UNKNOWN_LOG="$FIXTURE_ROOT/unknown.log"
UNKNOWN_STATUS=0
UNKNOWN_OUTPUT="$(run_package "$UNKNOWN_LOG" "$FAKE_IDENTITY" "$NOGIT_REPO")" \
    || UNKNOWN_STATUS=$?
assert_rejected_before_any_tool "$UNKNOWN_LOG" "$UNKNOWN_STATUS" \
    "$UNKNOWN_REJECTION" "$UNKNOWN_OUTPUT" "Unbekannte Herkunft"

# --- 5. unknown provenance, ad-hoc: warned about, not rejected --------------
UNKNOWN_ADHOC_LOG="$FIXTURE_ROOT/unknown-adhoc.log"
UNKNOWN_ADHOC_OUTPUT="$(run_package "$UNKNOWN_ADHOC_LOG" "-" "$NOGIT_REPO" || true)"
if ! grep -qF "$UNKNOWN_WARNING" <<<"$UNKNOWN_ADHOC_OUTPUT"; then
    echo "Ad-hoc-Lauf ohne Git-Herkunft warnt nicht:" >&2
    echo "$UNKNOWN_ADHOC_OUTPUT" >&2
    exit 1
fi
if grep -qF "(verlangt: clean)" <<<"$UNKNOWN_ADHOC_OUTPUT"; then
    echo "Ad-hoc-Lauf ohne Git-Herkunft wurde abgelehnt." >&2
    exit 1
fi
if ! grep -qE '^swift build ' "$UNKNOWN_ADHOC_LOG"; then
    echo "Ad-hoc-Lauf ohne Git-Herkunft erreichte den Build nicht." >&2
    echo "$UNKNOWN_ADHOC_OUTPUT" >&2
    exit 1
fi
assert_no_signing_tool "$UNKNOWN_ADHOC_LOG" "Ad-hoc-Lauf ohne Git-Herkunft"

# --- 6. a FAILED git invocation is "unknown", never "clean" -----------------
# The gate's weakest point was not the guard in package-app.sh but the value it
# gates on. detect-source-state.sh asked `git status` and looked at its stdout
# only, so every failure mode of that call - a corrupted or misdirected index,
# an unreadable object store, a repository format git refuses - produced empty
# output and was reported as "clean": the STRONGEST provenance claim the script
# can make, handed out precisely when git could attest nothing.
#
# A corrupted GIT_INDEX_FILE is the cheapest way to reproduce that
# deterministically. It points at a throwaway file in this fixture, so this
# repository's own index is never involved, and `git rev-parse
# --is-inside-work-tree` still succeeds, which is what makes the case land in
# the state branch rather than in the "no work tree" branch of section 4.
BROKEN_REPO="$FIXTURE_ROOT/broken-index"
populate_fixture "$BROKEN_REPO"
git -C "$BROKEN_REPO" init -q
git -C "$BROKEN_REPO" config user.name "AISM Test"
git -C "$BROKEN_REPO" config user.email "aism-test@example.invalid"
git -C "$BROKEN_REPO" add Sources Resources scripts config \
    Package.swift Package.resolved
git -C "$BROKEN_REPO" commit -qm "fixture"

# Control: with its own intact index the very same checkout is "clean", so the
# difference below comes from the broken index and from nothing else.
test "$("$REPOSITORY_ROOT/scripts/detect-source-state.sh" state "$BROKEN_REPO")" = "clean"

BROKEN_INDEX="$FIXTURE_ROOT/broken.index"
printf 'this is not a git index file' > "$BROKEN_INDEX"

# The fixture only means something while git really refuses this index. If a
# future git tolerated it, the assertions below would pass vacuously.
if GIT_INDEX_FILE="$BROKEN_INDEX" git -C "$BROKEN_REPO" status --porcelain \
    -- Sources >/dev/null 2>&1; then
    echo "Fixture unbrauchbar: git status akzeptiert den kaputten Index." >&2
    exit 1
fi
if ! GIT_INDEX_FILE="$BROKEN_INDEX" git -C "$BROKEN_REPO" rev-parse \
    --is-inside-work-tree >/dev/null 2>&1; then
    echo "Fixture unbrauchbar: der kaputte Index verdeckt schon den Work-Tree." >&2
    exit 1
fi

BROKEN_STATE="$(
    GIT_INDEX_FILE="$BROKEN_INDEX" \
        "$REPOSITORY_ROOT/scripts/detect-source-state.sh" state "$BROKEN_REPO"
)"
if [[ "$BROKEN_STATE" == "clean" ]]; then
    echo "Ein fehlgeschlagener git-Aufruf wurde als 'clean' gemeldet." >&2
    echo "Der Dirty-Guard von package-app.sh fällt damit offen aus." >&2
    exit 1
fi
if [[ "$BROKEN_STATE" != "unknown" ]]; then
    echo "Unerwarteter Quellstand bei fehlgeschlagenem git-Aufruf: '$BROKEN_STATE'" >&2
    echo "Erwartet: 'unknown' (mindestens so streng wie 'dirty')." >&2
    exit 1
fi

# And the guard has to act on it: a Developer-ID run out of that tree is
# rejected with the unknown-provenance message, before any tool runs.
BROKEN_LOG="$FIXTURE_ROOT/broken-index.log"
BROKEN_STATUS=0
RUN_PACKAGE_ENV=("GIT_INDEX_FILE=$BROKEN_INDEX")
BROKEN_OUTPUT="$(run_package "$BROKEN_LOG" "$FAKE_IDENTITY" "$BROKEN_REPO")" \
    || BROKEN_STATUS=$?
RUN_PACKAGE_ENV=()
assert_rejected_before_any_tool "$BROKEN_LOG" "$BROKEN_STATUS" \
    "$UNKNOWN_REJECTION" "$BROKEN_OUTPUT" "Fehlgeschlagener git-Aufruf"


# --- 7. a verification run cannot reach the release path --------------------
# Sections 1-6 stop before anything is built. The two sections below run
# package-app.sh all the way to its manifest, because the two properties they
# prove only exist at the end of a run: what the manifest RECORDS about signing
# and what it records about the source content.
#
# The tools that would sign, notarize or compile are still never the real ones.
# swift, codesign and lipo are replaced by shims that record their arguments
# and answer with just enough for the script to continue; xcrun, notarytool,
# stapler and spctl keep the refusing recorders from above, so reaching the
# notarization branch is both visible in the log and fatal.
SUCCESS_BIN="$FIXTURE_ROOT/bin-success"
mkdir -p "$SUCCESS_BIN"

cat > "$SUCCESS_BIN/swift" <<'SHIM'
#!/bin/bash
# Stands in for `swift build -c release --arch <arch> [--arch <arch> ...]`
# and its `--show-bin-path` query. The products land in a directory that is
# neither the old native per-arch layout nor swiftbuild's
# `.build/out/Products/Release`, so package-app.sh only finds them if it asks
# the build system where they are instead of hard-coding a layout. The working
# directory is the fixture root, because the script under test cd's there
# before calling anything.
set -euo pipefail
echo "swift $*" >> "$AISM_SHIM_LOG"
BIN_DIR="$PWD/.build/shim-layout/products"
ARCH_COUNT=0
SHOW_BIN_PATH=0
PREVIOUS=""
for ARGUMENT in "$@"; do
    [[ "$PREVIOUS" == "--arch" ]] && ARCH_COUNT=$((ARCH_COUNT + 1))
    [[ "$ARGUMENT" == "--show-bin-path" ]] && SHOW_BIN_PATH=1
    PREVIOUS="$ARGUMENT"
done
[[ "$ARCH_COUNT" -gt 0 ]] || exit 1
if [[ "$SHOW_BIN_PATH" == 1 ]]; then
    echo "$BIN_DIR"
    exit 0
fi
mkdir -p "$BIN_DIR/AISessionMonitor_AppKitUI.bundle"
for BINARY in aism aism-relay; do
    printf '#!/bin/bash\necho %s\n' "$BINARY" > "$BIN_DIR/$BINARY"
    chmod 755 "$BIN_DIR/$BINARY"
done
SHIM

cat > "$SUCCESS_BIN/codesign" <<'SHIM'
#!/bin/bash
# Records every invocation verbatim - that record is what section 7 asserts on -
# and answers the designated-requirement query package-app.sh reads back.
set -euo pipefail
echo "codesign $*" >> "$AISM_SHIM_LOG"
case " $* " in
*" -d "*" -r- "*|*" -d -r- "*)
    echo 'designated => identifier "de.yannik.AISessionMonitor"'
    ;;
esac
SHIM

cat > "$SUCCESS_BIN/lipo" <<'SHIM'
#!/bin/bash
set -euo pipefail
echo "lipo $*" >> "$AISM_SHIM_LOG"
if [[ "${1:-}" == "-info" ]]; then
    # The architectures the shimmed multi-arch build "produced"; section 11
    # sets them to answer a universal build.
    echo "Architectures in the fat file: ${2:-} are: ${AISM_SHIM_LIPO_ARCHES:-arm64}"
    exit 0
fi
exit 1
SHIM

cat > "$SUCCESS_BIN/security" <<'SHIM'
#!/bin/bash
# No local signing identity in a fixture. Recorded, so an unexpected keychain
# lookup is visible rather than silent.
echo "security $*" >> "$AISM_SHIM_LOG"
exit 1
SHIM

chmod 755 "$SUCCESS_BIN"/*

run_full_package() {
    # run_full_package <log> <dist-directory> <fixture-root> [NAME=VALUE ...]
    # Runs the packaging script to completion against the shims. Tool
    # invocations land in <log>, the script's own output in <log>.stdout.
    local log="$1" dist="$2" root="$3" status=0
    shift 3
    : > "$log"
    set +e
    env -u AISM_VERIFICATION_RUN -u AISM_SIGNING_IDENTITY -u AISM_NOTARY_PROFILE \
        AISM_SHIM_LOG="$log" \
        PATH="$SUCCESS_BIN:$SHIM_BIN:$PATH" \
        AISM_DIST_DIR="$dist" \
        AISM_BUILD_ARCHES="arm64" \
        "$@" \
        "$root/scripts/package-app.sh" > "$log.stdout" 2>&1
    status=$?
    set -e
    return $status
}

manifest_field() {
    # manifest_field <manifest> <field>
    plutil -extract "$2" raw -o - "$1" 2>/dev/null
}

assert_no_notarization() {
    # assert_no_notarization <log> <dist-directory> <label>
    local log="$1" dist="$2" label="$3"
    if grep -nE '^(xcrun|notarytool|stapler|spctl) ' "$log"; then
        echo "$label: der Lauf hat den Notarisierungszweig betreten." >&2
        exit 1
    fi
    if [[ -e "$dist/notary-result.json" ]]; then
        echo "$label: der Lauf hat ein Notarisierungsergebnis erzeugt." >&2
        exit 1
    fi
}

# The fixture the two sections share: a committed checkout, so the run below
# starts from "clean" and the provenance guard is out of the way.
PACK_REPO="$FIXTURE_ROOT/packaging"
populate_fixture "$PACK_REPO"
git -C "$PACK_REPO" init -q
git -C "$PACK_REPO" config user.name "AISM Test"
git -C "$PACK_REPO" config user.email "aism-test@example.invalid"
git -C "$PACK_REPO" add Sources Resources scripts config \
    Package.swift Package.resolved
git -C "$PACK_REPO" commit -qm "fixture"
test "$("$REPOSITORY_ROOT/scripts/detect-source-state.sh" state "$PACK_REPO")" = "clean"

FAKE_NOTARY_PROFILE="aism-fixture-notary-profile"

# 7a. Control. Without the switch, an exported Developer-ID identity really is
# what the run signs with. Without this case, section 7b would pass on a script
# that could never produce anything but ad-hoc, and would prove nothing about
# the switch. No notary profile is exported here, so the notarization branch is
# not part of the control.
RELEASE_LOG="$FIXTURE_ROOT/release-control.log"
RELEASE_STATUS=0
run_full_package "$RELEASE_LOG" "$FIXTURE_ROOT/dist-release" "$PACK_REPO" \
    AISM_SIGNING_IDENTITY="$FAKE_IDENTITY" || RELEASE_STATUS=$?
if [[ "$RELEASE_STATUS" != "0" ]]; then
    echo "Der Kontrolllauf mit Developer-ID-Identität schlug fehl:" >&2
    cat "$RELEASE_LOG.stdout" >&2
    exit 1
fi
if ! grep -qF -- "-s $FAKE_IDENTITY" "$RELEASE_LOG"; then
    echo "Der Kontrolllauf hat nicht mit der exportierten Identität signiert:" >&2
    cat "$RELEASE_LOG" >&2
    exit 1
fi
RELEASE_MANIFEST="$FIXTURE_ROOT/dist-release/AISessionMonitor.build.json"
if [[ "$(manifest_field "$RELEASE_MANIFEST" signingMode)" != "developer-id" ]]; then
    echo "Der Kontrolllauf hat keinen Developer-ID-Modus protokolliert." >&2
    exit 1
fi

# 7b. The same environment, plus a notary profile, plus the switch. Both
# release inputs are set to non-empty values and neither may have any effect.
VERIFY_LOG="$FIXTURE_ROOT/verification-run.log"
VERIFY_DIST="$FIXTURE_ROOT/dist-verification"
VERIFY_STATUS=0
run_full_package "$VERIFY_LOG" "$VERIFY_DIST" "$PACK_REPO" \
    AISM_VERIFICATION_RUN="1" \
    AISM_SIGNING_IDENTITY="$FAKE_IDENTITY" \
    AISM_NOTARY_PROFILE="$FAKE_NOTARY_PROFILE" || VERIFY_STATUS=$?
if [[ "$VERIFY_STATUS" != "0" ]]; then
    echo "Der Verifikationslauf mit gesetzten Release-Zugangsdaten schlug fehl:" >&2
    cat "$VERIFY_LOG.stdout" >&2
    exit 1
fi
VERIFY_MANIFEST="$VERIFY_DIST/AISessionMonitor.build.json"
VERIFY_SIGNING_MODE="$(manifest_field "$VERIFY_MANIFEST" signingMode)"
if [[ "$VERIFY_SIGNING_MODE" != "adhoc" ]]; then
    echo "Der Verifikationslauf protokollierte '$VERIFY_SIGNING_MODE' statt 'adhoc'." >&2
    exit 1
fi
if grep -qF -- "-s $FAKE_IDENTITY" "$VERIFY_LOG"; then
    echo "Der Verifikationslauf hat die exportierte Identität doch benutzt:" >&2
    cat "$VERIFY_LOG" >&2
    exit 1
fi
# Inside-out: the relay helper, the resource bundle, then the app. Three
# invocations, each ad-hoc with hardened runtime.
if [[ "$(grep -c -- '^codesign --force -s - --options runtime ' "$VERIFY_LOG")" != "3" ]]; then
    echo "Der Verifikationslauf hat nicht Relay, Resource-Bundle und App ad-hoc signiert:" >&2
    cat "$VERIFY_LOG" >&2
    exit 1
fi
if grep -qF "$FAKE_NOTARY_PROFILE" "$VERIFY_LOG"; then
    echo "Das Notarisierungsprofil erreichte ein Werkzeug:" >&2
    cat "$VERIFY_LOG" >&2
    exit 1
fi
assert_no_notarization "$VERIFY_LOG" "$VERIFY_DIST" "Verifikationslauf"
if ! grep -qF "Verifikationslauf: Release-Zugangsdaten aus der Umgebung werden ignoriert." \
    "$VERIFY_LOG.stdout"; then
    echo "Der Verifikationslauf hat das Ignorieren der Zugangsdaten nicht gemeldet:" >&2
    cat "$VERIFY_LOG.stdout" >&2
    exit 1
fi
echo "OK: ein Verifikationslauf signiert ad-hoc und erreicht die Notarisierung"
echo "OK: nicht, obwohl Identität und Notarisierungsprofil gesetzt sind; ohne"
echo "OK: den Schalter hätte dieselbe Umgebung mit der Identität signiert."

# --- 8. two dirty trees on the same commit are distinguishable ---------------
# Version, build, channel, revision and the coarse "dirty" are byte-identical
# for every build of the same commit, so they cannot tell an artifact of the
# current working tree apart from one packaged an hour and several edits ago.
# The manifest's sourceFingerprint is the content hash that closes that gap:
# the same value scripts/package-fingerprint.sh computes over the tracked
# package paths. Here the same commit is packaged twice with a package-relevant
# edit in between, and only the fingerprint may separate the two manifests.
echo "// first uncommitted change" >> "$PACK_REPO/Sources/tracked.swift"
test "$("$REPOSITORY_ROOT/scripts/detect-source-state.sh" state "$PACK_REPO")" = "dirty"
FIRST_FINGERPRINT="$("$PACK_REPO/scripts/package-fingerprint.sh")"

FIRST_LOG="$FIXTURE_ROOT/dirty-first.log"
FIRST_DIST="$FIXTURE_ROOT/dist-dirty-first"
FIRST_STATUS=0
run_full_package "$FIRST_LOG" "$FIRST_DIST" "$PACK_REPO" \
    AISM_VERIFICATION_RUN="1" \
    AISM_SIGNING_IDENTITY="$FAKE_IDENTITY" \
    AISM_NOTARY_PROFILE="$FAKE_NOTARY_PROFILE" || FIRST_STATUS=$?
if [[ "$FIRST_STATUS" != "0" ]]; then
    echo "Der erste Lauf aus dem veränderten Fixture schlug fehl:" >&2
    cat "$FIRST_LOG.stdout" >&2
    exit 1
fi
assert_no_notarization "$FIRST_LOG" "$FIRST_DIST" "Erster Lauf"

# The second edit keeps the commit, the branch and the coarse state identical.
# Only the CONTENT of a tracked package file differs.
echo "// second uncommitted change" >> "$PACK_REPO/Sources/tracked.swift"
test "$("$REPOSITORY_ROOT/scripts/detect-source-state.sh" state "$PACK_REPO")" = "dirty"
SECOND_FINGERPRINT="$("$PACK_REPO/scripts/package-fingerprint.sh")"

SECOND_LOG="$FIXTURE_ROOT/dirty-second.log"
SECOND_DIST="$FIXTURE_ROOT/dist-dirty-second"
SECOND_STATUS=0
run_full_package "$SECOND_LOG" "$SECOND_DIST" "$PACK_REPO" \
    AISM_VERIFICATION_RUN="1" \
    AISM_SIGNING_IDENTITY="$FAKE_IDENTITY" \
    AISM_NOTARY_PROFILE="$FAKE_NOTARY_PROFILE" || SECOND_STATUS=$?
if [[ "$SECOND_STATUS" != "0" ]]; then
    echo "Der zweite Lauf aus dem veränderten Fixture schlug fehl:" >&2
    cat "$SECOND_LOG.stdout" >&2
    exit 1
fi
assert_no_notarization "$SECOND_LOG" "$SECOND_DIST" "Zweiter Lauf"

FIRST_MANIFEST="$FIRST_DIST/AISessionMonitor.build.json"
SECOND_MANIFEST="$SECOND_DIST/AISessionMonitor.build.json"

# The two runs have to be indistinguishable everywhere the fingerprint is not,
# otherwise a differing fingerprint would prove nothing about content.
for FIELD in version build releaseChannel sourceRevision sourceState signingMode; do
    FIRST_VALUE="$(manifest_field "$FIRST_MANIFEST" "$FIELD")"
    SECOND_VALUE="$(manifest_field "$SECOND_MANIFEST" "$FIELD")"
    if [[ -z "$FIRST_VALUE" || "$FIRST_VALUE" != "$SECOND_VALUE" ]]; then
        echo "Feld $FIELD unterscheidet die beiden Läufe bereits:" >&2
        echo "'$FIRST_VALUE' vs '$SECOND_VALUE'" >&2
        exit 1
    fi
done
if [[ "$(manifest_field "$FIRST_MANIFEST" sourceState)" != "dirty" ]]; then
    echo "Die Läufe sind nicht als 'dirty' protokolliert." >&2
    exit 1
fi
if [[ "$(manifest_field "$FIRST_MANIFEST" signingMode)" != "adhoc" ]]; then
    echo "Ein Lauf mit gesetzten Zugangsdaten wurde nicht ad-hoc signiert." >&2
    exit 1
fi

FIRST_MANIFEST_FINGERPRINT="$(manifest_field "$FIRST_MANIFEST" sourceFingerprint)"
SECOND_MANIFEST_FINGERPRINT="$(manifest_field "$SECOND_MANIFEST" sourceFingerprint)"
for VALUE in "$FIRST_MANIFEST_FINGERPRINT" "$SECOND_MANIFEST_FINGERPRINT"; do
    if [[ ! "$VALUE" =~ ^[0-9a-f]{64}$ ]]; then
        echo "Das Manifest trägt keinen SHA-256 als sourceFingerprint: '$VALUE'" >&2
        exit 1
    fi
done
# Recorded, not merely different: each manifest carries the fingerprint of the
# tree it was packaged from, computed independently before the run.
if [[ "$FIRST_MANIFEST_FINGERPRINT" != "$FIRST_FINGERPRINT" ]]; then
    echo "Der erste Lauf hat einen fremden Fingerprint protokolliert." >&2
    exit 1
fi
if [[ "$SECOND_MANIFEST_FINGERPRINT" != "$SECOND_FINGERPRINT" ]]; then
    echo "Der zweite Lauf hat einen fremden Fingerprint protokolliert." >&2
    exit 1
fi
if [[ "$FIRST_MANIFEST_FINGERPRINT" == "$SECOND_MANIFEST_FINGERPRINT" ]]; then
    echo "Zwei verschiedene schmutzige Bäume auf demselben Commit haben" >&2
    echo "denselben sourceFingerprint. Ein veraltetes dist/ ist damit von" >&2
    echo "einem aktuellen nicht zu unterscheiden." >&2
    exit 1
fi
echo "OK: derselbe Commit, zweimal paketiert mit einer paket-relevanten"
echo "OK: Änderung dazwischen, ergibt zwei Manifeste, die sich ausschließlich"
echo "OK: im sourceFingerprint unterscheiden."

# --- 9. "clean" without a computable fingerprint is refused ------------------
# The two provenance signals can contradict each other, and the contradiction
# points the dangerous way: sourceState says "clean" - the strongest claim this
# pipeline can make - while sourceFingerprint says the content behind that
# claim could not be read at all. package-app.sh used to write both into the
# manifest and carry on, so a recipient would get an artifact advertised as a
# committed, trustworthy build with nothing to pin its contents to, and the
# freshness comparison in scripts/test-verify-installed-build.sh would compare
# a real hash against the literal "unknown".
FINGERPRINT_REPO="$FIXTURE_ROOT/no-fingerprint"
populate_fixture "$FINGERPRINT_REPO"
git -C "$FINGERPRINT_REPO" init -q
git -C "$FINGERPRINT_REPO" config user.name "AISM Test"
git -C "$FINGERPRINT_REPO" config user.email "aism-test@example.invalid"
git -C "$FINGERPRINT_REPO" add Sources Resources scripts config \
    Package.swift Package.resolved
git -C "$FINGERPRINT_REPO" commit -qm "fixture"

FINGERPRINT_REJECTION="Quellstand 'clean', aber der Inhalts-Fingerprint ist nicht bestimmbar."

# Control: with a working fingerprint script the very same clean checkout is
# packaged, so the rejection below comes from the missing fingerprint and from
# nothing else.
FINGERPRINT_CONTROL_LOG="$FIXTURE_ROOT/fingerprint-control.log"
FINGERPRINT_CONTROL_OUTPUT="$(run_package "$FINGERPRINT_CONTROL_LOG" "-" "$FINGERPRINT_REPO" || true)"
if grep -qF "$FINGERPRINT_REJECTION" <<<"$FINGERPRINT_CONTROL_OUTPUT"; then
    echo "Der Kontrolllauf mit funktionierendem Fingerprint wurde abgelehnt:" >&2
    echo "$FINGERPRINT_CONTROL_OUTPUT" >&2
    exit 1
fi
if ! grep -qE '^swift build ' "$FINGERPRINT_CONTROL_LOG"; then
    echo "Der Kontrolllauf erreichte den Build-Schritt nicht:" >&2
    echo "$FINGERPRINT_CONTROL_OUTPUT" >&2
    exit 1
fi

# Now the same checkout, committed again with a fingerprint script that fails.
# The commit keeps the tree "clean": that is exactly the combination under test.
cat > "$FINGERPRINT_REPO/scripts/package-fingerprint.sh" <<'BROKEN'
#!/bin/bash
echo "package-fingerprint.sh: fixture failure" >&2
exit 1
BROKEN
chmod 755 "$FINGERPRINT_REPO/scripts/package-fingerprint.sh"
git -C "$FINGERPRINT_REPO" add scripts/package-fingerprint.sh
git -C "$FINGERPRINT_REPO" commit -qm "fixture: broken fingerprint"
test "$("$REPOSITORY_ROOT/scripts/detect-source-state.sh" state "$FINGERPRINT_REPO")" = "clean"

FINGERPRINT_LOG="$FIXTURE_ROOT/no-fingerprint.log"
FINGERPRINT_STATUS=0
FINGERPRINT_OUTPUT="$(run_package "$FINGERPRINT_LOG" "-" "$FINGERPRINT_REPO")" \
    || FINGERPRINT_STATUS=$?
if [[ "$FINGERPRINT_STATUS" == "0" ]]; then
    echo "Ein sauberer Baum ohne bestimmbaren Fingerprint wurde paketiert:" >&2
    echo "$FINGERPRINT_OUTPUT" >&2
    exit 1
fi
if ! grep -qF "$FINGERPRINT_REJECTION" <<<"$FINGERPRINT_OUTPUT"; then
    echo "Die Ablehnung nennt den fehlenden Fingerprint nicht:" >&2
    echo "$FINGERPRINT_OUTPUT" >&2
    exit 1
fi
if [[ -s "$FINGERPRINT_LOG" ]]; then
    echo "Der abgelehnte Lauf hat trotzdem ein Werkzeug aufgerufen:" >&2
    cat "$FINGERPRINT_LOG" >&2
    exit 1
fi
echo "OK: ein als 'clean' gemeldeter Quellstand ohne bestimmbaren Inhalts-"
echo "OK: Fingerprint wird abgelehnt, bevor irgendein Werkzeug läuft."

# --- 10. `revision` prints one revision or "unknown", nothing in between -----
# The state mode above is only half of what package-app.sh reads out of this
# script. The revision mode had the same class of defect, and it fired for real:
# on a repository whose HEAD does not resolve (a checkout with no commit yet),
# `git rev-parse HEAD` writes the unresolved argument - the literal text "HEAD" -
# to stdout and THEN exits non-zero, so the `|| echo "unknown"` fallback appended
# a SECOND line. The caller received "HEAD\nunknown".
#
# Both halves are harmful in the direction this project cares about. "HEAD" is
# not a revision but reads like one, so a manifest would have advertised a
# provenance nothing can attest instead of admitting it does not know. And the
# embedded newline aborted packaging outright: package-app.sh substitutes the
# value into Info.plist with sed, which refuses a newline inside a replacement.
#
# The fixture is the cheapest reproduction: an initialised repository with a
# staged tree and no commit, which keeps `rev-parse --is-inside-work-tree`
# succeeding so the case lands in the revision branch and not in the "no work
# tree" branch of section 4.
REVISION_REPO="$FIXTURE_ROOT/no-commit"
populate_fixture "$REVISION_REPO"
git -C "$REVISION_REPO" init -q
git -C "$REVISION_REPO" config user.name "AISM Test"
git -C "$REVISION_REPO" config user.email "aism-test@example.invalid"
git -C "$REVISION_REPO" add Sources Resources scripts config \
    Package.swift Package.resolved

# The fixture only means something while git really behaves this way. If a
# future git stopped echoing the argument, the assertions would pass vacuously.
if git -C "$REVISION_REPO" rev-parse HEAD >/dev/null 2>&1; then
    echo "Fixture unbrauchbar: HEAD löst im Repository ohne Commit auf." >&2
    exit 1
fi
if ! git -C "$REVISION_REPO" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    echo "Fixture unbrauchbar: der Work-Tree wird schon nicht erkannt." >&2
    exit 1
fi

NO_COMMIT_REVISION="$(
    "$REPOSITORY_ROOT/scripts/detect-source-state.sh" revision "$REVISION_REPO"
)"
if [[ "$NO_COMMIT_REVISION" != "unknown" ]]; then
    echo "Eine nicht auflösbare Revision wurde nicht als 'unknown' gemeldet," >&2
    echo "sondern als '$NO_COMMIT_REVISION'." >&2
    exit 1
fi
NO_COMMIT_LINES="$(
    "$REPOSITORY_ROOT/scripts/detect-source-state.sh" revision "$REVISION_REPO" |
        wc -l | tr -d ' '
)"
if [[ "$NO_COMMIT_LINES" != "1" ]]; then
    echo "Der Revisionsmodus gab $NO_COMMIT_LINES Zeilen aus statt genau einer." >&2
    exit 1
fi

# The control: a repository WITH a commit answers with that commit, so the
# "unknown" above comes from the unresolvable HEAD and not from a mode that can
# only ever say "unknown".
CONTROL_REVISION="$(
    "$REPOSITORY_ROOT/scripts/detect-source-state.sh" revision "$PACK_REPO"
)"
if [[ ! "$CONTROL_REVISION" =~ ^[0-9a-f]{40}$ ]]; then
    echo "Der Kontrolllauf lieferte keine 40-stellige Revision: '$CONTROL_REVISION'" >&2
    exit 1
fi
if [[ "$CONTROL_REVISION" != "$(git -C "$PACK_REPO" rev-parse HEAD)" ]]; then
    echo "Der Kontrolllauf lieferte nicht die Revision des Fixtures." >&2
    exit 1
fi

# And packaging out of that tree has to survive it end to end: the value lands
# in Info.plist through sed, which is where the two-line value aborted the run.
REVISION_LOG="$FIXTURE_ROOT/no-commit-package.log"
REVISION_STATUS=0
run_full_package "$REVISION_LOG" "$FIXTURE_ROOT/dist-no-commit" "$REVISION_REPO" \
    AISM_SIGNING_IDENTITY="-" || REVISION_STATUS=$?
if [[ "$REVISION_STATUS" != "0" ]]; then
    echo "Das Paketieren aus einem Checkout ohne Commit schlug fehl:" >&2
    cat "$REVISION_LOG.stdout" >&2
    exit 1
fi
PACKAGED_REVISION="$(
    manifest_field "$FIXTURE_ROOT/dist-no-commit/AISessionMonitor.build.json" \
        sourceRevision
)"
if [[ "$PACKAGED_REVISION" != "unknown" ]]; then
    echo "Das Manifest behauptet die Revision '$PACKAGED_REVISION'," >&2
    echo "obwohl der Baum keine auflösbare Revision hat." >&2
    exit 1
fi
assert_no_notarization "$REVISION_LOG" "$FIXTURE_ROOT/dist-no-commit" \
    "Lauf ohne Commit"
echo "OK: eine nicht auflösbare Revision wird als einzeiliges 'unknown'"
echo "OK: gemeldet, nie als Git-Echo und nie zweizeilig; ein Paketierlauf"
echo "OK: aus so einem Baum läuft durch und schreibt 'unknown' ins Manifest."

# --- 11. products come from the build system, not from a hard-coded layout -
# Swift 6.4's default swiftbuild puts every architecture's products into one
# `.build/out/Products/Release`, the native build system used per-arch
# directories. A script that hard-codes either layout breaks on the other, and
# a per-arch build loop over a shared output directory silently overwrites one
# slice with the next. Static half: no executable line of package-app.sh may
# name a `.build/` path again. Dynamic half: a universal run builds with ONE
# swift invocation carrying every --arch, asks it for --show-bin-path, and
# assembles the bundle from the directory that answer names (the shim's layout
# matches neither real one), without stitching slices together via lipo.
HARDCODED_LAYOUT="$(
    grep -nE '\.build/|-apple-macosx' "$REPOSITORY_ROOT/scripts/package-app.sh" \
        | grep -vE '^[0-9]+:[[:space:]]*#' || true
)"
if [[ -n "$HARDCODED_LAYOUT" ]]; then
    echo "package-app.sh verdrahtet wieder ein SwiftPM-Ausgabelayout:" >&2
    echo "$HARDCODED_LAYOUT" >&2
    echo "Produkte müssen aus 'swift build --show-bin-path' kommen." >&2
    exit 1
fi

UNIVERSAL_REPO="$FIXTURE_ROOT/universal"
populate_fixture "$UNIVERSAL_REPO"
UNIVERSAL_LOG="$FIXTURE_ROOT/universal.log"
UNIVERSAL_STATUS=0
run_full_package "$UNIVERSAL_LOG" "$FIXTURE_ROOT/dist-universal" "$UNIVERSAL_REPO" \
    AISM_SIGNING_IDENTITY="-" AISM_BUILD_ARCHES="arm64 x86_64" \
    AISM_SHIM_LIPO_ARCHES="x86_64 arm64" || UNIVERSAL_STATUS=$?
if [[ "$UNIVERSAL_STATUS" != "0" ]]; then
    echo "Universeller Paketierlauf gegen ein unbekanntes Ausgabelayout schlug fehl:" >&2
    cat "$UNIVERSAL_LOG.stdout" >&2
    exit 1
fi
BUILD_CALLS="$(grep -E '^swift build ' "$UNIVERSAL_LOG" | grep -v -- '--show-bin-path' || true)"
if [[ "$BUILD_CALLS" != "swift build -c release --arch arm64 --arch x86_64" ]]; then
    echo "Erwartet genau einen Build-Aufruf mit beiden Architekturen, gesehen:" >&2
    echo "$BUILD_CALLS" >&2
    exit 1
fi
if ! grep -qE '^swift build .*--arch arm64 --arch x86_64 --show-bin-path$' "$UNIVERSAL_LOG"; then
    echo "package-app.sh hat das Produktverzeichnis nicht per --show-bin-path" >&2
    echo "für dieselbe Architekturauswahl erfragt." >&2
    exit 1
fi
if grep -qE '^lipo -create' "$UNIVERSAL_LOG"; then
    echo "package-app.sh fügt Slices per lipo -create zusammen, obwohl der" >&2
    echo "Mehrarchitektur-Build bereits universelle Produkte liefert." >&2
    exit 1
fi
UNIVERSAL_APP="$FIXTURE_ROOT/dist-universal/AISessionMonitor.app"
for PRODUCT in MacOS/AISessionMonitor MacOS/aism-relay \
    Resources/AISessionMonitor_AppKitUI.bundle; do
    if [[ ! -e "$UNIVERSAL_APP/Contents/$PRODUCT" ]]; then
        echo "Im Bundle fehlt $PRODUCT aus dem gemeldeten Produktverzeichnis." >&2
        exit 1
    fi
done
assert_no_notarization "$UNIVERSAL_LOG" "$FIXTURE_ROOT/dist-universal" \
    "Universeller Lauf"
echo "OK: ein universeller Lauf baut mit einem swift-Aufruf für alle"
echo "OK: Architekturen und übernimmt Produkte und Resource-Bundle aus dem"
echo "OK: per --show-bin-path gemeldeten Verzeichnis; kein festes Layout."

# Without lipo -create, the per-arch `lipo -info` check is the only guard
# against a product directory that holds a thin slice although a universal
# build was requested. A run whose products report arm64 only must fail there.
THIN_LOG="$FIXTURE_ROOT/thin-universal.log"
THIN_STATUS=0
run_full_package "$THIN_LOG" "$FIXTURE_ROOT/dist-thin" "$UNIVERSAL_REPO" \
    AISM_SIGNING_IDENTITY="-" AISM_BUILD_ARCHES="arm64 x86_64" \
    AISM_SHIM_LIPO_ARCHES="arm64" || THIN_STATUS=$?
if [[ "$THIN_STATUS" == "0" ]]; then
    echo "Ein universeller Lauf mit nur einem arm64-Slice wurde akzeptiert." >&2
    exit 1
fi
if ! grep -q "Architektur x86_64 fehlt in " "$THIN_LOG.stdout"; then
    echo "Der Lauf mit fehlendem x86_64-Slice scheiterte, aber nicht an der" >&2
    echo "lipo-info-Prüfung:" >&2
    cat "$THIN_LOG.stdout" >&2
    exit 1
fi
assert_no_notarization "$THIN_LOG" "$FIXTURE_ROOT/dist-thin" \
    "Lauf mit fehlendem Slice"
echo "OK: fehlt einem universellen Lauf ein Slice, bricht die lipo-info-"
echo "OK: Prüfung mit 'Architektur x86_64 fehlt in ...' ab."

echo "OK: Developer-ID-Build wird bei verändertem UND bei unbekanntem"
echo "OK: Paketquellstand abgelehnt, auch wenn 'unbekannt' aus einem"
echo "OK: fehlgeschlagenen git-Aufruf stammt; Ad-hoc bleibt mit Warnung"
echo "OK: erlaubt, kein Signaturwerkzeug lief."
