#!/bin/sh
# A synthetic `agy acp` server that holds several sessions in one process, for the shared agent
# process (PLAN step 19d). It answers each line Pre writes as it arrives:
#   session/new → session fake-<pid>-<n>; session/resume → the given session
#   session/set_config_option → empty result
#   session/prompt → "Reply <n> from <pid> in <session>: <text>", then end_turn, except:
#     text with "wait"  → streams one chunk and waits for session/cancel (stopReason cancelled);
#                         with "late" too, the cancel is answered 0.4 s later, after one more chunk
#                         ("Late from <session>"), and a prompt for that session arriving before
#                         then is answered only after it, as a slow agent would;
#                         with "stuck" too, session/cancel is never answered (for cancelGrace tests)
#     text with "edit"  → asks session/request_permission, then replies with the chosen option
#     text with "crash" → exits 1
#     a prompt for a session that is waiting steers it: "Steered in <session>: <text>", then both
#     prompts end end_turn (the first one first), as agy's ACP server joins it to the running turn
# FAKE_AGY_LAUNCH_LOG gets one line per launch, FAKE_AGY_STDIN_LOG every line read.
set -eu
args="$*"
while [ "${1:-}" = "--gemini-dir" ]; do
  shift 2
done
case "${1:-}" in
  --version) echo '1.5.16 fixture'; exit ;;
  -p)
    if [ "${2:-}" = "/usage" ]; then
      echo "usage $$ $args" >> "${FAKE_AGY_LAUNCH_LOG:-/dev/null}"
      cat "$(dirname "$0")/antigravity-live-usage.json"
      exit 0
    fi
    exit 2 ;;
  models)
    echo "models $$" >> "${FAKE_AGY_LAUNCH_LOG:-/dev/null}"
    cat "$(dirname "$0")/antigravity-live-models.txt"
    exit 0 ;;
  acp) ;;
  *) exit 2 ;;
esac
log=${FAKE_AGY_STDIN_LOG:-/dev/null}
echo "launch $$" >> "${FAKE_AGY_LAUNCH_LOG:-/dev/null}"
field() { printf '%s' "$line" | sed -n "s/.*\"$1\":\"\([^\"]*\)\".*/\1/p"; }
say() { printf '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"%s","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"%s"}}}}\n' "$1" "$2"; }
done_turn() { printf '{"jsonrpc":"2.0","id":%s,"result":{"stopReason":"%s"}}\n' "$1" "$2"; }
sessions=0 replies=0 waiting_id= waiting_sid= asking_id= asking_sid= waiting_late= waiting_stuck= late_sid=
while IFS= read -r line; do
  printf '%s\n' "$line" >> "$log"
  id=$(printf '%s' "$line" | sed -n 's/^{"id":\([0-9]*\),.*/\1/p')
  case "$line" in
    '{"id":"p'*)
      option=$(field optionId)
      say "$asking_sid" "Answered ${option:-cancelled}."
      done_turn "$asking_id" end_turn
      asking_id= asking_sid= ;;
    *'"method":"initialize"'*)
      printf '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1,"agentCapabilities":{"loadSession":true}}}\n' ;;
    *'"method":"session/new"'*)
      sessions=$((sessions + 1))
      printf '{"jsonrpc":"2.0","id":%s,"result":{"sessionId":"fake-%s-%s"}}\n' "$id" "$$" "$sessions" ;;
    *'"method":"session/resume"'*)
      printf '{"jsonrpc":"2.0","id":%s,"result":{}}\n' "$id" ;;
    *'"method":"session/set_config_option"'*)
      printf '{"jsonrpc":"2.0","id":%s,"result":{"configOptions":[{"id":"%s","currentValue":"%s"}]}}\n' "$id" "$(field configId)" "$(field value)" ;;
    *'"method":"session/cancel"'*)
      sid=$(field sessionId)
      if [ "$sid" = "$waiting_sid" ]; then
        if [ -n "$waiting_stuck" ]; then
          waiting_id= waiting_sid= waiting_stuck=
        elif [ -n "$waiting_late" ]; then
          ( sleep 0.4; say "$sid" "Late from ${sid}"; done_turn "$waiting_id" cancelled ) &
          late_sid=$sid
          waiting_id= waiting_sid= waiting_late=
        else
          done_turn "$waiting_id" cancelled
          waiting_id= waiting_sid= waiting_late=
        fi
      fi ;;
    *'"method":"session/prompt"'*)
      sid=$(field sessionId)
      text=$(field text)
      if [ -n "$waiting_sid" ] && [ "$sid" = "$waiting_sid" ]; then
        say "$sid" "Steered in $sid: $text"
        done_turn "$waiting_id" end_turn
        done_turn "$id" end_turn
        waiting_id= waiting_sid= waiting_late= waiting_stuck=
        continue
      fi
      if [ "$sid" = "$late_sid" ]; then sleep 0.6; late_sid=; fi
      case "$text" in
        *crash*) exit 1 ;;
        *wait*)
          say "$sid" "Working in ${sid}…"; waiting_id=$id waiting_sid=$sid
          case "$text" in *late*) waiting_late=1 ;; *stuck*) waiting_stuck=1 ;; esac ;;
        *edit*)
          asking_id=$id asking_sid=$sid
          printf '{"jsonrpc":"2.0","id":"p%s","method":"session/request_permission","params":{"sessionId":"%s","toolCall":{"toolCallId":"c%s","name":"write_file","kind":"edit","title":"Write hello.txt","locations":[{"path":"hello.txt"}]},"options":[{"optionId":"allow","kind":"allow_once"},{"optionId":"deny","kind":"reject_once"}]}}\n' "$id" "$sid" "$id" ;;
        *)
          replies=$((replies + 1))
          say "$sid" "Reply $replies from $$ in $sid: $text"
          done_turn "$id" end_turn ;;
      esac ;;
  esac
done
