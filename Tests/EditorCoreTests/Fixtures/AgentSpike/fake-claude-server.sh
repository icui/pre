#!/bin/sh
# A synthetic persistent `claude -p --input-format stream-json` process holding one session, for
# Claude's long-lived process per chat (PLAN step 19d). Message shapes follow
# claude-live-approval-edit.jsonl and claude-live-resume.jsonl (Claude Code 2.1.329). It answers
# each line Pre writes as it arrives and keeps running until stdin closes:
#   initialize control_request → control_response success, listing one model
#   get_usage control_request → claude-live-get-usage.jsonl with the request's id
#   set_model / set_permission_mode control_request → control_response success, or an error with
#     FAKE_CLAUDE_REFUSE_SWITCH
#   user message → system init (session fake-<pid>, or the --resume id), then
#     "Reply <n> from <pid> in <session>: <text>" as a text delta and a success result (content
#     with images adds " (<count> images)" to the text), except:
#     text with "wait"  → streams one delta and waits; an interrupt control_request gets a
#                         success response, a late "Late from <session>" delta, the
#                         "[Request interrupted by user]" line and an error_during_execution
#                         result, as in claude-live-persistent-stop.jsonl, unless
#                         FAKE_CLAUDE_IGNORE_INTERRUPT is set; FAKE_CLAUDE_INTERRUPT_DELAY seconds
#                         pass before the response and again before the result
#     text with "slow"  → waits a second before system init (then as "wait")
#     text with "ask"   → a can_use_tool control_request for Bash `echo hi`; the host's
#                         control_response gets "Answered <behavior>." and a result
#     text with "question" → a can_use_tool control_request for AskUserQuestion with single-select
#                         and multi-select questions; the host's control_response gets the answers
#                         back as a reply and a result
#     text with "background" → replies, and FAKE_CLAUDE_BACKGROUND (3) seconds later (background_tasks_changed in
#                         between) starts a turn by itself, as in claude-live-background-task.jsonl:
#                         "Background done in <session>", or with "then ask" a Bash can_use_tool
#     text with "crash" → exits 1
#     text with "later" → waits three seconds, then replies as usual (a turn that ends while
#                         the chat is hidden, for the unread badge)
#     text with "plan_submit" and "step <id> is finished" → starts the `pre-mcp` from
#                         --mcp-config and proposes marking <id> done plus a log entry (step 19h's
#                         post-turn action), then replies with the server's answer
#     text with "edit files" → really edits the working folder like an agent would: an Edit
#                         tool on notes.txt (line 3 replaced), a Write tool creating docs/summary.md,
#                         and a Bash command appending to config.txt (no edit event, so Pre only
#                         observes it), each with its tool_use and tool_result lines (step 20b)
#     text with "exit next" → replies, then exits 0 without output on the next message (a
#                         process that died while idle, before the message reached it)
# FAKE_CLAUDE_LAUNCH_LOG gets "launch <pid> <args>" per launch and "exit <pid>" when it ends,
# FAKE_CLAUDE_STDIN_LOG every line read.
set -eu
case "${1:-}" in
  --version) echo '2.1.329 (fake-claude-server)'; exit ;;
esac
launch_log=${FAKE_CLAUDE_LAUNCH_LOG:-/dev/null}
echo "launch $$ $*" >> "$launch_log"
trap 'echo "exit $$" >> "$launch_log"' EXIT
trap 'exit 143' TERM
log=${FAKE_CLAUDE_STDIN_LOG:-/dev/null}
sid="fake-$$"
prev= mcp_config=
for arg in "$@"; do
  [ "$prev" = "--resume" ] && sid=$arg
  [ "$prev" = "--mcp-config" ] && mcp_config=$arg
  prev=$arg
done
# Proposes "<step> done" and a log entry through the `pre` server in $mcp_config; prints its reply text.
propose_done() {
  /usr/bin/python3 -I - "$mcp_config" "$1" <<'PY'
import json, os, subprocess, sys
server = json.loads(sys.argv[1])["mcpServers"]["pre"]
step = sys.argv[2]
lines = [
    {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-06-18"}},
    {"jsonrpc": "2.0", "method": "notifications/initialized"},
    {"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {"name": "plan_submit", "arguments": {
        "summary": "Finish step " + step,
        "operations": [
            {"op": "setStepStatus", "id": step, "status": "done"},
            {"op": "addLogEntry", "title": "Finished step " + step, "stepIDs": [step],
             "body": "Fixture agent: changed nothing real; checked with the fake server."}]}}},
]
out = subprocess.run([server["command"]] + server["args"], input="".join(json.dumps(l) + "\n" for l in lines),
                     capture_output=True, text=True, env={**os.environ, **server.get("env", {})}).stdout
