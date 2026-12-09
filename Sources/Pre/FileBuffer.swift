import Combine
import AppKit
import EditorCore
import SwiftUI

/// One open file's in-memory text, keyed by canonical URL in the window model so edits,
/// selection and undo survive switching entries. Saved in the encoding and line endings it was
/// read with (`TextFormat`), so an unedited file writes back byte for byte.
@MainActor
final class FileBuffer: NSObject, ObservableObject, NSTextStorageDelegate, NSTextViewDelegate {
    private(set) var url: URL
    private(set) var untitledID: SmartEntry.ID?
    private(set) var untitledTitle: String?
    private(set) var defaultSaveDirectory: URL?
    var isUntitled: Bool { untitledID != nil }
    var displayName: String { untitledTitle ?? url.lastPathComponent }
    var entryID: SmartEntry.ID { untitledID ?? SmartEntry.file(url, relativeTo: nil).id }
    private(set) var failure: String?
    private(set) var isUnsupportedTextEncoding = false
    let storage = NSTextStorage()
    weak var conflictNavigator: ConflictNavigator?
    let charactersChanged = PassthroughSubject<Void, Never>()
    private var hasBuiltScrollView = false
    /// Created once and reused by every `TextEditorView` for this buffer, so scroll position,
    /// selection, undo history and the find bar persist.
    private(set) lazy var editorView: EditorContainer = {
        hasBuiltScrollView = true
        return makeEditorView()
    }()
    private var scrollView: NSScrollView { editorView.scrollView }
    /// Per buffer, not the window's: ⌘Z never reaches into another file, and Don't Save can
    /// clear this file's history alone.
    let undoManager = UndoManager()
    private var saved = SavedState(savedText: "")
    /// How the file was stored when read, used again on save.
    private(set) var format = TextFormat.standard
    /// The digest of the bytes this buffer last read or wrote: the disk revision it knows.
    private(set) var knownDigest: DiskDigest?
    private(set) var isDirty = false
    /// What the banner above the text says about the file on disk.
    enum DiskState: Equatable {
        case inSync
        /// Changed on disk while this buffer had unsaved edits.
        case conflict(DiskText)
        /// Deleted (or moved out of the window's folders) on disk.
        case deleted
        /// Changed on disk into something Pre can't read as text.
        case unreadable
        /// A disk version was overwritten; a copy was kept here first.
        case recovered(URL)
    }
    @Published private(set) var diskState = DiskState.inSync
    /// Called when `isDirty` changes, so the window can update its badge and edited dot.
    var dirtyChanged: ((FileBuffer) -> Void)?
    /// Escape in the text view: the window closes an open popup or takes the keys back.
    var escape: (() -> Void)?
    /// Called when the caret moves or the text view gains focus, for Back/Forward navigation.
    var selectionChanged: ((FileBuffer, Int, Int) -> Void)?
    var chatSelectionChanged: (() -> Void)?
    private var chatSelection: NSRange?
    /// Language lookup and embedded-language registry for this buffer.
    var syntaxRegistry: SyntaxRegistry = .builtIn
    /// Per-window resolved syntax palette (defaults to built-in system colors).
    private(set) var syntaxPalette: [SyntaxKind: NSColor] = SyntaxColors.defaultPalette
    /// Per-window, per-language resolved editor settings.
    @Published private(set) var editorSettings = EditorSettings()
    /// Temporary per-buffer override toggled via View › Toggle Word Wrap; cleared when `editor.wordWrap` changes.
    @Published private var wordWrapOverride: Bool?
    /// Indentation detected from the file's contents on load/reload.
    private(set) var detectedIndentation: IndentationStyle?
    /// Line starts for the gutter and Go to Line, kept current on every edit.
    private(set) var lineIndex = LineIndex()
    private var gutter: LineNumberGutter? { hasBuiltScrollView ? editorView.gutter : nil }
    private var bracketHighlightRanges: [NSRange] = []
    /// Per-buffer in-page Find & Replace state (`⌘F` / `⌥⌘F`), owned here so queries and
    /// match highlights persist when switching panes or popping out.
    let findState = EditorFindState()
    private var isUpdatingFindSelection = false
    private var deferredFindRefreshTask: Task<Void, Never>?
    /// Deferred Go to Line / history / Find jump waiting for this buffer's text view to join a window.
    private struct PendingJump {
        let line: Int
        let column: Int?
        let selectionLength: Int
        let showFindIndicator: Bool
        var lineFraction: CGFloat? = nil
    }
    private var pendingJump: PendingJump?

    /// Effective soft-wrap state for this buffer (per-buffer toggle overrides settings until settings change).
    var wordWrap: Bool { wordWrapOverride ?? editorSettings.wordWrap }

    /// Effective indentation style: detected from the file when `editor.detectIndentation` is on,
    /// falling back to `editor.insertSpaces` and `editor.tabSize`.
    var indentation: IndentationStyle {
        if editorSettings.detectIndentation, let detected = detectedIndentation {
            return IndentationStyle(
                insertSpaces: detected.insertSpaces,
                tabSize: detected.insertSpaces ? detected.tabSize : editorSettings.tabSize
            )
        }
        return IndentationStyle(insertSpaces: editorSettings.insertSpaces, tabSize: editorSettings.tabSize)
    }

    init(url: URL) {
        self.url = url
        super.init()
        do {
            let disk = try TextFile.read(url)
            storage.replace(with: disk.text, attributes: currentEditorAttributes)
            saved.markSaved(disk.text)
            format = disk.format
            knownDigest = disk.digest
        } catch TextFile.ReadError.unsupportedEncoding {
            isUnsupportedTextEncoding = true
            failure = "This file isn't text in UTF-8, UTF-16 or UTF-32."
        } catch {
            failure = error.localizedDescription
        }
        lineIndex = LineIndex(storage.mutableString)
        detectIndentation()
        storage.delegate = self
    }

    /// A blank unsaved file buffer with no path on disk yet.
    init(untitledID: SmartEntry.ID, title: String, defaultSaveDirectory: URL?) {
        self.url = URL(filePath: "/\(title)")
        self.untitledID = untitledID
        self.untitledTitle = title
        self.defaultSaveDirectory = defaultSaveDirectory
        super.init()
        saved.markSaved("")
        lineIndex = LineIndex(storage.mutableString)
        detectIndentation()
        storage.delegate = self
    }

    private func detectIndentation() {
        let fallback = IndentationStyle(insertSpaces: editorSettings.insertSpaces, tabSize: editorSettings.tabSize)
        detectedIndentation = IndentationStyle.detect(in: storage.mutableString, fallback: fallback)
    }

