import AppKit
import EditorCore
import SwiftUI

/// One open file's in-memory text, keyed by canonical URL in the window model so edits,
/// selection and undo survive switching entries. Read as UTF-8 for now; encoding and
/// line-ending preservation, saving and dirty state come later.
@MainActor
final class FileBuffer {
    let url: URL
    private(set) var failure: String?
    let storage = NSTextStorage()
    /// Created once and reused by every `TextEditorView` for this buffer, so scroll position,
    /// selection, undo history and the find bar persist.
    private(set) lazy var scrollView: NSScrollView = makeScrollView()

    init(url: URL) {
        self.url = url
        do {
            let data = try Data(contentsOf: url)
            guard let text = String(data: data, encoding: .utf8) else {
                failure = "This file isn't UTF-8 text."
                return
            }
            storage.replace(with: text)
        } catch {
            failure = error.localizedDescription
        }
    }

    private func makeScrollView() -> NSScrollView {
        // TextKit 1 on purpose: predictable performance on large files and plain attribute
        // handling for syntax highlighting later. `NSTextView(frame:)` would pick TextKit 2.
        let layoutManager = NSLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: CGFloat.greatestFiniteMagnitude,
                                                     height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = false // no wrapping: scroll horizontally
        layoutManager.addTextContainer(container)

        let textView = NSTextView(frame: .zero, textContainer: container)
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isHorizontallyResizable = true
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width, .height]
        textView.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        textView.isRichText = false
        textView.textColor = .textColor
        textView.insertionPointColor = .textColor
        textView.allowsUndo = true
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
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.documentView = textView
        return scroll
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
struct TextEditorView: NSViewRepresentable {
    let buffer: FileBuffer

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        attach(buffer.scrollView, to: container)
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        if buffer.scrollView.superview !== container { attach(buffer.scrollView, to: container) }
    }

    private func attach(_ scroll: NSScrollView, to container: NSView) {
        scroll.removeFromSuperview()
        scroll.frame = container.bounds
        scroll.autoresizingMask = [.width, .height]
        container.addSubview(scroll)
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
