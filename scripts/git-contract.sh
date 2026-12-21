#!/usr/bin/env bash
# Runs the Git contract (plan step 26) against host Git and embedded Git (libgit2) on fresh
# fixtures from scripts/git-fixtures.sh, and prints which cases pass, differ, are missing or are
# unsupported optional features. Full results: build/git-contract/results.json.
#   scripts/git-contract.sh [--record] [--filter <text>] [--keep]
# --record stores host results as the reference in Tests/GitContract/host-reference.json.
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"
scripts/build-libgit2.sh >/dev/null
# A separate build path: PRE_EMBEDDED_GIT changes the manifest, and sharing .build would
# rebuild the normal Mac build every time the variable flips.
PRE_EMBEDDED_GIT=1 swift build --build-path .build/embedded-git --product pre-git-contract 2>&1 | grep -E "error|warning: unre|Compiling|Build complete" | grep -v "^\[" || true
exec .build/embedded-git/debug/pre-git-contract "$@"
