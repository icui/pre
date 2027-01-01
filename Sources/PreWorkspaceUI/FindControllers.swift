import EditorCore
import PDFKit
import SwiftUI
#if canImport(AppKit)
import AppKit
private typealias PlatformColor = NSColor
#else
import UIKit
private typealias PlatformColor = UIColor
#endif

// MARK: - Text Find Controller

/// The text view a `TextFindController` searches: the Mac's read-only `NSTextView` panes, and the
/// iPad's code editor, task output and closed terminals.
@MainActor
public protocol FindTextSurface: AnyObject {
    var findText: NSString { get }
    var findSelection: NSRange { get }
    /// True when Replace can change the text.
    var isFindEditable: Bool { get }
    func setFindMatches(_ matches: [NSRange], activeIndex: Int?)
    /// Selects the match and brings it into view; `emphasized` when stepping between matches.
    func revealFindMatch(_ range: NSRange, emphasized: Bool)
    /// Makes one undoable change.
    func applyFindEdit(_ edit: TextEdit, actionName: String) -> Bool
    /// Takes the keyboard back as the find bar closes.
    func focusAfterFind()
}

public extension FindTextSurface {
    var isFindEditable: Bool { false }
    func applyFindEdit(_ edit: TextEdit, actionName: String) -> Bool { false }
}

/// Drives `EditorFindBar` for one text view, with Replace when the text can be edited.
@MainActor
public final class TextFindController: ObservableObject, FindBarController {
    public let findState = EditorFindState()
    public var supportsReplace: Bool { surface?.isFindEditable == true }
    public var supportsUseSelectionForFind: Bool { true }
    public var findDisplayName: String?

    public private(set) weak var surface: (any FindTextSurface)?
    private var isRevealing = false
    private var refresh: Task<Void, Never>?
    private var refreshJumps = false

    /// Longer texts are searched again only after a pause, so typing stays responsive.
    private static let deferredLength = 200_000

    public init(displayName: String? = nil) {
        self.findDisplayName = displayName
    }

    public func attach(_ surface: any FindTextSurface) {
        self.surface = surface
        syncHighlights()
    }

    public func textDidChange() {
        guard findState.isPresented, !findState.queryText.isEmpty else { return syncHighlights() }
        if isLong {
            surface?.setFindMatches([], activeIndex: nil)
            scheduleRefresh(jumpToNearest: false)
        } else {
            updateFindMatches(jumpToNearest: false)
        }
    }

    /// Follows the person's own selection, so the next step starts from there.
    public func selectionDidChange() {
        guard findState.isPresented, !isRevealing, let surface else { return }
        let selection = surface.findSelection
        findState.searchAnchor = selection.location
        let exact = DocumentSearch.exactMatchIndex(in: findState.matches, selection: selection)
        if findState.activeMatchIndex != exact {
            findState.activeMatchIndex = exact
            syncHighlights()
        }
    }

    private var isLong: Bool { (surface?.findText.length ?? 0) > Self.deferredLength }

