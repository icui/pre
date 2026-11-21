// Moves or clicks the pointer at a point relative to Pre's window (in points):
//   swift scripts/pointer.swift move|click <x> <y>
// Needs Accessibility permission for the terminal.
import CoreGraphics
import Foundation
let args = CommandLine.arguments
guard args.count == 4, let x = Double(args[2]), let y = Double(args[3]) else { print("usage: move|click x y"); exit(2) }
let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
guard let w = list.first(where: { ($0[kCGWindowOwnerName as String] as? String) == "Pre" && ($0[kCGWindowLayer as String] as? Int) == 0 }),
      let b = w[kCGWindowBounds as String] as? [String: CGFloat] else { print("no window"); exit(1) }
let p = CGPoint(x: b["X"]! + x, y: b["Y"]! + y)
CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
if args[1] == "click" {
    usleep(50_000)
    CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
    usleep(50_000)
    CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
}
