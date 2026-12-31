# Sourced by verify-ipad-build.sh and verify-ipad-worktrees.sh: authorizes the simulator's key on an SSH alias (PRE_LIVE_ALIAS,
# default nuc) for this run, starts the sample project clean with -PreiPadBuildProbe, and puts everything back on exit.
# Set MARK (the key's comment) first.
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export DEVELOPER_DIR="${PRE_XCODE_DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
APP_DIR="$ROOT_DIR/build/PreiPad.app"
ALIAS="${PRE_LIVE_ALIAS:-nuc}"
ID="$(plutil -extract CFBundleIdentifier raw "$APP_DIR/Info.plist")"
on() { ssh -o BatchMode=yes -- "$ALIAS" "$@"; }
PROJECT_ID=""
APPSUP=""
BACKUP_DIR=""
STATE_FILES=(execution-hosts.json known_hosts trusted-tasks.json HostTasks.json HostTerminals.json HostWorkspaces.json)

cleanup() {
    xcrun simctl terminate booted "$ID" >/dev/null 2>&1 || true
    if [ -n "$BACKUP_DIR" ] && [ -n "$APPSUP" ]; then
        for f in "${STATE_FILES[@]}"; do
            if [ -f "$BACKUP_DIR/$f" ]; then cp -p "$BACKUP_DIR/$f" "$APPSUP/$f"; else rm -f "$APPSUP/$f"; fi
        done
        rm -rf "$BACKUP_DIR"
    fi
    on "sed -i.pre-bak '/ $MARK\$/d' ~/.ssh/authorized_keys && rm -f ~/.ssh/authorized_keys.pre-bak" || true
    # ~/pre-ipad-probe is these checks' own folder, named by the probe's `accept`.
    if [ -n "$PROJECT_ID" ]; then
        on "rm -rf ~/pre-ipad-probe ~/.pre/projects/$(tr A-Z a-z <<<"$PROJECT_ID")" || true
    fi
}
trap cleanup EXIT

"$ROOT_DIR/scripts/launch-ipad-sim.sh" "$APP_DIR" -PreiPadHostProbe key >/dev/null
DATA="$(xcrun simctl get_app_container booted "$ID" data)"
APPSUP="$DATA/Library/Application Support"
PROBE="$APPSUP/HostProbe"
SAMPLE="$DATA/Documents/Sample"
for _ in $(seq 40); do [ -s "$PROBE/device_key.pub" ] && break; sleep 0.5; done
xcrun simctl terminate booted "$ID" >/dev/null 2>&1 || true

# Keep the simulator's own hosts, approvals and run records.
BACKUP_DIR="$(mktemp -d)"
for f in "${STATE_FILES[@]}"; do
    if [ -f "$APPSUP/$f" ]; then cp -p "$APPSUP/$f" "$BACKUP_DIR/$f"; fi
done

IP="$(on 'echo ${SSH_CLIENT%% *}')"
printf 'restrict,from="%s" %s %s\n' "$IP" "$(cat "$PROBE/device_key.pub")" "$MARK" | on 'cat >> ~/.ssh/authorized_keys'
eval "$(ssh -G -- "$ALIAS" | awk '$1=="user"{print "U="$2} $1=="hostname"{print "H="$2} $1=="port"{print "P="$2}')"

launch() {
    rm -f "$PROBE/build.json"
    xcrun simctl launch booted "$ID" -PreiPadFixture sample -PreiPadBuildProbe YES -PreAgentFixturesOnly YES \
        -PreGitAuthorName Probe -PreGitAuthorEmail probe@pre.local >/dev/null
}
# The probe takes one command at a time.
tell() {
    for _ in $(seq 40); do [ -e "$PROBE/build-command.txt" ] || break; sleep 0.25; done
    # In one step, or the probe could read it half written.
    printf '%s' "$1" > "$PROBE/build-command.new"; mv "$PROBE/build-command.new" "$PROBE/build-command.txt"
}
# until_ <what> <python expression over s (status), r (runs by entry) and w (worktrees by branch)>
until_() {
    for _ in $(seq 80); do
        if python3 -I - "$PROBE/build.json" "$2" 2>/dev/null <<'PY'
import json, sys
s = json.load(open(sys.argv[1]))
r = {x['entry']: x for x in s.get('runs', [])}
w = {x['branch']: x for x in s.get('worktrees', [])}
sys.exit(0 if eval(sys.argv[2]) else 1)
PY
        then echo "PASS $1"; return; fi
        sleep 0.5
    done
    echo "FAIL $1"; cat "$PROBE/build.json" 2>/dev/null || true; exit 1
}
value() { python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1])); r={x["entry"]: x for x in s["runs"]}; print(eval(sys.argv[2]))' "$PROBE/build.json" "$1"; }
check() { if on "$2"; then echo "PASS $1"; else echo "FAIL $1"; exit 1; fi; }
here() { if eval "$2"; then echo "PASS $1"; else echo "FAIL $1"; exit 1; fi; }
SGIT() { git -C "$SAMPLE" -c user.name=Probe -c user.email=probe@pre.local -c commit.gpgsign=false "$@"; }
# Commits in a host worktree without Pre, as a terminal there would.
HGIT() { on "git -C '$1' -c user.name=h -c user.email=h@h $2"; }
shot() { "$ROOT_DIR/scripts/capture-ipad-sim.sh" "$ROOT_DIR/build/screenshots/$1.png" >/dev/null 2>&1 || true; }

rm -rf "$SAMPLE" "$APPSUP/HostWorkspaces.json" "$APPSUP/HostTasks.json" "$APPSUP/HostTerminals.json" "$PROBE/build-command.txt" "$PROBE/build.json"
launch; sleep 2
tell "setup $H $U $P"
until_ "setup made a repository and tasks" "s.get('gitHead') is not None"
# Approves the first run, which makes the project on the host.
accept_project() {
    tell "accept"
    until_ "the host project is approved" "s.get('hostProjectID') is not None"
    PROJECT_ID="$(value 's["hostProjectID"]')"
}
TREES="$(on 'echo ~')/pre-ipad-probe/Sample"
