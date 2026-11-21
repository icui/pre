#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

"$SCRIPT_DIR/build-app.sh"

echo "Stopping running Pre instances..."
pkill -x "Pre" >/dev/null 2>&1 || true
# Wait for the old process to exit; otherwise `open` just re-activates the dying instance.
for _ in {1..50}; do
    pgrep -x "Pre" >/dev/null || break
    sleep 0.1
done
if pgrep -x "Pre" >/dev/null; then
    echo "Pre did not quit; force killing..."
    pkill -9 -x "Pre" >/dev/null 2>&1 || true
    while pgrep -x "Pre" >/dev/null; do sleep 0.1; done
fi

APP_DIR="$ROOT_DIR/build/Pre.app"
INSTALL_DIR="$HOME/Applications"
INSTALLED_APP="$INSTALL_DIR/Pre.app"

mkdir -p "$INSTALL_DIR"
rm -rf "$INSTALLED_APP"
cp -R "$APP_DIR" "$INSTALLED_APP"
touch "$INSTALLED_APP"
echo "Successfully installed $INSTALLED_APP"

echo "Opening $INSTALLED_APP..."
if [ "$#" -gt 0 ]; then
    open "$INSTALLED_APP" --args "$@"
else
    open "$INSTALLED_APP"
fi
