#!/bin/bash
# Contract tests for scripts/check-environment-isolation.sh:
# 0 on clean machine / synthetic production-only or isolated-dev listing,
# 1 when a development build holds the production socket or bundle ID.
set -euo pipefail
cd "$(dirname "$0")/.."

SCRIPT="scripts/check-environment-isolation.sh"
if [[ ! -x "$SCRIPT" ]]; then
  echo "test-check-environment-isolation: missing executable $SCRIPT" >&2
  exit 1
fi

TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/aism-isolation-test.XXXXXX")"
trap 'rm -rf "$TMP_ROOT"' EXIT

clean_feed="$TMP_ROOT/clean.txt"
cat > "$clean_feed" <<'EOF'
pid=101|bundle_id=de.yannik.AISessionMonitor|channel=Release|data_root=/Users/test/Library/Application Support/AISessionMonitor|socket=/Users/test/.config/ai-session-monitor/events.sock
pid=102|bundle_id=de.yannik.AISessionMonitor.dev|channel=Development|data_root=/Users/test/Library/Application Support/AISessionMonitor-Dev|socket=/Users/test/.config/ai-session-monitor-dev/events.sock
EOF
AISM_ISOLATION_TEST_PROCESSES="$clean_feed" "$SCRIPT" >/dev/null

dev_holding_prod_socket="$TMP_ROOT/bad-socket.txt"
cat > "$dev_holding_prod_socket" <<'EOF'
pid=201|bundle_id=de.yannik.AISessionMonitor.dev|channel=Development|data_root=/Users/test/Library/Application Support/AISessionMonitor-Dev|socket=/Users/test/.config/ai-session-monitor/events.sock
EOF
if AISM_ISOLATION_TEST_PROCESSES="$dev_holding_prod_socket" "$SCRIPT" >/dev/null 2>&1; then
  echo "expected failure when development build holds production socket" >&2
  exit 1
fi

dev_holding_prod_bundle="$TMP_ROOT/bad-bundle.txt"
cat > "$dev_holding_prod_bundle" <<'EOF'
pid=202|bundle_id=de.yannik.AISessionMonitor|channel=Development|data_root=/Users/test/Library/Application Support/AISessionMonitor-Dev|socket=/Users/test/.config/ai-session-monitor-dev/events.sock
EOF
if AISM_ISOLATION_TEST_PROCESSES="$dev_holding_prod_bundle" "$SCRIPT" >/dev/null 2>&1; then
  echo "expected failure when development channel holds production bundle ID" >&2
  exit 1
fi

echo "test-check-environment-isolation: all checks passed"
