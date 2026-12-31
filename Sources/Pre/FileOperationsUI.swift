import AppKit
import EditorCore
import SwiftUI

/// Workspace file operations (New File, New Folder, Rename, Duplicate, Move to Trash, Reveal in Finder)
/// plus Finder-style undo/redo integrated with open buffers, smart entries and explorers.
extension WorkspaceWindowModel {
    /// The currently active file explorer: keyboard-focused explorer first, else the active entry's explorer.
    var activeExplorer: FileExplorerModel? {
        if let focused = openExplorers.first(where: { $0.hasKeyFocus(in: self) }) {
            return focused
        }
        guard let entry = area.activeEntry.flatMap(entry(id:)),
              entry.kind.showsExplorer,
              let url = entry.url else {
            return nil
        }
        return explorer(for: url)
    }

    /// Directory where New File / New Folder creates an item when invoked from the menu bar or `⌘K`.
    var newItemTargetFolder: URL? {
        if let explorer = activeExplorer {
            return targetFolder(in: explorer, selection: explorer.primarySelection ?? explorer.selection.first)
        }
        if let entry = area.activeEntry.flatMap(entry(id:)), let url = entry.url {
            if entry.kind == .file {
                return FileNode.canonical(url.deletingLastPathComponent())
            }
            if entry.kind.showsExplorer {
                return FileNode.canonical(url)
            }
        }
        return mainFolder.map(FileNode.canonical)
    }

    /// Target item for single-item operations (Rename, etc.) from the menu bar or `⌘K`.
    var fileOperationTargetURL: URL? {
        if let explorer = activeExplorer {
            if explorer.selection.count > 1 { return nil }
            return explorer.singleSelection ?? explorer.activeColumnFolder
        }
        if let entry = area.activeEntry.flatMap(entry(id:)), entry.kind == .file, let url = entry.url {
            return FileNode.canonical(url)
        }
        if let entry = selectedEntry, entry.kind == .file, let url = entry.url {
            return FileNode.canonical(url)
        }
        if let entry = area.activeEntry.flatMap(entry(id:)),
           entry.kind.showsExplorer,
           let url = entry.url {
            return FileNode.canonical(url)
        }
        return mainFolder.map(FileNode.canonical)
    }

    /// Target items for multi-item operations (Duplicate, Move to Trash, Reveal in Finder).
    var fileOperationTargetURLs: [URL] {
        if let explorer = activeExplorer {
            let selected = explorer.selectedURLs
            return selected.isEmpty ? [explorer.activeColumnFolder] : selected
        }
        return fileOperationTargetURL.map { [$0] } ?? []
    }

