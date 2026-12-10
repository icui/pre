import AppKit
import EditorCore
import PDFKit
import SwiftUI

// MARK: - Shared NSTextView Find Match Highlighting

/// Draws passive and active in-page Find match backgrounds inside any TextKit 1 `NSLayoutManager`,
/// shared by `SyntaxLayoutManager` (code editor) and `FindHighlightLayoutManager` (diffs, commits,
/// past terminal output) so match highlighting looks identical across panes.
enum FindMatchHighlighter {
    static func collectRects(
        matches: [NSRange],
        activeIndex: Int?,
        in layoutManager: NSLayoutManager,
        glyphsToShow: NSRange,
        origin: NSPoint
    ) -> (passive: [NSRect], active: [NSRect]) {
        let textLength = layoutManager.textStorage?.length ?? 0
        guard !matches.isEmpty, glyphsToShow.length > 0,
              let container = layoutManager.textContainers.first, textLength > 0 else {
            return ([], [])
        }
        let visibleChars = layoutManager.characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        let visibleStart = visibleChars.location
        let visibleEnd = NSMaxRange(visibleChars)

        var low = 0
        var high = matches.count
        while low < high {
            let mid = (low + high) / 2
            if NSMaxRange(matches[mid]) <= visibleStart {
                low = mid + 1
            } else {
                high = mid
            }
        }

        var passive: [NSRect] = []
        var active: [NSRect] = []
        var index = low
        while index < matches.count {
            let match = matches[index]
            if match.location >= visibleEnd { break }
            if match.location >= 0, match.length > 0, NSMaxRange(match) <= textLength {
                let clipped = NSIntersectionRange(match, visibleChars)
                if clipped.length > 0 {
                    let glyphRange = layoutManager.glyphRange(forCharacterRange: clipped, actualCharacterRange: nil)
                    let isActive = index == activeIndex
                    layoutManager.enumerateEnclosingRects(
                        forGlyphRange: glyphRange,
                        withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                        in: container
                    ) { rect, _ in
                        let shifted = rect.offsetBy(dx: origin.x, dy: origin.y)
                        if isActive {
                            active.append(shifted)
                        } else {
                            passive.append(shifted)
                        }
                    }
                }
            }
            index += 1
        }
        return (passive, active)
    }

    static func drawPassive(_ rects: [NSRect]) {
        guard !rects.isEmpty else { return }
        NSColor.findHighlightColor.withAlphaComponent(0.24).setFill()
        for rect in rects {
            NSBezierPath(roundedRect: rect.insetBy(dx: -1, dy: 0), xRadius: 2.5, yRadius: 2.5).fill()
        }
    }

    static func drawActive(_ rects: [NSRect], in layoutManager: NSLayoutManager) {
        guard !rects.isEmpty else { return }
        let textView = layoutManager.firstTextView
        let editorFocused = MainActor.assumeIsolated { textView?.window?.firstResponder === textView }
        let fillColor = NSColor.findHighlightColor.withAlphaComponent(editorFocused ? 0.30 : 0.48)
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

/// TextKit 1 layout manager for read-only `NSTextView` panes (diffs, commits, terminal history)
/// that renders passive and active Find match highlights identically to `SyntaxLayoutManager`.
final class FindHighlightLayoutManager: NSLayoutManager {
    private var findMatches: [NSRange] = []
    private var activeFindMatchIndex: Int?

    @MainActor
    func setFindMatches(_ matches: [NSRange], activeIndex: Int?) {
        findMatches = matches
        activeFindMatchIndex = activeIndex
        if let view = firstTextView {
            view.setNeedsDisplay(view.visibleRect)
        }
    }

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        let rects = FindMatchHighlighter.collectRects(
            matches: findMatches,
            activeIndex: activeFindMatchIndex,
            in: self,
            glyphsToShow: glyphsToShow,
            origin: origin
        )
        FindMatchHighlighter.drawPassive(rects.passive)
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
        FindMatchHighlighter.drawActive(rects.active, in: self)
    }
}

// MARK: - Read-Only NSTextView Find Controller

/// Drives `EditorFindBar` for read-only `NSTextView` panes (`PatchText`, past commits,
/// branch diffs, file comparisons, past terminal output).
@MainActor
final class ReadOnlyTextFindController: ObservableObject, FindBarController {
    let findState = EditorFindState()
    var supportsUseSelectionForFind: Bool { true }
    var findDisplayName: String?

