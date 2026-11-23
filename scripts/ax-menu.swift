import AppKit
// usage: axmenu <item title or "-">  — opens the branch menu button, lists items, presses one.
let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "dev.ccui.pre").first!.processIdentifier
let app = AXUIElementCreateApplication(pid)
func attr(_ e: AXUIElement, _ a: String) -> AnyObject? { var v: AnyObject?; AXUIElementCopyAttributeValue(e, a as CFString, &v); return v }
func find(_ e: AXUIElement, _ pred: (AXUIElement) -> Bool) -> AXUIElement? {
    if pred(e) { return e }
    for c in (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] { if let f = find(c, pred) { return f } }
    return nil
}
let win = (attr(app, kAXWindowsAttribute) as! [AXUIElement])[0]
guard let button = find(win, { attr($0, kAXRoleAttribute) as? String == "AXMenuButton" }) else { print("no menu button"); exit(1) }
print("button:", attr(button, kAXTitleAttribute) as? String ?? "")
AXUIElementPerformAction(button, kAXPressAction as CFString)
usleep(500_000)
var items: [AXUIElement] = []
func collect(_ e: AXUIElement) {
    if attr(e, kAXRoleAttribute) as? String == "AXMenuItem" { items.append(e) }
    for c in (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] { collect(c) }
}
collect(button)
for i in items { print(" item:", attr(i, kAXTitleAttribute) as? String ?? "", (attr(i, kAXMenuItemMarkCharAttribute) as? String) ?? "") }
let want = CommandLine.arguments[1]
if let i = items.first(where: { (attr($0, kAXTitleAttribute) as? String) == want }) {
    AXUIElementPerformAction(i, kAXPressAction as CFString); print("pressed", want)
} else {
    CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: true)!.post(tap: .cghidEventTap)
    CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: false)!.post(tap: .cghidEventTap)
}
