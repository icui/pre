#!/usr/bin/env bash
# Step 32 end-to-end iPad simulator remote build check (-PreiPadBuildProbe) on an SSH alias
# (PRE_LIVE_ALIAS, default nuc): starts a build, disconnects (terminates app) while running, edits
# locally while offline, relaunches and retrieves the same run, verifies stale diagnostic warning
# (never silently jumps), verifies unchanged local Git HEAD, reruns in the same synced folder, checks
# host edits, conflicts, retrieval, New Worktree, Host Folder, held files and secrets in history (step 50), verifies Stop on a slow task, and verifies hostless local editing/Git.
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export DEVELOPER_DIR="${PRE_XCODE_DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
APP_DIR="$ROOT_DIR/build/PreiPad.app"
ALIAS="${PRE_LIVE_ALIAS:-nuc}"
MARK="pre-ipad-simulator-build"
ID="$(plutil -extract CFBundleIdentifier raw "$APP_DIR/Info.plist")"
on() { ssh -o BatchMode=yes -- "$ALIAS" "$@"; }
SENT=""
OWN=""
PROJECT_ID=""
APPSUP=""
BACKUP_DIR=""
STATE_FILES=(execution-hosts.json known_hosts trusted-tasks.json HostTasks.json HostProjects.json HostSync.json RunDestinations.json)

