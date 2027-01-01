#if os(iOS)
import EditorCore
import GameController
import PreWorkspaceUI
import SwiftUI
import UIKit

// Find in Page on iPad: the Mac's find bar (`EditorFindBar`) and controllers over the iPad's views.

private struct FindEntryKey: EnvironmentKey {
    static let defaultValue: SmartEntry.ID? = nil
}

extension EnvironmentValues {
    /// The entry whose pane or popup a view is in, for Find in Page to know which one is active.
    var findEntryID: SmartEntry.ID? {
        get { self[FindEntryKey.self] }
        set { self[FindEntryKey.self] = newValue }
    }
}

extension IPadModel {
    /// What Find in Page searches: the focused pane or popup, when its content can be searched.
    var activeFind: (any FindBarController)? { area.activeEntry.flatMap { findControllers[$0] } }

    var isFinding: Bool { activeFind?.findState.isPresented == true }

    /// Esc closes the active find bar, except in a terminal, where it goes to the shell unless the find field has the keyboard.
    var escapeClosesFind: Bool { isFinding && !terminalTakesEscape }
}

/// Searchable pane content with its find bar above it.
struct FindPane<Content: View>: View {
    private let controller: any FindBarController
    private let title: String
    private let content: Content
    @ObservedObject private var state: EditorFindState

    init(_ controller: any FindBarController, title: String, @ViewBuilder content: () -> Content) {
        self.controller = controller
        self.title = title
        self.content = content()
        state = controller.findState
    }

    var body: some View {
        VStack(spacing: 0) {
            if state.isPresented {
                EditorFindBar(buffer: controller, state: state, title: title)
                Divider()
            }
            content
        }
        .findable(controller)
    }
}

extension View {
    /// Sends Find in Page to `controller` while this pane or popup is active.
    func findable(_ controller: any FindBarController) -> some View {
        modifier(FindRegistration(controller: controller, state: controller.findState))
    }
}

private struct FindRegistration: ViewModifier {
    @EnvironmentObject private var model: IPadModel
    @Environment(\.findEntryID) private var entryID
    let controller: any FindBarController
    @ObservedObject var state: EditorFindState

    func body(content: Content) -> some View {
        content
            .onAppear { if let entryID { model.registerFind(controller, for: entryID) } }
            .onDisappear { if let entryID { model.unregisterFind(controller, for: entryID) } }
            // A terminal takes its real ID once it has started.
            .onChange(of: entryID) { old, new in
                if let old { model.unregisterFind(controller, for: old) }
                if let new { model.registerFind(controller, for: new) }
            }
            // Esc closes the bar before it closes a popup.
            .onChange(of: state.isPresented) { model.objectWillChange.send() }
    }
}

extension UIResponder {
    /// Takes the keyboard as a find bar closes, without bringing up the on-screen one.
    func focusWithHardwareKeyboard() {
        if GCKeyboard.coalesced != nil { _ = becomeFirstResponder() }
    }
}

/// A TextKit 2 text view that Find in Page can search, with the Mac editor's match highlights.
class FindTextView: UITextView, FindTextSurface {
    /// Made on first use: `init(usingTextLayoutManager:)` is an Objective-C factory that skips
    /// Swift's initial values, so only a property that starts as nil is safe here.
    private var highlights: FindHighlightView?

    var findText: NSString { textStorage.mutableString }
    var findSelection: NSRange { selectedRange }
    var isFindEditable: Bool { isEditable }

    func setFindMatches(_ matches: [NSRange], activeIndex: Int?) {
        guard matches != highlights?.matches ?? [] || activeIndex != highlights?.activeIndex else { return }
        let view = highlights ?? FindHighlightView()
        view.matches = matches
        view.activeIndex = activeIndex
        if highlights == nil {
            view.textView = self
            insertSubview(view, at: 0)
            highlights = view
        }
        placeHighlights()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        placeHighlights()
    }

    /// Keeps the highlights over the visible part as the text scrolls under them.
    private func placeHighlights() {
        guard let highlights else { return }
        highlights.isHidden = highlights.matches.isEmpty
        guard !highlights.isHidden else { return }
        if highlights.frame != bounds { highlights.frame = bounds }
        highlights.setNeedsDisplay()
    }

