#!/usr/bin/env bash
# iPad simulator check of worktrees on an execution host (-PreiPadBuildProbe) on an SSH alias
# (PRE_LIVE_ALIAS, default nuc): makes one before the workspace ever synced, runs a task and a terminal
# in it, commits there, gets the commits back as a local branch, changes its branch in a terminal, deletes
# it and reuses its folder, merges one after a conflict and deletes it, commits with hooks active there, commits in the synced copy and brings that here, and checks that uncommitted files never leave the iPad and the synced copy still asks first.
# `commits` as the argument checks only committing in the synced copy, and `mixed` only that with uncommitted edits here.
# `own` checks only commits made there without Pre.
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

if [ "${1:-}" != commits ] && [ "${1:-}" != mixed ] && [ "${1:-}" != own ]; then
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
fi

# 10. Commit in the synced copy with its hooks, and bring the commit to the branch checked out here.
printf '.env\n' > "$SAMPLE/.gitignore"
echo gone > "$SAMPLE/gone.txt"
SGIT add -A; SGIT commit -qm "before host commits"
HOOKS="\$HOME/pre-ipad-probe-worktrees/hooks"
hook() { on "mkdir -p \"$HOOKS\" && cat > \"$HOOKS/pre-commit\" && chmod +x \"$HOOKS/pre-commit\""; }
here() { SGIT rev-parse HEAD; }
there() { on 'git -C ~/pre-ipad-probe rev-parse HEAD'; }
tell "choose"; sleep 1; tell "sync"
for _ in $(seq 40); do
    case "$(value 's.get("review") or s.get("syncState") or ""')" in
        approve:*) tell "accept" ;;
        # The state can still be from before this commit.
        *updated*) [ "$(there)" = "$(here)" ] && break ;;
    esac; sleep 1
done
until_ "the synced copy is up to date" "s.get('review') is None and 'updated' in (s.get('syncState') or '')"
[ "$(there)" = "$(here)" ] || { echo "FAIL the host has another commit"; exit 1; }
on "cd ~/pre-ipad-probe && git config core.hooksPath \"$HOOKS\" && echo host-edit >> README.md && head -c 5000 /dev/urandom > image.bin && rm gone.txt"
printf '#!/bin/sh\necho formatted >> README.md; git add README.md\n' | hook
tell "changes_pane"; sleep 1; tell "sync"
until_ "its changes are listed, the binary file too" "s['remote'] == ['README.md', 'gone.txt', 'image.bin']"
sleep 1; shot synced-changes
clean() { [ -z "$(SGIT status --porcelain)" ]; }
settled() {
    until_ "$1" "not s['isCommitting'] and s.get('hostCommit') is None and s['remote'] == [] and s.get('remoteFailure') is None"
    { [ "$(here)" = "$(there)" ] && clean && SGIT fsck --strict >/dev/null 2>&1; } && echo "PASS both sides are at the same commit" || { echo "FAIL the sides differ"; SGIT status; exit 1; }
}
if [ "${1:-}" != mixed ] && [ "${1:-}" != own ]; then
tell "commit_on_host first"
settled "the commit came here"
[ "$(SGIT log -1 --format='%s %an')" = "first Probe" ] && [ "$(SGIT show HEAD:README.md | tail -1)" = formatted ] && [ ! -e "$SAMPLE/gone.txt" ] \
    && [ "$(shasum < "$SAMPLE/image.bin")" = "$(on 'cat ~/pre-ipad-probe/image.bin' | shasum)" ] && echo "PASS with the hook's change and the binary file" || { echo "FAIL its contents"; exit 1; }

BEFORE="$(here)"
printf '#!/bin/sh\ngit add -A\n' | hook
on "cd ~/pre-ipad-probe && echo more >> README.md && echo KEY=1 > secrets.pem"
tell "sync"
until_ "a likely secret is listed" "s['remote'] == ['README.md', 'secrets.pem']"
tell "commit_on_host second"
until_ "it is named before committing" "'secrets.pem' in (s.get('question') or '')"
shot synced-secrets; tell "answer yes"
until_ "a hook that adds it anyway stops the return" "s.get('hostCommitAdded') == ['secrets.pem'] and not s['isCommitting']"
[ "$(here)" = "$BEFORE" ] && clean && ! SGIT cat-file -e "$(there)" 2>/dev/null && echo "PASS nothing of it came here" || { echo "FAIL the commit came"; exit 1; }
sleep 1; shot synced-added
tell "undo_host_commit"
until_ "undoing brings the message and changes back" "s.get('hostCommit') is None and s['commitMessage'] == 'second' and s['remote'] == ['README.md', 'secrets.pem']"
on "rm ~/pre-ipad-probe/secrets.pem"

