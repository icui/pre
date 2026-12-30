#!/usr/bin/env bash
# iPad simulator check of worktrees on an execution host (-PreiPadBuildProbe) on an SSH alias
# (PRE_LIVE_ALIAS, default nuc): makes one before the workspace ever synced, runs a task and a terminal
# in it, commits there, gets the commits back as a local branch, changes its branch in a terminal, deletes
# it and reuses its folder, merges one after a conflict and deletes it, commits with hooks active there, and checks that uncommitted files never leave the iPad and the synced copy still asks first.
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export DEVELOPER_DIR="${PRE_XCODE_DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
APP_DIR="$ROOT_DIR/build/PreiPad.app"
ALIAS="${PRE_LIVE_ALIAS:-nuc}"
MARK="pre-ipad-simulator-worktrees"
ID="$(plutil -extract CFBundleIdentifier raw "$APP_DIR/Info.plist")"
on() { ssh -o BatchMode=yes -- "$ALIAS" "$@"; }
PROJECT_ID=""
APPSUP=""
BACKUP_DIR=""
STATE_FILES=(execution-hosts.json known_hosts trusted-tasks.json HostTasks.json HostProjects.json HostSync.json)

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
    # ~/pre-ipad-probe is this check's own folder, named by the probe's `accept`.
    if [ -n "$PROJECT_ID" ]; then
        on "rm -rf ~/pre-ipad-probe ~/pre-ipad-probe-worktrees ~/.pre/projects/$(tr A-Z a-z <<<"$PROJECT_ID")" || true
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
rm -rf "$SAMPLE" "$APPSUP/HostTasks.json" "$PROBE/build-command.txt" "$PROBE/build.json" "$APPSUP/HostTerminals.json"
launch() { rm -f "$PROBE/build.json"; xcrun simctl launch booted "$ID" -PreiPadFixture sample -PreiPadBuildProbe YES -PreGitAuthorName Probe -PreGitAuthorEmail probe@pre.local >/dev/null; }
tell() { printf '%s' "$1" > "$PROBE/build-command.txt"; }
until_() {
    for _ in $(seq 50); do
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

check() { if on "$2"; then echo "PASS $1"; else echo "FAIL $1"; exit 1; fi; }
SGIT() { git -C "$SAMPLE" -c user.name=Probe -c user.email=probe@pre.local "$@"; }
value() { python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1])); print(eval(sys.argv[2]))' "$PROBE/build.json" "$1"; }
# The local branch $1 comes to the worktree's commit, and nothing checked out here changes.
returned() {
    local want; want="$(on "git -C '$TREE' rev-parse 'refs/heads/$1'")"
    for _ in $(seq 40); do
        [ "$(SGIT rev-parse -q --verify "refs/heads/$1" || true)" = "$want" ] && break; sleep 0.5
    done
    [ "$(SGIT rev-parse -q --verify "refs/heads/$1" || true)" = "$want" ] && [ "$CHECKOUT" = "$(checkout)" ] \
        && echo "PASS $2" || { echo "FAIL $2"; exit 1; }
}
checkout() { SGIT symbolic-ref HEAD; SGIT rev-parse HEAD; SGIT status --porcelain=v1; }
shot() { "$ROOT_DIR/scripts/capture-ipad-sim.sh" "$ROOT_DIR/build/screenshots/worktrees-$1.png" >/dev/null 2>&1 || true; }

