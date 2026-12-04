#!/bin/bash
# Read-only ENV-001 isolation check. Lists running AISM instances with bundle id,
# channel, data root, and socket, and exits 1 if a development instance holds
# the production socket or bundle identifier.
# Set AISM_ISOLATION_TEST_PROCESSES to a fixture file to exercise offline.
set -euo pipefail

PROD_BUNDLE_ID="de.yannik.AISessionMonitor"
PROD_SOCKET_SUFFIX="/.config/ai-session-monitor/events.sock"

collect_live_processes() {
  local line pid cmd bundle_id channel data_root socket
  while IFS= read -r line; do
    [[ -z "$line" ]] && continue
    pid="${line%% *}"
    cmd="${line#* }"
    case "$cmd" in
      *AISessionMonitor*|*aism\ serve*|*aism\ app*|*/aism\ *|*/aism)
        ;;
      *)
        continue
        ;;
    esac
    bundle_id="unknown"
    channel="Development"
    data_root="unknown"
    socket="default"
    if [[ "$cmd" == *"--socket "* ]]; then
      socket="${cmd#*--socket }"
      socket="${socket%% *}"
    fi
    if [[ "$cmd" == *"AISessionMonitor.app/Contents/MacOS/AISessionMonitor"* ]]; then
      local plist="${cmd%%/Contents/MacOS/*}/Contents/Info.plist"
      if [[ -r "$plist" ]]; then
        bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$plist" 2>/dev/null || echo unknown)"
        channel="$(/usr/libexec/PlistBuddy -c 'Print :AISMReleaseChannel' "$plist" 2>/dev/null || echo Development)"
      fi
    elif [[ "$cmd" == *"AISessionMonitor"* || "$cmd" == *"/aism"* ]]; then
      bundle_id="unbundled"
      channel="Development"
    fi
    printf 'pid=%s|bundle_id=%s|channel=%s|data_root=%s|socket=%s\n' \
      "$pid" "$bundle_id" "$channel" "$data_root" "$socket"
  done < <(ps -eo pid=,args= | sed 's/^[[:space:]]*//')
}

feed=""
if [[ -n "${AISM_ISOLATION_TEST_PROCESSES:-}" ]]; then
  feed="$(cat "$AISM_ISOLATION_TEST_PROCESSES")"
else
  feed="$(collect_live_processes)"
fi

status=0
while IFS= read -r row; do
  [[ -z "$row" ]] && continue
  echo "$row"

  bundle_id="$(sed -n 's/.*|bundle_id=\([^|]*\).*/\1/p' <<<"$row")"
  channel="$(sed -n 's/.*|channel=\([^|]*\).*/\1/p' <<<"$row")"
  socket="$(sed -n 's/.*|socket=\([^|]*\).*/\1/p' <<<"$row")"

  if [[ "$channel" == "Development" || "$bundle_id" == "de.yannik.AISessionMonitor.dev" || "$bundle_id" == "unbundled" ]]; then
    if [[ "$bundle_id" == "$PROD_BUNDLE_ID" ]]; then
      echo "isolation violation: development instance holds production bundle id ($row)" >&2
      status=1
    fi
    if [[ "$socket" == *"$PROD_SOCKET_SUFFIX" ]]; then
      echo "isolation violation: development instance holds production socket ($row)" >&2
      status=1
    fi
  fi
done <<<"$feed"

exit "$status"
