import AppKit
// usage: ax-press [<button title or accessibility label>]
// Presses the first button in Pre Dev's front window whose title or description matches;
// with no argument, lists the buttons it can see.
guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "dev.ccui.pre.dev").first?.processIdentifier else {
    print("Pre Dev is not running.")
    exit(1)
}
let app = AXUIElementCreateApplication(pid)
func attr(_ e: AXUIElement, _ a: String) -> AnyObject? { var v: AnyObject?; AXUIElementCopyAttributeValue(e, a as CFString, &v); return v }
var buttons: [AXUIElement] = []
func collect(_ e: AXUIElement) {
    if attr(e, kAXRoleAttribute) as? String == "AXButton" { buttons.append(e) }
    for c in (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] { collect(c) }
}
collect((attr(app, kAXWindowsAttribute) as! [AXUIElement])[0])
func name(_ e: AXUIElement) -> String {
    [attr(e, kAXTitleAttribute) as? String, attr(e, kAXDescriptionAttribute) as? String]
        .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " / ")
}
guard CommandLine.arguments.count > 1 else {
    for b in buttons { print(name(b), (attr(b, kAXEnabledAttribute) as? Bool) == false ? "(disabled)" : "") }
    exit(0)
}
let want = CommandLine.arguments[1]
guard let b = buttons.first(where: { attr($0, kAXTitleAttribute) as? String == want || attr($0, kAXDescriptionAttribute) as? String == want })
else { print("no button", want); exit(1) }
AXUIElementPerformAction(b, kAXPressAction as CFString)
print("pressed", want)
