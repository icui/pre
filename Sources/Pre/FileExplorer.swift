import AppKit
import Combine
import EditorCore
import PreWorkspaceUI
import SwiftUI
import UniformTypeIdentifiers

/// The workspace file explorer that `Projects` opens. Kept by the window, so expanded folders
/// and the selection survive switching to another entry and back.
@MainActor
final class FileExplorerModel: ObservableObject {
    enum Mode: String, CaseIterable {
        case columns = "Columns", icons = "Icons", list = "List", outline = "Outline"
    }

    @Published var mode = Mode.columns
    @Published var showsPreview = true
    @Published var outline: FileOutline
    /// Selected item URLs (supports multi-selection via ⌘-click and ⇧-click).
    @Published var selection: Set<URL> = []
    /// Most recently selected item, used as the anchor for ⇧-click ranges and navigation.
    @Published var primarySelection: URL?
    /// Current folder displayed in List and Icons modes (Finder-style navigation).
    @Published var browsedFolder: URL

    /// Window-coordinate frame (top-left origin) of the explorer's list, used to tell whether
    /// it holds keyboard focus.
    var listFrame: CGRect = .zero

    var root: URL { outline.root }

    /// The sole selected URL when exactly one item is selected.
    var singleSelection: URL? {
        selection.count == 1 ? selection.first : nil
    }

    /// Selected URLs in stable visible order.
    var selectedURLs: [URL] {
        guard !selection.isEmpty else { return [] }
        if selection.count == 1, let only = selection.first { return [only] }
        var ordered: [URL] = []
        var seen: Set<URL> = []
        if mode == .outline {
            for row in outline.rows where selection.contains(row.node.url) {
                ordered.append(row.node.url)
                seen.insert(row.node.url)
            }
        } else {
            let folder = activeColumnFolder
            for node in outline.children[folder] ?? [] where selection.contains(node.url) {
                ordered.append(node.url)
                seen.insert(node.url)
            }
        }
        let remaining = selection.subtracting(seen).sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        ordered.append(contentsOf: remaining)
        return ordered
    }

    /// What dragging `node` carries: the whole selection in visible order when it's part of a
    /// multi-selection, otherwise just `node`.
    func draggedURLs(from node: FileNode) -> [URL] {
        selection.count > 1 && selection.contains(node.url) ? selectedURLs : [node.url]
    }

    /// In Columns view, show the preview column for files or multi-selection (a single folder
    /// already displays its children in the next column, matching Finder).
    var showsColumnPreview: Bool {
        guard showsPreview, !selection.isEmpty else { return false }
        if selection.count > 1 { return true }
        guard let only = selection.first else { return false }
        if let node = node(for: only) { return !node.isDirectory }
        var isDir: ObjCBool = false
        return !(FileManager.default.fileExists(atPath: only.path, isDirectory: &isDir) && isDir.boolValue)
    }

    /// Folder currently active for Columns, List, or Icons operations.
    var activeColumnFolder: URL {
        switch mode {
        case .list, .icons:
            return browsedFolder
        case .columns:
            return columnFolders.last ?? root
        case .outline:
            return root
        }
    }

    /// Column path from `root` to the deepest browsed folder in Columns view.
    var columnFolders: [URL] {
        var result = [root]
        guard let anchor = primarySelection ?? selection.first else { return result }
        var item = anchor
        var path: [URL] = []
        let singleDirectory = selection.count == 1
        while item != root {
            let parent = FileNode.canonical(item.deletingLastPathComponent())
            guard parent != item,
                  let node = outline.children[parent]?.first(where: { $0.url == item }) else { break }
            if node.isDirectory, (item != anchor || singleDirectory) {
                path.append(item)
            }
            item = parent
        }
        if item == root { result.append(contentsOf: path.reversed()) }
        return result
    }

    init(workspace: LocalWorkspace) {
        let id = workspace.id
        let outline = FileOutline(root: workspace.root) { try workspace.children(of: $0, in: id) }
        self.outline = outline
        self.browsedFolder = outline.root
    }

    func selectSingle(_ url: URL?) {
        let canonical = url.map(FileNode.canonical)
        selection = canonical.map { [$0] } ?? []
        primarySelection = canonical
    }

    func selectSingle(_ node: FileNode) {
        if mode == .columns, node.isDirectory { outline.expand(node.url) }
        selection = [node.url]
        primarySelection = node.url
    }

