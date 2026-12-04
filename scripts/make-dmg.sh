#!/bin/bash
# Builds the downloadable disk image for a release: the app bundle from
# scripts/package-app.sh inside a compressed UDZO image with an /Applications
# symlink, plus a SHA-256 checksum file next to it.
#
# Usage:
#   scripts/make-dmg.sh [--output DIR] [--adhoc | --developer-id IDENTITY]
#                       [--notarize --keychain-profile NAME] [--arch "LIST"]
#
#   --output DIR             Where the image, its checksum, the build manifest
#                            and the standalone verifier land, as plain files.
#                            Default: dist/dmg (gitignored). A directory inside
#                            this checkout must be ignored by git; build output
#                            never lands in tracked paths.
#   --adhoc                  Ad-hoc signature with hardened runtime (default).
#                            Gatekeeper rejects it; see docs/release/distribution.md.
#   --developer-id IDENTITY  Developer ID Application identity. Signs the
#                            bundle inside-out with timestamp and hardened
#                            runtime (package-app.sh) and the image itself.
#   --notarize               Submit the image to Apple's notary service and
#                            staple the ticket. Needs --developer-id and
#                            --keychain-profile; refused otherwise.
#   --keychain-profile NAME  notarytool keychain profile (xcrun notarytool
#                            store-credentials NAME).
#   --arch "LIST"            Architectures for package-app.sh. Default
#                            "arm64": every compile step of the universal
#                            build is warning-free, but swiftbuild's product
#                            aggregation prints "The x86_64 architecture is
#                            deprecated for your deployment target (macOS
#                            27.0)" against the host SDK, and a release build
#                            with a warning fails the project's gate. The
#                            slices themselves carry minos 14.0 (otool -l).
#                            Pass --arch "arm64 x86_64" for a universal image;
#                            see docs/release/distribution.md.
#
# The image contains exactly what package-app.sh verified. Everything that
# package-app.sh enforces still applies here, because this script calls it:
# a Developer-ID build out of a dirty or provenance-less tree is refused
# before any tool runs, and AISM_VERIFICATION_RUN pins the run to ad-hoc.
# A verification run that asks for notarization is refused instead of being
# silently downgraded to an unnotarized ad-hoc image.
#
# Packaging, image creation, signing, notarization and verification happen in
# a private mktemp directory inside the output directory. Only after every
# check has passed are the files renamed over their final names (same
# filesystem, atomic), so a failed run never leaves a broken artifact at the
# documented path, a previous image is never deleted beforehand, and cleanup
# touches nothing but the directory this script created itself.
#
# No tool beyond the system toolchain is used: hdiutil, codesign, ditto,
# shasum, spctl, security, xcrun notarytool and xcrun stapler.
set -euo pipefail
cd "$(dirname "$0")/.."

usage() {
    sed -n '2,/^set -euo pipefail/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'
}

OUTPUT_DIR="dist/dmg"
SIGNING_IDENTITY="-"
NOTARIZE=0
KEYCHAIN_PROFILE=""
BUILD_ARCHES="${AISM_BUILD_ARCHES:-arm64}"

while [[ $# -gt 0 ]]; do
    case "$1" in
    --output)
        [[ $# -ge 2 ]] || { echo "--output braucht ein Verzeichnis." >&2; exit 2; }
        OUTPUT_DIR="$2"
        shift 2
        ;;
    --adhoc)
        SIGNING_IDENTITY="-"
        shift
        ;;
    --developer-id)
        [[ $# -ge 2 && -n "$2" ]] || { echo "--developer-id braucht eine Identität." >&2; exit 2; }
        SIGNING_IDENTITY="$2"
        shift 2
        ;;
    --notarize)
        NOTARIZE=1
        shift
        ;;
    --keychain-profile)
        [[ $# -ge 2 && -n "$2" ]] || { echo "--keychain-profile braucht einen Namen." >&2; exit 2; }
        KEYCHAIN_PROFILE="$2"
        shift 2
        ;;
    --arch)
        [[ $# -ge 2 && -n "${2// /}" ]] || { echo "--arch braucht mindestens eine Architektur." >&2; exit 2; }
        BUILD_ARCHES="$2"
        shift 2
        ;;
    -h | --help)
        usage
        exit 0
        ;;
    *)
        echo "Unbekanntes Argument: $1" >&2
        usage >&2
        exit 2
        ;;
    esac
done

# Only architectures the package pipeline and lipo know. Anything else would
# surface deep inside swift build with a misleading error.
for ARCH in $BUILD_ARCHES; do
    case "$ARCH" in
    arm64 | x86_64) ;;
    *)
        echo "Unbekannte Architektur: $ARCH (erlaubt: arm64, x86_64)" >&2
        exit 2
        ;;
    esac