# An ignored file here is in the way, then moved.
printf '#!/bin/sh\nexit 0\n' | hook
echo local.txt >> "$SAMPLE/.git/info/exclude"; echo mine > "$SAMPLE/local.txt"
on "echo theirs > ~/pre-ipad-probe/local.txt"
tell "sync"
until_ "a file ignored here is listed" "s['remote'] == ['README.md', 'local.txt']"
tell "commit_on_host third"
until_ "an ignored file here is named" "'local.txt' in (s.get('hostCommitProblem') or '') and not s['isCommitting']"
[ "$(here)" = "$BEFORE" ] && clean && [ "$(cat "$SAMPLE/local.txt")" = mine ] && echo "PASS it was left alone" || { echo "FAIL it was overwritten"; exit 1; }
sleep 1; shot synced-waiting
rm "$SAMPLE/local.txt"; tell "bring_host_commit"
settled "trying again brings it"

# A commit made here meanwhile.
printf '#!/bin/sh\nsleep 5\n' | hook
on "echo slow >> ~/pre-ipad-probe/README.md"
tell "sync"
until_ "another change" "s['remote'] == ['README.md']"
tell "commit_on_host fourth"
until_ "it is committing" "s['isCommitting']"
until_ "the hook runs" "'Committing' in (s.get('syncState') or '')"
sleep 1; shot synced-committing
echo own > "$SAMPLE/own.txt"; SGIT add own.txt; SGIT commit -qm own; OWN="$(here)"
until_ "it waits" "'another commit since' in (s.get('hostCommitProblem') or '')"
[ "$(here)" = "$OWN" ] && echo "PASS the commit here stayed" || { echo "FAIL it moved"; exit 1; }
tell "undo_host_commit"
until_ "its change is back" "s.get('hostCommit') is None and s['remote'] == ['README.md']"
printf '#!/bin/sh\nexit 0\n' | hook
tell "commit_on_host fourth"
settled "committing again works"
[ "$(SGIT rev-parse HEAD^)" = "$OWN" ] && echo "PASS on top of it" || { echo "FAIL the history"; exit 1; }

# The app goes away while the hook runs.
printf '#!/bin/sh\nsleep 4\n' | hook
on "echo dropped >> ~/pre-ipad-probe/README.md"
tell "sync"
until_ "one more change" "s['remote'] == ['README.md']"
BEFORE="$(here)"
tell "commit_on_host fifth"
until_ "it is committing" "'Committing' in (s.get('syncState') or '')"
sleep 1; xcrun simctl terminate booted "$ID"
for _ in $(seq 20); do [ "$(there)" != "$BEFORE" ] && break; sleep 0.5; done
[ "$(there)" != "$BEFORE" ] && [ "$(here)" = "$BEFORE" ] && echo "PASS the host finished it alone" || { echo "FAIL no commit"; exit 1; }
launch
for _ in $(seq 40); do [ "$(here)" != "$BEFORE" ] && break; sleep 0.5; done
[ "$(here)" != "$BEFORE" ] && echo "PASS it came by itself after a relaunch" || { echo "FAIL it waited"; cat "$PROBE/build.json"; exit 1; }
tell "changes_pane"
settled "nothing waits any more"
else
on "cd ~/pre-ipad-probe && git checkout -q -- . && rm image.bin"
fi

