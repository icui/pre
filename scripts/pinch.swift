// Posts a trackpad-style pinch (magnify gesture) at a point relative to Pre Dev's window, in points:
//   swift scripts/pinch.swift <x> <y> <magnification> [steps] [--no-end]
// Negative magnification pinches in, positive spreads. --no-end leaves the gesture open; send
//   swift scripts/pinch.swift <x> <y> end
// later. Gesture events have no public constructor, so this sets undocumented CGEvent fields
// (type 29 = gesture, field 110 = subtype, 8 = zoom; 113 = magnification; 132 = phase).
import AppKit
import CoreGraphics
import Foundation

let args = CommandLine.arguments
let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
guard args.count >= 4, let x = Double(args[1]), let y = Double(args[2]),
      let w = list.first(where: { ($0[kCGWindowOwnerName as String] as? String) == "Pre Dev" && ($0[kCGWindowLayer as String] as? Int) == 0 }),
      let pid = w[kCGWindowOwnerPID as String] as? pid_t,
      let wid = w[kCGWindowNumber as String] as? Int,
      let b = w[kCGWindowBounds as String] as? [String: CGFloat] else {
    print("usage: x y magnification [steps] [--no-end] | x y end"); exit(2)
}
let screenPoint = CGPoint(x: b["X"]! + x, y: b["Y"]! + y)
let screenHeight = CGDisplayBounds(CGMainDisplayID()).height
let windowEventLocation = CGPoint(x: x, y: screenHeight - y)
CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: screenPoint, mouseButton: .left)?.post(tap: .cghidEventTap)
usleep(80_000)

func post(_ magnification: Double, phase: Int64) {
    guard let ev = NSEvent.mouseEvent(with: .mouseMoved, location: windowEventLocation,
                                      modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                      windowNumber: wid, context: nil, eventNumber: 0,
                                      clickCount: 0, pressure: 0),
          let e = ev.cgEvent,
          let type = CGEventType(rawValue: 29) else { return }
    e.type = type
    e.setIntegerValueField(CGEventField(rawValue: 110)!, value: 8)
    e.setDoubleValueField(CGEventField(rawValue: 113)!, value: magnification)
    e.setIntegerValueField(CGEventField(rawValue: 132)!, value: phase)
    e.postToPid(pid)
}

let began: Int64 = 1, changed: Int64 = 2, ended: Int64 = 4
if args[3] == "end" {
    post(0, phase: ended)
    exit(0)
}
let total = Double(args[3]) ?? 0
let steps = max(1, Int(args.count > 4 ? args[4] : "12") ?? 12)
post(0, phase: began)
usleep(16_000)
for _ in 0..<steps {
    post(total / Double(steps), phase: changed)
    usleep(useconds_t(ProcessInfo.processInfo.environment["PINCH_INTERVAL_US"].flatMap { UInt32($0) } ?? 16_000))
}
if !args.contains("--no-end") { post(0, phase: ended) }
