#!/usr/bin/env bash
# Captures Pre Dev's frontmost window to a PNG: scripts/capture-window.sh [out.png] [x,y,w,h]
# The optional region is in window points (top-left origin, ints or floats) and crops the
# window capture directly (so occluded windows still capture Pre Dev, not whatever is in front).
# Prefer a region: smaller images are cheaper for agents to read.
# Needs Screen Recording permission for the terminal that runs it.
set -euo pipefail
OUT="${1:-build/screenshots/window.png}"
REGION="${2:-}"
mkdir -p "$(dirname "$OUT")"
INFO="$(swift -e '
import CoreGraphics
let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
if let w = list.first(where: { ($0[kCGWindowOwnerName as String] as? String) == "Pre Dev" && ($0[kCGWindowLayer as String] as? Int) == 0 }),
   let b = w[kCGWindowBounds as String] as? [String: Any] {
    print(w[kCGWindowNumber as String] as! Int, (b["Width"] as? Double) ?? 0, (b["Height"] as? Double) ?? 0)
}' 2>/dev/null)"
if [ -z "$INFO" ]; then echo "No on-screen Pre Dev window found." >&2; exit 1; fi
read -r WINDOW_ID WIN_W WIN_H <<<"$INFO"
screencapture -o -x -l "$WINDOW_ID" "$OUT"
if [ -n "$REGION" ]; then
  swift - "$OUT" "$REGION" "$WIN_W" "$WIN_H" <<'SWIFT'
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let args = CommandLine.arguments
let outURL = URL(fileURLWithPath: args[1])
let parts = args[2].split(separator: ",").compactMap { Double($0) }
guard parts.count == 4, let winW = Double(args[3]), let winH = Double(args[4]), winW > 0, winH > 0 else {
    fputs("Invalid region or window bounds: \(args[2])\n", stderr); exit(1)
}
guard let src = CGImageSourceCreateWithURL(outURL as CFURL, nil),
      let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
    fputs("Failed to read captured PNG\n", stderr); exit(1)
}
let sx = Double(img.width) / winW
let sy = Double(img.height) / winH
let px = max(0, min(img.width, Int((parts[0] * sx).rounded())))
let py = max(0, min(img.height, Int((parts[1] * sy).rounded())))
let pw = max(0, min(img.width - px, Int((parts[2] * sx).rounded())))
let ph = max(0, min(img.height - py, Int((parts[3] * sy).rounded())))
guard pw > 0, ph > 0, let cropped = img.cropping(to: CGRect(x: px, y: py, width: pw, height: ph)) else {
    fputs("Empty crop region \(args[2]) for \(winW)x\(winH) window\n", stderr); exit(1)
}
guard let dst = CGImageDestinationCreateWithURL(outURL as CFURL, UTType.png.identifier as CFString, 1, nil) else {
    fputs("Failed to write cropped PNG\n", stderr); exit(1)
}
CGImageDestinationAddImage(dst, cropped, nil)
guard CGImageDestinationFinalize(dst) else {
    fputs("Failed to finalize cropped PNG\n", stderr); exit(1)
}
SWIFT
fi
echo "$OUT"
