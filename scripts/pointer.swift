// Moves or clicks the pointer at a point relative to Pre's window (in points):
//   swift scripts/pointer.swift move|click|rightclick <x> <y>
//   swift scripts/pointer.swift drag <x1> <y1> <x2> <y2>   [--no-up]   (press, drag in steps, release unless --no-up)
// PRE_POINTER_APP=Simulator targets another app's front window (a tap in the iPad simulator).
// Needs Accessibility permission for the terminal.
import CoreGraphics
import Foundation
let args = CommandLine.arguments
let owner = ProcessInfo.processInfo.environment["PRE_POINTER_APP"] ?? "Pre Dev"
let holdDrag = args.last == "--no-up"
if args.count == (holdDrag ? 7 : 6), args[1] == "drag", let x1 = Double(args[2]), let y1 = Double(args[3]),
   let x2 = Double(args[4]), let y2 = Double(args[5]) {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    guard let w = list.first(where: { ($0[kCGWindowOwnerName as String] as? String) == owner && ($0[kCGWindowLayer as String] as? Int) == 0 }),
          let b = w[kCGWindowBounds as String] as? [String: CGFloat] else { print("no window"); exit(1) }
    var lastX = x1, lastY = y1
    func post(_ type: CGEventType, _ x: Double, _ y: Double) {
        let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: CGPoint(x: b["X"]! + x, y: b["Y"]! + y), mouseButton: .left)
        event?.flags = []
        if type == .leftMouseDragged {
            event?.setIntegerValueField(.mouseEventDeltaX, value: Int64(x - lastX))
            event?.setIntegerValueField(.mouseEventDeltaY, value: Int64(y - lastY))
            event?.setDoubleValueField(.mouseEventPressure, value: 1)
        }
        if type != .mouseMoved { event?.setIntegerValueField(.mouseEventClickState, value: 1) }
        lastX = x; lastY = y
        event?.post(tap: .cghidEventTap)
    }
    post(.mouseMoved, x1, y1); usleep(150_000)
    post(.leftMouseDown, x1, y1); usleep(150_000)
    let steps = 120
    for i in 1...steps {
        let t = Double(i) / Double(steps)
        post(.leftMouseDragged, x1 + (x2 - x1) * t, y1 + (y2 - y1) * t)
        usleep(20_000)
    }
    usleep(300_000)
    if !holdDrag { post(.leftMouseUp, x2, y2) }
    exit(0)
}
guard args.count == 4, let x = Double(args[2]), let y = Double(args[3]) else { print("usage: move|click|rightclick x y"); exit(2) }
let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
guard let w = list.first(where: { ($0[kCGWindowOwnerName as String] as? String) == owner && ($0[kCGWindowLayer as String] as? Int) == 0 }),
      let b = w[kCGWindowBounds as String] as? [String: CGFloat] else { print("no window"); exit(1) }
let p = CGPoint(x: b["X"]! + x, y: b["Y"]! + y)
CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
if args[1] == "click" {
    usleep(50_000)
    // Explicit empty flags: events without a source inherit the current modifier state, and
    // a stray Control turns the click into a context-menu click.
    for type in [CGEventType.leftMouseDown, .leftMouseUp] {
        let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: .left)
        event?.flags = []
        event?.post(tap: .cghidEventTap)
        usleep(50_000)
    }
}
if args[1] == "rightclick" {
    usleep(50_000)
    for type in [CGEventType.rightMouseDown, .rightMouseUp] {
        let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: .right)
        event?.flags = []
        event?.post(tap: .cghidEventTap)
        usleep(50_000)
    }
}
