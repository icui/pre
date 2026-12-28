#if os(iOS)
import EditorCore
import PreWorkspaceUI
import SwiftUI

// MARK: - Explorer

/// A folder's contents as an expandable tree. Files and folders open through the shared
/// "row inside a view" rule: in a popup they stack another popup, in a pane they use the layout.
struct ExplorerView: View {
    @EnvironmentObject private var model: IPadModel
    let root: URL
    let inPopup: Bool

    var body: some View {
        List {
            Menu("New", systemImage: "plus") {
                Button("New File") { model.begin(.file, at: root) }
                Button("New Folder") { model.begin(.folder, at: root) }
                if root == model.workspace?.root, !model.hasGitDirectory {
                    Divider()
                    Button("Initialize Git Repository", systemImage: "arrow.triangle.branch") {
                        model.initializeRepository()
                    }
                }
            }
            .listRowBackground(Color.clear)
            FolderChildren(root: root, url: root, inPopup: inPopup)
            Color.clear
                .frame(height: 120)
                .contentShape(Rectangle())
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
                .compactContextMenu { folderCanvasMenu }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .onAppear { model.loadFolder(root) }
        .refreshable { model.refreshContents() }
    }

    @ContextMenuItemsBuilder
    private var folderCanvasMenu: [ContextMenuItem] {
        ContextMenuItem.button(EditorCommand.newFile.descriptor.title, systemImage: "doc.badge.plus") {
            model.begin(.file, at: root)
        }
        ContextMenuItem.button(EditorCommand.newFolder.descriptor.title, systemImage: "folder.badge.plus") {
            model.begin(.folder, at: root)
        }
        ContextMenuItem.divider
        ContextMenuItem.emptyPanePin(isPinned: model.isFolderPinnedToEmptyPane(root)) {
            model.toggleEmptyPanePinnedFolder(root)
        }
        if root == model.workspace?.root, !model.hasGitDirectory {
            ContextMenuItem.divider
            ContextMenuItem.button("Initialize Git Repository", systemImage: "arrow.triangle.branch") {
                model.initializeRepository()
            }
        }
    }
}

private struct FolderChildren: View {
    @EnvironmentObject private var model: IPadModel
    let root: URL
    let url: URL
    let inPopup: Bool

    var body: some View {
        switch model.listings[url] {
        case .failed(let error)?:
            Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.paneSecondary)
                .listRowBackground(Color.clear)
        case .loaded(let items)? where items.isEmpty:
            Text("Empty Folder").foregroundStyle(.paneSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .compactContextMenu(wholeRow: true) {
                    ContextMenuItem.button(EditorCommand.newFile.descriptor.title, systemImage: "doc.badge.plus") {
                        model.begin(.file, at: url)
                    }
                    ContextMenuItem.button(EditorCommand.newFolder.descriptor.title, systemImage: "folder.badge.plus") {
                        model.begin(.folder, at: url)
                    }
                    ContextMenuItem.divider
                    ContextMenuItem.emptyPanePin(isPinned: model.isFolderPinnedToEmptyPane(url)) {
                        model.toggleEmptyPanePinnedFolder(url)
                    }
                }
                .listRowBackground(Color.clear)
        case .loaded(let items)?:
            ForEach(items, id: \.node.url) { item in
                ExplorerRow(root: root, node: item.node, availability: item.availability, inPopup: inPopup)
            }
        case .loading?, nil:
            ProgressView().frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
        }
    }
}

private struct ExplorerRow: View {
    @EnvironmentObject private var model: IPadModel
    let root: URL
    let node: FileNode
    let availability: FileAvailability
    let inPopup: Bool
    @State private var isExpanded = false

    var body: some View {
        if node.isDirectory {
            DisclosureGroup(isExpanded: $isExpanded) {
                if isExpanded { FolderChildren(root: root, url: node.url, inPopup: inPopup) }
            } label: {
                FileTypeIconLabel(node: node)
                    .compactContextMenu(wholeRow: true) { menu }
            }
            .onChange(of: isExpanded) { _, expanded in
                if expanded { model.loadFolder(node.url) }
            }
            .listRowBackground(Color.clear)
        } else {
            Button {
                model.openFromView(model.entry(for: node.url, isDirectory: false), inPopup: inPopup)
            } label: {
                HStack {
                    FileTypeIconLabel(node: node)
                    Spacer()
                    if model.buffers[node.url]?.isEdited == true {
                        SmartEntryBadge(badge: .unsaved)
                            .accessibilityLabel("Edited")
                    } else if let code = model.git?.badge(for: node.url) {
                        GitStatusLabel(code: code, compact: false)
                    }
                    if availability == .notDownloaded {
                        Image(systemName: "icloud.and.arrow.down").foregroundStyle(.paneSecondary)
                            .accessibilityLabel("Not downloaded")
                    }
                }
            }
            .foregroundStyle(.primary)
            .compactContextMenu(wholeRow: true) { menu }
            .listRowBackground(Color.clear)
        }
    }

