#!/bin/bash
# Contract of scripts/fresh-machine-check.sh without a real build or image:
# refusals exit 2 before anything is created, the real-HOME snapshot covers
# the guarded files and ignores foreign ones, the comparison fails on every
# change to a guarded path, and a full run with a fake bundle that writes into
# the (fixture) real HOME fails on exactly that, cleans its own temp directory
# and leaves no receiver running, and a run stopped by TERM (image mounted,
# or receiver up) still cleans up. Fast: no swift build; hdiutil only for a
# tiny fake image.
set -euo pipefail
cd "$(dirname "$0")/.."

CHECK="$PWD/scripts/fresh-machine-check.sh"
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/aism-fresh-test.XXXXXX")"
# Detach any image a failed case left attached under ROOT before removing it,
# so the removal never recurses into a mounted volume.
root_mounts() {
    mount | awk -v b="/$(basename "$ROOT")" 'index($0, b "/") || index($0, b " (") { sub(/^.* on /, ""); sub(/ \(.*$/, ""); print }'
}
cleanup_root() {
    local rc=$? m left="" mounts
    mounts="$(root_mounts)" || { echo "test-fresh-machine-check: cannot read the mount table; kept $ROOT" >&2; exit 1; }
    while IFS= read -r m; do
        [[ -n "$m" ]] && { hdiutil detach "$m" -force -quiet || true; }
    done <<<"$mounts"
    # Re-check: anything still mounted under ROOT keeps ROOT in place.
    mounts="$(root_mounts)" || { echo "test-fresh-machine-check: cannot read the mount table; kept $ROOT" >&2; exit 1; }
    while IFS= read -r m; do
        [[ -n "$m" ]] || continue
        own="$(stat -f '%d' "$m" 2>/dev/null)" && parent="$(stat -f '%d' "$m/.." 2>/dev/null)" &&
            [[ "$own" == "$parent" ]] || left="$left $m"
    done <<<"$mounts"
    if [[ -n "$left" ]]; then
        echo "test-fresh-machine-check: still mounted:$left; kept $ROOT" >&2
        exit 1
    fi
    rm -rfx "$ROOT"
    exit "$rc"
}
trap cleanup_root EXIT

FAILED=0
pass() { echo "ok   $1"; }
fail() { echo "FAIL $1" >&2; FAILED=1; }

# Runs the check; captures exit code, stdout and stderr in OUT_RC/OUT/ERR.
OUT_RC=0
OUT=""
ERR=""
run_check() {
    set +e
    OUT="$("$@" 2> "$ROOT/stderr")"
    OUT_RC=$?
    set -e
    ERR="$(cat "$ROOT/stderr")"
}

expect_refusal() {
    # $1 name, $2 expected stderr fragment, rest: environment + command
    local name="$1" fragment="$2"
    shift 2
    run_check "$@"
    if [[ "$OUT_RC" -eq 2 && "$ERR" == *"$fragment"* ]]; then
        pass "$name"
    else
        fail "$name: exit $OUT_RC, stderr: $ERR"
    fi
}

WORK_PARENT="$ROOT/wp"
mkdir -p "$WORK_PARENT"
FAKE_HOME="$ROOT/realhome"
mkdir -p "$FAKE_HOME"
export AISM_FRESH_WORK_PARENT="$WORK_PARENT"
export AISM_FRESH_REAL_HOME="$FAKE_HOME"

# Shim directory: an hdiutil that records every call, so a refusal can prove
# the image was never touched.
SHIM="$ROOT/shim"
mkdir -p "$SHIM"
printf '#!/bin/sh\necho "$@" >> "%s/hdiutil.calls"\nexit 1\n' "$ROOT" > "$SHIM/hdiutil"
chmod +x "$SHIM/hdiutil"

# --- refusals --------------------------------------------------------------
expect_refusal "unknown option refused" "unknown option" "$CHECK" --bogus
expect_refusal "--dmg with --app refused" "cannot be combined" "$CHECK" --dmg /x.dmg --app /x.app
expect_refusal "--dmg without value refused" "--dmg needs a path" "$CHECK" --dmg
expect_refusal "missing image refused" "image not found" "$CHECK" --dmg "$ROOT/none.dmg"
expect_refusal "missing app refused" "app not found" "$CHECK" --app "$ROOT/none.app"
mkdir -p "$ROOT/Empty.app/Contents/MacOS"
expect_refusal "bundle without executable refused" "not an AISessionMonitor bundle" "$CHECK" --app "$ROOT/Empty.app"
expect_refusal "non-numeric wait refused" "AISM_FRESH_WAIT" env AISM_FRESH_WAIT=soon "$CHECK" --app "$ROOT/Empty.app"
expect_refusal "missing real HOME refused" "real HOME" env AISM_FRESH_REAL_HOME="$ROOT/nohome" "$CHECK" --app "$ROOT/Empty.app"

