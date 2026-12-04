#!/bin/bash
# Builds dist/AISessionMonitor.app and a checksum-addressed ZIP.
# Without credentials this produces a verifiable ad-hoc CI artifact. Set
# AISM_SIGNING_IDENTITY and optionally AISM_NOTARY_PROFILE in a protected
# release environment for the Developer-ID/notarized path.
#
# AISM_VERIFICATION_RUN=1 pins a run to the ad-hoc path and makes the
# notarization branch unreachable regardless of what the environment carries;
# see the block below. Every verification harness and the CI packaging step set
# it.
set -euo pipefail
cd "$(dirname "$0")/.."

# Command-line form of the signing switch, for callers such as make-dmg.sh
# and a release shell that should not have to export a variable:
#   --adhoc                   same as AISM_SIGNING_IDENTITY="-"
#   --developer-id IDENTITY   same as AISM_SIGNING_IDENTITY="IDENTITY"
# The environment keeps working unchanged; an argument wins over it.
while [[ $# -gt 0 ]]; do
    case "$1" in
    --adhoc)
        AISM_SIGNING_IDENTITY="-"
        shift
        ;;
    --developer-id)
        if [[ $# -lt 2 || -z "$2" ]]; then
            echo "--developer-id braucht eine Identität." >&2
            exit 2
        fi
        AISM_SIGNING_IDENTITY="$2"
        shift 2
        ;;
    *)
        echo "Unbekanntes Argument: $1" >&2
        echo "Verwendung: scripts/package-app.sh [--adhoc | --developer-id IDENTITY]" >&2
        exit 2
        ;;
    esac
done

source config/release.env

# Toolchain. The release product uses Swift macros (SwiftUI `@State` in
# OnboardingView), and macro plugins ship with Xcode only: with the Command
# Line Tools active the x86_64 release build stops at "SwiftUIMacros plugin
# not found" (W6 sweep 2026-10-23). Same rule as .claude/test-command: switch
# to the installed Xcode only when the active toolchain lacks XCTest, which is
# the marker that distinguishes the two.
ACTIVE_DEVELOPER_DIR="${DEVELOPER_DIR:-$(xcode-select -p 2>/dev/null || true)}"
XCODE_DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
if [[ ! -d "$ACTIVE_DEVELOPER_DIR/Platforms/MacOSX.platform/Developer/Library/Frameworks/XCTest.framework" &&
    -d "$XCODE_DEVELOPER_DIR" ]]; then
    export DEVELOPER_DIR="$XCODE_DEVELOPER_DIR"
    echo "==> toolchain: $XCODE_DEVELOPER_DIR (Command Line Tools lack the macro plugins)"
fi

if [[ ! "$APP_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+([.-][A-Za-z0-9]+)*$ ]]; then
    echo "Ungültige APP_VERSION: $APP_VERSION" >&2
    exit 1
fi
if [[ ! "$APP_BUILD" =~ ^[1-9][0-9]*$ ]]; then
    echo "APP_BUILD muss eine positive Ganzzahl sein: $APP_BUILD" >&2
    exit 1
fi

# Verification runs. A packaging run whose purpose is to PROVE something - CI,
# the packaging self-tests, a local acceptance run - must not be able to reach
# the release path, no matter what the calling shell happens to export. A
# developer who keeps AISM_SIGNING_IDENTITY and AISM_NOTARY_PROFILE in their
# environment would otherwise turn running a test into a real Developer-ID
# signature and a real submission to Apple's notary service: a network call and
# a release credential use, triggered by a verification harness.
#
# Relying on every caller to neutralise both variables put that guarantee in
# the wrong place - it held only for the harnesses that remembered. This switch
# moves it into the script: AISM_VERIFICATION_RUN forces ad-hoc signing and
# drops any notary profile BEFORE either value is read below, so the
# notarization branch is unreachable for the rest of the run.
#
# It fails closed on purpose: anything set and not literally "0" counts as a
# verification run, because a caller that meant to ask for the restriction and
# spelled the value differently must not silently get the release path instead.
# The switch can only ever remove capability, never grant it; the release path
# is entered exclusively by a run that does not set it.
VERIFICATION_RUN="${AISM_VERIFICATION_RUN:-}"
if [[ -n "$VERIFICATION_RUN" && "$VERIFICATION_RUN" != "0" ]]; then
    if [[ -n "${AISM_SIGNING_IDENTITY:-}" && "${AISM_SIGNING_IDENTITY}" != "-" ]] ||
        [[ -n "${AISM_NOTARY_PROFILE:-}" ]]; then
        echo "Verifikationslauf: Release-Zugangsdaten aus der Umgebung werden ignoriert."
    fi
    AISM_SIGNING_IDENTITY="-"
    AISM_NOTARY_PROFILE=""
fi

APP_NAME="AISessionMonitor"
# Staging support: rebuild-and-relaunch-app.sh points this at a scratch
# directory so a fresh build can be assembled and verified before the running
# instance is touched. Standalone callers get the normal dist/ path.
DIST="${AISM_DIST_DIR:-dist}"
APP="$DIST/$APP_NAME.app"
ZIP="$DIST/$APP_NAME.zip"
MANIFEST="$DIST/$APP_NAME.build.json"
MANIFEST_PLIST="$DIST/.$APP_NAME.build.plist"
# The recipient of a download has the ZIP, the checksum and the manifest, but
# no source checkout. The verification therefore has to travel with the
# artifact instead of living in this repository only.
VERIFIER="$DIST/verify-installed-build.sh"
case "$APP" in
    /*) APP_ABS="$APP" ;;
    *) APP_ABS="$(pwd -P)/$APP" ;;
esac
OUTPUT_EXECUTABLE="$APP_ABS/Contents/MacOS/$APP_NAME"
LOCAL_IDENTITY="AISM Local Signing"
NOTARY_PROFILE="${AISM_NOTARY_PROFILE:-}"
SOURCE_REVISION="$(./scripts/detect-source-state.sh revision)"
SOURCE_STATE="$(./scripts/detect-source-state.sh state)"

# Content fingerprint of the package-relevant working tree. Revision plus the
# coarse state cannot tell two different builds apart: two dirty trees on the
# same commit produce byte-identical provenance fields, and a stale dist/ from
# an older edit of the same commit is indistinguishable from a current one.
# The fingerprint is the same SHA-256 over tracked package content that the
# technical baseline pins (scripts/package-fingerprint.sh), so a manifest can
# be compared against a freshly recomputed value of the tree at hand.
#
# It never guesses: anything that is not a full SHA-256 - no checkout, no
# fingerprint script next to this one, a failed git - becomes "unknown", the
# same token detect-source-state.sh uses for "nothing can be attested here".
SOURCE_FINGERPRINT="$(./scripts/package-fingerprint.sh 2>/dev/null || true)"
if [[ ! "$SOURCE_FINGERPRINT" =~ ^[0-9a-f]{64}$ ]]; then
    SOURCE_FINGERPRINT="unknown"
fi

# "clean" and an unknown fingerprint cannot both be true. The state claims the
# strongest provenance this script can attest - a checkout with no uncommitted
# package-relevant change - while the fingerprint says the very content behind
# that claim could not be read. A manifest carrying both would be handed to a
# recipient as a trustworthy build whose contents nothing can pin, and every
# freshness comparison downstream (a recomputed fingerprint against the
# recorded one) would silently have nothing to compare against.
#
# There is no honest way to downgrade one of the two values here, so the run
# stops. This is unreachable in a working checkout: it means git answered but
# scripts/package-fingerprint.sh did not.
if [[ "$SOURCE_STATE" == "clean" && "$SOURCE_FINGERPRINT" == "unknown" ]]; then
    echo "Quellstand 'clean', aber der Inhalts-Fingerprint ist nicht bestimmbar." >&2
    echo "Ein sauberer Quellstand ohne Inhaltsnachweis wird nicht paketiert." >&2
    echo "Prüfen: ./scripts/package-fingerprint.sh" >&2
    exit 1
fi

# Never unlink a bundle whose executable is still running. The process would
# continue with old code under the freshly populated path, making it look like
# the latest build even though it is not. The wrapper performs an orderly
# shutdown, rebuild, verification and single-instance relaunch.
while IFS= read -r RUNNING_PID; do
    [[ -n "$RUNNING_PID" ]] || continue
    RUNNING_COMMAND="$(ps -p "$RUNNING_PID" -o command= 2>/dev/null || true)"
    if [[ "$RUNNING_COMMAND" == "$OUTPUT_EXECUTABLE" ]]; then
        echo "$APP läuft noch als PID $RUNNING_PID und wird nicht überschrieben." >&2
        echo "Verwende ./scripts/rebuild-and-relaunch-app.sh." >&2
        exit 1
    fi
done < <(pgrep -x "$APP_NAME" 2>/dev/null || true)

# Signing mode. Empty means auto: prefer the local identity when it exists,
# because an ad-hoc signature invalidates the Accessibility grant on every
# rebuild. "-" forces ad-hoc (CI), anything else is a Developer ID.
SIGNING_IDENTITY="${AISM_SIGNING_IDENTITY:-}"
if [[ -z "$SIGNING_IDENTITY" ]]; then
    # Captured first: under pipefail, `security | grep -q` fails whenever grep
    # closes the pipe on the first match before security has printed its
    # trailing summary line, and the local identity would be missed.
    IDENTITY_LISTING="$(security find-identity -p codesigning -v 2>/dev/null || true)"
    if grep -qF "\"$LOCAL_IDENTITY\"" <<<"$IDENTITY_LISTING"; then
        SIGNING_MODE="local"
        SIGNING_IDENTITY="$LOCAL_IDENTITY"
    else
        SIGNING_MODE="adhoc"
        SIGNING_IDENTITY="-"
    fi
elif [[ "$SIGNING_IDENTITY" == "-" ]]; then
    SIGNING_MODE="adhoc"
else
    SIGNING_MODE="developer-id"
fi

# Provenance gate. The guard used to test for "dirty" only, so the third state
# fell through it: a tree that is no git checkout at all reports "unknown", and
# "unknown" was accepted for a Developer-ID build. That failed open in exactly
# the case with the least evidence — an exported tarball or a stripped copy can
# attest nothing about what went into it, which is strictly less than a dirty
# checkout can. Anything other than "clean" is therefore rejected here.
if [[ "$SOURCE_STATE" != "clean" ]]; then
    if [[ "$SIGNING_MODE" == "developer-id" ]]; then
        case "$SOURCE_STATE" in
        dirty)
            echo "Developer-ID-Build aus lokal verändertem Quellstand abgelehnt." >&2
            ;;
        *)
            echo "Developer-ID-Build ohne nachweisbare Quellherkunft abgelehnt." >&2
            ;;
        esac
        echo "Quellstand: $SOURCE_STATE (verlangt: clean)" >&2
        exit 1
    fi
    case "$SOURCE_STATE" in
    dirty)
        echo "WARNUNG: Paket enthält lokale, nicht eingecheckte Änderungen."
        ;;
    *)
        echo "WARNUNG: Quellherkunft ist unbekannt (kein Git-Checkout)."
        ;;
    esac
fi

if [[ -n "$NOTARY_PROFILE" && "$SIGNING_MODE" != "developer-id" ]]; then
    echo "Notarisierung erfordert eine Developer-ID in AISM_SIGNING_IDENTITY." >&2
    echo "Aktueller Modus: $SIGNING_MODE" >&2
    exit 1
fi

# Target architectures. Default is a universal build (arm64 + x86_64);
# AISM_BUILD_ARCHES="arm64" produces a host-only build for quick local loops.
BUILD_ARCHES="${AISM_BUILD_ARCHES:-arm64 x86_64}"

# One invocation for all architectures. The products land wherever the active
# build system puts them: Swift 6.4's default swiftbuild returns the same
# `.build/out/Products/Release` for every --arch, so a per-arch loop overwrote
# one slice with the other, and the old native per-arch directory
# layout does not exist there. The build system itself reports where the
# products are; a multi-arch invocation yields universal executables, which
# the per-arch `lipo -info` check below asserts.
if [[ -z "${BUILD_ARCHES// /}" ]]; then
    echo "AISM_BUILD_ARCHES nennt keine Architektur." >&2
    exit 1
fi
ARCH_FLAGS=()
for ARCH in $BUILD_ARCHES; do
    ARCH_FLAGS+=(--arch "$ARCH")
done
echo "==> swift build -c release ${ARCH_FLAGS[*]}"
swift build -c release "${ARCH_FLAGS[@]}"
BIN_DIR="$(swift build -c release "${ARCH_FLAGS[@]}" --show-bin-path)"
if [[ -z "$BIN_DIR" || ! -d "$BIN_DIR" ]]; then
    echo "SwiftPM meldet kein gültiges Produktverzeichnis: '$BIN_DIR'" >&2
    exit 1
fi

echo "==> assembling bundle"
rm -rf "$APP"
rm -f "$ZIP" "$ZIP.sha256" "$MANIFEST" "$MANIFEST_PLIST" "$VERIFIER" \
    "$DIST/notary-result.json"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/aism" "$APP/Contents/MacOS/$APP_NAME"
cp "$BIN_DIR/aism-relay" "$APP/Contents/MacOS/aism-relay"
sed -e "s/__VERSION__/$APP_VERSION/" -e "s/__BUILD__/$APP_BUILD/" \
    -e "s/__RELEASE_CHANNEL__/$RELEASE_CHANNEL/" \
    -e "s/__SOURCE_REVISION__/$SOURCE_REVISION/" \
    -e "s/__SOURCE_STATE__/$SOURCE_STATE/" \
    Resources/Info.plist > "$APP/Contents/Info.plist"

echo "==> icon"
./scripts/generate-icon.sh "$APP/Contents/Resources"

RESOURCE_BUNDLE="$BIN_DIR/AISessionMonitor_AppKitUI.bundle"
if [[ ! -d "$RESOURCE_BUNDLE" ]]; then
    echo "Fehlendes SwiftPM-Resource-Bundle: $RESOURCE_BUNDLE" >&2
    exit 1
fi
cp -R "$RESOURCE_BUNDLE" "$APP/Contents/Resources/"

# Inside-out signing, the order notarization requires: every executable file
# apart from the main binary first (the relay helper today; a CLI or XPC
# helper tomorrow lands here without a script change), then every nested
# bundle (the SwiftPM resource bundle), then the app itself, which seals the
# main executable and the entitlements. The main executable is excluded from
# the first pass because codesign signs it as part of the bundle; signing it
# twice would be harmless but misleading in the log.
#
# `-perm +111` is BSD find on macOS. `-print0 | sort -z` gives a stable order
# so two runs over the same tree sign in the same sequence.
nested_executables() {
    find "$APP/Contents" -type f -perm +111 \
        ! -path "*/MacOS/$APP_NAME" ! -path '*/_CodeSignature/*' -print0 | sort -z
}
nested_bundles() {
    find "$APP/Contents" -mindepth 1 -type d \
        \( -name '*.bundle' -o -name '*.framework' -o -name '*.xpc' -o -name '*.app' \) \
        -prune -print0 | sort -z
}
sign_inside_out() {
    # sign_inside_out <codesign flags...>
    local item
    while IFS= read -r -d '' item; do
        codesign --force "$@" "$item"
    done < <(nested_executables)
    while IFS= read -r -d '' item; do
        codesign --force "$@" "$item"
    done < <(nested_bundles)
    codesign --force "$@" --entitlements Resources/AISessionMonitor.entitlements "$APP"
}

case "$SIGNING_MODE" in
adhoc)
    echo "==> codesign (ad-hoc, hardened runtime)"
    echo "WARNUNG: macOS-Bedienungshilfen binden die Freigabe an diesen konkreten Build."
    echo "         Nach einem Neubau den alten Eintrag entfernen und das neue Bundle hinzufügen."
    echo "         Dauerhaft lösen: ./scripts/create-local-signing-identity.sh"
    sign_inside_out -s - --options runtime
    ;;
local)
    echo "==> codesign (lokale Identität: $LOCAL_IDENTITY)"
    echo "         Die Bedienungshilfen-Freigabe überlebt damit Neubauten."
    # No timestamp: a secure timestamp needs Apple's server and says nothing
    # about a self-signed certificate.
    sign_inside_out --timestamp=none -s "$SIGNING_IDENTITY" --options runtime
    ;;