    @ContextMenuItemsBuilder
    private var menu: [ContextMenuItem] {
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
            if FilePreviewCatalog.builtIn.descriptor(for: node.url)?.id == "markdown" || model.isPatch(node.url) {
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

private struct FileTypeIconLabel: View {
    let node: FileNode

    var body: some View {
        Label {
            Text(node.name).lineLimit(1).truncationMode(.middle)
        } icon: {
            FileTypeIconView(fileName: node.name, isDirectory: node.isDirectory, size: 15)
                .foregroundStyle(.paneSecondary)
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
    @State private var selection: TextSelection?
    @State private var readOnlyRange: NSRange?

    var body: some View {
        content.task(id: url) { model.ensureLoaded(url) }
            .onChange(of: model.searchTarget?.match, initial: true) { revealMatch() }
            .onChange(of: model.buffers[url] != nil) { revealMatch() }
    }

    private func revealMatch() {
        guard let target = model.searchTarget, target.url == url, let buffer = model.buffers[url] else { return }
        model.searchTarget = nil
        let text = buffer.text as NSString
        let match = target.match
        let line = LineIndex(text).contentRange(forLine: match.line, in: text)
        let range = NSRange(location: line.location + match.column - 1, length: match.utf16Length)
        guard let indices = Range(range, in: buffer.text) else { return }
        if buffer.canWrite { selection = TextSelection(range: indices) }
        else { readOnlyRange = range }
    }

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
        case .open?:
            if let buffer = model.buffers[url] {
                if model.previews.contains(url) {
                    if model.isPatch(url) {
                        DiffPreview(text: buffer.text,
                                    prefersSplit: model.settings.string(for: .editorDiffLayout) != "unified")
                    } else {
                        MarkdownPreview(text: buffer.text)
                    }
                } else if buffer.canWrite {
                    TextEditor(text: model.binding(for: url), selection: $selection)
                        .scrollContentBackground(.hidden)
                        .font(.system(.body, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .onChange(of: buffer.text) {
                            if let pane { model.commitProvisional(pane) }
                        }
                        .onChange(of: selection) { model.noteSelection(selection, in: url) }
                } else {
                    VStack(spacing: 0) {
                        Label("Read Only", systemImage: "lock")
                            .font(.callout).foregroundStyle(.paneSecondary)
                            .frame(maxWidth: .infinity).padding(.vertical, 6)
                            .background(PaneColors.inputBackground)
                        Divider()
                        ReadOnlyText(text: buffer.text, range: readOnlyRange)
                    }
                }
            }
        }
    }
}

private struct ReadOnlyText: UIViewRepresentable {
    let text: String
    let range: NSRange?

    final class Coordinator { var shown: NSRange? }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.backgroundColor = .clear
        view.textColor = .paneLabel
        view.font = .monospacedSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .body).pointSize, weight: .regular)
        view.adjustsFontForContentSizeCategory = true
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        if view.text != text { view.text = text }
        if let range, range != context.coordinator.shown, NSMaxRange(range) <= view.textStorage.length {
            context.coordinator.shown = range
            view.selectedRange = range
            view.scrollRangeToVisible(range)
        }
    }
}

private struct MarkdownPreview: View {
    let text: String
    @State private var blocks: [ChatMarkdownBlock] = []

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(blocks.indices, id: \.self) { index in
                    MarkdownBlockView(block: blocks[index], index: index)
                }
            }
            .popupSafeTextSelection()
            .padding()
        }
        .task(id: text) {
            let parsed = await Task.detached { [text] in ChatMarkdownBlock.parse(text) }.value
            if !Task.isCancelled { blocks = parsed }
        }
    }
}

// MARK: - Help

/// The bundled guide, with the Mac's topic list and article rendering.
struct GuideView: View {
    @ObservedObject var library: GuideLibrary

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
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(topic.blocks.indices, id: \.self) { index in
                        MarkdownBlockView(block: topic.blocks[index], index: index)
                    }
                }
                .popupSafeTextSelection()
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .id(topic.id)
        } else {
            Text(library.error ?? "No matching topics").foregroundStyle(.paneSecondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
#endif
