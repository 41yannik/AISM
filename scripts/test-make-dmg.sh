#!/bin/bash
# Self-test for scripts/make-dmg.sh.
#
# Sections 1-3 prove what the script REFUSES, and that it refuses before any
# build, signing or imaging tool runs: bad arguments, an unknown architecture,
# notarization without a Developer ID or without a keychain profile,
# notarization inside a verification run, output into tracked paths (also
# through an ignored symlink), a Developer ID the keychain does not hold, and a
# Developer-ID image out of a dirty tree (the provenance guard of
# package-app.sh, reached through make-dmg.sh). Every tool that could build,
# sign, notarize or image is replaced by a refusing recorder on PATH, and the
# assertions are made on the recorder's log, so "nothing ran" is proven, not
# assumed. Section 5 fails a real run after staging and proves that the
# previous image and checksum survive untouched.
#
# Section 4 builds a real image once, ad-hoc, into a temporary directory, and
# checks it the way a recipient's Mac will: hdiutil verify, the checksum file,
# the mounted volume's layout, codesign --verify --deep --strict on the mounted
# app, the hardened-runtime flag on every executable, the release metadata in
# Info.plist, and that no personal path travelled into the bundle's text files.
# Gatekeeper's verdict (spctl --assess --type execute) is recorded, not
# enforced: an ad-hoc signature is rejected by design, and that rejection is
# exactly what docs/release/distribution.md tells the user to expect.
#
# Same temp-fixture pattern as scripts/test-package-app-dirty-guard.sh. The
# real build in section 4 is a verification run (AISM_VERIFICATION_RUN=1), so
# a release credential in the calling shell cannot reach it.
set -euo pipefail
cd "$(dirname "$0")/.."

REPOSITORY_ROOT="$(pwd -P)"
FIXTURE_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/aism-make-dmg.XXXXXX")"
MOUNT_POINT=""
cleanup() {
    if [[ -n "$MOUNT_POINT" && -d "$MOUNT_POINT" ]]; then
        hdiutil detach -quiet -force "$MOUNT_POINT" 2>/dev/null || true
    fi
    rm -rf "$FIXTURE_ROOT"
}
trap cleanup EXIT

unset AISM_NOTARY_PROFILE AISM_DIST_DIR AISM_SIGNING_IDENTITY AISM_BUILD_ARCHES
FAKE_IDENTITY="Developer ID Application: AISM Fixture (TESTONLYXX)"

# --- refusing recorders -------------------------------------------------------
SHIM_BIN="$FIXTURE_ROOT/bin"
mkdir -p "$SHIM_BIN"
for TOOL in codesign security xcrun notarytool stapler spctl swift hdiutil ditto lipo; do
    cat > "$SHIM_BIN/$TOOL" <<'SHIM'
#!/bin/bash
echo "$(basename "$0") $*" >> "$AISM_SHIM_LOG"
exit 97
SHIM
    chmod 755 "$SHIM_BIN/$TOOL"
done

RUN_INDEX=0
run_refused() {
    # run_refused <label> <expected-message> [--root DIR] [--allow-tool NAME]
    #             [--prefix-bin DIR] -- <make-dmg args...>
    # Runs make-dmg.sh against the recorders and asserts: non-zero exit, the
    # message, and a recorder log that is empty apart from the one read-only
    # tool named with --allow-tool (the keychain lookup of the identity).
    # --prefix-bin puts a directory in front of the refusing recorders.
    local label="$1" message="$2" root="$REPOSITORY_ROOT" allow_tool="" prefix_bin=""
    shift 2
    while [[ "${1:-}" == --* && "${1:-}" != "--" ]]; do
        case "$1" in
        --root) root="$2" ;;
        --allow-tool) allow_tool="$2" ;;
        --prefix-bin) prefix_bin="$2" ;;
        *) echo "run_refused: unbekannte Option $1" >&2; exit 1 ;;
        esac
        shift 2
    done
    [[ "${1:-}" == "--" ]] && shift
    RUN_INDEX=$((RUN_INDEX + 1))
    local log="$FIXTURE_ROOT/refused-$RUN_INDEX.log" status=0 output path="$SHIM_BIN:$PATH"
    [[ -n "$prefix_bin" ]] && path="$prefix_bin:$path"
    : > "$log"
    set +e
    output="$(env -u AISM_VERIFICATION_RUN -u AISM_NOTARY_PROFILE \
        AISM_SHIM_LOG="$log" PATH="$path" \
        "$root/scripts/make-dmg.sh" "$@" 2>&1)"
    status=$?
    set -e
    if [[ "$status" == "0" ]]; then
        echo "$label: der Lauf wurde akzeptiert." >&2
        echo "$output" >&2
        exit 1
    fi
    if ! grep -qF -- "$message" <<<"$output"; then
        echo "$label: Ablehnung ohne die dokumentierte Meldung ('$message'):" >&2
        echo "$output" >&2
        exit 1
    fi
    if [[ -n "$allow_tool" ]] && grep -qv "^$allow_tool " "$log" ||
        [[ -z "$allow_tool" && -s "$log" ]]; then
        echo "$label: der abgelehnte Lauf hat trotzdem ein Werkzeug aufgerufen:" >&2
        cat "$log" >&2
        exit 1
    fi
    echo "OK: $label (exit $status, kein Werkzeug lief${allow_tool:+ außer $allow_tool})"
}