developer-id)
    echo "==> codesign (Developer ID, timestamp, hardened runtime)"
    sign_inside_out --timestamp -s "$SIGNING_IDENTITY" --options runtime
    ;;
esac

echo "==> verify"
codesign --verify --deep --strict --verbose=2 "$APP"
# --deep covers nested code the bundle references; this names every executable
# file explicitly, so a helper that --deep would skip still has to carry a
# valid signature of its own.
while IFS= read -r -d '' NESTED; do
    codesign --verify --strict "$NESTED"
done < <(nested_executables)
plutil -lint "$APP/Contents/Info.plist" >/dev/null
test -x "$APP/Contents/MacOS/$APP_NAME"
test -x "$APP/Contents/MacOS/aism-relay"
test -d "$APP/Contents/Resources/AISessionMonitor_AppKitUI.bundle"
for EXEC in "$APP/Contents/MacOS/$APP_NAME" "$APP/Contents/MacOS/aism-relay"; do
    LIPO_INFO="$(lipo -info "$EXEC")"
    echo "$LIPO_INFO"
    for ARCH in $BUILD_ARCHES; do
        if [[ "$LIPO_INFO" != *"$ARCH"* ]]; then
            echo "Architektur $ARCH fehlt in $EXEC" >&2
            exit 1
        fi
    done
