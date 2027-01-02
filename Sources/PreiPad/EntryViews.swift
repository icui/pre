#if os(iOS)
import EditorCore
import PreWorkspaceUI
import SwiftUI

// MARK: - Explorer

/// A folder's contents, in the explorer the Mac also uses. Files and folders open through the
/// shared "row inside a view" rule: in a popup they stack another popup, in a pane they use the layout.
struct ExplorerView: View {
    @EnvironmentObject private var model: IPadModel
    @ObservedObject var explorer: FileExplorerModel
    let inPopup: Bool

    private var root: URL { explorer.root }

    var body: some View {
        FileExplorerView(model: explorer, badge: badge) { label, node, _ in
            let entry = model.entry(for: node.url, isDirectory: node.isDirectory)
            Button { tap(node) } label: { label }
                .foregroundStyle(.primary)
                .compactContextMenu(wholeRow: true) { menu(for: node) }
                .background {
                    IPadEntryDragSource(
                        entry: entry, isInPane: false, inList: true,
                        // Dragging out of a popup hides it, so the panes can take the drop.
                        onBeginDrag: { model.beginDrag(entry.id, isPopup: inPopup) },
                        onEndDrag: { model.endDrag() }
                    )
                }
        } canvas: { folder in
            Color.clear.compactContextMenu(wholeRow: true) { canvasMenu(folder) }
        } list: { list, _ in
            list.refreshable { model.refreshContents() }
        }
    }

    private func tap(_ node: FileNode) {
        explorer.selectSingle(node.url)
        if !node.isDirectory {
            model.openFromView(model.entry(for: node.url, isDirectory: false), inPopup: inPopup)
        } else if explorer.mode == .tree {
            explorer.update { $0.toggle(node.url) }
        }
    }

    private func badge(_ node: FileNode) -> SmartEntry.Badge? {
        guard !node.isDirectory else { return nil }
        if model.buffers[node.url]?.isEdited == true { return .unsaved }
        return model.git?.badge(for: node.url).map(SmartEntry.Badge.git)
    }

    @ContextMenuItemsBuilder
    private func canvasMenu(_ folder: URL) -> [ContextMenuItem] {
        ContextMenuItem.button(EditorCommand.newFile.descriptor.title, systemImage: "doc.badge.plus") {
            model.begin(.file, at: folder)
        }
        ContextMenuItem.button(EditorCommand.newFolder.descriptor.title, systemImage: "folder.badge.plus") {
            model.begin(.folder, at: folder)
        }
        ContextMenuItem.divider
        ContextMenuItem.emptyPanePin(isPinned: model.isFolderPinnedToEmptyPane(folder)) {
            model.toggleEmptyPanePinnedFolder(folder)
        }
        if folder == model.workspace?.root, !model.hasGitDirectory {
            ContextMenuItem.divider
            ContextMenuItem.button("Initialize Git Repository", systemImage: "arrow.triangle.branch") {
                model.initializeRepository()
            }
        }
    }

