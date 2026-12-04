#!/bin/bash
# Semi-real acceptance of the background-activity signal (ADR-018 / B1).
# Synthetic Claude files, real Scanner → Reducer → Persistence → Projection.
# Never touches ~/.claude, ~/Library, or ~/.aism.
set -euo pipefail

usage() {
    cat <<'EOF'
usage: scripts/background-activity-acceptance.sh [--bin PATH] [--root PATH]

Runs a headless aism serve against an isolated provider home. A dummy
/bin/sleep process backs the roster. The script appends to a sub-agent
jsonl for ~20 s, then stops and waits ≤ 180 s for the presentation to
fall back from 🔵 to 🟢.

Prints a redacted log to stdout. Does not write under the login home.
EOF
}

BIN=""
ROOT=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --bin) BIN="$2"; shift 2 ;;
        --root) ROOT="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "unknown argument: $1" >&2; usage; exit 2 ;;
    esac
done

if [[ -z "$BIN" ]]; then
    if [[ -x /tmp/aism-wt-build/debug/aism ]]; then
        BIN=/tmp/aism-wt-build/debug/aism
    elif DEBUG_BIN_DIR="$(swift build --show-bin-path 2>/dev/null)" &&
        [[ -x "$DEBUG_BIN_DIR/aism" ]]; then
        # SwiftPM names its own product directory; the layout differs between
        # swiftbuild (Swift 6.4's default) and the native build system.
        BIN="$DEBUG_BIN_DIR/aism"
    else
        echo "aism binary not found; pass --bin" >&2
        exit 1
    fi
fi
if [[ ! -x "$BIN" ]]; then
    echo "not executable: $BIN" >&2
    exit 1
fi

if [[ -z "$ROOT" ]]; then
    ROOT="/tmp/aism-bg-accept-$(date -u +%Y%m%dT%H%M%SZ)"
fi

redact() {
    # Keep the log free of personal and run-specific absolute paths.
    sed -e "s|$ROOT|<isolated-root>|g" \
        -e "s|$HOME|<home>|g" \
        -e "s|/Users/[^/[:space:]]*|<home>|g" \
        -e "s|/var/folders/[^[:space:]]*|<tmpdir>|g" \
        -e "s|/tmp/aism-wt-build|<build>|g"
}

ts() { date -u +"%Y-%m-%dT%H:%M:%S.000Z"; }

mkdir -p "$ROOT"
HOME_DIR="$ROOT/home"
STATE="$ROOT/state.json"
SOCKET="$ROOT/events.sock"
SETTINGS="$ROOT/claude-settings.json"
CWD="$ROOT/project"
SID="aism-bg-accept-session"
SLUG="${CWD//\//-}"
PROJECTS="$HOME_DIR/.claude/projects/$SLUG"
SUBAGENT="$PROJECTS/$SID/subagents/agent-x.jsonl"
TRANSCRIPT="$PROJECTS/$SID.jsonl"
ROSTER_DIR="$HOME_DIR/.claude/sessions"
OTLP_PORT=43717
APPEND_PID=""
SERVE_PID=""
SLEEP_PID=""

cleanup() {
    if [[ -n "${APPEND_PID}" ]] && kill -0 "$APPEND_PID" 2>/dev/null; then
        kill "$APPEND_PID" 2>/dev/null || true
        wait "$APPEND_PID" 2>/dev/null || true
    fi
    if [[ -n "${SERVE_PID}" ]] && kill -0 "$SERVE_PID" 2>/dev/null; then
        kill -TERM "$SERVE_PID" 2>/dev/null || true
        wait "$SERVE_PID" 2>/dev/null || true
    fi
    if [[ -n "${SLEEP_PID}" ]] && kill -0 "$SLEEP_PID" 2>/dev/null; then
        kill "$SLEEP_PID" 2>/dev/null || true
        wait "$SLEEP_PID" 2>/dev/null || true
    fi
}
trap cleanup EXIT

log() { printf '%s  %s\n' "$(ts)" "$*"; }

status_line() {
    "$BIN" status --state "$STATE" --socket "$SOCKET" 2>/dev/null | redact || true
}

state_background_field() {
    # metadata.backgroundActivityAt from the isolated state file, or "absent".
    if [[ ! -f "$STATE" ]]; then
        echo "absent"
        return
    fi
    /opt/anaconda3/bin/python3 - "$STATE" <<'PY'
import json, sys
path = sys.argv[1]
try:
    data = json.load(open(path))
except Exception:
    print("unreadable")
    raise SystemExit
stamp = None
for record in (data.get("sessions") or {}).values():
    meta = ((record.get("evidence") or {}).get("metadata") or {})
    value = meta.get("backgroundActivityAt")
    if value:
        stamp = value
        break
print(stamp or "absent")
PY
}

echo "=== environment ==="
echo "commit  $(git rev-parse HEAD)"
echo "branch  $(git branch --show-current)"
echo "binary  $(redact <<<"$BIN")"
echo "root    <isolated-root>"
sw_vers | redact
uname -m
echo "swift   $(swift --version 2>/dev/null | head -1)"
echo

