#!/usr/bin/env bash
# Prototype check of embedded Git over the embedded SSH client (Sources/PreGit/EmbeddedGitSSH.swift),
# on this Mac against an SSH alias (PRE_LIVE_ALIAS, default nuc): a large clone and push compared
# with Git's own, cancelling, a dropped and a stalled connection, and refusals.
#   scripts/verify-git-ssh.sh [folder on the host that holds large.git]
# Without a folder it clones git/git (about 330 MB) there first. A key made for the run is
# authorized on the host with restrict,from="<this Mac>"; the key and what the script made on
# the host are removed when it exits (a folder you name is kept, without the script's additions).
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
ALIAS="${PRE_LIVE_ALIAS:-nuc}"
MARK="pre-git-ssh-probe-$$"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/pre-git-ssh.XXXXXX")"
REMOTE="${1:-}"
OWNED=""
KEY=""
# ssh joins its arguments into one line for the host's shell, so quote each.
on() { ssh -o BatchMode=yes -o ConnectTimeout=10 -- "$ALIAS" "bash -s -- $(printf '%q ' "$@")"; }
cleanup() {
    on "$MARK" "$REMOTE" "$OWNED" "$KEY" <<'SH' || echo "warning: couldn't clean up on the host" >&2
sed -i "/ $1\$/d" ~/.ssh/authorized_keys
[ -n "$4" ] && grep -qF "$4" ~/.ssh/authorized_keys && echo "warning: the run's key is still in authorized_keys" >&2
[ -n "$2" ] && rm -rf "$2/push.git" "$2/baseline.git" "$2/it's odd.git" "$2/drop.git" "$2/stall.git" "$2/cancel.git"
[ -n "$3" ] && rm -rf "$3"
exit 0
SH
    rm -rf "$WORK"
}
trap cleanup EXIT

scripts/build-libgit2.sh >/dev/null
PRE_EMBEDDED_GIT=1 swift build -c release --build-path .build/embedded-git --product PreGitSSHProbe 2>&1 | grep -E "error:|Build complete"
PROBE=.build/embedded-git/release/PreGitSSHProbe

if [ -z "$REMOTE" ]; then
    REMOTE="$(on <<<'mktemp -d ~/pre-git-ssh-probe-XXXXXX')"
    OWNED="$REMOTE"
    on "$REMOTE" <<<'git clone -q --bare https://github.com/git/git "$1/large.git"'
fi
PUB="$("$PROBE" key "$WORK/key")"
KEY="${PUB#* }"
"$PROBE" key "$WORK/stranger" >/dev/null
on "$REMOTE" "$PUB" "$MARK" >"$WORK/host-keys" <<'SH'
set -e
printf 'restrict,from="%s" %s %s\n' "${SSH_CLIENT%% *}" "$2" "$3" >>~/.ssh/authorized_keys
cd "$1"
git clone -q --bare large.git push.git
git clone -q --bare large.git baseline.git
git init -q --bare "it's odd.git"
ln -s large.git drop.git; ln -s large.git stall.git; ln -s large.git cancel.git
cat /etc/ssh/ssh_host_ed25519_key.pub /etc/ssh/ssh_host_ecdsa_key.pub
SH
eval "$(ssh -G -- "$ALIAS" | awk '$1=="user"{print "R_USER="$2} $1=="hostname"{print "R_HOST="$2} $1=="port"{print "R_PORT="$2}')"
NAME="$R_HOST"; [ "$R_PORT" = 22 ] || NAME="[$R_HOST]:$R_PORT"
awk -v name="$NAME" '{print name, $1, $2}' "$WORK/host-keys" >"$WORK/known"
: >"$WORK/unknown"
BASE="ssh://$R_USER@$R_HOST:$R_PORT$REMOTE"

