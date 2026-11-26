#!/bin/sh
# Stands in for the `claude` CLI in tests and in build/Pre.app checks (never the real CLI).
# `fake-claude.sh -p ...` replays a recorded stream-json fixture line by line:
#   FAKE_CLAUDE_FIXTURE  fixture to replay (default: claude-missing-login.jsonl beside this script)
#   FAKE_CLAUDE_ARGS_LOG file that receives each run's arguments, one per line, then "--end--"
#   FAKE_CLAUDE_DELAY    seconds between lines (default 0.02)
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
status=0
while IFS= read -r line || [ -n "$line" ]; do
  printf '%s\n' "$line"
  sleep "$delay"
done < "$fixture"
case "$fixture" in *missing-login*) status=1 ;; esac
exit $status