    weak var textView: NSTextView?
    weak var layoutManager: FindHighlightLayoutManager?

    init(displayName: String? = nil) {
        self.findDisplayName = displayName
    }

    func attach(textView: NSTextView, layoutManager: FindHighlightLayoutManager) {
        self.textView = textView
        self.layoutManager = layoutManager
        syncHighlights()
    }

    func textDidChange() {
        if findState.isPresented {
            updateFindMatches(jumpToNearest: false)
        } else {
            syncHighlights()
        }
    }

    private var selectedSingleLineText: String? {
        guard let textView, let storage = textView.textStorage else { return nil }
        let range = textView.selectedRange()
        guard range.length > 0, NSMaxRange(range) <= storage.length else { return nil }
        let text = storage.mutableString.substring(with: range)
        return text.contains("\n") || text.contains("\r") ? nil : text
    }

    func presentFind(query: String? = nil) {
        let wasPresented = findState.isPresented
        let wasFindFocused = findState.isFindFieldFocused(textView?.window?.firstResponder)

        if !wasPresented || query != nil {
            findState.searchAnchor = textView?.selectedRange().location ?? 0
        }

        if let query {
            findState.queryText = query
            FindPasteboard.write(query)
        } else if let selected = selectedSingleLineText, (!wasPresented || !wasFindFocused) {
            findState.queryText = selected
            FindPasteboard.write(selected)
        } else if !wasPresented, let shared = FindPasteboard.read(), !shared.isEmpty {
            findState.queryText = shared
        }

        findState.isPresented = true
        updateFindMatches(jumpToNearest: !wasPresented || query != nil)
        findState.findFocusRequest += 1
    }

    func findQueryChanged() {
        FindPasteboard.write(findState.queryText)
        updateFindMatches(jumpToNearest: true)
    }

    func updateFindMatches(jumpToNearest: Bool) {
        let pattern = findState.queryText
        guard !pattern.isEmpty, let textView, let storage = textView.textStorage else {
            findState.updateResults(matches: [], wasTruncated: false, activeIndex: nil, error: nil)
            syncHighlights()
            return
        }

        do {
            let result = try DocumentSearch.findMatches(
                pattern: pattern,
                in: storage.mutableString,
                options: findState.options
            )
            let selection = textView.selectedRange()
            let activeIndex: Int?
            if jumpToNearest {
                activeIndex = DocumentSearch.nearestMatchIndex(in: result.ranges, from: findState.searchAnchor)
            } else {
                activeIndex = DocumentSearch.exactMatchIndex(in: result.ranges, selection: selection)
                    ?? DocumentSearch.nearestMatchIndex(in: result.ranges, from: selection.location)
            }
            findState.updateResults(
                matches: result.ranges,
                wasTruncated: result.wasTruncated,
                activeIndex: activeIndex,
                error: nil
            )
            if jumpToNearest, let activeIndex, result.ranges.indices.contains(activeIndex) {
                selectAndScrollToMatch(result.ranges[activeIndex], showIndicator: false)
            } else {
                syncHighlights()
            }
        } catch let error as SearchError {
            findState.updateResults(matches: [], wasTruncated: false, activeIndex: nil, error: error.message)
            syncHighlights()
        } catch {
            findState.updateResults(matches: [], wasTruncated: false, activeIndex: nil, error: error.localizedDescription)
            syncHighlights()
        }
    }

    func findNext() { step(forward: true) }
    func findPrevious() { step(forward: false) }