FAILED=0
check() { if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1: got '$2', expected '$3'"; FAILED=1; fi; }
seconds() { python3 -I -c 'import time; print(time.time())'; }
probe() { "$PROBE" "$1" "$WORK/key" "$WORK/known" "${@:2}" 2>&1 || true; }

echo "== Large clone (one at a time, for timing)"
T="$(seconds)"
GIT_CONFIG_GLOBAL=/dev/null git clone -q "$ALIAS:$REMOTE/large.git" "$WORK/host"
echo "git clone: $(python3 -I -c 'import sys,time; print(round(time.time()-float(sys.argv[1]),2))' "$T") seconds"
probe clone "$BASE/large.git" "$WORK/clone"
check "same HEAD" "$(git -C "$WORK/clone" rev-parse HEAD)" "$(git -C "$WORK/host" rev-parse HEAD)"
check "clean checkout" "$(git -C "$WORK/clone" status --porcelain | head -3)" "$(git -C "$WORK/host" status --porcelain | head -3)"
check "objects connected" "$(git -C "$WORK/clone" fsck --connectivity-only >/dev/null 2>&1 && echo ok || echo broken)" ok

echo "== Large push (100 MB that doesn't compress)"
git -C "$WORK/clone" remote set-url origin "$BASE/push.git"
head -c 104857600 /dev/urandom >"$WORK/clone/blob"
git -C "$WORK/clone" add blob
git -C "$WORK/clone" -c user.name=Probe -c user.email=probe@example.invalid commit -qm "Large commit"
T="$(seconds)"
git -C "$WORK/clone" push -q "$ALIAS:$REMOTE/baseline.git" HEAD
echo "git push: $(python3 -I -c 'import sys,time; print(round(time.time()-float(sys.argv[1]),2))' "$T") seconds"
probe push - "$WORK/clone"
check "host has the commit" "$(on "$REMOTE" <<<'git -C "$1/push.git" rev-parse HEAD')" "$(git -C "$WORK/clone" rev-parse HEAD)"

echo "== Interruptions and refusals (together)"
# Signals the sshd process serving the named repository's transfer, once it runs.
signal() {
    on "$REMOTE/$1" "$2" <<'SH'
for _ in $(seq 1 100); do
    pid="$(pgrep -f "^git-upload-pack $1|^/usr/bin/git-upload-pack $1|^git upload-pack $1" | head -1)"
    [ -n "$pid" ] && break; sleep 0.05
done
[ -n "$pid" ] || { echo "no transfer found"; exit 0; }
sleep 5
while [ "$pid" -gt 1 ]; do
    case "$(ps -o comm= -p "$pid")" in sshd*) kill "-$2" "$pid"; echo "$2 sent to sshd"; [ "$2" = STOP ] && { sleep 15; kill -KILL "$pid"; }; exit 0;; esac
    pid="$(ps -o ppid= -p "$pid" | tr -d ' ')"
done
SH
}
probe clone "$BASE/cancel.git" "$WORK/cancel" --cancel 5 >"$WORK/out.cancel" &
probe clone "$BASE/drop.git" "$WORK/drop" >"$WORK/out.drop" &
probe clone "$BASE/stall.git" "$WORK/stall" --timeout 5 >"$WORK/out.stall" &
signal drop.git KILL >"$WORK/sig.drop" &
signal stall.git STOP >"$WORK/sig.stall" &
probe paced "$R_USER@$R_HOST:$R_PORT" 60 >"$WORK/out.paced" &
probe refs "$BASE/missing.git" - >"$WORK/out.missing" &
probe refs "$BASE/it's%20odd.git" - >"$WORK/out.odd" &
"$PROBE" refs "$WORK/key" "$WORK/unknown" "$BASE/large.git" - >"$WORK/out.unknown" 2>&1 &
"$PROBE" refs "$WORK/stranger" "$WORK/known" "$BASE/large.git" - >"$WORK/out.stranger" 2>&1 &
wait
for name in paced cancel drop stall missing odd unknown stranger; do echo "$name: $(cat "$WORK/out.$name") $(cat "$WORK/sig.$name" 2>/dev/null || true)"; done
expect() { check "$1" "$(grep -qE "$2" "$WORK/out.$1" && echo yes || echo no)" yes; }
expect cancel 'cancelled'
expect drop 'clone: .*(closed|reset)'
expect stall 'stopped responding'
expect missing 'does not appear to be a git repository'
expect odd '0 refs'
expect unknown "key isn't known yet"
expect stranger 'refused the SSH key'
expect paced 'complete, '
for name in cancel drop stall; do check "$name was mid-transfer" "$(grep -q 'received 0 MB' "$WORK/out.$name" && echo no || echo yes)" yes; done
for name in cancel drop stall; do check "$name leaves nothing behind" "$([ -e "$WORK/$name" ] && echo left || echo none)" none; done
exit "$FAILED"
