#!/usr/bin/env bash
# Plan step 23: runs the embedded SSH checks in the iPad simulator (-PreiPadHostProbe) against
# localhost and an SSH alias (PRE_LIVE_ALIAS, default nuc, a Linux x86_64 host), then compares the
# observed error kinds with recovery.json (recorded from OpenSSH) and the offered host keys with
# each host's /etc/ssh key. Build first with scripts/build-ipad-sim.sh.
#
# The simulator's device key (made in its Keychain) is added to ~/.ssh/authorized_keys on this Mac
# and on the alias's host for the run only, marked pre-ipad-simulator and limited with
# restrict,from="<this Mac>", and removed again when the script exits. Needs Remote Login on this
# Mac. Stops every pre-server of the account on both hosts.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export DEVELOPER_DIR="${PRE_XCODE_DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
APP_DIR="$ROOT_DIR/build/PreiPad.app"
ALIAS="${PRE_LIVE_ALIAS:-nuc}"
MARK="pre-ipad-simulator"
BUNDLE_ID="$(plutil -extract CFBundleIdentifier raw "$APP_DIR/Info.plist")"

# This Mac's sshd: the account's own authorized_keys.
LOCAL_KEYS="$HOME/.ssh/authorized_keys"
remove_keys() {
    [ -f "$LOCAL_KEYS" ] && sed -i '' "/ $MARK\$/d" "$LOCAL_KEYS" || true
    ssh -o BatchMode=yes -- "$ALIAS" "sed -i '/ $MARK\$/d' ~/.ssh/authorized_keys" 2>/dev/null || true
    xcrun simctl terminate booted "$BUNDLE_ID" >/dev/null 2>&1 || true
}
trap remove_keys EXIT

# 1. The device key: install, launch once to make it, read the public half.
"$ROOT_DIR/scripts/launch-ipad-sim.sh" "$APP_DIR" -PreiPadHostProbe key >/dev/null
DATA="$(xcrun simctl get_app_container booted "$BUNDLE_ID" data)"
PROBE="$DATA/Library/Application Support/HostProbe"
for _ in $(seq 1 40); do [ -s "$PROBE/device_key.pub" ] && break; sleep 0.5; done
[ -s "$PROBE/device_key.pub" ] || { echo "error: the app wrote no device key" >&2; exit 1; }
xcrun simctl terminate booted "$BUNDLE_ID" >/dev/null 2>&1 || true
PUB="$(cat "$PROBE/device_key.pub")"
echo "Device key: $(printf '%s\n' "$PUB" | ssh-keygen -lf - | awk '{print $2}')"

# 2. Authorize it on both hosts for this run.
remove_keys
printf 'restrict,from="127.0.0.1,::1" %s %s\n' "$PUB" "$MARK" >>"$LOCAL_KEYS"
MAC_IP="$(ssh -o BatchMode=yes -- "$ALIAS" 'echo ${SSH_CLIENT%% *}')"
printf 'restrict,from="%s" %s %s\n' "$MAC_IP" "$PUB" "$MARK" | ssh -o BatchMode=yes -- "$ALIAS" 'cat >> ~/.ssh/authorized_keys'
echo "Authorized on localhost and $ALIAS (from $MAC_IP)"

# 3. A second build of the bundled servers with other digests, for sharing and upgrading.
rm -rf "$PROBE/variant" "$PROBE/scratch" "$PROBE/result.json"
mkdir -p "$PROBE/variant"
cp "$APP_DIR/Server/"pre-server-* "$PROBE/variant/"
codesign --force --sign - --identifier dev.ccui.pre.server.variant "$PROBE/variant/pre-server-Darwin-arm64" 2>/dev/null
printf '\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0' >>"$PROBE/variant/pre-server-Linux-x86_64"
python3 -I - "$APP_DIR/Server/manifest.json" "$PROBE/variant" <<'PY'
import hashlib, json, os, sys
manifest = json.load(open(sys.argv[1]))
for artifact in manifest["artifacts"]:
    data = open(os.path.join(sys.argv[2], artifact["file"]), "rb").read()
    artifact["sha256"] = hashlib.sha256(data).hexdigest()
    artifact["size"] = len(data)
    artifact["release"] = manifest["version"] + "-" + artifact["sha256"][:12]
json.dump(manifest, open(os.path.join(sys.argv[2], "manifest.json"), "w"))
PY

# 4. The hosts to check.
eval "$(ssh -G -- "$ALIAS" | awk '$1=="user"{print "A_USER="$2} $1=="hostname"{print "A_HOST="$2} $1=="port"{print "A_PORT="$2}')"
python3 -I - "$PROBE/config.json" "$USER" "$A_USER" "$A_HOST" "$A_PORT" "$ALIAS" <<'PY'
import json, sys
path, me, user, host, port, alias = sys.argv[1:]
json.dump({"user": me, "refusedHost": "localhost", "hosts": [
    {"name": "localhost", "user": me, "host": "localhost", "port": 22, "platform": "Darwin/arm64"},
    {"name": alias, "user": user, "host": host, "port": int(port), "platform": "Linux/x86_64"}]}, open(path, "w"))
PY

# 5. Run the checks in the simulator.
xcrun simctl launch booted "$BUNDLE_ID" -PreiPadHostProbe run >/dev/null
for _ in $(seq 1 600); do [ -f "$PROBE/result.json" ] && break; sleep 0.5; done
[ -f "$PROBE/result.json" ] || { echo "error: no probe result after 300 s" >&2; exit 1; }

# 6. Each host's own ED25519 key, to compare with what the simulator was offered.
LOCAL_FP="$(ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub | awk '{print $2}')"
ALIAS_FP="$(ssh -o BatchMode=yes -- "$ALIAS" 'ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub' | awk '{print $2}')"

python3 -I - "$PROBE/result.json" "$ROOT_DIR/Tests/EditorCoreTests/Fixtures/ServerBootstrap/recovery.json" \
    "localhost=$LOCAL_FP" "$ALIAS=$ALIAS_FP" <<'PY'
import json, sys
reports = json.load(open(sys.argv[1]))
if isinstance(reports, dict):
    print("FAIL probe: " + reports.get("error", "?")); sys.exit(1)
fixtures = json.load(open(sys.argv[2]))
expected = {s["name"]: (s["expect"] or "ready") for s in fixtures["ssh"] + fixtures["activation"]}
prints = dict(arg.split("=", 1) for arg in sys.argv[3:])
ok = True
print("== Checks in the simulator")
for report in reports:
    for check in report["checks"]:
        ok &= check["ok"]
        print(("PASS " if check["ok"] else "FAIL ") + report["host"] + " · " + check["name"] + ": " + check["detail"])
print("== Offered host keys vs /etc/ssh")
for report in reports:
    if report["host"] in prints:
        match = any(f.endswith(prints[report["host"]]) for f in report["offeredFingerprints"])
        ok &= match
        print(("PASS " if match else "FAIL ") + report["host"] + ": offered " + ", ".join(report["offeredFingerprints"]) + "; host " + prints[report["host"]])
print("== Error kinds: embedded SSH in the simulator vs OpenSSH (recovery.json)")
for report in reports:
    for name, observed in sorted(report["scenarios"].items()):
        same = expected.get(name) == observed
        ok &= same
        print(("PASS " if same else "FAIL ") + f"{report['host']} · {name}: embedded {observed}, OpenSSH {expected.get(name, '?')}")
print("== Capabilities")
for report in reports:
    if report.get("platform"):
        print(f"{report['host']}: {report['platform']} · {report['version']} ({report['release']}) · capabilities {report['capabilities']}")
sys.exit(0 if ok else 1)
PY