    @ContextMenuItemsBuilder
    private func menu(for node: FileNode) -> [ContextMenuItem] {
        let entry = model.entry(for: node.url, isDirectory: node.isDirectory)
        let targetFolder = node.isDirectory
            ? node.url
            : FileNode.canonical(node.url.deletingLastPathComponent())
        ContextMenuItem.button("Open", systemImage: "arrow.up.forward.square") { model.openFromView(entry, inPopup: inPopup) }
        ContextMenuItem.button("Open in Background", systemImage: "sidebar.leading") { model.openInBackground([entry]) }
        if inPopup || model.opensAsPopup(entry) {
            ContextMenuItem.button("Open in Pane", systemImage: "rectangle.inset.filled") { model.open(entry, asPopup: false, provisional: false) }
        } else {
            ContextMenuItem.button("Open as Popup", systemImage: "rectangle.on.rectangle") { model.showPopup(entry) }
        }
        ContextMenuItem.submenu("Open in Split", systemImage: "rectangle.split.2x1") {
            ContextMenuItem.openInSplit { edge in
                model.open(entry, splitting: edge)
            }
        }
        if node.isDirectory {
            ContextMenuItem.emptyPanePin(isPinned: model.isFolderPinnedToEmptyPane(node.url)) {
                model.toggleEmptyPanePinnedFolder(node.url)
            }
        } else {
            if let repo = model.git, let path = FileNode.relativePath(of: node.url, from: repo.root) {
                ContextMenuItem.button("View File History", systemImage: "clock") {
                    model.showCommitHistory(filePath: path)
                }
            }
            if model.canPreviewText(node.url) {
                ContextMenuItem.button("Preview as Popup", systemImage: "eye") {
                    model.previewAsPopup(node.url)
                }
            }
        }
        ContextMenuItem.divider
        ContextMenuItem.button(EditorCommand.newFile.descriptor.title, systemImage: "doc.badge.plus") {
            model.begin(.file, at: targetFolder)
        }
        ContextMenuItem.button(EditorCommand.newFolder.descriptor.title, systemImage: "folder.badge.plus") {
            model.begin(.folder, at: targetFolder)
        }
        if model.canMutateFileItem(node.url) {
            ContextMenuItem.divider
            ContextMenuItem.button(EditorCommand.renameFile.descriptor.title, systemImage: "pencil") {
                model.begin(.rename, at: node.url)
            }
            ContextMenuItem.button(EditorCommand.duplicateFile.descriptor.title, systemImage: "plus.square.on.square") {
                model.begin(.duplicate, at: node.url)
            }
            ContextMenuItem.button(EditorCommand.moveToTrash.descriptor.title, systemImage: "trash", role: .destructive) {
                model.begin(.trash, at: node.url)
            }
        }
        if !node.isDirectory, targetFolder != FileNode.canonical(root) {
            ContextMenuItem.divider
            ContextMenuItem.button(
                EditorCommand.openContainingFolder.descriptor.title,
                systemImage: "folder",
                disabled: !model.canOpenContainingFolder(node.url)
            ) {
                model.openContainingFolder(node.url)
            }
        }
    }
}

// MARK: - File

/// A file's text: editable when the folder allows writing, otherwise read only. Typing keeps a
/// provisional pane.
struct FileContent: View {
    @EnvironmentObject private var model: IPadModel
    let url: URL
    let pane: MainAreaLayout.PaneID?
    @State private var jump: CodeJump?

    var body: some View {
        content.task(id: url) { model.ensureLoaded(url) }
            .onChange(of: model.searchTarget?.match, initial: true) { revealMatch() }
            .onChange(of: model.buffers[url] != nil) { revealMatch() }
            // The editor is made anew after a preview, and would show the last match again.
            .onChange(of: model.previews.contains(url)) { _, isPreview in if isPreview { jump = nil } }
    }

    private func revealMatch() {
        guard let target = model.searchTarget, target.url == url, let buffer = model.buffers[url] else { return }
        model.searchTarget = nil
        let text = buffer.text as NSString
        let match = target.match
        let range = NSRange(location: LineIndex(text).offset(line: match.line, column: match.column, in: text),
                            length: match.utf16Length)
        guard NSMaxRange(range) <= text.length else { return }
        jump = CodeJump(range: range, problemLine: target.showsProblems ? match.line : nil)
    }

    private var problems: [TaskProblem] { model.problems.all.filter { $0.fileURL == url } }