printf 'not an image\n' > "$ROOT/fake.dmg"
printf '%064d  fake.dmg\n' 0 > "$ROOT/fake.dmg.sha256"
expect_refusal "checksum mismatch refused" "SHA-256 mismatch" env PATH="$SHIM:$PATH" "$CHECK" --dmg "$ROOT/fake.dmg"
printf 'zz  fake.dmg\n' > "$ROOT/fake.dmg.sha256"
expect_refusal "malformed checksum refused" "malformed" env PATH="$SHIM:$PATH" "$CHECK" --dmg "$ROOT/fake.dmg"
if [[ -e "$ROOT/hdiutil.calls" ]]; then
    fail "hdiutil ran during a refusal: $(cat "$ROOT/hdiutil.calls")"
else
    pass "no refusal reached hdiutil"
fi
leftover="$(find "$WORK_PARENT" -mindepth 1 -print)"
if [[ -z "$leftover" ]]; then
    pass "refusals created no work directory"
else
    fail "refusals left: $leftover"
fi

# --- snapshot --------------------------------------------------------------
mkdir -p "$FAKE_HOME/.claude" "$FAKE_HOME/Library/Preferences" \
    "$FAKE_HOME/.config/ai-session-monitor/bin" "$FAKE_HOME/.config/ai-session-monitor/quota"
printf '{}\n' > "$FAKE_HOME/.claude/settings.json"
printf 'x\n' > "$FAKE_HOME/Library/Preferences/de.yannik.AISessionMonitor.plist"
printf 'x\n' > "$FAKE_HOME/Library/Preferences/aism.sandbox.one.plist"
printf 'x\n' > "$FAKE_HOME/Library/Preferences/com.example.other.plist"
printf 'relay\n' > "$FAKE_HOME/.config/ai-session-monitor/bin/aism-relay"
touch -t 202601010000 "$FAKE_HOME/.claude/settings.json"

"$CHECK" --snapshot "$FAKE_HOME" "$ROOT/s1"
snap="$(cat "$ROOT/s1")"
for expected in $'.claude/settings.json\tRegular File' \
    $'Library/Preferences/de.yannik.AISessionMonitor.plist\tRegular File' \
    $'Library/Preferences/aism.sandbox.one.plist\tRegular File' \
    $'.config/ai-session-monitor/bin/aism-relay\tRegular File' \
    $'.config/ai-session-monitor/quota\tDirectory' \
    $'.codex/config.toml\tabsent'; do
    if [[ "$snap" == *"$expected"* ]]; then
        pass "snapshot lists ${expected%%$'\t'*}"
    else
        fail "snapshot misses '${expected//$'\t'/ }'"
    fi
done
if [[ "$snap" == *com.example.other* ]]; then
    fail "snapshot lists a foreign preference file"
else
    pass "snapshot ignores foreign preference files"
fi
dupes="$(cut -f1 "$ROOT/s1" | sort | uniq -d)"
[[ -z "$dupes" ]] && pass "snapshot has one line per path" || fail "duplicate snapshot lines: $dupes"