    /// Folder inside `explorer` where a new item relative to `selection` should be created.
    func targetFolder(in explorer: FileExplorerModel, selection: URL?) -> URL {
        guard let selection else { return explorer.activeColumnFolder }
        let canonical = FileNode.canonical(selection)
        if let row = explorer.outline.rows.first(where: { $0.id == canonical }) {
            return row.node.isDirectory ? canonical : FileNode.canonical(canonical.deletingLastPathComponent())
        }
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: canonical.path, isDirectory: &isDir), isDir.boolValue {
            return canonical
        }
        return FileNode.canonical(canonical.deletingLastPathComponent())
    }

    /// True when `url` exists and lies strictly inside the main folder or a reference folder
    /// (workspace roots themselves cannot be renamed, duplicated, or trashed here).
    func canMutateFileItem(_ url: URL) -> Bool {
        let canonical = FileNode.canonical(url)
        guard canonical != folders.main, !folders.references.contains(canonical),
              containingFolder(of: canonical) != nil else { return false }
        return FileManager.default.fileExists(atPath: canonical.path)
    }

    func canRevealInFinder(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: FileNode.canonical(url).path)
    }

    /// Folder that Open Folder opens for `url`: `url` itself when it is an existing directory,
    /// otherwise its parent folder (selecting the file when it exists).
    func containingFolderTarget(for url: URL) -> (folder: URL, select: URL?)? {
        let canonical = FileNode.canonical(url)
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: canonical.path, isDirectory: &isDir) {
            if isDir.boolValue {
                return (canonical, nil)
            }
            let parent = FileNode.canonical(canonical.deletingLastPathComponent())
            var parentIsDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: parent.path, isDirectory: &parentIsDir),
                  parentIsDir.boolValue else { return nil }
            return (parent, canonical)
        }
        let parent = FileNode.canonical(canonical.deletingLastPathComponent())
        var parentIsDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: parent.path, isDirectory: &parentIsDir),
              parentIsDir.boolValue else { return nil }
        return (parent, nil)
    }

    func canOpenContainingFolder(_ url: URL) -> Bool {
        containingFolderTarget(for: url) != nil
    }

    /// Enclosing folder for a directory `url`, selecting `url` inside its parent when it exists.
    /// Returns `nil` at filesystem root `/` or when the parent does not exist.
    func enclosingFolderTarget(for url: URL) -> (folder: URL, select: URL?)? {
        let canonical = FileNode.canonical(url)
        let parent = FileNode.canonical(canonical.deletingLastPathComponent())
        guard parent != canonical else { return nil }
        var parentIsDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: parent.path, isDirectory: &parentIsDir),
              parentIsDir.boolValue else { return nil }
        let itemExists = FileManager.default.fileExists(atPath: canonical.path)
        return (parent, itemExists ? canonical : nil)
    }

    func canOpenEnclosingFolder(_ url: URL) -> Bool {
        enclosingFolderTarget(for: url) != nil
    }

    /// Target for File › Open Containing Folder, Open Folder or Open Enclosing Folder and `⌘L`.
    var openContainingFolderTarget: (folder: URL, select: URL?, isEnclosing: Bool)? {
        if let explorer = activeExplorer {
            if let selected = explorer.singleSelection {
                guard let target = containingFolderTarget(for: selected),
                      target.folder != explorer.root else { return nil }
                return (target.folder, target.select, false)
            }
            return enclosingFolderTarget(for: explorer.root).map { ($0.folder, $0.select, true) }
        }
        if let entry = area.activeEntry.flatMap(entry(id:)), let url = entry.url {
            if entry.kind == .file {
                return containingFolderTarget(for: url).map { ($0.folder, $0.select, false) }
            }
            if entry.kind.showsExplorer {
                return enclosingFolderTarget(for: url).map { ($0.folder, $0.select, true) }
            }
        }
        if let entry = selectedEntry, let url = entry.url {
            if entry.kind == .file {
                return containingFolderTarget(for: url).map { ($0.folder, $0.select, false) }
            }
            if entry.kind.showsExplorer {
                return enclosingFolderTarget(for: url).map { ($0.folder, $0.select, true) }
            }
        }
        if let terminalID = focusedTerminalID ?? (area.activeEntry.flatMap { terminals.session($0)?.id }),
           let session = terminals.session(terminalID), session.host == nil {
            let directory = terminalControllers[terminalID]?.directory ?? session.workingDirectory
            return containingFolderTarget(for: directory).map { ($0.folder, $0.select, false) }
        }
        return nil
    }

    var canCreateNewItem: Bool { newItemTargetFolder != nil }
    var canRenameTargetFileItem: Bool { fileOperationTargetURL.map(canMutateFileItem) ?? false }
    var canMutateTargetFileItem: Bool {
        let targets = fileOperationTargetURLs
        return !targets.isEmpty && targets.contains(where: canMutateFileItem)
    }
    var canOpenContainingFolderTarget: Bool { openContainingFolderTarget != nil }
    var canRevealTargetInFinder: Bool { fileOperationTargetURLs.contains(where: canRevealInFinder) }

    // MARK: - Prompts

    func promptNewFile(in folder: URL? = nil) {
        guard let target = (folder.map(FileNode.canonical) ?? newItemTargetFolder) else {
            NSSound.beep()
            return
        }
        presentNameSheet(
            title: "New File",
            information: "Create in \(displayLocation(of: target)). Subfolders like “sub/File.swift” are created automatically.",
            placeholder: "File name",
            initialValue: "",
            selectionRange: nil,
            confirmTitle: "Create"
        ) { [weak self] name in
            self?.createFile(named: name, in: target)
        }
    }

    func promptNewFolder(in folder: URL? = nil) {
        guard let target = (folder.map(FileNode.canonical) ?? newItemTargetFolder) else {
            NSSound.beep()
            return
        }
        presentNameSheet(
            title: "New Folder",
            information: "Create in \(displayLocation(of: target)).",
            placeholder: "Folder name",
            initialValue: "",
            selectionRange: nil,
            confirmTitle: "Create"
        ) { [weak self] name in
            self?.createFolder(named: name, in: target)
        }
    }

    func promptRename(_ url: URL? = nil) {
        guard let target = (url.map(FileNode.canonical) ?? fileOperationTargetURL),
              canMutateFileItem(target) else {
            NSSound.beep()
            return
        }
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: target.path, isDirectory: &isDir)
        let isPackage = (try? target.resourceValues(forKeys: [.isPackageKey]).isPackage) ?? false
        let isDirectory = exists && isDir.boolValue && !isPackage
        let currentName = target.lastPathComponent
        let range = FileOperations.renameSelectionRange(for: currentName, isDirectory: isDirectory)
        let shouldRefocusBuffer = shouldRestoreEditorFocus(for: target)
        presentNameSheet(
            title: "Rename “\(currentName)”",
            information: "Enter a new name.",
            placeholder: currentName,
            initialValue: currentName,
            selectionRange: range,
            confirmTitle: "Rename"
        ) { [weak self] newName in
            self?.renameItem(at: target, to: newName, restoreEditorFocus: shouldRefocusBuffer)
        }
    }

    // MARK: - Operations

    @discardableResult
    func createFile(named rawName: String, in folder: URL) -> URL? {
        let folder = FileNode.canonical(folder)
        do {
            let created = try FileOperations.createFile(named: rawName, in: folder)
            recordFileOperation(.createFile(url: created.url, createdRoot: created.createdRoot))
            let changes = FileOperations.folderRefresh(for: created.createdRoot, alsoTouch: created.url)
            syncExplorersAfterMutation(changes, expandingTo: created.url, selecting: created.url)
            openFile(created.url, relativeTo: containingFolder(of: created.url) ?? folder)
            let createdURL = created.url
            DispatchQueue.main.async { [weak self] in
                self?.buffer(for: createdURL).goToLine(1, column: 1)
            }
            refreshGit()
            return created.url
        } catch {
            presentFileOperationError(error, title: "Couldn’t create file.")
            return nil
        }
    }

    @discardableResult
    func createFolder(named rawName: String, in folder: URL) -> URL? {
        let folder = FileNode.canonical(folder)
        do {
            let created = try FileOperations.createFolder(named: rawName, in: folder)
            recordFileOperation(.createFolder(url: created.url, createdRoot: created.createdRoot))
            let changes = FileOperations.folderRefresh(for: created.createdRoot, alsoTouch: created.url)
            syncExplorersAfterMutation(changes, expandingTo: created.url, selecting: created.url)
            refreshGit()
            return created.url
        } catch {
            presentFileOperationError(error, title: "Couldn’t create folder.")
            return nil
        }
    }

    @discardableResult
    func renameItem(at source: URL, to rawName: String, restoreEditorFocus: Bool? = nil) -> URL? {
        let source = FileNode.canonical(source)
        guard canMutateFileItem(source) else { NSSound.beep(); return nil }
        let shouldFocus = restoreEditorFocus ?? shouldRestoreEditorFocus(for: source)
        do {
            let destination = try FileOperations.rename(from: source, to: rawName)
            guard destination != source else { return destination }
            recordFileOperation(.rename(from: source, to: destination))
            let changes = FileOperations.renameChanges(from: source, to: destination)
            applyLocalRename(changes, selecting: destination)
            if shouldFocus {
                restoreFocusToRenamedEditor(at: destination)
            }
            refreshGit()
            return destination
        } catch {
            presentFileOperationError(error, title: "Couldn’t rename “\(source.lastPathComponent)”.")
            return nil
        }
    }

    @discardableResult
    func duplicateItem(_ url: URL? = nil) -> URL? {
        if url == nil {
            let targets = fileOperationTargetURLs.filter(canMutateFileItem)
            if targets.count > 1 {
                return duplicateItems(targets).first
            }
        }
        guard let source = (url.map(FileNode.canonical) ?? fileOperationTargetURL),
              canMutateFileItem(source) else {
            NSSound.beep()
            return nil
        }
        do {
            let copy = try FileOperations.duplicate(at: source)
            recordFileOperation(.duplicate(source: source, copy: copy))
            let changes = FileOperations.folderRefresh(for: copy)
            syncExplorersAfterMutation(changes, expandingTo: copy, selecting: copy)
            var isDir: ObjCBool = false
            let isFile = FileManager.default.fileExists(atPath: copy.path, isDirectory: &isDir) && !isDir.boolValue
            if isFile, !isAnyExplorerVisible {
                openFile(copy, relativeTo: containingFolder(of: copy))
            }
            refreshGit()
            return copy
        } catch {
            presentFileOperationError(error, title: "Couldn’t duplicate “\(source.lastPathComponent)”.")
            return nil
        }
    }

    @discardableResult
    func duplicateItems(_ urls: [URL]) -> [URL] {
        let targets = urls.map(FileNode.canonical).filter(canMutateFileItem)
        guard !targets.isEmpty else { NSSound.beep(); return [] }
        var copies: [URL] = []
        for source in targets {
            do {
                let copy = try FileOperations.duplicate(at: source)
                recordFileOperation(.duplicate(source: source, copy: copy))
                let changes = FileOperations.folderRefresh(for: copy)
                syncExplorersAfterMutation(changes, expandingTo: copy, selecting: nil)
                copies.append(copy)
            } catch {
                presentFileOperationError(error, title: "Couldn’t duplicate “\(source.lastPathComponent)”.")
            }
        }
        if !copies.isEmpty {
            for explorer in openExplorers {
                let matching = copies.filter { DiskChanges.url($0, isAtOrUnder: explorer.root) }
                if !matching.isEmpty {
                    explorer.selection = Set(matching)
                    explorer.primarySelection = matching.last
                }
            }
            refreshGit()
        }
        return copies
    }

    func requestMoveToTrash(_ url: URL? = nil) {
        if url == nil {
            let targets = fileOperationTargetURLs.filter(canMutateFileItem)
            if targets.count > 1 {
                requestMoveToTrash(targets)
                return
            }
        }
        guard let target = (url.map(FileNode.canonical) ?? fileOperationTargetURL),
              canMutateFileItem(target) else {
            NSSound.beep()
            return
        }
        requestMoveToTrash([target])
    }

    func requestMoveToTrash(_ urls: [URL]) {
        var seen: Set<URL> = []
        let candidates = urls.map(FileNode.canonical).filter { canMutateFileItem($0) && seen.insert($0).inserted }
        let targets = candidates.filter { url in
            !candidates.contains { other in other != url && DiskChanges.url(url, isAtOrUnder: other) }
        }
        guard !targets.isEmpty else {
            NSSound.beep()
            return
        }
        let dirty = openBuffers.filter { buffer in
            !buffer.isUntitled && buffer.isDirty && targets.contains { DiskChanges.url(buffer.url, isAtOrUnder: $0) }
        }
        guard !dirty.isEmpty else {
            for target in targets { performMoveToTrash(target) }
            return
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        if targets.count == 1, let target = targets.first {
            alert.messageText = dirty.count == 1 && dirty[0].url == target
                ? "“\(target.lastPathComponent)” has unsaved changes."
                : "“\(target.lastPathComponent)” contains unsaved files."
            alert.informativeText = "Moving it to the Trash will discard your unsaved edits."
        } else {
            alert.messageText = "Selected items have unsaved changes."
            alert.informativeText = "Moving \(targets.count) items to the Trash will discard your unsaved edits."
        }
        let trash = alert.addButton(withTitle: "Move to Trash")
        trash.hasDestructiveAction = true
        trash.keyEquivalent = ""
        let cancel = alert.addButton(withTitle: "Cancel")
        cancel.keyEquivalent = "\r"
        let handle: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            MainActor.assumeIsolated {
                for target in targets { self?.performMoveToTrash(target) }
            }
        }
        if let window {
            alert.beginSheetModal(for: window, completionHandler: handle)
        } else {
            handle(alert.runModal())
        }
    }

    private func performMoveToTrash(_ target: URL) {
        let target = FileNode.canonical(target)
        do {
            let trashed = try FileOperations.moveToTrash(at: target)
            removeItemsAtOrUnder(target)
            let changes = FileOperations.folderRefresh(for: target)
            syncExplorersAfterMutation(changes, expandingTo: nil, selecting: nil, clearingUnder: target)
            recordFileOperation(.trash(original: target, trashed: trashed))
            refreshGit()
        } catch {
            presentFileOperationError(error, title: "Couldn’t move “\(target.lastPathComponent)” to Trash.")
        }
    }

    func openContainingFolder(_ url: URL? = nil) {
        let resolved: (folder: URL, select: URL?)? = if let url {
            containingFolderTarget(for: url)
        } else {
            openContainingFolderTarget.map { ($0.folder, $0.select) }
        }
        openResolvedFolder(resolved)
    }

    func openEnclosingFolder(_ url: URL) {
        openResolvedFolder(enclosingFolderTarget(for: url))
    }

    func openFolder(_ folder: URL, selecting child: URL?) {
        let canonicalFolder = FileNode.canonical(folder)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: canonicalFolder.path, isDirectory: &isDir),
              isDir.boolValue else {
            NSSound.beep()
            return
        }
        let canonicalChild = child.map(FileNode.canonical)
        let select = canonicalChild.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        openResolvedFolder((canonicalFolder, select))
    }

    func relativePath(for url: URL) -> String? {
        let canonical = FileNode.canonical(url)
        guard let root = containingFolder(of: canonical) else { return nil }
        return FileNode.relativePath(of: canonical, from: root)
    }

    func copyToPasteboard(_ string: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(string, forType: .string)
    }

    private func openResolvedFolder(_ resolved: (folder: URL, select: URL?)?) {
        guard let resolved else {
            NSSound.beep()
            return
        }
        openFolder(resolved.folder)
        guard let item = resolved.select else { return }
        let explorer = explorer(for: resolved.folder)
        guard let node = explorer.outline.children[resolved.folder]?.first(where: { $0.url == item }) else {
            return
        }
        explorer.reveal(node)
    }

    /// Finder-consistent keyboard shortcuts when a file explorer holds key focus.
    func handleExplorerKey(keyCode: UInt16, flags: NSEvent.ModifierFlags, in explorer: FileExplorerModel) -> Bool {
        // ⌘⌫: Move selected item(s) to Trash.
        if keyCode == 51, flags == .command {
            let targets = explorer.selectedURLs.filter(canMutateFileItem)
            guard !targets.isEmpty else { return false }
            requestMoveToTrash(targets)
            return true
        }
        // ⌘↓: Open selected file(s) or enter/open selected folder.
        if keyCode == 125, flags == .command {
            let targets = explorer.selectedURLs
            guard !targets.isEmpty else { return false }
            if targets.count == 1, let only = targets.first {
                var isDir: ObjCBool = false
                let isDirectory = FileManager.default.fileExists(atPath: only.path, isDirectory: &isDir) && isDir.boolValue
                if isDirectory {
                    switch explorer.mode {
                    case .list, .icons:
                        explorer.navigateInto(only)
                    case .columns:
                        openFolder(only)
                    case .outline:
                        explorer.outline.toggle(only)
                    }
                } else {
                    openFile(only, relativeTo: explorer.root)
                }
            } else {
                openAll(targets)
            }
            return true
        }
        // ⌘↑: Navigate to enclosing folder.
        if keyCode == 126, flags == .command {
            return explorer.navigateToEnclosingFolder()
        }
        // Return: Rename single selected item (Finder convention).
        if keyCode == 36, flags.isEmpty {
            guard let only = explorer.singleSelection, canMutateFileItem(only) else { return false }
            promptRename(only)
            return true
        }
        // Space: Quick Look (preview/open selected item as popup).
        if keyCode == 49, flags.isEmpty {
            guard let target = explorer.primarySelection ?? explorer.selection.first else { return false }
            var isDir: ObjCBool = false
            let isDirectory = FileManager.default.fileExists(atPath: target.path, isDirectory: &isDir) && isDir.boolValue
            let entry: SmartEntry = isDirectory
                ? folderEntry(target)
                : SmartEntry.file(target, relativeTo: explorer.root)
            sidebarClose.unhide(entry.id)
            if entry.kind == .folder || entry.kind == .file { recordRecent(entry) }
            let mode: FileViewMode? = (!isDirectory && FilePreviewCatalog.builtIn.canPreviewTextFile(target)) ? .preview : nil
            presentPointerPopup(entry, mode)
            return true
        }
        // ⌘A: Select all items in the current explorer view.
        if keyCode == 0, flags == .command {
            explorer.selectAllInCurrentView()
            return true
        }
        // ⌘C: Copy selected item(s) to the system pasteboard (Finder-compatible).
        if keyCode == 8, flags == .command {
            let targets = explorer.selectedURLs
            guard !targets.isEmpty else { return false }
            copyFileItems(targets)
            return true
        }
        // ⌘V: Paste copied item(s) into the target folder.
        if keyCode == 9, flags == .command {
            let folder = targetFolder(in: explorer, selection: explorer.primarySelection ?? explorer.selection.first)
            return pasteFileItems(into: folder)
        }
        // ⌥⌘V: Move copied item(s) into the target folder (Finder Move Item Here).
        if keyCode == 9, flags == [.command, .option] {
            let folder = targetFolder(in: explorer, selection: explorer.primarySelection ?? explorer.selection.first)
            return moveFileItemsFromPasteboard(into: folder)
        }
        return false
    }

    /// Writes file URLs to the general pasteboard in Finder-compatible format.
    func copyFileItems(_ urls: [URL]) {
        let targets = urls.map(FileNode.canonical).filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !targets.isEmpty else { NSSound.beep(); return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects(targets as [NSURL])
    }

    /// Existing file URLs currently on the general pasteboard (deduplicated, descendants pruned).
    var pasteboardFileURLs: [URL] {
        let raw = (NSPasteboard.general.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL]) ?? []
        var seen: Set<URL> = []
        let candidates = raw.map(FileNode.canonical).filter {
            FileManager.default.fileExists(atPath: $0.path) && seen.insert($0).inserted
        }
        return candidates.filter { url in
            !candidates.contains { other in other != url && DiskChanges.url(url, isAtOrUnder: other) }
        }
    }

    @discardableResult
    func pasteFileItems(into folder: URL) -> Bool {
        let sources = pasteboardFileURLs
        guard !sources.isEmpty else { return false }
        let folder = FileNode.canonical(folder)
        var pasted: [URL] = []
        for source in sources {
            do {
                let destination = try FileOperations.copy(from: source, into: folder)
                recordFileOperation(.copy(source: source, destination: destination))
                let changes = FileOperations.folderRefresh(for: destination)
                syncExplorersAfterMutation(changes, expandingTo: destination, selecting: nil)
                pasted.append(destination)
            } catch {
                presentFileOperationError(error, title: "Couldn’t paste “\(source.lastPathComponent)”.")
            }
        }
        if !pasted.isEmpty {
            selectItemsInExplorers(pasted)
            refreshGit()
        }
        return true
    }

    @discardableResult
    func moveFileItemsFromPasteboard(into folder: URL) -> Bool {
        let sources = pasteboardFileURLs.filter { url in
            url != folders.main && !folders.references.contains(url)
        }
        guard !sources.isEmpty else { return false }
        let folder = FileNode.canonical(folder)
        var moved: [URL] = []
        for source in sources {
            do {
                let destination = try FileOperations.move(from: source, into: folder)
                guard destination != source else { continue }
                recordFileOperation(.move(from: source, to: destination))
                let changes = FileOperations.renameChanges(from: source, to: destination)
                applyLocalRename(changes, selecting: nil)
                moved.append(destination)
            } catch {
                presentFileOperationError(error, title: "Couldn’t move “\(source.lastPathComponent)”.")
            }
        }
        if !moved.isEmpty {
            // Clear the moved URLs from the pasteboard (Finder clears after Move Here).
            NSPasteboard.general.clearContents()
            selectItemsInExplorers(moved)
            refreshGit()
        }
        return true
    }

    private func selectItemsInExplorers(_ urls: [URL]) {
        for explorer in openExplorers {
            let matching = urls.filter { DiskChanges.url($0, isAtOrUnder: explorer.root) }
            if !matching.isEmpty {
                for url in matching { expandAncestors(of: url, in: explorer) }
                explorer.selection = Set(matching)
                explorer.primarySelection = matching.last
            }
        }
    }

    func revealInFinder(_ url: URL? = nil) {
        if url == nil {
            let targets = fileOperationTargetURLs.filter(canRevealInFinder)
            if !targets.isEmpty {
                NSWorkspace.shared.activateFileViewerSelecting(targets)
                return
            }
        }
        guard let target = (url.map(FileNode.canonical) ?? fileOperationTargetURL),
              canRevealInFinder(target) else {
            NSSound.beep()
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([target])
    }

    func revealInFinder(_ urls: [URL]) {
        let targets = urls.map(FileNode.canonical).filter(canRevealInFinder)
        guard !targets.isEmpty else {
            NSSound.beep()
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting(targets)
    }

    // MARK: - Window Undo / Redo (coordinates Plan, File Operations, and Sidebar Close)

    /// Menu title for Edit › Undo when a non-text window action would be undone, else nil.
    var windowUndoTitle: String? {
        guard !(window?.firstResponder is NSTextView) else { return nil }
        if shouldUndoPlan {
            return plan.undoTitle
        }
        if shouldUndoFileOperation {
            return fileOperationUndo.undoTitle
        }
        return sidebarUndoTitle
    }

    /// Menu title for Edit › Redo when a plan or file operation would be redone, else nil.
    var windowRedoTitle: String? {
        guard !(window?.firstResponder is NSTextView) else { return nil }
        if shouldRedoPlan {
            return plan.redoTitle
        }
        return fileOperationUndo.redoTitle
    }

    private var shouldUndoPlan: Bool {
        guard plan.store?.canUndo == true else { return false }
        if area.activeEntry.map(SmartEntry.isPlanEntry) == true { return true }
        let fileSeq = fileOperationUndo.canUndo ? fileOperationUndoSequence : -1
        let sideSeq = sidebarClose.last != nil ? sidebarCloseUndoSequence : -1
        return planUndoSequence >= max(fileSeq, sideSeq)
    }

    private var shouldRedoPlan: Bool {
        guard plan.store?.canRedo == true else { return false }
        if area.activeEntry.map(SmartEntry.isPlanEntry) == true { return true }
        guard fileOperationUndo.canRedo else { return true }
        return planUndoSequence >= fileOperationUndoSequence
    }

    private var shouldUndoFileOperation: Bool {
        guard fileOperationUndo.canUndo else { return false }
        guard sidebarClose.last != nil else { return true }
        return fileOperationUndoSequence >= sidebarCloseUndoSequence
    }

    /// Attempts to undo a non-text window action (plan edit, file operation, or sidebar close).
    /// Returns `false` when focus is in text or there is no window-level action to undo.
    @discardableResult
    func performWindowUndo() -> Bool {
        guard !(window?.firstResponder is NSTextView) else { return false }
        if shouldUndoPlan {
            plan.undo()
            return true
        }
        if shouldUndoFileOperation, let record = fileOperationUndo.popUndo() {
            do {
                let (redo, sync) = try FileOperations.applyUndo(record)
                fileOperationUndo.pushRedo(redo)
                applyUndoRedoSync(sync)
                refreshGit()
            } catch {
                fileOperationUndo.pushUndo(record)
                presentFileOperationError(error, title: "Couldn’t undo “\(record.undoTitle)”.")
            }
            return true
        }
        if undoesSidebarClose {
            undoSidebarClose()
            return true
        }
        return false
    }

    /// Attempts to redo a non-text plan edit or file operation. Returns `false` when focus is in text or stack is empty.
    @discardableResult
    func performWindowRedo() -> Bool {
        guard !(window?.firstResponder is NSTextView) else { return false }
        if shouldRedoPlan {
            plan.redo()
            return true
        }
        guard let record = fileOperationUndo.popRedo() else { return false }
        do {
            let (undo, sync) = try FileOperations.applyRedo(record)
            fileOperationUndo.pushUndo(undo)
            noteFileOperationUndoSequence()
            applyUndoRedoSync(sync)
            refreshGit()
        } catch {
            fileOperationUndo.pushRedo(record)
            presentFileOperationError(error, title: "Couldn’t redo “\(record.redoTitle)”.")
        }
        return true
    }

    // MARK: - Internal helpers

    private var isAnyExplorerVisible: Bool {
        let openIDs = area.layout.leaves.map(\.entry) + area.popups.map(\.entry)
        return openIDs.contains { $0.hasPrefix("folder:") }
    }

    private func shouldRestoreEditorFocus(for target: URL) -> Bool {
        if let responder = window?.firstResponder as? NSTextView,
           let buffer = openBuffers.first(where: { $0.textView === responder }),
           !buffer.isUntitled,
           DiskChanges.url(buffer.url, isAtOrUnder: target) {
            return true
        }
        if let buffer = activeEditorBuffer, !buffer.isUntitled, DiskChanges.url(buffer.url, isAtOrUnder: target) {
            return true
        }
        return false
    }

    private func restoreFocusToRenamedEditor(at destination: URL) {
        let canonical = FileNode.canonical(destination)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let targetBuffer = self.openBuffers.first { !$0.isUntitled && $0.url == canonical }
                ?? self.openBuffers.first { !$0.isUntitled && DiskChanges.url($0.url, isAtOrUnder: canonical) }
            if let textView = targetBuffer?.textView {
                self.window?.makeFirstResponder(textView)
            }
        }
    }

    private func applyUndoRedoSync(_ sync: FileOperationSync) {
        if let removed = sync.removedURL {
            removeItemsAtOrUnder(removed)
        }
        if !sync.changes.renames.isEmpty {
            applyLocalRename(sync.changes, selecting: sync.focusURL)
        } else {
            syncExplorersAfterMutation(sync.changes, expandingTo: sync.focusURL,
                                       selecting: sync.focusURL, clearingUnder: sync.removedURL)
        }
        if let openURL = sync.openURL, FileManager.default.fileExists(atPath: openURL.path) {
            openFile(openURL, relativeTo: containingFolder(of: openURL))
        }
    }

    func syncExplorersAfterMutation(_ changes: DiskChanges, expandingTo expandTarget: URL?,
                                            selecting selectTarget: URL?, clearingUnder cleared: URL? = nil) {
        for explorer in openExplorers {
            if let expandTarget, DiskChanges.url(expandTarget, isAtOrUnder: explorer.root) {
                expandAncestors(of: expandTarget, in: explorer)
            }
            explorer.outline.refresh(changes)
            if let selectTarget, DiskChanges.url(selectTarget, isAtOrUnder: explorer.root),
               explorer.outline.rows.contains(where: { $0.id == selectTarget }) {
                explorer.selectSingle(selectTarget)
            } else if let cleared {
                let remaining = explorer.selection.filter { !DiskChanges.url($0, isAtOrUnder: cleared) }
                if remaining.count != explorer.selection.count {
                    explorer.selection = remaining
                    if let primary = explorer.primarySelection, !remaining.contains(primary) {
                        explorer.primarySelection = remaining.first
                    }
                }
                if DiskChanges.url(explorer.browsedFolder, isAtOrUnder: cleared) {
                    explorer.browsedFolder = explorer.root
                }
            }
        }
    }

    private func expandAncestors(of url: URL, in explorer: FileExplorerModel) {
        var ancestors: [URL] = []
        var cursor = FileNode.canonical(url.deletingLastPathComponent())
        while cursor != explorer.root && DiskChanges.url(cursor, isAtOrUnder: explorer.root) {
            ancestors.append(cursor)
            let next = FileNode.canonical(cursor.deletingLastPathComponent())
            if next == cursor { break }
            cursor = next
        }
        for folder in ancestors.reversed() {
            explorer.outline.expand(folder)
        }
    }

    private func displayLocation(of folder: URL) -> String {
        let folder = FileNode.canonical(folder)
        if let root = containingFolder(of: folder) {
            let relative = String(folder.path.dropFirst(root.path.count + 1))
            return "\(root == mainFolder ? projectName ?? root.lastPathComponent : root.lastPathComponent)/\(relative)"
        }
        return folder.lastPathComponent
    }

    func presentNameSheet(title: String, information: String, placeholder: String,
                          initialValue: String, selectionRange: NSRange?, confirmTitle: String,
                          onConfirm: @escaping @MainActor (String) -> Void) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = information
        let field = StemSelectingTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.placeholderString = placeholder
        field.stringValue = initialValue
        field.initialSelection = selectionRange
        alert.accessoryView = field
        alert.addButton(withTitle: confirmTitle)
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        alert.window.initialFirstResponder = field
        let handle: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .alertFirstButtonReturn else { return }
            MainActor.assumeIsolated {
                onConfirm(field.stringValue)
            }
        }
        if let window {
            alert.beginSheetModal(for: window, completionHandler: handle)
        } else {
            handle(alert.runModal())
        }
    }

    private func presentFileOperationError(_ error: Error, title: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "OK")
        if let window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }
}

/// Text field that selects a specified range (e.g. filename stem without extension) the first
/// time it becomes first responder inside an `NSAlert` sheet.
private final class StemSelectingTextField: NSTextField {
    var initialSelection: NSRange?

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became, let range = initialSelection {
            initialSelection = nil
            currentEditor()?.selectedRange = range
        }
        return became
    }
}