# 1. New Worktree on a host that never got this workspace, with tracked and new files uncommitted.
printf 'cache/\n.env\n.venv/\n' > "$SAMPLE/.gitignore"
SGIT add .gitignore; SGIT commit -qm ignores
HEAD_BEFORE="$(SGIT rev-parse HEAD)"
echo '// uncommitted-tracked' >> "$SAMPLE/Sources/App.swift"
echo 'uncommitted-new' > "$SAMPLE/Undecided.txt"
LOCAL="$(SGIT status --porcelain=v1; SGIT branch --list; shasum "$SAMPLE/Sources/App.swift" "$SAMPLE/Undecided.txt")"
tell "new_worktree"
until_ "sending commits asks first" "(s.get('review') or '').startswith('approveCommits:')"
tell "accept"
until_ "the worktree is the Run on choice" "len(s['worktrees']) == 1 and s.get('place') == 'probe · ' + s['worktrees'][0]['branch']"
until_ "it says the edits were left out" "'Uncommitted Edits Left Out' in (s.get('notice') or '')"
A="$(value 's["worktrees"][0]["branch"]')"; TREE="$(value 's["worktrees"][0]["path"]')"
shot notice; tell "dismiss"
check "it's on its own branch at the local commit" "test \$(git -C '$TREE' rev-parse HEAD) = $HEAD_BEFORE && test \$(git -C '$TREE' symbolic-ref --short HEAD) = '$A'"
check "nothing uncommitted reached the host" "! grep -rqs 'uncommitted-' '$TREE' && ! test -e '$TREE/Undecided.txt' && for o in \$(git -C '$TREE' rev-list --all --objects | cut -d' ' -f1); do git -C '$TREE' cat-file -p \$o; done | { ! grep -aq 'uncommitted-'; }"
[ "$LOCAL" = "$(SGIT status --porcelain=v1; SGIT branch --list; shasum "$SAMPLE/Sources/App.swift" "$SAMPLE/Undecided.txt")" ] && echo "PASS the local branch, index and files are unchanged" || { echo "FAIL the local checkout changed"; exit 1; }
sleep 1; shot toolbar

# 2. A task and a terminal run in the worktree. The synced copy isn't made.
tell "run Check"
until_ "the task asks for approval" "s.get('prompt') == 'approve:Check'"
tell "approve"
until_ "it ran in the worktree without a sync question" "s.get('review') is None and 'task:Check' in r and r['task:Check']['state'] == 'exited(0)' and r['task:Check']['folder'] == '$TREE'"
tell "terminal"
until_ "the terminal is in the worktree" "any('$TREE' in t for t in s['terminals'])"
check "the synced copy wasn't made" "! test -e ~/pre-ipad-probe"
tell "delete $A"
until_ "deleting asks" "'Delete' in (s.get('question') or '')"
tell "answer yes"
until_ "deleting is refused while the terminal runs" "s.get('worktreeProblem') and s.get('question') is None"
echo "     $(value 's["worktreeProblem"]')"
tell "dismiss"; sleep 1; tell "close_terminals"
until_ "the terminal closed" "not s['terminals']"

# 3. First use of the synced copy still asks, and saves go there only after that.
tell "choose"
until_ "the synced copy is chosen" "s.get('place') == 'probe'"
tell "sync"
until_ "the synced copy asks on first use" "(s.get('review') or '').startswith('approve:')"
tell "decline"; sleep 1
check "declining sends nothing" "! test -e ~/pre-ipad-probe && ! grep -rqs 'uncommitted-' '$TREE'"
tell "sync"
until_ "it asks again" "(s.get('review') or '').startswith('approve:')"
tell "accept"
until_ "the synced copy is up to date" "s.get('review') is None and 'updated' in (s.get('syncState') or '')"
check "edits reach the synced copy and not the worktree" "grep -q uncommitted-tracked ~/pre-ipad-probe/Sources/App.swift && ! grep -q uncommitted-tracked '$TREE/Sources/App.swift'"