# --- comparison ------------------------------------------------------------
expect_compare() {
    # $1 name, $2 expected exit code; the fixture has been changed already
    "$CHECK" --snapshot "$FAKE_HOME" "$ROOT/s2"
    run_check "$CHECK" --compare "$ROOT/s1" "$ROOT/s2"
    if [[ "$OUT_RC" -eq "$2" ]] && { [[ "$2" -eq 0 ]] || [[ "$ERR" == *"real HOME changed"* ]]; }; then
        pass "$1"
    else
        fail "$1: exit $OUT_RC (expected $2), stderr: $ERR"
    fi
}
expect_compare "identical snapshots compare equal" 0
printf 'q\n' > "$FAKE_HOME/.config/ai-session-monitor/quota/new"
expect_compare "a file inside an unguarded subdirectory is tolerated" 0
touch -t 202602020000 "$FAKE_HOME/.claude/settings.json"
expect_compare "a changed mtime fails" 1
touch -t 202601010000 "$FAKE_HOME/.claude/settings.json"
expect_compare "restoring the mtime compares equal again" 0
printf '{"hooks":{}}\n' > "$FAKE_HOME/.claude/settings.json"
touch -t 202601010000 "$FAKE_HOME/.claude/settings.json"
expect_compare "a changed size fails" 1
printf '{}\n' > "$FAKE_HOME/.claude/settings.json"
touch -t 202601010000 "$FAKE_HOME/.claude/settings.json"
printf 'x\n' > "$FAKE_HOME/Library/Preferences/AISessionMonitor.sandbox.plist"
expect_compare "a new preference file fails" 1
mv "$FAKE_HOME/Library/Preferences/AISessionMonitor.sandbox.plist" "$ROOT/moved.plist"
printf 'spool\n' > "$FAKE_HOME/.config/ai-session-monitor/events.spool"
expect_compare "a new file in the socket directory fails" 1
mv "$FAKE_HOME/.config/ai-session-monitor/events.spool" "$ROOT/moved.spool"
mv "$FAKE_HOME/.config/ai-session-monitor/bin/aism-relay" "$ROOT/moved.relay"
expect_compare "a removed relay copy fails" 1
mv "$ROOT/moved.relay" "$FAKE_HOME/.config/ai-session-monitor/bin/aism-relay"
mkdir -p "$FAKE_HOME/.codex"
printf 'x\n' > "$FAKE_HOME/.codex/config.toml"
expect_compare "a new provider settings file fails" 1
mv "$FAKE_HOME/.codex/config.toml" "$ROOT/moved.toml"
expect_compare "fixture restored" 0
run_check "$CHECK" --compare "$ROOT/s1" "$ROOT/missing"
[[ "$OUT_RC" -eq 2 ]] && pass "missing snapshot file is an error, not a pass" ||
    fail "missing snapshot file: exit $OUT_RC"

# --- full run with a fake bundle -------------------------------------------
# The fake answers every command with nothing, so the functional checks fail;
# what matters here is that a write into the real HOME is caught, that the
# comparison still runs after earlier failures, and that cleanup is complete.
# $3 (optional) the id of one provider that stays notDetected after the
# reconcile, as a detection regression would leave it. The fake prints a
# nine-column providers table: every installer-backed row is notDetected
# until the check seeds ~/.claude, then configured, except muse-code (needs
# its executable) and the regressed id.
make_fake_app() {
    local app="$1" serve_action="$2" regressed="${3:-}"
    mkdir -p "$app/Contents/MacOS"
    {
        echo '#!/bin/sh'
        echo 'if [ "$1" = "serve" ]; then'
        printf '%s\n' "$serve_action"
        echo '  echo "aism: listening on fake"; exec sleep 30'
        echo 'fi'
        echo 'if [ "$1" = "providers" ]; then'
        echo '  for id in claude-code codex gemini-cli grok kimi-code qwen-code opencode mimo-code muse-code cursor antigravity; do'
        echo '    state=notDetected'
        printf '    if [ -d "$HOME/.claude" ] && [ "$id" != muse-code ] && [ "$id" != "%s" ]; then state=configured; fi\n' "$regressed"
        echo '    printf "%s\tName\tVendor\tlifecycle-hooks\tyes\tverified\tno\tno\t%s\n" "$id" "$state"'
        echo '  done'
        echo '  printf "cline\tCline\tVendor\tlifecycle-hooks\tno\tverified\tno\tno\tnone\n"'
        echo 'fi'
        echo 'exit 0'
    } > "$app/Contents/MacOS/AISessionMonitor"
    printf '#!/bin/sh\nexit 0\n' > "$app/Contents/MacOS/aism-relay"
    chmod +x "$app/Contents/MacOS/AISessionMonitor" "$app/Contents/MacOS/aism-relay"
}

make_fake_app "$ROOT/Writer.app" "  touch \"$FAKE_HOME/.claude/settings.json\""
run_check env AISM_FRESH_WAIT=1 "$CHECK" --app "$ROOT/Writer.app"
if [[ "$OUT_RC" -eq 1 && "$ERR" == *"real HOME changed"* && "$ERR" == *".claude/settings.json"* ]]; then
    pass "a bundle that writes the real HOME fails the run"
else
    fail "writer bundle: exit $OUT_RC, stderr: $ERR"
fi
touch -t 202601010000 "$FAKE_HOME/.claude/settings.json"

make_fake_app "$ROOT/Quiet.app" "  :"
run_check env AISM_FRESH_WAIT=1 "$CHECK" --app "$ROOT/Quiet.app"
if [[ "$OUT_RC" -eq 1 && "$OUT" == *"real HOME unchanged"* && "$ERR" != *"real HOME changed"* ]]; then
    pass "a bundle that leaves the real HOME alone passes the snapshot check (and fails the functional ones)"
