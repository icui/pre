#!/usr/bin/env bash
# SSH Git remotes in the iPad simulator against an SSH alias (PRE_LIVE_ALIAS, default nuc): runs
# the probe (-PreiPadGitSSHProbe, Sources/PreiPad/GitSSHProbe.swift), acts as the collaborator
# when it asks, and checks the host. Captures the alerts and the SSH clone form in build/screenshots.
# The simulator's key is authorized on the host with restrict,from="<this Mac>" for the run only;
# the key and the repositories are removed on exit. Build first with scripts/build-ipad-sim.sh.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
export DEVELOPER_DIR="${PRE_XCODE_DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
APP_DIR="$PWD/build/PreiPad.app"
ALIAS="${PRE_LIVE_ALIAS:-nuc}"
MARK="pre-ipad-git-ssh-$$"
BUNDLE_ID="$(plutil -extract CFBundleIdentifier raw "$APP_DIR/Info.plist")"
REMOTE=""
KEY=""
# ssh joins its arguments into one line for the host's shell, so quote each.
on() { ssh -o BatchMode=yes -o ConnectTimeout=10 -- "$ALIAS" "bash -s -- $(printf '%q ' "$@")"; }
cleanup() {
    xcrun simctl terminate booted "$BUNDLE_ID" >/dev/null 2>&1 || true
    on "$MARK" "$REMOTE" "$KEY" <<'SH' || echo "warning: couldn't clean up on the host" >&2
sed -i "/ $1\$/d" ~/.ssh/authorized_keys
[ -n "$3" ] && grep -qF "$3" ~/.ssh/authorized_keys && echo "warning: the run's key is still in authorized_keys" >&2
case "$2" in "$HOME"/pre-ipad-git-ssh-??????) rm -rf "$2";; esac
SH
    [ -n "${DATA:-}" ] && rm -rf "$DATA/Documents/GitSSHProbe" "$PROBE"
}
trap cleanup EXIT

REMOTE="$(on <<'SH'
set -e
d="$(mktemp -d ~/pre-ipad-git-ssh-XXXXXX)"; cd "$d"
git init -q --bare -b main repo.git; git init -q -b main work; cd work
git config user.name Collaborator; git config user.email collaborator@pre.invalid
echo shared >README.md; git add .; git commit -qm "Initial commit"
git remote add origin ../repo.git; git push -qu origin main
echo "$d"
SH
)"
eval "$(ssh -G -- "$ALIAS" | awk '$1=="user"{print "R_USER="$2} $1=="hostname"{print "R_HOST="$2} $1=="port"{print "R_PORT="$2}')"
scripts/launch-ipad-sim.sh "$APP_DIR" -PreiPadClone YES -PreiPadCloneURL git@github.com:owner/repository.git >/dev/null
sleep 3
scripts/capture-ipad-sim.sh build/screenshots/git-ssh-clone.png >/dev/null 2>&1
xcrun simctl terminate booted "$BUNDLE_ID" >/dev/null 2>&1 || true
DATA="$(xcrun simctl get_app_container booted "$BUNDLE_ID" data)"
PROBE="$DATA/Library/Application Support/GitSSHProbe"
rm -rf "$PROBE" && mkdir -p "$PROBE"
xcrun simctl launch booted "$BUNDLE_ID" -PreiPadGitSSHProbe "ssh://$R_USER@$R_HOST:$R_PORT$REMOTE/repo.git" \
    -PreGitAuthorName "iPad Probe" -PreGitAuthorEmail ipad@pre.invalid >/dev/null

FAILED=0
for step in authorize collaborator-commit verify-push capture-changed capture-trust; do
    for _ in $(seq 1 200); do [ -f "$PROBE/wait-$step" ] || [ -f "$PROBE/result.json" ] && break; sleep 0.2; done
    [ -f "$PROBE/wait-$step" ] || { echo "FAIL the probe never reached $step"; FAILED=1; break; }
    case "$step" in
        authorize)
            KEY="$(cut -d' ' -f2 "$PROBE/device_key.pub")"
            on "$(cat "$PROBE/device_key.pub")" "$MARK" <<<'printf "restrict,from=\"%s\" %s %s\n" "${SSH_CLIENT%% *}" "$1" "$2" >>~/.ssh/authorized_keys' ;;
        collaborator-commit) on "$REMOTE" <<<'cd "$1/work" && echo theirs >collaborator.txt && git add . && git commit -qm "Collaborator commit" && git push -q' ;;
        verify-push)
            if [ "$(on "$REMOTE" <<<'git -C "$1/repo.git" rev-parse main && git -C "$1/repo.git" fsck --strict >/dev/null')" = "$(cat "$PROBE/pushed")" ]; then
                echo "PASS host: the pushed merge is on the remote"; else echo "FAIL host: the remote has another commit"; FAILED=1; fi ;;
        capture-*) sleep 1.5; scripts/capture-ipad-sim.sh "build/screenshots/git-ssh-${step#capture-}.png" >/dev/null 2>&1 ;;
    esac
    touch "$PROBE/go-$step"
done
for _ in $(seq 1 100); do [ -f "$PROBE/result.json" ] && break; sleep 0.2; done
[ -f "$PROBE/result.json" ] || { echo "error: no probe result" >&2; exit 1; }
HOST_FP="$(on <<<'cat /etc/ssh/ssh_host_ed25519_key.pub /etc/ssh/ssh_host_ecdsa_key.pub | ssh-keygen -lf - | cut -d" " -f2')"
python3 -I - "$PROBE/result.json" "$HOST_FP" <<'PY' || FAILED=1
import json, sys
checks = json.load(open(sys.argv[1]))
for c in checks: print(("PASS " if c["ok"] else "FAIL ") + c["name"] + ": " + c["detail"])
shown = checks[0]["detail"].split()[-1]
match = shown in sys.argv[2].split()
print(("PASS" if match else "FAIL") + " the fingerprint shown is the host's own")
sys.exit(0 if match and all(c["ok"] for c in checks) else 1)
PY
exit "$FAILED"