    nonisolated func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
                                 range editedRange: NSRange, changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters) else { return }
        MainActor.assumeIsolated {
            (storage.layoutManagers.first as? SyntaxLayoutManager)?.edited(at: editedRange.location)
            charactersChanged.send()
            lineIndex.apply(editedRange: editedRange, changeInLength: delta, in: storage.mutableString)
            gutter?.updateThickness()
            gutter?.needsDisplay = true
            updateDirty()
            if findState.isPresented && !findState.queryText.isEmpty {
                refreshFindMatchesAfterEdit()
            }
        }
    }

    /// A deleted file counts as unsaved: its text exists only here now.
    private func updateDirty() {
        let dirty = saved.isDirty(storage.string) || diskState == .deleted
        guard dirty != isDirty else { return }
        isDirty = dirty
        dirtyChanged?(self)
    }

    /// Writes the text to disk. Throws, leaving the buffer dirty, if the write fails. A disk
    /// version this buffer hasn't seen (an agent's or another app's edit) is copied to the
    /// Recovered folder first, so saving over it never loses it.
    func save() throws {
        guard failure == nil else { return }
        let text = storage.string
        let recovered = try keepUnseenDiskVersion()
        knownDigest = try TextFile.write(text, format: format, to: url)
        saved.markSaved(text)
        diskState = recovered.map(DiskState.recovered) ?? .inSync
        updateDirty()
    }

    /// Writes an untitled buffer to `destination` and transitions it into a disk-backed buffer.
    func saveAs(to destination: URL) throws {
        guard failure == nil else { return }
        let destination = FileNode.canonical(destination)
        let text = storage.string
        knownDigest = try TextFile.write(text, format: format, to: destination)
        url = destination
        untitledID = nil
        untitledTitle = nil
        defaultSaveDirectory = nil
        saved.markSaved(text)
        diskState = .inSync
        refreshLanguage()
        updateDirty()
    }

    /// Copies the file to the Recovered folder if its bytes differ from the revision this
    /// buffer knows. Returns the copy.
    private func keepUnseenDiskVersion() throws -> URL? {
        guard let data = try? Data(contentsOf: url), DiskDigest(data) != knownDigest else { return nil }
        let folder = DiskSync.recoveryFolder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let copy = DiskSync.recoveryURL(for: url, in: folder, date: .now)
        try data.write(to: copy, options: .atomic)
        knownDigest = DiskDigest(data)
        return copy
    }

    /// The file changed on disk (from the window's watcher).
    func diskChanged() {
        guard !isUntitled, failure == nil else { return }
        let outcome = DiskSync.reconcile(known: knownDigest, text: storage.string,
                                         hasUnsavedEdits: saved.isDirty(storage.string), disk: DiskSync.read(url))
        switch outcome {
        case .unchanged:
            if diskState == .deleted || diskState == .unreadable { diskState = .inSync }
        case let .adopt(disk):
            take(disk)
            diskState = .inSync
        case let .reload(disk):
            diskState = .inSync
            reload(disk, actionName: "Reload from Disk")
        case let .conflict(disk):
            diskState = .conflict(disk)
        case .deleted:
            diskState = .deleted
        case .unreadable:
            diskState = .unreadable
        }
        updateDirty()
    }

    /// Banner: Use Disk Version. Undoable, so ⌘Z brings the unsaved edits back.
    func useDiskVersion() {
        guard case let .conflict(disk) = diskState else { return }
        diskState = .inSync
        reload(disk, actionName: "Use Disk Version")
    }

    /// Replaces the text with the file on disk as one undoable edit, even when the disk bytes
    /// match the last known version (for example after `git checkout --ours` rewrote them).
    func reloadFromDisk(actionName: String) {
        guard !isUntitled, failure == nil, case let .text(disk) = DiskSync.read(url) else { return }
        diskState = .inSync
        reload(disk, actionName: actionName)
    }

    /// Banner: Keep Mine. The disk version is copied to the Recovered folder now; the next
    /// save writes this buffer's text.
    func keepMine() {
        guard case .conflict = diskState else { return }
        do {
            diskState = try keepUnseenDiskVersion().map(DiskState.recovered) ?? .inSync
        } catch {
            NSLog("Pre: couldn't keep the disk version of \(url.path): \(error)")
        }
    }

    func dismissRecovered() {
        if case .recovered = diskState { diskState = .inSync }
    }

    private func take(_ disk: DiskText) {
        format = disk.format
        knownDigest = disk.digest
        saved.markSaved(disk.text)
    }

    /// Shows the disk version as one undoable edit covering only what changed, so the
    /// selection and scroll position elsewhere stay put.
    private func reload(_ disk: DiskText, actionName: String) {
        take(disk)
        guard let change = DiskSync.change(from: storage.string, to: disk.text) else { return updateDirty() }
        let replacement = NSAttributedString(string: change.replacement, attributes: currentEditorAttributes)
        if let textView, textView.shouldChangeText(in: change.range, replacementString: change.replacement) {
            storage.replaceCharacters(in: change.range, with: replacement)
            textView.didChangeText()
            undoManager.setActionName(actionName)
        } else {
            storage.replaceCharacters(in: change.range, with: replacement)
        }
        detectIndentation()
        syncIndentationToTextView()
        updateBracketHighlight()
        updateDirty()
    }

    /// Don't Save: back to the file on disk (or empty for untitled), with undo history cleared.
    func revert() {
        guard failure == nil else { return }
        var text = isUntitled ? "" : saved.savedText
        if !isUntitled, let disk = try? TextFile.read(url) {
            text = disk.text
            format = disk.format
            knownDigest = disk.digest
        }
        saved.markSaved(text)
        storage.replace(with: text, attributes: currentEditorAttributes)
        undoManager.removeAllActions()
        detectIndentation()
        syncIndentationToTextView()
        updateBracketHighlight()
        if diskState != .deleted { diskState = .inSync }
        updateDirty()
    }

    /// The file was renamed or moved on disk; the buffer, its edits and undo follow it.
    func moved(to url: URL) {
        self.url = url
        refreshLanguage()
    }

    func refreshLanguage() {
        if let manager = storage.layoutManagers.first as? SyntaxLayoutManager {
            manager.setLanguage(language, registry: syntaxRegistry)
            manager.invalidateDisplay(forCharacterRange: NSRange(location: 0, length: storage.length))
        }
    }

    func applySyntaxPalette(_ palette: [SyntaxKind: NSColor]) {
        syntaxPalette = palette
        if let manager = storage.layoutManagers.first as? SyntaxLayoutManager {
            manager.palette = palette
            manager.recolorVisible()
        }
    }

    func applyEditorSettings(_ newSettings: EditorSettings) {
        let oldSettings = editorSettings
        let oldIndent = indentation
        let changed = newSettings != oldSettings
        if newSettings.wordWrap != oldSettings.wordWrap {
            wordWrapOverride = nil
        }
        editorSettings = newSettings
        let newIndent = indentation
        guard changed || oldIndent != newIndent || hasBuiltScrollView else { return }

        let font = Self.resolveFont(family: newSettings.fontFamily, size: newSettings.fontSize)
        let paragraph = Self.makeParagraphStyle(font: font, tabSize: newIndent.tabSize)
        let attrs = Self.editorAttributes(font: font, paragraphStyle: paragraph)

        let typographyChanged = oldSettings.fontFamily != newSettings.fontFamily
            || oldSettings.fontSize != newSettings.fontSize
            || oldIndent.tabSize != newIndent.tabSize
        if storage.length > 0 && typographyChanged {
            storage.beginEditing()
            storage.addAttributes([.font: font, .paragraphStyle: paragraph],
                                  range: NSRange(location: 0, length: storage.length))
            storage.endEditing()
        }

        guard hasBuiltScrollView, let textView = scrollView.documentView as? EditorTextView else { return }
        textView.indentation = newIndent
        textView.font = font
        textView.defaultParagraphStyle = paragraph
        textView.typingAttributes = attrs
        applyWordWrap(wordWrap, textView: textView, scrollView: scrollView)
        editorView.showsGutter = newSettings.lineNumbers
        gutter?.updateThickness()
        gutter?.needsDisplay = true
        textView.needsDisplay = true

        if UserDefaults.standard.bool(forKey: "PreSettingsDebug") {
            NSLog("PreSettings: buffer=%@ lang=%@ tabSize=%d insertSpaces=%@ detected=%@ wrap=%@ font=%@ %.1fpt lineNumbers=%@",
                  url.lastPathComponent,
                  languageID ?? "plain",
                  newIndent.tabSize,
                  newIndent.insertSpaces ? "true" : "false",
                  detectedIndentation.map { "\($0.insertSpaces ? "spaces" : "tabs"):\($0.tabSize)" } ?? "none",
                  wordWrap ? "true" : "false",
                  font.fontName,
                  Double(font.pointSize),
                  newSettings.lineNumbers ? "true" : "false")
        }
    }

    private func syncIndentationToTextView() {
        guard hasBuiltScrollView, let textView = scrollView.documentView as? EditorTextView else { return }
        let indent = indentation
        textView.indentation = indent
        let font = Self.resolveFont(family: editorSettings.fontFamily, size: editorSettings.fontSize)
        let paragraph = Self.makeParagraphStyle(font: font, tabSize: indent.tabSize)
        textView.defaultParagraphStyle = paragraph
        textView.typingAttributes = Self.editorAttributes(font: font, paragraphStyle: paragraph)
    }

    // MARK: - Step 11 Editor Essentials

    /// Current 1-based line and column of the insertion point.
    var currentLineAndColumn: (line: Int, column: Int) {
        let offset = textView?.selectedRange().location ?? 0
        return lineIndex.lineAndColumn(at: offset)
    }

    /// Single-line non-empty selection (up to 200 chars), used to seed `⇧⌘F` Find in Files.
    var selectedSingleLineText: String? {
        guard failure == nil, let textView else { return nil }
        let range = textView.selectedRange()
        guard range.length > 0, range.length <= 200, NSMaxRange(range) <= storage.length else { return nil }
        let selected = storage.mutableString.substring(with: range)
        guard !selected.contains("\n"), !selected.contains("\r") else { return nil }
        return selected
    }

    /// Moves the caret to a 1-based line (and optional 1-based column), optionally selecting
    /// and flashing a Find match, scrolls it into view, and focuses this buffer's text view.
    /// `lineFraction`, when set, scrolls the line to that fraction of the visible height.
    func goToLine(_ line: Int, column: Int? = nil, selectionLength: Int = 0, showFindIndicator: Bool = false,
                  lineFraction: CGFloat? = nil) {
        guard failure == nil else { return }
        _ = editorView
        guard let textView else { return }
        let offset = lineIndex.offset(line: line, column: column, in: storage.mutableString)
        let clampedLength = max(0, min(selectionLength, storage.length - offset))
        let target = NSRange(location: offset, length: clampedLength)
        textView.setSelectedRange(target)
        if let window = textView.window {
            pendingJump = nil
            scrollOffsetIntoView(offset, in: textView, lineFraction: lineFraction)
            window.makeFirstResponder(textView)
            if showFindIndicator && target.length > 0 {
                textView.showFindIndicator(for: target)
            }
        } else {
            pendingJump = PendingJump(
                line: line,
                column: column,
                selectionLength: selectionLength,
                showFindIndicator: showFindIndicator,
                lineFraction: lineFraction
            )
        }
        gutter?.needsDisplay = true
        updateBracketHighlight()
    }

    fileprivate func textViewDidMoveToWindow() {
        guard let jump = pendingJump, textView?.window != nil else { return }
        pendingJump = nil
        DispatchQueue.main.async { [weak self] in
            self?.goToLine(jump.line, column: jump.column,
                           selectionLength: jump.selectionLength,
                           showFindIndicator: jump.showFindIndicator,
                           lineFraction: jump.lineFraction)
        }
    }

    private func scrollOffsetIntoView(_ offset: Int, in textView: NSTextView, lineFraction: CGFloat? = nil) {
        guard let layoutManager = textView.layoutManager, let container = textView.textContainer else {
            textView.scrollRangeToVisible(NSRange(location: offset, length: 0))
            return
        }
        let clamped = max(0, min(storage.length, offset))
        let rect: NSRect
        if clamped == storage.length && !layoutManager.extraLineFragmentRect.isEmpty {
            rect = layoutManager.extraLineFragmentRect
                .offsetBy(dx: textView.textContainerOrigin.x, dy: textView.textContainerOrigin.y)
        } else {
            let charRange = NSRange(location: min(clamped, max(0, storage.length - 1)),
                                    length: storage.length > 0 ? 1 : 0)
            let glyphRange = layoutManager.glyphRange(forCharacterRange: charRange, actualCharacterRange: nil)
            layoutManager.ensureLayout(forGlyphRange: glyphRange)
            rect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: container)
                .offsetBy(dx: textView.textContainerOrigin.x, dy: textView.textContainerOrigin.y)
        }
        let visible = textView.visibleRect
        if let lineFraction, visible.height > 0 {
            let maxY = max(0, textView.bounds.height - visible.height)
            let targetY = max(0, min(maxY, rect.midY - visible.height * lineFraction))
            textView.scroll(NSPoint(x: visible.origin.x, y: targetY))
        } else if visible.height > 0 && !visible.insetBy(dx: 0, dy: min(visible.height * 0.15, 40)).contains(rect.origin) {
            let maxY = max(0, textView.bounds.height - visible.height)
            let targetY = max(0, min(maxY, rect.midY - visible.height * 0.4))
            textView.scroll(NSPoint(x: visible.origin.x, y: targetY))
        }
        textView.scrollRangeToVisible(NSRange(location: clamped, length: 0))
    }

    /// True when this file's language defines line or block comment tokens.
    var canToggleComment: Bool {
        failure == nil && language?.commentTokens != nil
    }

    /// Edit › Toggle Comment (`⌘/`).
    func toggleComment() {
        guard failure == nil, let textView, let tokens = language?.commentTokens else {
            NSSound.beep()
            return
        }
        guard let edit = EditorEditing.toggleComment(in: storage.mutableString,
                                                     selection: textView.selectedRange(),
                                                     tokens: tokens) else {
            NSSound.beep()
            return
        }
        applyEdit(edit, actionName: "Toggle Comment")
    }

    /// Edit › Indent (`⌘]`).
    func indent() {
        guard failure == nil, let textView else { return }
        let edit = EditorEditing.indent(in: storage.mutableString,
                                        selection: textView.selectedRange(),
                                        style: indentation)
        applyEdit(edit, actionName: "Indent")
    }

    /// Edit › Outdent (`⌘[`).
    func outdent() {
        guard failure == nil, let textView else { return }
        guard let edit = EditorEditing.outdent(in: storage.mutableString,
                                               selection: textView.selectedRange(),
                                               style: indentation) else { return }
        applyEdit(edit, actionName: "Outdent")
    }

    /// View › Toggle Word Wrap (`⌃⌘W`).
    func toggleWordWrap() {
        guard failure == nil else { return }
        wordWrapOverride = !wordWrap
        guard hasBuiltScrollView, let textView = scrollView.documentView as? EditorTextView else { return }
        applyWordWrap(wordWrap, textView: textView, scrollView: scrollView)
        gutter?.needsDisplay = true
        textView.needsDisplay = true
    }

    /// Applies an atomic `TextEdit` through `NSTextView`'s undo machinery so ⌘Z undoes it in one step.
    @discardableResult
    func applyEdit(_ edit: TextEdit, actionName: String) -> Bool {
        guard let textView else { return false }
        textView.breakUndoCoalescing()
        guard textView.shouldChangeText(in: edit.range, replacementString: edit.replacement) else { return false }
        let replacement = NSAttributedString(string: edit.replacement, attributes: currentEditorAttributes)
        storage.replaceCharacters(in: edit.range, with: replacement)
        textView.didChangeText()
        textView.breakUndoCoalescing()
        textView.setSelectedRange(edit.selection)
        textView.scrollRangeToVisible(edit.selection)
        undoManager.setActionName(actionName)
        updateBracketHighlight()
        return true
    }

    // MARK: - In-Page Find & Replace

    /// Opens or refocuses the modern in-page Find & Replace bar (`⌘F` / `⌥⌘F`), optionally
    /// seeding a query directly (for example from the unified input bar).
    func presentFindBar(showReplace: Bool = false, query: String? = nil) {
        guard failure == nil else { return }
        _ = editorView
        let wasPresented = findState.isPresented
        let wasFindFocused = findState.isFindFieldFocused(textView?.window?.firstResponder)

        if !wasPresented || query != nil {
            findState.searchAnchor = textView?.selectedRange().location ?? 0
        }

        if let query {
            findState.queryText = query
            Self.writeFindPasteboard(query)
        } else if let selected = selectedSingleLineText, (!wasPresented || !wasFindFocused) {
            findState.queryText = selected
            Self.writeFindPasteboard(selected)
        } else if !wasPresented, let shared = Self.readFindPasteboard(), !shared.isEmpty {
            findState.queryText = shared
        }

        findState.isPresented = true
        if showReplace {
            findState.showReplace = true
        }

        updateFindMatches(jumpToNearest: !wasPresented || query != nil)

        if showReplace && wasPresented && wasFindFocused && !findState.queryText.isEmpty && query == nil {
            findState.replaceFocusRequest += 1
        } else {
            findState.findFocusRequest += 1
        }
    }

    /// Opens a Find in Files match in this file: presents the Find bar with the same query and
    /// options, selects the match at `line`/`column` and makes it the active match, leaving
    /// keyboard focus in the text. `lineFraction` scrolls it to that fraction of the view.
    func revealSearchMatch(line: Int, column: Int, length: Int, query: SearchQuery, lineFraction: CGFloat? = nil) {
        guard failure == nil else { return }
        findState.queryText = query.pattern
        findState.isCaseSensitive = query.isCaseSensitive
        findState.isWholeWord = query.isWholeWord
        findState.isRegex = query.isRegex
        findState.isPresented = true
        goToLine(line, column: column, selectionLength: length, lineFraction: lineFraction)
        findState.searchAnchor = textView?.selectedRange().location ?? 0
        updateFindMatches(jumpToNearest: false)
    }

    /// Closes the in-page Find & Replace bar, clearing match highlights and optionally
    /// returning keyboard focus to the editor text view.
    func closeFindBar(restoreEditorFocus: Bool = true) {
        deferredFindRefreshTask?.cancel()
        deferredFindRefreshTask = nil
        guard findState.isPresented else { return }
        findState.isPresented = false
        syncFindHighlightsToLayoutManager()
        if restoreEditorFocus, let textView, let window = textView.window {
            window.makeFirstResponder(textView)
        }
    }

    /// Called when the user edits the Find query text.
    func findQueryChanged() {
        Self.writeFindPasteboard(findState.queryText)
        updateFindMatches(jumpToNearest: true)
    }

    /// Recomputes in-page matches for `findState.queryText` and updates editor highlights.
    func updateFindMatches(jumpToNearest: Bool) {
        deferredFindRefreshTask?.cancel()
        deferredFindRefreshTask = nil
        guard failure == nil else { return }

        let pattern = findState.queryText
        guard !pattern.isEmpty else {
            findState.updateResults(matches: [], wasTruncated: false, activeIndex: nil, error: nil)
            syncFindHighlightsToLayoutManager()
            return
        }

        do {
            let result = try DocumentSearch.findMatches(
                pattern: pattern,
                in: storage.mutableString,
                options: findState.options
            )
            let selection = textView?.selectedRange() ?? NSRange(location: 0, length: 0)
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
                syncFindHighlightsToLayoutManager()
            }
        } catch let error as SearchError {
            findState.updateResults(matches: [], wasTruncated: false, activeIndex: nil, error: error.message)
            syncFindHighlightsToLayoutManager()
        } catch {
            findState.updateResults(matches: [], wasTruncated: false, activeIndex: nil, error: error.localizedDescription)
            syncFindHighlightsToLayoutManager()
        }
    }

    /// Steps to the next match (`⌘G` / Return in Find field), wrapping around the end of the file.
    func findNext() {
        stepFind(forward: true)
    }

    /// Steps to the previous match (`⇧⌘G` / Shift-Return in Find field), wrapping around the top.
    func findPrevious() {
        stepFind(forward: false)
    }

    /// `Edit › Find › Use Selection for Find` (`⌘E`).
    func useSelectionForFind() {
        guard failure == nil, let textView else { NSSound.beep(); return }
        let range = textView.selectedRange()
        guard range.length > 0, NSMaxRange(range) <= storage.length else { NSSound.beep(); return }
        let selected = storage.mutableString.substring(with: range)
        findState.queryText = selected
        findState.searchAnchor = range.location
        Self.writeFindPasteboard(selected)
        updateFindMatches(jumpToNearest: false)
        if let exact = DocumentSearch.exactMatchIndex(in: findState.matches, selection: range) {
            findState.activeMatchIndex = exact
            syncFindHighlightsToLayoutManager()
        }
    }

    /// Replaces the currently selected match (or selects the next match if the caret isn't on one),
    /// then advances to the following match. Undoable as a single step.
    func replaceCurrentMatch() {
        guard failure == nil, let textView, !findState.queryText.isEmpty else { NSSound.beep(); return }
        ensureMatchesLoaded()
        guard !findState.matches.isEmpty else { NSSound.beep(); return }

        let selection = textView.selectedRange()
        guard let currentIndex = DocumentSearch.exactMatchIndex(in: findState.matches, selection: selection) else {
            findNext()
            return
        }

        do {
            guard let edit = try DocumentSearch.replaceMatch(
                at: currentIndex,
                in: findState.matches,
                text: storage.mutableString,
                pattern: findState.queryText,
                replacement: findState.replacementText,
                options: findState.options
            ) else {
                NSSound.beep()
                return
            }
            findState.searchAnchor = edit.range.location + (edit.replacement as NSString).length
            guard applyEdit(edit, actionName: "Replace") else { return }
            updateFindMatches(jumpToNearest: true)
        } catch {
            NSSound.beep()
        }
    }

    /// Replaces every match in the document in one atomic undoable edit.
    func replaceAllMatches() {
        guard failure == nil, textView != nil, !findState.queryText.isEmpty else { NSSound.beep(); return }
        do {
            guard let result = try DocumentSearch.replaceAll(
                in: storage.mutableString,
                pattern: findState.queryText,
                replacement: findState.replacementText,
                options: findState.options
            ) else {
                NSSound.beep()
                return
            }
            findState.searchAnchor = result.edit.selection.location
            guard applyEdit(result.edit, actionName: "Replace All") else { return }
            updateFindMatches(jumpToNearest: false)
        } catch {
            NSSound.beep()
        }
    }

    private func stepFind(forward: Bool) {
        guard failure == nil else { return }
        _ = editorView
        guard let textView else { return }

        if findState.queryText.isEmpty, let shared = Self.readFindPasteboard(), !shared.isEmpty {
            findState.queryText = shared
        }
        guard !findState.queryText.isEmpty else {
            presentFindBar(showReplace: false)
            return
        }

        ensureMatchesLoaded()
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

    private func ensureMatchesLoaded() {
        if findState.matches.isEmpty && findState.errorMessage == nil && !findState.queryText.isEmpty {
            updateFindMatches(jumpToNearest: false)
        } else if !findState.isPresented && !findState.queryText.isEmpty {
            // Re-scan when stepping via ⌘G while the bar is hidden so edits since last search stay accurate.
            updateFindMatches(jumpToNearest: false)
        }
    }

    private func refreshFindMatchesAfterEdit() {
        if storage.length <= 200_000 {
            updateFindMatches(jumpToNearest: false)
            return
        }
        // On huge files (e.g. 50k lines), clear stale ranges immediately and debounce re-scan
        // so typing stays responsive.
        if hasBuiltScrollView, let manager = storage.layoutManagers.first as? SyntaxLayoutManager {
            manager.setFindMatches([], activeIndex: nil)
        }
        deferredFindRefreshTask?.cancel()
        deferredFindRefreshTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(70))
            guard !Task.isCancelled, let self, self.findState.isPresented else { return }
            self.updateFindMatches(jumpToNearest: false)
        }
    }

    private func selectAndScrollToMatch(_ range: NSRange, showIndicator: Bool) {
        guard let textView else { return }
        let clampedLoc = max(0, min(storage.length, range.location))
        let clampedLen = max(0, min(storage.length - clampedLoc, range.length))
        let target = NSRange(location: clampedLoc, length: clampedLen)
        isUpdatingFindSelection = true
        textView.setSelectedRange(target)
        isUpdatingFindSelection = false
        scrollOffsetIntoView(target.location, in: textView)
        textView.scrollRangeToVisible(target)
        gutter?.needsDisplay = true
        updateBracketHighlight()
        syncFindHighlightsToLayoutManager()
        if showIndicator && target.length > 0 {
            textView.showFindIndicator(for: target)
        }
    }

    private func syncFindStateToSelection() {
        guard findState.isPresented, !isUpdatingFindSelection, let textView else { return }
        let selection = textView.selectedRange()
        findState.searchAnchor = selection.location
        let exact = DocumentSearch.exactMatchIndex(in: findState.matches, selection: selection)
        if findState.activeMatchIndex != exact {
            findState.activeMatchIndex = exact
            syncFindHighlightsToLayoutManager()
        }
    }

    private func syncFindHighlightsToLayoutManager() {
        guard hasBuiltScrollView, let manager = storage.layoutManagers.first as? SyntaxLayoutManager else { return }
        if findState.isPresented && !findState.matches.isEmpty {
            manager.setFindMatches(findState.matches, activeIndex: findState.activeMatchIndex)
        } else {
            manager.setFindMatches([], activeIndex: nil)
        }
    }

    private static func readFindPasteboard() -> String? {
        NSPasteboard(name: .find).string(forType: .string)
    }

    private static func writeFindPasteboard(_ string: String) {
        guard !string.isEmpty else { return }
        let pasteboard = NSPasteboard(name: .find)
        pasteboard.clearContents()
        pasteboard.setString(string, forType: .string)
    }

    // MARK: - Matching Bracket Highlight

    private func updateBracketHighlight() {
        guard hasBuiltScrollView, let textView, let layoutManager = textView.layoutManager else { return }
        let length = storage.length
        var dirtyRanges: [NSRange] = []

        for old in bracketHighlightRanges {
            let clampedLoc = max(0, min(length, old.location))
            let clampedLen = max(0, min(length - clampedLoc, old.length))
            if clampedLen > 0 {
                let clamped = NSRange(location: clampedLoc, length: clampedLen)
                layoutManager.removeTemporaryAttribute(.backgroundColor, forCharacterRange: clamped)
                dirtyRanges.append(clamped)
            }
        }
        bracketHighlightRanges = []

        let selection = textView.selectedRange()
        if !textView.hasMarkedText(), selection.length == 0,
           let match = BracketMatcher.match(in: storage.mutableString, caret: selection.location) {
            let color = NSColor.controlAccentColor.withAlphaComponent(0.24)
            let openRange = NSRange(location: match.open, length: 1)
            let closeRange = NSRange(location: match.close, length: 1)
            if NSMaxRange(openRange) <= length && NSMaxRange(closeRange) <= length {
                layoutManager.addTemporaryAttribute(.backgroundColor, value: color, forCharacterRange: openRange)
                layoutManager.addTemporaryAttribute(.backgroundColor, value: color, forCharacterRange: closeRange)
                bracketHighlightRanges = [openRange, closeRange]
                dirtyRanges.append(contentsOf: bracketHighlightRanges)
            }
        }

        for range in dirtyRanges where NSMaxRange(range) <= length {
            layoutManager.invalidateDisplay(forCharacterRange: range)
        }
    }

    // MARK: - NSTextViewDelegate

    /// Redraws the gutter, updates matching brackets, and notifies navigation history.
    nonisolated func textViewDidChangeSelection(_ notification: Notification) {
        MainActor.assumeIsolated {
            gutter?.needsDisplay = true
            updateBracketHighlight()
            syncFindStateToSelection()
            let range = textView?.selectedRange()
            let selection = range.flatMap { $0.length > 0 ? $0 : nil }
            if chatSelection != selection {
                chatSelection = selection
                chatSelectionChanged?()
            }
            let pos = currentLineAndColumn
            selectionChanged?(self, pos.line, pos.column)
        }
    }

    nonisolated func textDidChange(_ notification: Notification) {
        MainActor.assumeIsolated {
            updateBracketHighlight()
        }
    }

    fileprivate func textViewDidFocus() {
        let pos = currentLineAndColumn
        selectionChanged?(self, pos.line, pos.column)
    }

    nonisolated func undoManager(for view: NSTextView) -> UndoManager? {
        MainActor.assumeIsolated { undoManager }
    }

    var textView: NSTextView? { hasBuiltScrollView ? (scrollView.documentView as? NSTextView) : nil }

    /// From the file name, or a `#!` line for scripts without an extension.
    private var language: SyntaxLanguage? {
        let head = storage.mutableString.substring(to: min(storage.length, 256))
        return syntaxRegistry.forFile(named: url.lastPathComponent, firstLine: String(head.prefix { !$0.isNewline }))
    }

    /// Canonical language ID (e.g. `"swift"`, `"markdown"`) for per-language settings lookup.
    var languageID: String? {
        language?.id
    }

    private var currentEditorAttributes: [NSAttributedString.Key: Any] {
        let font = Self.resolveFont(family: editorSettings.fontFamily, size: editorSettings.fontSize)
        let paragraph = Self.makeParagraphStyle(font: font, tabSize: indentation.tabSize)
        return Self.editorAttributes(font: font, paragraphStyle: paragraph)
    }

    private static func resolveFont(family: String, size: Double) -> NSFont {
        let pointSize = CGFloat(max(8, min(72, size)))
        let trimmed = family.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            if let exact = NSFont(name: trimmed, size: pointSize) {
                return exact
            }
            if let familyFont = NSFontManager.shared.font(withFamily: trimmed, traits: [], weight: 5, size: pointSize) {
                return familyFont
            }
        }
        return .monospacedSystemFont(ofSize: pointSize, weight: .regular)
    }

    private static func makeParagraphStyle(font: NSFont, tabSize: Int) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        let spaceWidth = (" " as NSString).size(withAttributes: [.font: font]).width
        let columns = max(1, min(16, tabSize))
        style.tabStops = []
        style.defaultTabInterval = max(1, spaceWidth * CGFloat(columns))
        return style
    }

    private static func editorAttributes(font: NSFont, paragraphStyle: NSParagraphStyle) -> [NSAttributedString.Key: Any] {
        [.font: font, .foregroundColor: NSColor.textColor, .paragraphStyle: paragraphStyle]
    }

    private func applyWordWrap(_ wrap: Bool, textView: NSTextView, scrollView: NSScrollView) {
        guard let container = textView.textContainer else { return }
        if wrap {
            let width = max(scrollView.contentSize.width, 1)
            container.widthTracksTextView = true
            container.containerSize = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
            textView.isHorizontallyResizable = false
            textView.autoresizingMask = [.width]
            var frame = textView.frame
            frame.size.width = width
            textView.frame = frame
            scrollView.hasHorizontalScroller = false
        } else {
            container.widthTracksTextView = false
            container.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            textView.isHorizontallyResizable = true
            textView.autoresizingMask = [.width, .height]
            scrollView.hasHorizontalScroller = true
        }
        // Only lay out the visible region so toggling wrap on a 50k-line file stays instant.
        textView.layoutManager?.ensureLayout(forBoundingRect: textView.visibleRect, in: container)
    }

    private func makeEditorView() -> EditorContainer {
        // TextKit 1 with non-contiguous layout: predictable performance on 50k-line files (even
        // with word wrap on) and clean temporary attributes for syntax & bracket highlighting.
        let layoutManager = SyntaxLayoutManager()
        layoutManager.allowsNonContiguousLayout = true
        layoutManager.palette = syntaxPalette
        layoutManager.setLanguage(language, registry: syntaxRegistry)
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: CGFloat.greatestFiniteMagnitude,
                                                     height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = false // adjusted below by `applyWordWrap`
        layoutManager.addTextContainer(container)

        let indent = indentation
        let font = Self.resolveFont(family: editorSettings.fontFamily, size: editorSettings.fontSize)
        let paragraph = Self.makeParagraphStyle(font: font, tabSize: indent.tabSize)
        let attrs = Self.editorAttributes(font: font, paragraphStyle: paragraph)

        let textView = EditorTextView(frame: .zero, textContainer: container)
        textView.indentation = indent
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isHorizontallyResizable = true
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width, .height]
        textView.font = font
        textView.defaultParagraphStyle = paragraph
        textView.typingAttributes = attrs
        textView.backgroundColor = .entryCardBackground
        textView.isRichText = false
        textView.textColor = .textColor
        textView.insertionPointColor = .textColor
        textView.allowsUndo = true
        textView.delegate = self
        textView.usesFindBar = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.textContainerInset = NSSize(width: 6, height: 6)

        if storage.length > 0 {
            storage.beginEditing()
            storage.addAttributes([.font: font, .paragraphStyle: paragraph],
                                  range: NSRange(location: 0, length: storage.length))
            storage.endEditing()
        }

        let scroll = EditorScrollView()
        scroll.documentCursor = nil
        scroll.backgroundColor = .entryCardBackground
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.documentView = textView
        applyWordWrap(wordWrap, textView: textView, scrollView: scroll)
        let gutter = LineNumberGutter(scrollView: scroll, textView: textView) { [unowned self] in self.lineIndex }
        let editor = EditorContainer(scrollView: scroll, gutter: gutter)
        editor.showsGutter = editorSettings.lineNumbers
        return editor
    }
}