else
    fail "quiet bundle: exit $OUT_RC, stdout: $OUT, stderr: $ERR"
fi
if [[ "$ERR" == *"serve never reported listening"* || "$OUT" != *"serve listening"* ]]; then
    fail "the fake receiver was not seen listening"
fi
if [[ "$OUT" == *"reconcile configured 10 of 11 installer-backed providers (all but muse-code"* &&
    "$ERR" != *"not configured:"* ]]; then
    pass "all providers but the named muse-code exception configured: the provider check passes"
else
    fail "complete fake reconcile not accepted: stdout: $OUT, stderr: $ERR"
fi

make_fake_app "$ROOT/Regressed.app" "  :" qwen-code
run_check env AISM_FRESH_WAIT=1 "$CHECK" --app "$ROOT/Regressed.app"
if [[ "$OUT_RC" -eq 1 && "$ERR" == *"reconcile configured 9 of 10 expected; not configured: qwen-code"* ]]; then
    pass "a seeded provider left notDetected fails the run by name"
else
    fail "regressed provider: exit $OUT_RC, stderr: $ERR"
fi

# --- interrupted runs ------------------------------------------------------
# $1 marker file to wait for, $2 pid. Waits up to 20 s for the marker.
wait_for_marker() {
    local i
    for i in $(seq 1 100); do
        [[ -e "$1" ]] && return 0
        kill -0 "$2" 2>/dev/null || return 1
        sleep 0.2
    done
    return 1
}
# $1 name, $2 pid of a backgrounded check run. Sends TERM, then asserts
# exit 143, no work directory and no mount of the run left behind.
expect_term_cleanup() {
    local name="$1" pid="$2" rc=0 mounts
    kill -TERM "$pid"
    wait "$pid" || rc=$?
    mounts="$(mount | grep -F "/$(basename "$ROOT")/" || true)"
    leftover="$(find "$WORK_PARENT" -mindepth 1 -print)"
    if [[ "$rc" -eq 143 && -z "$mounts" && -z "$leftover" ]]; then
        pass "$name"
    else
        fail "$name: exit $rc, mounts: ${mounts:-none}, left: ${leftover:-none}"
    fi
}

# TERM while the image is mounted: a ditto shim holds the copy step open.
mkdir -p "$ROOT/img/src" "$ROOT/dshim"
make_fake_app "$ROOT/img/src/AISessionMonitor.app" "  :"
ln -s /Applications "$ROOT/img/src/Applications"
hdiutil create -quiet -fs HFS+ -volname AISMFake -srcfolder "$ROOT/img/src" -format UDZO "$ROOT/img/fake.dmg"
printf '#!/bin/sh\n: > "%s/ditto.started"\nsleep 3\nexec /usr/bin/ditto "$@"\n' "$ROOT" > "$ROOT/dshim/ditto"
chmod +x "$ROOT/dshim/ditto"
env PATH="$ROOT/dshim:$PATH" AISM_FRESH_WAIT=1 "$CHECK" --dmg "$ROOT/img/fake.dmg" \
    > "$ROOT/term-mount.out" 2>&1 &
term_pid=$!
if wait_for_marker "$ROOT/ditto.started" "$term_pid"; then
    expect_term_cleanup "TERM with the image mounted: exit 143, mount detached, work directory removed" "$term_pid"
else
    fail "the mounted-image run never reached the copy step: $(cat "$ROOT/term-mount.out")"
    wait "$term_pid" || true
fi

# TERM during a successful detach: the trap runs after the detach returns,
# while the mount point is still recorded; cleanup must not detach again.
mkdir -p "$ROOT/hshim"
printf '#!/bin/sh\nif [ "$1" = detach ]; then\n  echo x >> "%s/detach.count"\n  /usr/bin/hdiutil "$@" || exit $?\n  : > "%s/detach.done"\n  sleep 3\n  exit 0\nfi\nexec /usr/bin/hdiutil "$@"\n' "$ROOT" "$ROOT" > "$ROOT/hshim/hdiutil"
chmod +x "$ROOT/hshim/hdiutil"
env PATH="$ROOT/hshim:$PATH" AISM_FRESH_WAIT=1 "$CHECK" --dmg "$ROOT/img/fake.dmg" \
    > "$ROOT/term-detach.out" 2>&1 &
term_pid=$!
if wait_for_marker "$ROOT/detach.done" "$term_pid"; then
    expect_term_cleanup "TERM during a successful detach: exit 143, nothing left behind" "$term_pid"
    detaches="$(grep -c x "$ROOT/detach.count" || true)"
    [[ "$detaches" -eq 1 ]] && pass "TERM during a successful detach: exactly one detach" ||
        fail "TERM during a successful detach: $detaches detach calls"