# An accepting keychain: lists exactly the fixture identity, so a run gets past
# the identity check and reaches the next guard.
IDENTITY_BIN="$FIXTURE_ROOT/bin-identity"
mkdir -p "$IDENTITY_BIN"
cat > "$IDENTITY_BIN/security" <<SHIM
#!/bin/bash
echo "security \$*" >> "\$AISM_SHIM_LOG"
echo '  1) 0000000000000000000000000000000000000000 "$FAKE_IDENTITY"'
# The real tool prints a summary line after the match. A caller that pipes
# this into grep -q under pipefail would see grep close the pipe first and
# this write fail with SIGPIPE; the pause makes that ordering deterministic.
sleep 0.2
echo '     1 valid identities found'
SHIM
chmod 755 "$IDENTITY_BIN/security"

# make-dmg.sh stages in a private .aism-make-dmg.* directory inside the output
# directory; every run, failed or not, has to remove it.
assert_no_staging_left() {
    # assert_no_staging_left <label> <output-dir>
    local leftovers
    [[ -d "$2" ]] || return 0
    leftovers="$(find "$2" -maxdepth 1 -name '.aism-make-dmg.*')"
    if [[ -n "$leftovers" ]]; then
        echo "$1: make-dmg.sh hat Staging-Verzeichnisse zurückgelassen:" >&2
        echo "$leftovers" >&2
        exit 1
    fi
}

# --- 1. argument handling -----------------------------------------------------
run_refused "Unbekanntes Argument" "Unbekanntes Argument: --bogus" -- --bogus
run_refused "--output ohne Wert" "--output braucht ein Verzeichnis." -- --output
run_refused "--developer-id ohne Wert" "--developer-id braucht eine Identität." -- --developer-id
run_refused "--arch ohne Wert" "--arch braucht mindestens eine Architektur." -- --arch " "
run_refused "Unbekannte Architektur" "Unbekannte Architektur: riscv64 (erlaubt: arm64, x86_64)" \
    -- --output "$FIXTURE_ROOT/arch-out" --arch "arm64 riscv64"
test ! -e "$FIXTURE_ROOT/arch-out"

# --- 2. notarization preconditions --------------------------------------------
run_refused "Notarisierung ohne Developer ID" \
    "Notarisierung erfordert --developer-id" -- --notarize --keychain-profile fixture
run_refused "Notarisierung ohne Keychain-Profil" \
    "Notarisierung erfordert --keychain-profile <name>." \
    -- --developer-id "$FAKE_IDENTITY" --notarize
run_refused "Keychain-Profil ohne --notarize" \
    "--keychain-profile ohne --notarize hat keine Wirkung" \
    -- --developer-id "$FAKE_IDENTITY" --keychain-profile fixture
