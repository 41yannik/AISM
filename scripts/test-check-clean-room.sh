#!/bin/bash
# Exit-code and reason contract of scripts/check-clean-room.sh: 0 clean, 1 a
# violation (a client on PATH, a detected provider, a wrong integration status,
# a malformed or truncated table, an install run that skipped the reconcile or
# never came up, or a written file), 2 a missing CLI. A broken
# clean-room check must never read as clean, and no single violation may hide
# behind another, so each case asserts the exit code, the reason it failed and
# that exactly one reason fired.
set -euo pipefail
cd "$(dirname "$0")/.."

ROOT="$(mktemp -d "${TMPDIR:-/tmp}/aism-clean-room-test.XXXXXX")"
trap 'rm -rf "$ROOT"' EXIT

# A fake `aism` that prints a providers table with the tab-separated installer,
# detected and integration columns. $1 path, $2 prelude shell, $3 detected
# value, $4 integration value (both applied to the first row only), $5 row count
# (default 18), $6 the value a row without an installer reports (default
# `none`), $7 number of columns (default 9; 8 drops the integration column),
# $8 the shell a `serve` call runs instead of printing the table (default:
# report listening and stay up like the real receiver).
# Every later installer-backed row reports `no` / `notDetected`.
make_fake_aism() {
    local path="$1" prelude="$2" detected="$3" integration="$4" \
          nrows="${5:-18}" noneinteg="${6:-none}" cols="${7:-9}" \
          serve="${8:-echo 'aism: listening on fake'; exec sleep 30}"
    {
        echo '#!/bin/sh'
        printf '%s\n' "$prelude"
        printf 'if [ "$1" = "serve" ]; then\n%s\nexit 0\nfi\n' "$serve"
        local first=1 n=0 id name vendor installer det integ
        while IFS='|' read -r id name vendor installer; do
            [ "$n" -ge "$nrows" ] && break
            if [ "$installer" = "yes" ]; then
                det="no"; integ="notDetected"
                if [ "$first" = 1 ]; then det="$detected"; integ="$integration"; fi
            else
                det="no"; integ="$noneinteg"
            fi
            first=0; n=$((n + 1))
            if [ "$cols" = "8" ]; then
                printf 'printf "%%s\\t%s\\t%s\\tlifecycle-hooks\\t%s\\tverified\\tno\\t%s\\n" %s\n' \
                    "$name" "$vendor" "$installer" "$det" "$id"
            else
                printf 'printf "%%s\\t%s\\t%s\\tlifecycle-hooks\\t%s\\tverified\\tno\\t%s\\t%s\\n" %s\n' \
                    "$name" "$vendor" "$installer" "$det" "$integ" "$id"
            fi
        done <<'ROWS'
claude-code|Claude Code|Anthropic|yes
codex|Codex|OpenAI|yes
gemini-cli|Gemini CLI|Google|yes
grok|Grok|xAI|yes
kimi-code|Kimi Code|Moonshot AI|yes
qwen-code|Qwen Code|Alibaba|yes
opencode|OpenCode|SST|yes
mimo-code|MiMo Code|Xiaomi|yes
muse-code|Muse Code|Meta|yes
cursor|Cursor|Anysphere|yes
antigravity|Antigravity|Google|yes
cline|Cline|Anthropic|no
kilo-code|Kilo Code|Kilo|no
droid|Droid|Factory AI|no
deepseek|DeepSeek|DeepSeek|no
glm|GLM|Zhipu AI|no
llama|Llama|Meta|no
mistral-vibe|Mistral Vibe|Mistral AI|no
ROWS
        echo 'exit 0'
    } > "$path"
    chmod +x "$path"
}

# A clean PATH: system tools only, so `command -v` finds no catalog client.
CLEAN_PATH="/usr/bin:/bin"

# $1 wanted exit, $2 name, $3 PATH, $4 binary, $5 a stderr fragment the run must
# carry (empty to skip). Both the exit code and the reason are asserted, and a
# failing run must name exactly one reason, so a case cannot pass because a
# different check happened to fail, and one violation cannot mask a second.
expect() {
    local want=$1 name=$2 path=$3 binary=$4 fragment=$5 got=0 reasons=0
    PATH="$path" scripts/check-clean-room.sh "$binary" > "$ROOT/$name.out" 2>&1 || got=$?
    if [ "$got" -ne "$want" ]; then
        echo "FAIL: $name: expected exit $want, got $got" >&2
        cat "$ROOT/$name.out" >&2
        exit 1
    fi
    if [ -n "$fragment" ] && ! grep -qF "$fragment" "$ROOT/$name.out"; then
        echo "FAIL: $name: output does not name the reason ($fragment)" >&2
        cat "$ROOT/$name.out" >&2
        exit 1
    fi
    if [ "$want" = "0" ]; then
        if ! grep -qF "clean-room: OK" "$ROOT/$name.out"; then
            echo "FAIL: $name: a clean run must say so" >&2
            cat "$ROOT/$name.out" >&2
            exit 1
        fi
    elif [ "$want" = "1" ]; then
        reasons="$(grep -c '^clean-room: ' "$ROOT/$name.out" || true)"
        if [ "$reasons" != "1" ]; then
            echo "FAIL: $name: expected exactly one reason, got $reasons" >&2
            cat "$ROOT/$name.out" >&2
            exit 1
        fi
    fi
    echo "ok: $name (exit $got)"
}