/// Colors the lines TextKit paints with temporary (display-only) attributes, so the text,
/// selection, marked text and undo are untouched. `colored` remembers which characters carry
/// current colors; an edit forgets everything after it, because an opened comment or string
/// can recolor the rest of the file.
private final class SyntaxLayoutManager: NSLayoutManager {
    private var highlighter: SyntaxHighlighter?
    private var colored = IndexSet()
    var palette: [SyntaxKind: NSColor] = SyntaxColors.defaultPalette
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
        let textLength = textStorage?.length ?? 0
        var passiveRects: [NSRect] = []
        var activeRects: [NSRect] = []

        if !findMatches.isEmpty, glyphsToShow.length > 0, let container = textContainers.first, textLength > 0 {
            let visibleChars = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
            let visibleStart = visibleChars.location
            let visibleEnd = NSMaxRange(visibleChars)

            var low = 0
            var high = findMatches.count
            while low < high {
                let mid = (low + high) / 2
                if NSMaxRange(findMatches[mid]) <= visibleStart {
                    low = mid + 1
                } else {
                    high = mid
                }
            }

            var index = low
            while index < findMatches.count {
                let match = findMatches[index]
                if match.location >= visibleEnd { break }
                if match.location >= 0, match.length > 0, NSMaxRange(match) <= textLength {
                    let clipped = NSIntersectionRange(match, visibleChars)
                    if clipped.length > 0 {
                        let glyphRange = glyphRange(forCharacterRange: clipped, actualCharacterRange: nil)
                        let isActive = index == activeFindMatchIndex
                        enumerateEnclosingRects(
                            forGlyphRange: glyphRange,
                            withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                            in: container
                        ) { rect, _ in
                            let shifted = rect.offsetBy(dx: origin.x, dy: origin.y)
                            if isActive {
                                activeRects.append(shifted)
                            } else {
                                passiveRects.append(shifted)
                            }
                        }
                    }
                }
                index += 1
            }
        }

