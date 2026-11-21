// Posts a trackpad-style two-finger scroll gesture (phased, continuous, pixel deltas) at a
// point relative to Pre's window, in points:
//   swift scripts/swipe.swift <x> <y> <fingerDX> <fingerDY> [steps] [--no-end]
// Finger travel is positive right/down. Synthetic events are not direction-inverted, so the
// deltas are sent negated, as a real trackpad with natural scrolling would report them.
// --no-end leaves the gesture open (to capture the row mid-swipe); send `end` later with
//   swift scripts/swipe.swift <x> <y> end
// Needs Accessibility permission for the terminal.
import CoreGraphics
import Foundation

let args = CommandLine.arguments
let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
guard args.count >= 4, let x = Double(args[1]), let y = Double(args[2]),
      let w = list.first(where: { ($0[kCGWindowOwnerName as String] as? String) == "Pre" && ($0[kCGWindowLayer as String] as? Int) == 0 }),
      let b = w[kCGWindowBounds as String] as? [String: CGFloat] else {
    print("usage: x y fingerDX fingerDY [steps] [--no-end] | x y end"); exit(2)
}
let point = CGPoint(x: b["X"]! + x, y: b["Y"]! + y)
CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
usleep(80_000)

func post(dx: Double, dy: Double, phase: Int64) {
    // Device deltas are opposite to finger travel when not inverted.
    let px = Int32((-dx).rounded()), py = Int32((-dy).rounded())
    guard let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: py, wheel2: px, wheel3: 0) else { return }
    e.location = point
    e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
    e.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
    e.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(py))
    e.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(px))
    e.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: Double(py))
    e.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: Double(px))
    e.post(tap: .cghidEventTap)
}

let began: Int64 = 1, changed: Int64 = 2, ended: Int64 = 4
if args[3] == "end" {
    post(dx: 0, dy: 0, phase: ended)
    exit(0)
}
let fdx = Double(args[3]) ?? 0, fdy = Double(args.count > 4 ? args[4] : "0") ?? 0
let steps = max(1, Int(args.count > 5 ? args[5] : "12") ?? 12)
post(dx: 0, dy: 0, phase: began)
usleep(16_000)
for _ in 0..<steps {
    post(dx: fdx / Double(steps), dy: fdy / Double(steps), phase: changed)
    usleep(16_000)
}
if !args.contains("--no-end") {
    post(dx: 0, dy: 0, phase: ended)
}
