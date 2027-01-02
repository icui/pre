import Foundation

/// The explorer's listings and expansion state, flattened into the rows to draw. The list stays a
/// flat `List` because nested `DisclosureGroup`s in a SwiftUI `List` drew stale rows after
/// collapsing and re-expanding (macOS 27.2).
///
/// It never reads the disk: changes add folders to `pending`, and its owner lists those in the
/// background and hands the results to `apply`.
public struct FileOutline: Sendable {
    public struct Row: Identifiable, Hashable, Sendable {
        public var id: URL { node.url }
        public let node: FileNode
        public let depth: Int
        public let isExpanded: Bool
    }

    /// What a folder shows when it has no rows.
    public enum Status: Hashable, Sendable {
        case loading
        case empty
        case failed(String)
    }

    public let root: URL
    public private(set) var children: [URL: [FileNode]] = [:]
    public private(set) var failures: [URL: String] = [:]
    public private(set) var expanded: Set<URL> = []
    /// Folders to list, or list again.
    public private(set) var pending: Set<URL> = []

    public init(root: URL) {
        self.root = FileNode.canonical(root)
        load(self.root)
    }

    /// Every row a person can see, top to bottom.
    public var rows: [Row] {
        var rows: [Row] = []
        func append(_ folder: URL, depth: Int) {
            for node in children[folder] ?? [] {
                let isExpanded = node.isDirectory && expanded.contains(node.url)
                rows.append(Row(node: node, depth: depth, isExpanded: isExpanded))
                if isExpanded { append(node.url, depth: depth + 1) }
            }
        }
        append(root, depth: 0)
        return rows
    }

    /// Nil when the folder has rows to show.
    public func status(of folder: URL) -> Status? {
        let folder = FileNode.canonical(folder)
        if let failure = failures[folder] { return .failed(failure) }
        guard let nodes = children[folder] else { return .loading }
        return nodes.isEmpty ? .empty : nil
    }

    public func node(for url: URL) -> FileNode? {
        let url = FileNode.canonical(url)
        return children[FileNode.canonical(url.deletingLastPathComponent())]?.first { $0.url == url }
    }

    /// The listed folders from `root` down to `item`, including `item` when it's a folder.
    public func path(to item: URL) -> [URL] {
        var path: [URL] = []
        var cursor = FileNode.canonical(item)
        guard DiskChanges.url(cursor, isAtOrUnder: root) else { return [root] }
        while cursor != root {
            switch node(for: cursor) {
            case let node?: if node.isDirectory { path.append(cursor) }
            // Gone or not listed yet: stop at the nearest folder above it.
            case nil: path = []
            }
            cursor = FileNode.canonical(cursor.deletingLastPathComponent())
        }
        return [root] + path.reversed()
    }

    public func isExpanded(_ folder: URL) -> Bool { expanded.contains(FileNode.canonical(folder)) }

    /// Asks for a folder's listing unless it has one; `refresh` keeps it current afterwards.
    public mutating func load(_ folder: URL) {
        let folder = FileNode.canonical(folder)
        if children[folder] == nil { pending.insert(folder) }
    }

    public mutating func expand(_ folder: URL) {
        let folder = FileNode.canonical(folder)
        load(folder)
        expanded.insert(folder)
    }

    /// Expands every folder between the root and `item`, so its row shows.
    public mutating func expandAncestors(of item: URL) {
        var folder = FileNode.canonical(FileNode.canonical(item).deletingLastPathComponent())
        while folder != root, DiskChanges.url(folder, isAtOrUnder: root) {
            expand(folder)
            folder = FileNode.canonical(folder.deletingLastPathComponent())
        }
    }

    public mutating func collapse(_ folder: URL) {
        expanded.remove(FileNode.canonical(folder))
    }

    public mutating func toggle(_ folder: URL) {
        isExpanded(folder) ? collapse(folder) : expand(folder)
    }

    /// Right arrow, as in Finder's list view: expands a collapsed folder, else moves into it.
    /// Returns the new selection.
    public mutating func moveRight(from selection: URL) -> URL {
        let selection = FileNode.canonical(selection)
        guard let row = rows.first(where: { $0.id == selection }), row.node.isDirectory else { return selection }
        if !row.isExpanded {
            expand(selection)
            return selection
        }
        return children[selection]?.first?.url ?? selection
    }

    /// Left arrow: collapses an expanded folder, else selects the parent folder.
    public mutating func moveLeft(from selection: URL) -> URL {
        let selection = FileNode.canonical(selection)
        if isExpanded(selection) {
            collapse(selection)
            return selection
        }
        let parent = FileNode.canonical(selection.deletingLastPathComponent())
        return parent == root || !rows.contains(where: { $0.id == parent }) ? selection : parent
    }

    /// Asks again for every loaded folder the changes touch and keeps renamed folders expanded
    /// under their new names. Old listings show until the new ones arrive.
    public mutating func refresh(_ changes: DiskChanges) {
        expanded = Set(expanded.map { changes.destination(of: $0) ?? $0 })
        pending.formUnion(changes.folders.filter { children[$0] != nil })
        for rescan in changes.rescans {
            pending.formUnion(children.keys.filter { DiskChanges.url($0, isAtOrUnder: rescan) })
            let parent = FileNode.canonical(rescan.deletingLastPathComponent())
            if children[parent] != nil { pending.insert(parent) }
        }
        // Folders now under a new name are listed fresh.
        for folder in expanded where children[folder] == nil { pending.insert(folder) }
    }

    /// Asks again for every loaded folder.
    public mutating func refreshAll() {
        pending.formUnion(children.keys)
    }

    /// The folders to list now; they stop being pending.
    public mutating func takePending() -> Set<URL> {
        defer { pending = [] }
        return pending
    }

    /// Puts listings in place, and forgets folders their parent no longer lists.
    public mutating func apply(_ listings: [URL: Result<[FileNode], any Error>]) {
        // Deepest first, so a parent's listing has the last word on its subfolders.
        for (folder, result) in listings.sorted(by: { $0.key.path.count > $1.key.path.count }) {
            switch result {
            case .success(let nodes):
                children[folder] = nodes
                failures[folder] = nil
            case .failure(let error):
                children[folder] = []
                failures[folder] = error.localizedDescription
            }
            let shown = Set((children[folder] ?? []).filter(\.isDirectory).map(\.url))
            let gone = Set(children.keys).union(expanded).filter {
                $0 != folder && FileNode.canonical($0.deletingLastPathComponent()) == folder && !shown.contains($0)
            }
            for missing in gone {
                children = children.filter { !DiskChanges.url($0.key, isAtOrUnder: missing) }
                failures = failures.filter { !DiskChanges.url($0.key, isAtOrUnder: missing) }
                expanded = expanded.filter { !DiskChanges.url($0, isAtOrUnder: missing) }
            }
        }
    }
}
