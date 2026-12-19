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
            FolderChildren(url: root, inPopup: inPopup)
        }
        .listStyle(.plain)
        .onAppear { model.loadFolder(root) }
        .refreshable { model.loadFolder(root, force: true) }
    }
}

private struct FolderChildren: View {
    @EnvironmentObject private var model: IPadModel
    let url: URL
    let inPopup: Bool

    var body: some View {
        switch model.listings[url] {
        case .failed(let error)?:
            Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
        case .loaded(let items)? where items.isEmpty:
            Text("Empty Folder").foregroundStyle(.secondary)
        case .loaded(let items)?:
            ForEach(items, id: \.node.url) { item in
                ExplorerRow(node: item.node, availability: item.availability, inPopup: inPopup)
            }
        case .loading?, nil:
            ProgressView().frame(maxWidth: .infinity)
        }
    }
}

private struct ExplorerRow: View {
    @EnvironmentObject private var model: IPadModel
    let node: FileNode
    let availability: FileAvailability
    let inPopup: Bool
    @State private var isExpanded = false

    var body: some View {
        if node.isDirectory {
            DisclosureGroup(isExpanded: $isExpanded) {
                if isExpanded { FolderChildren(url: node.url, inPopup: inPopup) }
            } label: {
                FileTypeIconLabel(node: node)
                    .contextMenu { menu }
            }
            .onChange(of: isExpanded) { _, expanded in
                if expanded { model.loadFolder(node.url) }
            }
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
                    }
                    if availability == .notDownloaded {
                        Image(systemName: "icloud.and.arrow.down").foregroundStyle(.secondary)
                            .accessibilityLabel("Not downloaded")
                    }
                }
            }
            .foregroundStyle(.primary)
            .contextMenu { menu }
        }
    }

    @ViewBuilder
    private var menu: some View {
        let entry = model.entry(for: node.url, isDirectory: node.isDirectory)
        Button("Open", systemImage: "arrow.up.forward.square") { model.openFromView(entry, inPopup: inPopup) }
        Button("Open in Pane", systemImage: "rectangle.inset.filled") { model.open(entry) }
        OpenInSplitButtons(entry: entry)
    }
}

struct OpenInSplitButtons: View {
    @EnvironmentObject private var model: IPadModel
    let entry: SmartEntry

    var body: some View {
        action(.openRight, .right, "rectangle.righthalf.inset.filled")
        action(.openLeft, .left, "rectangle.lefthalf.inset.filled")
        action(.openAbove, .top, "rectangle.tophalf.inset.filled")
        action(.openBelow, .bottom, "rectangle.bottomhalf.inset.filled")
    }

    private func action(_ command: EditorCommand, _ edge: MainAreaLayout.Edge, _ symbol: String) -> some View {
        Button(command.descriptor.title, systemImage: symbol) { model.open(entry, splitting: edge) }
    }
}

private struct FileTypeIconLabel: View {
    let node: FileNode

    var body: some View {
        Label {
            Text(node.name).lineLimit(1).truncationMode(.middle)
        } icon: {
            FileTypeIconView(fileName: node.name, isDirectory: node.isDirectory, size: 15)
                .foregroundStyle(.secondary)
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

    var body: some View {
        content.task(id: url) { model.ensureLoaded(url) }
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
                    MarkdownPreview(text: buffer.text)
                } else if buffer.canWrite {
                    TextEditor(text: model.binding(for: url))
                        .font(.system(.body, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .onChange(of: buffer.text) {
                            if let pane { model.commitProvisional(pane) }
                        }
                } else {
                    VStack(spacing: 0) {
                        Label("Read Only", systemImage: "lock")
                            .font(.callout).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity).padding(.vertical, 6)
                            .background(.bar)
                        ScrollView {
                            Text(buffer.text)
                                .font(.system(.body, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding()
                        }
                    }
                }
            }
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
            .textSelection(.enabled)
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
        TextField("Filter help…", text: $library.filter)
            .textFieldStyle(.roundedBorder)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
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
                .textSelection(.enabled)
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .id(topic.id)
        } else {
            Text(library.error ?? "No matching topics").foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
#endif
