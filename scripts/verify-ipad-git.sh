#!/usr/bin/env bash
# Plan step 11: runs the embedded Git probe in the iPad simulator (-PreiPadGitProbe) and checks the
# result with host Git. Build first with scripts/build-libgit2.sh and scripts/build-ipad-sim.sh.
#   scripts/verify-ipad-git.sh [--network]
# --network adds HTTPS checks against github.com and self-signed.badssl.com.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export DEVELOPER_DIR="${PRE_XCODE_DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
APP_DIR="$ROOT_DIR/build/PreiPad.app"
NETWORK=NO
[ "${1:-}" = "--network" ] && NETWORK=YES

nm "$APP_DIR/PreiPad" | grep " T _git_commit_create$" >/dev/null \
    || { echo "error: $APP_DIR has no libgit2 (run scripts/build-libgit2.sh, then scripts/build-ipad-sim.sh)" >&2; exit 1; }

# Install and open once so the app container exists, then stop the app to prepare it.
"$ROOT_DIR/scripts/launch-ipad-sim.sh" "$APP_DIR" >/dev/null
BUNDLE_ID="$(plutil -extract CFBundleIdentifier raw "$APP_DIR/Info.plist")"
xcrun simctl terminate booted "$BUNDLE_ID" >/dev/null 2>&1 || true
DATA="$(xcrun simctl get_app_container booted "$BUNDLE_ID" data)"
RESULT="$DATA/Library/Application Support/GitProbe.json"
REPO="$DATA/Documents/GitProbe"
HOST_REPOS="$DATA/Library/Application Support/GitProbeHostRepos"
rm -f "$RESULT"

# Repositories host Git makes with features libgit2 may not support.
rm -rf "$HOST_REPOS"
make_repo() {
    local name="$1"; shift
    git init -q "$@" "$HOST_REPOS/$name"
    printf 'from host\n' >"$HOST_REPOS/$name/file.txt"
    git -C "$HOST_REPOS/$name" add file.txt
    git -C "$HOST_REPOS/$name" -c user.name="Host Git" -c user.email=host@pre.invalid commit -q -m "Host commit"
}
make_repo plain
make_repo reftable --ref-format=reftable
make_repo sha256 --object-format=sha256
make_repo split-index && git -C "$HOST_REPOS/split-index" update-index --split-index
make_repo index-v4 && git -C "$HOST_REPOS/index-v4" update-index --index-version 4
"$ROOT_DIR/scripts/git-fixtures.sh" "$HOST_REPOS" merge-conflict >/dev/null

# A commit host Git adds on top of the probe repository, which the probe must read.
if [ -d "$REPO/.git" ]; then
    printf 'Host commit at %s\n' "$(date -u +%FT%TZ)" >>"$REPO/host.txt"
    git -C "$REPO" add host.txt
    git -C "$REPO" -c user.name="Host Git" -c user.email=host@pre.invalid commit -q -m "Host commit on top of the iPad commit"
    echo "Host commit: $(git -C "$REPO" rev-parse HEAD)"
fi

xcrun simctl launch booted "$BUNDLE_ID" -PreiPadGitProbe YES -PreiPadGitProbeNetwork "$NETWORK" >/dev/null
for _ in $(seq 1 240); do [ -f "$RESULT" ] && break; sleep 0.5; done
[ -f "$RESULT" ] || { echo "error: no probe result after 120 s" >&2; exit 1; }

echo "== Probe in the simulator"
python3 -I -c '
import json, sys
checks = json.load(open(sys.argv[1]))
for c in checks:
    print(("PASS " if c["ok"] else "FAIL ") + c["name"] + ": " + c["detail"])
sys.exit(0 if all(c["ok"] for c in checks) else 1)
' "$RESULT" || FAILED=1

echo "== Host Git ($(git --version))"
git -C "$REPO" fsck --full --strict --no-dangling
git -C "$REPO" log -3 --format='%h %an: %s'
git -C "$REPO" diff --quiet && git -C "$REPO" diff --cached --quiet && echo "index and worktree match HEAD"
STEP12="$DATA/Documents/GitStep12"
if [ -d "$STEP12/.git" ]; then
    echo "== Step 12 repository"
    git -C "$STEP12" fsck --full --strict --no-dangling
    git -C "$STEP12" log --all --oneline
    git -C "$STEP12" status --short --branch
fi
for dir in "$HOST_REPOS"/*; do
    printf '%s: %s; fsck: ' "$(basename "$dir")" "$(git -C "$dir" log -1 --format='%an: %s' 2>&1)"
    git -C "$dir" fsck --no-dangling >/dev/null 2>&1 && echo ok || echo FAILED
done
xcrun simctl terminate booted "$BUNDLE_ID" >/dev/null 2>&1 || true
exit "${FAILED:-0}"