    private func step(forward: Bool) {
        guard let textView else { return }
        if findState.queryText.isEmpty, let shared = FindPasteboard.read(), !shared.isEmpty {
            findState.queryText = shared
        }
        guard !findState.queryText.isEmpty else {
            presentFind(query: nil)
            return
        }
        if findState.matches.isEmpty && findState.errorMessage == nil {
            updateFindMatches(jumpToNearest: false)
        }
        guard !findState.matches.isEmpty else {
            NSSound.beep()
            return
        }
        let selection = textView.selectedRange()
        let nextIndex = forward
            ? DocumentSearch.nextMatchIndex(in: findState.matches, currentSelection: selection)
            : DocumentSearch.previousMatchIndex(in: findState.matches, currentSelection: selection)
        guard let nextIndex, findState.matches.indices.contains(nextIndex) else {
            NSSound.beep()
            return
        }
        let target = findState.matches[nextIndex]
        findState.activeMatchIndex = nextIndex
        findState.searchAnchor = target.location
        selectAndScrollToMatch(target, showIndicator: true)
    }

    func useSelectionForFind() {
        guard let textView, let storage = textView.textStorage else { NSSound.beep(); return }
        let range = textView.selectedRange()
        guard range.length > 0, NSMaxRange(range) <= storage.length else { NSSound.beep(); return }
        let selected = storage.mutableString.substring(with: range)
        findState.queryText = selected
        findState.searchAnchor = range.location
        FindPasteboard.write(selected)
        updateFindMatches(jumpToNearest: false)
        if let exact = DocumentSearch.exactMatchIndex(in: findState.matches, selection: range) {
            findState.activeMatchIndex = exact
            syncHighlights()
        }
    }

    func closeFind() {
        guard findState.isPresented else { return }
        findState.isPresented = false
        syncHighlights()
        if let textView, let window = textView.window {
            window.makeFirstResponder(textView)
        }
    }

    func countMatchesForUnifiedInput(pattern: String) -> DocumentMatchCount? {
        guard let storage = textView?.textStorage else { return nil }
        return try? DocumentSearch.countMatches(
            pattern: pattern,
            in: storage.mutableString,
            options: findState.options,
            maxMatches: 1_000
        )
    }

    private func selectAndScrollToMatch(_ range: NSRange, showIndicator: Bool) {
        guard let textView, let storage = textView.textStorage else { return }
        let clampedLoc = max(0, min(storage.length, range.location))
        let clampedLen = max(0, min(storage.length - clampedLoc, range.length))
        let target = NSRange(location: clampedLoc, length: clampedLen)
        textView.setSelectedRange(target)
        textView.scrollRangeToVisible(target)
        syncHighlights()
        if showIndicator && target.length > 0 {
            textView.showFindIndicator(for: target)
        }
    }

    private func syncHighlights() {
        if findState.isPresented && !findState.matches.isEmpty {
            layoutManager?.setFindMatches(findState.matches, activeIndex: findState.activeMatchIndex)
        } else {
            layoutManager?.setFindMatches([], activeIndex: nil)
        }
    }
}

// MARK: - Segmented SwiftUI Content Find Controller

/// Drives `EditorFindBar` for SwiftUI multi-block panes (hunk-based file diffs, User Guide,
/// Markdown Preview) with passive + active match highlighting and `ScrollViewReader` scrolling.
@MainActor
final class SegmentedFindController: ObservableObject, FindBarController {
    struct Segment {
        let id: AnyHashable
        let text: String
        /// Optional mapper from a match's UTF-16 offset in `text` to a finer `ScrollViewReader` ID
        /// (e.g. a chunk inside a tall fenced code block). Defaults to `id`.
        var scrollTarget: ((Int) -> AnyHashable)? = nil
    }

    struct Match: Equatable {
        let id: AnyHashable
        let scrollTarget: AnyHashable
        let range: NSRange
    }

    let findState = EditorFindState()
    var findDisplayName: String?

    @Published private(set) var segmentMatches: [Match] = []
    @Published private(set) var scrollRequest: Int = 0
    @Published private(set) var highlightRevision: Int = 0

    /// Plain-text strings per rendered segment (indexed `0..<count`), supplied by simple views.
    var segments: () -> [String] = { [] }
    /// Structured `(id, text)` segments for views with sub-block scroll/highlight targets
    /// (such as long code block chunks and individual table cells).
    var structuredSegments: (() -> [Segment])?

    init(displayName: String? = nil) {
        self.findDisplayName = displayName
    }

