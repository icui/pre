#!/bin/sh
# Stands in for the `claude` CLI in tests and in build/Pre.app checks (never the real CLI).
# `fake-claude.sh -p ...` replays a recorded stream-json fixture line by line:
#   FAKE_CLAUDE_FIXTURE  fixture to replay (default: claude-missing-login.jsonl beside this script)
#   FAKE_CLAUDE_ARGS_LOG file that receives each run's arguments, one per line, then "--end--"
#   FAKE_CLAUDE_DELAY    seconds between lines (default 0.02)
#   FAKE_CLAUDE_STDIN_LOG file that receives every stdin line (interactive mode)
# With `--input-format stream-json` it reads the initialize request and user message from stdin
# first, waits for a `control_response` line after each `control_request` it replays, and after
# the fixture waits for stdin to close, like the real CLI waiting for more input.
# `fake-claude.sh auth login` prints a note instead of signing in.
here=$(cd "$(dirname "$0")" && pwd)
if [ "$1" = "auth" ]; then
  echo "fake-claude: pretending to run 'claude auth $2' (nothing was signed in)."
  exit 0
fi
if [ -n "$FAKE_CLAUDE_ARGS_LOG" ]; then
  for arg in "$@"; do printf '%s\n' "$arg" >> "$FAKE_CLAUDE_ARGS_LOG"; done
  echo "--end--" >> "$FAKE_CLAUDE_ARGS_LOG"
fi
fixture=${FAKE_CLAUDE_FIXTURE:-$here/claude-missing-login.jsonl}
delay=${FAKE_CLAUDE_DELAY:-0.02}
echo "fake-claude: replaying $(basename "$fixture")" >&2
interactive=0
for arg in "$@"; do [ "$arg" = "--input-format" ] && interactive=1; done
stdin_log=${FAKE_CLAUDE_STDIN_LOG:-/dev/null}
take_input() {
  IFS= read -r input <&3 || return 1
  printf '%s\n' "$input" >> "$stdin_log"
}
status=0
exec 3<&0
if [ $interactive = 1 ]; then
  take_input  # initialize
  take_input  # user message
fi
while IFS= read -r line || [ -n "$line" ]; do
  printf '%s\n' "$line"
  case "$line" in
    '{"type":"control_request"'*) [ $interactive = 1 ] && take_input ;;
  esac
  sleep "$delay"
done < "$fixture"
if [ $interactive = 1 ]; then
  while take_input; do :; done
fi
case "$fixture" in *missing-login*) status=1 ;; esac
exit $status
