#!/bin/bash
# Fresh-machine sandbox check for the v0.1 disk image.
#
# Owner decision 2026-10-23: v0.1 must run on a fresh Mac with all hooks and
# providers. There is no VM; this script is the automated half, the other
# half is docs/release/fresh-mac-runbook.md in a new macOS user account.
#
# Usage:
#   scripts/fresh-machine-check.sh [--dmg PATH | --app PATH] [--keep]
#
#   (no source)   Build the ad-hoc image with scripts/make-dmg.sh as a
#                 verification run (AISM_VERIFICATION_RUN=1) into the
#                 script's own temp directory.
#   --dmg PATH    Use this image. When PATH.sha256 exists next to it, the
#                 checksum must match before the image is mounted.
#   --app PATH    Use this AISessionMonitor.app directly (no image).
#   --keep        Keep the temp directory for inspection (path printed).
#
# What runs, in order:
#   1. A snapshot of the real HOME's AISM-relevant files (path, type, mtime,
#      size): ~/Library/Preferences aism*/AISessionMonitor*/de.yannik.AISessionMonitor*,
#      the provider settings files AISM writes (~/.claude, ~/.codex, ~/.grok,
#      ~/.gemini, ~/.qwen, ~/.kimi-code, ~/.config/opencode|mimocode|muse,
#      ~/.cursor) and the real socket directory ~/.config/ai-session-monitor.
#   2. The image is mounted read-only (-nobrowse, private mount point inside
#      the temp directory), the app is copied into a temp "Applications"
#      directory with ditto, and the image is detached again.
#   3. Every app call runs under `env -i` with HOME and CFFIXED_USER_HOME on
#      an empty temp home, PATH reduced to the LaunchServices default, and
#      --socket, --state, --settings, --provider-home, --preferences-file
#      (and --otlp-port on a free loopback port) inside that home. Nothing inherits the caller's
#      provider variables (CODEX_HOME and the like).
#   4. Phase "nothing installed": providers --integrations, sources, status,
#      self-test and doctor against the empty home. Each must exit without a
#      crash and report honestly: every installer-backed provider
#      `notDetected`, every local source unreadable, no sessions, the
#      self-test refused because nothing listens. The home must stay without
#      provider files.
#   5. Phase "provider homes present": the configuration directories of every
#      auto-installed provider are created (what a provider CLI leaves on a
#      fresh Mac), onboarding is marked finished in the preferences file, and
#      `serve` runs the unattended reconcile the app runs. Checks: the stable
#      relay copy <socket dir>/bin/aism-relay exists, is byte-identical to the
#      bundle's aism-relay and every relay path written into a provider file
#      names that copy (never the bundle, never the real HOME); the explicit
#      install-hooks path works; self-test of the app and of the copy answer;
#      a SessionStart payload piped through the exact command written into
#      ~/.claude/settings.json and one `emit` per other configured provider
#      arrive as sessions; doctor runs; uninstall-hooks removes every entry.
#   6. The temp home must contain no symlink that leaves the temp directory.
#   7. A second snapshot of the real HOME; any difference fails the run.
#
# Exit: 0 every check passed, 1 a check failed (all failures are listed),
# 2 a refusal before anything ran (bad option, missing input, bad checksum
# file). Cleanup removes only this script's own mktemp directory and detaches
# only its own mount point.
#
# Internal entry points (used by scripts/test-fresh-machine-check.sh):
#   --snapshot HOME OUT   write the snapshot of HOME to OUT
#   --compare BEFORE AFTER  exit 1 and print the difference when they differ
#
# Environment: AISM_FRESH_REAL_HOME (default $HOME) is the home the snapshot
# guards; AISM_FRESH_WORK_PARENT (default /tmp, short enough for the 104-byte
# socket limit) holds the temp directory; AISM_FRESH_WAIT (default 20) is the
# seconds to wait for the receiver and for sessions.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

usage() {
    sed -n '2,/^set -euo pipefail/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'
}

refuse() {
    echo "fresh-machine-check: $1" >&2
    exit 2
}

# ---------------------------------------------------------------------------
# Snapshot of the real HOME. One line per path: relative path, file type,
# mtime, size; "absent" for a guarded path that does not exist. Directories
# are listed by name so a new file inside them shows up.
# ---------------------------------------------------------------------------
GUARDED_FILES=(
    .claude/settings.json
    .claude/settings.local.json
    .codex/config.toml
    .codex/hooks.json
    .gemini/settings.json
    .gemini/config/hooks.json
    .grok/hooks/aism-session-monitor.json
    .kimi-code/config.toml
    .qwen/settings.json
    .config/opencode/plugins/aism-session-monitor.js
    .config/mimocode/plugins/aism-session-monitor.js
    .config/muse/settings.json
    .cursor/hooks.json
)
GUARDED_DIRS=(
    .config/ai-session-monitor
    .config/ai-session-monitor/bin
    .config/ai-session-monitor-dev
    .grok/hooks
)