    @ViewBuilder
    private var content: some View {
        switch model.fileStates[url] {
        case .none, .loading?:
            ProgressView()
        case .unavailable(let message, let canDownload)?:
            ContentUnavailableView {
                Label("Can’t Open This File", systemImage: canDownload ? "icloud.slash" : "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                if canDownload {
                    Button("Download") { model.download(url) }.buttonStyle(.borderedProminent)
                }
                Button("Try Again") { model.retry(url) }
            }
        case .preview(let modified)?:
            BinaryFilePreview(url: url, modified: modified)
        case .open?:
            if let buffer = model.buffers[url] {
                if model.previews.contains(url) {
                    TextFilePreview(url: url, text: buffer.text, root: model.workspace?.root)
                } else if buffer.canWrite {
                    CodeTextView(text: buffer.text, fileName: url.lastPathComponent, settings: model.settings, jump: jump, problems: problems,
                                 selectionChanged: { model.noteSelection($0, in: url) },
                                 edited: { model.binding(for: url).wrappedValue = $0 })
                        .onChange(of: buffer.text) {
                            if let pane { model.commitProvisional(pane) }
                        }
                } else {
                    VStack(spacing: 0) {
                        Label("Read Only", systemImage: "lock")
                            .font(.callout).foregroundStyle(.paneSecondary)
                            .frame(maxWidth: .infinity).padding(.vertical, 6)
                            .background(PaneColors.inputBackground)
                        Divider()
                        CodeTextView(text: buffer.text, fileName: url.lastPathComponent, settings: model.settings, jump: jump, problems: problems,
                                     selectionChanged: { model.noteSelection($0, in: url) })
                    }
                }
            }
        }
    }
}

struct MarkdownPreview: View {
    let text: String
    @State private var blocks: [ChatMarkdownBlock] = []
    @StateObject private var find = SegmentedFindController()

    var body: some View {
        FindPane(find, title: "Find in Preview") {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(blocks.indices, id: \.self) { index in
                            MarkdownBlockView(block: blocks[index], index: index) { text, id, slice in
                                find.highlighted(text, id: id, sliceUTF16Range: slice)
                            }
                        }
                    }
                    .popupSafeTextSelection()
                    .padding()
                }
                .onChange(of: find.scrollRequest) { showMatch(proxy) }
            }
        }
        .task(id: text) {
            let parsed = await Task.detached { [text] in ChatMarkdownBlock.parse(text) }.value
            guard !Task.isCancelled else { return }
            blocks = parsed
            let segments = parsed.enumerated().flatMap { $1.findSegments(blockIndex: $0) }
            find.structuredSegments = { segments }
            if find.findState.isPresented { find.updateFindMatches(jumpToNearest: false) }
        }
    }

    /// The lazy stack knows only its blocks until they're laid out, so go to the match's block first, then to its place inside.
    private func showMatch(_ proxy: ScrollViewProxy) {
        guard let target = find.activeMatchTarget else { return }
        if let block = (target.base as? MarkdownFindTarget)?.blockIndex { proxy.scrollTo(block, anchor: .center) }
        DispatchQueue.main.async { proxy.scrollTo(target, anchor: .center) }
    }
}

// MARK: - Help

/// The bundled guide, with the Mac's topic list and article rendering.
struct GuideView: View {
    @ObservedObject var library: GuideLibrary
    @StateObject private var find = SegmentedFindController(displayName: "Pre Help")

    var body: some View {
        GeometryReader { proxy in
            if proxy.size.width >= 560 {
                HStack(spacing: 0) {
                    VStack(spacing: 4) {
                        search
                        ScrollView { GuideTopicList(library: library) }
                    }
                    .frame(width: 210)
                    Divider()
                    article
                }
            } else {
                VStack(spacing: 0) {
                    search
                    if let selected = library.selected {
                        Menu(selected.title) {
                            ForEach(library.filteredTopics) { topic in
                                Button(topic.title) { library.selection = topic.id }
                            }
                        }
                        .padding(.bottom, 6)
                    }
                    Divider()
                    article
                }
            }
        }
        .accessibilityIdentifier("PreUserGuide")
        .findable(find)
    }

    private var search: some View {
        PaneSearchField(placeholder: "Filter help…", text: $library.filter)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .paneInputSurface()
            .padding(8)
    }

    @ViewBuilder
    private var article: some View {
        if let topic = library.selected {
            GuideArticle(topic: topic, findController: find)
        } else {
            Text(library.error ?? "No matching topics").foregroundStyle(.paneSecondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
#endif