    var activeMatchTarget: AnyHashable? {
        guard let index = findState.activeMatchIndex, segmentMatches.indices.contains(index) else { return nil }
        return segmentMatches[index].scrollTarget
    }

    var activeMatchSegment: Int? {
        activeMatchTarget as? Int
    }

    var isHighlighting: Bool {
        findState.isPresented && !findState.queryText.isEmpty && findState.errorMessage == nil && !segmentMatches.isEmpty
    }

    private func resolvedSegments() -> [Segment] {
        if let structuredSegments { return structuredSegments() }
        return segments().enumerated().map { Segment(id: AnyHashable($0.offset), text: $0.element) }
    }

    func presentFind(query: String? = nil) {
        let wasPresented = findState.isPresented
        let trimmed = query?.trimmingCharacters(in: .whitespacesAndNewlines)
        let queryChanged = trimmed.map { !$0.isEmpty && $0 != findState.queryText } ?? false

        if let trimmed, !trimmed.isEmpty {
            findState.queryText = trimmed
            FindPasteboard.write(trimmed)
        } else if !wasPresented, findState.queryText.isEmpty, let shared = FindPasteboard.read(), !shared.isEmpty {
            findState.queryText = shared
        }

        if !wasPresented {
            findState.isPresented = true
            updateFindMatches(jumpToNearest: true)
        } else if queryChanged {
            updateFindMatches(jumpToNearest: true)
        }
        findState.findFocusRequest += 1
    }

    func findQueryChanged() {
        FindPasteboard.write(findState.queryText)
        updateFindMatches(jumpToNearest: true)
    }

    func updateFindMatches(jumpToNearest: Bool) {
        let pattern = findState.queryText
        guard !pattern.isEmpty else {
            segmentMatches = []
            findState.updateMatchCount(0, wasTruncated: false, activeIndex: nil, error: nil)
            highlightRevision += 1
            return
        }

        let items = resolvedSegments()
        var found: [Match] = []
        var truncated = false
        let limit = DocumentSearch.defaultMaxMatches
        do {
            for item in items {
                guard !item.text.isEmpty else { continue }
                let remaining = max(1, limit - found.count)
                let result = try DocumentSearch.findMatches(
                    pattern: pattern,
                    in: item.text as NSString,
                    options: findState.options,
                    maxMatches: remaining
                )
                for range in result.ranges {
                    let target = item.scrollTarget?(range.location) ?? item.id
                    found.append(Match(id: item.id, scrollTarget: target, range: range))
                }
                if result.wasTruncated || found.count >= limit {
                    truncated = true
                    break
                }
            }
        } catch let error as SearchError {
            segmentMatches = []
            findState.updateMatchCount(0, wasTruncated: false, activeIndex: nil, error: error.message)
            highlightRevision += 1
            return
        } catch {
            segmentMatches = []
            findState.updateMatchCount(0, wasTruncated: false, activeIndex: nil, error: error.localizedDescription)
            highlightRevision += 1
            return
        }

        segmentMatches = found
        let active: Int?
        if found.isEmpty {
            active = nil
        } else if jumpToNearest {
            active = 0
        } else {
            active = min(findState.activeMatchIndex ?? 0, found.count - 1)
        }
        findState.updateMatchCount(found.count, wasTruncated: truncated, activeIndex: active, error: nil)
        highlightRevision += 1
        if jumpToNearest, active != nil {
            scrollRequest += 1
        }
    }

    func findNext() { step(forward: true) }
    func findPrevious() { step(forward: false) }

    private func step(forward: Bool) {
        if findState.queryText.isEmpty, let shared = FindPasteboard.read(), !shared.isEmpty {
            findState.queryText = shared
        }
        guard !findState.queryText.isEmpty else {
            presentFind(query: nil)
            return
        }
        if !findState.isPresented {
            findState.isPresented = true
            updateFindMatches(jumpToNearest: false)
        } else if segmentMatches.isEmpty && findState.errorMessage == nil {
            updateFindMatches(jumpToNearest: false)
        }
        guard !segmentMatches.isEmpty else {
            NSSound.beep()
            return
        }
        let count = segmentMatches.count
        let current = findState.activeMatchIndex ?? (forward ? -1 : 0)
        findState.activeMatchIndex = ((current + (forward ? 1 : -1)) % count + count) % count
        highlightRevision += 1
        scrollRequest += 1
    }

