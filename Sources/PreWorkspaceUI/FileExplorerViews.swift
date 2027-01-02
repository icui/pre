import EditorCore
import SwiftUI

/// A folder's contents as a tree or as columns. The apps add what differs: `row` attaches clicks,
/// drags and menus to one item, and `list` finishes a whole list (the Mac's menus and keys, the
/// iPad's pull to refresh). `canvas` is what an iPad list shows below its last row.
public struct FileExplorerView<Row: View, Canvas: View, Styled: View>: View {
    @ObservedObject private var model: FileExplorerModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let hasKeyFocus: Bool
    private let badge: (FileNode) -> SmartEntry.Badge?
    private let row: (FileExplorerRow, FileNode, [FileNode]) -> Row
    private let canvas: (URL) -> Canvas
    private let list: (AnyView, URL) -> Styled

    /// `row` gets the item's label, the item, and the items a ⇧-click can extend over.
    public init(model: FileExplorerModel, hasKeyFocus: Bool = false,
                badge: @escaping (FileNode) -> SmartEntry.Badge?,
                @ViewBuilder row: @escaping (FileExplorerRow, FileNode, [FileNode]) -> Row,
                @ViewBuilder canvas: @escaping (URL) -> Canvas,
                @ViewBuilder list: @escaping (AnyView, URL) -> Styled) {
        self.model = model
        self.hasKeyFocus = hasKeyFocus
        self.badge = badge
        self.row = row
        self.canvas = canvas
        self.list = list
    }

    public var body: some View {
        switch model.mode {
        case .tree: tree
        case .columns: columns
        }
    }

    // MARK: Tree

    private enum TreeItem: Identifiable {
        case node(FileOutline.Row)
        case status(FileOutline.Status, folder: URL, depth: Int)

        var id: String {
            switch self {
            case .node(let row): row.node.url.path
            case .status(_, let folder, _): folder.path + "/"
            }
        }
    }

    private func treeItems(_ rows: [FileOutline.Row]) -> [TreeItem] {
        var items: [TreeItem] = []
        if let status = model.outline.status(of: model.root) { items.append(.status(status, folder: model.root, depth: 0)) }
        for row in rows {
            items.append(.node(row))
            if row.isExpanded, let status = model.outline.status(of: row.node.url) {
                items.append(.status(status, folder: row.node.url, depth: row.depth + 1))
            }
        }
        return items
    }