# 4. Changes there, a commit with this iPad's name and email, and a switched branch.
on "echo host-work >> '$TREE/README.md'"
tell "refresh"
until_ "its change is counted" "s['worktrees'][0]['changed'] == 1"
tell "changes_pane"; sleep 4; shot changes
# An open diff shows the new contents after its section is refreshed (compare the two captures).
tell "diff $A README.md"; sleep 4; shot diff
on "echo second-edit >> '$TREE/README.md'"
tell "refresh_section $A"; sleep 4; shot diff-refreshed
tell "open $A README.md"
until_ "its file opens from the worktree" "'README.md' in (s.get('activeEntry') or '')"
CHECKOUT="$(checkout)"
tell "commit $A probe-commit"
until_ "the commit is on its branch" "s['worktrees'][0]['newCommits'] == 1 and s['worktrees'][0]['changed'] == 0"
check "it was made by this device" "test \"\$(git -C '$TREE' log -1 --format=%s)\" = probe-commit && test \"\$(git -C '$TREE' log -1 --format='%an %ae')\" = 'Probe probe@pre.local'"
returned "$A" "the commit came back as a local branch"
HGIT="git -C '$TREE' -c user.name=Host -c user.email=host@pre.local"
on "$HGIT commit -q --allow-empty -m host-commit"
tell "refresh"
returned "$A" "a commit made there fast-forwards it"
sleep 1; shot returned
on "git -C '$TREE' switch -q --detach && $HGIT commit -q --allow-empty -m detached-commit"
tell "refresh"
until_ "a detached HEAD is flagged" "s['worktrees'][0]['isElsewhere']"
returned "$A" "a commit on no branch doesn't move it"
tell "delete $A"
until_ "deleting asks" "'Delete' in (s.get('question') or '')"
tell "answer yes"
until_ "it asks about the detached work" "'Discard Work' in (s.get('question') or '')"
echo "     $(value 's["question"]')"
tell "answer no"
until_ "cancelling keeps it" "s.get('question') is None and len(s['worktrees']) == 1"

# 5. Delete it with secrets, caches and .pre there, then make another in the same folder.
on "cd '$TREE' && mkdir -p cache .venv/lib .pre && echo built > cache/out.o && echo KEY=1 > .env && echo pem > .venv/lib/cacert.pem && echo x > .pre/state && echo left > untracked.txt"
tell "choose $A"
until_ "it is chosen" "s.get('place') == 'probe · $A'"
tell "delete $A"
until_ "deleting asks" "'Delete' in (s.get('question') or '')"
tell "answer yes"
until_ "deleting asks about the work" "'Discard Work' in (s.get('question') or '')"
echo "     $(value 's["question"]')"
tell "answer yes"
until_ "it is gone and runs go to the synced copy" "not s['worktrees'] and s['hasIdle'] and s.get('place') == 'probe' and 'was deleted' in (s.get('notice') or '')"
tell "dismiss"
check "ignored files stayed, and its work and secrets went" "cd '$TREE' && test -f cache/out.o && test -f .venv/lib/cacert.pem && ! test -e .env && ! test -e .pre && ! test -e untracked.txt && ! grep -q host-work README.md"
check "its branch is gone" "! git -C ~/pre-ipad-probe show-ref --verify -q 'refs/heads/$A'"
# The next branch no longer ignores cache/.
printf '.env\n.venv/\n' > "$SAMPLE/.gitignore"; SGIT commit -qm "stop ignoring cache" .gitignore
tell "new_worktree"
until_ "a second worktree needs no approval" "len(s['worktrees']) == 1 and s.get('review') is None and s.get('place') == 'probe · ' + s['worktrees'][0]['branch']"
B="$(value 's["worktrees"][0]["branch"]')"
until_ "it reused the folder" "s['worktrees'][0]['path'] == '$TREE'"
check "what's no longer ignored is gone and .venv stayed" "cd '$TREE' && ! test -e cache && test -f .venv/lib/cacert.pem && test -z \"\$(git status --porcelain)\" && test -f README.md"
tell "dismiss"

# 6. Clean Folder deletes ignored files only.
on "echo keep > '$TREE/keep.txt'"
tell "clean $B"
until_ "cleaning asks" "s.get('question')"
tell "answer yes"
for _ in $(seq 40); do on "! test -e '$TREE/.venv'" && break; sleep 0.5; done
check "only ignored files went" "! test -e '$TREE/.venv' && test -f '$TREE/keep.txt' && test -f '$TREE/README.md'"