# A verification run must not be able to notarize: package-app.sh would sign
# ad-hoc, and the image would be submitted or, worse, labelled notarized.
VERIFY_LOG="$FIXTURE_ROOT/verification-notarize.log"
: > "$VERIFY_LOG"
VERIFY_STATUS=0
VERIFY_OUTPUT="$(AISM_VERIFICATION_RUN=1 AISM_SHIM_LOG="$VERIFY_LOG" PATH="$SHIM_BIN:$PATH" \
    ./scripts/make-dmg.sh --developer-id "$FAKE_IDENTITY" --notarize \
    --keychain-profile fixture 2>&1)" || VERIFY_STATUS=$?
if [[ "$VERIFY_STATUS" == "0" ]] ||
    ! grep -qF "Verifikationslauf (AISM_VERIFICATION_RUN): Notarisierung abgelehnt." <<<"$VERIFY_OUTPUT" ||
    [[ -s "$VERIFY_LOG" ]]; then
    echo "Verifikationslauf mit --notarize wurde nicht vor jedem Werkzeug abgelehnt:" >&2
    echo "$VERIFY_OUTPUT" >&2
    cat "$VERIFY_LOG" >&2
    exit 1
fi
echo "OK: Verifikationslauf mit --notarize (exit $VERIFY_STATUS, kein Werkzeug lief)"

# --- 3. provenance: tracked output path and dirty tree -----------------------
run_refused "Ausgabe in versionierten Pfad" \
    "Ausgabeverzeichnis liegt in versionierten Pfaden" -- --output Sources/dmg-fixture
test ! -e "$REPOSITORY_ROOT/Sources/dmg-fixture"

# An ignored symlink that points into tracked paths: textually dist/..., on
# disk Sources/.... The guard has to judge the resolved destination.
LINK_PARENT="$REPOSITORY_ROOT/dist"
LINK="$LINK_PARENT/link-fixture-$$"
mkdir -p "$LINK_PARENT"
ln -s "$REPOSITORY_ROOT/Sources" "$LINK"
cleanup_link() { rm "$LINK" 2>/dev/null || true; }
trap 'cleanup_link; cleanup' EXIT
run_refused "Ausgabe über Symlink in versionierten Pfad" \
    "Aufgelöst (Symlink): $REPOSITORY_ROOT/Sources/dmg-fixture" \
    -- --output "dist/link-fixture-$$/dmg-fixture"
test ! -e "$REPOSITORY_ROOT/Sources/dmg-fixture"
cleanup_link
test ! -e "$LINK"

# A Developer ID the keychain does not hold is refused after the keychain
# lookup and before the build; no output directory is created.
run_refused "Developer ID nicht im Schlüsselbund" \
    "Signaturidentität nicht im Schlüsselbund: $FAKE_IDENTITY" \
    --allow-tool security -- --output "$FIXTURE_ROOT/noid-out" --developer-id "$FAKE_IDENTITY"
test ! -e "$FIXTURE_ROOT/noid-out"

# A dirty fixture checkout; the guard lives in package-app.sh and make-dmg.sh
# must reach it (and stop there) with --developer-id.
FIXTURE_REPO="$FIXTURE_ROOT/repo"
mkdir -p "$FIXTURE_REPO"/{Sources,Resources,scripts,config}
for SCRIPT in package-app.sh make-dmg.sh detect-source-state.sh \
    package-fingerprint.sh verify-installed-build.sh; do
    cp "$REPOSITORY_ROOT/scripts/$SCRIPT" "$FIXTURE_REPO/scripts/"
done
cp "$REPOSITORY_ROOT/config/release.env" "$FIXTURE_REPO/config/"
cp "$REPOSITORY_ROOT/Resources/Info.plist" \
    "$REPOSITORY_ROOT/Resources/AISessionMonitor.entitlements" "$FIXTURE_REPO/Resources/"
cat > "$FIXTURE_REPO/scripts/generate-icon.sh" <<'ICON'
#!/bin/bash
set -euo pipefail
: > "${1:?usage: generate-icon.sh OUTPUT_DIR}/AppIcon.icns"
ICON
chmod 755 "$FIXTURE_REPO/scripts/generate-icon.sh"
touch "$FIXTURE_REPO/Package.swift" "$FIXTURE_REPO/Package.resolved"
touch "$FIXTURE_REPO/Sources/tracked.swift"
git -C "$FIXTURE_REPO" init -q
git -C "$FIXTURE_REPO" config user.name "AISM Test"
git -C "$FIXTURE_REPO" config user.email "aism-test@example.invalid"
git -C "$FIXTURE_REPO" add Sources Resources scripts config Package.swift Package.resolved
git -C "$FIXTURE_REPO" commit -qm "fixture"