else
    fail "the detach run never detached: $(cat "$ROOT/term-detach.out")"
    wait "$term_pid" || true
fi

# TERM with the receiver running: the fake serve records its own PID.
make_fake_app "$ROOT/Serving.app" "  echo \$\$ > \"$ROOT/serve.pid\""
env AISM_FRESH_WAIT=1 "$CHECK" --app "$ROOT/Serving.app" > "$ROOT/term-serve.out" 2>&1 &
term_pid=$!
if wait_for_marker "$ROOT/serve.pid" "$term_pid"; then
    serve_pid="$(cat "$ROOT/serve.pid")"
    expect_term_cleanup "TERM with the receiver running: exit 143, work directory removed" "$term_pid"
    if kill -0 "$serve_pid" 2>/dev/null; then
        fail "the receiver (pid $serve_pid) survived the interrupted run"
    else
        pass "the interrupted run stopped its receiver"
    fi
else
    fail "the serving run never started its receiver: $(cat "$ROOT/term-serve.out")"
    wait "$term_pid" || true
fi

# Detach fails and the image stays mounted: cleanup must keep the work
# directory, say so, exit non-zero and leave the mounted volume untouched.
mkdir -p "$ROOT/stuckshim"
printf '#!/bin/sh\nif [ "$1" = detach ]; then\n  echo x >> "%s/stuck.count"\n  exit 1\nfi\nexec /usr/bin/hdiutil "$@"\n' "$ROOT" > "$ROOT/stuckshim/hdiutil"
chmod +x "$ROOT/stuckshim/hdiutil"
run_check env PATH="$ROOT/stuckshim:$PATH" AISM_FRESH_WAIT=1 "$CHECK" --dmg "$ROOT/img/fake.dmg"
stuck_work="$(find "$WORK_PARENT" -mindepth 1 -maxdepth 1 -name 'aism-fresh.*' -print)"
stuck_mnt="$stuck_work/mnt"
if [[ "$OUT_RC" -ne 0 && -n "$stuck_work" && -d "$stuck_work" &&
    "$ERR" == *"$stuck_mnt is still mounted; left $stuck_work in place"* ]]; then
    pass "detach failure: non-zero exit, work directory kept and reported"
else
    fail "detach failure: exit $OUT_RC, work: ${stuck_work:-none}, stderr: $ERR"
fi
if [[ -n "$stuck_work" ]] && mount | grep -qF " on $(cd "$stuck_mnt" && pwd -P) (" &&
    [[ -x "$stuck_mnt/AISessionMonitor.app/Contents/MacOS/AISessionMonitor" &&
        -x "$stuck_mnt/AISessionMonitor.app/Contents/MacOS/aism-relay" &&
        -L "$stuck_mnt/Applications" ]]; then
    pass "detach failure: the image stays mounted with its contents intact"
else
    fail "detach failure: mount or its contents missing at ${stuck_mnt:-none}"
fi
stuck_detaches="$(grep -c x "$ROOT/stuck.count" || true)"
[[ "$stuck_detaches" -ge 2 ]] && pass "detach failure: cleanup retried the detach ($stuck_detaches calls)" ||
    fail "detach failure: $stuck_detaches detach calls"
# Release the fixture: real detach, confirm, then remove the kept directory.
if [[ -n "$stuck_work" ]]; then
    hdiutil detach "$stuck_mnt" -quiet || hdiutil detach "$stuck_mnt" -force -quiet || true
    own="$(stat -f '%d' "$stuck_mnt")" && parent="$(stat -f '%d' "$stuck_mnt/..")"
    if [[ "$own" == "$parent" ]]; then
        rm -rfx "$stuck_work"
    else
        fail "detach failure: could not release $stuck_mnt"
    fi
fi

leftover="$(find "$WORK_PARENT" -mindepth 1 -print)"
if [[ -z "$leftover" ]]; then
    pass "full runs removed their own work directory"
else
    fail "full runs left: $leftover"
fi
running="$(pgrep -f "$WORK_PARENT/aism-fresh" || true)"
if [[ -z "$running" ]]; then
    pass "no receiver of the runs is still alive"
else
    fail "receiver still running: $running"
fi

if [[ "$FAILED" -ne 0 ]]; then
    echo "test-fresh-machine-check: FAILED" >&2
    exit 1
fi
echo "test-fresh-machine-check: OK"
