import Combine
import EditorCore
import Foundation

/// One folder's explorer, on Mac and iPad. Kept by the window, so expanded folders, the view and
/// the selection survive switching to another entry and back.
@MainActor
public final class FileExplorerModel: ObservableObject {
    public enum Mode: String, CaseIterable, Sendable {
        case tree = "Tree", columns = "Columns"

        public var symbol: String {
            switch self {
            case .tree: "list.bullet.indent"
            case .columns: "rectangle.split.3x1"
            }
        }
    }

    @Published public var mode: Mode {
        didSet { if mode != oldValue { showSelection() } }
    }
    @Published public private(set) var outline: FileOutline
    /// Selected items. On iPad only the last tapped one.
    @Published public var selection: Set<URL> = []
    /// Most recently selected item, used as the anchor for ⇧-click ranges and navigation.
    @Published public var primarySelection: URL?
    /// Window-coordinate frame (top-left origin) of the explorer, used to tell whether it holds
    /// keyboard focus on the Mac.
    public var listFrame: CGRect = .zero

    private let list: @Sendable (URL) throws -> [FileNode]
    /// The latest request for each folder; an older one's result is dropped.
    private var requests: [URL: UUID] = [:]

    public init(root: URL, mode: Mode, list: @escaping @Sendable (URL) throws -> [FileNode]) {
        self.mode = mode
        self.list = list
        outline = FileOutline(root: root)
        loadPending()
    }

    public var root: URL { outline.root }

    // MARK: Listings

    /// Changes the outline, then lists in the background what the change needs.
    @discardableResult
    public func update<T>(_ change: (inout FileOutline) -> T) -> T {
        let result = change(&outline)
        loadPending()
        return result
    }

    public func load(_ folder: URL) {
        if outline.children[FileNode.canonical(folder)] == nil, requests[FileNode.canonical(folder)] == nil {
            update { $0.load(folder) }
        }
    }

    public func refreshAll() { update { $0.refreshAll() } }

    /// Follows renames and lists again what changed on disk.
    public func apply(_ changes: DiskChanges) {
        update { $0.refresh(changes) }
        let moved = Set(selection.map { changes.destination(of: $0) ?? $0 })
        if moved != selection { selection = moved }
        if let primary = primarySelection, let destination = changes.destination(of: primary) {
            primarySelection = destination
        }
    }

    private func loadPending() {
        guard !outline.pending.isEmpty else { return }
        let folders = outline.takePending()
        let request = UUID()
        for folder in folders { requests[folder] = request }
        let list = list
        Task {
            // One batch, so a renamed folder and its parent change together.
            let listings = await Task.detached(priority: .userInitiated) {
                Dictionary(uniqueKeysWithValues: folders.map { folder in (folder, Result { try list(folder) }) })
            }.value
            let current = listings.filter { requests[$0.key] == request }
            for folder in current.keys { requests[folder] = nil }
            if !current.isEmpty { update { $0.apply(current) } }
        }
    }

    // MARK: Selection

    /// The sole selected URL when exactly one item is selected.
    public var singleSelection: URL? { selection.count == 1 ? selection.first : nil }

    /// Selected URLs in visible order.
    public var selectedURLs: [URL] {
        guard selection.count > 1 else { return Array(selection) }
        let visible = mode == .tree ? outline.rows.map(\.node.url) : (outline.children[selectionFolder] ?? []).map(\.url)
        let ordered = visible.filter(selection.contains)
        let rest = selection.subtracting(ordered).sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        return ordered + rest
    }

    /// What dragging `node` carries: the whole selection when it's part of one, otherwise just `node`.
    public func draggedURLs(from node: FileNode) -> [URL] {
        selection.count > 1 && selection.contains(node.url) ? selectedURLs : [node.url]
    }

    /// The folder holding the selection.
    private var selectionFolder: URL {
        guard let item = primarySelection ?? selection.first, item != root else { return root }
        return FileNode.canonical(item.deletingLastPathComponent())
    }

    /// The folders Columns shows, from the root to the selected folder or the selected item's folder.
    public var columnFolders: [URL] {
        guard let item = primarySelection ?? selection.first else { return [root] }
        // Several selected folders show no column of their own.
        return outline.path(to: selection.count > 1 ? selectionFolder : item)
    }

