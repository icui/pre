#!/usr/bin/env bash
# Captures Pre's frontmost window to a PNG: scripts/capture-window.sh [out.png] [x,y,w,h]
# The optional region is in window points (top-left origin) and crops the capture to
# that rectangle, e.g. the sidebar is roughly 0,0,260,600. Prefer a region: smaller
# images are cheaper for agents to read.
# Needs Screen Recording permission for the terminal that runs it.
set -euo pipefail
OUT="${1:-build/screenshots/window.png}"
REGION="${2:-}"
mkdir -p "$(dirname "$OUT")"
INFO="$(swift -e '
import CoreGraphics
let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
if let w = list.first(where: { ($0[kCGWindowOwnerName as String] as? String) == "Pre" && ($0[kCGWindowLayer as String] as? Int) == 0 }),
   let b = w[kCGWindowBounds as String] as? [String: Any] {
    print(w[kCGWindowNumber as String] as! Int, Int((b["X"] as? Double) ?? 0), Int((b["Y"] as? Double) ?? 0))
}' 2>/dev/null)"
if [ -z "$INFO" ]; then echo "No on-screen Pre window found." >&2; exit 1; fi
read -r WINDOW_ID WIN_X WIN_Y <<<"$INFO"
if [ -n "$REGION" ]; then
  IFS=, read -r RX RY RW RH <<<"$REGION"
  screencapture -o -x -R "$((WIN_X + RX)),$((WIN_Y + RY)),$RW,$RH" "$OUT"
else
  screencapture -o -x -l "$WINDOW_ID" "$OUT"
fi
echo "$OUT"
