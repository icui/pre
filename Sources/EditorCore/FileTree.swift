import Foundation

/// One item in the workspace file explorer.
public struct FileNode: Identifiable, Hashable, Sendable {
    public var id: URL { url }
    public let url: URL
    public let name: String
    public let isDirectory: Bool

    public init(url: URL, name: String, isDirectory: Bool) {
        self.url = FileNode.canonical(url)
        self.name = name
        self.isDirectory = isDirectory
    }
}

public extension FileNode {
    /// One spelling per path: `URL` equality counts a directory's trailing slash, which
    /// `contentsOfDirectory` adds and `appending(path:)` doesn't, so every key goes through this.
    static func canonical(_ url: URL) -> URL {
        URL(filePath: url.standardizedFileURL.path(percentEncoded: false), directoryHint: .notDirectory)
    }
}

/// Lists one folder level at a time, so the explorer loads children only when a folder is
/// expanded and a large tree (`.build`, `node_modules`) costs nothing until opened.
public enum FileTree {
    /// Names never shown: Git's and Finder's metadata, and Pre's own `.pre/` (reached from the
    /// folder's context menu instead). Other dotfiles (`.gitignore`, `.github`) are shown, since
    /// an editor needs them.
    public static let excludedNames: Set<String> = [".git", ".DS_Store", PreFolder.name]

    /// Folders first, then files, each in Finder order (case-insensitive, numbers by value).
    public static func children(of folder: URL, fileManager: FileManager = .default) throws -> [FileNode] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey]
        let urls = try fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)
        let nodes = urls.compactMap { url -> FileNode? in
            let name = url.lastPathComponent
            guard !excludedNames.contains(name) else { return nil }
            let values = try? url.resourceValues(forKeys: Set(keys))
            // A package (an .app, a .bundle) opens as one item, as in Finder.
            let isDirectory = (values?.isDirectory ?? false) && !(values?.isPackage ?? false)
            return FileNode(url: url, name: name, isDirectory: isDirectory)
        }
        return sorted(nodes)
    }

    public static func sorted(_ nodes: [FileNode]) -> [FileNode] {
        nodes.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }
}

/// The explorer's expansion state, flattened into the rows to draw. The list stays a flat
/// `List` because nested `DisclosureGroup`s in a SwiftUI `List` drew stale rows after
/// collapsing and re-expanding (macOS 27.2).
public struct FileOutline: Sendable {
    public struct Row: Identifiable, Hashable, Sendable {
        public var id: URL { node.url }
        public let node: FileNode
        public let depth: Int
        public let isExpanded: Bool
    }

    public let root: URL
    public private(set) var children: [URL: [FileNode]] = [:]
    public private(set) var failures: [URL: String] = [:]
    public private(set) var expanded: Set<URL> = []
    private let list: @Sendable (URL) throws -> [FileNode]

    public init(root: URL, list: @escaping @Sendable (URL) throws -> [FileNode] = { try FileTree.children(of: $0) }) {
        self.root = FileNode.canonical(root)
        self.list = list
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

    public func isExpanded(_ folder: URL) -> Bool { expanded.contains(FileNode.canonical(folder)) }

    /// Lists a folder the first time it is expanded; disk sync (PLAN step 3) will refresh it.
    public mutating func expand(_ folder: URL) {
        let folder = FileNode.canonical(folder)
        load(folder)
        expanded.insert(folder)
    }

    public mutating func collapse(_ folder: URL) {
        let folder = FileNode.canonical(folder)
        expanded.remove(folder)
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

    private mutating func load(_ folder: URL) {
        let folder = FileNode.canonical(folder)
        guard children[folder] == nil else { return }
        do {
            children[folder] = try list(folder)
        } catch {
            children[folder] = []
            failures[folder] = error.localizedDescription
        }
    }
}
