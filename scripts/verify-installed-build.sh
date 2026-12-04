#!/bin/bash
# Verifies that an installed/copied app is the exact artifact described by a
# package-app.sh build manifest. This is read-only and safe for acceptance use.
#
# The check is deliberately source-free: it reads the manifest, the bundle and
# the archive only, never git and never the repository. package-app.sh ships a
# copy of this script next to the artifact, so a recipient who has nothing but
# the download can run it.
#
# Checked against the real bundle: version, build, release channel, source
# revision and state, both executable hashes, the ZIP hash (only when the ZIP
# lies next to the manifest), the architectures, the signing mode and the
# designated requirement. Every mismatch is fatal, and every manifest field
# that is missing is fatal too - an absent field must never compare equal to
# an unreadable bundle value.
#
# When the ZIP is not there, the run still ends successfully, but NOT with the
# same unqualified line as a complete run: the closing message then names the
# check that did not happen. A partial check that looks exactly like a full one
# is the same manufactured confidence a wrong OK would be.
# scripts/test-verify-installed-build.sh proves both on planted tampering.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"

# Standalone default: a copy of this script that sits next to the bundle and
# its manifest verifies exactly those, with no arguments and no checkout.
#
# The presence of EITHER sibling means "this is a downloaded artifact
# directory". A half-populated one is then an error, not a reason to look
# somewhere else: falling back to /Applications or to a repo-relative dist/
# would silently verify a DIFFERENT app than the one the caller is standing
# in, or report a missing dist/ path that has nothing to do with the download.
# Only when neither sibling exists do the historical in-repository defaults
# apply, so `./scripts/verify-installed-build.sh` inside the repository keeps
# checking the installed app against dist/ as before.
SIBLING_APP="$SCRIPT_DIR/AISessionMonitor.app"
SIBLING_MANIFEST="$SCRIPT_DIR/AISessionMonitor.build.json"
DEFAULT_APP="/Applications/AISessionMonitor.app"
DEFAULT_MANIFEST="dist/AISessionMonitor.build.json"
if [[ $# -eq 0 ]] && { [[ -e "$SIBLING_APP" ]] || [[ -e "$SIBLING_MANIFEST" ]]; }; then
    MISSING_SIBLINGS=()
    [[ -d "$SIBLING_APP" ]] || MISSING_SIBLINGS+=("$SIBLING_APP")
    [[ -f "$SIBLING_MANIFEST" ]] || MISSING_SIBLINGS+=("$SIBLING_MANIFEST")
    if [[ "${#MISSING_SIBLINGS[@]}" -gt 0 ]]; then
        echo "Unvollständiges Artefaktverzeichnis: $SCRIPT_DIR" >&2
        for MISSING in "${MISSING_SIBLINGS[@]}"; do
            echo "Fehlende Datei: $MISSING" >&2
        done
        echo "Die Prüfung weicht bewusst nicht auf einen anderen Pfad aus." >&2
        exit 1
    fi
    DEFAULT_APP="$SIBLING_APP"
    DEFAULT_MANIFEST="$SIBLING_MANIFEST"
fi

APP="${1:-$DEFAULT_APP}"
MANIFEST="${2:-$DEFAULT_MANIFEST}"
EXECUTABLE="$APP/Contents/MacOS/AISessionMonitor"
RELAY_EXECUTABLE="$APP/Contents/MacOS/aism-relay"
PLIST="$APP/Contents/Info.plist"

if [[ ! -d "$APP" || ! -x "$EXECUTABLE" || ! -x "$RELAY_EXECUTABLE" \
      || ! -f "$PLIST" ]]; then
    echo "Ungültiges App-Bundle: $APP" >&2
    exit 1
fi
if [[ ! -f "$MANIFEST" ]]; then
    echo "Buildmanifest fehlt: $MANIFEST" >&2
    exit 1
fi

require_manifest_value() {
    # Every manifest read goes through here: a missing field is an error that
    # names the field, never an empty string that would silently compare equal
    # to an unreadable bundle value.
    #
    # The result has to be captured by a plain assignment
    # (VALUE="$(require_manifest_value x)" || exit 1), never inline as an
    # argument of another command. `exit` inside a command substitution only
    # ends the substitution's subshell, and in argument position `set -e` does
    # not see that failure at all - the message would be printed to stderr and
    # the comparison would then proceed against the empty string anyway, which
    # is exactly the swallowed failure this helper exists to prevent.
    local value
    if ! value="$(plutil -extract "$1" raw -o - "$MANIFEST" 2>/dev/null)"; then
        echo "Manifestfeld $1 fehlt: $MANIFEST" >&2
        exit 1
    fi
    printf '%s\n' "$value"
}

assert_equal() {
    local label="$1"
    local expected="$2"
    local actual="$3"
    if [[ "$expected" != "$actual" ]]; then
        echo "$label stimmt nicht überein: erwartet '$expected', erhalten '$actual'" >&2
        exit 1
    fi
}

# Read every claim first, each into its own variable, so a missing field ends
# the run by name here instead of being compared as an empty string.
MANIFEST_VERSION="$(require_manifest_value version)" || exit 1
MANIFEST_BUILD="$(require_manifest_value build)" || exit 1
MANIFEST_RELEASE_CHANNEL="$(require_manifest_value releaseChannel)" || exit 1
MANIFEST_SOURCE_REVISION="$(require_manifest_value sourceRevision)" || exit 1
MANIFEST_SOURCE_STATE="$(require_manifest_value sourceState)" || exit 1
MANIFEST_EXECUTABLE_SHA256="$(require_manifest_value executableSHA256)" || exit 1
MANIFEST_RELAY_SHA256="$(require_manifest_value relayExecutableSHA256)" || exit 1

assert_equal "Version" "$MANIFEST_VERSION" \
    "$(plutil -extract CFBundleShortVersionString raw -o - "$PLIST")"
assert_equal "Build" "$MANIFEST_BUILD" \
    "$(plutil -extract CFBundleVersion raw -o - "$PLIST")"
assert_equal "Releasekanal" "$MANIFEST_RELEASE_CHANNEL" \
    "$(plutil -extract AISMReleaseChannel raw -o - "$PLIST")"
assert_equal "Quellrevision" "$MANIFEST_SOURCE_REVISION" \
    "$(plutil -extract AISMSourceRevision raw -o - "$PLIST")"
assert_equal "Quellzustand" "$MANIFEST_SOURCE_STATE" \
    "$(plutil -extract AISMSourceState raw -o - "$PLIST")"
assert_equal "Executable SHA-256" "$MANIFEST_EXECUTABLE_SHA256" \
    "$(shasum -a 256 "$EXECUTABLE" | awk '{print $1}')"
assert_equal "Relay SHA-256" "$MANIFEST_RELAY_SHA256" \
    "$(shasum -a 256 "$RELAY_EXECUTABLE" | awk '{print $1}')"

# The archive is not part of every check: an installed app in /Applications has
# no ZIP next to it, and a download directory may have had it deleted after
# unpacking. Whether the comparison happened is therefore recorded, because the
# closing message has to say so.
ZIP_PATH="$(dirname "$MANIFEST")/AISessionMonitor.zip"
ZIP_VERIFIED=0
if [[ "$(basename "$APP")" == "AISessionMonitor.app" && -f "$ZIP_PATH" ]]; then
    MANIFEST_ZIP_SHA256="$(require_manifest_value zipSHA256)" || exit 1
    assert_equal "ZIP SHA-256" "$MANIFEST_ZIP_SHA256" \
        "$(shasum -a 256 "$ZIP_PATH" | awk '{print $1}')"
    ZIP_VERIFIED=1
fi

# --- architectures ----------------------------------------------------------
# `lipo` is only a Command-Line-Tools stub in /usr/bin, so a recipient without
# Xcode cannot run it. `file`, `codesign` and `plutil` are real base-system
# binaries, so the standalone check keeps working on a plain macOS install.
bundle_architectures() {
    # bundle_architectures <mach-o file>; one architecture per line.
    local path="$1" first
    first="$(/usr/bin/file -b "$path" 2>/dev/null | head -1)"
    case "$first" in
    "Mach-O universal binary"*)
        # Slices are listed as "[arm64:...]" or, when the slice description is
        # elided, as "[arm64]". Both forms have to be read.
        printf '%s\n' "$first" |
            grep -o '\[[A-Za-z0-9_]\{1,\}[]:]' |
            tr -d '[]:'
        ;;
    "Mach-O"*)
        printf '%s\n' "${first##* }"
        ;;
    *)
        return 1
        ;;
    esac
}

