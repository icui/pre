import Foundation

/// One item in the workspace file explorer.
public struct FileNode: Identifiable, Hashable, Sendable {
    public var id: URL { url }
    public let url: URL
    public let name: String
    public let isDirectory: Bool
    /// Only iPad listings look this up; `.local` elsewhere.
    public var availability = FileAvailability.local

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

    /// The path of `url` below `root` (`Sources/App.swift`), nil when it is `root` itself or
    /// outside it. Purely lexical: no symbolic links are resolved.
    static func relativePath(of url: URL, from root: URL) -> String? {
        let target = canonical(url)
        let base = canonical(root)
        guard target != base else { return nil }
        if base.path == "/" {
            return target.path.hasPrefix("/") ? String(target.path.dropFirst()) : nil
        }
        let prefix = base.path + "/"
        guard target.path.hasPrefix(prefix) else { return nil }
        return String(target.path.dropFirst(prefix.count))
    }
}

/// Lists one folder level at a time, so the explorer loads children only when a folder is
/// expanded and a large tree (`.build`, `node_modules`) costs nothing until opened.
public enum FileTree {
    /// Names never shown: Git's and Finder's metadata, and Pre's own `.pre/` (`PreFolder`) (reached from the
    /// folder's context menu instead). Other dotfiles (`.gitignore`, `.github`) are shown, since
    /// an editor needs them.
    public static let excludedNames: Set<String> = [".git", ".DS_Store", ".pre"]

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
