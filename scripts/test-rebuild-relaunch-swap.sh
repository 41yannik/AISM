#!/bin/bash
# Proves that the staging swap of scripts/rebuild-and-relaunch-app.sh moves ALL
# FIVE outputs of a packaging run into dist/, the shipped standalone verifier
# included, and that it refuses an incomplete staging directory before it
# renames anything.
#
# Why this needs its own test: the verifier copy next to the artifact is the
# only thing a recipient of the download can check it with. It is also the
# youngest of the five outputs and the easiest one for the swap to forget, and
# a forgotten one is invisible in a green run - dist/ then simply carries the
# verifier of an EARLIER run next to a new manifest, which still executes and
# still prints OK for the wrong pairing.
#
# The swap is exercised through the script's `--swap-only <dist-directory>`
# entry point, so no build, no GUI session, no socket and no running instance
# are required. Everything happens in a throwaway directory outside the
# repository; the real dist/ is never read and never written.
set -euo pipefail
cd "$(dirname "$0")/.."

REPOSITORY_ROOT="$(pwd -P)"
REBUILD_SCRIPT="$REPOSITORY_ROOT/scripts/rebuild-and-relaunch-app.sh"
REPOSITORY_VERIFIER="$REPOSITORY_ROOT/scripts/verify-installed-build.sh"
FIXTURE_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/aism-swap.XXXXXX")"
trap 'rm -rf "$FIXTURE_ROOT"' EXIT

APP_NAME="AISessionMonitor"
OLD_MARKER="OLD-RUN"
NEW_MARKER="NEW-RUN"

