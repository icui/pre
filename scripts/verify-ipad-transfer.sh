#!/usr/bin/env bash
# Plan step 31: runs the embedded Git host transfer checks in the iPad simulator
# (-PreiPadHostProbe transfer) against localhost (macOS) and an SSH alias (PRE_LIVE_ALIAS,
# default nuc, Linux x86_64), then verifies the host checkouts and worktrees directly on each host
# with git log, git blame, git diff --cached and git status, and cleans them up.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export DEVELOPER_DIR="${PRE_XCODE_DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
APP_DIR="$ROOT_DIR/build/PreiPad.app"
ALIAS="${PRE_LIVE_ALIAS:-nuc}"
MARK="pre-ipad-simulator-transfer"
BUNDLE_ID="$(plutil -extract CFBundleIdentifier raw "$APP_DIR/Info.plist")"

LOCAL_KEYS="$HOME/.ssh/authorized_keys"
cleanup() {
    [ -f "$LOCAL_KEYS" ] && sed -i '' "/ $MARK\$/d" "$LOCAL_KEYS" || true
    ssh -o BatchMode=yes -- "$ALIAS" "sed -i '/ $MARK\$/d' ~/.ssh/authorized_keys" 2>/dev/null || true
    xcrun simctl terminate booted "$BUNDLE_ID" >/dev/null 2>&1 || true
}
trap cleanup EXIT

# 1. Ensure device key exists and read its public line.
"$ROOT_DIR/scripts/launch-ipad-sim.sh" "$APP_DIR" -PreiPadHostProbe key >/dev/null
DATA="$(xcrun simctl get_app_container booted "$BUNDLE_ID" data)"
PROBE="$DATA/Library/Application Support/HostProbe"
for _ in $(seq 1 40); do [ -s "$PROBE/device_key.pub" ] && break; sleep 0.5; done
[ -s "$PROBE/device_key.pub" ] || { echo "error: no device key" >&2; exit 1; }
xcrun simctl terminate booted "$BUNDLE_ID" >/dev/null 2>&1 || true
PUB="$(cat "$PROBE/device_key.pub")"

# 2. Authorize device key on localhost and ALIAS for this run only.
[ -f "$LOCAL_KEYS" ] && sed -i '' "/ $MARK\$/d" "$LOCAL_KEYS" || true
ssh -o BatchMode=yes -- "$ALIAS" "sed -i '/ $MARK\$/d' ~/.ssh/authorized_keys" 2>/dev/null || true
printf 'restrict,from="127.0.0.1,::1" %s %s\n' "$PUB" "$MARK" >>"$LOCAL_KEYS"
MAC_IP="$(ssh -o BatchMode=yes -- "$ALIAS" 'echo ${SSH_CLIENT%% *}')"
printf 'restrict,from="%s" %s %s\n' "$MAC_IP" "$PUB" "$MARK" | ssh -o BatchMode=yes -- "$ALIAS" 'cat >> ~/.ssh/authorized_keys'

# 3. Write HostProbe/config.json.
rm -f "$PROBE/transfer-result.json"
eval "$(ssh -G -- "$ALIAS" | awk '$1=="user"{print "A_USER="$2} $1=="hostname"{print "A_HOST="$2} $1=="port"{print "A_PORT="$2}')"
python3 -I - "$PROBE/config.json" "$USER" "$A_USER" "$A_HOST" "$A_PORT" "$ALIAS" <<'PY'
import json, sys
path, me, user, host, port, alias = sys.argv[1:]
json.dump({"user": me, "refusedHost": "localhost", "hosts": [
    {"name": "localhost", "user": me, "host": "localhost", "port": 22, "platform": "Darwin/arm64"},
    {"name": alias, "user": user, "host": host, "port": int(port), "platform": "Linux/x86_64"}]}, open(path, "w"))
PY

# 4. Run the transfer probe in the simulator.
xcrun simctl launch booted "$BUNDLE_ID" -PreiPadHostProbe transfer >/dev/null
for _ in $(seq 1 360); do [ -f "$PROBE/transfer-result.json" ] && break; sleep 0.5; done
[ -f "$PROBE/transfer-result.json" ] || { echo "error: no transfer-result.json after 180 s" >&2; exit 1; }

# 5. Verify results and inspect the real host checkouts & worktrees on both hosts, then clean up.
python3 -I - "$PROBE/transfer-result.json" "$ALIAS" <<'PY'
import json, os, subprocess, sys

results = json.load(open(sys.argv[1]))
alias = sys.argv[2]
if isinstance(results, dict):
    print("FAIL probe:", results.get("error", results)); sys.exit(1)