    func closeFind() {
        guard findState.isPresented else { return }
        findState.isPresented = false
        highlightRevision += 1
    }

    func countMatchesForUnifiedInput(pattern: String) -> DocumentMatchCount? {
        guard !pattern.isEmpty else { return DocumentMatchCount(count: 0) }
        var total = 0
        var truncated = false
        let limit = 1_000
        for item in resolvedSegments() where !item.text.isEmpty {
            guard let count = try? DocumentSearch.countMatches(
                pattern: pattern,
                in: item.text as NSString,
                options: findState.options,
                maxMatches: max(1, limit - total)
            ) else { return nil }
            total += count.count
            if count.wasTruncated || total >= limit {
                truncated = true
                break
            }
        }
        return DocumentMatchCount(count: total, wasTruncated: truncated)
    }

    /// Highlights all matches in `attributed` belonging to `segmentIndex`, distinguishing the
    /// active match with a stronger yellow highlight matching `SyntaxLayoutManager`.
    func highlighted(_ attributed: AttributedString, segment segmentIndex: Int) -> AttributedString {
        highlighted(attributed, id: AnyHashable(segmentIndex))
    }

    /// Highlights all matches in `attributed` belonging to `id`, distinguishing the active match
    /// with a stronger yellow highlight matching `SyntaxLayoutManager`. When `sliceUTF16Range` is
    /// provided (for a chunked view of a larger searched block), matches are clipped and shifted
    /// into the slice's local coordinates so multiline matches crossing chunk boundaries still render.
    func highlighted(_ attributed: AttributedString, id: AnyHashable, sliceUTF16Range: NSRange? = nil) -> AttributedString {
        guard isHighlighting else { return attributed }
        let plain = String(attributed.characters)
        guard !plain.isEmpty else { return attributed }
        let activeGlobal = findState.activeMatchIndex
        var result = attributed
        let utf16 = plain.utf16
        var changed = false

        for (globalIndex, match) in segmentMatches.enumerated() where match.id == id {
            let localRange: NSRange
            if let slice = sliceUTF16Range {
                let clipped = NSIntersectionRange(match.range, slice)
                guard clipped.length > 0 else { continue }
                localRange = NSRange(location: clipped.location - slice.location, length: clipped.length)
            } else {
                localRange = match.range
            }
            guard localRange.location >= 0, NSMaxRange(localRange) <= utf16.count else { continue }
            guard let lower = String.Index(utf16.index(utf16.startIndex, offsetBy: localRange.location), within: plain),
                  let upper = String.Index(utf16.index(utf16.startIndex, offsetBy: NSMaxRange(localRange)), within: plain),
                  let start = AttributedString.Index(lower, within: result),
                  let end = AttributedString.Index(upper, within: result) else { continue }
            let isActive = globalIndex == activeGlobal
            result[start..<end].backgroundColor = Color(nsColor: .findHighlightColor).opacity(isActive ? 0.62 : 0.26)
            changed = true
        }
        return changed ? result : attributed
    }
}

// MARK: - PDF Preview Find Controller

/// Drives `EditorFindBar` for `PDFPreviewView`, supporting Case, Whole Word, and Regex across
/// PDF pages using `PDFDocument` and `PDFView.highlightedSelections`.
@MainActor
final class PDFFindController: ObservableObject, FindBarController {
    let findState = EditorFindState()
    var supportsUseSelectionForFind: Bool { true }
    var findDisplayName: String?

    weak var pdfView: PDFView?
    private var selections: [PDFSelection] = []

    init(displayName: String? = nil) {
        self.findDisplayName = displayName
    }

    func attach(pdfView: PDFView) {
        self.pdfView = pdfView
        if findState.isPresented {
            updateFindMatches(jumpToNearest: false)
        }
    }

    func documentDidReload() {
        if findState.isPresented {
            updateFindMatches(jumpToNearest: false)
        }
    }

