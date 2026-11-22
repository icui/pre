import AppKit
import EditorCore
import SwiftUI

/// One open file's in-memory text, keyed by canonical URL in the window model so edits,
/// selection and undo survive switching entries. Read and written as UTF-8 for now; encoding
/// and line-ending preservation come with disk sync (step 3).
@MainActor
final class FileBuffer: NSObject, NSTextStorageDelegate, NSTextViewDelegate {
    let url: URL
    private(set) var failure: String?
    let storage = NSTextStorage()
    /// Created once and reused by every `TextEditorView` for this buffer, so scroll position,
    /// selection, undo history and the find bar persist.
    private(set) lazy var scrollView: NSScrollView = makeScrollView()
    /// Per buffer, not the window's: ⌘Z never reaches into another file, and Don't Save can
    /// clear this file's history alone.
    let undoManager = UndoManager()
    private var saved = SavedState(savedText: "")
    private(set) var isDirty = false
    /// Called when `isDirty` changes, so the window can update its badge and edited dot.
    var dirtyChanged: ((FileBuffer) -> Void)?
    /// Escape in the text view: the window closes an open popup or takes the keys back.
    var escape: (() -> Void)?

    init(url: URL) {
        self.url = url
        super.init()
        do {
            let text = try TextFile.read(url)
            storage.replace(with: text)
            saved.markSaved(text)
        } catch TextFile.ReadError.notUTF8 {
            failure = "This file isn't UTF-8 text."
        } catch {
            failure = error.localizedDescription
        }
        storage.delegate = self
    }

    nonisolated func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
                                 range editedRange: NSRange, changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters) else { return }
        MainActor.assumeIsolated { updateDirty() }
    }

    private func updateDirty() {
        let dirty = saved.isDirty(storage.string)
        guard dirty != isDirty else { return }
        isDirty = dirty
        dirtyChanged?(self)
    }

    /// Writes the text to disk. Throws, leaving the buffer dirty, if the write fails.
    func save() throws {
        guard failure == nil else { return }
        let text = storage.string
        try TextFile.write(text, to: url)
        saved.markSaved(text)
        updateDirty()
    }

    /// Don't Save: back to the file on disk, with undo history cleared.
    func revert() {
        guard failure == nil else { return }
        let text = (try? TextFile.read(url)) ?? saved.savedText
        saved.markSaved(text)
        storage.replace(with: text)
        undoManager.removeAllActions()
        updateDirty()
    }

    nonisolated func undoManager(for view: NSTextView) -> UndoManager? {
        MainActor.assumeIsolated { undoManager }
    }

    var textView: NSTextView? { scrollView.documentView as? NSTextView }

    private func makeScrollView() -> NSScrollView {
        // TextKit 1 on purpose: predictable performance on large files and plain attribute
        // handling for syntax highlighting later. `NSTextView(frame:)` would pick TextKit 2.
        let layoutManager = NSLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: CGFloat.greatestFiniteMagnitude,
                                                     height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = false // no wrapping: scroll horizontally
        layoutManager.addTextContainer(container)

        let textView = EditorTextView(frame: .zero, textContainer: container)
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isHorizontallyResizable = true
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width, .height]
        textView.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        textView.backgroundColor = .entryCardBackground
        textView.isRichText = false
        textView.textColor = .textColor
        textView.insertionPointColor = .textColor
        textView.allowsUndo = true
        textView.delegate = self
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.textContainerInset = NSSize(width: 6, height: 6)

        let scroll = NSScrollView()
        scroll.backgroundColor = .entryCardBackground
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.documentView = textView
        return scroll
    }
}

