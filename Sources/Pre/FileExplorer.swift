import AppKit
import EditorCore
import PreWorkspaceUI
import SwiftUI

extension FileExplorerModel {
    func hasKeyFocus(in window: WorkspaceWindowModel) -> Bool {
        guard let key = window.keyResponderFrame, !listFrame.isEmpty else { return false }
        return listFrame.contains(CGPoint(x: key.midX, y: key.midY))
    }
}

/// The shared explorer with the Mac's clicks, multi-selection, drags, keys and menus.
struct FileExplorer: View {
    @ObservedObject var model: FileExplorerModel
    @ObservedObject var window: WorkspaceWindowModel
    @Environment(\.controlActiveState) private var controlActiveState

    var body: some View {
        FileExplorerView(model: model, hasKeyFocus: controlActiveState == .key && model.hasKeyFocus(in: window),
                         badge: badge) { label, node, siblings in
            label.fileEntryDrag(
                node,
                root: model.root,
                leadingExclusion: node.isDirectory ? label.disclosureWidth : 0,
                draggedURLs: { model.draggedURLs(from: node) },
                open: {
                    if model.selection.count > 1, model.selection.contains(node.url),
                       NSEvent.modifierFlags.intersection([.command, .shift]).isEmpty {
                        model.selectSingle(node.url)
                    }
                },
                doubleClick: { activate(node) },
                press: { event in
                    let flags = event.modifierFlags.intersection([.command, .shift])
                    if flags.contains(.command) {
                        model.toggleSelection(node, among: siblings)
                    } else if flags.contains(.shift) {
                        model.extendSelection(to: node, among: siblings)
                    } else if !model.selection.contains(node.url) {
                        model.selectSingle(node.url)
                    }
                }
            )
        } canvas: { _ in
            EmptyView()
        } list: { list, folder in
            list
                // Double-click or Return: a file opens, a folder expands in Tree and opens from Columns.
                // Right-click: file operations on the clicked or selected rows, or the folder.
                .contextMenu(forSelectionType: URL.self) { urls in
                    actions(urls, folder: folder)
                } primaryAction: { urls in
                    let nodes = urls.compactMap { model.outline.node(for: $0) }
                    if nodes.count == 1, let only = nodes.first {
                        activate(only)
                    } else {
                        openItems(model.selectedURLs.compactMap { url in nodes.first { $0.url == url } })
                    }
                }
                // Just type: typed text goes to the input box, not the list's type-to-select.
                .forwardReadOnlyTyping()
        }
        .onKeyPress(.rightArrow) { model.moveRight() ? .handled : .ignored }
        .onKeyPress(.leftArrow) { model.moveLeft() ? .handled : .ignored }
        .background { WindowFrameReader { model.listFrame = $0 } }
        // Escape closes the popup this may be in, or gives the keys back to the window.
        .onExitCommand { window.escape() }
    }

    private func badge(_ node: FileNode) -> SmartEntry.Badge? {
        if !node.isDirectory, window.unsavedEntries.contains(SmartEntry.file(node.url, relativeTo: nil).id) { return .unsaved }
        guard window.fixture == nil, model.root == window.mainFolder else { return nil }
        return window.git?.badge(for: node.url).map(SmartEntry.Badge.git)
    }

    private func activate(_ node: FileNode) {
        let optionHeld = NSApp.currentEvent?.modifierFlags.contains(.option) == true
        let alternatePopup: Bool? = optionHeld ? (window.area.popup == nil) : nil
        if !node.isDirectory {
            model.selectSingle(node.url)
            window.openFile(node.url, relativeTo: model.root, asPopup: alternatePopup)
        } else if model.mode == .tree, !optionHeld {
            model.update { $0.toggle(node.url) }
        } else {
            window.openFolder(node.url, asPopup: alternatePopup)
        }
    }

    private func openItems(_ nodes: [FileNode]) {
        window.openAll(nodes.map(\.url))
    }