    private var tree: some View {
        let rows = model.outline.rows
        let items = treeItems(rows)
        let nodes = rows.map(\.node)
        let content = platformList(selection: Binding { model.selection } set: { model.setSelection($0) }) {
            ForEach(items) { item in
                switch item {
                case .node(let item):
                    row(FileExplorerRow(node: item.node, badge: badge(item.node), depth: item.depth,
                                        disclosure: item.node.isDirectory ? .tree(isExpanded: item.isExpanded) : .treeLeaf,
                                        isEmphasized: hasKeyFocus && model.selection.contains(item.node.url),
                                        toggle: { model.update { $0.toggle(item.node.url) } }),
                        item.node, nodes)
                        .tag(item.node.url)
                        .listRowBackground(rowBackground(isSelected: false))
                        .listRowSeparator(.hidden)
                case .status(let status, let folder, let depth):
                    FileExplorerStatusRow(status: status, depth: depth)
                        .modifier(FileExplorerCanvas(canvas: canvas(folder)))
                }
            }
            canvasRow(model.root)
        }
        #if os(iOS)
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: items.map(\.id))
        #endif
        return list(AnyView(content), model.root)
    }

    // MARK: Columns

    #if os(iOS)
    private static var columnWidth: CGFloat { 260 }
    #else
    private static var columnWidth: CGFloat { 210 }
    #endif

    private var columns: some View {
        let folders = model.columnFolders
        return ScrollViewReader { reader in
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(Array(folders.enumerated()), id: \.element) { index, folder in
                        HStack(spacing: 0) {
                            column(folder, next: folders.indices.contains(index + 1) ? folders[index + 1] : nil)
                                // A narrow pane shows one whole column at a time.
                                .containerRelativeFrame(.horizontal) { width, _ in min(Self.columnWidth, max(width - 1, 0)) }
                            Divider()
                        }
                        .id(folder)
                    }
                }
            }
            // The last column stays in view when the explorer opens or its pane is resized.
            .defaultScrollAnchor(.trailing, for: .initialOffset)
            .defaultScrollAnchor(.trailing, for: .sizeChanges)
            .onChange(of: folders.last) { _, folder in
                guard let folder else { return }
                #if os(iOS)
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) { reader.scrollTo(folder, anchor: .trailing) }
                #else
                reader.scrollTo(folder, anchor: .trailing)
                #endif
            }
        }
    }

    /// `next` is the folder the following column shows, highlighted here as the way there.
    private func column(_ folder: URL, next: URL?) -> some View {
        let nodes = model.outline.children[folder] ?? []
        let selected = model.selection.intersection(nodes.map(\.url)).union(next.map { [$0] } ?? [])
        let content = platformList(selection: Binding { selected } set: { model.setSelection($0, in: folder) }) {
            if let status = model.outline.status(of: folder) {
                FileExplorerStatusRow(status: status, depth: 0)
                    .modifier(FileExplorerCanvas(canvas: canvas(folder)))
            }
            ForEach(nodes) { node in
                row(FileExplorerRow(node: node, badge: badge(node), depth: 0, disclosure: node.isDirectory ? .column : .none,
                                    isEmphasized: hasKeyFocus && model.selection.contains(node.url)),
                    node, nodes)
                    .tag(node.url)
                    .listRowBackground(rowBackground(isSelected: selected.contains(node.url)))
                    .listRowSeparator(.hidden)
            }
            canvasRow(folder)
        }
        .onAppear { model.load(folder) }
        return list(AnyView(content), folder)
            .accessibilityLabel("Files in \(folder.lastPathComponent)")
    }

    // MARK: Platform lists

    /// The Mac's list keeps the selection and moves it with the arrow keys; the iPad's rows are buttons.
    private func platformList(selection: Binding<Set<URL>>, @ViewBuilder content: () -> some View) -> some View {
        #if os(iOS)
        List(content: content)
            .listStyle(.plain)
            .environment(\.defaultMinListRowHeight, 40)
            .scrollContentBackground(.hidden)
        #else
        List(selection: selection, content: content)
            .scrollContentBackground(.hidden)
        #endif
    }

    private func rowBackground(isSelected: Bool) -> some View {
        #if os(iOS)
        RoundedRectangle(cornerRadius: 8)
            .fill(isSelected ? Color.accentColor.opacity(0.18) : .clear)
            .padding(.horizontal, 6)
        #else
        // Nil keeps the list's own selection highlight.
        nil as Color?
        #endif
    }

    @ViewBuilder private func canvasRow(_ folder: URL) -> some View {
        #if os(iOS)
        Color.clear
            .frame(height: 120)
            .modifier(FileExplorerCanvas(canvas: canvas(folder)))
            .listRowInsets(EdgeInsets())
        #endif
    }
}

/// Puts an app's menu for a folder behind a row that isn't an item.
private struct FileExplorerCanvas<Canvas: View>: ViewModifier {
    let canvas: Canvas

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { canvas }
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            .selectionDisabled()
    }
}

/// A file or folder's label in either view.
public struct FileExplorerRow: View {
    enum Disclosure {
        case none
        case tree(isExpanded: Bool)
        /// Leaves room for the chevron folders have.
        case treeLeaf
        /// Opens in the next column.
        case column
    }

    let node: FileNode
    let badge: SmartEntry.Badge?
    let depth: Int
    let disclosure: Disclosure
    /// Selected in the list with the keys, so colors turn white.
    let isEmphasized: Bool
    var toggle: () -> Void = {}
    @Environment(\.backgroundProminence) private var prominence