done

# The designated requirement is what TCC stores when the user grants
# Accessibility. "certificate leaf" survives a rebuild, "cdhash" does not.
echo "==> designated requirement"
# The line may or may not carry codesign's leading "# " marker depending on the
# toolchain version. Matching only on a line START swallowed it silently on
# current macOS: the diagnostic printed nothing and the manifest field below
# was written empty, so neither told a reader whether the Accessibility grant
# survives a rebuild (certificate leaf) or not (cdhash).
codesign -d -r- "$APP" 2>&1 | grep 'designated =>' || true

echo "==> archive"
ditto -c -k --keepParent "$APP" "$ZIP"

if [[ -n "$NOTARY_PROFILE" ]]; then
    # The signing mode was already validated above: only developer-id reaches
    # this point with a notary profile set.
    echo "==> notarization"
    xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" \
        --wait --output-format json | tee "$DIST/notary-result.json"
    xcrun stapler staple "$APP"
    xcrun stapler validate "$APP"
    spctl --assess --type execute --verbose=2 "$APP"
    rm -f "$ZIP"
    ditto -c -k --keepParent "$APP" "$ZIP"
fi

(cd "$DIST" && shasum -a 256 "$APP_NAME.zip" > "$APP_NAME.zip.sha256")

echo "==> build manifest"
EXECUTABLE_SHA256="$(shasum -a 256 "$APP/Contents/MacOS/$APP_NAME" | awk '{print $1}')"
RELAY_SHA256="$(shasum -a 256 "$APP/Contents/MacOS/aism-relay" | awk '{print $1}')"
ZIP_SHA256="$(awk '{print $1}' "$ZIP.sha256")"
DESIGNATED_REQUIREMENT="$(
    codesign -d -r- "$APP" 2>&1 |
        sed -n 's/^#\{0,1\}[[:space:]]*designated => //p'
)"
if [[ -z "$DESIGNATED_REQUIREMENT" ]]; then
    echo "Designated Requirement konnte nicht gelesen werden." >&2
    exit 1
