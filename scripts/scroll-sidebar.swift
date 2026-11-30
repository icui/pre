// Posts scroll-wheel events over Pre's sidebar: swift scripts/scroll-sidebar.swift <lines>
// Negative scrolls toward the end. Needs Accessibility permission for the terminal.
import CoreGraphics
import Foundation
let lines = Int32(CommandLine.arguments.dropFirst().first ?? "-200") ?? -200
let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
guard let w = list.first(where: { ($0[kCGWindowOwnerName as String] as? String) == "Pre Dev" && ($0[kCGWindowLayer as String] as? Int) == 0 }),
      let b = w[kCGWindowBounds as String] as? [String: CGFloat] else { print("no window"); exit(1) }
let point = CGPoint(x: b["X"]! + 100, y: b["Y"]! + b["Height"]! / 2)
CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
usleep(100_000)
for _ in 0..<abs(lines) / 10 {
    CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: lines < 0 ? -10 : 10, wheel2: 0, wheel3: 0)?.post(tap: .cghidEventTap)
    usleep(10_000)
}