describe_path() {
    local root="$1" rel="$2" facts
    # A directory is recorded by type only: the running installation and live
    # provider sessions legitimately add files to ~/.config/ai-session-monitor
    # subdirectories (quota, claude-usage), which moves the directory mtime.
    # A new or removed entry in a guarded directory still shows up as its own
    # line, because the guarded directories are listed by name.
    if [[ -d "$root/$rel" && ! -L "$root/$rel" ]]; then
        printf '%s\tDirectory\n' "$rel"
    elif [[ -e "$root/$rel" || -L "$root/$rel" ]]; then
        facts="$(stat -f '%HT	%m	%z' "$root/$rel")"
        printf '%s\t%s\n' "$rel" "$facts"
    else
        printf '%s\tabsent\n' "$rel"
    fi
}

snapshot() {
    local root="$1" out="$2" rel dir entry
    [[ -d "$root" ]] || { echo "fresh-machine-check: snapshot root is not a directory: $root" >&2; return 2; }
    {
        for rel in "${GUARDED_FILES[@]}"; do
            describe_path "$root" "$rel"
        done
        for dir in "${GUARDED_DIRS[@]}"; do
            describe_path "$root" "$dir"
            if [[ -d "$root/$dir" && ! -L "$root/$dir" ]]; then
                for entry in "$root/$dir"/* "$root/$dir"/.[!.]*; do
                    [[ -e "$entry" || -L "$entry" ]] || continue
                    describe_path "$root" "$dir/${entry##*/}"
                done
            fi
        done
        if [[ -d "$root/Library/Preferences" ]]; then
            for entry in "$root/Library/Preferences"/aism* \
                "$root/Library/Preferences"/AISessionMonitor* \
                "$root/Library/Preferences"/de.yannik.AISessionMonitor*; do
                [[ -e "$entry" || -L "$entry" ]] || continue
                describe_path "$root" "Library/Preferences/${entry##*/}"
            done
        fi
    } | LC_ALL=C sort -u > "$out"
}

compare_snapshots() {
    local before="$1" after="$2" difference
    [[ -f "$before" && -f "$after" ]] || { echo "fresh-machine-check: snapshot file missing" >&2; return 2; }
    if difference="$(diff "$before" "$after")"; then
        return 0
    fi
    echo "fresh-machine-check: FAIL real HOME changed during the run (< before, > after):" >&2
    printf '%s\n' "$difference" | sed 's/^/  /' >&2
    return 1
}

