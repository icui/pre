#!/usr/bin/env bash
# Plan step 13: authenticated remotes with embedded Git in the iPad simulator, without Pre Server
# or gh. Serves a private repository over HTTP with Basic authentication on 127.0.0.1
# (scripts/git-http-remote.py), runs the probe (-PreiPadGitRemoteProbe, Sources/PreiPad/GitRemoteProbe.swift),
# acts as the other collaborator when the probe asks, and checks the remote with host Git.
#   scripts/verify-ipad-git-remotes.sh [--network]
# --network adds an untrusted-certificate check against self-signed.badssl.com.
# Build first with scripts/build-ipad-sim.sh.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export DEVELOPER_DIR="${PRE_XCODE_DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0
APP_DIR="$ROOT_DIR/build/PreiPad.app"
UNTRUSTED=""
[ "${1:-}" = "--network" ] && UNTRUSTED="https://self-signed.badssl.com/repository.git"
PORT=$((20000 + RANDOM % 20000))
USER_NAME=probe
TOKEN="token-$RANDOM$RANDOM"

nm "$APP_DIR/PreiPad" | grep " T _git_remote_push$" >/dev/null \
    || { echo "error: $APP_DIR has no libgit2 (run scripts/build-ipad-sim.sh)" >&2; exit 1; }

"$ROOT_DIR/scripts/launch-ipad-sim.sh" "$APP_DIR" >/dev/null
BUNDLE_ID="$(plutil -extract CFBundleIdentifier raw "$APP_DIR/Info.plist")"
xcrun simctl terminate booted "$BUNDLE_ID" >/dev/null 2>&1 || true
DATA="$(xcrun simctl get_app_container booted "$BUNDLE_ID" data)"
PROBE="$DATA/Library/Application Support/GitRemoteProbe"
rm -rf "$PROBE" && mkdir -p "$PROBE"
printf '{"user":"%s","token":"%s"}' "$USER_NAME" "$TOKEN" >"$PROBE/config.json"

WORK="$(mktemp -d /tmp/pre-git-remotes.XXXXXX)"
SRV="$WORK/srv" SCRATCH="$WORK/collaborator"
mkdir -p "$SRV"
SERVER_PID=""
start_server() {
    python3 -I "$ROOT_DIR/scripts/git-http-remote.py" "$SRV" "$PORT" "$USER_NAME" "$TOKEN" 2>>"$WORK/server.log" &
    SERVER_PID=$!
    for _ in $(seq 1 40); do curl -s -o /dev/null "http://127.0.0.1:$PORT/" && return; sleep 0.25; done
}
stop_server() { [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null && wait "$SERVER_PID" 2>/dev/null; SERVER_PID=""; }
cleanup() { stop_server || true; xcrun simctl terminate booted "$BUNDLE_ID" >/dev/null 2>&1 || true; rm -rf "$WORK"; }
trap cleanup EXIT

# The private repository, and the collaborator's clone of it.
git init -q --bare -b main "$SRV/private.git"
git -C "$SRV/private.git" config http.receivepack true
git init -q -b main "$SCRATCH"
git -C "$SCRATCH" config user.name Collaborator && git -C "$SCRATCH" config user.email collaborator@pre.invalid
printf 'shared\n' >"$SCRATCH/README.md"
git -C "$SCRATCH" add README.md && git -C "$SCRATCH" commit -q -m "Initial commit"
git -C "$SCRATCH" push -q "$SRV/private.git" main
git -C "$SCRATCH" remote add origin "$SRV/private.git" && git -C "$SCRATCH" fetch -q origin && git -C "$SCRATCH" branch -q -u origin/main
start_server

FAILED=0
check() { if [ "$2" = "$3" ]; then echo "PASS host: $1"; else echo "FAIL host: $1 (remote $2, expected $3)"; FAILED=1; fi; }
remote_main() { git -C "$SRV/private.git" rev-parse main; }

xcrun simctl launch booted "$BUNDLE_ID" -PreiPadGitRemoteProbe "http://127.0.0.1:$PORT" \
    ${UNTRUSTED:+-PreiPadGitRemoteProbeUntrusted "$UNTRUSTED"} >/dev/null
answer() {
    local step="$1"
    for _ in $(seq 1 480); do
        [ -f "$PROBE/wait-$step" ] && break
        [ -f "$PROBE/result.json" ] && return 1
        sleep 0.25
    done
    [ -f "$PROBE/wait-$step" ] || { echo "error: the probe never reached $step" >&2; return 1; }
    case "$step" in
        collaborator-commit)
            printf 'from the collaborator\n' >>"$SCRATCH/README.md"
            git -C "$SCRATCH" commit -q -am "Collaborator commit" && git -C "$SCRATCH" push -q
            git -C "$SCRATCH" rev-parse HEAD >"$PROBE/collaborator-commit" ;;
        offline) stop_server ;;
        online) start_server ;;
        verify-offline-commit) check "offline commit is on the remote" "$(remote_main)" "$(cat "$PROBE/pushed-offline-commit")" ;;
        collaborator-conflict)
            git -C "$SCRATCH" pull -q --no-rebase
            printf 'the collaborator wrote this\n' >"$SCRATCH/auth.txt"
            git -C "$SCRATCH" add auth.txt && git -C "$SCRATCH" commit -q -m "Collaborator adds auth.txt" && git -C "$SCRATCH" push -q ;;
        verify-merge) check "resolved merge is on the remote" "$(remote_main)" "$(cat "$PROBE/pushed-merge")" ;;
        drop-next-push) touch "$SRV/drop-after-push" ;;
        verify-drop)
            check "push during the disconnect reached the remote" "$(remote_main)" "$(cat "$PROBE/pushed-during-drop")"
            grep -q "dropping the reply" "$WORK/server.log" && echo "PASS host: the server dropped the push reply" \
                || { echo "FAIL host: the server never dropped a reply"; FAILED=1; } ;;
    esac
    touch "$PROBE/go-$step"
}
for step in collaborator-commit offline online verify-offline-commit collaborator-conflict verify-merge drop-next-push verify-drop; do
    answer "$step" || { FAILED=1; break; }
done
for _ in $(seq 1 240); do [ -f "$PROBE/result.json" ] && break; sleep 0.5; done
[ -f "$PROBE/result.json" ] || { echo "error: no probe result" >&2; exit 1; }

echo "== Probe in the simulator"
python3 -I -c '
import json, sys
checks = json.load(open(sys.argv[1]))
for c in checks:
    print(("PASS " if c["ok"] else "FAIL ") + c["name"] + ": " + c["detail"])
sys.exit(0 if checks and all(c["ok"] for c in checks) else 1)
' "$PROBE/result.json" || FAILED=1

echo "== Host Git ($(git --version))"
REPO="$DATA/Documents/GitRemoteProbe"
git -C "$SRV/private.git" fsck --full --strict --no-dangling && echo "remote fsck ok"
git -C "$REPO" fsck --full --strict --no-dangling && echo "iPad repository fsck ok"
git -C "$SRV/private.git" log --graph --format='%h %an: %s' main
git -C "$REPO" status --short --branch
exit "$FAILED"