done

# Fail closed on every notarization precondition BEFORE any tool runs. The
# order matters for the messages only; each case exits.
if [[ "$NOTARIZE" == 1 ]]; then
    if [[ "$SIGNING_IDENTITY" == "-" ]]; then
        echo "Notarisierung erfordert --developer-id \"<Developer ID Application: ...>\"." >&2
        echo "Ein ad-hoc signiertes Image kann Apple nicht notarisieren." >&2
        exit 2
    fi
    if [[ -z "$KEYCHAIN_PROFILE" ]]; then
        echo "Notarisierung erfordert --keychain-profile <name>." >&2
        echo "Anlegen: xcrun notarytool store-credentials <name> --apple-id ... --team-id ..." >&2
        exit 2
    fi
    VERIFICATION_RUN="${AISM_VERIFICATION_RUN:-}"
    if [[ -n "$VERIFICATION_RUN" && "$VERIFICATION_RUN" != "0" ]]; then
        echo "Verifikationslauf (AISM_VERIFICATION_RUN): Notarisierung abgelehnt." >&2
        echo "package-app.sh würde ad-hoc signieren; ein unnotarisiertes Image darf nicht als notarisiert erscheinen." >&2
        exit 2
    fi
elif [[ -n "$KEYCHAIN_PROFILE" ]]; then
    echo "--keychain-profile ohne --notarize hat keine Wirkung; Abbruch statt stiller Ignoranz." >&2
    exit 2
fi

source config/release.env
APP_NAME="AISessionMonitor"
VOLUME_NAME="AI Session Monitor"

# Same toolchain rule as package-app.sh and .claude/test-command: the macro
# plugins the release build needs ship with Xcode, not with the Command Line
# Tools. Exported here as well so a caller sees the switch in this log too.
ACTIVE_DEVELOPER_DIR="${DEVELOPER_DIR:-$(xcode-select -p 2>/dev/null || true)}"
XCODE_DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
if [[ ! -d "$ACTIVE_DEVELOPER_DIR/Platforms/MacOSX.platform/Developer/Library/Frameworks/XCTest.framework" &&
    -d "$XCODE_DEVELOPER_DIR" ]]; then
    export DEVELOPER_DIR="$XCODE_DEVELOPER_DIR"
    echo "==> toolchain: $XCODE_DEVELOPER_DIR (Command Line Tools lack the macro plugins)"
fi

