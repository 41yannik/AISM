#!/bin/bash
# Rebuilds the committed package-relevant source and replaces every running
# AISessionMonitor GUI instance with exactly the verified dist bundle.
#
# Build, package and verify happen in a staging directory FIRST, before the
# running instance is touched. Only once a verified bundle exists does this
# stop the old instance and swap the staged one into place. A packaging
# failure (a transient codesign/icon/build error) therefore leaves the running
# app exactly as it was, instead of stopping it and then having nothing to
# relaunch.
set -euo pipefail

# Where the caller actually stood, captured BEFORE the convenience cd below.
# A relative --swap-only path means "relative to my shell", not "relative to
# the repository this script happens to live in": resolving it after the cd
# would silently operate on a completely different directory, and on the very
# directory the caller is least likely to have meant.
CALLER_DIRECTORY="$(pwd -P)"
cd "$(dirname "$0")/.."
REPOSITORY_ROOT="$(pwd -P)"

APP_NAME="AISessionMonitor"
BUNDLE_ID="de.yannik.AISessionMonitor"

# Modes. The default is the full cycle: guard, build, verify, stop, swap,
# relaunch, prove one instance.
#
# `--swap-only <dist-directory>` runs the staging swap and nothing else: no
# build, no process management, no relaunch. It exists so the swap can be
# proven on a fixture by scripts/test-rebuild-relaunch-swap.sh. Without it, the
# only way to observe whether the swap keeps all five outputs together would be
# a full rebuild plus a GUI session, which neither CI nor a headless machine
# has - and a silently dropped shipped verifier is exactly the kind of gap that
# stays invisible until a recipient of the download stands in front of it.
MODE="full"
DIST="dist"
# The default `dist` is the repository's own output directory, so it stays
# anchored to the repository root. A path handed in on the command line is the
# caller's, so it is anchored to the caller's working directory.
DIST_BASE="$REPOSITORY_ROOT"
case "${1:-}" in
"")
    ;;
