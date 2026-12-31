#!/usr/bin/env bash
# Tasks on a host from the iPad simulator (-PreiPadBuildProbe): starts a build, quits the app while it runs, edits
# offline, relaunches into the same run with a stale diagnostic, commits and runs again, chooses what to do about edits
# on the host, stops a task, and checks that a project without a host still works. See ipad-build-probe.sh.
MARK="pre-ipad-simulator-build"
. "$(dirname "${BASH_SOURCE[0]}")/ipad-build-probe.sh"
HEAD_BEFORE="$(value 's["gitHead"]')"

# 1. The first run asks about the task, then about the host.
tell "run Check"
until_ "the task asks for trust" "s.get('prompt') == 'approve:Check'"
tell "approve"
until_ "the first use of the host asks" "s.get('review') == 'approve:main'"
accept_project
until_ "it started in main's worktree" "r['task:Check']['folder'] == '$TREES/main' and r['task:Check'].get('branch') == 'main' and 'BUILD_START' in r['task:Check']['output']"
RUN1_ID="$(value 'r["task:Check"]["runID"]')"

# 2. Quit while it runs, and edit offline.
xcrun simctl terminate booted "$ID"
printf '// offline local edit\nimport SwiftUI\n\n@main\nstruct App { let edited = true }\n' > "$SAMPLE/Sources/App.swift"
sleep 5
launch
until_ "the same run came back, its diagnostic stale" \
    "r['task:Check']['runID'] == '$RUN1_ID' and r['task:Check']['state'] == 'exited(0)' and any(p['isStale'] and p['line'] == 2 for p in r['task:Check']['problems'])"
tell "open_problem"
until_ "a stale diagnostic asks before it opens" "s.get('stalePrompt') == 'Sources/App.swift:2'"
tell "confirm_stale"
until_ "then it opens the local file" "s.get('stalePrompt') is None and (s.get('activeEntry') or '').endswith('Sources/App.swift')"
until_ "nothing was committed here" "s.get('gitHead') == '$HEAD_BEFORE' and s.get('gitModified') == ['Sources/App.swift']"

# 3. Uncommitted edits here: run without them, or commit them.
tell "rerun Check"
until_ "uncommitted edits ask" "s.get('review') == 'localEdits:Sources/App.swift'"
tell "choose runCommitted"
until_ "it ran without them" "s.get('review') is None and r['task:Check']['runID'] != '$RUN1_ID' and r['task:Check']['state'] == 'exited(0)' and 'edited = true' not in r['task:Check']['output']"
tell "rerun Check"
until_ "they ask again" "s.get('review') == 'localEdits:Sources/App.swift'"
tell "choose moveAndRun"
until_ "it moved them and ran them" "s.get('review') is None and s.get('gitModified') == [] and s['gitHead'] == '$HEAD_BEFORE' and r['task:Check']['state'] == 'exited(0)' and 'edited = true' in r['task:Check']['output']"
tell "commit main Edit the app"; until_ "committing there comes here" "s['gitHead'] != '$HEAD_BEFORE'"
check "the worktree is at the commit" "test \$(git -C '$TREES/main' rev-parse HEAD) = $(SGIT rev-parse HEAD) && test -z \"\$(git -C '$TREES/main' status --porcelain)\""

# 4. Edits on the host hold a new commit from here.
on "echo host-edit >> '$TREES/main/README.md'"
echo '// second' >> "$SAMPLE/Sources/App.swift"; SGIT commit -qam second
tell "refresh_files"; sleep 1; tell "rerun Check"
until_ "the host's edits ask" "s.get('review') == 'localCommits:second changes=README.md'"
RUN2_ID="$(value 'r["task:Check"]["runID"]')"
tell "decline"
until_ "declining runs nothing" "s.get('review') is None and r['task:Check']['runID'] == '$RUN2_ID'"
tell "rerun Check"
until_ "it asks again" "(s.get('review') or '').startswith('localCommits:')"
tell "choose runAsItIs"
until_ "it ran as the host has it" "s.get('review') is None and r['task:Check']['runID'] != '$RUN2_ID' and r['task:Check']['state'] == 'exited(0)'"
check "both sides stayed" "grep -q host-edit '$TREES/main/README.md' && ! grep -q second '$TREES/main/Sources/App.swift'"

# 5. Stop.
tell "run Slow"
until_ "Slow asks for trust" "s.get('prompt') == 'approve:Slow'"
tell "approve"
until_ "the commit is asked about" "(s.get('review') or '').startswith('localCommits:')"
tell "choose runAsItIs"
until_ "Slow started" "'SLOW_START' in r['task:Slow']['output']"
tell "stop Slow"
until_ "Stop ended it" "r['task:Slow']['state'] == 'stopped'"

# 6. Without a host.
HEAD_NOW="$(SGIT rev-parse HEAD)"
tell "remove_hosts"; sleep 1; tell "run Check"
until_ "local Git still works, and Run asks for a host" "s.get('gitHead') == '$HEAD_NOW' and s.get('prompt') == 'needsHost:Check'"