# 7. The choice and list survive a relaunch.
xcrun simctl terminate booted "$ID"
launch
until_ "the choice came back" "s.get('place') == 'probe · $B' and [w['branch'] for w in s['worktrees']] == ['$B']"
tell "refresh"; sleep 2
tell "delete $B"
until_ "deleting asks after a relaunch" "'Delete' in (s.get('question') or '')"
tell "answer yes"
until_ "deleting asks about keep.txt" "'Discard Work' in (s.get('question') or '')"
tell "answer yes"
until_ "deleted" "not s['worktrees'] and s['hasIdle']"
tell "dismiss"; sleep 1; tell "remove_idle"
until_ "removing idle folders asks" "s.get('question')"
tell "answer yes"
until_ "idle folders are gone" "not s['hasIdle']"
check "the folder is gone and the synced copy stayed" "! test -e '$TREE' && test -f ~/pre-ipad-probe/README.md"

# 8. Merge one back: commit first, a conflict that's cancelled, then resolved, and Merge and Delete.
BASE="$(SGIT symbolic-ref --short HEAD)"
tell "new_worktree"
until_ "a worktree to merge" "len(s['worktrees']) == 1 and s.get('place') == 'probe · ' + s['worktrees'][0]['branch']"
C="$(value 's["worktrees"][0]["branch"]')"; TREE="$(value 's["worktrees"][0]["path"]')"
HGIT="git -C '$TREE' -c user.name=Host -c user.email=host@pre.local"
tell "dismiss"
on "echo host-line > '$TREE/README.md' && echo host-only > '$TREE/host.txt'"
echo local-line > "$SAMPLE/README.md"; SGIT commit -qm "local readme" README.md
LOCAL_TIP="$(SGIT rev-parse HEAD)"; EDITS="$(SGIT status --porcelain=v1)"
tell "refresh"
until_ "its changes are counted" "s['worktrees'][0]['changed'] == 2"
tell "merge_delete $C"
until_ "it offers to commit first" "'Commit Changes in' in (s.get('question') or '')"
tell "answer yes"
until_ "conflicts are listed" "'Conflicts with $BASE' in (s.get('question') or '') and 'README.md' in s['question'] and 'host.txt' not in s['question']"
shot conflicts; tell "answer no"
until_ "declining closes it" "s.get('question') is None"
check "the check left the worktree as it was" "test -z \"\$(git -C '$TREE' status --porcelain)\" && ! test -e \"\$(git -C '$TREE' rev-parse --path-format=absolute --git-path MERGE_HEAD)\""
HOST_TIP="$(on "git -C '$TREE' rev-parse HEAD")"
tell "merge $C"
until_ "conflicts are listed again" "'Conflicts with $BASE' in (s.get('question') or '')"
tell "answer yes"
until_ "a chat there has a prompt that isn't sent" "s['worktrees'][0].get('conflicts') == ['README.md'] and s.get('chatPlace') == '$C' and '- README.md' in (s.get('chatDraft') or '')"
sleep 1; shot resolve-chat
tell "changes_pane"; sleep 4; shot merging
tell "cancel_merge $C"
until_ "cancelling asks" "'Cancel the Merge' in (s.get('question') or '')"
tell "answer yes"
until_ "the merge is cancelled" "s.get('question') is None and s['worktrees'][0].get('conflicts') is None"
check "the worktree is back at its commit" "test \$(git -C '$TREE' rev-parse HEAD) = $HOST_TIP && test -z \"\$(git -C '$TREE' status --porcelain)\" && grep -qx host-line '$TREE/README.md'"
tell "update $C"
until_ "updating finds the same conflict" "'Conflicts with $BASE' in (s.get('question') or '')"
tell "answer yes"
until_ "the merge is in progress again" "s['worktrees'][0].get('conflicts') == ['README.md']"
on "echo both-lines > '$TREE/README.md'"
tell "refresh"
until_ "nothing is left to resolve" "s['worktrees'][0].get('conflicts') == []"
tell "commit $C resolved"
until_ "the merge is committed" "s['worktrees'][0].get('conflicts') is None and s['worktrees'][0]['changed'] == 0"
check "with both parents" "test \$(git -C '$TREE' rev-parse HEAD^2) = $LOCAL_TIP"
[ "$(SGIT rev-parse "$BASE")" = "$LOCAL_TIP" ] && echo "PASS nothing merged here yet" || { echo "FAIL $BASE moved early"; exit 1; }
sleep 2; shot ready-to-merge
tell "merge_delete $C"
until_ "the result is shown first" "'There are no conflicts' in (s.get('question') or '')"
shot merge-question; tell "answer yes"
until_ "it is merged and deleted" "not s['worktrees'] and s['hasIdle'] and s.get('question') is None"
[ "$(SGIT show "$BASE:README.md")" = both-lines ] && [ "$(SGIT show "$BASE:host.txt")" = host-only ] && [ "$EDITS" = "$(SGIT status --porcelain=v1)" ] \
    && ! SGIT show-ref --verify -q "refs/heads/$C" && SGIT fsck --strict >/dev/null 2>&1 \
    && echo "PASS $BASE has both sides, its uncommitted edits stayed and the local branch is gone" || { echo "FAIL the local merge"; SGIT status; exit 1; }
