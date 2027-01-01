#if os(iOS)
import EditorCore
import PreWorkspaceUI
import SwiftUI

/// A request to select and show a range. Each request has its own identity, so asking for the
/// same place twice shows it twice.
struct CodeJump: Equatable {
    var id: AnyHashable = UUID()
    let range: NSRange
    /// Shows the task problems on this line in a popover after the jump.
    var problemLine: Int?
}

/// A code file's text with the Mac editor's syntax colors and line numbers. Lines always wrap.
struct CodeTextView: UIViewRepresentable {
    let text: String
    let fileName: String
    let settings: ResolvedSettings
    var jump: CodeJump?
    /// Task problems in this file; their line numbers take the severity color.
    var problems: [TaskProblem] = []
    var selectionChanged: (NSRange) -> Void = { _ in }
    /// Receives the text after each edit; nil makes the view read only.
    var edited: ((String) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> CodeContainer { context.coordinator.container }

    func updateUIView(_ view: CodeContainer, context: Context) { context.coordinator.update(self) }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate, @MainActor NSTextStorageDelegate {
        let container = CodeContainer()
        private let syntax = SyntaxColorer()
        private var parent: CodeTextView?
        private var textView: CodeContainer.TextView { container.textView }
        private var storage: NSTextStorage { textView.textStorage }
        /// What the view holds, as the same string the model got, so comparing them is cheap.
        private var text = ""
        /// The view's text, kept up to date edit by edit: copying a large file's whole text out of
        /// the view on every key is slow. Nil when it has to be read from the view again.
        private var mirror: String?
        private var fileName: String?
        private var languageID: String?
        private var jumpID: AnyHashable?
        /// True while the view takes on text from the model, which needs no report back.
        private var isSyncing = false

        override init() {
            super.init()
            textView.delegate = self
            storage.delegate = self
            if let manager = textView.textLayoutManager { syntax.attach(manager, storage: storage) }
            syntax.redisplay = { [weak self] in self?.textView.redisplayTextSurfaces() }
            textView.placed = { [weak self] in self?.syntax.placed($0) }
            textView.didLayout = { [weak self] in
                self?.syntax.colorPlaced()
                self?.container.gutter.setNeedsDisplay()
            }
        }

        func update(_ view: CodeTextView) {
            let isFirst = parent == nil
            parent = view
            if textView.isEditable != (view.edited != nil) { textView.isEditable = view.edited != nil }
            if isFirst || view.text != text {
                if isFirst { setWholeText(view.text) } else { replaceText(with: view.text) }
                // Tasks read the selection, and changes made while syncing aren't reported.
                view.selectionChanged(textView.selectedRange)
            }
            if fileName != view.fileName {
                fileName = view.fileName
                let registry = SyntaxRegistry.builtIn
                let firstLine = String(text.prefix(256).prefix { !$0.isNewline })
                let language = registry.forFile(named: view.fileName, firstLine: firstLine)
                languageID = language?.id
                syntax.setLanguage(language, registry: registry)
            }
            container.showsLineNumbers = view.settings.bool(for: .editorLineNumbers, language: languageID)
            container.gutter.problems = view.problems
            if let jump = view.jump, jump.id != jumpID {
                jumpID = jump.id
                container.show(jump.range, problemLine: jump.problemLine)
            }
        }

        private func setWholeText(_ new: String) {
            isSyncing = true
            textView.text = new
            textView.selectedRange = NSRange(location: 0, length: 0)
            isSyncing = false
            text = new
            mirror = new
            container.gutter.lines = LineIndex(storage.mutableString)
            container.updateGutter()
        }

        /// Takes on a change made elsewhere (a reload, a resolved conflict) by replacing only the
        /// lines that differ. That keeps the cursor and scroll position, and Undo brings them back.
        private func replaceText(with new: String) {
            guard textView.isEditable else { return setWholeText(new) }
            let old = storage.mutableString
            let fresh = new as NSString
            let shared = min(old.length, fresh.length)
            var start = 0
            while start < shared, old.character(at: start) == fresh.character(at: start) { start += 1 }
            start = min(old.lineRange(for: NSRange(location: start, length: 0)).location,
                        fresh.lineRange(for: NSRange(location: start, length: 0)).location)
            var tail = 0
            while tail < shared - start,
                  old.character(at: old.length - 1 - tail) == fresh.character(at: fresh.length - 1 - tail) { tail += 1 }
            // Back to a line start in both, so no character or line break is split.
            while tail > 0, !Self.startsLine(old, old.length - tail) || !Self.startsLine(fresh, fresh.length - tail) { tail -= 1 }

            let oldEnd = old.length - tail, delta = fresh.length - old.length
            /// Where a position in the old text is in the new one.
            func moved(_ offset: Int) -> Int {
                offset >= oldEnd ? offset + delta : min(offset, max(start, oldEnd + delta))
            }
            let selection = textView.selectedRange, scroll = textView.contentOffset
            isSyncing = true
            if textView.markedTextRange != nil { textView.unmarkText() }
            if let from = textView.position(from: textView.beginningOfDocument, offset: start),
               let to = textView.position(from: from, offset: old.length - tail - start),
               let range = textView.textRange(from: from, to: to) {
                textView.replace(range, withText: fresh.substring(with: NSRange(location: start, length: fresh.length - tail - start)))
            }
            let from = moved(selection.location)
            textView.selectedRange = NSRange(location: from, length: max(0, moved(NSMaxRange(selection)) - from))
            textView.setContentOffset(scroll, animated: false)
            isSyncing = false
            if storage.mutableString.isEqual(to: new) {
                text = new
                mirror = new
            } else {
                setWholeText(new)
            }
        }

        private static func startsLine(_ text: NSString, _ offset: Int) -> Bool {
            offset == 0 || offset == text.length || text.character(at: offset - 1) == 0x0A
        }

        func textStorage(_ textStorage: NSTextStorage, didProcessEditing mask: NSTextStorage.EditActions,
                         range: NSRange, changeInLength delta: Int) {
            guard mask.contains(.editedCharacters) else { return }
            mirror(range, changeInLength: delta)
            syntax.edited(at: range.location)
            container.gutter.lines.apply(editedRange: range, changeInLength: delta, in: storage.mutableString)
        }

        private func mirror(_ range: NSRange, changeInLength delta: Int) {
            guard !isSyncing, mirror != nil else { mirror = nil; return }
            let new = storage.mutableString
            /// An edit inside an emoji's surrogate pair can't be applied to a `String`.
            func splitsPair(_ offset: Int) -> Bool {
                offset > 0 && UTF16.isLeadSurrogate(new.character(at: offset - 1))
                    || offset < new.length && UTF16.isTrailSurrogate(new.character(at: offset))
            }
            guard !splitsPair(range.location), !splitsPair(NSMaxRange(range)),
                  let old = Range(NSRange(location: range.location, length: range.length - delta), in: mirror!) else {
                mirror = nil
                return
            }
            mirror!.replaceSubrange(old, with: new.substring(with: range))
        }

        func textViewDidChange(_ textView: UITextView) {
            container.updateGutter()
            guard !isSyncing else { return }
            if mirror == nil {
                mirror = textView.text
                mirror?.makeContiguousUTF8()
            }
            text = mirror ?? ""
            parent?.edited?(text)
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            container.gutter.setNeedsDisplay()
            if !isSyncing { parent?.selectionChanged(textView.selectedRange) }
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) { container.gutter.setNeedsDisplay() }
    }
}

/// The text view with the line numbers drawn over its left inset, so a drag that starts on the
/// numbers scrolls too.
final class CodeContainer: UIView, UIGestureRecognizerDelegate, UIPopoverPresentationControllerDelegate {
    final class TextView: UITextView {
        var placed: (NSTextLayoutFragment) -> Void = { _ in }
        var didLayout: () -> Void = {}