log "starting dummy process"
/bin/sleep 900 &
SLEEP_PID=$!
STARTED_AT_MS=$(( $(date +%s) * 1000 ))
log "dummy pid=$SLEEP_PID startedAtMs=$STARTED_AT_MS"

mkdir -p "$ROSTER_DIR" "$PROJECTS/$SID/subagents" "$CWD"
printf '{}\n' > "$SETTINGS"

cat > "$ROSTER_DIR/${SLEEP_PID}.json" <<EOF
{"pid":${SLEEP_PID},"sessionId":"${SID}","cwd":"${CWD}","startedAt":${STARTED_AT_MS}}
EOF

# Main transcript already finished. Content is synthetic and never persisted.
cat > "$TRANSCRIPT" <<EOF
{"type":"assistant","timestamp":"$(ts)","isSidechain":false,"message":{"role":"assistant","stop_reason":"end_turn","content":[{"type":"text","text":"SYNTHETIC-ACCEPTANCE"}]}}
EOF

printf '%s\n' '{"type":"assistant","timestamp":"'"$(ts)"'"}' > "$SUBAGENT"

log "starting isolated serve"
"$BIN" serve \
    --socket "$SOCKET" \
    --state "$STATE" \
    --settings "$SETTINGS" \
    --provider-home "$HOME_DIR" \
    --otlp-port "$OTLP_PORT" \
    >"$ROOT/serve.stdout" 2>"$ROOT/serve.stderr" &
SERVE_PID=$!

deadline=$((SECONDS + 10))
while [[ ! -S "$SOCKET" ]]; do
    if [[ $SECONDS -ge $deadline ]]; then
        log "FAIL: serve did not bind the isolated socket"
        redact < "$ROOT/serve.stderr" || true
        exit 1
    fi
    sleep 0.1
done
log "serve listening pid=$SERVE_PID"

log "append loop start (every 2s)"
(
    while true; do
        printf '%s\n' '{"type":"assistant","timestamp":"'"$(ts)"'"}' >> "$SUBAGENT"
        sleep 2
    done
) &
APPEND_PID=$!

blue_at=""
for _ in $(seq 1 40); do
    line="$(status_line)"
    stamp="$(state_background_field)"
    log "status  ${line:-<empty>}  backgroundActivityAt=${stamp}"
    if [[ "$line" == *🔵* ]]; then
        blue_at="$(ts)"
        break
    fi
    sleep 1
done

if [[ -z "$blue_at" ]]; then
    log "FAIL: never observed 🔵"
    echo "=== serve stderr (redacted) ==="
    redact < "$ROOT/serve.stderr" || true
    echo "=== state (redacted, keys only) ==="
    if [[ -f "$STATE" ]]; then
        /opt/anaconda3/bin/python3 - "$STATE" <<'PY' | redact
import json, sys
data = json.load(open(sys.argv[1]))
print("schemaVersion", data.get("schemaVersion"))
print("sessionKeys", list((data.get("sessions") or {}).keys()))
for key, record in (data.get("sessions") or {}).items():
    ev = record.get("evidence") or {}
    meta = ev.get("metadata") or {}
    print(key, "activity", (record.get("status") or {}).get("activity"),
          "lifecycle", record.get("lifecycle"),
          "backgroundActivityAt", meta.get("backgroundActivityAt"))
PY
    fi
    exit 1
fi

log "observed 🔵; keep appending for ~20 s"
sleep 20
for _ in 1 2 3; do
    line="$(status_line)"
    stamp="$(state_background_field)"
    log "status  ${line:-<empty>}  backgroundActivityAt=${stamp}"
    sleep 2
done

log "stopping appends"
kill "$APPEND_PID" 2>/dev/null || true
wait "$APPEND_PID" 2>/dev/null || true
APPEND_PID=""
append_stopped_at="$(ts)"
log "appends stopped at $append_stopped_at"

green_at=""
# 90 s window + slow-tier scan lag (15 s) + flush; cap at 180 s as specified.
for _ in $(seq 1 180); do
    line="$(status_line)"
    stamp="$(state_background_field)"
    log "status  ${line:-<empty>}  backgroundActivityAt=${stamp}"
    if [[ "$line" == *🟢* && "$line" != *🔵* ]]; then
        green_at="$(ts)"
        break
    fi
    sleep 1
done

if [[ -z "$green_at" ]]; then
    log "FAIL: did not fall back to 🟢 within 180 s after appends stopped"
    exit 1
fi

log "observed 🟢; no new main-transcript line was written"
if grep -q SYNTHETIC-ACCEPTANCE "$STATE" 2>/dev/null; then
    log "FAIL: persisted state contains synthetic transcript text"
    exit 1
fi
log "privacy  state.json does not contain SYNTHETIC-ACCEPTANCE"

echo
echo "=== result ==="
echo "path            headless serve (LocalSourceDriver + SessionStore)"
echo "first_blue      $blue_at"
echo "appends_stopped $append_stopped_at"
echo "first_green     $green_at"
echo "verdict         PASS"
echo "note            synthetic provider files, real pipeline; human AppKit check (panel visibly blue) remains open"