make_fake_aism "$ROOT/aism-clean" "" "no" "notDetected"
expect 0 clean "$CLEAN_PATH" "$ROOT/aism-clean" ""

make_fake_aism "$ROOT/aism-detected" "" "yes" "notDetected"
expect 1 detected "$CLEAN_PATH" "$ROOT/aism-detected" "providers detected"

# A configured integration on a home with no client is a write that should not
# have happened. Only the status column fails here.
make_fake_aism "$ROOT/aism-integration" "" "no" "configured"
expect 1 integration-not-clean "$CLEAN_PATH" "$ROOT/aism-integration" "integration status is wrong"

# An installer-backed provider that is not `notDetected` is the drift the
# reserved `unknown` value marks.
make_fake_aism "$ROOT/aism-unknown" "" "no" "unknown"
expect 1 installer-backed-unknown "$CLEAN_PATH" "$ROOT/aism-unknown" "integration status is wrong"

# A catalog entry without an installer must report `none`. A status there means
# the column drifted, and `unknown` is reserved for a missing status row.
make_fake_aism "$ROOT/aism-noinstaller" "" "no" "notDetected" 18 "unknown"
expect 1 no-installer-status "$CLEAN_PATH" "$ROOT/aism-noinstaller" "integration status is wrong"

# A full table and clean columns: only the file under the isolated home fails.
make_fake_aism "$ROOT/aism-writes" \
    'mkdir -p "$HOME/.claude"; : > "$HOME/.claude/settings.json"' "no" "notDetected"
expect 1 writes "$CLEAN_PATH" "$ROOT/aism-writes" "unexpected files"

# Eight columns: the status filter must not skip the table and pass.
make_fake_aism "$ROOT/aism-8col" "" "no" "notDetected" 18 "none" 8
expect 1 eight-columns "$CLEAN_PATH" "$ROOT/aism-8col" "not nine columns"

# Seventeen rows: a truncated table must not pass vacuously.
make_fake_aism "$ROOT/aism-truncated" "" "no" "notDetected" 17
expect 1 truncated "$CLEAN_PATH" "$ROOT/aism-truncated" "no row for 'mistral-vibe'"

# The status read stays clean; only the install run writes into the home.
make_fake_aism "$ROOT/aism-installs" "" "no" "notDetected" 18 "none" 9 \
    'mkdir -p "$HOME/.cursor"; : > "$HOME/.cursor/hooks.json"; echo "aism: listening on fake"; exec sleep 30'
expect 1 install-run-writes "$CLEAN_PATH" "$ROOT/aism-installs" "unexpected files"

# An install run that skipped the reconcile proves nothing and must not pass.
make_fake_aism "$ROOT/aism-skips" "" "no" "notDetected" 18 "none" 9 \
    'echo "aism: provider setup skipped; pass --provider-home or --reconcile-providers" >&2; echo "aism: listening on fake"; exec sleep 30'
expect 1 install-run-skipped "$CLEAN_PATH" "$ROOT/aism-skips" "skipped the provider reconcile"

# A receiver that dies before listening never ran the reconcile either.
make_fake_aism "$ROOT/aism-dies" "" "no" "notDetected" 18 "none" 9 \
    'echo "aism: cannot start server: socketPathTooLong" >&2; exit 1'
expect 1 install-run-dies "$CLEAN_PATH" "$ROOT/aism-dies" "never reported listening"

mkdir -p "$ROOT/fakebin"
printf '#!/bin/sh\nexit 0\n' > "$ROOT/fakebin/claude"
chmod +x "$ROOT/fakebin/claude"
make_fake_aism "$ROOT/aism-clean2" "" "no" "notDetected"
expect 1 client-present "$ROOT/fakebin:$CLEAN_PATH" "$ROOT/aism-clean2" "is installed"

expect 2 missing-cli "$CLEAN_PATH" "$ROOT/does-not-exist" "CLI not found"

echo "all clean-room check cases passed"