        override func textViewportLayoutController(_ controller: NSTextViewportLayoutController,
                                                   configureRenderingSurfaceFor fragment: NSTextLayoutFragment) {
            placed(fragment)
            super.textViewportLayoutController(controller, configureRenderingSurfaceFor: fragment)
        }

        override func textViewportLayoutControllerDidLayout(_ controller: NSTextViewportLayoutController) {
            super.textViewportLayoutControllerDidLayout(controller)
            didLayout()
        }

        /// Changing rendering attributes doesn't redraw a fragment that is already drawn.
        func redisplayTextSurfaces() {
            func mark(_ view: UIView) {
                view.setNeedsDisplay()
                view.subviews.forEach(mark)
            }
            mark(self)
        }
    }

    // Never read `textView.layoutManager`: that switches the view to TextKit 1.
    let textView = TextView(usingTextLayoutManager: true)
    let gutter = CodeGutter()
    private var pendingRange: NSRange?
    private var pendingProblemLine: Int?
    private var problemTask: Task<Void, Never>?
    private weak var problemPopover: UIViewController?

    var showsLineNumbers = true {
        didSet { if showsLineNumbers != oldValue { updateGutter() } }
    }

    init() {
        super.init(frame: .zero)
        textView.backgroundColor = .clear
        textView.textColor = .paneLabel
        textView.autocorrectionType = .no
        textView.autocapitalizationType = .none
        textView.spellCheckingType = .no
        textView.smartQuotesType = .no
        textView.smartDashesType = .no
        textView.smartInsertDeleteType = .no
        textView.inlinePredictionType = .no
        textView.alwaysBounceVertical = true
        textView.isFindInteractionEnabled = true
        gutter.textView = textView
        gutter.backgroundColor = .clear
        gutter.isUserInteractionEnabled = false
        gutter.contentMode = .redraw
        gutter.clipsToBounds = true
        addSubview(textView)
        addSubview(gutter)
        let tap = UITapGestureRecognizer(target: self, action: #selector(tappedProblemNumber))
        tap.delegate = self
        textView.addGestureRecognizer(tap)
        updateFont()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: CodeContainer, _) in view.updateFont() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func updateFont() {
        let size = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traitCollection).pointSize
        textView.font = .monospacedSystemFont(ofSize: size, weight: .regular)
        updateGutter()
    }