    func toggleSelection(_ node: FileNode, in siblingNodes: [FileNode]? = nil, replaceOtherFolders: Bool = false) {
        if replaceOtherFolders, let siblingNodes {
            let siblingURLs = Set(siblingNodes.map(\.url))
            selection.formIntersection(siblingURLs)
            if let primary = primarySelection, !selection.contains(primary) {
                primarySelection = selection.first
            }
        }
        if selection.contains(node.url) {
            selection.remove(node.url)
            if primarySelection == node.url {
                primarySelection = selection.first
            }
        } else {
            selection.insert(node.url)
            primarySelection = node.url
        }
    }

    func extendSelection(to node: FileNode, in orderedNodes: [FileNode]) {
        guard let anchor = primarySelection,
              let startIndex = orderedNodes.firstIndex(where: { $0.url == anchor }),
              let endIndex = orderedNodes.firstIndex(where: { $0.url == node.url }) else {
            selectSingle(node)
            return
        }
        let lower = min(startIndex, endIndex)
        let upper = max(startIndex, endIndex)
        selection = Set(orderedNodes[lower...upper].map(\.url))
    }

    func navigateInto(_ folder: URL) {
        let canonical = FileNode.canonical(folder)
        outline.expand(canonical)
        browsedFolder = canonical
        selection = []
        primarySelection = nil
    }

    @discardableResult
    func navigateToEnclosingFolder() -> Bool {
        switch mode {
        case .list, .icons:
            guard browsedFolder != root else { return false }
            let previous = browsedFolder
            let parent = FileNode.canonical(browsedFolder.deletingLastPathComponent())
            browsedFolder = DiskChanges.url(parent, isAtOrUnder: root) ? parent : root
            outline.expand(browsedFolder)
            selectSingle(previous)
            return true
        case .columns:
            guard let item = primarySelection ?? selection.first, item != root else { return false }
            let parent = FileNode.canonical(item.deletingLastPathComponent())
            guard parent != root, DiskChanges.url(parent, isAtOrUnder: root) else { return false }
            outline.expand(parent)
            selectSingle(parent)
            return true
        case .outline:
            guard let item = primarySelection ?? selection.first, item != root else { return false }
            let parent = FileNode.canonical(item.deletingLastPathComponent())
            guard parent != root, DiskChanges.url(parent, isAtOrUnder: root) else { return false }
            selectSingle(parent)
            return true
        }
    }

    func selectAllInCurrentView() {
        switch mode {
        case .outline:
            let all = outline.rows.map(\.node.url)
            selection = Set(all)
            primarySelection = all.first
        case .list, .icons:
            let all = (outline.children[browsedFolder] ?? []).map(\.url)
            selection = Set(all)
            primarySelection = all.first
        case .columns:
            let folder: URL = if let anchor = primarySelection ?? selection.first, anchor != root {
                FileNode.canonical(anchor.deletingLastPathComponent())
            } else {
                columnFolders.last ?? root
            }
            let all = (outline.children[folder] ?? []).map(\.url)
            selection = Set(all)
            primarySelection = all.first
        }
    }

    /// A path-menu reveal highlights the direct child without browsing into it.
    func reveal(_ node: FileNode) {
        let canonical = FileNode.canonical(node.url)
        let parent = FileNode.canonical(canonical.deletingLastPathComponent())
        if mode == .columns, node.isDirectory { outline.expand(canonical) }
        if DiskChanges.url(parent, isAtOrUnder: root) {
            outline.expand(parent)
            browsedFolder = parent
        } else {
            browsedFolder = root
        }
        selectSingle(canonical)
    }

    func node(for url: URL) -> FileNode? {
        let canonical = FileNode.canonical(url)
        let parent = FileNode.canonical(canonical.deletingLastPathComponent())
        if let found = outline.children[parent]?.first(where: { $0.url == canonical }) {
            return found
        }
        return outline.rows.first(where: { $0.node.url == canonical })?.node
    }

    func hasKeyFocus(in window: WorkspaceWindowModel) -> Bool {
        guard let key = window.keyResponderFrame, !listFrame.isEmpty else { return false }
        return listFrame.contains(CGPoint(x: key.midX, y: key.midY))
    }
}