normalized_architectures() {
    # Order is not part of the claim: `file` reports the fat-header order while
    # the manifest carries the build order.
    sort | tr '\n' ' ' | sed -e 's/  */ /g' -e 's/^ //' -e 's/ $//'
}

# The manifest's architectures field is read as the structure it claims to be,
# not as text. Flattening the JSON first (`tr -d '[]"' | tr ',' '\n'`) destroyed
# exactly the boundaries that carry the claim: the genuine ["arm64","x86_64"],
# the merged single element ["arm64 x86_64"] and a bare scalar "arm64 x86_64"
# all normalised to the identical string, so a manifest that claimed one fused
# architecture name for a universal bundle passed as if it had listed two.
#
# Every element is therefore read by its own key path and has to be a single
# clean architecture token. `raw` on a nested array or dictionary prints its
# element COUNT, so the token pattern deliberately requires a leading letter:
# a smuggled ["arm64", ["x86_64"]] would otherwise arrive here as "1".
#
# `|| true` so a missing field reaches the explicit message below instead of
# ending the run silently through `set -e`.
if ! plutil -extract architectures raw -o - "$MANIFEST" >/dev/null 2>&1; then
    echo "Manifestfeld architectures fehlt: $MANIFEST" >&2
    exit 1
fi
MANIFEST_ARCHITECTURES_JSON="$(
    plutil -extract architectures json -o - "$MANIFEST" 2>/dev/null
)" || true
if [[ "${MANIFEST_ARCHITECTURES_JSON:0:1}" != "[" ]]; then
    echo "Manifestfeld architectures ist kein JSON-Array: $MANIFEST" >&2
    exit 1