    /// Fits the gutter to the line count and font.
    func updateGutter() {
        let width = showsLineNumbers ? gutter.fittingWidth : 0
        gutter.isHidden = !showsLineNumbers
        let insets = UIEdgeInsets(top: 8, left: showsLineNumbers ? width : 6, bottom: 8, right: 6)
        if textView.textContainerInset != insets { textView.textContainerInset = insets }
        if gutter.frame.width != width { setNeedsLayout() }
        gutter.setNeedsDisplay()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        textView.frame = bounds
        gutter.frame = CGRect(x: 0, y: 0, width: showsLineNumbers ? gutter.fittingWidth : 0, height: bounds.height)
        showPendingRange()
    }

    /// Selects `range` and brings its line into view, once the view has a size.
    func show(_ range: NSRange, problemLine: Int? = nil) {
        pendingRange = range
        pendingProblemLine = problemLine
        problemTask?.cancel()
        setNeedsLayout()
    }

    private func showPendingRange() {
        guard let range = pendingRange, window != nil, bounds.height > 0 else { return }
        pendingRange = nil
        guard NSMaxRange(range) <= textView.textStorage.length else { return }
        textView.layoutIfNeeded()
        textView.selectedRange = range
        guard let manager = textView.textLayoutManager, let location = manager.location(at: range.location) else { return }
        // TextKit 2 only estimates the height of text it hasn't laid out, and corrects itself as it
        // goes: ask it where the line is, go there, and repeat until the line is on screen.
        for _ in 0..<4 {
            if let y = manager.segmentRect(for: NSRange(location: range.location, length: 0))?.midY, isOnScreen(y) { break }
            let y = manager.textViewportLayoutController.relocateViewport(to: location) + textView.textContainerInset.top
            let top = -textView.adjustedContentInset.top
            textView.setContentOffset(CGPoint(x: 0, y: max(top, y - textView.bounds.height * 0.4)), animated: false)
            textView.setNeedsLayout()
            textView.layoutIfNeeded()
        }
        // Near the end of the text there may be less than a screenful below the line.
        let end = max(-textView.adjustedContentInset.top,
                      textView.contentSize.height - textView.bounds.height + textView.adjustedContentInset.bottom)
        if textView.contentOffset.y > end { textView.setContentOffset(CGPoint(x: 0, y: end), animated: false) }
        textView.scrollRangeToVisible(range)
        if let line = pendingProblemLine {
            pendingProblemLine = nil
            showProblemsWhenSettled(atLine: line, offset: range.location)
        }
    }

    // MARK: Problems

    /// Waits for the opening animation, and for an alert that led here to go away: UIKit ignores a
    /// popover presented over one.
    private func showProblemsWhenSettled(atLine line: Int, offset: Int) {
        problemTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Motion.duration + 0.1))
            for _ in 0..<20 {
                guard !Task.isCancelled, let self, self.window != nil else { return }
                guard self.presenter?.presentedViewController != nil else { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard !Task.isCancelled else { return }
            self?.showProblems(atLine: line, offset: offset)
        }
    }

    private var presenter: UIViewController? {
        var responder: UIResponder? = next
        while let current = responder {
            if let controller = current as? UIViewController { return controller }
            responder = current.next
        }
        return nil
    }

    /// Points the popover at the wrapped row holding `offset`; the line's first row may be off screen.
    private func showProblems(atLine line: Int, offset: Int) {
        let matching = gutter.problems.filter { $0.line == line }.sorted { $0.severity.rank < $1.severity.rank }
        guard !matching.isEmpty, let window, let presenter, presenter.presentedViewController == nil,
              let manager = textView.textLayoutManager else { return }
        let content = gutter.lines.contentRange(forLine: line, in: textView.textStorage.mutableString)
        let start = min(max(offset, content.location), NSMaxRange(content))
        guard let row = manager.segmentRect(for: NSRange(location: start, length: NSMaxRange(content) - start)) else { return }
        let rect = CGRect(x: row.minX + textView.textContainerInset.left,
                          y: row.minY + textView.textContainerInset.top - textView.contentOffset.y,
                          width: max(row.width, 1), height: row.height).intersection(bounds)
        guard !rect.isNull, !rect.isEmpty else { return }

        let messages = ProblemMessages(problems: matching, width: min(ProblemMessages.width, window.bounds.width - 40))
        let size = UIHostingController(rootView: messages)
            .sizeThatFits(in: CGSize(width: ProblemMessages.width, height: .greatestFiniteMagnitude))
        let host = UIHostingController(rootView: ScrollView { messages }.scrollBounceBehavior(.basedOnSize))
        host.modalPresentationStyle = .popover
        host.preferredContentSize = size
        host.popoverPresentationController?.sourceView = self
        host.popoverPresentationController?.sourceRect = rect
        host.popoverPresentationController?.permittedArrowDirections = [.up, .down]
        host.popoverPresentationController?.delegate = self
        problemPopover = host
        presenter.present(host, animated: true)
    }