/// Each presentation shares the workspace outline, selection, and file operations.
struct FileExplorer: View {
    @ObservedObject var model: FileExplorerModel
    @ObservedObject var window: WorkspaceWindowModel
    @Environment(\.controlActiveState) private var controlActiveState

    private var listHasKeyFocus: Bool {
        controlActiveState == .key && model.hasKeyFocus(in: window)
    }

    var body: some View {
        VStack(spacing: 0) {
            if model.mode == .icons || model.mode == .list {
                HStack {
                    Button {
                        model.navigateToEnclosingFolder()
                    } label: { Image(systemName: "chevron.up") }
                    .disabled(model.browsedFolder == model.root)
                    .accessibilityLabel("Enclosing folder")
                    Text(model.browsedFolder.lastPathComponent).lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, 8).padding(.vertical, 4)
                Divider()
            }
            Group {
                switch model.mode {
                case .outline:
                    explorerWithOptionalPreview { outlineList }
                case .icons:
                    explorerWithOptionalPreview { icons }
                case .list:
                    explorerWithOptionalPreview { folderList(model.browsedFolder, inColumns: false) }
                case .columns:
                    let folders = model.columnFolders
                    ScrollViewReader { reader in
                        ScrollView(.horizontal) {
                            HStack(spacing: 0) {
                                ForEach(folders, id: \.self) { folder in
                                    folderList(folder, inColumns: true).frame(width: 210).id(folder)
                                    Divider()
                                }
                                if model.showsColumnPreview {
                                    FileExplorerPreviewPane(explorer: model, window: window)
                                        .frame(width: 290)
                                        .id("preview-column")
                                    Divider()
                                }
                            }
                        }
                        .onChange(of: folders.last ?? model.root, initial: true) { _, folder in
                            reader.scrollTo(folder, anchor: .trailing)
                        }
                        .onChange(of: model.selection) { _, _ in
                            if model.showsColumnPreview {
                                reader.scrollTo("preview-column", anchor: .trailing)
                            }
                        }
                        .onChange(of: model.showsPreview) { _, _ in
                            if model.showsColumnPreview {
                                reader.scrollTo("preview-column", anchor: .trailing)
                            }
                        }
                    }
                    .onKeyPress(.rightArrow) { moveColumnRight() }
                    .onKeyPress(.leftArrow) { moveColumnLeft() }
                }
            }
            .background { WindowFrameReader { model.listFrame = $0 } }
        }
        .onChange(of: model.mode) { _, mode in
            switch mode {
            case .list, .icons:
                if let selected = model.primarySelection ?? model.selection.first, selected != model.root {
                    let parent = FileNode.canonical(selected.deletingLastPathComponent())
                    if DiskChanges.url(parent, isAtOrUnder: model.root) {
                        model.browsedFolder = parent
                    }
                }
                model.outline.expand(model.browsedFolder)
            case .columns:
                if let only = model.singleSelection, let node = model.node(for: only), node.isDirectory {
                    model.outline.expand(only)
                }
            case .outline:
                break
            }
        }
        .onExitCommand { window.escape() }
    }

    private func badge(_ node: FileNode) -> String? {
        guard window.fixture == nil, model.root == window.mainFolder else { return nil }
        return window.git?.badge(for: node.url)
    }