        if !passiveRects.isEmpty {
            NSColor.findHighlightColor.withAlphaComponent(0.24).setFill()
            for rect in passiveRects {
                NSBezierPath(roundedRect: rect.insetBy(dx: -1, dy: 0), xRadius: 2.5, yRadius: 2.5).fill()
            }
        }

        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)

        if !activeRects.isEmpty {
            let textView = firstTextView
            let editorFocused = MainActor.assumeIsolated { textView?.window?.firstResponder === textView }
            let fillColor = NSColor.findHighlightColor.withAlphaComponent(editorFocused ? 0.30 : 0.48)
            let strokeColor = NSColor.findHighlightColor.withAlphaComponent(0.85)
            for rect in activeRects {
                let path = NSBezierPath(roundedRect: rect.insetBy(dx: -1, dy: 0), xRadius: 2.5, yRadius: 2.5)
                fillColor.setFill()
                path.fill()
                strokeColor.setStroke()
                path.lineWidth = 1
                path.stroke()
            }
        }
    }

    func setLanguage(_ language: SyntaxLanguage?, registry: SyntaxRegistry) {
        highlighter = language.map { SyntaxHighlighter(language: $0, registry: registry) }
        if let textStorage { removeTemporaryAttribute(.foregroundColor, forCharacterRange: NSRange(location: 0, length: textStorage.length)) }
        colored = IndexSet()
    }

    @MainActor
    func recolorVisible() {
        if let textStorage {
            removeTemporaryAttribute(.foregroundColor, forCharacterRange: NSRange(location: 0, length: textStorage.length))
        }
        colored = IndexSet()
        if let view = firstTextView {
            view.setNeedsDisplay(view.visibleRect)
        }
    }

    @MainActor
    func edited(at location: Int) {
        guard let highlighter else { return }
        highlighter.edited(at: location)
        if let last = colored.last, last >= location { colored.remove(integersIn: location...last) }
        // TextKit redraws only the edited lines; the ones below may change color too.
        if let view = firstTextView { view.setNeedsDisplay(view.visibleRect) }
    }

    override func drawGlyphs(forGlyphRange glyphs: NSRange, at origin: NSPoint) {
        if let highlighter, let storage = textStorage, glyphs.length > 0 {
            let characters = characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            if !colored.contains(integersIn: characters.location..<NSMaxRange(characters)) {
                let (range, tokens) = highlighter.highlight(storage.mutableString, range: characters)
                removeTemporaryAttribute(.foregroundColor, forCharacterRange: range)
                for token in tokens {
                    let color = palette[token.kind] ?? token.kind.defaultColor
                    addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: token.range)
                }
                colored.insert(integersIn: range.location..<NSMaxRange(range))
            }
        }
        super.drawGlyphs(forGlyphRange: glyphs, at: origin)
    }
}

