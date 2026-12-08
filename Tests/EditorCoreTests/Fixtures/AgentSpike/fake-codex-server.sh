#!/bin/sh
# A synthetic `codex app-server` that holds several threads in one process, for the shared agent
# process (PLAN step 19d). Message shapes follow codex-appserver-approval.jsonl (codex-cli
# 0.171.0). It answers each line Pre writes as it arrives:
#   skills/extraRoots/set → {}
#   thread/start → thread fake-<pid>-<n>; thread/resume → the given thread
#   turn/start → turn t<n>, then "Reply <n> from <pid> in <thread>: <text>" and turn/completed, except:
#     text with "wait"  → streams one delta and waits for turn/interrupt (status interrupted);
#                         with "late" too, that turn/completed comes only when the thread's next
#                         turn/start arrives, before its reply, as a slow interrupt would
#   FAKE_CODEX_INIT_ERROR_ONCE names a file: while it exists, initialize fails (and the file goes)
#     text with "run"   → asks item/commandExecution/requestApproval, then replies "Answered <decision>."
#     text with "crash" → exits 1
#   turn/steer on the waiting turn → "Steered in <thread>: <text>", then that turn completes
# FAKE_CODEX_LAUNCH_LOG gets one line per launch, FAKE_CODEX_STDIN_LOG every line read.
set -eu
case "${1:-}" in
  --version) echo 'codex-cli 0.171.0 fixture'; exit ;;
  app-server) ;;
  *) exit 2 ;;
