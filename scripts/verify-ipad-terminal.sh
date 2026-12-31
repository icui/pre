#!/usr/bin/env bash
# Host terminals from the iPad simulator (-PreiPadTerminalProbe) on an SSH alias (PRE_LIVE_ALIAS,
# default nuc): opens a shell in the sample project's branch, puts the app in the background with a job
# running, brings it back, relaunches it, checks that Close asks about a running job in a hidden
# terminal, exits the shell, then checks × and − on a terminal's pane. Authorizes the simulator's key for
# this run only and removes the project it sent. Screenshots go to build/screenshots.
# PRE_TERMINAL_PART=panes checks only the × and − part.
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export DEVELOPER_DIR="${PRE_XCODE_DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
APP_DIR="$ROOT_DIR/build/PreiPad.app"
ALIAS="${PRE_LIVE_ALIAS:-nuc}"
MARK="pre-ipad-simulator-terminal"
ID="$(plutil -extract CFBundleIdentifier raw "$APP_DIR/Info.plist")"
SHOTS="$ROOT_DIR/build/screenshots"; mkdir -p "$SHOTS"
on() { ssh -o BatchMode=yes -- "$ALIAS" "$@"; }
SENT=""
cleanup() {
    xcrun simctl terminate booted "$ID" >/dev/null 2>&1 || true
    if [ -n "$SAVED" ]; then
        rm -f "$TERMINALS"; [ ! -f "$SAVED/HostTerminals.json" ] || mv "$SAVED/HostTerminals.json" "$TERMINALS"; rm -rf "$SAVED"
    fi
    on "sed -i.pre-bak '/ $MARK\$/d' ~/.ssh/authorized_keys && rm -f ~/.ssh/authorized_keys.pre-bak" || true
    # ~/pre-ipad-probe is this check's own folder, named by the probe's `send`.
    [ -n "$SENT" ] && on "p=\$(sed -n 's/^gitdir: //p' '$SENT/.git'); case \"\$p\" in */.pre/projects/*/repository/.git/worktrees/*) rm -rf \"\${p%/repository/.git/worktrees/*}\";; esac; rm -rf ~/pre-ipad-probe " || true
}
TERMINALS=""; SAVED=""
trap cleanup EXIT

"$ROOT_DIR/scripts/launch-ipad-sim.sh" "$APP_DIR" -PreiPadHostProbe key >/dev/null
PROBE="$(xcrun simctl get_app_container booted "$ID" data)/Library/Application Support/HostProbe"
for _ in $(seq 40); do [ -s "$PROBE/device_key.pub" ] && break; sleep 0.5; done
xcrun simctl terminate booted "$ID" >/dev/null 2>&1 || true
IP="$(on 'echo ${SSH_CLIENT%% *}')"
printf 'restrict,from="%s" %s %s\n' "$IP" "$(cat "$PROBE/device_key.pub")" "$MARK" | on 'cat >> ~/.ssh/authorized_keys'
eval "$(ssh -G -- "$ALIAS" | awk '$1=="user"{print "U="$2} $1=="hostname"{print "H="$2} $1=="port"{print "P="$2}')"