    /// Stays a popover in a narrow window instead of becoming a sheet.
    func adaptivePresentationStyle(for controller: UIPresentationController,
                                   traitCollection: UITraitCollection) -> UIModalPresentationStyle { .none }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window == nil else { return }
        problemTask?.cancel()
        problemPopover?.dismiss(animated: false)
    }

    @objc private func tappedProblemNumber(_ tap: UITapGestureRecognizer) {
        guard let line = gutter.problemLine(at: tap.location(in: gutter)) else { return }
        let rowStart = CGPoint(x: textView.textContainerInset.left, y: tap.location(in: textView).y)
        guard let position = textView.closestPosition(to: rowStart) else { return }
        showProblems(atLine: line, offset: textView.offset(from: textView.beginningOfDocument, to: position))
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        gutter.problemLine(at: touch.location(in: gutter)) != nil
    }

    /// A tap on a problem's number shows its message instead of moving the cursor; drags still scroll.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        !(other is UIPanGestureRecognizer)
    }

    private func isOnScreen(_ y: CGFloat) -> Bool {
        let visible = textView.bounds.inset(by: textView.adjustedContentInset)
        return visible.insetBy(dx: 0, dy: min(visible.height * 0.15, 40)).contains(CGPoint(x: visible.midX, y: y + textView.textContainerInset.top))
    }
}

/// Numbers the first row of each line; the cursor's line is drawn in the primary text color.
final class CodeGutter: UIView {
    weak var textView: UITextView?
    var lines = LineIndex()
    var problems: [TaskProblem] = [] {
        didSet { if problems != oldValue { setNeedsDisplay() } }
    }

    private static let leading: CGFloat = 10
    private static let trailing: CGFloat = 4

    private var font: UIFont {
        .monospacedDigitSystemFont(ofSize: max(9, (textView?.font?.pointSize ?? 17) - 2), weight: .regular)
    }

    var fittingWidth: CGFloat {
        let digits = max(String(lines.lineCount).count, 2)
        return ceil(("8" as NSString).size(withAttributes: [.font: font]).width * CGFloat(digits)) + Self.leading + Self.trailing
    }

    /// The line whose number is at `point`, if it has problems.
    func problemLine(at point: CGPoint) -> Int? {
        guard !problems.isEmpty, !isHidden, bounds.contains(point), let textView, let manager = textView.textLayoutManager else { return nil }
        let y = point.y + textView.contentOffset.y - textView.textContainerInset.top
        guard let fragment = manager.textLayoutFragment(for: CGPoint(x: 0, y: max(0, y))) else { return nil }
        let line = lines.lineNumber(at: manager.offset(of: fragment.rangeInElement.location))
        return problems.contains { $0.line == line } ? line : nil
    }

    override func draw(_ rect: CGRect) {
        guard let textView, let manager = textView.textLayoutManager else { return }
        let font = font
        let top = textView.textContainerInset.top - textView.contentOffset.y
        let current = lines.lineNumber(at: textView.selectedRange.location)

        func draw(_ number: Int, _ line: CGRect, _ baseline: CGFloat) {
            let label = String(number) as NSString
            let severity = problems.lazy.filter { $0.line == number }.map(\.severity).min { $0.rank < $1.rank }
            let color: UIColor = switch severity {
            case .error: .systemRed
            case .warning: .systemOrange
            case .info, nil: number == current ? .paneLabel : .paneTertiaryLabel
            }
            let attributes: [NSAttributedString.Key: Any] = [
                .font: severity == nil ? font : .monospacedDigitSystemFont(ofSize: font.pointSize, weight: .bold),
                .foregroundColor: color,
            ]
            let width = label.size(withAttributes: attributes).width
            label.draw(at: CGPoint(x: bounds.width - Self.trailing - width, y: top + line.minY + baseline - font.ascender),
                       withAttributes: attributes)
        }

        let length = textView.textStorage.length
        guard length > 0 else { return draw(1, .zero, textView.font?.ascender ?? font.ascender) }
        manager.enumerateNumberedLines(lines, length: length, above: bounds.height - top, draw)
    }
}
#endif