check "its branch is gone there" "! git -C ~/pre-ipad-probe show-ref --verify -q 'refs/heads/$C'"

# 9. Commits run the hooks active there (set here through core.hooksPath).
tell "new_worktree"
until_ "a worktree with hooks" "len(s['worktrees']) == 1 and s.get('place') == 'probe · ' + s['worktrees'][0]['branch']"
D="$(value 's["worktrees"][0]["branch"]')"; TREE="$(value 's["worktrees"][0]["path"]')"
tell "dismiss"
HOOKS="\$HOME/pre-ipad-probe-worktrees/hooks"
hook() { on "mkdir -p \"$HOOKS\" && cat > \"$HOOKS/pre-commit\" && chmod +x \"$HOOKS/pre-commit\""; }
on "git -C '$TREE' config core.hooksPath \"$HOOKS\" && echo edit >> '$TREE/README.md'"
HOST_TIP="$(on "git -C '$TREE' rev-parse HEAD")"
printf '#!/bin/sh\necho hook >> README.md; git add README.md; echo not-allowed; exit 1\n' | hook
tell "commit $D hooked"
until_ "a hook stops the commit, and its output, staging and the message are there" "s['worktrees'][0].get('output') == 'not-allowed' and s['worktrees'][0].get('staging') == ['M. README.md'] and s['worktrees'][0].get('message') == 'hooked'"
check "no commit was made and its edit stayed" "test \$(git -C '$TREE' rev-parse HEAD) = $HOST_TIP && grep -qx hook '$TREE/README.md'"
tell "changes_pane"; sleep 4; shot hook-stopped
printf '#!/bin/sh\necho made > made.txt; git add -A\n' | hook
tell "commit $D hooked"
until_ "a file the hook added is named" "s['worktrees'][0].get('added') == ['made.txt']"
[ -z "$(SGIT branch --list "$D")" ] && echo "PASS the commit waits there" || { echo "FAIL the commit came early"; exit 1; }
sleep 1; shot hook-added
tell "undo_commit $D"
until_ "undoing brings the message back" "s['worktrees'][0].get('added') is None and s['worktrees'][0].get('message') == 'hooked' and s['worktrees'][0]['changed'] == 2"
check "every edit stayed" "test \$(git -C '$TREE' rev-parse HEAD) = $HOST_TIP && grep -qx hook '$TREE/README.md' && test -f '$TREE/made.txt'"
printf '#!/bin/sh\ntrap "" TERM; while :; do sleep 1; done\n' | hook
tell "commit $D hooked"; sleep 2; tell "refresh"
until_ "a hanging hook shows" "s['worktrees'][0]['isCommitting']"
sleep 1; shot hook-running
tell "cancel_commit $D"
until_ "it is canceled" "not s['worktrees'][0]['isCommitting'] and 'canceled' in (s.get('worktreeProblem') or '')"
check "nothing was committed or left running" "test \$(git -C '$TREE' rev-parse HEAD) = $HOST_TIP && ! pgrep -f '[h]ooks/pre-commit'"
tell "commit_skipping $D skipped"
until_ "Skip Hooks commits" "s['worktrees'][0]['changed'] == 0 and s['worktrees'][0]['newCommits'] == 1"
CHECKOUT="$(checkout)"
returned "$D" "and the commit comes back"