esac
log=${FAKE_CODEX_STDIN_LOG:-/dev/null}
echo "launch $$ $*" >> "${FAKE_CODEX_LAUNCH_LOG:-/dev/null}"
field() { printf '%s' "$line" | sed -n "s/.*\"$1\":\"\([^\"]*\)\".*/\1/p"; }
reply() { printf '{"id":%s,"result":%s}\n' "$1" "$2"; }
delta() { printf '{"method":"item/agentMessage/delta","params":{"threadId":"%s","turnId":"%s","itemId":"m%s","delta":"%s"}}\n' "$1" "$2" "$2" "$3"; }
message() { printf '{"method":"item/completed","params":{"threadId":"%s","turnId":"%s","item":{"type":"agentMessage","id":"m%s","text":"%s"}}}\n' "$1" "$2" "$2" "$3"; }
completed() { printf '{"method":"turn/completed","params":{"threadId":"%s","turn":{"id":"%s","items":[],"status":"%s","error":null}}}\n' "$1" "$2" "$3"; }
threads=0 turns=0 replies=0 requests=0 waiting_tid= waiting_turn= asking_tid= asking_turn= waiting_late= late_tid= late_turn=
while IFS= read -r line; do
  printf '%s\n' "$line" >> "$log"
  id=$(printf '%s' "$line" | sed -n 's/^{"id":\([0-9]*\),.*/\1/p')
  case "$line" in
    *'"method":'*) ;;
    *'"result":{"decision":'*)
      decision=$(field decision)
      printf '{"method":"serverRequest/resolved","params":{"threadId":"%s","requestId":%s}}\n' "$asking_tid" "$id"
      message "$asking_tid" "$asking_turn" "Answered ${decision}."
      completed "$asking_tid" "$asking_turn" completed
      asking_tid= asking_turn=
      continue ;;
    *) continue ;;
  esac
  case "$line" in
    *'"method":"initialize"'*)
      once=${FAKE_CODEX_INIT_ERROR_ONCE:-}
      if [ -n "$once" ] && [ -f "$once" ]; then
        rm -f "$once"
        printf '{"id":%s,"error":{"code":-32603,"message":"fake init failure"}}\n' "$id"
        continue
      fi
      reply "$id" '{"userAgent":"fake-codex/0.171.0","platformOs":"macos"}' ;;
    *'"method":"initialized"'*) ;;
    *'"method":"skills/extraRoots/set"'*)
      reply "$id" '{}' ;;
    *'"method":"skills/list"'*)
      reply "$id" '{"data":[{"cwd":"/tmp","errors":[],"skills":[{"name":"fake-codex-skill","description":"Only Codex loads this","path":"/tmp/fake-codex-skill/SKILL.md","enabled":true,"scope":"user","pluginId":"fake-plugin@fake-market"}]}]}' ;;
    *'"method":"account/rateLimits/read"'*)
      now=$(date +%s)
      r5=$((now + 7200))
      r7=$((now + 172800))
      reply "$id" "{\"rateLimits\":{\"primary\":{\"usedPercent\":35,\"windowDurationMins\":300,\"resetsAt\":${r5}},\"secondary\":{\"usedPercent\":58,\"windowDurationMins\":10080,\"resetsAt\":${r7}}}}" ;;
    *'"method":"thread/start"'*)
      threads=$((threads + 1))
      tid="fake-$$-${threads}"
      reply "$id" "{\"thread\":{\"id\":\"${tid}\"},\"model\":\"gpt-fake\",\"approvalPolicy\":\"$(field approvalPolicy)\",\"sandbox\":\"$(field sandbox)\"}"
      printf '{"method":"thread/started","params":{"thread":{"id":"%s"}}}\n' "$tid" ;;
    *'"method":"thread/resume"'*)
      tid=$(field threadId)
      reply "$id" "{\"thread\":{\"id\":\"${tid}\"},\"model\":\"gpt-fake\"}" ;;
    *'"method":"turn/interrupt"'*)
      tid=$(field threadId)
      reply "$id" '{}'
      if [ "$tid" = "$waiting_tid" ]; then
        if [ -n "$waiting_late" ]; then late_tid=$waiting_tid late_turn=$waiting_turn
        else completed "$waiting_tid" "$waiting_turn" interrupted; fi
        waiting_tid= waiting_turn= waiting_late=
      fi ;;
    *'"method":"turn/steer"'*)
      tid=$(field threadId)
      text=$(field text)
      if [ "$tid" = "$waiting_tid" ]; then
        reply "$id" "{\"turnId\":\"${waiting_turn}\"}"
        message "$tid" "$waiting_turn" "Steered in ${tid}: ${text}"
        completed "$tid" "$waiting_turn" completed
        waiting_tid= waiting_turn=
      else
        printf '{"id":%s,"error":{"code":-32600,"message":"no active turn"}}\n' "$id"
      fi ;;
    *'"method":"turn/start"'*)
      tid=$(field threadId)
      text=$(field text)
      turns=$((turns + 1))
      turn="t${turns}"
      if [ "$tid" = "$late_tid" ]; then completed "$late_tid" "$late_turn" interrupted; late_tid= late_turn=; fi
      reply "$id" "{\"turn\":{\"id\":\"${turn}\",\"items\":[],\"status\":\"inProgress\",\"error\":null}}"
      printf '{"method":"turn/started","params":{"threadId":"%s","turn":{"id":"%s","status":"inProgress"}}}\n' "$tid" "$turn"
      case "$text" in
        *crash*) exit 1 ;;
        *wait*)
          delta "$tid" "$turn" "Working in ${tid}…"; waiting_tid=$tid waiting_turn=$turn
          case "$text" in *late*) waiting_late=1 ;; esac ;;
        *run*)
          asking_tid=$tid asking_turn=$turn
          printf '{"method":"item/started","params":{"threadId":"%s","turnId":"%s","item":{"type":"commandExecution","id":"c%s","command":"/bin/zsh -lc '"'"'echo hi'"'"'","status":"inProgress"}}}\n' "$tid" "$turn" "$turn"
          printf '{"method":"item/commandExecution/requestApproval","id":%s,"params":{"threadId":"%s","turnId":"%s","itemId":"c%s","command":"/bin/zsh -lc '"'"'echo hi'"'"'","cwd":"/tmp","availableDecisions":["accept","acceptForSession","decline","cancel"]}}\n' "$requests" "$tid" "$turn" "$turn"
          requests=$((requests + 1)) ;;
        *)
          replies=$((replies + 1))
          delta "$tid" "$turn" "Reply ${replies}"
          message "$tid" "$turn" "Reply ${replies} from $$ in ${tid}: ${text}"
          completed "$tid" "$turn" completed ;;
      esac ;;
  esac
done