# --- 3b. toolchain: the Command Line Tools cannot build the release product --
# The release build needs Xcode's macro plugins (SwiftUI @State); with the
# Command Line Tools active it fails inside swift build. Both scripts apply
# the rule of .claude/test-command: a DEVELOPER_DIR without XCTest is replaced
# by the installed Xcode before swift runs. The recording swift shim writes
# the DEVELOPER_DIR it was started with; the fake toolchain directory below
# has no XCTest.framework.
FAKE_TOOLCHAIN="$FIXTURE_ROOT/CommandLineTools"
mkdir -p "$FAKE_TOOLCHAIN/usr/bin"
TOOLCHAIN_BIN="$FIXTURE_ROOT/bin-toolchain"
mkdir -p "$TOOLCHAIN_BIN"
cat > "$TOOLCHAIN_BIN/swift" <<'SHIM'
#!/bin/bash
echo "swift DEVELOPER_DIR=${DEVELOPER_DIR:-unset} $*" >> "$AISM_SHIM_LOG"
exit 97
SHIM
chmod 755 "$TOOLCHAIN_BIN/swift"
TOOLCHAIN_LOG="$FIXTURE_ROOT/toolchain.log"
: > "$TOOLCHAIN_LOG"
TOOLCHAIN_STATUS=0
env -u AISM_VERIFICATION_RUN -u AISM_NOTARY_PROFILE \
    DEVELOPER_DIR="$FAKE_TOOLCHAIN" AISM_SHIM_LOG="$TOOLCHAIN_LOG" \
    PATH="$TOOLCHAIN_BIN:$SHIM_BIN:$PATH" \
    "$FIXTURE_REPO/scripts/make-dmg.sh" --output "$FIXTURE_ROOT/toolchain-out" \
    >"$TOOLCHAIN_LOG.stdout" 2>&1 || TOOLCHAIN_STATUS=$?
# The build failed (refusing swift), so the documented path must hold no
# image, no checksum and no staging leftovers.
[[ "$TOOLCHAIN_STATUS" != 0 ]]
test ! -e "$FIXTURE_ROOT/toolchain-out/AISessionMonitor-0.1.0.dmg"
test ! -e "$FIXTURE_ROOT/toolchain-out/AISessionMonitor-0.1.0.dmg.sha256"
test ! -e "$FIXTURE_ROOT/toolchain-out/dmg-root"
assert_no_staging_left "Toolchain-Lauf" "$FIXTURE_ROOT/toolchain-out"
if ! grep -q '^swift DEVELOPER_DIR=' "$TOOLCHAIN_LOG"; then
    echo "Der Toolchain-Lauf erreichte swift build nicht:" >&2
    cat "$TOOLCHAIN_LOG.stdout" >&2
    exit 1
fi
XCODE_DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
if [[ -d "$XCODE_DEVELOPER_DIR" ]]; then
    if ! grep -qF "swift DEVELOPER_DIR=$XCODE_DEVELOPER_DIR " "$TOOLCHAIN_LOG"; then
        echo "swift build lief nicht mit Xcode, obwohl die aktive Toolchain kein XCTest hat:" >&2
        cat "$TOOLCHAIN_LOG" >&2
        exit 1
    fi
    grep -qF "==> toolchain: $XCODE_DEVELOPER_DIR" "$TOOLCHAIN_LOG.stdout"
    echo "OK: Toolchain ohne XCTest wird für swift build durch Xcode ersetzt"
else
    grep -qF "swift DEVELOPER_DIR=$FAKE_TOOLCHAIN " "$TOOLCHAIN_LOG"
    echo "OK: Toolchain-Regel (kein Xcode installiert, DEVELOPER_DIR bleibt)"
fi

echo "// local change" >> "$FIXTURE_REPO/Sources/tracked.swift"
test "$("$REPOSITORY_ROOT/scripts/detect-source-state.sh" state "$FIXTURE_REPO")" = "dirty"
run_refused "Developer-ID-Image aus verändertem Quellstand" "(verlangt: clean)" \
    --root "$FIXTURE_REPO" --prefix-bin "$IDENTITY_BIN" --allow-tool security \
    -- --output "$FIXTURE_ROOT/dirty-out" --developer-id "$FAKE_IDENTITY"