--swap-only)
    if [[ $# -ne 2 || -z "${2:-}" ]]; then
        echo "Verwendung: $0 [--swap-only <dist-verzeichnis>]" >&2
        exit 2
    fi
    MODE="swap-only"
    DIST="$2"
    DIST_BASE="$CALLER_DIRECTORY"
    ;;
*)
    echo "Verwendung: $0 [--swap-only <dist-verzeichnis>]" >&2
    exit 2
    ;;
esac

# Absolute from here on: the swap renames inside this directory, so the path
# must be pinned once and never re-resolved against whatever the working
# directory happens to be at the time of a rename.
if [[ "$DIST" != /* ]]; then
    DIST="$DIST_BASE/$DIST"
fi
STAGING="$DIST/.staging"
APP="$DIST/$APP_NAME.app"
EXECUTABLE="$APP/Contents/MacOS/$APP_NAME"
MANIFEST="$DIST/$APP_NAME.build.json"
ZIP="$DIST/$APP_NAME.zip"
CHECKSUM="$DIST/$APP_NAME.zip.sha256"
# package-app.sh ships a copy of the verifier next to the artifact so a
# recipient without a checkout can check the download. It is a fifth output of
# every packaging run and therefore has to travel through the staging swap with
# the other four; otherwise dist/ ends up with a verifier from an earlier run,
# or with none at all, next to a manifest it was never produced with.
VERIFIER="$DIST/verify-installed-build.sh"
SOCKET_PATH="$HOME/.config/ai-session-monitor/events.sock"
STATE_PATH="$HOME/Library/Application Support/AISessionMonitor/state.json"
PACKAGE_PATHS=(
    "Sources"
    "Resources"
    "scripts"
    "config"
    "Package.swift"
    "Package.resolved"
)

if [[ "$MODE" == "full" ]]; then
    package_changes="$(git status --porcelain --untracked-files=all -- "${PACKAGE_PATHS[@]}")"
    if [[ -n "$package_changes" ]]; then
        echo "Paket-relevante Änderungen sind noch nicht committed:" >&2
        echo "$package_changes" >&2
        echo "Committe sie vor dem Neuaufbau, damit die laufende Version eindeutig ist." >&2
        exit 1
    fi
fi

gui_processes() {
    local pid command bundle plist identifier
    while IFS= read -r pid; do
        [[ -n "$pid" ]] || continue
        command="$(ps -p "$pid" -o command= 2>/dev/null || true)"
        case "$command" in
            */"$APP_NAME.app/Contents/MacOS/$APP_NAME")
                bundle="${command%/Contents/MacOS/$APP_NAME}"
                plist="$bundle/Contents/Info.plist"
                [[ -f "$plist" ]] || continue
                identifier="$(plutil -extract CFBundleIdentifier raw -o - "$plist" \
                    2>/dev/null || true)"
                [[ "$identifier" == "$BUNDLE_ID" ]] && echo "$pid"
                ;;
        esac
    done < <(pgrep -x "$APP_NAME" 2>/dev/null || true)
}

wait_until_stopped() {
    local pids="$1" attempt pid still_running
    for attempt in $(seq 1 100); do
        still_running=0
        for pid in $pids; do
            if kill -0 "$pid" 2>/dev/null; then
                still_running=1
                break
            fi
        done
        [[ "$still_running" == "0" ]] && return 0
        sleep 0.1
    done
    return 1
}

stop_processes() {
    local pids="$1" pid
    [[ -n "$pids" ]] || return 0
    echo "==> stopping running AISessionMonitor instance(s): $pids"
    for pid in $pids; do
        kill -TERM "$pid"
    done
    if ! wait_until_stopped "$pids"; then
        echo "AISessionMonitor wurde nicht innerhalb von 10 Sekunden sauber beendet." >&2
        echo "Kein SIGKILL ausgeführt; bitte Diagnose prüfen und erneut versuchen." >&2
        exit 1
    fi
}

assert_staging_complete() {
    # Every output of a packaging run has to be present BEFORE the first
    # rename happens. A swap that discovers a missing staged file halfway
    # through has already renamed part of the previous artifact aside, so
    # $DIST would end up mixing a new bundle with an older manifest, checksum
    # or shipped verifier - the one state the whole staging dance exists to
    # make impossible.
    local staged missing=()
    [[ -d "$STAGING/$APP_NAME.app" ]] || missing+=("$STAGING/$APP_NAME.app")
    for staged in "$STAGING/$APP_NAME.zip" "$STAGING/$APP_NAME.zip.sha256" \
        "$STAGING/$APP_NAME.build.json" "$STAGING/verify-installed-build.sh"; do
        [[ -f "$staged" ]] || missing+=("$staged")
    done
    if [[ "${#missing[@]}" -gt 0 ]]; then
        echo "Der Staging-Lauf ist unvollständig, es fehlen:" >&2
        printf '%s\n' "${missing[@]}" >&2
        exit 1
    fi
    if [[ ! -x "$STAGING/verify-installed-build.sh" ]]; then
        echo "Der Staging-Lauf hat keinen ausführbaren Standalone-Verifier erzeugt." >&2
        echo "Erwartet: $STAGING/verify-installed-build.sh" >&2
        exit 1
    fi
}

swap_staged_artifact() {
    assert_staging_complete

    echo "==> swapping in the verified build"
    # Rename-aside, then rename-in: every step is a single rename(2) on the same
    # filesystem ($APP and $STAGING both live under $DIST), so there is never a
    # moment where the canonical path holds neither a valid old bundle nor a
    # valid new one. Only after the new bundle already answers to $APP does the
    # retired copy get deleted, at which point a kill -9 or crash mid-delete just
    # leaves harmless leftovers instead of an unlaunchable app.
    local swap_suffix=".swap-$$"
    [[ -e "$APP" ]] && mv "$APP" "$APP$swap_suffix"
    [[ -e "$ZIP" ]] && mv "$ZIP" "$ZIP$swap_suffix"
    [[ -e "$CHECKSUM" ]] && mv "$CHECKSUM" "$CHECKSUM$swap_suffix"
    [[ -e "$MANIFEST" ]] && mv "$MANIFEST" "$MANIFEST$swap_suffix"
    [[ -e "$VERIFIER" ]] && mv "$VERIFIER" "$VERIFIER$swap_suffix"

    mv "$STAGING/$APP_NAME.app" "$APP"
    mv "$STAGING/$APP_NAME.zip" "$ZIP"
    mv "$STAGING/$APP_NAME.zip.sha256" "$CHECKSUM"
    mv "$STAGING/$APP_NAME.build.json" "$MANIFEST"
    mv "$STAGING/verify-installed-build.sh" "$VERIFIER"

    rm -rf "$APP$swap_suffix" "$ZIP$swap_suffix" "$CHECKSUM$swap_suffix" \
        "$MANIFEST$swap_suffix" "$VERIFIER$swap_suffix" "$STAGING"
}

if [[ "$MODE" == "swap-only" ]]; then
    swap_staged_artifact
    echo "OK: Staging-Swap ausgeführt, alle fünf Ausgaben stehen in $DIST."
    exit 0
fi

# Build, package and verify into a scratch directory. Nothing about the
# running instance is touched by anything up to and including this step: a
# failure here (a flaky codesign call, a transient icon-generation error, a
# build break) leaves the currently running app exactly as it was.
rm -rf "$STAGING"
mkdir -p "$STAGING"
AISM_DIST_DIR="$STAGING" ./scripts/package-app.sh
./scripts/verify-installed-build.sh \
    "$STAGING/$APP_NAME.app" "$STAGING/$APP_NAME.build.json"
# The staged run has to be complete before anything running is touched, not
# only before the renames: a missing output discovered after the stop would
# leave the machine without a launchable app.
assert_staging_complete

# A verified bundle can still be unsafe for this machine when its state reader
# predates the live state schema. Check with the candidate executable before
# stopping the current writer or renaming any artifact. The command is strict
# and read-only: an unreadable/corrupt file also blocks because compatibility
# cannot be proved without mutating or quarantining user state.
echo "==> checking live state compatibility with staged build"
"$STAGING/$APP_NAME.app/Contents/MacOS/$APP_NAME" \
    state-compatibility --state "$STATE_PATH"

# Only now: stop what is running, so the verified staged bundle can take its
# place. Everything from here on assumes a good build exists in $STAGING.
running_gui_pids="$(gui_processes)"
stop_processes "$running_gui_pids"

# A headless `aism serve` on the production socket would win the same lock and
# make the freshly built GUI quit. Stop it only after both socket ownership and
# the explicit serve command prove that it belongs to AISM.
socket_owner="$(
    lsof -t -a -U "$SOCKET_PATH" 2>/dev/null | head -1 || true
)"
if [[ -n "$socket_owner" ]]; then
    socket_command="$(ps -p "$socket_owner" -o command= 2>/dev/null || true)"
    case "$socket_command" in
        */aism\ serve|*/aism\ serve\ *|*/"$APP_NAME"\ serve|*/"$APP_NAME"\ serve\ *)
            stop_processes "$socket_owner"
            ;;
        *)
            echo "Der AISM-Socket wird von einem unbekannten Prozess gehalten:" >&2
            echo "PID $socket_owner: $socket_command" >&2
            echo "Aus Sicherheitsgründen wurde dieser Prozess nicht beendet." >&2
            exit 1
            ;;
    esac