    private func folderList(_ folder: URL, inColumns: Bool) -> some View {
        let nodes = model.outline.children[folder] ?? []
        let nodeURLs = Set(nodes.map(\.url))
        let columnFolders = inColumns ? model.columnFolders : []
        let selection = Binding<Set<URL>>(get: {
            var active = model.selection.intersection(nodeURLs)
            if inColumns, let index = columnFolders.firstIndex(of: folder), index + 1 < columnFolders.count {
                active.insert(columnFolders[index + 1])
            }
            return active
        }, set: { urls in
            if urls.isEmpty {
                if !model.selection.intersection(nodeURLs).isEmpty {
                    model.selection.subtract(nodeURLs)
                    if let primary = model.primarySelection, !model.selection.contains(primary) {
                        model.primarySelection = model.selection.first
                    }
                }
            } else {
                let previous = model.selection
                model.selection = urls
                let added = urls.subtracting(previous)
                if let newest = added.first ?? urls.first {
                    model.primarySelection = newest
                    if inColumns, urls.count == 1,
                       let node = nodes.first(where: { $0.url == newest }), node.isDirectory {
                        model.outline.expand(node.url)
                    }
                }
            }
        })
        return List(nodes, selection: selection) { node in
            HStack {
                Label {
                    Text(node.name)
                } icon: {
                    FileTypeIconView(fileName: node.name, isDirectory: node.isDirectory, size: 14)
                }
                .lineLimit(1)
                Spacer()
                if let code = badge(node) { GitStatusLabel(code: code, emphasized: false) }
                if node.isDirectory { Image(systemName: "chevron.right").foregroundStyle(.paneSecondary) }
            }
            .tag(node.url)
            .fileEntryDrag(
                node,
                root: model.root,
                handlesModifiers: true,
                draggedURLs: { model.draggedURLs(from: node) },
                open: {
                    if model.selection.count > 1,
                       model.selection.contains(node.url),
                       NSEvent.modifierFlags.intersection([.command, .shift]).isEmpty {
                        model.selectSingle(node)
                    }
                },
                doubleClick: { activate(node, inColumns: inColumns) },
                pressWithEvent: { event in
                    let flags = event.modifierFlags.intersection([.command, .shift])
                    if flags.contains(.command) {
                        model.toggleSelection(node, in: nodes, replaceOtherFolders: inColumns)
                    } else if flags.contains(.shift) {
                        model.extendSelection(to: node, in: nodes)
                    } else if !model.selection.contains(node.url) {
                        model.selectSingle(node)
                    } else if inColumns, model.selection.count == 1, node.isDirectory {
                        model.outline.expand(node.url)
                    }
                }
            )
        }
        .scrollContentBackground(.hidden)
        .contextMenu(forSelectionType: URL.self) { urls in
            actions(urls, folder: folder)
        } primaryAction: { urls in
            let targets = nodes.filter { urls.contains($0.url) }
            if targets.count == 1, let only = targets.first {
                activate(only, inColumns: inColumns)
            } else {
                openItems(targets)
            }
        }
        .overlay { folderStatus(folder) }
        // Just type: typed text goes to the input box, not the list's type-to-select.
        .forwardReadOnlyTyping()
        .accessibilityLabel("Files in \(folder.lastPathComponent)")
    }

    @ViewBuilder private func folderStatus(_ folder: URL) -> some View {
        if let failure = model.outline.failures[folder] {
            Text(failure).foregroundStyle(.paneSecondary)
        } else if model.outline.children[folder]?.isEmpty == true {
            Text("Empty Folder").foregroundStyle(.paneSecondary)
        }
    }

    private func activate(_ node: FileNode, inColumns: Bool) {
        let optionHeld = NSApp.currentEvent?.modifierFlags.contains(.option) == true
        let alternatePopup: Bool? = optionHeld ? (window.area.popup == nil) : nil
        if node.isDirectory {
            switch model.mode {
            case .list, .icons:
                if optionHeld {
                    window.openFolder(node.url, asPopup: alternatePopup)
                } else {
                    model.navigateInto(node.url)
                }
            case .columns:
                window.openFolder(node.url, asPopup: alternatePopup)
            case .outline:
                if optionHeld {
                    window.openFolder(node.url, asPopup: alternatePopup)
                } else {
                    model.outline.toggle(node.url)
                }
            }
        } else {
            model.selectSingle(node)
            window.openFile(node.url, relativeTo: model.root, asPopup: alternatePopup)
        }
    }

    private func openItems(_ nodes: [FileNode]) {
        window.openAll(nodes.map(\.url))
    }

