#!/bin/bash
# Prints one SHA-256 over the working-tree content of every tracked file in the
# package-relevant paths. This is the value the technical baseline pins.
#
# Content, not a revision: a revision pin cannot survive a squash merge. The
# branch commit a baseline pinned no longer exists on `main` afterwards, so the
# gate failed on every merge instead of on real drift.
#
# Only tracked files are hashed. A NEW file that is not staged yet would not be
# seen here, so the caller must additionally reject a dirty package tree; see
# check-current-docs.sh.
set -euo pipefail
cd "$(dirname "$0")/.."

# Keep in sync with PACKAGE_PATHS in check-current-docs.sh.
git ls-files -z \
    Sources Resources scripts config Package.swift Package.resolved |
    xargs -0 shasum -a 256 |
    shasum -a 256 |
    cut -d' ' -f1