cleanup() {
    xcrun simctl terminate booted "$ID" >/dev/null 2>&1 || true
    if [ -n "$BACKUP_DIR" ] && [ -n "$APPSUP" ]; then
        for f in "${STATE_FILES[@]}"; do
            if [ -f "$BACKUP_DIR/$f" ]; then
                cp -p "$BACKUP_DIR/$f" "$APPSUP/$f"
            else
                rm -f "$APPSUP/$f"
            fi
        done
        rm -rf "$BACKUP_DIR"
    fi
    on "sed -i.pre-bak '/ $MARK\$/d' ~/.ssh/authorized_keys && rm -f ~/.ssh/authorized_keys.pre-bak" || true
    [ -z "$OWN" ] || on "rm -rf '${OWN%/app}'" || true
    if [ -n "$SENT" ] || [ -n "$PROJECT_ID" ]; then
        on "python3 - '$SENT' '$PROJECT_ID'" <<'PY' || true
import json, os, shutil, sys
sent, ws_id = sys.argv[1], sys.argv[2].lower()
reg = os.path.expanduser('~/.pre/workspaces.json')
paths = set()
if sent:
    paths.add(sent)
if os.path.exists(reg):
    data = json.load(open(reg))
    kept = []
    for e in data.get('projects', []):
        p = e.get('path', '')
        w = (e.get('workspace') or '').lower()
        if (sent and p == sent) or (ws_id and w == ws_id):
            if p:
                paths.add(p)
        else:
            kept.append(e)
    data['projects'] = kept
    json.dump(data, open(reg, 'w'), indent=2, sort_keys=True)
    os.chmod(reg, 0o600)
for path in paths:
    if '/Pre Workspaces/' in path:
        shutil.rmtree(path, ignore_errors=True)
        shutil.rmtree(path + '-worktrees', ignore_errors=True)
PY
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

# Preserve existing simulator hosts, approvals and run records so verification never clobbers them.
BACKUP_DIR="$(mktemp -d)"
for f in "${STATE_FILES[@]}"; do
    [ -f "$APPSUP/$f" ] && cp -p "$APPSUP/$f" "$BACKUP_DIR/$f"
done

IP="$(on 'echo ${SSH_CLIENT%% *}')"
printf 'restrict,from="%s" %s %s\n' "$IP" "$(cat "$PROBE/device_key.pub")" "$MARK" | on 'cat >> ~/.ssh/authorized_keys'
eval "$(ssh -G -- "$ALIAS" | awk '$1=="user"{print "U="$2} $1=="hostname"{print "H="$2} $1=="port"{print "P="$2}')"

# Start clean in Sample so git state is deterministic.
rm -rf "$SAMPLE" "$APPSUP/HostTasks.json" "$PROBE/build-command.txt" "$PROBE/build.json"
launch() { rm -f "$PROBE/build.json"; xcrun simctl launch booted "$ID" -PreiPadFixture sample -PreiPadBuildProbe YES >/dev/null; }
tell() { printf '%s' "$1" > "$PROBE/build-command.txt"; }
until_() {
    for _ in $(seq 80); do
        if python3 -I - "$PROBE/build.json" "$2" 2>/dev/null <<'PY'
import json, sys
s = json.load(open(sys.argv[1]))
r = {x['entry']: x for x in s.get('runs', [])}
sys.exit(0 if eval(sys.argv[2]) else 1)
PY
        then echo "PASS $1"; return; fi
        sleep 0.5
    done
    echo "FAIL $1"; cat "$PROBE/build.json" 2>/dev/null || true; exit 1
}

launch; sleep 2
tell "setup $H $U $P"
until_ "setup initialized Git and tasks" "s.get('gitHead') is not None and s.get('hostProjectID') is not None"
HEAD_BEFORE="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["gitHead"])' "$PROBE/build.json")"
PROJECT_ID="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["hostProjectID"])' "$PROBE/build.json")"

# 1. Start Check task -> trust prompt -> approve -> running on host.
tell "run Check"
until_ "first run asks for trust approval" "s.get('prompt') == 'approve:Check'"
tell "approve"
until_ "first sync to the host asks" "(s.get('review') or '').startswith('approve:')"
tell "accept"
until_ "Check build started on host" "'task:Check' in r and 'BUILD_START' in r['task:Check']['output']"
RUN1_ID="$(python3 -I -c 'import json,sys; print([x for x in json.load(open(sys.argv[1]))["runs"] if x["entry"]=="task:Check"][0]["runID"])' "$PROBE/build.json")"
SENT="$(python3 -I -c 'import json,sys; print([x for x in json.load(open(sys.argv[1]))["runs"] if x["entry"]=="task:Check"][0]["worktreePath"].split("-worktrees/")[0])' "$PROBE/build.json")"

# 2. Disconnect while build is running (terminate app), edit locally while offline!
xcrun simctl terminate booted "$ID"
printf '// offline local edit\nimport SwiftUI\n\n@main\nstruct App { let edited = true }\n' > "$SAMPLE/Sources/App.swift"
sleep 5

# 3. Relaunch -> reattaches to the SAME run, retrieves diagnostic, flags it stale, warns on open.
launch
until_ "relaunch recovered same run and marked diagnostic stale" \
    "'task:Check' in r and r['task:Check']['runID'] == '$RUN1_ID' and r['task:Check']['state'] == 'exited(0)' and any(p['isStale'] and p['line'] == 2 for p in r['task:Check']['problems'])"
tell "open_problem"
until_ "opening stale diagnostic shows warning instead of jumping silently" \
    "s.get('stalePrompt') == 'Sources/App.swift:2:live=false'"
tell "confirm_stale"
until_ "confirming stale prompt opens local file" \
    "s.get('stalePrompt') is None and (s.get('activeEntry') or '').endswith('Sources/App.swift')"

# 4. Verify local Git HEAD unchanged and only Sources/App.swift is modified.
until_ "local Git HEAD unchanged and only App.swift modified" \
    "s.get('gitHead') == '$HEAD_BEFORE' and s.get('gitModified') == ['Sources/App.swift']"

# 5. Rerun -> the same synced folder, brought up to date with our local edit.
tell "rerun Check"
until_ "rerun built the local edit in the same folder" \
    "'task:Check' in r and r['task:Check']['runID'] != '$RUN1_ID' and r['task:Check']['state'] == 'exited(0)' and r['task:Check']['place'] == 'syncedFolder' and 'let edited = true' in r['task:Check']['output']"
FOLDER="$(python3 -I -c 'import json,sys; print([x for x in json.load(open(sys.argv[1]))["runs"] if x["entry"]=="task:Check"][0]["worktreePath"])' "$PROBE/build.json")"
check() { if on "$2"; then echo "PASS $1"; else echo "FAIL $1"; exit 1; fi; }
SGIT() { git -C "$SAMPLE" -c user.name=Probe -c user.email=probe@pre.local "$@"; }

# 5a. A file changed only on the host stays there while the others sync.
on "echo host-edit >> '$FOLDER/README.md'"
echo '// second edit' >> "$SAMPLE/Sources/App.swift"
tell "sync"
until_ "a host edit is listed without a question" "s.get('review') is None and 'changed=1 ' in s.get('syncState')"
check "it stayed and the other file went" "grep -q host-edit '$FOLDER/README.md' && grep -q 'second edit' '$FOLDER/Sources/App.swift'"

# Changed on both sides: a task asks first, neither side is lost, others still sync.
echo local-edit >> "$SAMPLE/README.md"; echo '// third edit' >> "$SAMPLE/Sources/App.swift"
RUN2_ID="$(python3 -I -c 'import json,sys; print([x for x in json.load(open(sys.argv[1]))["runs"] if x["entry"]=="task:Check"][0]["runID"])' "$PROBE/build.json")"
tell "rerun Check"
until_ "a task asks about a conflict" "s.get('review') == 'hostChanges:README.md!'"
tell "decline"
until_ "the task didn't run" "s.get('review') is None and 'changed=1 ' in s.get('syncState') and r['task:Check']['runID'] == '$RUN2_ID'"
check "the host kept its version and got the rest" "grep -q host-edit '$FOLDER/README.md' && ! grep -q local-edit '$FOLDER/README.md' && grep -q 'third edit' '$FOLDER/Sources/App.swift'"
grep -q local-edit "$SAMPLE/README.md" && ! grep -q host-edit "$SAMPLE/README.md" && echo "PASS the local version stayed"
tell "sync"
until_ "sync asks about it" "s.get('review') == 'hostChanges:README.md!'"
tell "accept README.md"
until_ "replaced" "s.get('review') is None and 'updated' in s.get('syncState') and 'changed=0 ' in s.get('syncState')"
check "the host has the local version" "! grep -q host-edit '$FOLDER/README.md' && grep -q local-edit '$FOLDER/README.md'"

# Retrieve Changes brings a host edit here, and then it counts as synced.
on "echo from-host >> '$FOLDER/Notes/todo.txt'"
tell "retrieve Notes/todo.txt"
for _ in $(seq 40); do grep -q from-host "$SAMPLE/Notes/todo.txt" && break; sleep 0.5; done
grep -q from-host "$SAMPLE/Notes/todo.txt" && echo "PASS the host edit was retrieved" || { echo "FAIL the host edit was retrieved"; exit 1; }
until_ "it counts as synced" "s.get('review') is None and 'changed=0 ' in s.get('syncState')"

# A commit there pauses everything until the copy is replaced.
on "git -C '$FOLDER' -c user.name=h -c user.email=h@h commit -qam on-host"
echo '// fourth edit' >> "$SAMPLE/Sources/App.swift"
tell "sync"
until_ "a host commit pauses sync" "(s.get('review') or '').startswith('hostChanges:') and s['review'].endswith(' paused')"
tell "decline"
until_ "pause shows in the menu" "s.get('review') is None and 'Sync is paused' in s.get('syncState')"
check "nothing was written while paused" "! grep -q 'fourth edit' '$FOLDER/Sources/App.swift'"
tell "sync"
until_ "sync asks again" "(s.get('review') or '').endswith(' paused')"
tell "accept"
until_ "sync resumed" "s.get('review') is None and 'updated' in s.get('syncState')"
check "the host copy matches again" "grep -q 'fourth edit' '$FOLDER/Sources/App.swift' && test \$(git -C '$FOLDER' rev-parse HEAD) = $HEAD_BEFORE"

# 5b. New files wait for a choice before a task runs. Skipped ones aren't asked about again.
echo 'let new = 1' > "$SAMPLE/New.swift"; echo KEY=1 > "$SAMPLE/.env"
tell "rerun Check"
until_ "a task asks about new files" "s.get('review') == 'files:.env,New.swift'"
tell "accept New.swift"
until_ "skipped file stays listed" "s.get('review') is None and s.get('syncState').endswith('held=.env') and r['task:Check']['state'] == 'exited(0)'"
check "only the allowed file arrived" "test -f '$FOLDER/New.swift' && ! test -e '$FOLDER/.env'"

# 5c. A secret that only history holds is found before anything is uploaded.
BLOB="$(SGIT hash-object .env)"
SGIT add -f .env New.swift; SGIT commit -qm oops; SGIT rm -q .env; SGIT commit -qm removed
tell "sync"
until_ "a deleted secret in history stops the transfer" "s.get('review') == 'secrets:.env'"
tell "decline"
until_ "declined" "s.get('review') is None and 'approval' in s.get('syncState')"
check "the secret never reached the host" "! git -C '$SENT' cat-file -e $BLOB 2>/dev/null"
tell "sync"
until_ "sync asks again about the secret" "s.get('review') == 'secrets:.env'"
tell "accept"
until_ "approved history was sent" "s.get('review') is None and 'updated' in s.get('syncState')"
check "one synced folder on the host" "test \$(ls -d '$SENT'-worktrees/.pre/*/ | wc -l) -eq 1"
HEAD_BEFORE="$(SGIT rev-parse HEAD)"

# 5d. New Worktree is a separate copy, and Host Folder is used as it is.
tell "run_worktree Check"
until_ "a run in a new worktree" "r['task:Check']['place'] == 'worktree' and r['task:Check']['worktreePath'] != '$FOLDER' and r['task:Check']['state'] == 'exited(0)'"
OWN="$(on "d=\$(mktemp -d /tmp/pre-own.XXXXXX) && git clone -q '$SENT' \$d/app && cd \$d/app && git switch -qc hostwork && echo '// host only' >> Sources/App.swift && git add -A && pwd")"
STATE="$(on "cd '$OWN' && git status --porcelain=v2 --branch")"
tell "host_folder $OWN"; sleep 1
tell "run Check"
until_ "a run in the host folder" "r['task:Check']['place'] == 'hostFolder' and r['task:Check']['worktreePath'] == '$OWN' and r['task:Check']['state'] == 'exited(0)' and all(p['isStale'] for p in r['task:Check']['problems'])"
[ "$STATE" = "$(on "cd '$OWN' && git status --porcelain=v2 --branch")" ] && echo "PASS the host folder is unchanged" || { echo "FAIL the host folder changed"; exit 1; }
tell "host_folder"; sleep 1

# 6. Verify Stop cancels a running build on the host.
tell "run Slow"
until_ "Slow asks for approval" "s.get('prompt') == 'approve:Slow'"
tell "approve"
until_ "Slow started on host" "'task:Slow' in r and 'SLOW_START' in r['task:Slow']['output']"
tell "stop Slow"
until_ "Stop cancelled Slow on host" "'task:Slow' in r and r['task:Slow']['state'] == 'stopped'"

# 7. Verify without a host: local Git still works, running a task prompts needsHost.
tell "remove_hosts"
sleep 1
tell "run Check"
until_ "without a host, local Git stays available and Run asks for a host" \
    "s.get('gitHead') == '$HEAD_BEFORE' and s.get('prompt') == 'needsHost:Check'"
