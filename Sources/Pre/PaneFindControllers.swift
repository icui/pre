import AppKit
import EditorCore
import PreWorkspaceUI
import SwiftUI

// MARK: - Shared NSTextView Find Match Highlighting

/// Draws passive and active in-page Find match backgrounds in TextKit 2 text views, shared by
/// the code editor and `FindHighlightTextView` (diffs, commits, past terminal output) so match
/// highlighting looks identical across panes.
enum FindMatchHighlighter {
    /// Draws the matches (sorted by location) inside the viewport that intersect `dirtyRect`.
    @MainActor
    static func draw(_ matches: [NSRange], activeIndex: Int?, in textView: NSTextView, dirtyRect: NSRect) {
        guard !matches.isEmpty, let manager = textView.textLayoutManager, let viewport = manager.viewportOffsets else { return }
        var low = 0, high = matches.count
        while low < high {
            let mid = (low + high) / 2
            if NSMaxRange(matches[mid]) <= viewport.lowerBound { low = mid + 1 } else { high = mid }
        }
        let origin = textView.textContainerOrigin
        var passive: [NSRect] = [], active: [NSRect] = []
        for index in low..<matches.count {
            let match = matches[index]
            if match.location >= viewport.upperBound { break }
            guard match.length > 0, let range = manager.textRange(for: match) else { continue }
            manager.enumerateTextSegments(in: range, type: .highlight, options: [.rangeNotRequired]) { _, frame, _, _ in
                let shifted = frame.offsetBy(dx: origin.x, dy: origin.y)
                if shifted.intersects(dirtyRect) {
                    if index == activeIndex { active.append(shifted) } else { passive.append(shifted) }
                }
                return true
            }
        }
        drawPassive(passive)
        drawActive(active, focused: textView.window?.firstResponder === textView)
    }

    static func drawPassive(_ rects: [NSRect]) {
        guard !rects.isEmpty else { return }
        NSColor.findHighlightColor.withAlphaComponent(0.24).setFill()
        for rect in rects {
            NSBezierPath(roundedRect: rect.insetBy(dx: -1, dy: 0), xRadius: 2.5, yRadius: 2.5).fill()
        }
    }

    static func drawActive(_ rects: [NSRect], focused: Bool) {
        guard !rects.isEmpty else { return }
        let fillColor = NSColor.findHighlightColor.withAlphaComponent(focused ? 0.30 : 0.48)
        let strokeColor = NSColor.findHighlightColor.withAlphaComponent(0.85)
        for rect in rects {
            let path = NSBezierPath(roundedRect: rect.insetBy(dx: -1, dy: 0), xRadius: 2.5, yRadius: 2.5)
            fillColor.setFill()
            path.fill()
            strokeColor.setStroke()
            path.lineWidth = 1
            path.stroke()
        }
    }
}

/// TextKit 2 text view for read-only panes (diffs, commits, terminal history) that draws
/// passive and active Find match highlights identically to the code editor.
class FindHighlightTextView: NSTextView {
    private var findMatches: [NSRange] = []
    private var activeFindMatchIndex: Int?

    func setFindMatches(_ matches: [NSRange], activeIndex: Int?) {
        guard matches != findMatches || activeIndex != activeFindMatchIndex else { return }
        findMatches = matches
        activeFindMatchIndex = activeIndex
        setNeedsDisplay(visibleRect)
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        FindMatchHighlighter.draw(findMatches, activeIndex: activeFindMatchIndex, in: self, dirtyRect: rect)
    }
}

extension FindHighlightTextView: FindTextSurface {
    var findText: NSString { textStorage?.mutableString ?? "" }
    var findSelection: NSRange { selectedRange() }

    func revealFindMatch(_ range: NSRange, emphasized: Bool) {
        setSelectedRange(range)
        scrollRangeToVisible(range)
        if emphasized, range.length > 0 { showFindIndicator(for: range) }
    }

    func focusAfterFind() { window?.makeFirstResponder(self) }
}

// MARK: - Pane Find Registration

private struct InsidePopupKey: EnvironmentKey {
    static let defaultValue = false
}

private struct CardOpenerCloneKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True inside the floating popup card (`PopupLayer`), false in regular main-area panes.
    var isInsidePopup: Bool {
        get { self[InsidePopupKey.self] }
        set { self[InsidePopupKey.self] = newValue }
    }

    /// True inside the temporary Core Animation card opener clone (`CoreAnimationCardOpener`),
    /// which must never register or overwrite live pane Find controllers.
    var isCardOpenerClone: Bool {
        get { self[CardOpenerCloneKey.self] }
        set { self[CardOpenerCloneKey.self] = newValue }
    }
}

struct PaneFindRegistrationKey: Hashable {
    let entryID: SmartEntry.ID
    let isPopup: Bool
}

private struct PaneFindRegistrationModifier: ViewModifier {
    @ObservedObject var window: WorkspaceWindowModel
    let entryID: SmartEntry.ID
    let controller: any FindBarController
    @Environment(\.isInsidePopup) private var isInsidePopup
    @Environment(\.isCardOpenerClone) private var isCardOpenerClone

    private var key: PaneFindRegistrationKey {
        PaneFindRegistrationKey(entryID: entryID, isPopup: isInsidePopup)
    }

    func body(content: Content) -> some View {
        content
            .onAppear {
                guard !isCardOpenerClone else { return }
                window.registerPaneFindController(controller, for: key)
            }
            .onDisappear {
                guard !isCardOpenerClone else { return }
                window.unregisterPaneFindController(controller, for: key)
            }
    }
}

extension View {
    /// Registers `controller` with `window` so `⌘F`, `⌘G`, `⇧⌘G`, `⌘E`, Escape, and the
    /// unified input box route to this pane while it is active.
    func registerPaneFind(_ controller: any FindBarController, entryID: SmartEntry.ID, in window: WorkspaceWindowModel) -> some View {
        modifier(PaneFindRegistrationModifier(window: window, entryID: entryID, controller: controller))
    }
}