fi
plutil -create xml1 - > "$MANIFEST_PLIST"
plutil -insert version -string "$APP_VERSION" "$MANIFEST_PLIST"
plutil -insert build -string "$APP_BUILD" "$MANIFEST_PLIST"
plutil -insert releaseChannel -string "$RELEASE_CHANNEL" "$MANIFEST_PLIST"
plutil -insert sourceRevision -string "$SOURCE_REVISION" "$MANIFEST_PLIST"
plutil -insert sourceState -string "$SOURCE_STATE" "$MANIFEST_PLIST"
plutil -insert sourceFingerprint -string "$SOURCE_FINGERPRINT" "$MANIFEST_PLIST"
plutil -insert signingMode -string "$SIGNING_MODE" "$MANIFEST_PLIST"
plutil -insert architectures -array "$MANIFEST_PLIST"
ARCH_INDEX=0
for ARCH in $BUILD_ARCHES; do
    plutil -insert "architectures.$ARCH_INDEX" -string "$ARCH" "$MANIFEST_PLIST"
    ARCH_INDEX=$((ARCH_INDEX + 1))
done
plutil -insert executableSHA256 -string "$EXECUTABLE_SHA256" "$MANIFEST_PLIST"
plutil -insert relayExecutableSHA256 -string "$RELAY_SHA256" "$MANIFEST_PLIST"
plutil -insert zipSHA256 -string "$ZIP_SHA256" "$MANIFEST_PLIST"
plutil -insert designatedRequirement -string "$DESIGNATED_REQUIREMENT" "$MANIFEST_PLIST"
plutil -convert json -o "$MANIFEST" "$MANIFEST_PLIST"
rm -f "$MANIFEST_PLIST"

echo "==> standalone verifier"
cp scripts/verify-installed-build.sh "$VERIFIER"
chmod 755 "$VERIFIER"

echo "OK: $APP (version $APP_VERSION build $APP_BUILD, $RELEASE_CHANNEL)"
echo "OK: $ZIP + $ZIP.sha256"
echo "OK: $MANIFEST (source $SOURCE_REVISION, $SOURCE_STATE, fingerprint $SOURCE_FINGERPRINT)"
echo "OK: $VERIFIER (verifies this directory without a checkout)"
