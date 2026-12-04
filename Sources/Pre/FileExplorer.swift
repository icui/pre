import AppKit
import Combine
import EditorCore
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
    @Published var showsPreview = false
    @Published var outline: FileOutline
    @Published var selection: URL? {
        didSet { showsSelectionInParent = false }
    }
    private(set) var showsSelectionInParent = false

    /// A path-menu reveal highlights the direct child without browsing into it.
    func reveal(_ node: FileNode) {
        selection = node.url
        if node.isDirectory {
            if mode == .columns { outline.expand(node.url) }
            showsSelectionInParent = mode == .list || mode == .icons
        }
    }
    /// Window-coordinate frame (top-left origin) of the explorer's list, used to tell whether
    /// it holds keyboard focus.
    var listFrame: CGRect = .zero

    var root: URL { outline.root }

    init(root: URL) {
        outline = FileOutline(root: root)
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
                        let parent = FileNode.canonical(currentFolder.deletingLastPathComponent())
                        model.selection = parent == model.root ? nil : parent
                    } label: { Image(systemName: "chevron.up") }
                    .disabled(currentFolder == model.root)
                    .accessibilityLabel("Enclosing folder")
                    Text(currentFolder.lastPathComponent).lineLimit(1)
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
                    explorerWithOptionalPreview { folderList(currentFolder) }
                case .columns:
                    ScrollViewReader { reader in
                        ScrollView(.horizontal) {
                            HStack(spacing: 0) {
                                ForEach(folders, id: \.self) { folder in
                                    folderList(folder).frame(width: 210).id(folder)
                                    Divider()
                                }
                                if model.showsPreview, let selected = model.selection {
                                    FileExplorerPreviewPane(url: selected, explorer: model, window: window)
                                        .frame(width: 290)
                                        .id("preview-column")
                                    Divider()
                                }
                            }
                        }
                        .onChange(of: currentFolder, initial: true) { _, folder in
                            reader.scrollTo(folder, anchor: .trailing)
                        }
                        .onChange(of: model.selection) { _, selection in
                            if model.showsPreview, selection != nil {
                                reader.scrollTo("preview-column", anchor: .trailing)
                            }
                        }
                        .onChange(of: model.showsPreview) { _, shows in
                            if shows, model.selection != nil {
                                reader.scrollTo("preview-column", anchor: .trailing)
                            }
                        }
                    }
                }
            }
            .background { WindowFrameReader { model.listFrame = $0 } }
        }
        .onChange(of: model.mode) { _, mode in
            if mode != .outline, currentFolder != model.root { model.outline.expand(currentFolder) }
        }
        .onExitCommand { window.escape() }
    }

    private var folders: [URL] {
        var result = [model.root]
        guard var item = model.selection else { return result }
        var path: [URL] = []
        while item != model.root {
            let parent = FileNode.canonical(item.deletingLastPathComponent())
            guard parent != item, let node = model.outline.children[parent]?.first(where: { $0.url == item }) else { break }
            if node.isDirectory { path.append(item) }
            item = parent
        }
        if item == model.root { result.append(contentsOf: path.reversed()) }
        return result
    }

    private var currentFolder: URL {
        if model.showsSelectionInParent, model.mode == .list || model.mode == .icons {
            return model.root
        }
        return folders.last ?? model.root
    }

    private func select(_ node: FileNode) {
        if node.isDirectory { model.outline.expand(node.url) }
        model.selection = node.url
    }

    private func badge(_ node: FileNode) -> String? {
        guard window.fixture == nil, model.root == window.mainFolder else { return nil }
        return window.git?.badge(for: node.url)
    }

    private func folderList(_ folder: URL) -> some View {
        let nodes = model.outline.children[folder] ?? []
        let selection = Binding<URL?>(get: {
            if let index = folders.firstIndex(of: folder), index + 1 < folders.count { return folders[index + 1] }
            return nodes.contains(where: { $0.url == model.selection }) ? model.selection : nil
        }, set: { url in
            if let node = nodes.first(where: { $0.url == url }) { select(node) }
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
            .fileEntryDrag(node, root: model.root, open: { activate(node) }, press: { select(node) })
        }
        .scrollContentBackground(.hidden)
        .contextMenu(forSelectionType: URL.self) { urls in
            actions(nodes.first { urls.contains($0.url) }, folder: folder)
        } primaryAction: { urls in
            if let node = nodes.first(where: { urls.contains($0.url) }) { activate(node) }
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

    private func activate(_ node: FileNode) {
        select(node)
        if !node.isDirectory { window.openFile(node.url, relativeTo: model.root) }
    }

    private var icons: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 90))], alignment: .leading) {
                ForEach(model.outline.children[currentFolder] ?? []) { node in
                    Button {
                        activate(node)
                    } label: {
                        VStack {
                            FileTypeIconView(fileName: node.name, isDirectory: node.isDirectory,
                                             isFilled: node.isDirectory, size: 28)
                            Text(node.name).lineLimit(2).truncationMode(.middle)
                            if let code = badge(node) { GitStatusLabel(code: code, emphasized: false) }
                        }
                        .frame(maxWidth: .infinity, minHeight: 76)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .background(model.selection == node.url ? Color.accentColor.opacity(0.2) : .clear,
                                in: RoundedRectangle(cornerRadius: 6))
                    .accessibilityAddTraits(model.selection == node.url ? .isSelected : [])
                    .fileEntryDrag(node, root: model.root, open: { activate(node) })
                    .contextMenu { actions(node, folder: currentFolder) }
                }
            }.padding(8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay { folderStatus(currentFolder) }
        .contextMenu { actions(nil, folder: currentFolder) }
    }

    private var outlineList: some View {
        let isFocused = listHasKeyFocus
        return List(selection: $model.selection) {
            ForEach(model.outline.rows) { row in
                FileExplorerRow(
                    row: row,
                    gitStatus: badge(row.node),
                    isSelected: model.selection == row.node.url,
                    isListFocused: isFocused
                ) {
                    model.outline.toggle(row.node.url)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .tag(row.node.url)
                // The drag view covers the chevron, so a click on a folder row toggles it.
                .fileEntryDrag(row.node, root: model.root,
                               open: { row.node.isDirectory ? model.outline.toggle(row.node.url) : activate(row.node) },
                               press: { model.selection = row.node.url })
                .listRowSeparator(.hidden)
            }
        }
        .scrollContentBackground(.hidden)

        // Double-click or Return: a folder opens or closes, a file opens in the main area.
        // Right-click: file operations on the clicked row or empty explorer area.
        .contextMenu(forSelectionType: URL.self) { urls in
            actions(model.outline.rows.first { urls.contains($0.id) }?.node, folder: model.root)
        } primaryAction: { urls in
            for url in urls {
                guard let row = model.outline.rows.first(where: { $0.id == url }) else { continue }
                if row.node.isDirectory {
                    model.outline.toggle(url)
                } else {
                    window.openFile(url, relativeTo: model.root)
                }
            }
        }
        .onKeyPress(.rightArrow) { moveSelection { $0.moveRight(from: $1) } }
        .onKeyPress(.leftArrow) { moveSelection { $0.moveLeft(from: $1) } }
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

    @ViewBuilder private func actions(_ node: FileNode?, folder: URL) -> some View {
        if let node {
            let targetFolder = node.isDirectory
                ? node.url
                : FileNode.canonical(node.url.deletingLastPathComponent())
            if node.isDirectory {
                // A click browses into a folder; Open makes it a sidebar entry.
                Button("Open") { window.openFolder(node.url) }
                Button("Open as Popup") {
                    let entry = window.folderEntry(node.url)
                    window.sidebarClose.unhide(entry.id)
                    if entry.kind == .folder { window.recordRecent(entry) }
                    window.intelligence.promoteOpened(entry.id)
                    window.presentPointerPopup(entry, nil)
                }
            } else {
                Button("Open as Popup") {
                    let entry = SmartEntry.file(node.url, relativeTo: model.root)
                    window.sidebarClose.unhide(entry.id)
                    window.recordRecent(entry)
                    window.intelligence.promoteOpened(entry.id)
                    window.presentPointerPopup(entry, nil)
                }
                if FilePreviewCatalog.builtIn.canPreviewTextFile(node.url) {
                    Button("Preview as Popup") {
                        let entry = SmartEntry.file(node.url, relativeTo: model.root)
                        window.sidebarClose.unhide(entry.id)
                        window.recordRecent(entry)
                        window.intelligence.promoteOpened(entry.id)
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
        } else {
            Button(EditorCommand.newFile.descriptor.title) {
                window.promptNewFile(in: folder)
            }
            Button(EditorCommand.newFolder.descriptor.title) {
                window.promptNewFolder(in: folder)
            }
            Divider()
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
                let previewWidth = min(320, max(220, geometry.size.width * 0.42))
                HStack(spacing: 0) {
                    primary
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    Divider()
                    FileExplorerPreviewPane(url: model.selection, explorer: model, window: window)
                        .frame(width: previewWidth)
                }
            }
        } else {
            primary
        }
    }

    private func moveSelection(_ move: (inout FileOutline, URL) -> URL) -> KeyPress.Result {
        guard let selection = model.selection else { return .ignored }
        model.selection = move(&model.outline, selection)
        return .handled
    }
}

private extension View {
    /// Dragging a file or folder onto the main area opens it there, split on the edge it's
    /// dropped on, like dragging a sidebar entry. A folder opens as a Folder entry. The drag starts in AppKit (`EntryDragPointer`) with only
    /// Pre's entry type: SwiftUI's `onDrag` adds file-promise types, and the editor's text view
    /// then takes the drag instead of the main area's drop zones.
    func fileEntryDrag(_ node: FileNode, root: URL, open: @escaping () -> Void,
                                    press: @escaping () -> Void = {}) -> some View {
        overlay {
            EntryDragPointer(entry: node.isDirectory ? .folder(node.url, relativeTo: root)
                                                     : .file(node.url, relativeTo: root),
                             open: open, press: press)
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
    let url: URL?
    @ObservedObject var explorer: FileExplorerModel
    @ObservedObject var window: WorkspaceWindowModel

    var body: some View {
        if let url {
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

                Button("Popup") {
                    let entry = isDirectory
                        ? window.folderEntry(url)
                        : SmartEntry.file(url, relativeTo: explorer.root)
                    window.sidebarClose.unhide(entry.id)
                    if entry.kind == .folder || entry.kind == .file { window.recordRecent(entry) }
                    window.intelligence.promoteOpened(entry.id)
                    window.presentPointerPopup(entry, nil)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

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
