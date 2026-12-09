import AppKit
import SwiftUI
import EditorCore

/// The scroll view with the line-number gutter beside it, as one view the editor hosts. The
/// gutter is a sibling rather than an `NSRulerView`: on current macOS a vertical ruler overlays
/// the clip view and insets it instead of tiling beside it, which left text under the ruler and
/// would need the wrap width corrected by hand.
final class EditorContainer: NSView {
    let scrollView: NSScrollView
    let gutter: LineNumberGutter

    init(scrollView: NSScrollView, gutter: LineNumberGutter) {
        self.scrollView = scrollView
        self.gutter = gutter
        super.init(frame: .zero)
        addSubview(gutter)
        addSubview(scrollView)
        gutter.widthChanged = { [weak self] in self?.needsLayout = true }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    var showsGutter = true {
        didSet {
            guard showsGutter != oldValue else { return }
            gutter.isHidden = !showsGutter
            needsLayout = true
        }
    }

    override func layout() {
        super.layout()
        let width = showsGutter ? gutter.width : 0
        gutter.frame = NSRect(x: 0, y: 0, width: width, height: bounds.height)
        scrollView.frame = NSRect(x: width, y: 0, width: max(bounds.width - width, 0), height: bounds.height)
        // Keep wrapped text views synced to the clip view's width after gutter/pane resizes.
        if let textView = scrollView.documentView as? NSTextView, !textView.isHorizontallyResizable {
            let contentWidth = max(scrollView.contentSize.width, 1)
            if abs(textView.frame.width - contentWidth) > 0.5 {
                var frame = textView.frame
                frame.size.width = contentWidth
                textView.frame = frame
            }
        }
        gutter.needsDisplay = true
    }
}

/// The editor's line-number gutter. Follows the text's vertical scrolling; numbers only the
/// first fragment of a wrapped line; the line holding the insertion point is drawn in the
/// primary text color.
final class LineNumberGutter: NSView {
    private weak var textView: NSTextView?
    private let lines: () -> LineIndex
    private var digits = 0
    private(set) var width: CGFloat = 0
    var widthChanged: (() -> Void)?
    /// PR review threads anchored to lines in this buffer; empty when there is no PR or no comments.
    var reviewThreads: [GitHubReviewThread] = [] {
        didSet {
            if reviewThreads != oldValue {
                needsDisplay = true
            }
        }
    }
    var onSelectReviewThread: ((GitHubReviewThread) -> Void)?
    /// Task problems (build errors and warnings) in this buffer's file; their line numbers are
    /// drawn in the severity color, and clicking one shows the messages.
    var problems: [TaskProblem] = [] {
        didSet {
            if problems != oldValue {
                needsDisplay = true
            }
        }
    }
    private var problemPopover: NSPopover?

    init(scrollView: NSScrollView, textView: NSTextView, lines: @escaping () -> LineIndex) {
        self.textView = textView
        self.lines = lines
        super.init(frame: .zero)
        clipsToBounds = true
        updateThickness()
        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollView.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(clipScrolled),
                                               name: NSView.boundsDidChangeNotification,
                                               object: scrollView.contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(clipScrolled),
                                               name: NSView.frameDidChangeNotification,
                                               object: scrollView.contentView)
    }

    @objc private func clipScrolled() { needsDisplay = true }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    private var numberFont: NSFont {
        let size = max(9, (textView?.font?.pointSize ?? 13) - 1)
        return .monospacedDigitSystemFont(ofSize: size, weight: .regular)
    }

    private static let leading: CGFloat = 10
    private static let trailing: CGFloat = 8

    /// Widens the gutter when the line count gains a digit (and narrows it when it loses one).
    func updateThickness() {
        let count = max(lines().lineCount, 1)
        let newDigits = max(String(count).count, 2)
        let width = ceil(("8" as NSString).size(withAttributes: [.font: numberFont]).width * CGFloat(newDigits))
            + Self.leading + Self.trailing
        guard newDigits != digits || abs(self.width - width) > 0.5 else { return }
        digits = newDigits
        self.width = width
        widthChanged?()
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.entryCardBackground.setFill()
        dirtyRect.fill()
        drawNumbers()
    }