    private func scheduleRefresh(jumpToNearest: Bool) {
        refreshJumps = (refresh != nil && refreshJumps) || jumpToNearest
        refresh?.cancel()
        refresh = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(70))
            guard !Task.isCancelled, let self, self.findState.isPresented else { return }
            self.updateFindMatches(jumpToNearest: self.refreshJumps)
        }
    }

    /// The selection when it is within one line, such as to start a search with.
    public var selectedSingleLineText: String? {
        guard let text = selectedText else { return nil }
        return text.contains("\n") || text.contains("\r") ? nil : text
    }

    private var selectedText: String? {
        guard let surface else { return nil }
        let range = surface.findSelection, text = surface.findText
        guard range.length > 0, NSMaxRange(range) <= text.length else { return nil }
        return text.substring(with: range)
    }

    public func presentFind(query: String? = nil) { present(query: query, showReplace: false) }

    public func presentReplace() { present(query: nil, showReplace: true) }

    private func present(query: String?, showReplace: Bool) {
        let wasPresented = findState.isPresented
        let wasFindFocused = findState.isFindFieldFocused

        if !wasPresented || query != nil {
            findState.searchAnchor = surface?.findSelection.location ?? 0
        }

        if let query {
            findState.queryText = query
            FindPasteboard.write(query)
        } else if let selected = selectedSingleLineText, !wasPresented || !wasFindFocused {
            findState.queryText = selected
            FindPasteboard.write(selected)
        } else if !wasPresented, let shared = FindPasteboard.read(), !shared.isEmpty {
            findState.queryText = shared
        }

        findState.isPresented = true
        if showReplace { findState.showReplace = true }
        updateFindMatches(jumpToNearest: !wasPresented || query != nil)
        if showReplace, wasPresented, wasFindFocused, !findState.queryText.isEmpty {
            findState.replaceFocusRequest += 1
        } else {
            findState.findFocusRequest += 1
        }
    }

    public func findQueryChanged() {
        FindPasteboard.write(findState.queryText)
        if isLong, !findState.queryText.isEmpty {
            scheduleRefresh(jumpToNearest: true)
        } else {
            updateFindMatches(jumpToNearest: true)
        }
    }

    public func updateFindMatches(jumpToNearest: Bool) {
        refresh?.cancel()
        refresh = nil
        let pattern = findState.queryText
        guard !pattern.isEmpty, let surface else {
            findState.updateResults(matches: [], wasTruncated: false, activeIndex: nil, error: nil)
            syncHighlights()
            return
        }

        do {
            let result = try DocumentSearch.findMatches(pattern: pattern, in: surface.findText, options: findState.options)
            let selection = surface.findSelection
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
                reveal(result.ranges[activeIndex], emphasized: false)
            } else {
                syncHighlights()
            }
        } catch {
            findState.updateResults(matches: [], wasTruncated: false, activeIndex: nil,
                                    error: (error as? SearchError)?.message ?? error.localizedDescription)
            syncHighlights()
        }
    }

    public func findNext() { step(forward: true) }
    public func findPrevious() { step(forward: false) }

    private func step(forward: Bool) {
        guard let surface else { return }
        if findState.queryText.isEmpty, let shared = FindPasteboard.read(), !shared.isEmpty {
            findState.queryText = shared
        }
        guard !findState.queryText.isEmpty else {
            presentFind(query: nil)
            return
        }
        loadMatches()
        let selection = surface.findSelection
        let nextIndex = forward
            ? DocumentSearch.nextMatchIndex(in: findState.matches, currentSelection: selection)
            : DocumentSearch.previousMatchIndex(in: findState.matches, currentSelection: selection)
        guard let nextIndex, findState.matches.indices.contains(nextIndex) else {
            FindFeedback.beep()
            return
        }
        let target = findState.matches[nextIndex]
        findState.activeMatchIndex = nextIndex
        findState.searchAnchor = target.location
        reveal(target, emphasized: true)
    }

    /// Searches again when a delayed search is due, or when the text may have changed while the bar was closed.
    private func loadMatches() {
        if refresh != nil {
            updateFindMatches(jumpToNearest: refreshJumps)
        } else if !findState.isPresented || (findState.matches.isEmpty && findState.errorMessage == nil) {
            updateFindMatches(jumpToNearest: false)
        }
    }

    public func useSelectionForFind() {
        guard let surface, let selected = selectedText else { FindFeedback.beep(); return }
        let range = surface.findSelection
        findState.queryText = selected
        findState.searchAnchor = range.location
        FindPasteboard.write(selected)
        updateFindMatches(jumpToNearest: false)
    }

    /// Replaces the selected match, or selects the next one when none is, then moves on.
    public func replaceCurrentMatch() {
        guard let surface, surface.isFindEditable, !findState.queryText.isEmpty else { FindFeedback.beep(); return }
        loadMatches()
        guard !findState.matches.isEmpty else { FindFeedback.beep(); return }
        guard let index = DocumentSearch.exactMatchIndex(in: findState.matches, selection: surface.findSelection) else {
            findNext()
            return
        }
        guard let edit = try? DocumentSearch.replaceMatch(
            at: index,
            in: findState.matches,
            text: surface.findText,
            pattern: findState.queryText,
            replacement: findState.replacementText,
            options: findState.options
        ), apply(edit, actionName: "Replace") else {
            FindFeedback.beep()
            return
        }
        findState.searchAnchor = edit.range.location + (edit.replacement as NSString).length
        updateFindMatches(jumpToNearest: true)
    }

    /// Replaces every match in one undoable edit.
    public func replaceAllMatches() {
        guard let surface, surface.isFindEditable, !findState.queryText.isEmpty,
              let result = try? DocumentSearch.replaceAll(
                in: surface.findText,
                pattern: findState.queryText,
                replacement: findState.replacementText,
                options: findState.options
              ), apply(result.edit, actionName: "Replace All") else {
            FindFeedback.beep()
            return
        }
        findState.searchAnchor = result.edit.selection.location
        updateFindMatches(jumpToNearest: false)
    }

    private func apply(_ edit: TextEdit, actionName: String) -> Bool {
        isRevealing = true
        defer { isRevealing = false }
        return surface?.applyFindEdit(edit, actionName: actionName) == true
    }

    public func closeFind() {
        if refresh != nil, refreshJumps, findState.isPresented { updateFindMatches(jumpToNearest: true) }
        refresh?.cancel()
        refresh = nil
        guard findState.isPresented else { return }
        findState.isPresented = false
        syncHighlights()
        surface?.focusAfterFind()
    }

    public func countMatchesForUnifiedInput(pattern: String) -> DocumentMatchCount? {
        guard let surface else { return nil }
        return try? DocumentSearch.countMatches(
            pattern: pattern,
            in: surface.findText,
            options: findState.options,
            maxMatches: 1_000
        )
    }

    private func reveal(_ range: NSRange, emphasized: Bool) {
        guard let surface else { return }
        let length = surface.findText.length
        let location = max(0, min(length, range.location))
        isRevealing = true
        syncHighlights()
        surface.revealFindMatch(NSRange(location: location, length: max(0, min(length - location, range.length))),
                                emphasized: emphasized)
        isRevealing = false
    }

    private func syncHighlights() {
        if findState.isPresented && !findState.matches.isEmpty {
            surface?.setFindMatches(findState.matches, activeIndex: findState.activeMatchIndex)
        } else {
            surface?.setFindMatches([], activeIndex: nil)
        }
    }
}