    @ViewBuilder private func actions(_ urls: Set<URL>, folder: URL) -> some View {
        let resolvedNodes = urls.compactMap { model.outline.node(for: $0) }
        let pasteCount = window.pasteboardFileURLs.count
        if resolvedNodes.count > 1 {
            let ordered = resolvedNodes.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            let targetURLs = ordered.map(\.url)
            Button("Open \(ordered.count) Items") {
                openItems(ordered)
            }
            Button("Open \(ordered.count) Items in Background") {
                window.openInBackground(targetURLs)
            }
            Divider()
            Button("Copy \(ordered.count) Items") {
                window.copyFileItems(targetURLs)
            }
            Button(EditorCommand.duplicateFile.descriptor.title) {
                window.duplicateItems(targetURLs)
            }
            Button(EditorCommand.moveToTrash.descriptor.title, role: .destructive) {
                window.requestMoveToTrash(targetURLs)
            }
            Divider()
            Button(EditorCommand.revealInFinder.descriptor.title) {
                window.revealInFinder(targetURLs)
            }
        } else if let node = resolvedNodes.first {
            let targetFolder = node.isDirectory
                ? node.url
                : FileNode.canonical(node.url.deletingLastPathComponent())
            if node.isDirectory {
                // A click browses into a folder; Open makes it a sidebar entry.
                Button("Open") { window.openFolder(node.url) }
                Button("Open in Background") { window.openInBackground([node.url]) }
                if window.area.popup != nil || window.opensAsPopup(window.folderEntry(node.url)) {
                    Button("Open in Pane") { window.openFolder(node.url, inPane: true) }
                } else {
                    Button("Open as Popup") {
                        let entry = window.folderEntry(node.url)
                        window.sidebarClose.unhide(entry.id)
                        if entry.kind == .folder { window.recordRecent(entry) }
                        window.presentPointerPopup(entry, nil)
                    }
                }
                if window.canPinFolderToEmptyPane(node.url) {
                    Button(window.isFolderPinnedToEmptyPane(node.url) ? "Unpin from Empty Pane" : "Pin to Empty Pane") {
                        window.toggleEmptyPanePinnedFolder(node.url)
                    }
                }
            } else {
                Button("Open") { window.openFile(node.url, relativeTo: model.root) }
                Button("Open in Background") { window.openInBackground([node.url]) }
                if window.area.popup != nil || window.opensAsPopup(SmartEntry.file(node.url, relativeTo: model.root)) {
                    Button("Open in Pane") { window.openFile(node.url, relativeTo: model.root, inPane: true) }
                } else {
                    Button("Open as Popup") {
                        let entry = SmartEntry.file(node.url, relativeTo: model.root)
                        window.sidebarClose.unhide(entry.id)
                        window.recordRecent(entry)
                        window.presentPointerPopup(entry, nil)
                    }
                }
                if let root = window.git?.root, let path = FileNode.relativePath(of: node.url, from: root) {
                    Button("View File History") { window.showCommitHistory(filePath: path) }
                }
                if FilePreviewCatalog.builtIn.canPreviewTextFile(node.url) {
                    Button("Preview as Popup") {
                        let entry = SmartEntry.file(node.url, relativeTo: model.root)
                        window.sidebarClose.unhide(entry.id)
                        window.recordRecent(entry)
                        window.presentPointerPopup(entry, .preview)
                    }
                }
            }
            Divider()
            Button(EditorCommand.newFile.descriptor.title) {
                window.promptNewFile(in: targetFolder)
            }
            Button(EditorCommand.newFolder.descriptor.title) {
                window.promptNewFolder(in: targetFolder)
            }
            Divider()
            Button("Copy") {
                window.copyFileItems([node.url])
            }
            if pasteCount > 0 {
                Button(pasteCount == 1 ? "Paste Item" : "Paste \(pasteCount) Items") {
                    window.pasteFileItems(into: targetFolder)
                }
                Button(pasteCount == 1 ? "Move Item Here" : "Move \(pasteCount) Items Here") {
                    window.moveFileItemsFromPasteboard(into: targetFolder)
                }
            }
            Divider()
            Button(EditorCommand.renameFile.descriptor.title) {
                window.promptRename(node.url)
            }
            Button(EditorCommand.duplicateFile.descriptor.title) {
                window.duplicateItem(node.url)
            }
            Button(EditorCommand.moveToTrash.descriptor.title, role: .destructive) {
                window.requestMoveToTrash(node.url)
            }
            Divider()
            if !node.isDirectory, targetFolder != model.root {
                Button(EditorCommand.openContainingFolder.descriptor.title) {
                    window.openContainingFolder(node.url)
                }
            }
            Button(EditorCommand.revealInFinder.descriptor.title) {
                window.revealInFinder(node.url)
            }
            if !node.isDirectory, let gitHubURL = window.gitHubFileURL(node.url) {
                Button("Open on GitHub") { window.openOnGitHub(gitHubURL) }
            }
        } else {
            Button(EditorCommand.newFile.descriptor.title) {
                window.promptNewFile(in: folder)
            }
            Button(EditorCommand.newFolder.descriptor.title) {
                window.promptNewFolder(in: folder)
            }
            if pasteCount > 0 {
                Divider()
                Button(pasteCount == 1 ? "Paste Item" : "Paste \(pasteCount) Items") {
                    window.pasteFileItems(into: folder)
                }
                Button(pasteCount == 1 ? "Move Item Here" : "Move \(pasteCount) Items Here") {
                    window.moveFileItemsFromPasteboard(into: folder)
                }
            }
            Divider()
            if window.canPinFolderToEmptyPane(folder) {
                Button(window.isFolderPinnedToEmptyPane(folder) ? "Unpin from Empty Pane" : "Pin to Empty Pane") {
                    window.toggleEmptyPanePinnedFolder(folder)
                }
            }
            Button(EditorCommand.revealInFinder.descriptor.title) {
                window.revealInFinder(folder)
            }
        }
    }
}

