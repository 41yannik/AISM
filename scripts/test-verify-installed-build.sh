#!/bin/bash
# Self-test for scripts/verify-installed-build.sh. The verifier is the only
# thing a recipient of the download has: if it prints OK for a manifest that
# no longer describes the bundle, it is worse than no check at all, because it
# manufactures confidence. This plants tampering in exactly the three fields
# that used to be written but never read (signingMode, designatedRequirement,
# architectures) and proves each one is fatal. The architectures field is
# additionally tampered with in SHAPE, not only in value: the verifier used to
# flatten it to text, so a merged element and a bare scalar string both passed
# as if they had been the genuine two-element array.
#
# Same fixture pattern as scripts/test-layer-separation.sh and
# scripts/test-package-app-dirty-guard.sh: everything happens in a temporary
# directory outside the repository, so the real dist/ artifact is never
# touched and an interrupted run leaves nothing behind. The fixture directory
# is also not a git checkout, which is what the verifier's source-free promise
# requires.
#
# The last section additionally proves the same thing on a REAL packaged
# artifact, extracted from its own ZIP (see section 6). It is mandatory: it
# packages one itself by default and fails when asked to use dist/ without a
# current one, because a skipped proof looks exactly like a passed proof in a
# green log.
set -euo pipefail
cd "$(dirname "$0")/.."

# Section 6 packages a universal release build. The Command Line Tools ship no
# SwiftUI macro plugin, so with them active the x86_64 compile of the
# AppKitUI @State properties fails before the verifier is ever reached
# (2026-10-23). Switch to the installed Xcode under the same condition as
# .claude/test-command: only when the active toolchain has no XCTest.
developer_dir="${DEVELOPER_DIR:-$(xcode-select -p 2>/dev/null || true)}"
xcode_dir=/Applications/Xcode.app/Contents/Developer
if [[ ! -d "$developer_dir/Platforms/MacOSX.platform/Developer/Library/Frameworks/XCTest.framework" \
    && -d "$xcode_dir" ]]; then
    export DEVELOPER_DIR="$xcode_dir"
fi

REPOSITORY_ROOT="$(pwd -P)"
FIXTURE_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/aism-verify-build.XXXXXX")"
trap 'rm -rf "$FIXTURE_ROOT"' EXIT

FIXTURE="$FIXTURE_ROOT/download"
APP="$FIXTURE/AISessionMonitor.app"
MANIFEST="$FIXTURE/AISessionMonitor.build.json"
PRISTINE_MANIFEST="$FIXTURE_ROOT/pristine.build.json"
VERIFIER="$FIXTURE/verify-installed-build.sh"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

FIXTURE_VERSION="9.9.9"
FIXTURE_BUILD="42"
FIXTURE_CHANNEL="Fixture-Channel"
FIXTURE_REVISION="0000000000000000000000000000000000000000"
FIXTURE_STATE="clean"

# --- fixture bundle ---------------------------------------------------------
# Real Mach-O executables, because the architecture check reads the actual
# Mach-O header. Universal when the toolchain can produce it, so the fat-header
# path is the one under test; a thin fallback keeps the test runnable on a
# host without the x86_64 SDK.
build_executable() {
    # build_executable <output> <marker>; the marker makes the two binaries
    # differ, so a verifier that compared one hash twice would not pass.
    local output="$1" marker="$2" source="$FIXTURE_ROOT/main.c"
    printf 'int main(void){return %s;}\n' "$marker" > "$source"
    if ! cc -arch arm64 -arch x86_64 -o "$output" "$source" 2>/dev/null; then
        cc -o "$output" "$source"
    fi
}
build_executable "$APP/Contents/MacOS/AISessionMonitor" 0
build_executable "$APP/Contents/MacOS/aism-relay" 1

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>AISessionMonitor</string>
    <key>CFBundleIdentifier</key><string>de.yannik.AISessionMonitor.fixture</string>
    <key>CFBundleExecutable</key><string>AISessionMonitor</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$FIXTURE_VERSION</string>
    <key>CFBundleVersion</key><string>$FIXTURE_BUILD</string>
    <key>AISMReleaseChannel</key><string>$FIXTURE_CHANNEL</string>
    <key>AISMSourceRevision</key><string>$FIXTURE_REVISION</string>
    <key>AISMSourceState</key><string>$FIXTURE_STATE</string>
</dict>
</plist>
PLIST
plutil -lint "$APP/Contents/Info.plist" >/dev/null

# Ad-hoc, exactly like package-app.sh's CI path: relay first, bundle last.
codesign --force -s - --options runtime "$APP/Contents/MacOS/aism-relay"
codesign --force -s - --options runtime "$APP"
ditto -c -k --keepParent "$APP" "$FIXTURE/AISessionMonitor.zip"