case "$OUTPUT_DIR" in
/*) OUTPUT_ABS="$OUTPUT_DIR" ;;
*) OUTPUT_ABS="$(pwd -P)/$OUTPUT_DIR" ;;
esac

# Resolves symlinks in every component that already exists and appends the
# rest unchanged, so a guard that reasons about the destination reasons about
# where the bytes will actually land. `realpath` on macOS refuses missing
# paths, and the output directory usually does not exist yet.
resolve_path() {
    local path="$1" tail=""
    while [[ ! -d "$path" && "$path" != "/" ]]; do
        tail="/$(basename "$path")$tail"
        path="$(dirname "$path")"
    done
    printf '%s%s\n' "$(cd "$path" && pwd -P)" "$tail"
}
OUTPUT_RESOLVED="$(resolve_path "$OUTPUT_ABS")"

# Never write into tracked paths. Inside this checkout the output directory
# has to be matched by .gitignore (dist/ and .build/ are); outside it anything
# goes. The check runs on the resolved path: an ignored symlink such as
# dist/link -> Sources/ would otherwise pass textually and redirect every
# write into tracked files. git check-ignore works on paths that do not exist
# yet.
REPOSITORY_ROOT="$(git rev-parse --show-toplevel 2>/dev/null || true)"
[[ -n "$REPOSITORY_ROOT" ]] && REPOSITORY_ROOT="$(cd "$REPOSITORY_ROOT" && pwd -P)"
if [[ -n "$REPOSITORY_ROOT" && "$OUTPUT_RESOLVED" == "$REPOSITORY_ROOT"/* ]]; then
    if ! git check-ignore -q "$OUTPUT_RESOLVED"; then
        echo "Ausgabeverzeichnis liegt in versionierten Pfaden: $OUTPUT_DIR" >&2
        if [[ "$OUTPUT_RESOLVED" != "$OUTPUT_ABS" ]]; then
            echo "Aufgelöst (Symlink): $OUTPUT_RESOLVED" >&2
        fi
        echo "Erlaubt sind ignorierte Pfade (dist/, .build/) oder ein Pfad außerhalb des Checkouts." >&2
        exit 2
    fi
fi
OUTPUT_ABS="$OUTPUT_RESOLVED"

# A Developer ID that the keychain does not hold fails here, with the name in
# the message, instead of after the release build inside codesign. Skipped in
# a verification run, where package-app.sh signs ad-hoc regardless.
VERIFICATION_RUN="${AISM_VERIFICATION_RUN:-}"
if [[ "$SIGNING_IDENTITY" != "-" && ( -z "$VERIFICATION_RUN" || "$VERIFICATION_RUN" == "0" ) ]]; then
    # Captured first: under pipefail, `security | grep -q` fails whenever grep
    # closes the pipe on the first match before security has printed its
    # trailing "N valid identities found" line.
    IDENTITY_LISTING="$(security find-identity -p codesigning -v 2>/dev/null || true)"
    if ! grep -qF -- "\"$SIGNING_IDENTITY\"" <<<"$IDENTITY_LISTING"; then
        echo "Signaturidentität nicht im Schlüsselbund: $SIGNING_IDENTITY" >&2
        echo "Vorhandene Identitäten: security find-identity -p codesigning -v" >&2
        exit 2
    fi
fi

DMG_NAME="$APP_NAME-$APP_VERSION.dmg"
MANIFEST_NAME="$APP_NAME.build.json"
VERIFIER_NAME="verify-installed-build.sh"
NOTARY_RESULT_NAME="notary-dmg-result.json"
PUBLISHED_NAMES=("$DMG_NAME" "$DMG_NAME.sha256" "$MANIFEST_NAME" "$VERIFIER_NAME" "$NOTARY_RESULT_NAME")

# The output directory receives plain files only, each published by rename(2)
# over its final name. A publish target that exists as anything but a regular
# file (a directory, a symlink into the tree) would make mv move INTO it or
# write through it; refused before anything is built.
mkdir -p "$OUTPUT_ABS"
for NAME in "${PUBLISHED_NAMES[@]}"; do
    TARGET="$OUTPUT_ABS/$NAME"
    if [[ -L "$TARGET" || ( -e "$TARGET" && ! -f "$TARGET" ) ]]; then
        echo "Zielname im Ausgabeverzeichnis ist keine reguläre Datei: $TARGET" >&2
        exit 2
    fi
done

# Private staging INSIDE the resolved output directory: mktemp creates a fresh
# directory, so no pre-existing symlink can redirect the package or image
# paths, and the final rename stays on one filesystem (atomic, never a copy
# that could leave a partial image). Nothing under the output directory is
# deleted up front, and the trap removes only this directory.
WORK_DIR="$(mktemp -d "$OUTPUT_ABS/.aism-make-dmg.XXXXXX")"
cleanup_work_dir() {
    rm -rf "$WORK_DIR"
}
trap cleanup_work_dir EXIT
PACKAGE_DIR="$WORK_DIR/package"
APP="$PACKAGE_DIR/$APP_NAME.app"
STAGE_DIR="$WORK_DIR/dmg-root"
WORK_DMG="$WORK_DIR/$DMG_NAME"
WORK_NOTARY_RESULT="$WORK_DIR/$NOTARY_RESULT_NAME"
DMG="$OUTPUT_ABS/$DMG_NAME"

# --- 1. app bundle -----------------------------------------------------------
# package-app.sh owns building, bundle assembly, inside-out signing, the
# provenance guard and the build manifest. The notary profile is handed
# through so the app inside the image carries its own stapled ticket as well;
# the image gets a second, separate ticket below.
echo "==> package-app.sh"
PACKAGE_ENV=(
    AISM_DIST_DIR="$PACKAGE_DIR"
    AISM_SIGNING_IDENTITY="$SIGNING_IDENTITY"
    AISM_BUILD_ARCHES="$BUILD_ARCHES"
)
if [[ "$NOTARIZE" == 1 ]]; then
    PACKAGE_ENV+=(AISM_NOTARY_PROFILE="$KEYCHAIN_PROFILE")
    env "${PACKAGE_ENV[@]}" ./scripts/package-app.sh
else
    env -u AISM_NOTARY_PROFILE "${PACKAGE_ENV[@]}" ./scripts/package-app.sh
fi
test -d "$APP"

# What package-app.sh actually did is in its manifest; the image must not
# claim more than that. A verification run downgrades a requested Developer ID
# to ad-hoc inside package-app.sh, so the image follows the manifest, not the
# flag.
SIGNING_MODE="$(plutil -extract signingMode raw -o - "$PACKAGE_DIR/$APP_NAME.build.json")"
case "$SIGNING_MODE" in
adhoc | local | developer-id) ;;
*)
    echo "Unbekannter Signaturmodus im Buildmanifest: '$SIGNING_MODE'" >&2
    exit 1
    ;;
esac

# --- 2. every executable in the bundle is signed with hardened runtime -------
# package-app.sh signs inside-out and verifies the bundle with
# codesign --verify --deep --strict. This repeats the per-file check with the
# question a notarization reviewer asks: every executable file (the main
# binary, the relay helper, a future CLI or XPC helper) has its own valid
# signature and the hardened runtime flag.
echo "==> per-executable signature check"
EXECUTABLE_COUNT=0
while IFS= read -r -d '' EXECUTABLE; do
    EXECUTABLE_COUNT=$((EXECUTABLE_COUNT + 1))
    codesign --verify --strict "$EXECUTABLE"
    # codesign prints the flag inside the CodeDirectory line:
    # "CodeDirectory v=20400 size=... flags=0x10000(runtime) hashes=..."
    # Captured first: under pipefail, `codesign | grep -q` fails whenever grep
    # closes the pipe before codesign has finished writing.
    SIGNATURE_INFO="$(codesign -dv "$EXECUTABLE" 2>&1)"
    if ! grep -qE 'flags=0x[0-9a-f]+\([^)]*runtime' <<<"$SIGNATURE_INFO"; then
        echo "Ohne Hardened Runtime signiert: $EXECUTABLE" >&2
        exit 1
    fi
    if [[ "$SIGNING_MODE" == "developer-id" ]]; then
        if ! grep -qE '^Authority=Developer ID Application:' <<<"$SIGNATURE_INFO"; then
            echo "Nicht mit Developer ID signiert: $EXECUTABLE" >&2
            exit 1
        fi
    fi
    echo "    signed ($SIGNING_MODE, runtime): ${EXECUTABLE#"$APP/"}"
done < <(find "$APP/Contents" -type f -perm +111 ! -path '*/_CodeSignature/*' -print0 | sort -z)
if [[ "$EXECUTABLE_COUNT" -lt 2 ]]; then
    echo "Erwartet mindestens App-Binary und Relay, gefunden: $EXECUTABLE_COUNT" >&2
    exit 1
fi

# --- 3. image root -----------------------------------------------------------
echo "==> staging"
mkdir -p "$STAGE_DIR"
ditto "$APP" "$STAGE_DIR/$APP_NAME.app"
ln -s /Applications "$STAGE_DIR/Applications"
# ditto preserves the signature; prove it rather than assume it.
codesign --verify --deep --strict "$STAGE_DIR/$APP_NAME.app"

# --- 4. disk image -----------------------------------------------------------
echo "==> hdiutil create ($DMG_NAME, staged in $WORK_DIR)"
hdiutil create -volname "$VOLUME_NAME" -srcfolder "$STAGE_DIR" \
    -fs HFS+ -format UDZO -imagekey zlib-level=9 -ov -quiet "$WORK_DMG"

if [[ "$SIGNING_MODE" == "developer-id" ]]; then
    echo "==> codesign image (Developer ID)"
    codesign --force --timestamp -s "$SIGNING_IDENTITY" "$WORK_DMG"
    codesign --verify --strict "$WORK_DMG"
fi

if [[ "$NOTARIZE" == 1 ]]; then
    # Unreachable unless SIGNING_MODE is developer-id: package-app.sh refuses a
    # notary profile in any other mode, and the verification switch was
    # rejected above.
    echo "==> notarization (image)"
    xcrun notarytool submit "$WORK_DMG" --keychain-profile "$KEYCHAIN_PROFILE" \
        --wait --output-format json | tee "$WORK_NOTARY_RESULT"
    NOTARY_STATUS="$(plutil -extract status raw -o - "$WORK_NOTARY_RESULT" 2>/dev/null || true)"
    if [[ "$NOTARY_STATUS" != "Accepted" ]]; then
        echo "Notarisierung nicht akzeptiert: '$NOTARY_STATUS'" >&2
        echo "Protokoll: xcrun notarytool log <id> --keychain-profile $KEYCHAIN_PROFILE" >&2
        exit 1
    fi
    xcrun stapler staple "$WORK_DMG"
    xcrun stapler validate "$WORK_DMG"
    spctl --assess --type open --context context:primary-signature --verbose=2 "$WORK_DMG"
fi

# --- 5. verification and checksum --------------------------------------------
echo "==> hdiutil verify"
hdiutil verify -quiet "$WORK_DMG"
echo "    OK: image checksum"

echo "==> Gatekeeper assessment (reported, not enforced)"
# Ad-hoc and local signatures are rejected by design; a Developer-ID image
# that is not notarized is rejected as well. Only a stapled image passes.
# Recorded here so the log says what a recipient's Mac will say.
set +e
SPCTL_OUTPUT="$(spctl --assess --type execute --verbose=2 "$APP" 2>&1)"
SPCTL_STATUS=$?
set -e
echo "    spctl --assess --type execute: exit $SPCTL_STATUS ($SPCTL_OUTPUT)"
if [[ "$SIGNING_MODE" == "developer-id" && "$NOTARIZE" == 1 && "$SPCTL_STATUS" != 0 ]]; then
    echo "Notarisiertes Bundle wird von Gatekeeper abgelehnt." >&2
    exit 1
fi

# --- 6. publish into the output directory ------------------------------------
# Every check has passed. The checksum is computed inside the staging
# directory, then each file is renamed over its final name: same filesystem,
# so rename(2) replaces the previous file atomically and nothing is deleted
# beforehand. A failure here leaves the previous image and checksum as they
# were; a failure between the two renames leaves a pair that `shasum -c`
# rejects, never a partial image.
echo "==> publish"
(cd "$WORK_DIR" && shasum -a 256 "$DMG_NAME" > "$DMG_NAME.sha256")
DMG_SHA256="$(awk '{print $1}' "$WORK_DMG.sha256")"
mv -f "$WORK_DMG" "$DMG"
mv -f "$WORK_DMG.sha256" "$DMG.sha256"
mv -f "$PACKAGE_DIR/$MANIFEST_NAME" "$OUTPUT_ABS/$MANIFEST_NAME"
mv -f "$PACKAGE_DIR/$VERIFIER_NAME" "$OUTPUT_ABS/$VERIFIER_NAME"
if [[ -s "$WORK_NOTARY_RESULT" ]]; then
    mv -f "$WORK_NOTARY_RESULT" "$OUTPUT_ABS/$NOTARY_RESULT_NAME"
fi

echo "OK: $DMG"
echo "OK: $DMG.sha256 ($DMG_SHA256)"
echo "OK: volume \"$VOLUME_NAME\", version $APP_VERSION build $APP_BUILD, signing $SIGNING_MODE, notarized $([[ "$NOTARIZE" == 1 ]] && echo yes || echo no)"
echo "OK: $OUTPUT_ABS/$MANIFEST_NAME and $VERIFIER_NAME (build manifest, standalone verifier)"
