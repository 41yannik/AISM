#!/bin/bash
# Reports package provenance while deliberately ignoring editor-local files.
#
# Exactly three state values exist and nothing else may ever be printed:
#   clean   - a git checkout with no uncommitted package-relevant change
#   dirty   - a git checkout with such a change
#   unknown - the path is not a git work tree at all, OR git could not be asked
#             (a failed `git status`: corrupted index, unreadable object store,
#             a worktree git refuses), so nothing can attest what went into it.
#             "unknown" is strictly LESS provenance than "dirty", never more;
#             callers that gate on provenance must treat it at least as
#             strictly as "dirty".
#
# `revision` prints exactly one line too: a full 40-hex commit id, or the same
# "unknown" token. A repository without a commit, a detached unreadable HEAD or
# any other unresolvable reference is "unknown" - never git's echoed argument
# and never two lines. See the mode below for what that cost once.
set -euo pipefail

MODE="${1:-state}"
REPOSITORY_ROOT="${2:-$(cd "$(dirname "$0")/.." && pwd)}"

case "$MODE" in
revision | state) ;;
*)
    echo "Verwendung: $0 revision|state [repository-root]" >&2
    exit 2
    ;;
esac

if ! git -C "$REPOSITORY_ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    echo "unknown"
    exit 0
fi

case "$MODE" in
revision)
    # Exactly one line comes out of here: a full 40-hex commit id, or the token
    # "unknown". Nothing else, and never two lines.
    #
    # `git rev-parse HEAD || echo unknown` produced BOTH failure modes at once
    # on a repository without a commit. git echoes the unresolved argument -
    # the literal text "HEAD" - on stdout, THEN exits non-zero, so the fallback
    # appended a second line and the caller read "HEAD\nunknown". Two harms in
    # one value: the word "HEAD" is not a revision but reads like an answer,
    # which is precisely the guess this script exists not to make; and the
    # embedded newline broke the caller downstream (package-app.sh substitutes
    # this value into Info.plist with sed, which refuses a newline inside the
    # replacement and aborted the packaging run).
    #
    # So the output is validated by SHAPE, not by git's exit status alone.
    if REVISION_OUTPUT="$(git -C "$REPOSITORY_ROOT" rev-parse HEAD 2>/dev/null)" \
        && [[ "$REVISION_OUTPUT" =~ ^[0-9a-f]{40}$ ]]; then
        echo "$REVISION_OUTPUT"
    else
        echo "unknown"
    fi
    ;;
state)
    # The exit status has to be read, not just the text on stdout. Wrapping the
    # call in `[[ -n "$(...)" ]]` threw it away: a `git status` that FAILED -
    # a corrupted or misdirected index, an unreadable object store, a worktree
    # git can no longer make sense of - produces empty stdout, and empty stdout
    # was reported as "clean". That is the worst possible direction for this
    # gate: the case where git could attest nothing at all came out as the
    # strongest provenance claim the script can make, and package-app.sh's
    # Developer-ID guard let it through.
    #
    # A failed invocation therefore reports "unknown", which callers treat at
    # least as strictly as "dirty" (see the header contract above). stderr is
    # discarded so the caller keeps reading exactly one of the three tokens.
    if ! STATUS_OUTPUT="$(git -C "$REPOSITORY_ROOT" status --porcelain --untracked-files=all -- \
        Sources Resources scripts config Package.swift Package.resolved 2>/dev/null)"; then
        echo "unknown"
        exit 0
    fi
    if [[ -n "$STATUS_OUTPUT" ]]; then
        echo "dirty"
    else
        echo "clean"
    fi
    ;;
esac