    private var icons: some View {
        let nodes = model.outline.children[model.browsedFolder] ?? []
        return ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 90))], alignment: .leading) {
                ForEach(nodes) { node in
                    let isSelected = model.selection.contains(node.url)
                    VStack {
                        FileTypeIconView(fileName: node.name, isDirectory: node.isDirectory,
                                         isFilled: node.isDirectory, size: 28)
                        Text(node.name).lineLimit(2).truncationMode(.middle)
                        if let code = badge(node) { GitStatusLabel(code: code, emphasized: false) }
                    }
                    .frame(maxWidth: .infinity, minHeight: 76)
                    .contentShape(Rectangle())
                    .background(isSelected ? Color.accentColor.opacity(0.2) : .clear,
                                in: RoundedRectangle(cornerRadius: 6))
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .fileEntryDrag(
                        node,
                        root: model.root,
                        handlesModifiers: true,
                        draggedURLs: { model.draggedURLs(from: node) },
                        open: {
                            if model.selection.count > 1,
                               model.selection.contains(node.url),
                               NSEvent.modifierFlags.intersection([.command, .shift]).isEmpty {
                                model.selectSingle(node)
                            }
                        },
                        doubleClick: { activate(node, inColumns: false) },
                        pressWithEvent: { event in
                            let flags = event.modifierFlags.intersection([.command, .shift])
                            if flags.contains(.command) {
                                model.toggleSelection(node)
                            } else if flags.contains(.shift) {
                                model.extendSelection(to: node, in: nodes)
                            } else if !model.selection.contains(node.url) {
                                model.selectSingle(node)
                            }
                        }
                    )
                    .contextMenu {
                        let urls: Set<URL> = isSelected && model.selection.count > 1
                            ? model.selection
                            : [node.url]
                        actions(urls, folder: model.browsedFolder)
                    }
                }
            }.padding(8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay { folderStatus(model.browsedFolder) }
        .contextMenu { actions([], folder: model.browsedFolder) }
    }

    private var outlineList: some View {
        let isFocused = listHasKeyFocus
        let selection = Binding<Set<URL>>(get: {
            model.selection
        }, set: { urls in
            let previous = model.selection
            model.selection = urls
            let added = urls.subtracting(previous)
            if let newest = added.first {
                model.primarySelection = newest
            } else if let primary = model.primarySelection, !urls.contains(primary) {
                model.primarySelection = urls.first
            }
        })
        return List(selection: selection) {
            ForEach(model.outline.rows) { row in
                FileExplorerRow(
                    row: row,
                    gitStatus: badge(row.node),
                    isSelected: model.selection.contains(row.node.url),
                    isListFocused: isFocused
                ) {
                    model.outline.toggle(row.node.url)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .tag(row.node.url)
                .fileEntryDrag(
                    row.node,
                    root: model.root,
                    leadingExclusion: row.node.isDirectory ? CGFloat(row.depth) * 16 + 20 : 0,
                    handlesModifiers: true,
                    draggedURLs: { model.draggedURLs(from: row.node) },
                    open: {
                        if model.selection.count > 1,
                           model.selection.contains(row.node.url),
                           NSEvent.modifierFlags.intersection([.command, .shift]).isEmpty {
                            model.selectSingle(row.node)
                        }
                    },
                    doubleClick: {
                        activate(row.node, inColumns: false)
                    },
                    pressWithEvent: { event in
                        let flags = event.modifierFlags.intersection([.command, .shift])
                        if flags.contains(.command) {
                            model.toggleSelection(row.node)
                        } else if flags.contains(.shift) {
                            model.extendSelection(to: row.node, in: model.outline.rows.map(\.node))
                        } else if !model.selection.contains(row.node.url) {
                            model.selectSingle(row.node)
                        }
                    }
                )
                .listRowSeparator(.hidden)
            }
        }
        .scrollContentBackground(.hidden)
        // Double-click: a folder expands/collapses, a file opens in the main area.
        // Right-click: file operations on the clicked/selected rows or empty explorer area.
        .contextMenu(forSelectionType: URL.self) { urls in
            actions(urls, folder: model.root)
        } primaryAction: { urls in
            let rows = model.outline.rows.filter { urls.contains($0.id) }
            if rows.count == 1, let only = rows.first {
                activate(only.node, inColumns: false)
            } else {
                openItems(rows.map(\.node))
            }
        }
        .onKeyPress(.rightArrow) { moveOutlineSelection { $0.moveRight(from: $1) } }
        .onKeyPress(.leftArrow) { moveOutlineSelection { $0.moveLeft(from: $1) } }
        .forwardReadOnlyTyping()
        // Escape closes the popup this may be in, or gives the keys back to the window.
        .onExitCommand { window.escape() }
        .overlay {
            if let failure = model.outline.failures[model.root] {
                ContentUnavailableView("Can't Read Folder", systemImage: "exclamationmark.triangle",
                                       description: Text(failure))
            } else if model.outline.rows.isEmpty {
                ContentUnavailableView("Empty Folder", systemImage: "folder")
            }
        }
        .accessibilityLabel("Files in \(model.root.lastPathComponent)")
    }

    @ViewBuilder private func actions(_ urls: Set<URL>, folder: URL) -> some View {
        let resolvedNodes = urls.compactMap { model.node(for: $0) }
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

    @ViewBuilder
    private func explorerWithOptionalPreview<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        let primary = content()
        if model.showsPreview {
            GeometryReader { geometry in
                if geometry.size.width >= 480 {
                    let previewWidth = min(320, max(220, geometry.size.width * 0.42))
                    HStack(spacing: 0) {
                        primary
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        Divider()
                        FileExplorerPreviewPane(explorer: model, window: window)
                            .frame(width: previewWidth)
                    }
                } else {
                    primary
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        } else {
            primary
        }
    }

    private func moveOutlineSelection(_ move: (inout FileOutline, URL) -> URL) -> KeyPress.Result {
        guard let selection = model.primarySelection ?? model.selection.first else { return .ignored }
        let next = move(&model.outline, selection)
        model.selectSingle(next)
        return .handled
    }

    private func moveColumnRight() -> KeyPress.Result {
        guard let only = model.singleSelection,
              let node = model.node(for: only),
              node.isDirectory else { return .ignored }
        model.outline.expand(only)
        if let firstChild = model.outline.children[only]?.first {
            model.selectSingle(firstChild)
            return .handled
        }
        return .ignored
    }

    private func moveColumnLeft() -> KeyPress.Result {
        model.navigateToEnclosingFolder() ? .handled : .ignored
    }
}

private extension View {
    /// Dragging a file or folder onto the main area opens it there, split on the edge it's
    /// dropped on, like dragging a sidebar entry. A folder opens as a Folder entry. The drag starts in AppKit (`EntryDragPointer`) with only
    /// Pre's entry type: SwiftUI's `onDrag` adds file-promise types, and the editor's text view
    /// then takes the drag instead of the main area's drop zones.
    func fileEntryDrag(_ node: FileNode, root: URL,
                       leadingExclusion: CGFloat = 0,
                       handlesModifiers: Bool = false,
                       draggedURLs: (() -> [URL])? = nil,
                       open: @escaping () -> Void = {},
                       doubleClick: (() -> Void)? = nil,
                       press: @escaping () -> Void = {},
                       pressWithEvent: ((NSEvent) -> Void)? = nil) -> some View {
        overlay {
            EntryDragPointer(entry: node.isDirectory ? .folder(node.url, relativeTo: root)
                                                     : .file(node.url, relativeTo: root),
                             leadingExclusion: leadingExclusion,
                             handlesModifiers: handlesModifiers,
                             open: open,
                             doubleClick: doubleClick,
                             press: press,
                             pressWithEvent: pressWithEvent,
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

struct FileExplorerRow: View {
    let row: FileOutline.Row
    var gitStatus: String? = nil
    var isSelected = false
    var isListFocused = false
    let toggle: () -> Void
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        let emphasized = isSelected && (prominence == .increased || isListFocused)
        HStack(spacing: 4) {
            if row.node.isDirectory {
                Button(action: toggle) {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.paneSecondary)
                        .rotationEffect(.degrees(row.isExpanded ? 90 : 0))
                        .frame(width: 16, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(row.isExpanded ? "Collapse \(row.node.name)" : "Expand \(row.node.name)")
            } else {
                Color.clear.frame(width: 16, height: 16)
            }
            Label {
                Text(row.node.name)
            } icon: {
                FileTypeIconView(fileName: row.node.name, isDirectory: row.node.isDirectory, size: 14)
            }
            .lineLimit(1)
            .truncationMode(.middle)
            if let gitStatus {
                Spacer(minLength: 4)
                GitStatusLabel(code: gitStatus, emphasized: emphasized)
                    .fixedSize()
                    .accessibilityElement(children: .ignore)
                    .accessibilityAddTraits(.isStaticText)
                    .accessibilityLabel(SmartEntry.Badge.git(gitStatus).accessibilityText)
            }
        }
        .padding(.leading, CGFloat(row.depth) * 16)
    }
}

/// Trailing preview panel shown in `FileExplorer` when preview is toggled on.
private struct FileExplorerPreviewPane: View {
    @ObservedObject var explorer: FileExplorerModel
    @ObservedObject var window: WorkspaceWindowModel

    var body: some View {
        let selected = explorer.selectedURLs
        if selected.count > 1 {
            multiSelectionSummary(selected)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .entryCardBackground))
        } else if let url = selected.first {
            let canonical = FileNode.canonical(url)
            let isDirectory = Self.isDirectory(canonical)
            VStack(spacing: 0) {
                if isDirectory {
                    folderSummary(canonical)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    let entry = SmartEntry.file(canonical, relativeTo: explorer.root)
                    FilePreviewHostView(
                        url: canonical,
                        buffer: window.existingBuffer(for: entry),
                        presentation: .explorer,
                        window: window
                    )
                    .id("explorer-preview:\(canonical.path)")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                Divider()
                metadataFooter(for: canonical, isDirectory: isDirectory)
            }
            .background(Color(nsColor: .entryCardBackground))
        } else {
            ContentUnavailableView {
                Label("No Selection", systemImage: "eye")
            } description: {
                Text("Select a file or folder to preview.")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func multiSelectionSummary(_ urls: [URL]) -> some View {
        let totalSize: Int64 = urls.reduce(0) { sum, url in
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
            guard values?.isDirectory != true, let size = values?.fileSize else { return sum }
            return sum + Int64(size)
        }
        let fileCount = urls.filter { !Self.isDirectory($0) }.count
        return VStack(spacing: 0) {
            VStack(spacing: 10) {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 36))
                    .foregroundStyle(.paneSecondary)
                Text("\(urls.count) items selected")
                    .font(.headline)
                if fileCount > 0 {
                    Text(ByteCountFormatter.string(fromByteCount: totalSize, countStyle: .file))
                        .font(.caption)
                        .foregroundStyle(.paneSecondary)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()
            HStack(spacing: 6) {
                Button("Open All") { window.openAll(urls) }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("Reveal") {
                    window.revealInFinder(urls)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer(minLength: 0)
            }
            .padding(10)
        }
    }

    private func folderSummary(_ folder: URL) -> some View {
        let count = explorer.outline.children[folder]?.count
            ?? (try? FileManager.default.contentsOfDirectory(atPath: folder.path).count)
        return VStack(spacing: 10) {
            FileTypeIconView(fileName: folder.lastPathComponent, isDirectory: true, isFilled: true, size: 48)
            Text(folder.lastPathComponent)
                .font(.headline)
                .lineLimit(2)
                .multilineTextAlignment(.center)
            if let count {
                Text(count == 1 ? "1 item" : "\(count) items")
                    .font(.caption)
                    .foregroundStyle(.paneSecondary)
            }
        }
        .padding(16)
    }

    private func metadataFooter(for url: URL, isDirectory: Bool) -> some View {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .localizedTypeDescriptionKey])
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                FileTypeIconView(fileName: url.lastPathComponent, isDirectory: isDirectory, size: 14)
                Text(url.lastPathComponent)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
            }

            HStack(spacing: 6) {
                if let kind = values?.localizedTypeDescription, !kind.isEmpty {
                    Text(kind).lineLimit(1)
                }
                if !isDirectory, let size = values?.fileSize {
                    Text("·")
                    Text(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
                }
            }
            .font(.caption)
            .foregroundStyle(.paneSecondary)

            if let modified = values?.contentModificationDate {
                Text("Modified \(modified.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption2)
                    .foregroundStyle(.paneTertiary)
            }

            HStack(spacing: 6) {
                Button("Open") {
                    if isDirectory {
                        window.openFolder(url)
                    } else {
                        window.openFile(url, relativeTo: explorer.root)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                if window.area.popup != nil {
                    Button("Open in Pane") {
                        if isDirectory {
                            window.openFolder(url, inPane: true)
                        } else {
                            window.openFile(url, relativeTo: explorer.root, inPane: true)
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                } else {
                    Button("Popup") {
                        let entry = isDirectory
                            ? window.folderEntry(url)
                            : SmartEntry.file(url, relativeTo: explorer.root)
                        window.sidebarClose.unhide(entry.id)
                        if entry.kind == .folder || entry.kind == .file { window.recordRecent(entry) }
                        window.presentPointerPopup(entry, nil)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                Spacer(minLength: 0)

                if !isDirectory {
                    Button {
                        NSWorkspace.shared.open(url)
                    } label: {
                        Image(systemName: "arrow.up.forward.app")
                    }
                    .buttonStyle(FlatToolbarButtonStyle())
                    .help("Open in Default App")
                    .accessibilityLabel("Open in Default App")
                }
            }
            .padding(.top, 2)
        }
        .padding(10)
    }

    private static func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }
}