    /// Where a new item goes when nothing is selected: the last column, or the root in Tree.
    public var activeFolder: URL { mode == .columns ? columnFolders.last ?? root : root }

    public func selectSingle(_ url: URL) {
        let url = FileNode.canonical(url)
        selection = [url]
        primarySelection = url
    }

    public func select(_ urls: [URL]) {
        let urls = urls.map(FileNode.canonical)
        selection = Set(urls)
        primarySelection = urls.last
    }

    /// Takes a list's new selection. `folder` is the column it came from.
    public func setSelection(_ urls: Set<URL>, in folder: URL? = nil) {
        if urls.isEmpty, let folder {
            // Another column's list clearing itself mustn't clear the selection.
            deselect { FileNode.canonical($0.deletingLastPathComponent()) == folder }
            return
        }
        let added = urls.subtracting(selection)
        selection = urls
        if let newest = added.first {
            primarySelection = newest
        } else if let primary = primarySelection, !urls.contains(primary) {
            primarySelection = urls.first
        }
    }

    public func deselect(where isRemoved: (URL) -> Bool) {
        let remaining = selection.filter { !isRemoved($0) }
        guard remaining.count != selection.count else { return }
        selection = remaining
        if let primary = primarySelection, !remaining.contains(primary) { primarySelection = remaining.first }
    }

    /// ⌘-click. In Columns the selection stays within one folder.
    public func toggleSelection(_ node: FileNode, among siblings: [FileNode]) {
        if mode == .columns {
            let urls = Set(siblings.map(\.url))
            deselect { !urls.contains($0) }
        }
        if selection.contains(node.url) {
            deselect { $0 == node.url }
        } else {
            selection.insert(node.url)
            primarySelection = node.url
        }
    }

    /// ⇧-click.
    public func extendSelection(to node: FileNode, among siblings: [FileNode]) {
        guard let anchor = siblings.firstIndex(where: { $0.url == primarySelection }),
              let end = siblings.firstIndex(where: { $0.url == node.url }) else { return selectSingle(node.url) }
        selection = Set(siblings[min(anchor, end)...max(anchor, end)].map(\.url))
    }

    public func selectAll() {
        let all = mode == .tree ? outline.rows.map(\.node.url) : (outline.children[selectionFolder] ?? []).map(\.url)
        selection = Set(all)
        primarySelection = all.first
    }

    /// File operations act on the selection, so the new view must show all of it: Tree expands the
    /// folders above it, and Columns keeps only what's in one folder.
    private func showSelection() {
        switch mode {
        case .tree:
            let items = selection
            if !items.isEmpty { update { outline in items.forEach { outline.expandAncestors(of: $0) } } }
        case .columns:
            let folder = selectionFolder
            deselect { FileNode.canonical($0.deletingLastPathComponent()) != folder }
        }
    }

    /// Selects an item and shows its row, listing the folders above it if needed. Does nothing for
    /// items the explorer never lists, such as `.pre`.
    public func reveal(_ url: URL) {
        guard let path = FileNode.relativePath(of: url, from: root),
              FileTree.excludedNames.isDisjoint(with: path.split(separator: "/").map(String.init)) else { return }
        update { $0.expandAncestors(of: url) }
        selectSingle(url)
    }

    @discardableResult
    public func selectEnclosingFolder() -> Bool {
        let folder = selectionFolder
        guard folder != root, DiskChanges.url(folder, isAtOrUnder: root) else { return false }
        selectSingle(folder)
        return true
    }

    /// Right arrow. False when there's nowhere to go.
    public func moveRight() -> Bool {
        guard let item = mode == .tree ? primarySelection ?? selection.first : singleSelection else { return false }
        if mode == .tree {
            selectSingle(update { $0.moveRight(from: item) })
            return true
        }
        guard let first = outline.children[item]?.first else { return false }
        selectSingle(first.url)
        return true
    }

    /// Left arrow. False when there's nowhere to go.
    public func moveLeft() -> Bool {
        guard mode == .tree else { return selectEnclosingFolder() }
        guard let item = primarySelection ?? selection.first else { return false }
        selectSingle(update { $0.moveLeft(from: item) })
        return true
    }
}
