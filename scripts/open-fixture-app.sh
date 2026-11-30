#!/usr/bin/env bash
# Opens "build/Pre Dev.app" for an app check that must never reach a real agent CLI:
#   scripts/open-fixture-app.sh <settings.json> [extra app arguments…]
# Quits a running Pre Dev first (never the human's Pre), launches with -PreAgentFixturesOnly YES
# and -PreSettingsPath, and confirms with ps that the running Pre Dev received both. Exits
# nonzero (and quits Pre Dev) otherwise. Afterwards bring it forward with System Events
# (`set frontmost of process "Pre Dev" to true`), never `tell application … to activate`,
# which can launch it without these arguments.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
settings=${1:?usage: scripts/open-fixture-app.sh <settings.json> [app arguments…]}
shift
[ -f "$settings" ] || { echo "No settings file at $settings" >&2; exit 2; }
quit_dev() { osascript -e 'tell application id "dev.ccui.pre.dev" to quit' >/dev/null 2>&1 || true; }
if pgrep -x "Pre Dev" >/dev/null; then
  quit_dev
  for _ in $(seq 20); do pgrep -x "Pre Dev" >/dev/null || break; sleep 0.5; done
  if pgrep -x "Pre Dev" >/dev/null; then echo "Pre Dev is still running (unsaved work?); quit it first." >&2; exit 1; fi
fi
open -n "build/Pre Dev.app" --args -PreAgentFixturesOnly YES -PreSettingsPath "$settings" "$@"
for _ in $(seq 40); do pid=$(pgrep -x "Pre Dev" | head -1 || true); [ -n "$pid" ] && break; sleep 0.25; done
[ -n "${pid:-}" ] || { echo "Pre Dev didn't start." >&2; exit 1; }
if [ "$(pgrep -x "Pre Dev" | wc -l | tr -d ' ')" != 1 ]; then
  echo "More than one Pre Dev is running; quitting." >&2; quit_dev; exit 1
fi
args=$(ps -o args= -p "$pid")
case "$args" in
  *"-PreAgentFixturesOnly YES"*"-PreSettingsPath $settings"*) echo "Pre Dev $pid running in fixture mode with $settings" ;;
  *) echo "Pre Dev $pid is missing the fixture arguments: $args" >&2; quit_dev; exit 1 ;;
esac