# --- fixture manifest -------------------------------------------------------
# The architectures are read with `lipo`, while the verifier reads them with
# `file`. Deriving the expected value from the tool under test would let a
# broken parser agree with itself; two independent tools cannot.
FIXTURE_ARCHITECTURES="$(lipo -archs "$APP/Contents/MacOS/AISessionMonitor")"
DESIGNATED_REQUIREMENT="$(
    codesign -d -r- "$APP" 2>&1 |
        sed -n 's/^#\{0,1\}[[:space:]]*designated => //p'
)"
if [[ -z "$FIXTURE_ARCHITECTURES" || -z "$DESIGNATED_REQUIREMENT" ]]; then
    echo "Fixture unbrauchbar: Architekturen oder Designated Requirement leer." >&2
    exit 1
fi

MANIFEST_PLIST="$FIXTURE_ROOT/build.plist"
plutil -create xml1 - > "$MANIFEST_PLIST"
plutil -insert version -string "$FIXTURE_VERSION" "$MANIFEST_PLIST"
plutil -insert build -string "$FIXTURE_BUILD" "$MANIFEST_PLIST"
plutil -insert releaseChannel -string "$FIXTURE_CHANNEL" "$MANIFEST_PLIST"
plutil -insert sourceRevision -string "$FIXTURE_REVISION" "$MANIFEST_PLIST"
plutil -insert sourceState -string "$FIXTURE_STATE" "$MANIFEST_PLIST"
plutil -insert signingMode -string "adhoc" "$MANIFEST_PLIST"
plutil -insert architectures -array "$MANIFEST_PLIST"
ARCH_INDEX=0
for ARCH in $FIXTURE_ARCHITECTURES; do
    plutil -insert "architectures.$ARCH_INDEX" -string "$ARCH" "$MANIFEST_PLIST"
    ARCH_INDEX=$((ARCH_INDEX + 1))
done
plutil -insert executableSHA256 \
    -string "$(shasum -a 256 "$APP/Contents/MacOS/AISessionMonitor" | awk '{print $1}')" \
    "$MANIFEST_PLIST"
plutil -insert relayExecutableSHA256 \
    -string "$(shasum -a 256 "$APP/Contents/MacOS/aism-relay" | awk '{print $1}')" \
    "$MANIFEST_PLIST"
plutil -insert zipSHA256 \
    -string "$(shasum -a 256 "$FIXTURE/AISessionMonitor.zip" | awk '{print $1}')" \
    "$MANIFEST_PLIST"
plutil -insert designatedRequirement -string "$DESIGNATED_REQUIREMENT" "$MANIFEST_PLIST"
plutil -convert json -o "$PRISTINE_MANIFEST" "$MANIFEST_PLIST"

cp "$REPOSITORY_ROOT/scripts/verify-installed-build.sh" "$VERIFIER"
chmod 755 "$VERIFIER"

# --- helpers ----------------------------------------------------------------
VERIFIER_OUTPUT=""
restore_manifest() {
    cp "$PRISTINE_MANIFEST" "$MANIFEST"
}

run_standalone() {
    # The recipient's invocation: cd into the unpacked directory, no arguments,
    # no repository anywhere above it.
    local status=0
    set +e
    VERIFIER_OUTPUT="$(cd "$FIXTURE" && ./verify-installed-build.sh 2>&1)"
    status=$?
    set -e
    return $status
}

expect_pass() {
    # expect_pass <label>
    local label="$1"
    if ! run_standalone; then
        echo "$label: die Prüfung schlug fehl, obwohl sie bestehen muss:" >&2
        echo "$VERIFIER_OUTPUT" >&2
        exit 1
    fi
    if ! grep -q '^OK: ' <<<"$VERIFIER_OUTPUT"; then
        echo "$label: die Prüfung meldete keinen Erfolg:" >&2
        echo "$VERIFIER_OUTPUT" >&2
        exit 1
    fi
}

expect_fail() {
    # expect_fail <label> <expected message fragment>
    local label="$1" fragment="$2" status=0
    run_standalone || status=$?
    if [[ "$status" == "0" ]]; then
        echo "$label: manipuliertes Manifest wurde akzeptiert." >&2
        echo "$VERIFIER_OUTPUT" >&2
        exit 1
    fi
    if grep -q '^OK: ' <<<"$VERIFIER_OUTPUT"; then
        echo "$label: die Prüfung meldete trotz Fehlschlags Erfolg." >&2
        echo "$VERIFIER_OUTPUT" >&2
        exit 1
    fi
    if ! grep -qF "$fragment" <<<"$VERIFIER_OUTPUT"; then
        echo "$label: Fehlschlag ohne die erwartete Meldung '$fragment':" >&2
        echo "$VERIFIER_OUTPUT" >&2
        exit 1
    fi
    restore_manifest
    expect_pass "$label (Wiederherstellung)"
}

# --- 0. the fixture really is a checkout-free download directory -------------
# The verifier's promise is that it needs nothing but the download. A fixture
# that accidentally sat inside a git working tree, or that still had the
# repository next to it, could hide a dependency on either one. Assert the
# absence instead of trusting mktemp's location.
if git -C "$FIXTURE" rev-parse --show-toplevel >/dev/null 2>&1; then
    echo "Fixture liegt in einem Git-Working-Tree: $FIXTURE" >&2
    echo "Die argumentlose Prüfung wäre damit nicht quellcode-frei nachgewiesen." >&2
    exit 1