/// Shows the I-beam only where the pointer is really over this text: the document can extend
/// far beyond its pane, and a popup (or its backdrop) drawn by SwiftUI can cover it. Cursor
/// rects ignore what is drawn on top, so the cursor follows the window's hit test instead.
private final class EditorTextView: NSTextView {
    private var pointerArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerArea { removeTrackingArea(pointerArea) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .mouseMoved,
                                                         .cursorUpdate, .activeInKeyWindow],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        pointerArea = area
    }

    override func resetCursorRects() {}

    /// Escape closes an open popup, or gives the keys back to the window, instead of offering
    /// completions (NSTextView's default). The input method takes Escape while text is marked.
    override func cancelOperation(_ sender: Any?) {
        if hasMarkedText() { return super.cancelOperation(sender) }
        if let escape = (delegate as? FileBuffer)?.escape { escape() } else { window?.makeFirstResponder(nil) }
    }

    override func cursorUpdate(with event: NSEvent) {
        guard event.trackingArea === pointerArea else { return super.cursorUpdate(with: event) }
        updateCursor(for: event)
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        if event.trackingArea === pointerArea { updateCursor(for: event) }
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        updateCursor(for: event)
    }

    override func mouseExited(with event: NSEvent) {
        guard event.trackingArea === pointerArea else { return super.mouseExited(with: event) }
        if NSCursor.current == .iBeam { NSCursor.arrow.set() }
    }

    private func updateCursor(for event: NSEvent) {
        switch target(at: event.locationInWindow) {
        case .this:
            NSCursor.iBeam.set()
            // Views underneath (the sidebar's scroller, for one) handle the same move and can
            // set the arrow after this; set the I-beam again once the event is done.
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.window else { return }
                if self.target(at: window.mouseLocationOutsideOfEventStream) == .this { NSCursor.iBeam.set() }
            }
        case .otherText:
            break // An editor in the popup or the input box sets its own cursor.
        case .other:
            if NSCursor.current == .iBeam { NSCursor.arrow.set() }
        }
    }

    private enum Target { case this, otherText, other }

    /// What the window would send a click at this point (window coordinates) to.
    private func target(at point: NSPoint) -> Target {
        guard let frame = window?.contentView?.superview else { return .other }
        let hit = frame.hitTest(frame.convert(point, from: nil))
        if let hit, hit === self || hit.isDescendant(of: self) { return .this }
        return hit is NSTextView || hit is NSTextField ? .otherText : .other
    }
}

private extension NSTextStorage {
    func replace(with text: String) {
        replaceCharacters(in: NSRange(location: 0, length: length), with: text)
        // Plain text takes the text view's typing attributes; give it the editor font up front.
        // Storage text has no color of its own (black by default), so set the dynamic one.
        let all = NSRange(location: 0, length: length)
        addAttribute(.font, value: NSFont.monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular), range: all)
        addAttribute(.foregroundColor, value: NSColor.textColor, range: all)
    }
}

/// Shows a buffer's text view. SwiftUI only hosts it; the buffer owns the AppKit objects.
/// The buffer's scroll view has one owner at a time. `MainAreaState` shows an entry in a view
/// or the popup, never both, but during a handoff (a pane fading out while the popup grows)
/// two containers can be in the window together: the one that joined the window last claims
/// it, and an older one only takes it back once it is orphaned. SwiftUI may also build a
/// representable more than once; a container that never reaches a window must not keep it.
struct TextEditorView: NSViewRepresentable {
    let buffer: FileBuffer

    func makeNSView(context: Context) -> NSView {
        FillView(content: buffer.scrollView)
    }

    func updateNSView(_ container: NSView, context: Context) {}
}

/// Keeps its content at its bounds, and takes the content over when it joins a window.
private final class FillView: NSView {
    let content: NSView

    init(content: NSView) {
        self.content = content
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func claim() {
        guard window != nil, content.superview !== self else { return }
        content.removeFromSuperview()
        content.autoresizingMask = []
        addSubview(content)
        needsLayout = true
    }

    /// Takes the content back only if its current container has left the window. A plain
    /// layout pass must not steal it from a newer container.
    private func reclaimIfOrphaned() {
        guard window != nil, content.superview !== self,
              content.superview == nil || content.superview?.window == nil else { return }
        content.removeFromSuperview()
        content.autoresizingMask = []
        addSubview(content)
        needsLayout = true
    }

    /// Every live container, so one leaving the window can hand its content to another.
    private static let containers = NSHashTable<FillView>.weakObjects()

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            Self.containers.add(self)
            claim()
        } else if content.superview === self {
            // Leaving while it owns the content (a popup closing over its returning pane):
            // hand it to another container for the same content that is still in a window.
            Self.containers.remove(self)
            Self.containers.allObjects.first(where: { $0 !== self && $0.content === content && $0.window != nil })?.claim()
        } else {
            Self.containers.remove(self)
        }
    }

    override func layout() {
        super.layout()
        reclaimIfOrphaned()
        if content.superview === self { content.frame = bounds }
    }
}

/// A file that can't be shown as text.
struct FileErrorView: View {
    let url: URL
    let message: String

    var body: some View {
        ContentUnavailableView("Can't Open \(url.lastPathComponent)",
                               systemImage: "exclamationmark.triangle", description: Text(message))
    }
}