dirty() { SGIT status --porcelain | sed 's/^ *//' | tr '\n' ',' ; }
if [ "${1:-}" != own ]; then
# 11. The same with uncommitted edits here.
printf '#!/bin/sh\nexit 0\n' | hook
printf 'one\ntwo\nthree\nfour\nfive\n' > "$SAMPLE/mixed.txt"; echo here > "$SAMPLE/only-here.txt"; echo there > "$SAMPLE/only-there.txt"
echo first > "$SAMPLE/undone.txt"; printf '\0a\r\n' > "$SAMPLE/photo.bin"
SGIT add -A; SGIT commit -qm "before mixed edits"
echo uncommitted >> "$SAMPLE/only-here.txt"; printf 'ONE\ntwo\nthree\nfour\nfive\n' > "$SAMPLE/mixed.txt"
echo edited > "$SAMPLE/undone.txt"; printf '\0b\r\n' > "$SAMPLE/photo.bin"
tell "sync"
for _ in $(seq 40); do on "grep -q ONE ~/pre-ipad-probe/mixed.txt" && [ "$(there)" = "$(here)" ] && break; sleep 0.5; done
on "cd ~/pre-ipad-probe && echo host >> only-there.txt && printf 'ONE\ntwo\nthree\nfour\nFIVE\n' > mixed.txt && git checkout -q -- undone.txt && printf '\\0c\\r\\n' > photo.bin"
tell "changes_pane"; sleep 1; tell "sync"
until_ "only the host's own changes are listed" "s['remote'] == ['mixed.txt', 'only-there.txt', 'photo.bin', 'undone.txt']"
tell "refresh_git"; sleep 3; shot mixed-choices

BEFORE="$(here)"; SGIT add only-here.txt
tell "commit_on_host staged"
until_ "staged changes here stop it" "'staged changes' in (s.get('remoteFailure') or '') and not s['isCommitting']"
[ "$(there)" = "$BEFORE" ] && [ "$(SGIT diff --cached --name-only)" = only-here.txt ] && echo "PASS nothing was committed or unstaged" || { echo "FAIL staging"; exit 1; }
tell "refresh_git"; sleep 2; shot mixed-staged
SGIT reset -q

# The same file is edited here once more while the hook runs.
printf '#!/bin/sh\nsleep 5\n' | hook
tell "commit_on_host sixth"
until_ "the hook runs" "'Committing' in (s.get('syncState') or '')"
printf 'ONE\nTWO\nthree\nfour\nfive\n' > "$SAMPLE/mixed.txt"
until_ "the commit came here" "not s['isCommitting'] and s.get('hostCommit') is None and s['remote'] == [] and s.get('remoteFailure') is None"
[ "$(here)" = "$(there)" ] && [ "$(SGIT show --format=%s --name-only | tr '\n' ',')" = "sixth,,mixed.txt,only-there.txt,photo.bin," ] \
    && [ "$(SGIT show HEAD:mixed.txt | tr '\n' ,)" = "ONE,two,three,four,FIVE," ] && echo "PASS it has only the host's files" || { echo "FAIL its files"; SGIT show; exit 1; }
[ "$(dirty)" = "M mixed.txt,M only-here.txt," ] && [ "$(tr '\n' , < "$SAMPLE/mixed.txt")" = "ONE,TWO,three,four,FIVE," ] && SGIT fsck --strict >/dev/null 2>&1 \
    && [ "$(cat "$SAMPLE/undone.txt")" = first ] && [ "$(xxd -p "$SAMPLE/photo.bin")" = 00630d0a ] \
    && echo "PASS the edits here stay uncommitted, merged" || { echo "FAIL the files here"; dirty; cat "$SAMPLE/mixed.txt"; exit 1; }
for _ in $(seq 20); do on "grep -q TWO ~/pre-ipad-probe/mixed.txt" && break; sleep 0.5; done
check "and go to the host as before" "grep -q TWO ~/pre-ipad-probe/mixed.txt && grep -q uncommitted ~/pre-ipad-probe/only-here.txt"

# A conflict made while the hook runs.
on "echo again >> ~/pre-ipad-probe/only-there.txt"
tell "sync"
until_ "another change" "s['remote'] == ['only-there.txt']"
BEFORE="$(here)"
tell "commit_on_host seventh"
until_ "the hook runs" "'Committing' in (s.get('syncState') or '')"
echo different >> "$SAMPLE/only-there.txt"; WANT="$(dirty)"
until_ "a conflict keeps it on the host" "'only-there.txt' in (s.get('hostCommitProblem') or '') and not s['isCommitting']"
[ "$(here)" = "$BEFORE" ] && [ "$(dirty)" = "$WANT" ] && [ "$(tail -1 "$SAMPLE/only-there.txt")" = different ] && echo "PASS files and branch here are unchanged" || { echo "FAIL they changed"; exit 1; }
sleep 1; shot mixed-conflict
printf 'there\nhost\nagain\n' > "$SAMPLE/only-there.txt"; tell "bring_host_commit"
until_ "it comes once that's settled" "not s['isCommitting'] and s.get('hostCommit') is None and s['remote'] == []"
[ "$(here)" = "$(there)" ] && [ "$(dirty)" = "M mixed.txt,M only-here.txt," ] && echo "PASS both sides are at the same commit" || { echo "FAIL the sides differ"; dirty; exit 1; }
SGIT add -A; SGIT commit -qm "before commits there"
fi