# ---------------------------------------------------------------------------
# Arguments
# ---------------------------------------------------------------------------
case "${1:-}" in
--snapshot)
    [[ $# -eq 3 ]] || refuse "--snapshot needs HOME and OUT"
    snapshot "$2" "$3"
    exit $?
    ;;
--compare)
    [[ $# -eq 3 ]] || refuse "--compare needs BEFORE and AFTER"
    set +e
    compare_snapshots "$2" "$3"
    rc=$?
    set -e
    exit "$rc"
    ;;
esac

DMG=""
APP_SOURCE=""
KEEP=0
while [[ $# -gt 0 ]]; do
    case "$1" in
    --dmg)
        [[ $# -ge 2 && -n "$2" ]] || refuse "--dmg needs a path"
        DMG="$2"
        shift 2
        ;;
    --app)
        [[ $# -ge 2 && -n "$2" ]] || refuse "--app needs a path"
        APP_SOURCE="$2"
        shift 2
        ;;
    --keep)
        KEEP=1
        shift
        ;;
    -h | --help)
        usage
        exit 0
        ;;
    *)
        refuse "unknown option: $1 (see --help)"
        ;;
    esac
done

[[ -z "$DMG" || -z "$APP_SOURCE" ]] || refuse "--dmg and --app cannot be combined"
REAL_HOME="${AISM_FRESH_REAL_HOME:-${HOME:-}}"
[[ -n "$REAL_HOME" && -d "$REAL_HOME" ]] || refuse "real HOME is unset or not a directory"
WAIT_SECONDS="${AISM_FRESH_WAIT:-20}"
[[ "$WAIT_SECONDS" =~ ^[0-9]+$ ]] || refuse "AISM_FRESH_WAIT must be a whole number of seconds"

if [[ -n "$DMG" ]]; then
    [[ -f "$DMG" ]] || refuse "image not found: $DMG"
    DMG="$(cd "$(dirname "$DMG")" && pwd)/$(basename "$DMG")"
    if [[ -e "$DMG.sha256" ]]; then
        expected="$(awk 'NR==1 {print $1}' "$DMG.sha256")"
        actual="$(shasum -a 256 "$DMG" | awk '{print $1}')"
        [[ "$expected" =~ ^[0-9a-f]{64}$ ]] || refuse "checksum file is malformed: $DMG.sha256"
        [[ "$expected" == "$actual" ]] || refuse "SHA-256 mismatch for $DMG (expected $expected, got $actual)"
        echo "==> checksum ok: $actual"
    else
        echo "==> no checksum file next to the image; SHA-256 not verified"
    fi
fi
if [[ -n "$APP_SOURCE" ]]; then
    [[ -d "$APP_SOURCE" ]] || refuse "app not found: $APP_SOURCE"
    [[ -x "$APP_SOURCE/Contents/MacOS/AISessionMonitor" ]] ||
        refuse "not an AISessionMonitor bundle (no Contents/MacOS/AISessionMonitor): $APP_SOURCE"
fi

# ---------------------------------------------------------------------------
# Work directory and cleanup: only what this script created.
# ---------------------------------------------------------------------------
WORK_PARENT="${AISM_FRESH_WORK_PARENT:-/tmp}"
[[ -d "$WORK_PARENT" ]] || refuse "work parent is not a directory: $WORK_PARENT"
# Not resolved with pwd -P: Foundation writes /private/tmp paths as /tmp, and
# the relay references below are compared as written.
WORK="$(mktemp -d "${WORK_PARENT%/}/aism-fresh.XXXXXX")"
MOUNT_POINT=""
SERVE_PID=""

CLEANED=0
# A directory is a mount point when it sits on another device than its parent.
# Compared by device number, not by path text: the mount table spells paths
# canonically (/private/var/..., no doubled slashes), the script does not.
is_mounted() {
    local own parent
    own="$(stat -f '%d' "$1" 2>/dev/null)" || return 1
    parent="$(stat -f '%d' "$1/.." 2>/dev/null)" || return 1
    [[ "$own" != "$parent" ]]
}
# Runs once, from the EXIT trap or from a signal trap, whichever fires first.
# It stops only the receiver this script started (recorded PID), detaches only
# this script's own mount point and removes only its own mktemp directory.
# A signal arriving while a foreground child runs (make-dmg.sh, ditto, an app
# call) is handled when that child returns; bash defers traps until then.
cleanup() {
    [[ "$CLEANED" -eq 0 ]] || return 0
    CLEANED=1
    trap - EXIT HUP INT TERM
    if [[ -n "$SERVE_PID" ]] && kill -0 "$SERVE_PID" 2>/dev/null; then
        kill "$SERVE_PID" 2>/dev/null || true
        wait "$SERVE_PID" 2>/dev/null || true
    fi
    # Detach only while the image is still mounted: a signal deferred until a
    # successful detach returns must not detach again.
    if [[ -n "$MOUNT_POINT" ]] && is_mounted "$MOUNT_POINT"; then
        hdiutil detach "$MOUNT_POINT" -quiet >/dev/null 2>&1 ||
            hdiutil detach "$MOUNT_POINT" -force -quiet >/dev/null 2>&1 || true
    fi
    if [[ "$KEEP" -eq 1 ]]; then
        echo "==> kept: $WORK"
    elif [[ -d "$WORK/mnt" ]] && is_mounted "$WORK/mnt"; then
        # Never recurse into a volume that is still attached.
        echo "fresh-machine-check: $WORK/mnt is still mounted; left $WORK in place" >&2
    else
        case "$WORK" in
        "${WORK_PARENT%/}"/aism-fresh.??????) rm -rfx "$WORK" ;;
        esac
    fi
}
on_exit() {
    local rc=$?
    cleanup
    exit "$rc"
}
on_signal() {
    echo "fresh-machine-check: interrupted by signal $1; cleaning up" >&2
    cleanup
    exit $((128 + $1))
}
trap on_exit EXIT
trap 'on_signal 1' HUP
trap 'on_signal 2' INT
trap 'on_signal 15' TERM

FAILURES=()
fail_check() {
    echo "  FAIL $1" >&2
    FAILURES+=("$1")
}
pass_check() {
    echo "  ok   $1"
}

snapshot "$REAL_HOME" "$WORK/real-before.txt"
echo "==> real HOME snapshot: $(wc -l < "$WORK/real-before.txt" | tr -d ' ') guarded paths"

# ---------------------------------------------------------------------------
# Image -> temp Applications
# ---------------------------------------------------------------------------
APPS="$WORK/Applications"
mkdir -p "$APPS"
if [[ -z "$DMG" && -z "$APP_SOURCE" ]]; then
    echo "==> building the ad-hoc image (make-dmg.sh, verification run)"
    mkdir -p "$WORK/dmg"
    if ! AISM_VERIFICATION_RUN=1 "$REPO_ROOT/scripts/make-dmg.sh" --output "$WORK/dmg" \
        > "$WORK/make-dmg.log" 2>&1; then
        echo "fresh-machine-check: make-dmg.sh failed; last lines:" >&2
        tail -n 20 "$WORK/make-dmg.log" >&2
        exit 1
    fi
    DMG="$(find "$WORK/dmg" -maxdepth 1 -name 'AISessionMonitor-*.dmg' -print | head -n 1)"
    [[ -n "$DMG" ]] || { echo "fresh-machine-check: make-dmg.sh produced no image" >&2; exit 1; }
    (cd "$WORK/dmg" && shasum -a 256 -c "$(basename "$DMG").sha256" > /dev/null) ||
        { echo "fresh-machine-check: fresh image fails its own checksum" >&2; exit 1; }
fi
if [[ -n "$DMG" ]]; then
    MOUNT_POINT="$WORK/mnt"
    mkdir -p "$MOUNT_POINT"
    attach_out="$(hdiutil attach -nobrowse -readonly -noautoopen -mountpoint "$MOUNT_POINT" "$DMG" 2>&1)" || {
        MOUNT_POINT=""
        echo "fresh-machine-check: hdiutil attach failed:" >&2
        printf '%s\n' "$attach_out" >&2
        exit 1
    }
    [[ -d "$MOUNT_POINT/AISessionMonitor.app" ]] ||
        { echo "fresh-machine-check: image has no AISessionMonitor.app" >&2; exit 1; }
    applications_link="$(readlink "$MOUNT_POINT/Applications" 2>/dev/null || true)"
    [[ "$applications_link" == "/Applications" ]] ||
        { echo "fresh-machine-check: image has no Applications -> /Applications link" >&2; exit 1; }
    ditto "$MOUNT_POINT/AISessionMonitor.app" "$APPS/AISessionMonitor.app"
    hdiutil detach "$MOUNT_POINT" -quiet
    MOUNT_POINT=""
    echo "==> copied from image: $(basename "$DMG")"
else
    ditto "$APP_SOURCE" "$APPS/AISessionMonitor.app"
    echo "==> copied app: $APP_SOURCE"
fi
APP="$APPS/AISessionMonitor.app"
BIN="$APP/Contents/MacOS/AISessionMonitor"
BUNDLED_RELAY="$APP/Contents/MacOS/aism-relay"
[[ -x "$BIN" && -x "$BUNDLED_RELAY" ]] ||
    { echo "fresh-machine-check: bundle lacks AISessionMonitor or aism-relay" >&2; exit 1; }

# ---------------------------------------------------------------------------
# Sandbox
# ---------------------------------------------------------------------------
H="$WORK/home"
mkdir -p "$H" "$WORK/tmp"
SOCKET_DIR="$H/.config/ai-session-monitor"
SOCK="$SOCKET_DIR/events.sock"
STABLE_COPY="$SOCKET_DIR/bin/aism-relay"
DATA_ROOT="$H/Library/Application Support/AISessionMonitor"
STATE="$DATA_ROOT/state.json"
SETTINGS="$H/.claude/settings.json"
PREFS="$WORK/prefs/preferences.plist"
mkdir -p "$WORK/prefs"
# Codex hooks need the loopback OTLP receiver; a fixed port could collide
# with an installed instance (43183), so take a free one from the dynamic range.
OTLP_PORT=""
for _ in 1 2 3 4 5 6 7 8 9 10; do
    candidate=$((49152 + RANDOM % 16000))
    listeners="$(lsof -nP -iTCP:"$candidate" -sTCP:LISTEN 2>/dev/null || true)"
    if [[ -z "$listeners" ]]; then OTLP_PORT="$candidate"; break; fi
done
[[ -n "$OTLP_PORT" ]] || { echo "fresh-machine-check: no free loopback port for OTLP" >&2; exit 1; }
SANDBOX_FLAGS=(--socket "$SOCK" --state "$STATE" --settings "$SETTINGS"
    --provider-home "$H" --preferences-file "$PREFS" --otlp-port "$OTLP_PORT")
# env -i: nothing of the caller's environment (CODEX_HOME, XDG_*, ...) leaks
# in. PATH is the LaunchServices default a Finder-started app gets.
SANDBOX_ENV=(env -i HOME="$H" CFFIXED_USER_HOME="$H" TMPDIR="$WORK/tmp"
    PATH=/usr/bin:/bin:/usr/sbin:/sbin USER="${USER:-}" LOGNAME="${LOGNAME:-}"
    LANG=en_US.UTF-8)
sandbox_env() {
    "${SANDBOX_ENV[@]}" "$@"
}

# Runs one app command; output to $WORK/out/<name>.{out,err}, exit code in RC.
mkdir -p "$WORK/out"
RC=0
app() {
    local name="$1"
    shift
    set +e
    sandbox_env "$BIN" "$@" > "$WORK/out/$name.out" 2> "$WORK/out/$name.err" < /dev/null
    RC=$?
    set -e
    if [[ "$RC" -ge 128 ]]; then
        fail_check "$name crashed (exit $RC, signal $((RC - 128)))"
    fi
}

INSTALLER_IDS=()
check_integration_table() {
    # $1 output file, $2 expected state for installer rows: "notDetected" or "configured"
    local file="$1" expected="$2" malformed wrong
    malformed="$(awk -F'\t' 'NF!=9 {print $1 " (" NF " columns)"}' "$file")"
    [[ -z "$malformed" ]] || fail_check "providers --integrations is not nine columns: $malformed"
    INSTALLER_IDS=()
    while IFS= read -r id; do INSTALLER_IDS+=("$id"); done \
        < <(awk -F'\t' 'NF==9 && $5=="yes" {print $1}' "$file")
    [[ "${#INSTALLER_IDS[@]}" -gt 0 ]] || fail_check "providers --integrations listed no installer-backed provider"
    if [[ "$expected" == "notDetected" ]]; then
        wrong="$(awk -F'\t' 'NF==9 && (($5=="yes" && $9!="notDetected") || ($5=="no" && $9!="none")) {print $1 "=" $9}' "$file")"
    else
        wrong="$(awk -F'\t' 'NF==9 && $5=="no" && $9!="none" {print $1 "=" $9}' "$file")"
    fi
    if [[ -n "$wrong" ]]; then
        fail_check "integration status not $expected: $(printf '%s ' $wrong)"
    fi
}

echo "==> phase 1: empty home, no provider installed"
app providers-empty providers --integrations "${SANDBOX_FLAGS[@]}"
if [[ "$RC" -eq 0 ]]; then
    check_integration_table "$WORK/out/providers-empty.out" notDetected
    rows="$(wc -l < "$WORK/out/providers-empty.out" | tr -d ' ')"
    detected_rows="$(awk -F'\t' 'NF==9 && $8=="yes" {print $1}' "$WORK/out/providers-empty.out" | tr '\n' ' ')"
    pass_check "providers: $rows catalog rows, ${#INSTALLER_IDS[@]} installer-backed, all notDetected/none"
    if [[ -n "$detected_rows" ]]; then
        echo "  note executables found outside the sandbox home (system-wide dirs such as /opt/homebrew/bin): $detected_rows"
    fi
else
    fail_check "providers --integrations exit $RC: $(head -n 3 "$WORK/out/providers-empty.err")"
fi

app sources-empty sources "${SANDBOX_FLAGS[@]}"
if [[ "$RC" -eq 0 ]]; then
    total="$(grep -c . "$WORK/out/sources-empty.out" || true)"
    unreadable="$(grep -c 'nicht lesbar oder keine Pfade angenommen' "$WORK/out/sources-empty.out" || true)"
    if [[ "$total" -gt 0 && "$total" -eq "$unreadable" ]]; then
        pass_check "sources: $unreadable of $total local sources report unreadable (unknown, not 'nothing running')"
    else
        fail_check "sources: $unreadable of $total rows unreadable on an empty home"
    fi
else
    fail_check "sources exit $RC"
fi

app status-empty status "${SANDBOX_FLAGS[@]}"
status_text="$(cat "$WORK/out/status-empty.out")"
if [[ "$RC" -eq 0 && "$status_text" == "no sessions" ]]; then
    pass_check "status: no sessions"
else
    fail_check "status on an empty home: exit $RC, '$status_text'"
fi

app selftest-empty self-test "${SANDBOX_FLAGS[@]}"
selftest_err="$(cat "$WORK/out/selftest-empty.err")"
if [[ "$RC" -eq 1 && "$selftest_err" == *'"ok":false'* ]]; then
    pass_check "self-test without receiver: refused honestly ($selftest_err)"
else
    fail_check "self-test without receiver: exit $RC, '$selftest_err'"
fi

app doctor-empty doctor --json "${SANDBOX_FLAGS[@]}"
doctor_json="$(cat "$WORK/out/doctor-empty.out")"
if [[ "$RC" -le 1 && "$doctor_json" == '{'* ]]; then
    pass_check "doctor without receiver: exit $RC, JSON report"
else
    fail_check "doctor without receiver: exit $RC"
fi

provider_files_empty="$(find "$H" -mindepth 1 -print)"
if [[ -z "$provider_files_empty" ]]; then
    pass_check "home still empty after the read-only commands"
else
    fail_check "read-only commands wrote into the home: $(printf '%s ' $provider_files_empty)"
fi

echo "==> phase 2: provider configuration homes present, unattended setup via serve"
# The one installer-backed provider allowed to stay unconfigured: Muse Code
# needs its executable in addition to its configuration directory.
EXEMPT_PROVIDER=muse-code
# The directories a provider CLI leaves behind on first use. Muse is also
# gated on its executable, so it stays notDetected without one.
for dir in .claude .codex .gemini .gemini/antigravity .grok .kimi-code .qwen \
    .config/opencode .config/mimocode .config/muse .cursor; do
    mkdir -p "$H/$dir"
done
mkdir -p "$DATA_ROOT"
printf '%s\n' '<?xml version="1.0" encoding="UTF-8"?>' \
    '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">' \
    '<plist version="1.0"><dict>' \
    '<key>de.yannik.AISessionMonitor.onboardingCompleted</key><true/>' \
    '</dict></plist>' > "$PREFS"

# Started directly, not through a function: env execs the binary, so $! is the
# receiver itself and the SIGTERM below reaches it.
"${SANDBOX_ENV[@]}" "$BIN" serve "${SANDBOX_FLAGS[@]}" > "$WORK/out/serve.out" 2> "$WORK/out/serve.err" < /dev/null &
SERVE_PID=$!
listening=0
deadline=$((SECONDS + WAIT_SECONDS))
while [[ $SECONDS -le $deadline ]]; do
    serve_out="$(cat "$WORK/out/serve.out")"
    if [[ "$serve_out" == *"aism: listening on "* ]]; then listening=1; break; fi
    kill -0 "$SERVE_PID" 2>/dev/null || break
    sleep 0.2
done
serve_err="$(cat "$WORK/out/serve.err")"
if [[ "$listening" -eq 1 ]]; then
    pass_check "serve listening on the sandbox socket"
else
    fail_check "serve never reported listening: $serve_err"
fi
if [[ "$serve_err" == *"provider setup skipped"* ]]; then
    fail_check "serve skipped the provider reconcile: $serve_err"
fi

if [[ -x "$STABLE_COPY" ]] && cmp -s "$STABLE_COPY" "$BUNDLED_RELAY"; then
    copy_mode="$(stat -f '%Lp' "$SOCKET_DIR/bin")"
    pass_check "stable relay copy present, identical to the bundled aism-relay, bin/ mode $copy_mode"
else
    fail_check "stable relay copy missing or different: $STABLE_COPY"
fi

app providers-installed providers --integrations "${SANDBOX_FLAGS[@]}"
if [[ "$RC" -eq 0 ]]; then
    check_integration_table "$WORK/out/providers-installed.out" configured
    configured="$(awk -F'\t' 'NF==9 && $5=="yes" && $9=="configured" {print $1}' "$WORK/out/providers-installed.out" | tr '\n' ' ')"
    other="$(awk -F'\t' 'NF==9 && $5=="yes" && $9!="configured" {print $1 "=" $9}' "$WORK/out/providers-installed.out" | tr '\n' ' ')"
    configured_count="$(wc -w <<<"$configured" | tr -d ' ')"
    echo "  info configured ($configured_count): $configured"
    [[ -z "$other" ]] || echo "  info not configured: $other"
    # Every installer-backed provider whose configuration directory was seeded
    # must end up configured. The only named exception is Muse Code, which is
    # also gated on its executable and therefore stays notDetected here. A
    # detection regression in any other provider fails the run instead of
    # shrinking the round trip below to a smaller subset.
    not_configured=()
    for id in "${INSTALLER_IDS[@]+"${INSTALLER_IDS[@]}"}"; do
        [[ " $configured " == *" $id "* ]] && continue
        if [[ "$id" == "$EXEMPT_PROVIDER" ]]; then
            exempt_state="$(awk -F'\t' -v id="$id" 'NF==9 && $1==id {print $9}' "$WORK/out/providers-installed.out")"
            [[ "$exempt_state" == "notDetected" ]] ||
                fail_check "$id: expected notDetected without its executable, got '${exempt_state:-no row}'"
            continue
        fi
        not_configured+=("$id")
    done
    expected_count=$(( ${#INSTALLER_IDS[@]} - 1 ))
    if [[ "${#not_configured[@]}" -eq 0 && "$configured_count" -eq "$expected_count" ]]; then
        pass_check "reconcile configured $configured_count of ${#INSTALLER_IDS[@]} installer-backed providers (all but $EXEMPT_PROVIDER, which needs its executable)"
    else
        fail_check "reconcile configured $configured_count of $expected_count expected; not configured: ${not_configured[*]-none} (states: $other)"
    fi
    blocked="$(awk -F'\t' 'NF==9 && ($9=="blocked" || $9=="degraded" || $9=="unknown") {print $1 "=" $9}' "$WORK/out/providers-installed.out" | tr '\n' ' ')"
    [[ -z "$blocked" ]] || fail_check "providers blocked or degraded after reconcile: $blocked"
else
    fail_check "providers --integrations after reconcile exit $RC"
    configured=""
fi

app install-hooks install-hooks "${SANDBOX_FLAGS[@]}"
if [[ "$RC" -eq 0 ]]; then
    pass_check "install-hooks: $(tr '\n' ';' < "$WORK/out/install-hooks.out")"
else
    fail_check "install-hooks exit $RC: $(cat "$WORK/out/install-hooks.err")"
fi

# Every relay path written into a provider file must be the stable copy.
relay_refs="$(grep -rhoE '[^"'"'"' =]*aism-relay' "$H" --exclude-dir=bin 2>/dev/null | sort | uniq -c || true)"
foreign_refs="$(grep -rhoE '[^"'"'"' =]*aism-relay' "$H" --exclude-dir=bin 2>/dev/null | sort -u | grep -vxF -e "$STABLE_COPY" -e "${STABLE_COPY#/private}" || true)"
relay_files="$(grep -rlF "$STABLE_COPY" "$H" --exclude-dir=bin 2>/dev/null | sed "s|^$H/||" | sort | tr '\n' ' ' || true)"
if [[ -n "$relay_files" && -z "$foreign_refs" ]]; then
    pass_check "every relay reference names the stable copy; files: $relay_files"
else
    fail_check "relay references other than the stable copy: ${foreign_refs:-none written} (counts: $relay_refs)"
fi
leaks="$(grep -rlF -e "$APP" -e "/Applications/AISessionMonitor.app" -e "$REAL_HOME/" "$H" --exclude-dir=bin 2>/dev/null || true)"
if [[ -z "$leaks" ]]; then
    pass_check "no provider file names the bundle, /Applications or the real HOME"
else
    fail_check "bundle or real-HOME path written into: $leaks"
fi

app selftest self-test "${SANDBOX_FLAGS[@]}"
selftest_out="$(cat "$WORK/out/selftest.out")"
if [[ "$RC" -eq 0 && "$selftest_out" == *'"ok":true'* ]]; then
    pass_check "app self-test through the socket: ok"
else
    fail_check "app self-test exit $RC: $selftest_out $(cat "$WORK/out/selftest.err")"
fi
set +e
copy_selftest="$(sandbox_env "$STABLE_COPY" self-test --socket "$SOCK" 2>&1 < /dev/null)"
copy_rc=$?
set -e
if [[ "$copy_rc" -eq 0 && "$copy_selftest" == *'"ok":true'* ]]; then
    pass_check "stable copy self-test (onboarding system check path): ok"
else
    fail_check "stable copy self-test exit $copy_rc: $copy_selftest"
fi

# Relay round trip: the exact command written into the sandbox Claude settings.
EXPECTED_PROJECTS=()
# Claude stores the hook as "command" (the executable) plus an "args" array.
claude_exe=""
claude_args=()
if [[ -f "$SETTINGS" ]]; then
    claude_exe="$(plutil -extract hooks.SessionStart.0.hooks.0.command raw -o - "$SETTINGS" 2>/dev/null || true)"
    i=0
    while arg="$(plutil -extract "hooks.SessionStart.0.hooks.0.args.$i" raw -o - "$SETTINGS" 2>/dev/null)"; do
        claude_args+=("$arg")
        i=$((i + 1))
    done
fi
if [[ -n "$claude_exe" && "${claude_exe#/private}" == "${STABLE_COPY#/private}" ]]; then
    mkdir -p "$H/work/fresh-claude-code"
    payload="{\"hook_event_name\":\"SessionStart\",\"session_id\":\"fresh-check-claude\",\"cwd\":\"$H/work/fresh-claude-code\"}"
    set +e
    printf '%s' "$payload" | sandbox_env "$claude_exe" "${claude_args[@]+"${claude_args[@]}"}" \
        > "$WORK/out/claude-hook.out" 2>&1
    hook_rc=$?
    set -e
    if [[ "$hook_rc" -eq 0 ]]; then
        EXPECTED_PROJECTS+=(fresh-claude-code)
        pass_check "installed Claude SessionStart hook ran: exit 0"
    else
        fail_check "installed Claude hook exit $hook_rc: $(cat "$WORK/out/claude-hook.out")"
    fi
else
    fail_check "the sandbox Claude SessionStart hook does not name the stable copy ('$claude_exe')"
fi
for id in $configured; do
    [[ "$id" == "claude-code" ]] && continue
    mkdir -p "$H/work/fresh-$id"
    app "emit-$id" emit --provider "$id" --session "fresh-check-$id" --event start \
        --cwd "$H/work/fresh-$id" "${SANDBOX_FLAGS[@]}"
    if [[ "$RC" -eq 0 ]]; then
        EXPECTED_PROJECTS+=("fresh-$id")
    else
        fail_check "emit for $id exit $RC: $(cat "$WORK/out/emit-$id.err")"
    fi
done

arrived=0
deadline=$((SECONDS + WAIT_SECONDS))
while :; do
    app status status "${SANDBOX_FLAGS[@]}"
    arrived=0
    missing=()
    for project in "${EXPECTED_PROJECTS[@]+"${EXPECTED_PROJECTS[@]}"}"; do
        # status columns: symbol, project, activity, attention, confidence,
        # lifecycle, age. A session counts only when it is exact and live:
        # a heuristic, unknown, stale or closed record is not a working relay.
        if awk -v p="$project" '{for (i = 1; i <= NF; i++) if ($i == p && $(i + 3) == "exact" && $(i + 4) == "live") found = 1} END {exit found ? 0 : 1}' \
            "$WORK/out/status.out"; then
            arrived=$((arrived + 1))
        else
            missing+=("$project")
        fi
    done
    [[ "${#missing[@]}" -eq 0 || $SECONDS -gt $deadline ]] && break
    sleep 0.5
done
if [[ "${#EXPECTED_PROJECTS[@]}" -gt 0 && "$arrived" -eq "${#EXPECTED_PROJECTS[@]}" ]]; then
    pass_check "relay round trip: $arrived of ${#EXPECTED_PROJECTS[@]} sessions arrived through the socket, each exact and live"
else
    fail_check "relay round trip: $arrived of ${#EXPECTED_PROJECTS[@]} sessions arrived exact and live; missing or weaker: ${missing[*]-none sent}"
fi

app doctor doctor --json "${SANDBOX_FLAGS[@]}"
# With the receiver up, the only check allowed to fail is client.<id> =
# clientMissing: the sandbox has the provider's configuration directory but no
# CLI. Every hooks.*, relay.*, socket, spool, state and preferences check
# must pass.
doctor_checks="$(grep -oE '"id":"[^"]*","ok":(true|false),"reason":"[^"]*"' "$WORK/out/doctor.out" || true)"
doctor_total="$(grep -c . <<<"$doctor_checks" || true)"
doctor_failed="$(grep -c '"ok":false' <<<"$doctor_checks" || true)"
doctor_unexpected="$(grep '"ok":false' <<<"$doctor_checks" | grep -vE '"id":"client\.[^"]*","ok":false,"reason":"clientMissing"' || true)"
if [[ "$RC" -le 1 && "$doctor_total" -gt 0 && -z "$doctor_unexpected" ]]; then
    pass_check "doctor with receiver: $((doctor_total - doctor_failed)) of $doctor_total checks ok; the $doctor_failed others are client.*=clientMissing (no CLI in the sandbox)"
else
    fail_check "doctor with receiver: exit $RC, unexpected failures: ${doctor_unexpected:-no checks parsed}"
fi

kill "$SERVE_PID" 2>/dev/null || true
set +e
wait "$SERVE_PID"
serve_rc=$?
set -e
SERVE_PID=""
if [[ "$serve_rc" -eq 0 ]]; then
    pass_check "serve stopped cleanly on SIGTERM"
else
    fail_check "serve exit $serve_rc on SIGTERM"
fi

echo "==> phase 3: uninstall"
app uninstall uninstall-hooks "${SANDBOX_FLAGS[@]}"
if [[ "$RC" -eq 0 ]]; then
    pass_check "uninstall-hooks: $(head -n 1 "$WORK/out/uninstall.out")"
else
    fail_check "uninstall-hooks exit $RC: $(cat "$WORK/out/uninstall.err")"
fi
app providers-after providers --integrations "${SANDBOX_FLAGS[@]}"
left="$(awk -F'\t' 'NF==9 && $5=="yes" && ($9=="configured" || $9=="unchanged") {print $1}' "$WORK/out/providers-after.out" | tr '\n' ' ')"
if [[ "$RC" -eq 0 && -z "$left" ]]; then
    pass_check "no provider reports an installed integration after uninstall"
else
    fail_check "integrations left after uninstall (exit $RC): $left"
fi

echo "==> containment"
escaping=""
while IFS= read -r link; do
    target="$(readlink "$link")"
    case "$target" in
    "$WORK"/*) ;;
    *) escaping+="$link -> $target " ;;
    esac
done < <(find "$H" -type l)
if [[ -z "$escaping" ]]; then
    pass_check "no symlink in the sandbox home leaves the temp directory"
else
    fail_check "symlinks leave the sandbox: $escaping"
fi
written="$(find "$H" -type f | wc -l | tr -d ' ')"
echo "  info files written inside the sandbox home: $written"

snapshot "$REAL_HOME" "$WORK/real-after.txt"
set +e
compare_snapshots "$WORK/real-before.txt" "$WORK/real-after.txt"
compare_rc=$?
set -e
if [[ "$compare_rc" -eq 0 ]]; then
    pass_check "real HOME unchanged: $(wc -l < "$WORK/real-after.txt" | tr -d ' ') guarded paths identical (type, mtime, size)"
else
    FAILURES+=("real HOME changed")
fi

if [[ "${#FAILURES[@]}" -eq 0 ]]; then
    echo "fresh-machine-check: OK"
    exit 0
fi
echo "fresh-machine-check: FAILED (${#FAILURES[@]}):" >&2
printf '  - %s\n' "${FAILURES[@]}" >&2
exit 1