fi
case "$FIXTURE/" in
"$REPOSITORY_ROOT"/*)
    echo "Fixture liegt innerhalb des Repositories: $FIXTURE" >&2
    exit 1
    ;;
esac
UNEXPECTED_FIXTURE_ENTRIES="$(
    cd "$FIXTURE" && ls -A |
        grep -vxE 'AISessionMonitor\.app|AISessionMonitor\.build\.json|AISessionMonitor\.zip|verify-installed-build\.sh' || true
)"
if [[ -n "$UNEXPECTED_FIXTURE_ENTRIES" ]]; then
    echo "Das Fixture-Verzeichnis enthält mehr als den Download:" >&2
    echo "$UNEXPECTED_FIXTURE_ENTRIES" >&2
    exit 1
fi
echo "OK: das Prüfverzeichnis enthält nur den Download und ist kein Git-Checkout."

# --- 1. the untouched artifact passes ---------------------------------------
# Control case. Without it, a verifier that rejected everything would pass all
# the tampering tests below while proving nothing.
restore_manifest
expect_pass "Unverändertes Artefakt"
echo "OK: unverändertes Bundle und Manifest bestehen die argumentlose Prüfung."

# The explicit two-argument form has to keep working the same way, since that
# is what the repository's own scripts and docs use.
"$VERIFIER" "$APP" "$MANIFEST" >/dev/null
echo "OK: die Zwei-Argument-Form prüft dasselbe Artefakt weiterhin."

# --- 2. tampered architectures ----------------------------------------------
plutil -replace architectures -json '["ppc"]' "$MANIFEST"
expect_fail "Manipulierte Architekturen" "Architekturen"

# A dropped slice is tampering too: a manifest claiming a universal build for a
# single-architecture bundle overstates what the download runs on.
plutil -replace architectures -json '["arm64"]' "$MANIFEST"
if [[ "$FIXTURE_ARCHITECTURES" == *" "* ]]; then
    expect_fail "Fehlende Architektur" "Architekturen"
else
    restore_manifest
fi
echo "OK: ein abweichendes architectures-Feld lässt die Prüfung scheitern."

# --- 2b. type confusion in the architectures field ---------------------------
# The verifier used to flatten the field to text before comparing
# (`tr -d '[]"' | tr ',' '\n'`), which destroyed the very boundaries the claim
# is made of: a genuine ["arm64","x86_64"], a single merged element
# ["arm64 x86_64"] and a bare scalar "arm64 x86_64" all normalised to the
# identical string. The merged form therefore passed against a universal
# bundle while claiming ONE fused architecture name. These cases pin the
# structure, so text that merely happens to flatten the same way is refused.
#
# The forged value has to be built from the fixture's OWN architectures. A
# hardcoded ["arm64 x86_64"] proved nothing on a single-slice host: it differs
# from that fixture's genuine value as TEXT as well, so the old flattening
# parser rejected it for the same reason the fixed one does, and the case could
# no longer tell them apart. Fusing the fixture's actual slices keeps the
# flattened text identical to the genuine one, so only the structure differs.
fused_architectures_json() {
    # fused_architectures_json <separator> <architecture>...
    # One array with ONE element carrying every given architecture, each
    # prefixed by the separator. The leading separator is what keeps the case
    # meaningful on a single-slice host, where there is no second slice to fuse
    # with: " arm64" still flattens to the genuine "arm64" and still is not a
    # single clean architecture token.
    local separator="$1" fused="" architecture
    shift
    for architecture in "$@"; do
        fused="$fused$separator$architecture"
    done
    printf '["%s"]' "$fused"
}

# Word splitting on $FIXTURE_ARCHITECTURES is deliberate: it is the
# space-separated slice list this fixture's own binaries carry.
# shellcheck disable=SC2086
plutil -replace architectures \
    -json "$(fused_architectures_json ' ' $FIXTURE_ARCHITECTURES)" "$MANIFEST"
expect_fail "Zusammengeführtes Architektur-Element" "Architekturnamen"

# The same merge with a newline instead of a space. It flattens to the same
# lines the genuine array produces, so only reading the elements catches it.
# Word splitting on $FIXTURE_ARCHITECTURES is deliberate: it is the
# space-separated slice list this fixture's own binaries carry.
# shellcheck disable=SC2086
plutil -replace architectures \
    -json "$(fused_architectures_json '\n' $FIXTURE_ARCHITECTURES)" "$MANIFEST"
expect_fail "Architektur-Element mit Zeilenumbruch" "Architekturnamen"

# A bare scalar string is not an array at all. It must be named as such rather
# than being reported as a missing field. Same reasoning as above: the value is
# the fixture's own architecture text, so the case fails on SHAPE alone.
plutil -replace architectures -string "$FIXTURE_ARCHITECTURES" "$MANIFEST"
expect_fail "Skalares architectures-Feld" "kein JSON-Array"

# A dictionary is the other non-array shape a hand-edited manifest can carry.
plutil -replace architectures -json '{"0":"arm64","1":"x86_64"}' "$MANIFEST"
expect_fail "architectures als Dictionary" "kein JSON-Array"

# `plutil -extract … raw` prints the ELEMENT COUNT for a nested container, so a
# smuggled sub-array would arrive at a naive check as the plain token "1".
plutil -replace architectures -json '["arm64",["x86_64"]]' "$MANIFEST"
expect_fail "Verschachteltes Architektur-Element" "Architekturnamen"

# An empty array claims nothing and must not pass as "matches whatever is there".
plutil -replace architectures -json '[]' "$MANIFEST"
expect_fail "Leeres architectures-Feld" "architectures"
echo "OK: ein architectures-Feld, das kein Array einzelner Architekturnamen ist,"
echo "OK: lässt die Prüfung scheitern, statt sich zum echten Wert zu verflachen."

# --- 3. tampered designated requirement -------------------------------------
plutil -replace designatedRequirement \
    -string 'identifier "de.yannik.AISessionMonitor" and anchor apple generic' \
    "$MANIFEST"
expect_fail "Manipuliertes Designated Requirement" "Designated Requirement"
echo "OK: ein abweichendes designatedRequirement lässt die Prüfung scheitern."

# --- 4. tampered signing mode -----------------------------------------------
# The dangerous direction: an ad-hoc bundle sold as a Developer-ID build.
plutil -replace signingMode -string "developer-id" "$MANIFEST"
expect_fail "Manipulierter Signaturmodus" "Signaturmodus"

plutil -replace signingMode -string "local" "$MANIFEST"
expect_fail "Falscher Signaturmodus" "Signaturmodus"
echo "OK: ein abweichendes signingMode lässt die Prüfung scheitern."

# --- 5. missing fields are not silently treated as matching ------------------
# EVERY field the verifier reads, not only the three that were once added last.
# Seven of them used to be read through a helper whose failure was swallowed in
# argument position: `plutil` printed its complaint to stderr, the command
# substitution returned the empty string, `set -e` never saw the failure, and
# the empty string was then compared against a bundle value that was itself
# unreadable in exactly the situations that matter. A manifest with the field
# simply deleted therefore passed. Each case below asserts the failure NAMES
# the field it is about, so a future rename cannot turn a specific complaint
# back into a generic one.
for FIELD in version build releaseChannel sourceRevision sourceState \
    executableSHA256 relayExecutableSHA256 zipSHA256 signingMode \
    designatedRequirement architectures; do
    plutil -remove "$FIELD" "$MANIFEST"
    expect_fail "Fehlendes Manifestfeld $FIELD" "$FIELD"
done
echo "OK: jedes der elf gelesenen Manifestfelder lässt die Prüfung mit seinem"
echo "OK: eigenen Namen scheitern, wenn es fehlt."

# --- 6. the real packaged artifact, standalone and checkout-free -------------
# Sections 0-5 run against a synthetic bundle so they work on any host. This
# section closes the last gap between fixture and reality: the manifest, the
# ZIP, its checksum and the SHIPPED verifier of a real packaging run are copied
# out of the repository into a fresh directory that is not a git working tree,
# the ZIP is EXTRACTED there, and the recipient's argumentless invocation is run
# against the bundle that extraction produced. Nothing in dist/ is modified; the
# tampering happens on the extracted copy.
#
# Extracting matters. The section used to copy dist/AISessionMonitor.app into
# the fixture directly and verify that, which is the one thing an actual
# downloader never has: it proved the pre-zip BUILD DIRECTORY verifies, not the
# archive. Anything the archive round trip can lose or change - the code
# signature, extended attributes, symlinks inside the bundle, file modes - was
# outside the proof, while the ZIP's own hash was the only thing checked about
# it.
#
# The section is not optional. It used to print a notice and exit 0 whenever no
# dist/ artifact happened to be lying around, so the single case that proves a
# real download is verifiable could be absent from a fully green run without
# anyone seeing it — exactly the manufactured confidence this file exists to
# prevent.
#
# AISM_REAL_ARTIFACT decides where the real artifact comes from:
#   build (default) - package a fresh one with scripts/package-app.sh into a
#     temporary staging directory. The repository's dist/ is neither read nor
#     written, so a leftover artifact from an older run cannot stand in for a
#     current one.
#   dist - use dist/ as it is and fail loudly when it is missing, incomplete or
#     not built from this exact tree. CI uses this directly after its own
#     packaging step, where dist/ is by construction the artifact of that run.
#     On a committed tree the revision check below pins that exactly; on a dirty
#     one the manifest can only attest "dirty", which is why `build` and not
#     `dist` is the default here.
# There is deliberately no value that skips the section.
REAL_ARTIFACT_SOURCE="${AISM_REAL_ARTIFACT:-build}"
case "$REAL_ARTIFACT_SOURCE" in
build)
    REAL_DIST="$FIXTURE_ROOT/staging-dist"
    mkdir -p "$REAL_DIST"
    echo "==> packaging a fresh artifact into a staging directory"
    # A verification harness must not be able to reach the release path. It
    # used to inherit the ambient environment wholesale, so an exported
    # AISM_SIGNING_IDENTITY plus AISM_NOTARY_PROFILE in the calling shell would
    # have turned this self-test into a Developer-ID run that submits the
    # freshly built ZIP to Apple's notary service - a network call and a real
    # release credential use, triggered by running a test.
    #
    # The guarantee lives in package-app.sh itself:
    # AISM_VERIFICATION_RUN=1 forces ad-hoc signing and drops any notary
    # profile before either value is read, so the notarization branch is
    # unreachable for this run no matter what the calling shell exported.
    # The two release inputs are additionally pinned here - "-" for the
    # identity, `env -u` for the profile - so this harness stays correct even
    # against an older copy of the packaging script.
    if ! env -u AISM_NOTARY_PROFILE \
        AISM_DIST_DIR="$REAL_DIST" \
        AISM_VERIFICATION_RUN="1" \
        AISM_SIGNING_IDENTITY="-" \
        "$REPOSITORY_ROOT/scripts/package-app.sh" \
        > "$FIXTURE_ROOT/package-app.log" 2>&1; then
        echo "Das Paketieren für den Lauf gegen das echte Bundle schlug fehl:" >&2
        cat "$FIXTURE_ROOT/package-app.log" >&2
        exit 1
    fi
    # Proof rather than intent: the artifact that came out is ad-hoc signed and
    # no notarization output exists next to it.
    BUILT_SIGNING_MODE="$(
        plutil -extract signingMode raw -o - \
            "$REAL_DIST/AISessionMonitor.build.json" 2>/dev/null || true
    )"
    if [[ "$BUILT_SIGNING_MODE" != "adhoc" ]]; then
        echo "Der Testlauf hat nicht ad-hoc signiert, sondern '$BUILT_SIGNING_MODE'." >&2
        echo "Damit wäre der Notarisierungszweig aus einem Test heraus erreichbar." >&2
        exit 1
    fi
    if [[ -e "$REAL_DIST/notary-result.json" ]]; then
        echo "Der Testlauf hat den Notarisierungszweig erreicht: $REAL_DIST/notary-result.json" >&2
        exit 1
    fi
    echo "OK: der Testlauf paketierte ad-hoc, ohne Notarisierung und ohne"
    echo "OK: Release-Zugangsdaten aus der aufrufenden Umgebung."
    ;;
dist)
    REAL_DIST="$REPOSITORY_ROOT/dist"
    ;;
*)
    echo "Unbekannter Wert für AISM_REAL_ARTIFACT: $REAL_ARTIFACT_SOURCE" >&2
    echo "Erlaubt: 'build' (frisch paketieren) oder 'dist' (dist/ verwenden)." >&2
    exit 2
    ;;
esac

REAL_APP="$REAL_DIST/AISessionMonitor.app"
REAL_MANIFEST="$REAL_DIST/AISessionMonitor.build.json"
REAL_ZIP="$REAL_DIST/AISessionMonitor.zip"
REAL_CHECKSUM="$REAL_DIST/AISessionMonitor.zip.sha256"
REAL_SHIPPED_VERIFIER="$REAL_DIST/verify-installed-build.sh"

# The download is all five outputs together. A missing one ends the run here
# instead of quietly proving less than the section claims to prove.
MISSING_REAL_OUTPUTS=()
[[ -d "$REAL_APP" ]] || MISSING_REAL_OUTPUTS+=("$REAL_APP")
for REQUIRED_OUTPUT in "$REAL_MANIFEST" "$REAL_ZIP" "$REAL_CHECKSUM" \
    "$REAL_SHIPPED_VERIFIER"; do
    [[ -f "$REQUIRED_OUTPUT" ]] || MISSING_REAL_OUTPUTS+=("$REQUIRED_OUTPUT")
done
if [[ "${#MISSING_REAL_OUTPUTS[@]}" -gt 0 ]]; then
    echo "Der Lauf gegen das echte Artefakt ist nicht möglich, es fehlen:" >&2
    printf '%s\n' "${MISSING_REAL_OUTPUTS[@]}" >&2
    echo "Mit ./scripts/package-app.sh erzeugen oder AISM_REAL_ARTIFACT=build setzen." >&2
    exit 1
fi

# Freshness. An artifact describing another commit, another working-tree state
# or another version is not evidence about THIS tree, and a shipped verifier
# copy from an older run would replace the file under test with its own
# history. Both are failures, not notices.
# shellcheck source=../config/release.env
source "$REPOSITORY_ROOT/config/release.env"
EXPECTED_REVISION="$("$REPOSITORY_ROOT/scripts/detect-source-state.sh" revision "$REPOSITORY_ROOT")"
EXPECTED_STATE="$("$REPOSITORY_ROOT/scripts/detect-source-state.sh" state "$REPOSITORY_ROOT")"
assert_real_manifest_field() {
    # assert_real_manifest_field <field> <expected>
    local field="$1" expected="$2" actual
    if ! actual="$(plutil -extract "$field" raw -o - "$REAL_MANIFEST" 2>/dev/null)"; then
        echo "Manifestfeld $field fehlt im echten Artefakt: $REAL_MANIFEST" >&2
        exit 1
    fi
    if [[ "$actual" != "$expected" ]]; then
        echo "Das Artefakt in $REAL_DIST stammt nicht aus diesem Stand." >&2
        echo "$field: erwartet '$expected', gefunden '$actual'." >&2
        echo "Neu paketieren (./scripts/package-app.sh) und erneut laufen lassen." >&2
        exit 1
    fi
}
assert_real_manifest_field version "$APP_VERSION"
assert_real_manifest_field build "$APP_BUILD"
assert_real_manifest_field releaseChannel "$RELEASE_CHANNEL"
assert_real_manifest_field sourceRevision "$EXPECTED_REVISION"
assert_real_manifest_field sourceState "$EXPECTED_STATE"

# --- content fingerprint ----------------------------------------------------
# The five fields above cannot separate two builds of the SAME commit. On a
# dirty tree - the normal state during development - version, build, channel,
# revision and the coarse "dirty" are byte-identical before and after an edit,
# so a dist/ from an hour ago passes every one of them while describing code
# that no longer exists. The fingerprint closes exactly that gap: it is a
# SHA-256 over the working-tree CONTENT of the package-relevant tracked files,
# recomputed here and compared against the value the packaging run recorded.
EXPECTED_FINGERPRINT="$("$REPOSITORY_ROOT/scripts/package-fingerprint.sh")"
if [[ ! "$EXPECTED_FINGERPRINT" =~ ^[0-9a-f]{64}$ ]]; then
    echo "scripts/package-fingerprint.sh lieferte keinen SHA-256:" >&2
    echo "'$EXPECTED_FINGERPRINT'" >&2
    exit 1
fi
assert_real_manifest_field sourceFingerprint "$EXPECTED_FINGERPRINT"

# A passing comparison proves nothing on its own unless a diverging one fails.
# The forged value stands in for the second dirty tree on the same commit: same
# revision, same "dirty", different content.
manifest_field_matches() {
    # manifest_field_matches <manifest> <field> <expected>; 0 only on a match.
    local manifest="$1" field="$2" expected="$3" actual
    actual="$(plutil -extract "$field" raw -o - "$manifest" 2>/dev/null)" || return 1
    [[ "$actual" == "$expected" ]]
}
STALE_MANIFEST="$FIXTURE_ROOT/stale.build.json"
cp "$REAL_MANIFEST" "$STALE_MANIFEST"
STALE_FINGERPRINT="$(
    printf '%s\n' "$EXPECTED_FINGERPRINT" | shasum -a 256 | awk '{print $1}'
)"
if [[ "$STALE_FINGERPRINT" == "$EXPECTED_FINGERPRINT" ]]; then
    echo "Der gefälschte Fingerprint ist mit dem echten identisch." >&2
    exit 1
fi
plutil -replace sourceFingerprint -string "$STALE_FINGERPRINT" "$STALE_MANIFEST"
for FIELD in version build releaseChannel sourceRevision sourceState; do
    if ! manifest_field_matches "$STALE_MANIFEST" "$FIELD" \
        "$(plutil -extract "$FIELD" raw -o - "$REAL_MANIFEST")"; then
        echo "Der Vergleichsfall ist unbrauchbar: $FIELD weicht schon ab." >&2
        exit 1
    fi
done
if manifest_field_matches "$STALE_MANIFEST" sourceFingerprint "$EXPECTED_FINGERPRINT"; then
    echo "Ein Manifest mit abweichendem sourceFingerprint wurde als aktuell" >&2
    echo "akzeptiert. Zwei verschiedene schmutzige Bäume auf demselben Commit" >&2
    echo "wären damit weiterhin ununterscheidbar." >&2
    exit 1
fi
if manifest_field_matches "$STALE_MANIFEST" sourceFingerprint "unknown"; then
    echo "Der gefälschte Fingerprint ist 'unknown' statt eines Hashes." >&2
    exit 1
fi
echo "OK: sourceFingerprint des Artefakts entspricht dem frisch berechneten"
echo "OK: Fingerprint dieses Quellstands, und ein abweichender scheitert,"
echo "OK: obwohl Version, Build, Kanal, Revision und Zustand identisch sind."
if ! cmp -s "$REAL_SHIPPED_VERIFIER" "$REPOSITORY_ROOT/scripts/verify-installed-build.sh"; then
    echo "Der mitgelieferte Verifier in $REAL_DIST weicht von" >&2
    echo "scripts/verify-installed-build.sh ab, stammt also aus einem älteren Lauf." >&2
    exit 1
fi

# What is carried out of the repository is exactly what a downloader gets: the
# archive, its checksum, the manifest and the shipped verifier. The app bundle
# is deliberately NOT copied - it has to come out of the archive below.
REAL_FIXTURE="$FIXTURE_ROOT/packaged"
mkdir -p "$REAL_FIXTURE"
cp "$REAL_MANIFEST" "$REAL_FIXTURE/AISessionMonitor.build.json"
cp "$REAL_ZIP" "$REAL_FIXTURE/AISessionMonitor.zip"
cp "$REAL_CHECKSUM" "$REAL_FIXTURE/AISessionMonitor.zip.sha256"
# The file executed here is the copy that SHIPS next to the artifact, not the
# repository script: that is what the recipient runs. It was proven
# byte-identical to the repository script above.
cp "$REAL_SHIPPED_VERIFIER" "$REAL_FIXTURE/verify-installed-build.sh"
chmod 755 "$REAL_FIXTURE/verify-installed-build.sh"
# Same guard as section 0, now for the directory the extracted app lands in:
# the checkout-free promise is only proven where no git working tree and no
# repository sits above the artifact.
if git -C "$REAL_FIXTURE" rev-parse --show-toplevel >/dev/null 2>&1; then
    echo "Das Paketverzeichnis liegt in einem Git-Working-Tree: $REAL_FIXTURE" >&2
    echo "Die argumentlose Prüfung wäre damit nicht quellcode-frei nachgewiesen." >&2
    exit 1
fi
case "$REAL_FIXTURE/" in
"$REPOSITORY_ROOT"/*)
    echo "Das Paketverzeichnis liegt innerhalb des Repositories: $REAL_FIXTURE" >&2
    exit 1
    ;;
esac

# The recipient's first step is the checksum, before anything is unpacked or
# launched. It has to hold on the copied-out download too.
if ! (cd "$REAL_FIXTURE" && shasum -a 256 -c AISessionMonitor.zip.sha256 >/dev/null); then
    echo "Die Prüfsumme des echten ZIPs passt nicht zu $REAL_CHECKSUM." >&2
    exit 1
fi

# The recipient's second step: unpack. `ditto -x -k` is the counterpart of the
# `ditto -c -k --keepParent` package-app.sh uses and the command a recipient of
# the ZIP archive runs (the public download is the DMG from make-dmg.sh, see
# docs/release/install-update-uninstall.md), so the
# bundle verified below is the one the archive actually yields - signature,
# extended attributes, symlinks and modes included - and not the build
# directory that produced it.
if ! (cd "$REAL_FIXTURE" && ditto -x -k AISessionMonitor.zip . 2>"$FIXTURE_ROOT/ditto-extract.log"); then
    echo "Das echte ZIP ließ sich nicht entpacken: $REAL_ZIP" >&2
    cat "$FIXTURE_ROOT/ditto-extract.log" >&2
    exit 1
fi
REAL_EXTRACTED_APP="$REAL_FIXTURE/AISessionMonitor.app"
if [[ ! -d "$REAL_EXTRACTED_APP" \
      || ! -x "$REAL_EXTRACTED_APP/Contents/MacOS/AISessionMonitor" \
      || ! -x "$REAL_EXTRACTED_APP/Contents/MacOS/aism-relay" ]]; then
    echo "Das entpackte ZIP enthält kein vollständiges Bundle: $REAL_EXTRACTED_APP" >&2
    exit 1
fi
# The extracted bundle must be the only thing extraction added. A stray
# __MACOSX/ or a second top-level entry would mean the archive ships more than
# the download this section claims to test.
UNEXPECTED_REAL_ENTRIES="$(
    cd "$REAL_FIXTURE" && ls -A |
        grep -vxE 'AISessionMonitor\.app|AISessionMonitor\.build\.json|AISessionMonitor\.zip|AISessionMonitor\.zip\.sha256|verify-installed-build\.sh' || true
)"
if [[ -n "$UNEXPECTED_REAL_ENTRIES" ]]; then
    echo "Das entpackte Paketverzeichnis enthält mehr als den Download:" >&2
    echo "$UNEXPECTED_REAL_ENTRIES" >&2
    exit 1
fi
echo "OK: das echte ZIP wurde außerhalb des Repositories entpackt und enthält"
echo "OK: genau das App-Bundle des Downloads."

REAL_OUTPUT=""
REAL_STATUS=0
set +e
REAL_OUTPUT="$(cd "$REAL_FIXTURE" && ./verify-installed-build.sh 2>&1)"
REAL_STATUS=$?
set -e
if [[ "$REAL_STATUS" != "0" ]] || ! grep -q '^OK: ' <<<"$REAL_OUTPUT"; then
    echo "Das echte Artefakt bestand die argumentlose Prüfung nicht:" >&2
    echo "$REAL_OUTPUT" >&2
    exit 1
fi

COMPLETE_REAL_OUTPUT="$REAL_OUTPUT"

# --- 6a. a skipped ZIP check never reads as a complete OK --------------------
# The ZIP hash is the only check that is conditional: no archive next to the
# manifest, no comparison. The verifier used to close such a run with exactly
# the same unqualified "OK: <app> entspricht <manifest>" line as a complete
# one, so a recipient who had already deleted the archive after unpacking - or
# who never received it - got a message indistinguishable from the full proof
# while one of the artifact's hashes had never been looked at. That is
# manufactured confidence, the same failure mode a wrong OK would be.
#
# The archive is moved aside rather than deleted, because the section below
# keeps working against this same fixture.
WITHHELD_ZIP="$FIXTURE_ROOT/withheld-AISessionMonitor.zip"
mv "$REAL_FIXTURE/AISessionMonitor.zip" "$WITHHELD_ZIP"
set +e
NO_ZIP_OUTPUT="$(cd "$REAL_FIXTURE" && ./verify-installed-build.sh 2>&1)"
NO_ZIP_STATUS=$?
set -e
if [[ "$NO_ZIP_STATUS" == "0" ]] && [[ "$NO_ZIP_OUTPUT" == "$COMPLETE_REAL_OUTPUT" ]]; then
    echo "Ohne ZIP meldete die Prüfung wortgleich dasselbe wie der vollständige" >&2
    echo "Lauf, obwohl der ZIP-Hash ungeprüft blieb:" >&2
    echo "$NO_ZIP_OUTPUT" >&2
    exit 1
fi
if [[ "$NO_ZIP_STATUS" == "0" ]]; then
    # A successful partial run is allowed, but only if it says what it skipped.
    if grep -q '^OK: ' <<<"$NO_ZIP_OUTPUT"; then
        echo "Der unvollständige Lauf endete mit der uneingeschränkten OK-Zeile:" >&2
        echo "$NO_ZIP_OUTPUT" >&2
        exit 1
    fi
    if ! grep -qF "zipSHA256" <<<"$NO_ZIP_OUTPUT" \
        || ! grep -qF "AISessionMonitor.zip" <<<"$NO_ZIP_OUTPUT"; then
        echo "Der unvollständige Lauf benennt die ausgelassene ZIP-Prüfung nicht:" >&2
        echo "$NO_ZIP_OUTPUT" >&2
        exit 1
    fi
fi
mv "$WITHHELD_ZIP" "$REAL_FIXTURE/AISessionMonitor.zip"

# The full run has to come back once the archive is there again, otherwise the
# case above would be satisfied by a verifier that simply broke.
set +e
REAL_OUTPUT="$(cd "$REAL_FIXTURE" && ./verify-installed-build.sh 2>&1)"
REAL_STATUS=$?
set -e
if [[ "$REAL_STATUS" != "0" ]] || ! grep -q '^OK: ' <<<"$REAL_OUTPUT"; then
    echo "Mit wieder vorhandenem ZIP bestand das Artefakt die Prüfung nicht:" >&2
    echo "$REAL_OUTPUT" >&2
    exit 1
fi
echo "OK: ohne danebenliegendes ZIP unterscheidet sich der Abschluss vom"
echo "OK: vollständigen Lauf und benennt die ausgelassene ZIP-Prüfung."

# One tampering case on the real artifact, on the copy only: the manifest
# claims a merged architecture name, exactly the form that used to pass. The
# forged value is fused from the artifact's OWN architectures for the same
# reason as in section 2b, so a host-only build is tested just as sharply as a
# universal one.
REAL_ARCHITECTURES=()
REAL_ARCHITECTURE_INDEX=0
while REAL_ARCHITECTURE="$(
    plutil -extract "architectures.$REAL_ARCHITECTURE_INDEX" raw -o - \
        "$REAL_FIXTURE/AISessionMonitor.build.json" 2>/dev/null
)"; do
    REAL_ARCHITECTURES+=("$REAL_ARCHITECTURE")
    REAL_ARCHITECTURE_INDEX=$((REAL_ARCHITECTURE_INDEX + 1))
done
if [[ "${#REAL_ARCHITECTURES[@]}" -eq 0 ]]; then
    echo "Das echte Manifest nennt keine Architekturen: $REAL_MANIFEST" >&2
    exit 1
fi
plutil -replace architectures \
    -json "$(fused_architectures_json ' ' "${REAL_ARCHITECTURES[@]}")" \
    "$REAL_FIXTURE/AISessionMonitor.build.json"
set +e
REAL_OUTPUT="$(cd "$REAL_FIXTURE" && ./verify-installed-build.sh 2>&1)"
REAL_STATUS=$?
set -e
if [[ "$REAL_STATUS" == "0" ]] || grep -q '^OK: ' <<<"$REAL_OUTPUT"; then
    echo "Das manipulierte echte Artefakt wurde akzeptiert:" >&2
    echo "$REAL_OUTPUT" >&2
    exit 1
fi
echo "OK: das aus dem echten ZIP entpackte Artefakt ($REAL_ARTIFACT_SOURCE) besteht"
echo "OK: die argumentlose Prüfung außerhalb des Repositories und scheitert dort"
echo "OK: an einem manipulierten Manifest."

echo "OK: verify-installed-build.sh prüft signingMode, designatedRequirement"
echo "OK: und architectures gegen das echte Bundle."