test ! -e "$FIXTURE_ROOT/dirty-out/AISessionMonitor-0.1.0.dmg"

# --- 4. a real ad-hoc image ---------------------------------------------------
OUT="$FIXTURE_ROOT/out"
# The output directory already exists and holds files the script does not
# own, including a directory under the name an earlier version used for
# staging and a `package` symlink into a directory with a tracked-style
# sentinel (an earlier version packaged into $OUT/package and package-app.sh
# deletes its bundle, ZIP, manifest and verifier there). All of it must
# survive untouched.
PROTECTED="$FIXTURE_ROOT/protected"
mkdir -p "$OUT/dmg-root" "$PROTECTED"
echo "unrelated" > "$OUT/unrelated.txt"
echo "keep" > "$OUT/dmg-root/keep.txt"
echo "tracked" > "$PROTECTED/verify-installed-build.sh"
echo "tracked" > "$PROTECTED/AISessionMonitor.build.json"
ln -s "$PROTECTED" "$OUT/package"
STATUS_BEFORE="$(git status --porcelain)"
echo "==> make-dmg.sh (echter Lauf, ad-hoc, Verifikationslauf)"
BUILD_LOG="$FIXTURE_ROOT/make-dmg.log"
if ! AISM_VERIFICATION_RUN=1 ./scripts/make-dmg.sh --output "$OUT" > "$BUILD_LOG" 2>&1; then
    echo "make-dmg.sh schlug fehl:" >&2
    tail -40 "$BUILD_LOG" >&2
    exit 1
fi
if [[ "$(git status --porcelain)" != "$STATUS_BEFORE" ]]; then
    echo "make-dmg.sh hat den Arbeitsbaum verändert:" >&2
    git status --porcelain >&2
    exit 1
fi

source config/release.env
DMG="$OUT/AISessionMonitor-$APP_VERSION.dmg"
test -s "$DMG"
test -s "$DMG.sha256"
test "$(cat "$OUT/unrelated.txt")" = "unrelated"
test "$(cat "$OUT/dmg-root/keep.txt")" = "keep"
test -L "$OUT/package"
test "$(cat "$PROTECTED/verify-installed-build.sh")" = "tracked"
test "$(cat "$PROTECTED/AISessionMonitor.build.json")" = "tracked"
test "$(ls -A "$PROTECTED" | wc -l | tr -d ' ')" = "2"
assert_no_staging_left "Echter Lauf" "$OUT"
# Plain files only, under the documented names, plus what was there before.
ACTUAL_ENTRIES="$(ls -A "$OUT" | sort | tr '\n' ' ')"
EXPECTED_ENTRIES="AISessionMonitor-$APP_VERSION.dmg AISessionMonitor-$APP_VERSION.dmg.sha256 AISessionMonitor.build.json dmg-root package unrelated.txt verify-installed-build.sh "
if [[ "$ACTUAL_ENTRIES" != "$EXPECTED_ENTRIES" ]]; then
    echo "Unerwartete Einträge im Ausgabeverzeichnis: $ACTUAL_ENTRIES" >&2
    exit 1
fi
test -f "$OUT/AISessionMonitor.build.json" && ! test -L "$OUT/AISessionMonitor.build.json"
test -f "$OUT/verify-installed-build.sh"
test "$(plutil -extract signingMode raw -o - "$OUT/AISessionMonitor.build.json")" = "adhoc"
echo "OK: fremde Dateien und der package-Symlink blieben unberührt, nur dokumentierte Dateien, kein Staging zurück"
grep -qF "signing adhoc, notarized no" "$BUILD_LOG"

hdiutil verify -quiet "$DMG"
echo "OK: hdiutil verify"
(cd "$OUT" && shasum -a 256 -c "AISessionMonitor-$APP_VERSION.dmg.sha256" >/dev/null)
echo "OK: SHA-256 checksum file"

