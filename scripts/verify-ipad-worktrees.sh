#!/usr/bin/env bash
# Branches on a host from the iPad simulator (-PreiPadBuildProbe): each branch gets its own worktree, commits made there
# fast-forward the branch here, diverged tips wait for a choice, chats keep their branch, a feature that conflicts with
# main is resolved on its host and then merged, deleting a branch offers its worktree, and Manage Host Worktrees cleans
# and deletes. The chat's own work is done over SSH here; no agent runs. See ipad-build-probe.sh.
MARK="pre-ipad-simulator-worktrees"
. "$(dirname "${BASH_SOURCE[0]}")/ipad-build-probe.sh"
printf 'cache/\n' > "$SAMPLE/.gitignore"; SGIT add .gitignore; SGIT commit -qm ignores
same() { [ "$(SGIT rev-parse "refs/heads/$1")" = "$(on "git -C '$TREES/$2' rev-parse HEAD")" ]; }

# 1. A worktree for each branch.
tell "run Check"; until_ "the task asks for trust" "s.get('prompt') == 'approve:Check'"
tell "approve"; until_ "the first use of the host asks" "s.get('review') == 'approve:main'"
accept_project; until_ "main ran in its worktree" "r['task:Check']['folder'] == '$TREES/main' and r['task:Check']['state'] == 'exited(0)'"
tell "new_branch topic"; until_ "switched here" "s.get('branch') == 'topic'"
tell "rerun Check"; until_ "topic ran in its own" "s.get('review') is None and r['task:Check']['folder'] == '$TREES/topic' and r['task:Check']['state'] == 'exited(0)' and set(w) == {'main', 'topic'}"
check "each is on its branch" "test \$(git -C '$TREES/main' symbolic-ref --short HEAD) = main && test \$(git -C '$TREES/topic' symbolic-ref --short HEAD) = topic"
tell "switch main"; until_ "back on main" "s.get('branch') == 'main' and not s.get('notice') and not s.get('gitError')"
tell "rerun Check"; until_ "main uses its first worktree again" "r['task:Check']['folder'] == '$TREES/main' and r['task:Check']['state'] == 'exited(0)' and len(w) == 2"
tell "switch topic"; until_ "on topic" "s.get('branch') == 'topic'"

# 2. Commits there come here.
on "echo there >> '$TREES/topic/README.md'"
tell "refresh"; until_ "an edit there is counted" "w['topic']['changed'] == 1 and s['changeCount'] == 1"
tell "changes_pane"; until_ "Changes lists it" "w['topic'].get('files') == ['README.md']"
sleep 2; shot worktrees-changes
tell "commit topic From the host"; until_ "committing there cleans it" "w['topic']['changed'] == 0 and w['topic']['relation'] == 'equal' and w['topic'].get('failure') is None"
here "the branch here has the commit and its file" "same topic topic && grep -q there '$SAMPLE/README.md' && [ -z \"\$(SGIT status --porcelain)\" ]"
on "echo terminal >> '$TREES/topic/README.md'"; HGIT "$TREES/topic" "commit -qam terminal"
tell "refresh"; until_ "a commit made without Pre is seen" "w['topic']['relation'] == 'remoteAhead'"
tell "pull topic"; until_ "pulling it fast-forwards" "w['topic']['relation'] == 'equal'"
here "the branch here has it" "same topic topic"

# 3. Commits on both sides.
on "echo host >> '$TREES/topic/Notes/todo.txt'"; HGIT "$TREES/topic" "commit -qam on-host"
echo '// here' >> "$SAMPLE/Sources/App.swift"; SGIT commit -qam here
tell "refresh_files"; sleep 1; tell "rerun Check"
until_ "diverged tips ask" "s.get('review') == 'diverged:1,1 clean=true here=true'"
sleep 1; shot worktrees-diverged
tell "choose mergeHostIntoLocal"
until_ "merged here, sent, and run" "s.get('review') is None and w['topic']['relation'] == 'equal' and r['task:Check']['state'] == 'exited(0)' and s.get('gitModified') == []"
here "both tips are in it" "same topic topic && [ \"\$(SGIT rev-list --parents -1 HEAD | wc -w | tr -d ' ')\" = 3 ]"