    /// Width at the leading edge that only expands or collapses a folder.
    public var disclosureWidth: CGFloat {
        if case .tree = disclosure { CGFloat(depth) * 16 + 20 } else { 0 }
    }

    public var body: some View {
        let emphasized = isEmphasized || prominence == .increased
        HStack(spacing: 4) {
            switch disclosure {
            case .tree(let isExpanded): chevron(isExpanded)
            case .treeLeaf: Color.clear.frame(width: 16, height: 16)
            case .none, .column: EmptyView()
            }
            Label {
                Text(node.name)
            } icon: {
                FileTypeIconView(fileName: node.name, isDirectory: node.isDirectory, size: Self.iconSize)
                    #if os(iOS)
                    .foregroundStyle(.paneSecondary)
                    #endif
            }
            .lineLimit(1)
            .truncationMode(.middle)
            Spacer(minLength: 4)
            if let badge {
                SmartEntryBadge(badge: badge, emphasized: emphasized)
                    .fixedSize()
                    .accessibilityElement(children: .ignore)
                    .accessibilityAddTraits(.isStaticText)
                    .accessibilityLabel(badge.accessibilityText)
            }
            if node.availability == .notDownloaded {
                Image(systemName: "icloud.and.arrow.down").foregroundStyle(.paneSecondary)
                    .accessibilityLabel("Not downloaded")
            }
            if case .column = disclosure {
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.paneSecondary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.leading, CGFloat(depth) * 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    #if os(iOS)
    private static let iconSize: CGFloat = 15
    #else
    private static let iconSize: CGFloat = 14
    #endif

    @ViewBuilder private func chevron(_ isExpanded: Bool) -> some View {
        let image = Image(systemName: "chevron.right")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.paneSecondary)
            .rotationEffect(.degrees(isExpanded ? 90 : 0))
            .frame(width: 16, height: 16)
            .contentShape(Rectangle())
        #if os(iOS)
        // The whole row is the button.
        image.accessibilityLabel(isExpanded ? "Expanded" : "Collapsed")
        #else
        Button(action: toggle) { image }
            .buttonStyle(.plain)
            .accessibilityLabel(isExpanded ? "Collapse \(node.name)" : "Expand \(node.name)")
        #endif
    }
}

/// Stands in for a folder's rows while it loads, when it's empty, or when it can't be read.
private struct FileExplorerStatusRow: View {
    let status: FileOutline.Status
    let depth: Int
    /// Most folders list at once, so the spinner waits.
    @StateObject private var progress = Progress()

    private final class Progress: ObservableObject {
        @Published var isShown = false
    }

    var body: some View {
        Group {
            switch status {
            case .loading:
                ProgressView().controlSize(.small)
                    .opacity(progress.isShown ? 1 : 0)
                    .task {
                        do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                        progress.isShown = true
                    }
            case .empty:
                Text("Empty Folder").foregroundStyle(.paneSecondary)
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.paneSecondary)
            }
        }
        .padding(.leading, CGFloat(depth) * 16 + 20)
    }
}

/// The header's view menu, showing the current view's icon as Finder does.
public struct ExplorerModePicker: View {
    @ObservedObject private var explorer: FileExplorerModel

    public init(explorer: FileExplorerModel) { self.explorer = explorer }

    public var body: some View {
        Menu {
            Picker("Explorer View", selection: $explorer.mode) {
                ForEach(FileExplorerModel.Mode.allCases, id: \.self) { mode in
                    Label(mode.rawValue, systemImage: mode.symbol).tag(mode)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Label("Explorer View", systemImage: explorer.mode.symbol)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .accessibilityLabel("Explorer view")
        .accessibilityValue(explorer.mode.rawValue)
        .help("Change explorer view (\(explorer.mode.rawValue))")
    }
}