    func presentFind(query: String? = nil) {
        let wasPresented = findState.isPresented
        let wasFindFocused = findState.isFindFieldFocused(pdfView?.window?.firstResponder)

        if let query {
            findState.queryText = query
            FindPasteboard.write(query)
        } else if let selected = pdfView?.currentSelection?.string?.trimmingCharacters(in: .newlines),
                  !selected.isEmpty, !selected.contains("\n"), (!wasPresented || !wasFindFocused) {
            findState.queryText = selected
            FindPasteboard.write(selected)
        } else if !wasPresented, findState.queryText.isEmpty, let shared = FindPasteboard.read(), !shared.isEmpty {
            findState.queryText = shared
        }

        findState.isPresented = true
        updateFindMatches(jumpToNearest: !wasPresented || query != nil)
        findState.findFocusRequest += 1
    }

    func findQueryChanged() {
        FindPasteboard.write(findState.queryText)
        updateFindMatches(jumpToNearest: true)
    }

    func updateFindMatches(jumpToNearest: Bool) {
        let pattern = findState.queryText
        guard !pattern.isEmpty, let pdfView, let document = pdfView.document else {
            selections = []
            pdfView?.highlightedSelections = nil
            findState.updateMatchCount(0, wasTruncated: false, activeIndex: nil, error: nil)
            return
        }

        var found: [PDFSelection] = []
        var truncated = false
        let limit = 2_000
        do {
            for pageIndex in 0..<document.pageCount {
                guard let page = document.page(at: pageIndex), let pageText = page.string, !pageText.isEmpty else { continue }
                let remaining = max(1, limit - found.count)
                let result = try DocumentSearch.findMatches(
                    pattern: pattern,
                    in: pageText as NSString,
                    options: findState.options,
                    maxMatches: remaining
                )
                for range in result.ranges {
                    if let sel = page.selection(for: range) {
                        sel.color = NSColor.findHighlightColor.withAlphaComponent(0.35)
                        found.append(sel)
                    }
                }
                if result.wasTruncated || found.count >= limit {
                    truncated = true
                    break
                }
            }
        } catch let error as SearchError {
            selections = []
            pdfView.highlightedSelections = nil
            findState.updateMatchCount(0, wasTruncated: false, activeIndex: nil, error: error.message)
            return
        } catch {
            selections = []
            pdfView.highlightedSelections = nil
            findState.updateMatchCount(0, wasTruncated: false, activeIndex: nil, error: error.localizedDescription)
            return
        }

        selections = found
        let active: Int? = found.isEmpty ? nil : (jumpToNearest ? 0 : min(findState.activeMatchIndex ?? 0, found.count - 1))
        findState.updateMatchCount(found.count, wasTruncated: truncated, activeIndex: active, error: nil)
        applySelections(scrollToActive: jumpToNearest)
    }

    func findNext() { step(forward: true) }
    func findPrevious() { step(forward: false) }

    private func step(forward: Bool) {
        if findState.queryText.isEmpty, let shared = FindPasteboard.read(), !shared.isEmpty {
            findState.queryText = shared
        }
        guard !findState.queryText.isEmpty else {
            presentFind(query: nil)
            return
        }
        if !findState.isPresented {
            findState.isPresented = true
            updateFindMatches(jumpToNearest: false)
        } else if selections.isEmpty && findState.errorMessage == nil {
            updateFindMatches(jumpToNearest: false)
        }
        guard !selections.isEmpty else {
            NSSound.beep()
            return
        }
        let count = selections.count
        let current = findState.activeMatchIndex ?? (forward ? -1 : 0)
        findState.activeMatchIndex = ((current + (forward ? 1 : -1)) % count + count) % count
        applySelections(scrollToActive: true)
    }

    func useSelectionForFind() {
        guard let selected = pdfView?.currentSelection?.string, !selected.isEmpty else {
            NSSound.beep()
            return
        }
        findState.queryText = selected
        FindPasteboard.write(selected)
        updateFindMatches(jumpToNearest: false)
    }

    func closeFind() {
        guard findState.isPresented else { return }
        findState.isPresented = false
        pdfView?.highlightedSelections = nil
        if let pdfView, let window = pdfView.window {
            window.makeFirstResponder(pdfView)
        }
    }

