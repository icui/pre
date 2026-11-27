#!/bin/sh
# A synthetic persistent `claude -p --input-format stream-json` process holding one session, for
# Claude's long-lived process per chat (PLAN step 19d). Message shapes follow
# claude-live-approval-edit.jsonl and claude-live-resume.jsonl (Claude Code 2.1.329). It answers
# each line Pre writes as it arrives and keeps running until stdin closes:
#   initialize control_request → control_response success
#   user message → system init (session fake-<pid>, or the --resume id), then
#     "Reply <n> from <pid> in <session>: <text>" as a text delta and a success result, except:
#     text with "wait"  → streams one delta and never finishes (Stop terminates the process)
#     text with "ask"   → a can_use_tool control_request for Bash `echo hi`; the host's
#                         control_response gets "Answered <behavior>." and a result
#     text with "crash" → exits 1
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
prev=
for arg in "$@"; do
  [ "$prev" = "--resume" ] && sid=$arg
  prev=$arg
done
text_delta() { printf '{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"%s"}},"session_id":"%s","api_message_id":"msg-%s"}\n' "$1" "$sid" "$n"; }
result() { printf '{"type":"result","subtype":"success","is_error":false,"result":"%s","session_id":"%s"}\n' "$1" "$sid"; }
n=0 dying=
while IFS= read -r line; do
  printf '%s\n' "$line" >> "$log"
  case "$line" in
    *'"subtype":"initialize"'*)
      printf '{"type":"control_response","response":{"subtype":"success","request_id":"pre-init","response":{"commands":[]}}}\n' ;;
    *'"type":"control_response"'*)
      behavior=$(printf '%s' "$line" | sed -n 's/.*"behavior":"\([a-z]*\)".*/\1/p')
      text_delta "Answered ${behavior}."
      result "Answered ${behavior}." ;;
    *'"type":"user"'*)
      [ -n "$dying" ] && exit 0
      n=$((n + 1))
      text=$(printf '%s' "$line" | sed -n 's/.*"content":"\([^"]*\)".*/\1/p')
      printf '{"type":"system","subtype":"init","cwd":"%s","session_id":"%s","model":"claude-fake","permissionMode":"default"}\n' "$PWD" "$sid"
      case "$text" in
        *crash*) exit 1 ;;
        *'exit next'*)
          dying=1
          text_delta "Reply ${n} from $$ in ${sid}: ${text}"
          result "Reply ${n} from $$ in ${sid}: ${text}" ;;
        *wait*) text_delta "Waiting in ${sid}" ;;
        *ask*)
          printf '{"type":"control_request","request_id":"perm-%s","request":{"subtype":"can_use_tool","tool_name":"Bash","input":{"command":"echo hi"},"tool_use_id":"tu-%s"}}\n' "$n" "$n" ;;
        *)
          text_delta "Reply ${n} from $$ in ${sid}: ${text}"
          result "Reply ${n} from $$ in ${sid}: ${text}" ;;
      esac ;;
  esac
done