fi
MANIFEST_ARCHITECTURE_LIST=()
ARCHITECTURE_INDEX=0
while ARCHITECTURE_ELEMENT="$(
    plutil -extract "architectures.$ARCHITECTURE_INDEX" raw -o - "$MANIFEST" 2>/dev/null
)"; do
    if [[ ! "$ARCHITECTURE_ELEMENT" =~ ^[A-Za-z][A-Za-z0-9_]*$ ]]; then
        echo "Manifestfeld architectures enthält keinen einzelnen Architekturnamen:" >&2
        echo "Element $ARCHITECTURE_INDEX: '$ARCHITECTURE_ELEMENT'" >&2
        exit 1
    fi
    MANIFEST_ARCHITECTURE_LIST+=("$ARCHITECTURE_ELEMENT")
    ARCHITECTURE_INDEX=$((ARCHITECTURE_INDEX + 1))
done
if [[ "${#MANIFEST_ARCHITECTURE_LIST[@]}" -eq 0 ]]; then
    echo "Manifestfeld architectures ist leer: $MANIFEST" >&2
    exit 1
fi
MANIFEST_ARCHITECTURES="$(
    printf '%s\n' "${MANIFEST_ARCHITECTURE_LIST[@]}" | normalized_architectures
)"
for BINARY in "$EXECUTABLE" "$RELAY_EXECUTABLE"; do
    if ! BINARY_ARCHITECTURES="$(bundle_architectures "$BINARY" | normalized_architectures)" \
        || [[ -z "$BINARY_ARCHITECTURES" ]]; then
        echo "Architekturen nicht lesbar: $BINARY" >&2
        exit 1
    fi
    assert_equal "Architekturen ($(basename "$BINARY"))" "$MANIFEST_ARCHITECTURES" \
        "$BINARY_ARCHITECTURES"
done

# --- signature --------------------------------------------------------------
# Read the claims first: require_manifest_value reports a missing field and
# ends the run there, instead of letting an empty string be compared.
MANIFEST_SIGNING_MODE="$(require_manifest_value signingMode)" || exit 1
MANIFEST_DESIGNATED_REQUIREMENT="$(require_manifest_value designatedRequirement)" || exit 1

if ! SIGNATURE_INFO="$(codesign -dv --verbose=4 "$APP" 2>&1)"; then
    echo "Signatur nicht lesbar: $APP" >&2
    echo "$SIGNATURE_INFO" >&2
    exit 1
fi

# The manifest's signingMode is a claim about how much the signature is worth,
# so it is checked against the signature itself, not merely against its own
# spelling. "local" is the self-signed identity from
# create-local-signing-identity.sh: a real certificate that survives rebuilds,
# but no Developer ID.
if grep -q '^Signature=adhoc$' <<<"$SIGNATURE_INFO"; then
    ACTUAL_SIGNING_MODE="adhoc"
else
    SIGNING_AUTHORITY="$(sed -n 's/^Authority=//p' <<<"$SIGNATURE_INFO" | head -1)"
    if [[ -z "$SIGNING_AUTHORITY" ]]; then
        echo "Signatur ohne Zertifikatskette und ohne Ad-hoc-Kennung: $APP" >&2
        exit 1
    fi
    case "$SIGNING_AUTHORITY" in
    "Developer ID Application"*) ACTUAL_SIGNING_MODE="developer-id" ;;
    *) ACTUAL_SIGNING_MODE="local" ;;
    esac
fi
assert_equal "Signaturmodus" "$MANIFEST_SIGNING_MODE" "$ACTUAL_SIGNING_MODE"

# The designated requirement is what TCC stores for the Accessibility grant.
# A manifest that names a different one describes a different bundle, even
# when every hash above matched.
ACTUAL_DESIGNATED_REQUIREMENT="$(
    codesign -d -r- "$APP" 2>&1 |
        sed -n 's/^#\{0,1\}[[:space:]]*designated => //p'
)"
if [[ -z "$ACTUAL_DESIGNATED_REQUIREMENT" ]]; then
    echo "Designated Requirement nicht lesbar: $APP" >&2
    exit 1
fi
assert_equal "Designated Requirement" "$MANIFEST_DESIGNATED_REQUIREMENT" \
    "$ACTUAL_DESIGNATED_REQUIREMENT"

codesign --verify --deep --strict "$APP"

# The closing line is the only thing most callers read, so it must not claim
# more than the run did. An absent ZIP skips one comparison; saying so is the
# difference between a checked download and one that merely looks checked.
if [[ "$ZIP_VERIFIED" == "1" ]]; then
    echo "OK: $APP entspricht $(basename "$MANIFEST")"
else
    echo "TEILWEISE GEPRUEFT: $APP entspricht $(basename "$MANIFEST"),"
    echo "aber der ZIP-Hash (zipSHA256) wurde NICHT geprüft: $ZIP_PATH fehlt."
    echo "Für die vollständige Prüfung AISessionMonitor.zip daneben legen."
fi
