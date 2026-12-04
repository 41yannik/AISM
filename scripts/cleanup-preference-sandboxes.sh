#!/bin/bash
# Lists, and with --apply removes, preference files that AISM test and
# acceptance runs left in ~/Library/Preferences.
#
# Why they exist: cfprefsd ignores HOME and CFFIXED_USER_HOME, so every named
# suite (`UserDefaults(suiteName:)`, `--preferences-suite`, `defaults write`)
# became a real file there, and `removePersistentDomain` empties such a file
# but leaves it behind. Tests now use `--preferences-file`; the only suites
# still allowed are `aism.sandbox.*` for packaged-bundle acceptance.
#
# Dry run by default: prints counts per pattern and touches nothing.
#   --list       also print every candidate name (names only, never contents)
#   --apply      for each candidate: `defaults delete <domain>` so cfprefsd
#                drops its cache, then remove the file; fails when a removed
#                file is still there or reappears within two seconds; a
#                removal counts only once its path is gone
#   --directory  scan another directory (dry run only; for tests)
#
# Never a candidate: the production domain, the legacy CLI domain, the
# development domain, the global domain, anything that is not a regular
# file, and any domain a running process names in its arguments.
set -euo pipefail

apply=0
list=0
directory="$HOME/Library/Preferences"
custom_directory=0

while [ $# -gt 0 ]; do
    case "$1" in
        --apply) apply=1 ;;
        --list) list=1 ;;
        --directory)
            [ $# -ge 2 ] || { echo "cleanup: --directory needs a path" >&2; exit 2; }
            directory="$2"; custom_directory=1; shift ;;
        -h|--help) sed -n '2,21p' "$0"; exit 0 ;;
        *) echo "cleanup: unknown argument $1" >&2; exit 2 ;;
    esac
    shift
done

if [ "$apply" -eq 1 ] && [ "$custom_directory" -eq 1 ]; then
    echo "cleanup: --apply works only on ~/Library/Preferences, where cfprefsd owns the domains" >&2
    exit 2
fi
[ -d "$directory" ] || { echo "cleanup: no directory $directory" >&2; exit 2; }

# Domain prefixes written by tests and acceptance tools, each followed by a
# generated part. Order only affects the report.
patterns=(
    "aism.sandbox."
    "de.yannik.AISessionMonitor.test."
    "de.yannik.AISessionMonitor.tests."
    "de.yannik.AISessionMonitor.sockarg."
    "de.yannik.AISessionMonitor.prefguard."
    "aism.legacy.test."
    "aism.tests.legacy."
    "AISM.NavigationE2E."
    "aism.acceptance."
    "aism.counter."
)

# Real domains. Checked by exact name in addition to the patterns, so a
# future pattern can never reach them.
is_protected() {
    case "$1" in
        de.yannik.AISessionMonitor|de.yannik.AISessionMonitor.dev|aism|NSGlobalDomain|.GlobalPreferences) return 0 ;;
    esac
    return 1
}

running_arguments="$(ps -axo args= 2>/dev/null || true)"

candidates=()
in_use=0
for prefix in "${patterns[@]}"; do
    count=0
    for path in "$directory/$prefix"*.plist; do
        [ -e "$path" ] || [ -L "$path" ] || continue
        name="$(basename "$path")"
        domain="${name%.plist}"
        [ "${#domain}" -gt "${#prefix}" ] || continue
        if is_protected "$domain"; then continue; fi
        if [ -L "$path" ] || [ ! -f "$path" ]; then continue; fi
        if [[ "$running_arguments" == *"$domain"* ]]; then
            in_use=$((in_use + 1))
            continue
        fi
        candidates+=("$domain")
        count=$((count + 1))
    done
    printf '%-40s %6d\n' "$prefix*" "$count"
done

total=${#candidates[@]}
printf '%-40s %6d\n' "candidates" "$total"
printf '%-40s %6d\n' "skipped, named by a running process" "$in_use"
if [ -e "$directory/de.yannik.AISessionMonitor.plist" ]; then
    echo "de.yannik.AISessionMonitor.plist: present, never a candidate"
fi

# bash 3.2 with `set -u` treats an empty array as unbound, so every expansion
# of `candidates` sits behind an explicit length check and stays quoted.
if [ "$list" -eq 1 ] && [ "$total" -gt 0 ]; then
    printf '%s\n' "${candidates[@]}"
fi

if [ "$apply" -eq 0 ]; then
    echo "dry run: nothing removed; rerun with --apply to remove the candidates"
    exit 0
fi

# A removal counts only once its path is gone. A file that vanished or
# changed type before this loop, or that is still there afterwards, is
# reported as not removed.
removed=0
not_removed=0
if [ "$total" -gt 0 ]; then
    for domain in "${candidates[@]}"; do
        path="$directory/$domain.plist"
        if [ ! -f "$path" ] || [ -L "$path" ]; then
            not_removed=$((not_removed + 1))
            continue
        fi
        /usr/bin/defaults delete "$domain" >/dev/null 2>&1 || true
        if [ -f "$path" ] && [ ! -L "$path" ]; then
            rm -f -- "$path"
        fi
        if [ ! -e "$path" ] && [ ! -L "$path" ]; then
            removed=$((removed + 1))
        else
            not_removed=$((not_removed + 1))
        fi
    done
fi

# One probe after two seconds. A domain a process writes again later is not
# caught here; a second dry run shows it.
sleep 2
reappeared=0
if [ "$total" -gt 0 ]; then
    for domain in "${candidates[@]}"; do
        if [ -e "$directory/$domain.plist" ]; then
            reappeared=$((reappeared + 1))
        fi
    done
fi
printf '%-40s %6d\n' "removed" "$removed"
printf '%-40s %6d\n' "not removed" "$not_removed"
printf '%-40s %6d\n' "present again after 2 s" "$reappeared"
[ "$reappeared" -eq 0 ] && [ "$not_removed" -eq 0 ]
