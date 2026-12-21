import AppKit
import SwiftUI
import EditorCore
import PreWorkspaceUI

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

    /// The text view's width without word wrap; nil wraps to the visible width.
    var textWidth: CGFloat? {
        didSet { if textWidth != oldValue { needsLayout = true } }
    }

    override func layout() {
        super.layout()
        let width = showsGutter ? gutter.width : 0
        gutter.frame = NSRect(x: 0, y: 0, width: width, height: bounds.height)
        scrollView.frame = NSRect(x: width, y: 0, width: max(bounds.width - width, 0), height: bounds.height)
        // The text view is never horizontally resizable (see `FileBuffer.applyWordWrap`): it fills
        // the visible width, or `textWidth` when that is wider.
        if let textView = scrollView.documentView as? NSTextView {
            let contentWidth = max(scrollView.contentSize.width, textWidth ?? 0, 1)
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
    private var pendingProblemLine: Int?

    /// Shows the problems on `line` once the editor sits in its final container. After a jump
    /// from Problems the editor first rides in the opening animation's copy, then moves to the
    /// real pane or popup, and AppKit closes a popover whose anchor moves.
    func showProblemsWhenSettled(atLine line: Int) {
        pendingProblemLine = line
        showPendingProblems()
    }

    private func showPendingProblems() {
        guard let line = pendingProblemLine, window != nil,
              let container = enclosingFillView, !container.isOpenerClone else { return }
        pendingProblemLine = nil
        showProblems(atLine: line)
    }

    private var enclosingFillView: FillView? {
        var view = superview
        while let current = view, !(current is FillView) { view = current.superview }
        return view as? FillView
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, pendingProblemLine != nil else { return }
        // Once the new container has laid the editor out.
        DispatchQueue.main.async { [weak self] in self?.showPendingProblems() }
    }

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
              let textView, let manager = textView.textLayoutManager else {
            super.mouseDown(with: event)
            return
        }
        let point = textView.convert(convert(event.locationInWindow, from: nil), from: self)
        let containerPoint = CGPoint(x: 0, y: max(0, point.y - textView.textContainerOrigin.y))
        guard let fragment = manager.textLayoutFragment(for: containerPoint) else {
            super.mouseDown(with: event)
            return
        }
        let line = lines().lineNumber(at: manager.offset(of: fragment.rangeInElement.location))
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
              let manager = textView.textLayoutManager, let text = textView.textStorage?.mutableString,
              let location = manager.location(at: lines().offset(line: line, column: 1, in: text)) else { return false }
        manager.ensureLayout(for: NSTextRange(location: location))
        guard let fragment = manager.textLayoutFragment(for: location),
              let first = fragment.textLineFragments.first else { return false }
        let origin = textView.textContainerOrigin
        var rect = first.typographicBounds.offsetBy(dx: fragment.layoutFragmentFrame.minX + origin.x,
                                                    dy: fragment.layoutFragmentFrame.minY + origin.y)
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

    /// Numbers the first line of each paragraph in the viewport. The walk stops at the viewport
    /// end; see `NSTextLayoutManager.viewportOffsets`.
    private func drawNumbers() {
        guard let textView, let manager = textView.textLayoutManager,
              let storage = textView.textStorage else { return }
        let index = lines()
        let length = storage.length
        let font = numberFont
        let inset = textView.textContainerOrigin
        let current = index.lineNumber(at: textView.selectedRange().location)
        let width = bounds.width - Self.trailing

        func draw(_ number: Int, lineRect: NSRect, baseline: CGFloat) {
            drawReviewMarker(for: number, fragmentRect: lineRect, insetY: inset.y, textView: textView)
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
            let y = convert(NSPoint(x: 0, y: lineRect.minY + inset.y), from: textView).y + baseline - font.ascender
            label.draw(at: NSPoint(x: width - size.width, y: y), withAttributes: attributes)
        }

        guard length > 0 else {
            let height = textView.font.map { ceil($0.ascender - $0.descender + $0.leading) } ?? 16
            draw(1, lineRect: NSRect(x: 0, y: 0, width: 1, height: height), baseline: textView.font?.ascender ?? font.ascender)
            return
        }
        guard let viewport = manager.textViewportLayoutController.viewportRange else { return }
        let end = manager.offset(of: viewport.endLocation)
        let bottom = convert(NSPoint(x: 0, y: bounds.maxY), to: textView).y - inset.y
        manager.enumerateTextLayoutFragments(from: viewport.location, options: [.ensuresLayout]) { fragment in
            let start = manager.offset(of: fragment.rangeInElement.location)
            if start >= end && start < length { return false }
            let frame = fragment.layoutFragmentFrame
            if frame.minY > bottom { return false }
            for (position, line) in fragment.textLineFragments.enumerated() {
                let number: Int
                if position == 0, index.isLineStart(start) {
                    number = index.lineNumber(at: start)
                } else if line.characterRange.length == 0, line.characterRange.location > 0 {
                    // The empty last line after a trailing line break.
                    number = index.lineNumber(at: length)
                } else {
                    continue
                }
                let rect = line.typographicBounds.offsetBy(dx: frame.minX, dy: frame.minY)
                draw(number, lineRect: rect, baseline: line.glyphOrigin.y)
            }
            return start < length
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