def run_host(host, cmd):
    if host == "localhost":
        return subprocess.run(["/bin/sh", "-c", cmd], capture_output=True, text=True, check=True).stdout
    return subprocess.run(["ssh", "-o", "BatchMode=yes", "--", alias, cmd], capture_output=True, text=True, check=True).stdout

ok = True
for r in results:
    host = r["host"]
    print(f"== iPad -> {host}")
    checks = [
        ("cold bytes > 0", r["coldBytes"] > 0, f"{r['coldBytes']} B"),
        ("unchanged repeat == 0", r["repeatBytes"] == 0, f"{r['repeatBytes']} B"),
        ("incremental < cold", 0 < r["incrementalBytes"] < r["coldBytes"], f"{r['incrementalBytes']} B"),
        ("corrupt refused", r["corruptRefused"], str(r["corruptRefused"])),
        ("local repo unchanged", r["localUnchanged"], str(r["localUnchanged"])),
    ]
    # Inspect the host worktrees via git on the host itself
    empty_wt = r["emptyWorktree"]
    wt = r["worktree"]
    inc_wt = r["incrementalWorktree"]
    checkout = r["checkout"]
    empty_checkout = r["emptyCheckout"]

    empty_status = run_host(host, f"git -C '{empty_wt}' status --porcelain=v1 -uall").splitlines()
    checks.append(("empty repo worktree status", set(empty_status) == {"A  x.txt", "?? y.txt"}, str(empty_status)))

    wt_status = run_host(host, f"git -C '{wt}' status --porcelain=v1 -uall").splitlines()
    expected_status = {"MM b.txt", "R  old.txt -> new.txt", " D gone.txt", " M a.txt", "?? keep.txt"}
    checks.append(("worktree status", set(wt_status) == expected_status, str(wt_status)))

    wt_staged = run_host(host, f"git -C '{wt}' diff --cached -M --name-status").splitlines()
    checks.append(("worktree staged diff", "M\tb.txt" in wt_staged and any(l.startswith("R") and "old.txt\tnew.txt" in l for l in wt_staged), str(wt_staged)))

    wt_blame = run_host(host, f"git -C '{wt}' blame --porcelain HEAD -- a.txt")
    checks.append(("worktree blame", "summary three" in wt_blame, "ok" if "summary three" in wt_blame else wt_blame[:80]))

    wt_log = run_host(host, f"git -C '{wt}' log --format=%s").strip().splitlines()
    checks.append(("worktree log", wt_log == ["three", "two", "one"], str(wt_log)))

    wt_a = run_host(host, f"cat '{wt}/a.txt'")
    checks.append(("worktree draft a.txt", wt_a == "a-draft\n", repr(wt_a)))

    wt_link = run_host(host, f"readlink '{wt}/link-out'").strip()
    checks.append(("external symlink preserved as link", wt_link == "../outside.txt", wt_link))

    absent = run_host(host, f"for p in skip.txt build .pre gone.txt old.txt; do [ -e '{wt}/'\"$p\" ] && echo \"$p\"; done || true").strip()
    checks.append(("exclusions absent", absent == "", absent or "none"))

    heads = run_host(host, f"git -C '{checkout}' for-each-ref --format='%(refname)' refs/heads").strip().splitlines()
    checks.append(("no private refs in refs/heads", heads == ["refs/heads/main"], str(heads)))

    inc_b = run_host(host, f"cat '{inc_wt}/b.txt'")
    checks.append(("incremental worktree b.txt", inc_b == "b4\n", repr(inc_b)))

    for name, passed, detail in checks:
        ok &= passed
        print(("PASS " if passed else "FAIL ") + f"{host} · {name}: {detail}")

    # Clean up the disposable test checkouts and registry entries on the host
    cleanup_cmd = f"""
python3 - <<'CLEAN'
import json, os, shutil
paths = [{checkout!r}, {empty_checkout!r}]
for p in paths:
    shutil.rmtree(p, ignore_errors=True)
    shutil.rmtree(p + '-worktrees', ignore_errors=True)
reg = os.path.expanduser('~/.pre/workspaces.json')
if os.path.exists(reg):
    data = json.load(open(reg))
    data['projects'] = [e for e in data.get('projects', []) if e.get('path') not in paths]
    with open(reg, 'w') as f:
        json.dump(data, f, indent=2, sort_keys=True)
CLEAN
"""
    run_host(host, cleanup_cmd)

sys.exit(0 if ok else 1)
PY