private extension View {
    /// Dragging a file or folder onto the main area opens it there, split on the edge it's
    /// dropped on, like dragging a sidebar entry. A folder opens as a Folder entry. The drag starts in AppKit (`EntryDragPointer`) with only
    /// Pre's entry type: SwiftUI's `onDrag` adds file-promise types, and the editor's text view
    /// then takes the drag instead of the main area's drop zones.
    func fileEntryDrag(_ node: FileNode, root: URL,
                       leadingExclusion: CGFloat = 0,
                       draggedURLs: @escaping () -> [URL],
                       open: @escaping () -> Void,
                       doubleClick: @escaping () -> Void,
                       press: @escaping (NSEvent) -> Void) -> some View {
        overlay {
            EntryDragPointer(entry: node.isDirectory ? .folder(node.url, relativeTo: root)
                                                     : .file(node.url, relativeTo: root),
                             leadingExclusion: leadingExclusion,
                             handlesModifiers: true,
                             open: open,
                             doubleClick: doubleClick,
                             pressWithEvent: press,
                             draggedURLs: draggedURLs)
        }
    }
}

/// Reports this view's frame in window coordinates (top-left origin), even when hosted inside a
/// nested `NSHostingView` where SwiftUI's `.global` space is local to that host.
private struct WindowFrameReader: NSViewRepresentable {
    let onFrame: (CGRect) -> Void

    func makeNSView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.onFrame = onFrame
        return view
    }

    func updateNSView(_ view: ReaderView, context: Context) {
        view.onFrame = onFrame
        view.reportFrame()
    }

    final class ReaderView: NSView {
        var onFrame: ((CGRect) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            reportFrame()
        }

        override func layout() {
            super.layout()
            reportFrame()
        }

        func reportFrame() {
            guard let content = window?.contentView else { return }
            var rect = convert(bounds, to: content)
            if !content.isFlipped { rect.origin.y = content.bounds.height - rect.maxY }
            onFrame?(rect)
        }
    }
}