    private func applySelections(scrollToActive: Bool) {
        guard let pdfView else { return }
        guard findState.isPresented, !selections.isEmpty else {
            pdfView.highlightedSelections = nil
            return
        }
        for (idx, sel) in selections.enumerated() {
            sel.color = idx == findState.activeMatchIndex
                ? NSColor.findHighlightColor.withAlphaComponent(0.75)
                : NSColor.findHighlightColor.withAlphaComponent(0.28)
        }
        pdfView.highlightedSelections = selections
        if scrollToActive, let idx = findState.activeMatchIndex, selections.indices.contains(idx) {
            pdfView.setCurrentSelection(selections[idx], animate: true)
            pdfView.go(to: selections[idx])
        }
    }
}

/// Scroll and highlight target inside Markdown Preview and User Guide articles.
enum MarkdownFindTarget: Hashable {
    case block(Int)
    case codeChunk(block: Int, chunk: Int)
    case tableHeader(block: Int, col: Int)
    case tableCell(block: Int, row: Int, col: Int)
}

/// Splits tall code blocks into screen-sized display/scroll chunks while preserving their
/// UTF-16 ranges in the full code string so multiline regex matches crossing chunk boundaries
/// are still found and highlighted.
enum MarkdownCodeChunks {
    struct Chunk {
        let index: Int
        let text: String
        let utf16Range: NSRange
    }

    static let maxSingleBlockLines = 20
    static let linesPerChunk = 15

    static func chunks(for code: String) -> [Chunk] {
        let lines = code.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count > maxSingleBlockLines else {
            return [Chunk(index: 0, text: code, utf16Range: NSRange(location: 0, length: code.utf16.count))]
        }
        var result: [Chunk] = []
        result.reserveCapacity((lines.count + linesPerChunk - 1) / linesPerChunk)
        var start = 0
        var utf16Offset = 0
        while start < lines.count {
            let end = min(start + linesPerChunk, lines.count)
            let text = lines[start..<end].joined(separator: "\n")
            let length = text.utf16.count
            result.append(Chunk(index: result.count, text: text, utf16Range: NSRange(location: utf16Offset, length: length)))
            utf16Offset += length + 1 // +1 for the '\n' separator between chunks
            start = end
        }
        return result
    }

    @MainActor
    static func segment(for code: String, blockIndex: Int) -> SegmentedFindController.Segment {
        let ranges = chunks(for: code).map(\.utf16Range)
        return SegmentedFindController.Segment(
            id: AnyHashable(MarkdownFindTarget.block(blockIndex)),
            text: code,
            scrollTarget: { location in
                let chunkIndex = ranges.firstIndex { location <= NSMaxRange($0) } ?? max(0, ranges.count - 1)
                return AnyHashable(MarkdownFindTarget.codeChunk(block: blockIndex, chunk: chunkIndex))
            }
        )
    }
}

extension ChatMarkdownBlock {
    @MainActor
    func findSegments(blockIndex: Int) -> [SegmentedFindController.Segment] {
        switch self {
        case let .heading(text, _), let .paragraph(text, _), let .listItem(text, _, _, _, _):
            return [SegmentedFindController.Segment(
                id: AnyHashable(MarkdownFindTarget.block(blockIndex)),
                text: String(text.characters)
            )]
        case let .code(text):
            return [MarkdownCodeChunks.segment(for: text, blockIndex: blockIndex)]
        case let .table(header, rows):
            var result: [SegmentedFindController.Segment] = []
            for (col, cell) in header.enumerated() {
                result.append(SegmentedFindController.Segment(
                    id: AnyHashable(MarkdownFindTarget.tableHeader(block: blockIndex, col: col)),
                    text: String(cell.characters)
                ))
            }
            for (rowIndex, row) in rows.enumerated() {
                for (col, cell) in row.enumerated() {
                    result.append(SegmentedFindController.Segment(
                        id: AnyHashable(MarkdownFindTarget.tableCell(block: blockIndex, row: rowIndex, col: col)),
                        text: String(cell.characters)
                    ))
                }
            }
            return result
        case .rule:
            return []
        }
    }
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