reply = json.loads(out.splitlines()[-1])["result"]["content"][0]["text"]
print(reply.replace("\\", " ").replace('"', "'").replace("\n", " "))
PY
}
text_delta() { printf '{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"%s"}},"session_id":"%s","api_message_id":"msg-%s"}\n' "$1" "$sid" "$n"; }
result() { printf '{"type":"result","subtype":"success","is_error":false,"result":"%s","session_id":"%s"}\n' "$1" "$sid"; }
n=0 dying= waiting=
while IFS= read -r line; do
  printf '%s\n' "$line" >> "$log"
  case "$line" in
    *'"subtype":"initialize"'*)
      printf '{"type":"control_response","response":{"subtype":"success","request_id":"pre-init","response":{"commands":[],"models":[{"value":"opus","displayName":"Fixture Opus","description":"","supportsEffort":true,"supportedEffortLevels":["low","high"]}]}}}\n' ;;
    *'"subtype":"get_usage"'*)
      rid=$(printf '%s' "$line" | sed -n 's/.*"request_id":"\([^"]*\)".*/\1/p')
      sed "s/\"request_id\":\"usage-1\"/\"request_id\":\"$rid\"/" "$(dirname "$0")/claude-live-get-usage.jsonl" ;;
    *'"subtype":"interrupt"'*)
      rid=$(printf '%s' "$line" | sed -n 's/.*"request_id":"\([^"]*\)".*/\1/p')
      [ -n "${FAKE_CLAUDE_IGNORE_INTERRUPT:-}" ] && continue
      delay=${FAKE_CLAUDE_INTERRUPT_DELAY:-0}
      sleep "$delay"
      printf '{"type":"control_response","response":{"subtype":"success","request_id":"%s","response":{"still_queued":[]}}}\n' "$rid"
      if [ -n "$waiting" ]; then
        waiting=
        sleep "$delay"
        text_delta "Late from ${sid}"
        printf '{"type":"user","message":{"role":"user","content":[{"type":"text","text":"[Request interrupted by user]"}]},"session_id":"%s"}\n' "$sid"
        printf '{"type":"result","subtype":"error_during_execution","is_error":true,"result":"Interrupted","session_id":"%s"}\n' "$sid"
      fi ;;
    *'"subtype":"set_model"'*|*'"subtype":"set_permission_mode"'*)
      rid=$(printf '%s' "$line" | sed -n 's/.*"request_id":"\([^"]*\)".*/\1/p')
      mode=$(printf '%s' "$line" | sed -n 's/.*"mode":"\([^"]*\)".*/\1/p')
      if [ -n "${FAKE_CLAUDE_REFUSE_SWITCH:-}" ]; then
        printf '{"type":"control_response","response":{"subtype":"error","request_id":"%s","error":"refused"}}\n' "$rid"
      else
        printf '{"type":"control_response","response":{"subtype":"success","request_id":"%s","response":{"mode":"%s"}}}\n' "$rid" "$mode"
      fi ;;
    *'"type":"control_response"'*)
      behavior=$(printf '%s' "$line" | sed -n 's/.*"behavior":"\([a-z]*\)".*/\1/p')
      waiting=
      case "$line" in
        *'"answers":'*)
          summary=$(/usr/bin/python3 -I -c 'import json,sys; d=json.loads(sys.argv[1]); a=d.get("response",{}).get("response",{}).get("updatedInput",{}).get("answers",{}); print("; ".join(f"{k}={v}" for k,v in sorted(a.items())))' "$line" 2>/dev/null || echo "")
          text_delta "Got answers (${behavior}): ${summary}"
          result "Got answers (${behavior}): ${summary}" ;;
        *)
          text_delta "Answered ${behavior}."
          result "Answered ${behavior}." ;;
      esac ;;
    *'"type":"user"'*)
      [ -n "$dying" ] && exit 0
      n=$((n + 1))
      text=$(printf '%s' "$line" | sed -n 's/.*"content":"\([^"]*\)".*/\1/p')
      # Content with pasted images is an array: take its text block and say how many images came.
      case "$line" in *'"content":['*)
        images=$(printf '%s' "$line" | grep -o '"type":"image"' | wc -l | tr -d ' ')
        text="$(printf '%s' "$line" | sed -n 's/.*"text":"\([^"]*\)","type":"text".*/\1/p') (${images} images)" ;;
      esac
      case "$text" in *slow*) sleep 1 ;; esac
      printf '{"type":"system","subtype":"init","cwd":"%s","session_id":"%s","model":"claude-fake","permissionMode":"default"}\n' "$PWD" "$sid"
      case "$text" in
        *crash*) exit 1 ;;
        *background*)
          tasks() { printf '{"type":"system","subtype":"background_tasks_changed","tasks":[%s],"session_id":"%s"}\n' "$1" "$sid"; }
          tasks '{"task_id":"b1","task_type":"local_bash","description":"Sleep"}'
          text_delta "Started."
          result "Started."
          (
            trap - EXIT TERM
            sleep ${FAKE_CLAUDE_BACKGROUND:-3}
            tasks ''
            n="$n-wake"
            printf '{"type":"system","subtype":"init","cwd":"%s","session_id":"%s","model":"claude-fake","permissionMode":"default"}\n' "$PWD" "$sid"
            case "$text" in
              *'then ask'*) printf '{"type":"control_request","request_id":"perm-%s","request":{"subtype":"can_use_tool","tool_name":"Bash","input":{"command":"echo hi"},"tool_use_id":"tu-%s"}}\n' "$n" "$n" ;;
              *)
                text_delta "Background done in ${sid}"
                sleep 1
                result "Background done in ${sid}" ;;
            esac
          ) & ;;
        *'exit next'*)
          dying=1
          text_delta "Reply ${n} from $$ in ${sid}: ${text}"
          result "Reply ${n} from $$ in ${sid}: ${text}" ;;
        *later*)
          sleep 3
          text_delta "Reply ${n} from $$ in ${sid}: ${text}"
          result "Reply ${n} from $$ in ${sid}: ${text}" ;;
        *wait*|*slow*) waiting=1; text_delta "Waiting in ${sid}" ;;
        *plan_submit*)
          step=$(printf '%s' "$text" | sed -n 's/.*step \([^ ]*\) is finished.*/\1/p')
          answer=$(propose_done "$step" 2>&1 || echo "pre-mcp failed")
          text_delta "$answer"
          result "$answer" ;;
        *'edit files'*)
          tool() { printf '{"type":"assistant","message":{"id":"msg-%s-%s","type":"message","role":"assistant","content":[{"type":"tool_use","id":"tu-%s-%s","name":"%s","input":%s}]},"session_id":"%s"}\n' "$n" "$1" "$n" "$1" "$2" "$3" "$sid"; }
          done_tool() { printf '{"type":"user","message":{"role":"user","content":[{"tool_use_id":"tu-%s-%s","type":"tool_result","content":"%s"}]},"session_id":"%s"}\n' "$n" "$1" "$2" "$sid"; }
          tool 1 Edit "{\"file_path\":\"$PWD/notes.txt\",\"old_string\":\"x\",\"new_string\":\"y\"}"
          [ -f notes.txt ] && sed '3s/.*/line 3 (edited by the agent)/' notes.txt > notes.txt.new && mv notes.txt.new notes.txt
          done_tool 1 "The file notes.txt has been updated successfully."
          tool 2 Write "{\"file_path\":\"$PWD/docs/summary.md\",\"content\":\"x\"}"
          mkdir -p docs && printf '# Summary\n\nWritten by the fixture agent.\n' > docs/summary.md
          done_tool 2 "File created successfully at: docs/summary.md"
          tool 3 Bash '{"command":"echo retries=3 >> config.txt","description":"Append a setting"}'
          echo 'retries=3' >> config.txt
          done_tool 3 ""
          text_delta "Edited notes.txt, wrote docs/summary.md and appended to config.txt."
          result "Edited three files." ;;
        *question*)
          waiting=1
          printf '{"type":"control_request","request_id":"ask-%s","request":{"subtype":"can_use_tool","tool_name":"AskUserQuestion","input":{"title":"Clarify before editing","questions":[{"header":"Storage","question":"Which storage backend should we use?","multiSelect":false,"options":[{"label":"SQLite (Recommended)","description":"Embedded local database"},{"label":"JSON files","description":"Simple human-readable files"}]},{"header":"Extras","question":"Which features should be included?","multiSelect":true,"options":[{"label":"Search","description":"Full-text search"},{"label":"Export","description":"Export to Markdown"}]}]},"tool_use_id":"tu-ask-%s"}}\n' "$n" "$n" ;;
        *ask*)
          waiting=1
          printf '{"type":"control_request","request_id":"perm-%s","request":{"subtype":"can_use_tool","tool_name":"Bash","input":{"command":"echo hi"},"tool_use_id":"tu-%s"}}\n' "$n" "$n" ;;
        *)
          now=$(date +%s)
          r5=$((now + 7200))
          r7=$((now + 172800))
          printf '{"type":"rate_limit_event","rate_limit_info":{"status":"allowed","resetsAt":%s,"rateLimitType":"five_hour","unifiedWindows":{"five_hour":{"utilization":0.42,"resetsAt":%s,"status":"allowed"},"seven_day":{"utilization":0.61,"resetsAt":%s,"status":"allowed"}}},"session_id":"%s"}\n' "$r5" "$r5" "$r7" "$sid"
          text_delta "Reply ${n} from $$ in ${sid}: ${text}"
          result "Reply ${n} from $$ in ${sid}: ${text}" ;;
      esac ;;
  esac
done
