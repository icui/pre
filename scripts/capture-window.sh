#!/usr/bin/env bash
# Captures Pre's frontmost window to a PNG: scripts/capture-window.sh [out.png]
# Needs Screen Recording permission for the terminal that runs it.
set -euo pipefail
OUT="${1:-build/screenshots/window.png}"
mkdir -p "$(dirname "$OUT")"
WINDOW_ID="$(swift -e '
import CoreGraphics
let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
if let w = list.first(where: { ($0[kCGWindowOwnerName as String] as? String) == "Pre" && ($0[kCGWindowLayer as String] as? Int) == 0 }) {
    print(w[kCGWindowNumber as String] as! Int)
}' 2>/dev/null)"
if [ -z "$WINDOW_ID" ]; then echo "No on-screen Pre window found." >&2; exit 1; fi
screencapture -o -x -l "$WINDOW_ID" "$OUT"
echo "$OUT"