case "$FIXTURE_ROOT/" in
"$REPOSITORY_ROOT"/*)
    echo "Das Fixture liegt innerhalb des Repositories: $FIXTURE_ROOT" >&2
    exit 1
    ;;
esac

# --- fixtures ---------------------------------------------------------------
make_artifact() {
    # make_artifact <directory> <marker> [verifier-mode]
    # A minimal stand-in for one packaging run: the four artifact files plus
    # the shipped verifier. The bundle is a directory with an executable, which
    # is all the swap looks at; nothing here is signed or verified, because the
    # swap does neither.
    #
    # verifier-mode:
    #   marker (default) - a throwaway script carrying <marker>. Used for the
    #     PREVIOUS run, so "the new verifier is there" can never be satisfied by
    #     the leftover of the run before it.
    #   repository       - a copy of scripts/verify-installed-build.sh, which is
    #     what package-app.sh puts into its output directory. Used for the
    #     staged run, so the swapped-in file can be compared byte for byte
    #     against the current repository script.
    #   none             - no verifier at all.
    #   not-executable   - the repository script without the executable bit.
    local directory="$1" marker="$2" verifier_mode="${3:-marker}"
    mkdir -p "$directory/$APP_NAME.app/Contents/MacOS"
    printf '#!/bin/bash\necho %s\n' "$marker" \
        > "$directory/$APP_NAME.app/Contents/MacOS/$APP_NAME"
    chmod 755 "$directory/$APP_NAME.app/Contents/MacOS/$APP_NAME"
    printf '%s zip\n' "$marker" > "$directory/$APP_NAME.zip"
    printf '%s checksum\n' "$marker" > "$directory/$APP_NAME.zip.sha256"
    printf '{"marker":"%s"}\n' "$marker" > "$directory/$APP_NAME.build.json"
    case "$verifier_mode" in
    none)
        ;;
    not-executable)
        cp "$REPOSITORY_VERIFIER" "$directory/verify-installed-build.sh"
        chmod 644 "$directory/verify-installed-build.sh"
        ;;
    repository)
        cp "$REPOSITORY_VERIFIER" "$directory/verify-installed-build.sh"
        chmod 755 "$directory/verify-installed-build.sh"
        ;;
    marker)
        printf '#!/bin/bash\necho %s verifier\n' "$marker" \
            > "$directory/verify-installed-build.sh"
        chmod 755 "$directory/verify-installed-build.sh"
        ;;
    *)
        echo "Unbekannter Verifier-Modus: $verifier_mode" >&2
        exit 2
        ;;
    esac
}

run_swap() {
    # run_swap <dist-directory>; prints combined output, returns the exit code.
    local dist="$1" status=0
    set +e
    "$REBUILD_SCRIPT" --swap-only "$dist" 2>&1
    status=$?
    set -e
    return $status
}

run_swap_from() {
    # run_swap_from <working-directory> <dist-argument>; same, but the script is
    # invoked FROM <working-directory>, so a relative <dist-argument> is the
    # caller's own path.
    local working_directory="$1" dist="$2" status=0
    set +e
    (cd "$working_directory" && "$REBUILD_SCRIPT" --swap-only "$dist" 2>&1)
    status=$?
    set -e
    return $status
}

# --- 1. the swap carries the shipped verifier across -------------------------
DIST_ONE="$FIXTURE_ROOT/dist-1"
make_artifact "$DIST_ONE" "$OLD_MARKER"
make_artifact "$DIST_ONE/.staging" "$NEW_MARKER" repository

SWAP_STATUS=0
SWAP_OUTPUT="$(run_swap "$DIST_ONE")" || SWAP_STATUS=$?
if [[ "$SWAP_STATUS" != "0" ]]; then
    echo "Der Staging-Swap schlug fehl, obwohl das Staging vollständig war:" >&2
    echo "$SWAP_OUTPUT" >&2
    exit 1
fi

SWAPPED_VERIFIER="$DIST_ONE/verify-installed-build.sh"
if [[ ! -f "$SWAPPED_VERIFIER" ]]; then
    echo "Nach dem Swap fehlt der mitgelieferte Verifier: $SWAPPED_VERIFIER" >&2
    exit 1
fi
if [[ ! -x "$SWAPPED_VERIFIER" ]]; then
    echo "Der mitgelieferte Verifier ist nach dem Swap nicht ausführbar:" >&2
    ls -l "$SWAPPED_VERIFIER" >&2
    exit 1
fi
if ! cmp -s "$SWAPPED_VERIFIER" "$REPOSITORY_VERIFIER"; then
    echo "Nach dem Swap steht ein fremder Verifier in $DIST_ONE." >&2
    echo "Erwartet: eine Kopie von $REPOSITORY_VERIFIER" >&2
    exit 1
fi

# Vorhanden, ausführbar und byteidentisch heißt noch nicht lauffähig: eine
# Kopie mit zerschossener Shebang-Zeile oder ein Rename, das den Inhalt hinter
# einem toten Symlink zurücklässt, bestünde alle drei Prüfungen und wäre für
# den Empfänger des Downloads trotzdem wertlos. Der getauschte Verifier wird
# deshalb ausgeführt, und zwar genau so, wie ein Empfänger ihn aufruft:
# argumentlos aus dem Artefaktverzeichnis heraus.
#
# Das Fixture-Bundle ist absichtlich unvollständig (es hat kein aism-relay),
# also muss der Lauf mit der dokumentierten Ablehnung enden, nicht mit einer
# Freigabe: das beweist zugleich, dass das Skript wirklich läuft und dass es
# nichts abnickt. Der vollständige Durchlauf gegen ein echtes, entpacktes ZIP
# steht in scripts/test-verify-installed-build.sh, Abschnitt 6.
SWAPPED_VERIFIER_STATUS=0
SWAPPED_VERIFIER_OUTPUT="$(cd "$DIST_ONE" && ./verify-installed-build.sh 2>&1)" \
    || SWAPPED_VERIFIER_STATUS=$?
if [[ "$SWAPPED_VERIFIER_STATUS" == "0" ]] \
    || grep -q '^OK: ' <<<"$SWAPPED_VERIFIER_OUTPUT"; then
    echo "Der getauschte Verifier hat das unvollständige Fixture-Bundle" >&2
    echo "abgenommen:" >&2
    echo "$SWAPPED_VERIFIER_OUTPUT" >&2
    exit 1
fi
if ! grep -qF "Ungültiges App-Bundle" <<<"$SWAPPED_VERIFIER_OUTPUT"; then
    echo "Der getauschte Verifier ist nicht bis zu seiner eigenen Prüfung" >&2
    echo "gekommen, er ist also nicht lauffähig:" >&2
    echo "$SWAPPED_VERIFIER_OUTPUT" >&2
    exit 1
fi

# The other four outputs have to come from the same run, otherwise the verifier
# would be current next to a stale artifact - the mirror image of the bug.
assert_new_marker() {
    # assert_new_marker <file>
    local path="$1"
    if ! grep -qF "$NEW_MARKER" "$path"; then
        echo "Nach dem Swap stammt $path nicht aus dem Staging-Lauf:" >&2
        cat "$path" >&2
        exit 1
    fi
}
assert_new_marker "$DIST_ONE/$APP_NAME.app/Contents/MacOS/$APP_NAME"
assert_new_marker "$DIST_ONE/$APP_NAME.zip"
assert_new_marker "$DIST_ONE/$APP_NAME.zip.sha256"
assert_new_marker "$DIST_ONE/$APP_NAME.build.json"

# Nothing of the old run and nothing of the swap machinery may survive.
if [[ -e "$DIST_ONE/.staging" ]]; then
    echo "Das Staging-Verzeichnis wurde nach dem Swap nicht aufgeräumt." >&2
    exit 1
fi
LEFTOVERS="$(cd "$DIST_ONE" && ls -A | grep -F '.swap-' || true)"
if [[ -n "$LEFTOVERS" ]]; then
    echo "Der Swap hat Zwischenstände hinterlassen:" >&2
    echo "$LEFTOVERS" >&2
    exit 1
fi
UNEXPECTED="$(
    cd "$DIST_ONE" && ls -A |
        grep -vxE "$APP_NAME\.app|$APP_NAME\.build\.json|$APP_NAME\.zip|$APP_NAME\.zip\.sha256|verify-installed-build\.sh" || true
)"
if [[ -n "$UNEXPECTED" ]]; then
    echo "Nach dem Swap steht mehr als der Download in $DIST_ONE:" >&2
    echo "$UNEXPECTED" >&2
    exit 1
fi
echo "OK: der Staging-Swap übernimmt alle fünf Ausgaben, der mitgelieferte"
echo "OK: Verifier bleibt vorhanden, identisch zum Repo-Skript und läuft nach"
echo "OK: dem Swap argumentlos bis in seine eigene Prüfung hinein."

# --- 2. an incomplete staging run is refused before anything moves -----------
assert_untouched_old_artifact() {
    # assert_untouched_old_artifact <dist-directory> <label>
    local dist="$1" label="$2" path
    for path in "$dist/$APP_NAME.app/Contents/MacOS/$APP_NAME" \
        "$dist/$APP_NAME.zip" "$dist/$APP_NAME.zip.sha256" \
        "$dist/$APP_NAME.build.json" "$dist/verify-installed-build.sh"; do
        if [[ ! -e "$path" ]]; then
            echo "$label: der abgelehnte Swap hat $path entfernt." >&2
            exit 1
        fi
        if ! grep -qF "$OLD_MARKER" "$path"; then
            echo "$label: der abgelehnte Swap hat $path bereits ersetzt." >&2
            exit 1
        fi
    done
    if [[ ! -x "$dist/verify-installed-build.sh" ]]; then
        echo "$label: der bisherige Verifier ist nicht mehr ausführbar." >&2
        exit 1
    fi
    if [[ -n "$(cd "$dist" && ls -A | grep -F '.swap-' || true)" ]]; then
        echo "$label: der abgelehnte Swap hat bereits umbenannt." >&2
        exit 1
    fi
}

DIST_TWO="$FIXTURE_ROOT/dist-2"
make_artifact "$DIST_TWO" "$OLD_MARKER"
make_artifact "$DIST_TWO/.staging" "$NEW_MARKER" none

MISSING_STATUS=0
MISSING_OUTPUT="$(run_swap "$DIST_TWO")" || MISSING_STATUS=$?
if [[ "$MISSING_STATUS" == "0" ]]; then
    echo "Ein Staging ohne mitgelieferten Verifier wurde akzeptiert:" >&2
    echo "$MISSING_OUTPUT" >&2
    exit 1
fi
if ! grep -qF "verify-installed-build.sh" <<<"$MISSING_OUTPUT"; then
    echo "Die Ablehnung nennt die fehlende Datei nicht:" >&2
    echo "$MISSING_OUTPUT" >&2
    exit 1
fi
assert_untouched_old_artifact "$DIST_TWO" "Fehlender Verifier"

# --- 3. a non-executable staged verifier counts as incomplete ----------------
# A file that exists but cannot be run is worth exactly nothing to a recipient,
# so it must not pass as "the verifier shipped".
DIST_THREE="$FIXTURE_ROOT/dist-3"
make_artifact "$DIST_THREE" "$OLD_MARKER"
make_artifact "$DIST_THREE/.staging" "$NEW_MARKER" not-executable

UNEXECUTABLE_STATUS=0
UNEXECUTABLE_OUTPUT="$(run_swap "$DIST_THREE")" || UNEXECUTABLE_STATUS=$?
if [[ "$UNEXECUTABLE_STATUS" == "0" ]]; then
    echo "Ein nicht ausführbarer Staging-Verifier wurde akzeptiert:" >&2
    echo "$UNEXECUTABLE_OUTPUT" >&2
    exit 1
fi
if ! grep -qF "ausführbaren Standalone-Verifier" <<<"$UNEXECUTABLE_OUTPUT"; then
    echo "Die Ablehnung nennt den nicht ausführbaren Verifier nicht:" >&2
    echo "$UNEXECUTABLE_OUTPUT" >&2
    exit 1
fi
assert_untouched_old_artifact "$DIST_THREE" "Nicht ausführbarer Verifier"
echo "OK: ein unvollständiger oder nicht ausführbarer Staging-Verifier wird"
echo "OK: abgelehnt, bevor der Swap irgendetwas umbenennt."

# --- 4. the entry point rejects anything it does not understand --------------
# --swap-only is a test entry point, not a second way to run the real cycle. A
# typo must not silently start a build-and-relaunch against this checkout.
ARGUMENT_STATUS=0
ARGUMENT_OUTPUT="$("$REBUILD_SCRIPT" --swap-onlyy "$FIXTURE_ROOT" 2>&1)" \
    || ARGUMENT_STATUS=$?
if [[ "$ARGUMENT_STATUS" != "2" ]]; then
    echo "Ein unbekanntes Argument wurde nicht mit Status 2 abgelehnt:" >&2
    echo "$ARGUMENT_OUTPUT" >&2
    exit 1
fi
ARGUMENT_STATUS=0
ARGUMENT_OUTPUT="$("$REBUILD_SCRIPT" --swap-only 2>&1)" || ARGUMENT_STATUS=$?
if [[ "$ARGUMENT_STATUS" != "2" ]]; then
    echo "--swap-only ohne Verzeichnis wurde nicht mit Status 2 abgelehnt:" >&2
    echo "$ARGUMENT_OUTPUT" >&2
    exit 1
fi
echo "OK: unbekannte Argumente und ein fehlendes Zielverzeichnis werden"
echo "OK: abgelehnt, ohne den vollen Rebuild-Zyklus zu starten."

# --- 5. the first run: a dist/ that has no previous artifact ------------------
# Every rename-aside in the swap is written as `[[ -e <path> ]] && mv …`. On the
# very first packaging run into a fresh checkout none of the five paths exists,
# so every one of those guards is false and the last of them leaves the
# function's last-executed status at 1. A swap that ended there - or that
# treated "nothing to move aside" as an error - would fail exactly once per
# machine, on the first run, where nobody has a previous dist/ to fall back on.
# The four sections above all start from a populated directory and therefore
# cannot see it.
DIST_FOUR="$FIXTURE_ROOT/dist-4"
mkdir -p "$DIST_FOUR"
make_artifact "$DIST_FOUR/.staging" "$NEW_MARKER" repository

FIRST_RUN_STATUS=0
FIRST_RUN_OUTPUT="$(run_swap "$DIST_FOUR")" || FIRST_RUN_STATUS=$?
if [[ "$FIRST_RUN_STATUS" != "0" ]]; then
    echo "Der Swap in ein leeres dist/ schlug fehl:" >&2
    echo "$FIRST_RUN_OUTPUT" >&2
    exit 1
fi
for REQUIRED in "$APP_NAME.app/Contents/MacOS/$APP_NAME" "$APP_NAME.zip" \
    "$APP_NAME.zip.sha256" "$APP_NAME.build.json" "verify-installed-build.sh"; do
    if [[ ! -e "$DIST_FOUR/$REQUIRED" ]]; then
        echo "Nach dem ersten Swap fehlt $DIST_FOUR/$REQUIRED." >&2
        exit 1
    fi
done
assert_new_marker "$DIST_FOUR/$APP_NAME.app/Contents/MacOS/$APP_NAME"
if ! cmp -s "$DIST_FOUR/verify-installed-build.sh" "$REPOSITORY_VERIFIER"; then
    echo "Der erste Swap hat keinen aktuellen Verifier hinterlassen." >&2
    exit 1
fi
if [[ ! -x "$DIST_FOUR/verify-installed-build.sh" ]]; then
    echo "Der Verifier des ersten Swaps ist nicht ausführbar." >&2
    exit 1
fi
if [[ -e "$DIST_FOUR/.staging" ]]; then
    echo "Das Staging-Verzeichnis des ersten Swaps wurde nicht aufgeräumt." >&2
    exit 1
fi
echo "OK: der erste Swap in ein dist/ ohne Vorgängerartefakt läuft durch und"
echo "OK: hinterlässt alle fünf Ausgaben."

# --- 6. a relative --swap-only path belongs to the caller, not to the repo ----
# The script cd's into the repository root for its own convenience before it
# resolves anything. A relative argument used to be joined onto THAT directory,
# so `--swap-only dist-5` from any other shell silently addressed
# <repository>/dist-5 - a directory the caller never named, most likely does
# not have, and in the one case where it does exist would be swapped by
# surprise. The path has to be anchored to the working directory the caller
# actually stood in.
#
# The proof works without writing anything into the repository: the fixture
# lives only under the outside directory, so a repository-anchored resolution
# finds no staging directory at all and the swap fails. A pass therefore means
# the caller's directory was used.
OUTSIDE="$FIXTURE_ROOT/outside"
RELATIVE_DIST_NAME="dist-5"
mkdir -p "$OUTSIDE"
DIST_FIVE="$OUTSIDE/$RELATIVE_DIST_NAME"
make_artifact "$DIST_FIVE" "$OLD_MARKER"
make_artifact "$DIST_FIVE/.staging" "$NEW_MARKER" repository

if [[ -e "$REPOSITORY_ROOT/$RELATIVE_DIST_NAME" ]]; then
    echo "Der Fall ist unbrauchbar: $REPOSITORY_ROOT/$RELATIVE_DIST_NAME" >&2
    echo "existiert bereits, ein repo-relativer Bezug wäre nicht unterscheidbar." >&2
    exit 1
fi

RELATIVE_STATUS=0
RELATIVE_OUTPUT="$(run_swap_from "$OUTSIDE" "$RELATIVE_DIST_NAME")" \
    || RELATIVE_STATUS=$?
if [[ "$RELATIVE_STATUS" != "0" ]]; then
    echo "Ein relativer --swap-only-Pfad aus einem Verzeichnis außerhalb des" >&2
    echo "Repositories wurde nicht gegen das Aufrufverzeichnis aufgelöst:" >&2
    echo "$RELATIVE_OUTPUT" >&2
    exit 1
fi
for REQUIRED in "$APP_NAME.app/Contents/MacOS/$APP_NAME" "$APP_NAME.zip" \
    "$APP_NAME.zip.sha256" "$APP_NAME.build.json" "verify-installed-build.sh"; do
    if [[ ! -e "$DIST_FIVE/$REQUIRED" ]]; then
        echo "Nach dem relativen Swap fehlt $DIST_FIVE/$REQUIRED." >&2
        exit 1
    fi
done
assert_new_marker "$DIST_FIVE/$APP_NAME.app/Contents/MacOS/$APP_NAME"
assert_new_marker "$DIST_FIVE/$APP_NAME.zip"
assert_new_marker "$DIST_FIVE/$APP_NAME.zip.sha256"
assert_new_marker "$DIST_FIVE/$APP_NAME.build.json"
if [[ -e "$DIST_FIVE/.staging" ]]; then
    echo "Das Staging des relativen Swaps wurde nicht aufgeräumt." >&2
    exit 1
fi
# The message names the directory the caller meant, not the repository root.
# Compared in its symlink-resolved form, because that is what the script prints
# (`mktemp -d` hands out /var/folders/..., which is a symlink to /private/var).
RESOLVED_DIST_FIVE="$(cd "$DIST_FIVE" && pwd -P)"
if ! grep -qF "$RESOLVED_DIST_FIVE" <<<"$RELATIVE_OUTPUT"; then
    echo "Die Erfolgsmeldung nennt nicht das Verzeichnis des Aufrufers:" >&2
    echo "$RELATIVE_OUTPUT" >&2
    exit 1
fi
# And nothing was created inside the repository on the way.
if [[ -e "$REPOSITORY_ROOT/$RELATIVE_DIST_NAME" ]]; then
    echo "Der relative Swap hat $REPOSITORY_ROOT/$RELATIVE_DIST_NAME angelegt." >&2
    exit 1
fi
echo "OK: ein relativer --swap-only-Pfad wird gegen das Arbeitsverzeichnis des"
echo "OK: Aufrufers aufgelöst, nicht gegen das Repository-Wurzelverzeichnis."

# The default (no argument) stays anchored to the repository: DIST_BASE is only
# switched to the caller's directory on the --swap-only branch. Running the
# argumentless entry point here is deliberately NOT done - it is the real cycle
# and would build, stop the running GUI instance and relaunch it.
