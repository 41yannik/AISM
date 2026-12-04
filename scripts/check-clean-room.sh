#!/bin/bash
# Clean-room detection check (ENV-001 supporting evidence).
#
# On a machine with no AI client installed, the app must detect nothing and
# install nothing. Runs the built CLI with an isolated temp HOME and an
# explicit --provider-home inside that temp root. It reads two read-only
# diagnostics: `providers --integrations` (detection plus the installed
# ProviderIntegrationManager status, which compares content and writes nothing)
# and the whole isolated home afterwards. Between the two it runs the
# unattended reconcile once through `serve`. Fails when a catalog client is
# present (the clean-room premise is then false), when the providers output
# looks truncated, when any provider is detected, when any provider's
# integration status is not `notDetected`, when the install run skipped the
# reconcile or never came up, or when any file appears under the isolated
# home. Exit 0 clean, 1 a violation, 2 the CLI is missing.
set -euo pipefail
cd "$(dirname "$0")/.."

BIN="${1:-.build/debug/aism}"
if [[ ! -x "$BIN" ]]; then
  echo "clean-room: CLI not found or not executable: $BIN" >&2
  exit 2
fi

# The catalog command names (ProviderVersionDetector.cliCommands values). Any of
# these on PATH makes this machine unclean and the check meaningless.
CATALOG_COMMANDS=(claude codex gemini grok kimi qwen opencode droid cline mimo muse cursor agy)
for cmd in "${CATALOG_COMMANDS[@]}"; do
  if command -v "$cmd" >/dev/null 2>&1; then
    echo "clean-room: client '$cmd' is installed; this machine is not clean" >&2
    exit 1
  fi
done

RUN="$(mktemp -d "${TMPDIR:-/tmp}/aism-cleanroom.XXXXXX")"
trap 'rm -rf "$RUN"' EXIT
mkdir -p "$RUN/home" "$RUN/tmp"

status=0

out="$(env HOME="$RUN/home" CFFIXED_USER_HOME="$RUN/home" TMPDIR="$RUN/tmp" \
  "$BIN" providers --integrations --provider-home "$RUN/home")"

# Every row must carry all nine columns. Without this the two filters below would
# silently skip an eight-column table and the check would pass without checking.
malformed="$(printf '%s\n' "$out" | awk -F'\t' 'NF!=9 {print $1 " (" NF " columns)"}')"
if [[ -n "$malformed" ]]; then
  echo "clean-room: providers output is not nine columns:" >&2
  printf '%s\n' "$malformed" | sed 's/^/  /' >&2
  status=1
fi

# A truncated or silent output must not pass vacuously: require a row for every
# expected client.
for id in claude-code codex gemini-cli grok kimi-code qwen-code opencode \
          mimo-code muse-code cursor antigravity cline kilo-code droid \
          deepseek glm llama mistral-vibe; do
  if ! printf '%s\n' "$out" | awk -F'\t' -v id="$id" '$1==id {found=1} END {exit found ? 0 : 1}'; then
    echo "clean-room: providers output has no row for '$id'" >&2
    status=1
  fi
done

detected="$(printf '%s\n' "$out" | awk -F'\t' 'NF>=8 && $8=="yes" {print $1}')"
if [[ -n "$detected" ]]; then
  echo "clean-room: providers detected on a clean machine:" >&2
  printf '  %s\n' $detected >&2
  status=1
fi

# ProviderIntegrationManager.status must read `notDetected` for every
# installer-backed provider and `none` for a catalog entry without an installer.
# A `configured`, `unchanged`, `degraded`, `blocked` or `unknown` row means
# something was installed on a machine that has none of the clients; a `none` on
# an installer-backed provider, or a status on an entry without one, means the
# column drifted.
wrong="$(printf '%s\n' "$out" | awk -F'\t' '
  NF==9 {
    if ($5!="yes" && $5!="no") print $1 " (installer=" $5 ")"
    else if ($5=="yes" && $9!="notDetected") print $1 "=" $9
    else if ($5=="no" && $9!="none") print $1 "=" $9
  }')"
if [[ -n "$wrong" ]]; then
  echo "clean-room: integration status is wrong:" >&2
  printf '%s\n' "$wrong" | sed 's/^/  /' >&2
  status=1
fi

# A status read writes nothing by construction, so it alone cannot prove that
# nothing is installed. Run the unattended reconcile entry point once: the
# headless receiver with an explicit --provider-home and onboarding finished
# (consent pending would skip the reconcile and pass vacuously). Socket, state,
# preferences and OTLP stay outside the isolated home; the receiver is stopped
# once it reports listening, which it does only after the reconcile.
mkdir -p "$RUN/serve"
printf '%s\n' '<?xml version="1.0" encoding="UTF-8"?>' \
  '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">' \
  '<plist version="1.0"><dict>' \
  '<key>de.yannik.AISessionMonitor.onboardingCompleted</key><true/>' \
  '</dict></plist>' > "$RUN/serve/preferences.plist"
env HOME="$RUN/home" CFFIXED_USER_HOME="$RUN/home" TMPDIR="$RUN/tmp" \
  "$BIN" serve --provider-home "$RUN/home" --socket "$RUN/serve/aism.sock" \
  --state "$RUN/serve/state.json" --preferences-file "$RUN/serve/preferences.plist" \
  --otlp-port 0 > "$RUN/serve/out" 2>&1 &
serve_pid=$!
listening=0
for _ in $(seq 1 150); do
  if grep -q '^aism: listening on ' "$RUN/serve/out"; then listening=1; break; fi
  kill -0 "$serve_pid" 2>/dev/null || break
  sleep 0.2
done
kill "$serve_pid" 2>/dev/null || true
wait "$serve_pid" 2>/dev/null || true
if [[ "$listening" -ne 1 ]]; then
  echo "clean-room: the install run never reported listening:" >&2
  sed 's/^/  /' "$RUN/serve/out" >&2
  status=1
elif grep -q 'provider setup skipped' "$RUN/serve/out"; then
  echo "clean-room: the install run skipped the provider reconcile:" >&2
  sed 's/^/  /' "$RUN/serve/out" >&2
  status=1
fi

# Nothing at all may appear under the isolated home. This covers every hook,
# plugin, state and backup file, not a hand-kept path list.
if [[ -n "$(find "$RUN/home" -mindepth 1 -print -quit)" ]]; then
  echo "clean-room: unexpected files under the isolated home:" >&2
  find "$RUN/home" -mindepth 1 >&2
  status=1
fi

if [[ "$status" -eq 0 ]]; then
  echo "clean-room: OK (no client installed, nothing detected, nothing written)"
fi
exit "$status"