fi

swap_staged_artifact

# The swapped-in verifier has to answer for the swapped-in artifact, not for
# the staging directory it was produced in. Calling it with no arguments is
# exactly what a recipient of the download does.
"$VERIFIER"

echo "==> launching verified bundle"
open "$APP"

launched_pid=""
for attempt in $(seq 1 100); do
    while IFS= read -r pid; do
        [[ -n "$pid" ]] || continue
        command="$(ps -p "$pid" -o command= 2>/dev/null || true)"
        if [[ "$command" == "$EXECUTABLE" ]]; then
            launched_pid="$pid"
            break
        fi
    done < <(gui_processes)
    [[ -n "$launched_pid" ]] && break
    sleep 0.1
done

if [[ -z "$launched_pid" ]]; then
    echo "Das verifizierte Bundle wurde nicht innerhalb von 10 Sekunden gestartet." >&2
    exit 1
fi

# Let a racing LaunchAgent or duplicate open request settle. The app's lock
# rejects a second writer, while this check also rejects a lingering alert-only
# process so "one instance" means one process, not merely one socket owner.
sleep 1
all_gui_pids="$(gui_processes)"
gui_count="$(printf '%s\n' "$all_gui_pids" | awk 'NF { count++ } END { print count + 0 }')"
if [[ "$gui_count" != "1" || "$all_gui_pids" != "$launched_pid" ]]; then
    echo "Nach dem Start laufen nicht exakt eine oder nicht nur die neue Instanz:" >&2
    echo "${all_gui_pids:-keine}" >&2
    exit 1
fi

self_test="$("$EXECUTABLE" self-test --socket "$SOCKET_PATH")"
if [[ "$self_test" != *'"ok":true'* ]]; then
    echo "Socket-Selbsttest fehlgeschlagen: $self_test" >&2
    exit 1
fi

source_revision="$(plutil -extract sourceRevision raw -o - "$MANIFEST")"
echo "OK: genau eine aktuelle Instanz läuft"
echo "PID: $launched_pid"
echo "Bundle: $APP"
echo "Quellrevision: $source_revision"
echo "Self-test: $self_test"
