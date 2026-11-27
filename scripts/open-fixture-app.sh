#!/usr/bin/env bash
# Opens build/Pre.app for an app check that must never reach a real agent CLI:
#   scripts/open-fixture-app.sh <settings.json> [extra app arguments…]
# Quits a running Pre first, launches with -PreAgentFixturesOnly YES and -PreSettingsPath, and
# confirms with ps that the running Pre received both. Exits nonzero (and quits Pre) otherwise.
# Afterwards bring Pre forward with System Events (`set frontmost of process "Pre" to true`),
# never `tell application "Pre" to activate`, which can launch it without these arguments.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
settings=${1:?usage: scripts/open-fixture-app.sh <settings.json> [app arguments…]}
shift
[ -f "$settings" ] || { echo "No settings file at $settings" >&2; exit 2; }
if pgrep -x Pre >/dev/null; then
  osascript -e 'tell application "Pre" to quit' >/dev/null 2>&1 || true
  for _ in $(seq 20); do pgrep -x Pre >/dev/null || break; sleep 0.5; done
  if pgrep -x Pre >/dev/null; then echo "Pre is still running (unsaved work?); quit it first." >&2; exit 1; fi
fi
open -n build/Pre.app --args -PreAgentFixturesOnly YES -PreSettingsPath "$settings" "$@"
for _ in $(seq 40); do pid=$(pgrep -x Pre | head -1 || true); [ -n "$pid" ] && break; sleep 0.25; done
[ -n "${pid:-}" ] || { echo "Pre didn't start." >&2; exit 1; }
if [ "$(pgrep -x Pre | wc -l | tr -d ' ')" != 1 ]; then
  echo "More than one Pre is running; quitting." >&2; osascript -e 'tell application "Pre" to quit' >/dev/null 2>&1 || true; exit 1
fi
args=$(ps -o args= -p "$pid")
case "$args" in
  *"-PreAgentFixturesOnly YES"*"-PreSettingsPath $settings"*) echo "Pre $pid running in fixture mode with $settings" ;;
  *) echo "Pre $pid is missing the fixture arguments: $args" >&2; osascript -e 'tell application "Pre" to quit' >/dev/null 2>&1 || true; exit 1 ;;
esac
