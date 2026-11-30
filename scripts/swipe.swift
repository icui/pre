// Posts a trackpad-style two-finger scroll gesture (phased, continuous, pixel deltas) at a
// point relative to Pre's window, in points:
//   swift scripts/swipe.swift <x> <y> <fingerDX> <fingerDY> [steps] [--no-end]
// Finger travel is positive right/down. Synthetic events are not direction-inverted, so the
// deltas are sent negated, as a real trackpad with natural scrolling would report them.
// --no-end leaves the gesture open (to capture the row mid-swipe); send `end` later with
//   swift scripts/swipe.swift <x> <y> end
// Uses `postToPid` with an AppKit-backed `CGEvent` carrying Pre's window number so delivery
// works reliably even when WindowServer drops continuous scroll events on `cghidEventTap`.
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
    print("usage: x y fingerDX fingerDY [steps] [--no-end] | x y end"); exit(2)
}
let screenPoint = CGPoint(x: b["X"]! + x, y: b["Y"]! + y)
let screenHeight = CGDisplayBounds(CGMainDisplayID()).height
let windowEventLocation = CGPoint(x: x, y: screenHeight - y)
CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: screenPoint, mouseButton: .left)?.post(tap: .cghidEventTap)
usleep(80_000)

func post(dx: Double, dy: Double, phase: Int64) {
    // Device deltas are opposite to finger travel when not inverted.
    let px = Int64((-dx).rounded()), py = Int64((-dy).rounded())
    guard let ev = NSEvent.mouseEvent(with: .mouseMoved, location: windowEventLocation,
                                      modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                      windowNumber: wid, context: nil, eventNumber: 0,
                                      clickCount: 0, pressure: 0),
          let e = ev.cgEvent else { return }
    e.type = .scrollWheel
    e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
    e.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
    e.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: py)
    e.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: px)
    e.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: py)
    e.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: px)
    e.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: Double(py))
    e.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: Double(px))
    e.postToPid(pid)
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