MOUNT_POINT="$FIXTURE_ROOT/mnt"
mkdir -p "$MOUNT_POINT"
hdiutil attach -quiet -nobrowse -readonly -mountpoint "$MOUNT_POINT" "$DMG"
MOUNTED_APP="$MOUNT_POINT/AISessionMonitor.app"
test -d "$MOUNTED_APP"
test -L "$MOUNT_POINT/Applications"
test "$(readlink "$MOUNT_POINT/Applications")" = "/Applications"
VOLUME_NAME="$(diskutil info "$MOUNT_POINT" | awk -F': *' '/Volume Name/ {print $2}')"
test "$VOLUME_NAME" = "AI Session Monitor"
echo "OK: mounted \"$VOLUME_NAME\": app and /Applications symlink"

codesign --verify --deep --strict "$MOUNTED_APP"
echo "OK: codesign --verify --deep --strict on the mounted app"
EXECUTABLES=0
while IFS= read -r -d '' EXECUTABLE; do
    EXECUTABLES=$((EXECUTABLES + 1))
    codesign --verify --strict "$EXECUTABLE"
    SIGNATURE_INFO="$(codesign -dv "$EXECUTABLE" 2>&1)"
    if ! grep -qE 'flags=0x[0-9a-f]+\([^)]*runtime' <<<"$SIGNATURE_INFO"; then
        echo "Ohne Hardened Runtime: $EXECUTABLE" >&2
        exit 1
    fi
done < <(find "$MOUNTED_APP/Contents" -type f -perm +111 ! -path '*/_CodeSignature/*' -print0)
test -x "$MOUNTED_APP/Contents/MacOS/AISessionMonitor"
test -x "$MOUNTED_APP/Contents/MacOS/aism-relay"
[[ "$EXECUTABLES" -ge 2 ]]
echo "OK: $EXECUTABLES executables signed with hardened runtime"

PLIST="$MOUNTED_APP/Contents/Info.plist"
test "$(plutil -extract CFBundleShortVersionString raw -o - "$PLIST")" = "$APP_VERSION"
test "$(plutil -extract CFBundleVersion raw -o - "$PLIST")" = "$APP_BUILD"
test "$(plutil -extract LSMinimumSystemVersion raw -o - "$PLIST")" = "14.0"
test "$(plutil -extract LSUIElement raw -o - "$PLIST")" = "true"
test "$(plutil -extract CFBundleIdentifier raw -o - "$PLIST")" = "de.yannik.AISessionMonitor"
echo "OK: Info.plist ($APP_VERSION build $APP_BUILD, macOS 14.0, LSUIElement)"

# No personal path in any text file of the bundle (Info.plist, strings,
# nested plists); -I skips the Mach-O binaries.
if PERSONAL="$(grep -rIl "/Users/" "$MOUNTED_APP" 2>/dev/null)"; then
    echo "Persönliche Pfade im Bundle:" >&2
    echo "$PERSONAL" >&2
    exit 1
fi
echo "OK: no /Users/ path in bundle text files"

set +e
SPCTL_OUTPUT="$(spctl --assess --type execute --verbose=2 "$MOUNTED_APP" 2>&1)"
SPCTL_STATUS=$?
set -e
echo "RECORDED: spctl --assess --type execute exit $SPCTL_STATUS: $SPCTL_OUTPUT"
echo "          (ad-hoc is expected to be rejected; see docs/release/distribution.md)"

hdiutil detach -quiet "$MOUNT_POINT"
MOUNT_POINT=""

# --- 5. a failure after staging leaves the previous image intact --------------
# Same output directory, but hdiutil refuses: the run must fail without
# touching the image and checksum from section 4 and without leaving staging
# behind. Only hdiutil is replaced; the rebuild runs for real (cached).
HDIUTIL_BIN="$FIXTURE_ROOT/bin-hdiutil"
mkdir -p "$HDIUTIL_BIN"
cp "$SHIM_BIN/hdiutil" "$HDIUTIL_BIN/hdiutil"
HDIUTIL_LOG="$FIXTURE_ROOT/hdiutil-failure.log"
: > "$HDIUTIL_LOG"
snapshot_output() {
    # Byte-identity of everything published: name, size and SHA-256 per file.
    (cd "$OUT" && shasum -a 256 "AISessionMonitor-$APP_VERSION.dmg" \
        "AISessionMonitor-$APP_VERSION.dmg.sha256" AISessionMonitor.build.json \
        verify-installed-build.sh && ls -A | sort)
}
SNAPSHOT_BEFORE="$(snapshot_output)"
echo "==> make-dmg.sh (echter Lauf, hdiutil schlägt fehl)"
FAILURE_STATUS=0
AISM_VERIFICATION_RUN=1 AISM_SHIM_LOG="$HDIUTIL_LOG" \
    PATH="$HDIUTIL_BIN:$PATH" ./scripts/make-dmg.sh --output "$OUT" \
    > "$FIXTURE_ROOT/make-dmg-failure.log" 2>&1 || FAILURE_STATUS=$?