// MARK: - Terminal Find

/// A terminal that `EditorFindBar` searches. Both apps show SwiftTerm's view, which finds and
/// selects matches itself; the rest of Find is the same for each and lives here.
@MainActor
public protocol TerminalFindSource: FindBarController {
    var terminalSelection: String? { get }
    var findRefresh: Task<Void, Never>? { get set }
    /// Selects and scrolls to the next or previous match.
    func selectTerminalMatch(_ pattern: String, options: DocumentSearchOptions, forward: Bool) -> Bool
    /// The current match's place, from 1 (0 for none), and how many there are.
    func terminalMatches(_ pattern: String, options: DocumentSearchOptions, limit: Int) -> (index: Int, total: Int)
    func clearTerminalSearch()
    /// Includes output that arrived since the last search.
    func invalidateTerminalSearch()
    func focusTerminal()
}

private let terminalFindLimit = 1_000

public extension TerminalFindSource {
    var supportsUseSelectionForFind: Bool { true }

    private func regexProblem(_ pattern: String) -> String? {
        guard findState.isRegex, !pattern.isEmpty else { return nil }
        do {
            _ = try NSRegularExpression(pattern: pattern, options: findState.isCaseSensitive ? [.anchorsMatchLines] : [.anchorsMatchLines, .caseInsensitive])
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private func showNoMatches(problem: String? = nil) {
        clearTerminalSearch()
        findState.updateMatchCount(0, wasTruncated: false, activeIndex: nil, error: problem)
    }

    private func updateCount(_ pattern: String) {
        let found = terminalMatches(pattern, options: findState.options, limit: terminalFindLimit)
        findState.updateMatchCount(
            found.total,
            wasTruncated: found.total >= terminalFindLimit,
            activeIndex: found.index > 0 ? found.index - 1 : nil,
            error: nil
        )
    }

    func presentFind(query: String?) {
        let wasPresented = findState.isPresented
        let wasFindFocused = findState.isFindFieldFocused

        if let query {
            findState.queryText = query
            FindPasteboard.write(query)
        } else if let selected = terminalSelection, !selected.contains("\n"), !selected.contains("\r"),
                  !wasPresented || !wasFindFocused {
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
        guard !pattern.isEmpty else { return showNoMatches() }
        if let problem = regexProblem(pattern) { return showNoMatches(problem: problem) }
        if jumpToNearest {
            clearTerminalSearch()
            _ = selectTerminalMatch(pattern, options: findState.options, forward: true)
        } else {
            invalidateTerminalSearch()
        }
        updateCount(pattern)
    }

    func findNext() { stepFind(forward: true) }
    func findPrevious() { stepFind(forward: false) }

    private func stepFind(forward: Bool) {
        if findState.queryText.isEmpty, let shared = FindPasteboard.read(), !shared.isEmpty {
            findState.queryText = shared
        }
        let pattern = findState.queryText
        guard !pattern.isEmpty else { return presentFind(query: nil) }
        if let problem = regexProblem(pattern) {
            showNoMatches(problem: problem)
            FindFeedback.beep()
            return
        }
        invalidateTerminalSearch()
        let found = selectTerminalMatch(pattern, options: findState.options, forward: forward)
        updateCount(pattern)
        if !found { FindFeedback.beep() }
    }

    func useSelectionForFind() {
        guard let selected = terminalSelection, !selected.isEmpty else {
            FindFeedback.beep()
            return
        }
        findState.queryText = selected
        FindPasteboard.write(selected)
        updateFindMatches(jumpToNearest: false)
    }

    func closeFind() {
        findRefresh?.cancel()
        findRefresh = nil
        guard findState.isPresented else { return }
        findState.isPresented = false
        clearTerminalSearch()
        focusTerminal()
    }

    func countMatchesForUnifiedInput(pattern: String) -> DocumentMatchCount? {
        guard !pattern.isEmpty else { return DocumentMatchCount(count: 0) }
        if regexProblem(pattern) != nil { return nil }
        let total = terminalMatches(pattern, options: findState.options, limit: terminalFindLimit).total
        return DocumentMatchCount(count: total, wasTruncated: total >= terminalFindLimit)
    }

    /// The screen or scrollback was cleared.
    func refreshFindAfterClear() {
        guard findState.isPresented else { return }
        clearTerminalSearch()
        if !findState.queryText.isEmpty {
            updateFindMatches(jumpToNearest: false)
            scheduleFindRefresh()
        }
    }

    /// Output arrived: counts again shortly, without moving the view.
    func scheduleFindRefresh() {
        guard findState.isPresented, !findState.queryText.isEmpty, findRefresh == nil else { return }
        findRefresh = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let self else { return }
            self.findRefresh = nil
            guard self.findState.isPresented, !self.findState.queryText.isEmpty else { return }
            self.updateFindMatches(jumpToNearest: false)
        }
    }
}

// MARK: - Segmented SwiftUI Content Find Controller

/// Drives `EditorFindBar` for SwiftUI multi-block panes (hunk-based file diffs, Pre Help,
/// Markdown Preview) with passive + active match highlighting and `ScrollViewReader` scrolling.
@MainActor
public final class SegmentedFindController: ObservableObject, FindBarController {
    public struct Segment {
        let id: AnyHashable
        let text: String
        /// Optional mapper from a match's UTF-16 offset in `text` to a finer `ScrollViewReader` ID
        /// (e.g. a chunk inside a tall fenced code block). Defaults to `id`.
        var scrollTarget: ((Int) -> AnyHashable)? = nil

        public init(id: AnyHashable, text: String, scrollTarget: ((Int) -> AnyHashable)? = nil) {
            self.id = id
            self.text = text
            self.scrollTarget = scrollTarget
        }
    }

    public struct Match: Equatable {
        let id: AnyHashable
        let scrollTarget: AnyHashable
        let range: NSRange
    }

    public let findState = EditorFindState()
    public var findDisplayName: String?

    @Published public private(set) var segmentMatches: [Match] = []
    @Published public private(set) var scrollRequest: Int = 0
    @Published public private(set) var highlightRevision: Int = 0

    /// Plain-text strings per rendered segment (indexed `0..<count`), supplied by simple views.
    public var segments: () -> [String] = { [] }
    /// Structured `(id, text)` segments for views with sub-block scroll/highlight targets
    /// (such as long code block chunks and individual table cells).
    public var structuredSegments: (() -> [Segment])?

    public init(displayName: String? = nil) {
        self.findDisplayName = displayName
    }

    public var activeMatchTarget: AnyHashable? {
        guard let index = findState.activeMatchIndex, segmentMatches.indices.contains(index) else { return nil }
        return segmentMatches[index].scrollTarget
    }

    public var activeMatchSegment: Int? {
        activeMatchTarget as? Int
    }

    public var isHighlighting: Bool {
        findState.isPresented && !findState.queryText.isEmpty && findState.errorMessage == nil && !segmentMatches.isEmpty
    }

    private func resolvedSegments() -> [Segment] {
        if let structuredSegments { return structuredSegments() }
        return segments().enumerated().map { Segment(id: AnyHashable($0.offset), text: $0.element) }
    }

    public func presentFind(query: String? = nil) {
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

    public func findQueryChanged() {
        FindPasteboard.write(findState.queryText)
        updateFindMatches(jumpToNearest: true)
    }

    public func updateFindMatches(jumpToNearest: Bool) {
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

    public func findNext() { step(forward: true) }
    public func findPrevious() { step(forward: false) }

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
            FindFeedback.beep()
            return
        }
        let count = segmentMatches.count
        let current = findState.activeMatchIndex ?? (forward ? -1 : 0)
        findState.activeMatchIndex = ((current + (forward ? 1 : -1)) % count + count) % count
        highlightRevision += 1
        scrollRequest += 1
    }

    public func closeFind() {
        guard findState.isPresented else { return }
        findState.isPresented = false
        highlightRevision += 1
    }

    public func countMatchesForUnifiedInput(pattern: String) -> DocumentMatchCount? {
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
    /// active match with a stronger yellow highlight matching the editor's find highlights.
    public func highlighted(_ attributed: AttributedString, segment segmentIndex: Int) -> AttributedString {
        highlighted(attributed, id: AnyHashable(segmentIndex))
    }

    /// Highlights all matches in `attributed` belonging to `id`, distinguishing the active match
    /// with a stronger yellow highlight matching the editor's find highlights. When `sliceUTF16Range` is
    /// provided (for a chunked view of a larger searched block), matches are clipped and shifted
    /// into the slice's local coordinates so multiline matches crossing chunk boundaries still render.
    public func highlighted(_ attributed: AttributedString, id: AnyHashable, sliceUTF16Range: NSRange? = nil) -> AttributedString {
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
            result[start..<end].backgroundColor = Color.findHighlight.opacity(isActive ? 0.62 : 0.26)
            changed = true
        }
        return changed ? result : attributed
    }
}

// MARK: - PDF Preview Find Controller

/// Drives `EditorFindBar` for `PDFPreviewView`, supporting Case, Whole Word, and Regex across
/// PDF pages using `PDFDocument` and `PDFView.highlightedSelections`.
@MainActor
public final class PDFFindController: ObservableObject, FindBarController {
    public let findState = EditorFindState()
    public var supportsUseSelectionForFind: Bool { true }
    public var findDisplayName: String?

    public weak var pdfView: PDFView?
    private var selections: [PDFSelection] = []

    public init(displayName: String? = nil) {
        self.findDisplayName = displayName
    }

    public func attach(pdfView: PDFView) {
        self.pdfView = pdfView
        if findState.isPresented {
            updateFindMatches(jumpToNearest: false)
        }
    }

    public func documentDidReload() {
        if findState.isPresented {
            updateFindMatches(jumpToNearest: false)
        }
    }

    public func presentFind(query: String? = nil) {
        let wasPresented = findState.isPresented
        let wasFindFocused = findState.isFindFieldFocused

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

    public func findQueryChanged() {
        FindPasteboard.write(findState.queryText)
        updateFindMatches(jumpToNearest: true)
    }

    public func updateFindMatches(jumpToNearest: Bool) {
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
                        sel.color = PlatformColor.findHighlightColor.withAlphaComponent(0.35)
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

    public func findNext() { step(forward: true) }
    public func findPrevious() { step(forward: false) }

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
            FindFeedback.beep()
            return
        }
        let count = selections.count
        let current = findState.activeMatchIndex ?? (forward ? -1 : 0)
        findState.activeMatchIndex = ((current + (forward ? 1 : -1)) % count + count) % count
        applySelections(scrollToActive: true)
    }

    public func useSelectionForFind() {
        guard let selected = pdfView?.currentSelection?.string, !selected.isEmpty else {
            FindFeedback.beep()
            return
        }
        findState.queryText = selected
        FindPasteboard.write(selected)
        updateFindMatches(jumpToNearest: false)
    }

    public func closeFind() {
        guard findState.isPresented else { return }
        findState.isPresented = false
        pdfView?.highlightedSelections = nil
        #if canImport(AppKit)
        if let pdfView, let window = pdfView.window {
            window.makeFirstResponder(pdfView)
        }
        #endif
    }

    private func applySelections(scrollToActive: Bool) {
        guard let pdfView else { return }
        guard findState.isPresented, !selections.isEmpty else {
            pdfView.highlightedSelections = nil
            return
        }
        for (idx, sel) in selections.enumerated() {
            sel.color = idx == findState.activeMatchIndex
                ? PlatformColor.findHighlightColor.withAlphaComponent(0.75)
                : PlatformColor.findHighlightColor.withAlphaComponent(0.28)
        }
        pdfView.highlightedSelections = selections
        if scrollToActive, let idx = findState.activeMatchIndex, selections.indices.contains(idx) {
            pdfView.setCurrentSelection(selections[idx], animate: true)
            pdfView.go(to: selections[idx])
        }
    }
}

extension MarkdownCodeChunks {
    @MainActor
    public static func segment(for code: String, blockIndex: Int) -> SegmentedFindController.Segment {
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
    public func findSegments(blockIndex: Int) -> [SegmentedFindController.Segment] {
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
