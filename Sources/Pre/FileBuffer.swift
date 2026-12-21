import Combine
import AppKit
import EditorCore
import PreWorkspaceUI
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
        /// Unsaved edits from a draft (Pre quit or crashed before they were saved).
        case restoredDraft(Date)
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
    private let syntax = SyntaxColorer()
    /// Display columns of the widest line, for the text width without word wrap. Grows with
    /// edits; recomputed when the whole text or the tab size changes.
    private var widestColumns = 0
    private var widthRemeasure: Task<Void, Never>?
    private var hasBracketHighlight = false
    /// Per-buffer in-page Find & Replace state (`⌘F` / `⌥⌘F`), owned here so queries and
    /// match highlights persist when switching panes or popping out.
    let findState = EditorFindState()
    private var isUpdatingFindSelection = false
    private var deferredFindRefreshTask: Task<Void, Never>?
    /// Whether the pending deferred re-scan should jump to the nearest match (query typing) or not (edits).
    private var deferredFindJumps = false
    /// Above this many UTF-16 units, live re-scans (query typing, edits) are debounced so keystrokes stay responsive.
    private static let deferredFindThreshold = 200_000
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
        defer { Self.liveBuffers.add(self) }
        do {
            let disk = try TextFile.read(url)
            storage.replace(with: disk.text, attributes: currentEditorAttributes)
            saved.markSaved(disk.text)
            format = disk.format
            knownDigest = disk.digest
            restoreDraft(over: disk)
        } catch TextFile.ReadError.unsupportedEncoding {
            isUnsupportedTextEncoding = true
            failure = "This file isn't text in UTF-8, UTF-16 or UTF-32."
        } catch where !FileManager.default.fileExists(atPath: url.path) && restoreDraftOfDeletedFile() {
            // The file was deleted (a branch switch, say) after the draft was written.
        } catch {
            failure = error.localizedDescription
        }
        lineIndex = LineIndex(storage.mutableString)
        detectIndentation()
        measureWidestLine()
        storage.delegate = self
    }

    /// A blank unsaved file buffer with no path on disk yet.
    /// `draft` is the untitled buffer's text from a previous session, restored as unsaved edits.
    init(untitledID: SmartEntry.ID, title: String, defaultSaveDirectory: URL?, workspace: URL?, draft: Draft? = nil) {
        self.url = URL(filePath: "/\(title)")
        self.untitledID = untitledID
        self.untitledTitle = title
        self.defaultSaveDirectory = defaultSaveDirectory
        self.untitledWorkspace = workspace.map { FileNode.canonical($0).path } ?? ""
        super.init()
        // Save As turns it into a file buffer, which other windows must see.
        Self.liveBuffers.add(self)
        saved.markSaved("")
        if let draft {
            storage.replace(with: draft.text, attributes: currentEditorAttributes)
            hasDraft = true
            isDirty = saved.isDirty(draft.text)
            diskState = .restoredDraft(draft.savedAt)
        }
        lineIndex = LineIndex(storage.mutableString)
        detectIndentation()
        measureWidestLine()
        storage.delegate = self
    }

    /// Any edit can shorten the widest line (a deletion, a line break). Measuring the whole file
    /// costs a few ms on 50,000 rows, so it waits until editing pauses instead of every keystroke.
    private func scheduleWidthRemeasure() {
        widthRemeasure?.cancel()
        widthRemeasure = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, let self else { return }
            measureWidestLine()
            if hasBuiltScrollView { editorView.textWidth = noWrapWidth }
        }
    }

    private func measureWidestLine() {
        widestColumns = lineIndex.widestColumns(in: storage.mutableString, tabSize: indentation.tabSize)
    }

    /// Without word wrap the text view is as wide as the widest line, because TextKit 2 lays out
    /// the whole document whenever the text container is wider than the view.
    private var noWrapWidth: CGFloat? {
        guard !wordWrap else { return nil }
        let font = Self.resolveFont(family: editorSettings.fontFamily, size: editorSettings.fontSize)
        // A proportional font's widest glyph sets the column, so no line can wrap.
        let column = font.isFixedPitch
            ? max(("M" as NSString).size(withAttributes: [.font: font]).width,
                  (" " as NSString).size(withAttributes: [.font: font]).width)
            : font.maximumAdvancement.width
        return ceil(CGFloat(widestColumns + 2) * column) + 2 * (Self.textInset.width + 5)
    }

    private func detectIndentation() {
        let fallback = IndentationStyle(insertSpaces: editorSettings.insertSpaces, tabSize: editorSettings.tabSize)
        detectedIndentation = IndentationStyle.detect(in: storage.mutableString, fallback: fallback)
    }

    nonisolated func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
                                 range editedRange: NSRange, changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters) else { return }
        MainActor.assumeIsolated {
            syntax.edited(at: editedRange.location)
            charactersChanged.send()
            lineIndex.apply(editedRange: editedRange, changeInLength: delta, in: storage.mutableString)
            let columns = lineIndex.widestColumns(in: storage.mutableString, touching: editedRange,
                                                  tabSize: indentation.tabSize)
            if columns > widestColumns {
                widestColumns = columns
                if hasBuiltScrollView { editorView.textWidth = noWrapWidth }
            }
            scheduleWidthRemeasure()
            gutter?.updateThickness()
            gutter?.needsDisplay = true
            updateDirty()
            scheduleDraft()
            if findState.isPresented && !findState.queryText.isEmpty {
                refreshFindMatchesAfterEdit()
            }
        }
    }

    /// A deleted file counts as unsaved: its text exists only here now.
    private func updateDirty() {
        let dirty = saved.isDirty(storage.string) || diskState == .deleted
        if !dirty { removeDraft() }
        guard dirty != isDirty else { return }
        isDirty = dirty
        dirtyChanged?(self)
    }

    // MARK: Drafts

    private static let drafts = DraftStore()
    /// Every file buffer in any window, so a second window's buffer for the same file doesn't
    /// take the first one's live draft as a previous session's.
    private static let liveBuffers = NSHashTable<FileBuffer>.weakObjects()

    private static func isOpenElsewhere(_ path: String, besides buffer: FileBuffer) -> Bool {
        liveBuffers.allObjects.contains { $0 !== buffer && $0.untitledID == nil && $0.url.path == path }
    }
    /// The main folder of the window an untitled buffer belongs to (part of its draft's key).
    private var untitledWorkspace = ""
    private var draftWrite: Task<Void, Never>?
    private var hasDraft = false

    private var draftOwner: Draft.Owner {
        if let untitledID { return .untitled(workspace: untitledWorkspace, id: untitledID) }
        return .file(path: url.path)
    }

    /// Writes the unsaved text to the drafts folder a second after the last edit.
    private func scheduleDraft() {
        guard isDirty, failure == nil else { return }
        draftWrite?.cancel()
        draftWrite = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self, self.isDirty else { return }
            let draft = Draft(owner: self.draftOwner, text: self.storage.string, title: self.untitledTitle,
                              base: self.isUntitled ? nil : self.knownDigest)
            do {
                try Self.drafts.save(draft)
                self.hasDraft = true
            } catch {
                NSLog("Pre: couldn't keep a draft of \(self.displayName): \(error)")
            }
        }
    }

    private func removeDraft() {
        draftWrite?.cancel()
        draftWrite = nil
        guard hasDraft else { return }
        Self.drafts.remove(draftOwner)
        hasDraft = false
    }

    /// The person chose not to save (closing a window or quitting): the edits aren't kept.
    func discardDraft() {
        removeDraft()
    }

    /// Puts back unsaved edits a previous session left in a draft. When the file changed on disk
    /// since, the conflict banner offers both versions; saving keeps the disk version in the
    /// Recovered folder.
    private func restoreDraft(over disk: DiskText) {
        let owner = draftOwner
        // Another window editing this file owns the draft; its edits aren't a previous session's.
        guard !Self.isOpenElsewhere(url.path, besides: self),
              let draft = Self.drafts.draft(for: owner) else { return }
        guard draft.text != disk.text else { return Self.drafts.remove(owner) }
        storage.replace(with: draft.text, attributes: currentEditorAttributes)
        hasDraft = true
        isDirty = true
        if let base = draft.base, base != disk.digest {
            knownDigest = base
            diskState = .conflict(disk)
        } else {
            diskState = .restoredDraft(draft.savedAt)
        }
    }

    /// A draft for a file that's gone comes back as a deleted file: Save recreates it, Close
    /// drops it. False when there is no draft.
    private func restoreDraftOfDeletedFile() -> Bool {
        guard !Self.isOpenElsewhere(url.path, besides: self),
              let draft = Self.drafts.draft(for: draftOwner) else { return false }
        storage.replace(with: draft.text, attributes: currentEditorAttributes)
        // Nothing is saved: if the file comes back (a branch switch), the conflict banner offers both.
        saved.markSaved("")
        knownDigest = nil
        hasDraft = true
        isDirty = true
        diskState = .deleted
        return true
    }

    /// Banner: Discard Changes, back to the file on disk.
    func discardRestoredDraft() {
        revert()
    }

    /// Untitled drafts of the window whose main folder is `workspace` (nil: windows without a
    /// folder), oldest first.
    static func untitledDrafts(workspace: URL?) -> [Draft] {
        let path = workspace.map { FileNode.canonical($0).path } ?? ""
        return drafts.all().filter {
            if case let .untitled(owner, _) = $0.owner { owner == path } else { false }
        }.sorted { $0.savedAt < $1.savedAt }
    }

    /// Paths of files with drafts below `folder`.
    static func draftFiles(in folder: URL) -> [URL] {
        let prefix = FileNode.canonical(folder).path + "/"
        return drafts.all().compactMap {
            if case let .file(path) = $0.owner, path.hasPrefix(prefix) { URL(filePath: path) } else { nil }
        }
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
        removeDraft()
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
        switch diskState {
        case .recovered, .restoredDraft: diskState = .inSync
        default: break
        }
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
        measureWidestLine()
        if hasBuiltScrollView { editorView.textWidth = noWrapWidth }
        syncIndentationToTextView()
        updateBracketHighlight()
        if diskState != .deleted { diskState = .inSync }
        updateDirty()
    }

    /// The file was renamed or moved on disk; the buffer, its edits and undo follow it.
    func moved(to url: URL) {
        removeDraft()
        self.url = url
        scheduleDraft()
        refreshLanguage()
    }

    func refreshLanguage() {
        syntax.setLanguage(language, registry: syntaxRegistry)
    }

    func applySyntaxPalette(_ palette: [SyntaxKind: NSColor]) {
        syntaxPalette = palette
        syntax.palette = palette
        syntax.recolorAll()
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
        if typographyChanged { measureWidestLine() }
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
        editorView.textWidth = noWrapWidth
        editorView.showsGutter = newSettings.lineNumbers
        gutter?.updateThickness()
        gutter?.needsDisplay = true
        textView.needsDisplay = true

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

    /// Scrolls `offset` into view, or to `lineFraction` of the visible height. TextKit 2 lays out
    /// only around the viewport, so the native scroll moves the viewport there first and the rect
    /// is read once that paragraph is laid out.
    private func scrollOffsetIntoView(_ offset: Int, in textView: NSTextView, lineFraction: CGFloat? = nil) {
        let clamped = max(0, min(storage.length, offset))
        textView.scrollRangeToVisible(NSRange(location: clamped, length: 0))
        guard let manager = textView.textLayoutManager,
              let segment = manager.segmentRect(for: NSRange(location: clamped, length: 0)) else { return }
        let rect = segment.offsetBy(dx: textView.textContainerOrigin.x, dy: textView.textContainerOrigin.y)
        let visible = textView.visibleRect
        guard visible.height > 0 else { return }
        let fraction: CGFloat
        if let lineFraction {
            fraction = lineFraction
        } else if !visible.insetBy(dx: 0, dy: min(visible.height * 0.15, 40)).contains(rect.origin) {
            fraction = 0.4
        } else {
            return
        }
        let maxY = max(0, textView.bounds.height - visible.height)
        let targetY = max(0, min(maxY, rect.midY - visible.height * fraction))
        textView.scroll(NSPoint(x: visible.origin.x, y: targetY))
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
        editorView.textWidth = noWrapWidth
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

    /// ⌘V in a Markdown file pastes formatted text (a web page, a document) as Markdown, and a URL
    /// over selected text as a link, in one undoable edit. Returns false to let the plain-text paste run.
    func pasteFormattedAsMarkdown() -> Bool {
        guard failure == nil, languageID == "markdown", let textView, textView.isEditable, !textView.hasMarkedText() else { return false }
        let range = textView.selectedRange()
        let pasteboard = NSPasteboard.general
        let link = pasteboard.string(forType: .string).flatMap {
            ClipboardMarkdown.link(over: storage.mutableString.substring(with: range), pasting: $0)
        }
        guard let markdown = link ?? PasteboardMarkdown.markdown(from: pasteboard) else { return false }
        let end = NSRange(location: range.location + (markdown as NSString).length, length: 0)
        return applyEdit(TextEdit(range: range, replacement: markdown, selection: end), actionName: "Paste")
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
        if deferredFindRefreshTask != nil && deferredFindJumps && findState.isPresented {
            // A debounced query change (large file) hasn't jumped yet: land on its match before closing.
            updateFindMatches(jumpToNearest: true)
        }
        deferredFindRefreshTask?.cancel()
        deferredFindRefreshTask = nil
        guard findState.isPresented else { return }
        findState.isPresented = false
        syncFindHighlights()
        if restoreEditorFocus, let textView, let window = textView.window {
            window.makeFirstResponder(textView)
        }
    }

    /// Called when the user edits the Find query text.
    func findQueryChanged() {
        Self.writeFindPasteboard(findState.queryText)
        if storage.length > Self.deferredFindThreshold && !findState.queryText.isEmpty {
            scheduleDeferredFindRefresh(jumpToNearest: true)
        } else {
            updateFindMatches(jumpToNearest: true)
        }
    }

    /// Recomputes in-page matches for `findState.queryText` and updates editor highlights.
    func updateFindMatches(jumpToNearest: Bool) {
        deferredFindRefreshTask?.cancel()
        deferredFindRefreshTask = nil
        guard failure == nil else { return }

        let pattern = findState.queryText
        guard !pattern.isEmpty else {
            findState.updateResults(matches: [], wasTruncated: false, activeIndex: nil, error: nil)
            syncFindHighlights()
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
                syncFindHighlights()
            }
        } catch let error as SearchError {
            findState.updateResults(matches: [], wasTruncated: false, activeIndex: nil, error: error.message)
            syncFindHighlights()
        } catch {
            findState.updateResults(matches: [], wasTruncated: false, activeIndex: nil, error: error.localizedDescription)
            syncFindHighlights()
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
            syncFindHighlights()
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
        if deferredFindRefreshTask != nil {
            // A debounced re-scan is pending (large file): run it now so stepping or replacing sees current matches.
            updateFindMatches(jumpToNearest: deferredFindJumps)
        } else if findState.matches.isEmpty && findState.errorMessage == nil && !findState.queryText.isEmpty {
            updateFindMatches(jumpToNearest: false)
        } else if !findState.isPresented && !findState.queryText.isEmpty {
            // Re-scan when stepping via ⌘G while the bar is hidden so edits since last search stay accurate.
            updateFindMatches(jumpToNearest: false)
        }
    }

    private func refreshFindMatchesAfterEdit() {
        if storage.length <= Self.deferredFindThreshold {
            updateFindMatches(jumpToNearest: false)
            return
        }
        // On huge files (e.g. 50k lines), clear stale ranges immediately and debounce re-scan
        // so typing stays responsive.
        (textView as? EditorTextView)?.setFindMatches([], activeIndex: nil)
        scheduleDeferredFindRefresh(jumpToNearest: false)
    }

    /// Debounces a full-document re-scan on large files; a query edit keeps its jump even if an edit refresh follows.
    private func scheduleDeferredFindRefresh(jumpToNearest: Bool) {
        deferredFindJumps = (deferredFindRefreshTask != nil && deferredFindJumps) || jumpToNearest
        deferredFindRefreshTask?.cancel()
        deferredFindRefreshTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(70))
            guard !Task.isCancelled, let self, self.findState.isPresented else { return }
            self.updateFindMatches(jumpToNearest: self.deferredFindJumps)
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
        syncFindHighlights()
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
            syncFindHighlights()
        }
    }

    private func syncFindHighlights() {
        guard let textView = textView as? EditorTextView else { return }
        if findState.isPresented && !findState.matches.isEmpty {
            textView.setFindMatches(findState.matches, activeIndex: findState.activeMatchIndex)
        } else {
            textView.setFindMatches([], activeIndex: nil)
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
        guard hasBuiltScrollView, let textView, let manager = textView.textLayoutManager else { return }
        let length = storage.length
        // Rendering attributes follow edits, so stored ranges can be stale: clear the document.
        if hasBracketHighlight, let document = manager.textContentManager?.documentRange {
            manager.removeRenderingAttribute(.backgroundColor, for: document)
            hasBracketHighlight = false
            textView.redisplayTextSurfaces()
        }

        let selection = textView.selectedRange()
        guard !textView.hasMarkedText(), selection.length == 0,
              let match = BracketMatcher.match(in: storage.mutableString, caret: selection.location) else { return }
        let color = NSColor.controlAccentColor.withAlphaComponent(0.24)
        let ranges = [NSRange(location: match.open, length: 1), NSRange(location: match.close, length: 1)]
        guard ranges.allSatisfy({ NSMaxRange($0) <= length }) else { return }
        for range in ranges {
            if let textRange = manager.textRange(for: range) {
                manager.addRenderingAttribute(.backgroundColor, value: color, for: textRange)
            }
        }
        hasBracketHighlight = true
        textView.redisplayTextSurfaces()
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

    fileprivate func viewportPlaces(_ fragment: NSTextLayoutFragment) {
        syntax.placed(fragment)
    }

    fileprivate func viewportDidLayout() {
        syntax.colorPlaced()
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

    /// The container always tracks the view's width: TextKit 2 lays out the whole document when
    /// the container is wider than the view. `EditorContainer` sizes the view (`textWidth`).
    private func applyWordWrap(_ wrap: Bool, textView: NSTextView, scrollView: NSScrollView) {
        textView.textContainer?.widthTracksTextView = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = []
        scrollView.hasHorizontalScroller = !wrap
    }

    private static let textInset = NSSize(width: 6, height: 6)

    private func makeEditorView() -> EditorContainer {
        // TextKit 2 over the buffer's own storage. Layout and coloring happen only around the
        // viewport. Never read `textView.layoutManager`: that switches the view to TextKit 1.
        let indent = indentation
        let font = Self.resolveFont(family: editorSettings.fontFamily, size: editorSettings.fontSize)
        let paragraph = Self.makeParagraphStyle(font: font, tabSize: indent.tabSize)
        let attrs = Self.editorAttributes(font: font, paragraphStyle: paragraph)
        // Before TextKit 2 sees the storage, so this isn't processed as an edit of every paragraph.
        if storage.length > 0 {
            storage.beginEditing()
            storage.addAttributes([.font: font, .paragraphStyle: paragraph],
                                  range: NSRange(location: 0, length: storage.length))
            storage.endEditing()
        }

        let content = NSTextContentStorage()
        content.textStorage = storage
        let layoutManager = NSTextLayoutManager()
        content.addTextLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: CGFloat.greatestFiniteMagnitude,
                                                     height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layoutManager.textContainer = container
        syntax.palette = syntaxPalette
        syntax.attach(layoutManager, storage: storage)
        syntax.setLanguage(language, registry: syntaxRegistry)

        let textView = EditorTextView(frame: NSRect(x: 0, y: 0, width: max(noWrapWidth ?? 0, 600), height: 0),
                                      textContainer: container)
        textView.content = content
        syntax.view = textView
        textView.indentation = indent
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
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
        textView.textContainerInset = Self.textInset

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
        editor.textWidth = noWrapWidth
        return editor
    }
}

/// Colors paragraphs with rendering (display-only) attributes, so the text, selection, marked
/// text and undo are untouched. The text view passes every fragment its viewport places
/// (`configureRenderingSurfaceFor`) and they are colored once that layout finishes, so the walk
/// is bounded by the viewport. `colored` remembers which characters carry current colors; an
/// edit forgets everything after it, because an opened comment or string can recolor the rest.
///
/// TextKit 2 quirks (macOS 27): `renderingAttributesValidator` runs only when a fragment is
/// created and `invalidateRenderingAttributes` doesn't bring it back. Attributes changed during
/// layout show on a fragment's first draw but don't redraw one already drawn; changed outside
/// layout, they do. So a fragment seen before whose colors changed is recolored on the next turn.
@MainActor
private final class SyntaxColorer {
    private struct Span: Equatable {
        let kind: SyntaxKind
        let location: Int
        let length: Int
    }
    private final class Applied {
        let generation: Int
        let spans: [Span]
        init(generation: Int, spans: [Span]) {
            self.generation = generation
            self.spans = spans
        }
    }
    private var highlighter: SyntaxHighlighter?
    private weak var manager: NSTextLayoutManager?
    private weak var storage: NSTextStorage?
    weak var view: NSTextView?
    private var colored = IndexSet()
    private var placed: [NSTextLayoutFragment] = []
    private let applied = NSMapTable<NSTextLayoutFragment, Applied>.weakToStrongObjects()
    /// Bumped when the palette or language changes, so equal spans still recolor.
    private var generation = 0
    var palette: [SyntaxKind: NSColor] = SyntaxColors.defaultPalette

    func attach(_ manager: NSTextLayoutManager, storage: NSTextStorage) {
        self.manager = manager
        self.storage = storage
    }

    func setLanguage(_ language: SyntaxLanguage?, registry: SyntaxRegistry) {
        highlighter = language.map { SyntaxHighlighter(language: $0, registry: registry) }
        recolorAll()
    }

    func recolorAll() {
        generation += 1
        colored = IndexSet()
        manager?.textViewportLayoutController.layoutViewport()
    }

    /// Called while the storage processes an edit; the viewport layout that follows recolors.
    func edited(at location: Int) {
        highlighter?.edited(at: location)
        // From the character before the edit too: a deletion at the end of the text leaves
        // nothing after `location`, and its shortened line would otherwise look colored.
        let from = max(0, location - 1)
        if let last = colored.last, last >= from { colored.remove(integersIn: from...last) }
    }

    func placed(_ fragment: NSTextLayoutFragment) {
        placed.append(fragment)
    }

    /// After the viewport's layout: colors the fragments it placed that aren't current.
    func colorPlaced() {
        let fragments = placed
        placed = []
        guard let manager, let storage else { return }
        var redraw = false
        for fragment in fragments {
            guard let content = manager.textContentManager else { return }
            let range = fragment.rangeInElement
            let start = manager.offset(of: range.location)
            let end = start + content.offset(from: range.location, to: range.endLocation)
            guard end > start, end <= storage.length, !colored.contains(integersIn: start..<end) else { continue }
            colored.insert(integersIn: start..<end)
            let tokens = highlighter?.highlight(storage.mutableString, range: NSRange(location: start, length: end - start)).tokens ?? []
            let spans = tokens.map { Span(kind: $0.kind, location: $0.range.location - start, length: $0.range.length) }
            let previous = applied.object(forKey: fragment)
            if let previous, previous.generation == generation, previous.spans == spans { continue }
            applied.setObject(Applied(generation: generation, spans: spans), forKey: fragment)
            apply(spans, to: fragment, in: manager)
            redraw = redraw || previous != nil
        }
        // A new fragment draws after this layout anyway.
        if redraw { view?.redisplayTextSurfaces() }
    }

    private func apply(_ spans: [Span], to fragment: NSTextLayoutFragment, in manager: NSTextLayoutManager) {
        guard let content = manager.textContentManager else { return }
        let range = fragment.rangeInElement
        manager.removeRenderingAttribute(.foregroundColor, for: range)
        for span in spans {
            guard let a = content.location(range.location, offsetBy: span.location),
                  let b = content.location(a, offsetBy: span.length),
                  let textRange = NSTextRange(location: a, end: b) else { continue }
            manager.addRenderingAttribute(.foregroundColor, value: palette[span.kind] ?? span.kind.defaultColor, for: textRange)
        }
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
    /// The view holds its TextKit 2 content storage; the layout manager references it weakly.
    var content: NSTextContentStorage?
    private var findMatches: [NSRange] = []
    private var activeFindMatchIndex: Int?

    func setFindMatches(_ matches: [NSRange], activeIndex: Int?) {
        guard matches != findMatches || activeIndex != activeFindMatchIndex else { return }
        findMatches = matches
        activeFindMatchIndex = activeIndex
        setNeedsDisplay(visibleRect)
    }

    override func textViewportLayoutController(_ controller: NSTextViewportLayoutController,
                                               configureRenderingSurfaceFor fragment: NSTextLayoutFragment) {
        (delegate as? FileBuffer)?.viewportPlaces(fragment)
        super.textViewportLayoutController(controller, configureRenderingSurfaceFor: fragment)
    }

    override func textViewportLayoutControllerDidLayout(_ controller: NSTextViewportLayoutController) {
        super.textViewportLayoutControllerDidLayout(controller)
        (delegate as? FileBuffer)?.viewportDidLayout()
    }

    /// Find matches are drawn under the text, only for those inside the viewport.
    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        FindMatchHighlighter.draw(findMatches, activeIndex: activeFindMatchIndex, in: self, dirtyRect: rect)
    }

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

    /// Formatted text pastes as Markdown in Markdown files; Paste and Match Style stays plain.
    override func paste(_ sender: Any?) {
        if (delegate as? FileBuffer)?.pasteFormattedAsMarkdown() == true { return }
        super.paste(sender)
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
            switch model.addToChatTarget {
            case .chat(let id):
                add.representedObject = id
            case .choose(let chats, let offerNew):
                let targets = NSMenu()
                for chat in chats {
                    let target = targets.addItem(withTitle: chat.title, action: #selector(addToChat(_:)), keyEquivalent: "")
                    target.representedObject = chat.id
                    target.target = self
                }
                if offerNew {
                    targets.addItem(.separator())
                    targets.addItem(withTitle: "New Chat", action: #selector(addToChat(_:)), keyEquivalent: "").target = self
                }
                add.submenu = targets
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
    @Environment(\.isCardOpenerClone) private var isOpenerClone

    func makeNSView(context: Context) -> NSView {
        let view = FillView(content: buffer.editorView)
        view.isOpenerClone = isOpenerClone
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
    /// The copy a popup or pane animates while it opens; the editor moves to the real card after.
    var isOpenerClone = false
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