launch() { rm -f "$PROBE/terminal.json"; xcrun simctl launch booted "$ID" -PreiPadFixture sample -PreiPadTerminalProbe YES >/dev/null; }
tell() { printf '%s' "$1" > "$PROBE/terminal-command.txt"; }
# until <what> <python expression over s (status) and t (first terminal or {})>
until_() {
    for _ in $(seq 60); do
        if python3 -I - "$PROBE/terminal.json" "$2" 2>/dev/null <<'PY'
import json, sys
s = json.load(open(sys.argv[1])); t = (s['terminals'] or [{}])[0]
sys.exit(0 if eval(sys.argv[2]) else 1)
PY
        then echo "PASS $1"; return; fi
        sleep 0.5
    done
    echo "FAIL $1"; cat "$PROBE/terminal.json"; exit 1
}
NAME="$(on hostname)"
rm -f "$PROBE/terminal-command.txt"
# A fresh sample, without history from other checks.
rm -rf "$PROBE/../../../Documents/Sample"
# The simulator's own terminals come back on exit.
TERMINALS="$PROBE/../HostTerminals.json"; SAVED="$(mktemp -d)"
if [ -f "$TERMINALS" ]; then mv "$TERMINALS" "$SAVED/"; fi
launch; sleep 2
tell "send $H $U $P"
until_ "attached to a shell in the branch’s worktree" "t.get('state') == 'attached'"
SENT="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["terminals"][0]["directory"])' "$PROBE/terminal.json")"
if [ "${PRE_TERMINAL_PART:-all}" = all ]; then
tell 'type echo on=$(hostname) at=$PWD; stty size; ls'
until_ "hostname and files" "'on=$NAME at=' in t['text'] and 'README.md' in t['text']"
tell 'type for i in $(seq 40); do echo "c$i."; sleep 0.5; done'
until_ "foreground job" "'c4.' in t['text']"
xcrun simctl launch booted com.apple.Preferences >/dev/null; sleep 6
xcrun simctl launch booted "$ID" >/dev/null
until_ "output from the background arrived, once" "'c17.' in t['text'] and all(t['text'].count('c%d.\n' % i) == 1 for i in range(1, 17))"
xcrun simctl io booted screenshot "$SHOTS/ipad-terminal.png" >/dev/null 2>&1
xcrun simctl terminate booted "$ID"; launch
until_ "relaunch restored the pane and reattached" "t.get('state') == 'attached' and 'c17.' in t['text']"
tell 'interrupt'; until_ "interrupt" "t.get('foreground') is None"
# Hidden and relaunched, it isn't attached, so Close learns what's running only by attaching.
tell 'type sleep 300'; until_ "second job" "t.get('foreground') == 'sleep'"
tell 'hide'; sleep 2; xcrun simctl terminate booted "$ID"; launch
until_ "relaunch left the hidden terminal detached" "s['listed'] == 1 and all(x['state'] == 'detached' for x in s['terminals'])"
tell 'close'; until_ "close asked before ending the job" "'sleep' in (s.get('alert') or '') and t.get('foreground') == 'sleep' and s['listed'] == 1"
xcrun simctl io booted screenshot "$SHOTS/ipad-terminal-close.png" >/dev/null 2>&1
tell 'interrupt'; until_ "interrupt again" "t.get('foreground') is None"
tell 'type echo edit >> README.md; exit'
until_ "exit removed it" "s['listed'] == 0"
on "tail -1 '$SENT/README.md'" | grep -qx edit && echo "PASS edit kept on $NAME"
else
tell 'type exit'; until_ "exit removed it" "s['listed'] == 0"
fi
tell 'new'; until_ "second shell" "t.get('state') == 'attached' and s.get('shown')"
tell 'type sleep 300'; until_ "its job" "t.get('foreground') == 'sleep'"
tell 'minimize'; until_ "minimizing kept it running" "s.get('shown') is None and s['listed'] == 1 and t.get('foreground') == 'sleep' and not s['closing']"
tell 'show'; until_ "shown again" "s.get('shown')"
tell 'closePane'; until_ "closing the pane asked" "len(s['closing']) == 1 and s['listed'] == 1"
sleep 1; xcrun simctl io booted screenshot "$SHOTS/ipad-terminal-close-pane.png" >/dev/null 2>&1
tell 'keepPanes'; until_ "Cancel kept it" "not s['closing'] and s.get('shown') and t.get('foreground') == 'sleep'"
tell 'closePane'; until_ "asked again" "s['closing']"
tell 'endPanes'; until_ "confirming ended it, transcript restorable" "s['listed'] == 0 and s.get('shown') is None and s.get('restores')"
tell 'new'; until_ "third shell" "t.get('state') == 'attached' and s.get('shown')"
tell 'closePane'; until_ "an idle one closed without asking" "s['listed'] == 0 and not s['closing'] and s.get('restores')"
tell 'new'; until_ "fourth shell" "t.get('state') == 'attached' and s.get('shown')"
tell 'split'; until_ "beside another pane" "s['slots'] >= 2"
N="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["slots"])' "$PROBE/terminal.json")"
tell 'closeSplit'; until_ "Close Split ended it and removed its slot" "s['listed'] == 0 and s['slots'] == $N - 1"
tell 'options'; sleep 4; xcrun simctl io booted screenshot "$SHOTS/ipad-terminal-options.png" >/dev/null 2>&1