    func revealFindMatch(_ range: NSRange, emphasized: Bool) {
        guard NSMaxRange(range) <= textStorage.length else { return }
        selectedRange = range
        bringIntoView(range)
    }

    func bringIntoView(_ range: NSRange) {
        guard window != nil, bounds.height > 0,
              let manager = textLayoutManager, let location = manager.location(at: range.location) else { return }
        // TextKit 2 only estimates the height of text it hasn't laid out, and corrects itself as it
        // goes: ask it where the line is, go there, and repeat until the line is on screen.
        for _ in 0..<4 {
            if let y = manager.segmentRect(for: NSRange(location: range.location, length: 0))?.midY, isOnScreen(y) { break }
            let y = manager.textViewportLayoutController.relocateViewport(to: location) + textContainerInset.top
            let top = -adjustedContentInset.top
            setContentOffset(CGPoint(x: 0, y: max(top, y - bounds.height * 0.4)), animated: false)
            setNeedsLayout()
            layoutIfNeeded()
        }
        // Near the end of the text there may be less than a screenful below the line.
        let end = max(-adjustedContentInset.top, contentSize.height - bounds.height + adjustedContentInset.bottom)
        if contentOffset.y > end { setContentOffset(CGPoint(x: 0, y: end), animated: false) }
        scrollRangeToVisible(range)
    }

    private func isOnScreen(_ y: CGFloat) -> Bool {
        let visible = bounds.inset(by: adjustedContentInset)
        return visible.insetBy(dx: 0, dy: min(visible.height * 0.15, 40)).contains(CGPoint(x: visible.midX, y: y + textContainerInset.top))
    }

    func applyFindEdit(_ edit: TextEdit, actionName: String) -> Bool {
        if markedTextRange != nil { unmarkText() }
        guard isEditable, let from = position(from: beginningOfDocument, offset: edit.range.location),
              let to = position(from: from, offset: edit.range.length), let range = textRange(from: from, to: to) else { return false }
        replace(range, withText: edit.replacement)
        undoManager?.setActionName(actionName)
        selectedRange = edit.selection
        // UIKit reports only what the person types.
        delegate?.textViewDidChange?(self)
        return true
    }

    func focusAfterFind() { focusWithHardwareKeyboard() }
}

/// Match backgrounds behind a text view's visible text.
private final class FindHighlightView: UIView {
    weak var textView: UITextView?
    var matches: [NSRange] = []
    var activeIndex: Int?

    init() {
        super.init(frame: .zero)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func draw(_ rect: CGRect) {
        guard let textView, let manager = textView.textLayoutManager, let viewport = manager.viewportOffsets else { return }
        // Matches are sorted: skip to the first on screen.
        var low = 0, high = matches.count
        while low < high {
            let mid = (low + high) / 2
            if NSMaxRange(matches[mid]) <= viewport.lowerBound { low = mid + 1 } else { high = mid }
        }
        let dx = textView.textContainerInset.left - frame.minX, dy = textView.textContainerInset.top - frame.minY
        for index in low..<matches.count {
            let match = matches[index]
            if match.location >= viewport.upperBound { break }
            guard match.length > 0, let range = manager.textRange(for: match) else { continue }
            let isActive = index == activeIndex
            manager.enumerateTextSegments(in: range, type: .highlight, options: [.rangeNotRequired]) { _, segment, _, _ in
                let area = segment.offsetBy(dx: dx, dy: dy)
                if area.intersects(rect) {
                    let path = UIBezierPath(roundedRect: area.insetBy(dx: -1, dy: 0), cornerRadius: 2.5)
                    UIColor.findHighlightColor.withAlphaComponent(isActive ? 0.48 : 0.24).setFill()
                    path.fill()
                    if isActive {
                        UIColor.findHighlightColor.withAlphaComponent(0.85).setStroke()
                        path.stroke()
                    }
                }
                return true
            }
        }
    }
}
#endif
