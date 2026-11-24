import AppKit
import EditorCore
import SwiftUI

/// One open file's in-memory text, keyed by canonical URL in the window model so edits,
/// selection and undo survive switching entries. Saved in the encoding and line endings it was
/// read with (`TextFormat`), so an unedited file writes back byte for byte.
@MainActor
final class FileBuffer: NSObject, ObservableObject, NSTextStorageDelegate, NSTextViewDelegate {
    private(set) var url: URL
    private(set) var failure: String?
    let storage = NSTextStorage()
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
    /// Deferred Go to Line / history / Find jump waiting for this buffer's text view to join a window.
    private struct PendingJump {
        let line: Int
        let column: Int?
        let selectionLength: Int
        let showFindIndicator: Bool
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
            failure = "This file isn't text in UTF-8, UTF-16 or UTF-32."
        } catch {
            failure = error.localizedDescription
        }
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
            lineIndex.apply(editedRange: editedRange, changeInLength: delta, in: storage.mutableString)
            gutter?.updateThickness()
            gutter?.needsDisplay = true
            updateDirty()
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
        guard failure == nil else { return }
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

    /// Don't Save: back to the file on disk, with undo history cleared.
    func revert() {
        guard failure == nil else { return }
        var text = saved.savedText
        if let disk = try? TextFile.read(url) {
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
    func goToLine(_ line: Int, column: Int? = nil, selectionLength: Int = 0, showFindIndicator: Bool = false) {
        guard failure == nil else { return }
        _ = editorView
        guard let textView else { return }
        let offset = lineIndex.offset(line: line, column: column, in: storage.mutableString)
        let clampedLength = max(0, min(selectionLength, storage.length - offset))
        let target = NSRange(location: offset, length: clampedLength)
        textView.setSelectedRange(target)
        if let window = textView.window {
            pendingJump = nil
            scrollOffsetIntoView(offset, in: textView)
            window.makeFirstResponder(textView)
            if showFindIndicator && target.length > 0 {
                textView.showFindIndicator(for: target)
            }
        } else {
            pendingJump = PendingJump(
                line: line,
                column: column,
                selectionLength: selectionLength,
                showFindIndicator: showFindIndicator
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
                           showFindIndicator: jump.showFindIndicator)
        }
    }

    private func scrollOffsetIntoView(_ offset: Int, in textView: NSTextView) {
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
        if visible.height > 0 && !visible.insetBy(dx: 0, dy: min(visible.height * 0.15, 40)).contains(rect.origin) {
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
    private func applyEdit(_ edit: TextEdit, actionName: String) -> Bool {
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
        case .comment: .secondaryLabelColor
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
private final class EditorTextView: NSTextView {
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

    /// Escape closes an open popup, or gives the keys back to the window, instead of offering
    /// completions (NSTextView's default). The input method takes Escape while text is marked.
    override func cancelOperation(_ sender: Any?) {
        if hasMarkedText() { return super.cancelOperation(sender) }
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
        guard let frame = window?.contentView?.superview else { return .other }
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
/// The buffer's scroll view has one owner at a time. `MainAreaState` shows an entry in a view
/// or the popup, never both, but during a handoff (a pane fading out while the popup grows)
/// two containers can be in the window together: the one that joined the window last claims
/// it, and an older one only takes it back once it is orphaned. SwiftUI may also build a
/// representable more than once; a container that never reaches a window must not keep it.
struct TextEditorView: NSViewRepresentable {
    let buffer: FileBuffer
    @Environment(\.isOccludedByPopup) private var isOccluded

    func makeNSView(context: Context) -> NSView {
        let view = FillView(content: buffer.editorView)
        view.isOccluded = isOccluded
        return view
    }

    func updateNSView(_ container: NSView, context: Context) {
        if let fill = container as? FillView {
            fill.isOccluded = isOccluded
        }
    }
}

/// Keeps its content at its bounds, and takes the content over when it joins a window.
private final class FillView: NSView, PopupOccludableView {
    let content: NSView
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

    init(content: NSView) {
        self.content = content
        super.init(frame: .zero)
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
        if content.superview === self { content.frame = bounds }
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