extension SyntaxKind {
    /// Dynamic system colors, so a light/dark switch recolors without rescanning.
    /// Used when the active theme has no matching color.
    var defaultColor: NSColor {
        switch root {
        case .comment: .paneSecondaryLabel
        case .string: .systemRed
        case .keyword: .systemPurple
        case .number: .systemBlue
        case .type: .systemTeal
        case .attribute: .systemOrange
        case .diffInserted: .systemGreen
        case .diffDeleted: .systemRed
        default: .textColor
        }
    }
}

/// Shows the I-beam only where the pointer is really over this text: the document can extend
/// far beyond its pane, and a popup (or its backdrop) drawn by SwiftUI can cover it. Cursor
/// rects ignore what is drawn on top, so the cursor follows the window's hit test instead.
private final class EditorTextView: NSTextView, CodeEditorTextView {
    private var pointerArea: NSTrackingArea?
    var indentation = IndentationStyle()

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            (delegate as? FileBuffer)?.textViewDidMoveToWindow()
        }
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became {
            (delegate as? FileBuffer)?.textViewDidFocus()
        }
        return became
    }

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

    /// Honors detected/configured indentation when pressing Tab; indents lines on multi-line selections.
    override func insertTab(_ sender: Any?) {
        if hasMarkedText() {
            super.insertTab(sender)
            return
        }
        let selection = selectedRange()
        let text = string as NSString
        if selection.length > 0 {
            let selected = text.substring(with: selection)
            if selected.contains("\n") || selected.contains("\r") {
                (delegate as? FileBuffer)?.indent()
                return
            }
        }
        guard indentation.insertSpaces else {
            super.insertTab(sender)
            return
        }
        let tabSize = max(1, min(16, indentation.tabSize))
        let lineStart = text.lineRange(for: NSRange(location: selection.location, length: 0)).location
        let column = max(0, selection.location - lineStart)
        let spacesCount = tabSize - (column % tabSize)
        insertText(String(repeating: " ", count: spacesCount), replacementRange: selection)
    }

    /// Shift-Tab outdents the current line or selected lines.
    override func insertBacktab(_ sender: Any?) {
        if hasMarkedText() {
            super.insertBacktab(sender)
            return
        }
        (delegate as? FileBuffer)?.outdent()
    }

    /// Return preserves indentation, increases after `{`, `(`, `[`, `:`, and splits empty `{|}`.
    override func insertNewline(_ sender: Any?) {
        if hasMarkedText() {
            super.insertNewline(sender)
            return
        }
        let edit = EditorEditing.autoIndentNewline(in: string as NSString,
                                                   selection: selectedRange(),
                                                   style: indentation)
        insertText(edit.replacement, replacementRange: edit.range)
        if selectedRange() != edit.selection {
            setSelectedRange(edit.selection)
        }
    }

    /// The editor's context menu: chat actions, then Cut, Copy and Paste. It replaces NSTextView's
    /// default menu so system items (Font, Spelling, Substitutions, Writing Tools, AutoFill,
    /// Services, Speech) don't appear.
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.automaticallyInsertsWritingToolsItems = false
        menu.allowsContextMenuPlugIns = false
        menu.addItem(withTitle: "Cut", action: #selector(cut(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Copy", action: #selector(copy(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Paste", action: #selector(paste(_:)), keyEquivalent: "")
        let title = selectedRange().length > 0 ? "New Chat with Selection" : "New Chat with File"
        let item = NSMenuItem(title: title, action: #selector(newChatWithContext(_:)), keyEquivalent: "")
        item.target = self
        menu.insertItem(item, at: 0)
        if let model = WorkspaceRegistry.shared.windows.first(where: { $0.window === window }) {
            let add = NSMenuItem(title: "Add to Chat", action: #selector(addToChat(_:)), keyEquivalent: "")
            add.target = self
            if model.chats.active.count > 1 {
                let targets = NSMenu()
                for chat in model.chats.active {
                    let target = targets.addItem(withTitle: chat.title, action: #selector(addToChat(_:)), keyEquivalent: "")
                    target.representedObject = chat.id
                    target.target = self
                }
                add.submenu = targets
            } else {
                add.representedObject = model.chats.active.first?.id
            }
            menu.insertItem(add, at: 1)
        }
        menu.insertItem(.separator(), at: menu.numberOfItems - 3)
        return menu
    }

    @objc private func addToChat(_ sender: NSMenuItem) {
        guard let buffer = delegate as? FileBuffer,
              let model = WorkspaceRegistry.shared.windows.first(where: { $0.window === window }),
              let attachment = model.editorContext(buffer) else { return }
        model.addChatContext(attachment, to: sender.representedObject as? SmartEntry.ID)
    }

    @objc private func newChatWithContext(_ sender: Any?) {
        guard let buffer = delegate as? FileBuffer,
              let model = WorkspaceRegistry.shared.windows.first(where: { $0.window === window }),
              let attachment = model.editorContext(buffer) else { return }
        model.newChat(attachments: [attachment])
    }

    /// Escape closes an open popup, or gives the keys back to the window, instead of offering
    /// completions (NSTextView's default). The input method takes Escape while text is marked.
    override func cancelOperation(_ sender: Any?) {
        if hasMarkedText() { return super.cancelOperation(sender) }
        if let buffer = delegate as? FileBuffer, buffer.findState.isPresented {
            buffer.closeFindBar(restoreEditorFocus: true)
            return
        }
        if let escape = (delegate as? FileBuffer)?.escape { escape() } else { window?.makeFirstResponder(nil) }
    }

    override func cursorUpdate(with event: NSEvent) {
        if isInsideOccludedPopupRegion { return }
        updateCursor(for: event)
    }

    override func mouseEntered(with event: NSEvent) {
        if isInsideOccludedPopupRegion { return }
        if target(at: event.locationInWindow) == .this {
            super.mouseEntered(with: event)
        }
        updateCursor(for: event)
    }

    override func mouseMoved(with event: NSEvent) {
        if isInsideOccludedPopupRegion { return }
        if target(at: event.locationInWindow) == .this {
            super.mouseMoved(with: event)
        }
        updateCursor(for: event)
    }

    override func mouseExited(with event: NSEvent) {
        if isInsideOccludedPopupRegion { return }
        guard event.trackingArea === pointerArea else { return }
        if target(at: event.locationInWindow) == .other, NSCursor.current == .iBeam {
            NSCursor.arrow.set()
        }
    }

    private func updateCursor(for event: NSEvent) {
        switch target(at: event.locationInWindow) {
        case .this:
            NSCursor.iBeam.set()
            // Views underneath (the sidebar's scroller, for one) handle the same move and can
            // set the arrow after this; set the I-beam again once the event is done.
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.isInsideOccludedPopupRegion, let window = self.window else { return }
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
        guard let window, let ownFrame = window.contentView?.superview else { return .other }
        // A popover or panel over the editor is another window, but this window stays key and keeps
        // sending it mouse moves; hit-test whichever window is actually on top at the pointer.
        let screenPoint = window.convertPoint(toScreen: point)
        let topNumber = NSWindow.windowNumber(at: screenPoint, belowWindowWithWindowNumber: 0)
        if topNumber != window.windowNumber {
            guard let top = NSApp.window(withWindowNumber: topNumber),
                  let topFrame = top.contentView?.superview else { return .other }
            let hit = topFrame.hitTest(topFrame.convert(top.convertPoint(fromScreen: screenPoint), from: nil))
            return hit is NSTextView || hit is NSTextField ? .otherText : .other
        }
        let frame = ownFrame
        let hit = frame.hitTest(frame.convert(point, from: nil))
        if !isInsideOccludedPopupRegion, let hit, hit === self || hit.isDescendant(of: self) { return .this }
        return hit is NSTextView || hit is NSTextField ? .otherText : .other
    }
}

/// Prevents `NSScrollView` from registering its own `documentCursor` I-beam cursor rects
/// behind SwiftUI popups; `EditorTextView` owns cursor updates via hit testing instead.
private final class EditorScrollView: NSScrollView {
    override func resetCursorRects() {}
    override func cursorUpdate(with event: NSEvent) {}
}

private extension NSTextStorage {
    func replace(with text: String, attributes: [NSAttributedString.Key: Any]) {
        replaceCharacters(in: NSRange(location: 0, length: length), with: text)
        setAttributes(attributes, range: NSRange(location: 0, length: length))
    }
}

/// Shows a buffer's text view. SwiftUI only hosts it; the buffer owns the AppKit objects.
/// The buffer's scroll view has one owner at a time. `MainAreaState` shows an entry in a pane
/// or the popup, never both, but during a handoff (a pane fading out while the popup grows)
/// two containers can be in the window together: the one that joined the window last claims
/// it, and an older one only takes it back once it is orphaned. SwiftUI may also build a
/// representable more than once; a container that never reaches a window must not keep it.
struct TextEditorView: NSViewRepresentable {
    let buffer: FileBuffer
    var reviewThreads: [GitHubReviewThread] = []
    var problems: [TaskProblem] = []
    var onSelectReviewThread: ((GitHubReviewThread) -> Void)? = nil
    @Environment(\.isOccludedByPopup) private var isOccluded

    func makeNSView(context: Context) -> NSView {
        let view = FillView(content: buffer.editorView)
        view.isOccluded = isOccluded
        buffer.editorView.gutter.reviewThreads = reviewThreads
        buffer.editorView.gutter.onSelectReviewThread = onSelectReviewThread
        buffer.editorView.gutter.problems = problems
        return view
    }

    func updateNSView(_ container: NSView, context: Context) {
        if let fill = container as? FillView {
            fill.isOccluded = isOccluded
        }
        buffer.editorView.gutter.reviewThreads = reviewThreads
        buffer.editorView.gutter.onSelectReviewThread = onSelectReviewThread
        buffer.editorView.gutter.problems = problems
    }
}

/// Keeps its content at its bounds (less `contentInsets`), and takes the content over when it
/// joins a window. With insets, the margin is painted in the text background color so it reads
/// as part of the content.
final class FillView: NSView, PopupOccludableView {
    let content: NSView
    let contentInsets: NSEdgeInsets
    var isOccludedByPopup: Bool { isOccluded }
    var isOccluded: Bool = false {
        didSet {
            guard oldValue != isOccluded else { return }
            if isOccluded, NSCursor.current == .iBeam,
               let window, let frame = window.contentView?.superview {
                let hit = frame.hitTest(frame.convert(window.mouseLocationOutsideOfEventStream, from: nil))
                if !(hit is NSTextView || hit is NSTextField) {
                    NSCursor.arrow.set()
                }
            }
        }
    }

    init(content: NSView, insets: NSEdgeInsets = NSEdgeInsetsZero) {
        self.content = content
        self.contentInsets = insets
        super.init(frame: .zero)
        if hasInsets {
            // A clipped layer background, not `draw(_:)`: an opaque drawing view painted over the
            // card header above it.
            wantsLayer = true
            layer?.masksToBounds = true
            updateMarginColor()
        }
    }

    private var hasInsets: Bool {
        contentInsets.top != 0 || contentInsets.left != 0 || contentInsets.bottom != 0 || contentInsets.right != 0
    }

    private func updateMarginColor() {
        guard hasInsets else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateMarginColor()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        if isOccluded { return nil }
        return super.hitTest(point)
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
        if content.superview === self {
            content.frame = NSRect(x: bounds.minX + contentInsets.left,
                                   y: bounds.minY + contentInsets.bottom,
                                   width: max(0, bounds.width - contentInsets.left - contentInsets.right),
                                   height: max(0, bounds.height - contentInsets.top - contentInsets.bottom))
        }
    }
}

/// A file that can't be shown as text.
struct FileErrorView: View {
    private(set) var url: URL
    let message: String

    var body: some View {
        ContentUnavailableView("Can't Open \(url.lastPathComponent)",
                               systemImage: "exclamationmark.triangle", description: Text(message))
    }
}