if [[ "$FAILURE_STATUS" == 0 ]] || ! grep -q '^hdiutil create ' "$HDIUTIL_LOG"; then
    echo "Der Lauf mit fehlschlagendem hdiutil endete nicht in hdiutil create (exit $FAILURE_STATUS):" >&2
    tail -20 "$FIXTURE_ROOT/make-dmg-failure.log" >&2
    exit 1
fi
test "$(snapshot_output)" = "$SNAPSHOT_BEFORE"
assert_no_staging_left "Fehlschlag nach Staging" "$OUT"
echo "OK: fehlgeschlagener Lauf (exit $FAILURE_STATUS) ließ Image und Prüfsumme unverändert"

# --- 6. a failure DURING publish leaves the previous files byte-identical -----
# Every check passes, then the first rename (the image) fails: an mv recorder
# that refuses .dmg targets and passes everything else to the real mv. The
# previous image, checksum, manifest and verifier must be byte-identical and
# no staging may remain.
MV_BIN="$FIXTURE_ROOT/bin-mv"
mkdir -p "$MV_BIN"
cat > "$MV_BIN/mv" <<'SHIM'
#!/bin/bash
echo "mv $*" >> "$AISM_SHIM_LOG"
for ARG in "$@"; do
    if [[ "$ARG" == *.dmg ]]; then
        echo "mv: fixture refuses to rename $ARG" >&2
        exit 1
    fi
done
exec /bin/mv "$@"
SHIM
chmod 755 "$MV_BIN/mv"
MV_LOG="$FIXTURE_ROOT/mv-failure.log"
: > "$MV_LOG"
echo "==> make-dmg.sh (echter Lauf, Rename beim Veröffentlichen schlägt fehl)"
PUBLISH_STATUS=0
AISM_VERIFICATION_RUN=1 AISM_SHIM_LOG="$MV_LOG" \
    PATH="$MV_BIN:$PATH" ./scripts/make-dmg.sh --output "$OUT" \
    > "$FIXTURE_ROOT/make-dmg-publish-failure.log" 2>&1 || PUBLISH_STATUS=$?
if [[ "$PUBLISH_STATUS" == 0 ]] || ! grep -q "^mv -f .*\.dmg " "$MV_LOG" ||
    ! grep -qF "==> publish" "$FIXTURE_ROOT/make-dmg-publish-failure.log"; then
    echo "Der Lauf mit fehlschlagendem Rename endete nicht beim Veröffentlichen (exit $PUBLISH_STATUS):" >&2
    tail -20 "$FIXTURE_ROOT/make-dmg-publish-failure.log" >&2
    cat "$MV_LOG" >&2
    exit 1
fi
test "$(snapshot_output)" = "$SNAPSHOT_BEFORE"
assert_no_staging_left "Fehlschlag beim Veröffentlichen" "$OUT"
(cd "$OUT" && shasum -a 256 -c "AISessionMonitor-$APP_VERSION.dmg.sha256" >/dev/null)
echo "OK: Fehlschlag beim Veröffentlichen (exit $PUBLISH_STATUS) ließ alle veröffentlichten Dateien byteidentisch"

echo "OK: make-dmg.sh lehnt jede unvollständige Notarisierungsanfrage, versionierte"
echo "OK: Ausgabepfade (auch über Symlinks), unbekannte Identitäten und Architekturen"
echo "OK: und Developer-ID-Images aus verändertem Quellstand ab, bevor ein Werkzeug"
echo "OK: läuft, ersetzt ein Image erst nach bestandener Prüfung und liefert ein"
echo "OK: prüfbares ad-hoc Image."