    override func mouseDown(with event: NSEvent) {
        guard !reviewThreads.isEmpty || !problems.isEmpty,
              let textView, let layoutManager = textView.layoutManager,
              let container = textView.textContainer else {
            super.mouseDown(with: event)
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        let textPoint = textView.convert(point, from: self)
        let inset = textView.textContainerOrigin
        let containerPoint = NSPoint(x: 0, y: max(0, textPoint.y - inset.y))
        let glyphIndex = layoutManager.glyphIndex(for: containerPoint, in: container)
        let charIndex = layoutManager.characterIndexForGlyph(at: glyphIndex)
        let line = lines().lineNumber(at: charIndex)
        if let thread = reviewThreads.first(where: { $0.lineRange?.contains(line) == true && !$0.isResolved })
            ?? reviewThreads.first(where: { $0.lineRange?.contains(line) == true }) {
            onSelectReviewThread?(thread)
            return
        }
        if showProblems(atLine: line) { return }
        super.mouseDown(with: event)
    }

    /// Shows the messages of the task problems on `line` in a popover beside that line.
    /// Returns false when the line has no problems or isn't laid out.
    @discardableResult
    func showProblems(atLine line: Int) -> Bool {
        let matching = problems.filter { $0.line == line }.sorted { $0.severity.rank < $1.severity.rank }
        guard !matching.isEmpty, let textView, textView.window != nil,
              let layoutManager = textView.layoutManager else { return false }
        let text = textView.string as NSString
        guard text.length > 0 else { return false }
        let offset = lines().offset(line: line, column: 1, in: text)
        let character = min(offset, text.length - 1)
        // Lay out through the line first; with noncontiguous layout its rect is only an estimate.
        layoutManager.ensureLayout(forCharacterRange: NSRange(location: 0, length: character + 1))
        let glyph = layoutManager.glyphIndexForCharacter(at: character)
        var rect = layoutManager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
        let origin = textView.textContainerOrigin
        rect = rect.offsetBy(dx: origin.x, dy: origin.y)
        rect.size.width = max(min(rect.width, textView.visibleRect.maxX - rect.minX), 1)
        guard textView.visibleRect.intersects(rect) else { return false }

        problemPopover?.close()
        let popover = NSPopover()
        popover.behavior = .transient
        // Size it explicitly: left to itself the hosting view can lay the text out at the wrong
        // width and cut the message off after its first line.
        let host = NSHostingController(rootView: ProblemMessagesPopover(problems: matching))
        host.sizingOptions = []
        popover.contentViewController = host
        popover.contentSize = host.sizeThatFits(in: NSSize(width: ProblemMessagesPopover.width, height: 10_000))
        problemPopover = popover
        popover.show(relativeTo: rect, of: textView, preferredEdge: .maxY)
        return true
    }

    private func drawReviewMarker(for line: Int, fragmentRect: NSRect, insetY: CGFloat, textView: NSTextView) {
        guard !reviewThreads.isEmpty else { return }
        let matching = reviewThreads.filter { $0.lineRange?.contains(line) == true }
        guard !matching.isEmpty else { return }
        let hasUnresolved = matching.contains { !$0.isResolved }
        let color: NSColor = hasUnresolved ? .controlAccentColor : .paneTertiaryLabel
        color.setFill()
        let top = convert(NSPoint(x: 0, y: fragmentRect.minY + insetY), from: textView).y
        let height = max(fragmentRect.height, 8)
        let isMultiLine = matching.contains { ($0.lineRange?.count ?? 1) > 1 }
        if isMultiLine {
            let bar = NSRect(x: 2, y: top, width: 3, height: height)
            NSBezierPath(roundedRect: bar, xRadius: 1.5, yRadius: 1.5).fill()
        } else {
            let dotSize: CGFloat = 5
            let dot = NSRect(x: 2, y: top + (height - dotSize) / 2, width: dotSize, height: dotSize)
            NSBezierPath(ovalIn: dot).fill()
        }
    }

    private func drawNumbers() {
        guard let textView, let layoutManager = textView.layoutManager,
              let container = textView.textContainer else { return }
        let index = lines()
        let text = textView.string as NSString
        let font = numberFont
        let inset = textView.textContainerOrigin
        let visible = textView.visibleRect
        let current = index.lineNumber(at: textView.selectedRange().location)
        let width = bounds.width - Self.trailing

        func draw(_ number: Int, fragmentRect: NSRect, baseline: CGFloat) {
            drawReviewMarker(for: number, fragmentRect: fragmentRect, insetY: inset.y, textView: textView)
            let severity = problems.lazy.filter { $0.line == number }.map(\.severity).min { $0.rank < $1.rank }
            let color: NSColor = switch severity {
            case .error: .systemRed
            case .warning: .systemOrange
            case .info, nil: number == current ? .paneLabel : .paneTertiaryLabel
            }
            let attributes: [NSAttributedString.Key: Any] = [
                .font: severity == nil ? font : NSFont.monospacedDigitSystemFont(ofSize: font.pointSize, weight: .bold),
                .foregroundColor: color,
            ]
            let label = String(number) as NSString
            let size = label.size(withAttributes: attributes)
            let y = convert(NSPoint(x: 0, y: fragmentRect.minY + inset.y), from: textView).y + baseline - font.ascender
            label.draw(at: NSPoint(x: width - size.width, y: y), withAttributes: attributes)
        }

        let glyphs = layoutManager.glyphRange(forBoundingRect: visible.offsetBy(dx: -inset.x, dy: -inset.y),
                                              in: container)
        layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { fragment, _, _, range, _ in
            let start = layoutManager.characterIndexForGlyph(at: range.location)
            guard index.isLineStart(start) else { return }
            let baseline = layoutManager.location(forGlyphAt: range.location).y
            draw(index.lineNumber(at: start), fragmentRect: fragment, baseline: baseline)
        }
        // The empty last line after a trailing line break has no glyphs.
        let extra = layoutManager.extraLineFragmentRect
        if !extra.isEmpty, extra.maxY + inset.y >= visible.minY, extra.minY + inset.y <= visible.maxY {
            draw(index.lineNumber(at: text.length), fragmentRect: extra,
                 baseline: textView.font?.ascender ?? font.ascender)
        }
    }
}

/// The messages of the task problems on one editor line, shown after jumping from the Problems
/// list or task output, or when clicking a highlighted line number.
private struct ProblemMessagesPopover: View {
    static let width: CGFloat = 420
    let problems: [TaskProblem]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(problems) { problem in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: problem.severity.symbolName)
                        .foregroundStyle(problem.severity.color)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(problem.message)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("\(problem.taskLabel) · line \(problem.locationLabel)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(12)
        .frame(width: Self.width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}