# 12. Commits made in the synced copy without Pre come here with Bring Commits Here.
printf 'one\ntwo\nthree\nfour\nfive\n' > "$SAMPLE/own.txt"; echo here > "$SAMPLE/mine.txt"
SGIT add -A; SGIT commit -qm "before own commits"
printf 'ONE\ntwo\nthree\nfour\nfive\n' > "$SAMPLE/own.txt"; echo uncommitted >> "$SAMPLE/mine.txt"
tell "sync"
for _ in $(seq 40); do on "grep -q ONE ~/pre-ipad-probe/own.txt" && [ "$(there)" = "$(here)" ] && break; sleep 0.5; done
BEFORE="$(here)"
OWN='git -c user.name=Host -c user.email=host@pre.local -c core.hooksPath=/dev/null'
on "cd ~/pre-ipad-probe && printf 'ONE\ntwo\nthree\nfour\nFIVE\n' > own.txt && $OWN commit -qm eighth own.txt && echo new > new.txt && git add new.txt && $OWN commit -qm ninth new.txt"
printf 'ONE\nTWO\nthree\nfour\nfive\n' > "$SAMPLE/own.txt"
tell "changes_pane"; sleep 1; tell "sync"
until_ "two commits are offered" "s.get('hostOwnCommits') == 2"
# The sync's question about replacing the host's copy.
until_ "syncing asks before replacing them" "(s.get('review') or '').startswith('hostChanges:')"
tell "decline"
until_ "declining keeps them" "s.get('review') is None and s.get('hostOwnCommits') == 2 and 'paused' in (s.get('syncState') or '')"
[ "$(here)" = "$BEFORE" ] && echo "PASS the branch waits for the button" || { echo "FAIL it moved"; exit 1; }
sleep 1; shot own-offered
THERE="$(there)"; tell "bring_commits"
until_ "they came here" "not s['isCommitting'] and s.get('hostOwnCommits') is None and s.get('bringProblem') is None and 'updated' in (s.get('syncState') or '')"
[ "$(here)" = "$THERE" ] && [ "$(there)" = "$THERE" ] && [ "$(SGIT log -1 --format='%s %an')" = "ninth Host" ] && SGIT fsck --strict >/dev/null 2>&1 \
    && echo "PASS both sides are at the commits as they were made" || { echo "FAIL the sides differ"; exit 1; }
[ "$(dirty)" = "M mine.txt,M own.txt," ] && [ "$(tr '\n' , < "$SAMPLE/own.txt")" = "ONE,TWO,three,four,FIVE," ] && echo "PASS the edits here stay uncommitted, merged" || { echo "FAIL the files here"; dirty; exit 1; }
check "and syncing went on" "grep -q TWO ~/pre-ipad-probe/own.txt && grep -q uncommitted ~/pre-ipad-probe/mine.txt"

on "cd ~/pre-ipad-probe && echo theirs > new.txt && $OWN commit -qm tenth new.txt"
echo mine > "$SAMPLE/new.txt"; WANT="$(dirty)"
tell "bring_commits"
until_ "a conflicting edit here stops the next one" "'new.txt changed here' in (s.get('bringProblem') or '') and not s['isCommitting']"
[ "$(here)" = "$THERE" ] && [ "$(dirty)" = "$WANT" ] && [ "$(cat "$SAMPLE/new.txt")" = mine ] && echo "PASS nothing here changed" || { echo "FAIL it changed"; exit 1; }
sleep 1; shot own-conflict
SGIT add new.txt; SGIT commit -qm Mine new.txt; BEFORE="$(here)"
tell "dismiss"; sleep 2; tell "bring_commits"
until_ "diverged commits are refused" "'directly follow' in (s.get('bringProblem') or '') and not s['isCommitting'] and s.get('hostOwnCommits') is None"
[ "$(here)" = "$BEFORE" ] && check "both sides stay as they are" "test \$(git -C ~/pre-ipad-probe log -1 --format=%s) = tenth"