# 4. A chat keeps the branch it started on.
tell "new_chat"; until_ "a chat on topic" "len(s['chats']) == 1 and 'topic' in (s['chats'][0].get('place') or '')"
tell "start_chat hello"; sleep 3; tell "switch main"
until_ "it stays there" "s.get('branch') == 'main' and 'topic' in s['chats'][0]['place']"
on "echo chat >> '$TREES/topic/Notes/todo.txt'"
tell "changes_pane topic"; until_ "Show in Changes lists its branch while main is checked out" "s.get('branch') == 'main' and w['topic'].get('files') == ['Notes/todo.txt']"
sleep 1; shot worktrees-chat-changes
on "git -C '$TREES/topic' checkout -q -- Notes/todo.txt"; tell "refresh"; until_ "it's clean again" "w['topic']['changed'] == 0"

# 5. The feature conflicts with main, and is resolved on its host.
printf 'main\n' > "$SAMPLE/README.md"; SGIT commit -qam on-main; MAIN="$(SGIT rev-parse HEAD)"
tell "refresh_files"; sleep 1; tell "merge_branch topic"
until_ "the conflict offers the host" "'README.md' in (s.get('question') or '')"
tell "answer yes"
until_ "a chat on topic has the prompt" "any('topic' in (c.get('place') or '') and 'README.md' in (c.get('draft') or '') for c in s['chats']) and w['topic'].get('conflicts') == ['README.md']"
here "main is untouched" "[ \"\$(SGIT rev-parse main)\" = $MAIN ] && [ -z \"\$(SGIT status --porcelain)\" ]"
sleep 1; shot worktrees-conflict
on "printf 'both\n' > '$TREES/topic/README.md'"
tell "refresh"; sleep 2; tell "commit topic Merge main"
until_ "committed there and brought here" "w['topic'].get('operation') is None and w['topic']['changed'] == 0"
tell "merge_branch topic"
for _ in $(seq 40); do SGIT merge-base --is-ancestor topic main && break; sleep 0.5; done
here "then it merges without a question" "SGIT merge-base --is-ancestor topic main && grep -qx both '$SAMPLE/README.md'"

# 6. Deleting a branch here offers its worktree there.
on "mkdir -p '$TREES/topic/cache' && echo unsaved > '$TREES/topic/new.txt'"
tell "delete_branch topic"
until_ "deleting it offers the host's" "'topic' in (s.get('question') or '')"
tell "answer yes"
until_ "uncommitted work there asks again" "'uncommitted' in (s.get('question') or '')"
tell "answer no"; sleep 2
check "declining keeps it" "test -f '$TREES/topic/new.txt'"
on "rm '$TREES/topic/new.txt'"

# 7. Manage Host Worktrees.
on "mkdir -p '$TREES/main/cache' && head -c 100000 /dev/zero > '$TREES/main/cache/x' && head -c 100000 /dev/zero > '$TREES/topic/cache/x'"
tell "manage"
until_ "it lists both with sizes" "{m['branch'] for m in s.get('managed') or []} == {'main', 'topic'} and all((m.get('size') or 0) > 0 for m in s['managed'])"
echo "     $(value 's["managed"]')"
sleep 1; shot worktrees-manage
tell "clean topic"; until_ "cleaning asks" "'topic' in (s.get('question') or '')"
tell "answer yes"; for _ in $(seq 20); do on "test -e '$TREES/topic/cache'" || break; sleep 0.5; done
check "only its ignored files went" "! test -e '$TREES/topic/cache' && test -f '$TREES/topic/README.md' && test -f '$TREES/main/cache/x'"
tell "delete topic"; until_ "deleting asks" "(s.get('question') or '').startswith('Delete')"
tell "answer yes"; until_ "it's gone" "set(w) == {'main'}"
check "from the disk too" "! test -e '$TREES/topic' && test -d '$TREES/main'"
