#!/usr/bin/env bash
# Attaches a host's diff, an unsaved selection and a failed task to a chat in the iPad simulator, inspects what was
# captured, and removes and reuses them. No agent runs. See ipad-build-probe.sh.
MARK="pre-ipad-simulator-context"
. "$(dirname "${BASH_SOURCE[0]}")/ipad-build-probe.sh"
P="{x['title']: x for x in s['chats'][-1]['pinned']}"
shown() { until_ "$1 is suggested" "any('$2' in t for t in s['chats'][-1]['suggested'])"; }

tell "run Fail"; until_ "the task asks for trust" "s.get('prompt') == 'approve:Fail'"
tell "approve"; until_ "the first use of the host asks" "s.get('review') == 'approve:main'"
accept_project; until_ "the task failed" "r['task:Fail']['state'] == 'exited(3)'"
tell "run Long"; until_ "the long task asks for trust" "s.get('prompt') == 'approve:Long'"; tell "approve"; until_ "the long task ran" "r['task:Long']['state'] == 'exited(0)'"
on "echo 'from the host' >> '$TREES/main/README.md'"
tell "refresh"; tell "new_chat"; until_ "a chat" "len(s['chats']) == 1"

tell "context_show diff main README.md"; until_ "the host's diff is beside the chat" "'branch-diff' in (s.get('activeEntry') or '') and any('README.md' in t for t in s['chats'][-1]['suggested'])"; sleep 2; tell "context_attach"
until_ "it has the host's line and source" "any('+from the host' in x['text'] and 'probe · branch main · uncommitted changes since' in x['origin'] for x in $P.values())"
tell "context_show file Sources/App.swift"; shown "the file" "App.swift"
tell "context_edit Sources/App.swift // unsaved line"; shown "the selection" "App.swift:1"; tell "context_attach"
until_ "only the unsaved line was captured" "$P['App.swift:1']['text'] == '// unsaved line' and 'iPad · branch main at' in $P['App.swift:1']['origin'] and 'unsaved edits' in $P['App.swift:1']['origin']"
here "the file on disk is unchanged" "! grep -q unsaved '$SAMPLE/Sources/App.swift'"
tell "context_show task Fail"; shown "the task" "Build · Fail"; tell "context_attach"
until_ "the failure, its command and host were captured" "'failed with exit code 3' in $P['Build · Fail']['text'] and 'broken on purpose' in $P['Build · Fail']['text'] and 'probe · branch main · snapshot' in $P['Build · Fail']['origin']"
sleep 1; shot chat-context
value 's["chats"][-1]["pinned"]' | sed 's/^/     /'

tell "start_chat hello"; until_ "all three went with the message" "len(s['chats'][-1]['sent']) >= 3"
for item in README.md App.swift:1 Fail; do
    tell "context_remove $item"; until_ "$item is removed" "not any('$item' in t for t in $P)"
    tell "context_reuse $item"; until_ "$item is used again" "sum('$item' in t for t in $P) == 1 and len($P) == 3"
done
tell "context_remove App.swift:1"; until_ "the excerpt is removed" "len($P) == 2"
tell "context_add file Sources/App.swift"; until_ "the whole unsaved file" "'// unsaved line' in $P['App.swift']['text'] and 'struct App' in $P['App.swift']['text']"
tell "context_save Sources/App.swift"; here "the file is saved" "for _ in 1 2 3 4 5 6 7 8 9 10; do grep -q unsaved '$SAMPLE/Sources/App.swift' && break; sleep 0.5; done; grep -q unsaved '$SAMPLE/Sources/App.swift'"
tell "context_add file Sources/App.swift"; until_ "the saved file's source is current" "sum(x['title'] == 'App.swift' for x in s['chats'][-1]['pinned']) == 1 and 'unsaved edits' not in $P['App.swift']['origin']"
tell "context_show hosttext main README.md"; shown "the host's text" "Remote File · README.md"; sleep 2; tell "context_attach"
until_ "Remote File attaches the text, not the diff" "'# Sample' in $P['Remote File · README.md']['text'] and 'from the host' in $P['Remote File · README.md']['text'] and 'Diff:' not in $P['Remote File · README.md']['text']"
tell "context_add task Long"; until_ "a long command leaves room for the output" "'after a long command' in $P['Build · Long']['text'] and len($P['Build · Long']['text']) < 12100"
tell "context_add changes"; until_ "Changes lists the host's file" "any(t.startswith('Uncommitted Changes') and 'M README.md' in x['text'] for t, x in $P.items())"
tell "context_add folder"; until_ "the folder" "any('- Sources/' in x['text'] and 'Containers' not in x['text'] for x in $P.values())"
tell "context_add commit"; until_ "a commit" "any(t.startswith('Commit ') and 'Author: Probe' in x['text'] for t, x in $P.items())"
