import Foundation

public struct QuickOpenFile: Sendable {
    public let root: URL
    public let url: URL
    public let path: String
    public var isFolder = false

    /// Files under `roots`, and their folders too when `folders` is true. Their URLs start with the root as given, not
    /// where a symbolic link leads, so they match open files.
    public static func collect(_ roots: [URL], folders: Bool = false) -> [Self] {
        var files: [Self] = []
        for root in roots {
            let resolved = root.resolvingSymlinksInPath().standardizedFileURL
            guard let walker = FileManager.default.enumerator(at: resolved, includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
                                                              options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in walker {
                if Task.isCancelled { return [] }
                let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey])
                let path = url.pathComponents.suffix(walker.level).joined(separator: "/")
                if values?.isRegularFile == true {
                    files.append(Self(root: root, url: root.appending(path: path, directoryHint: .notDirectory), path: path))
                } else if folders, values?.isDirectory == true {
                    files.append(Self(root: root, url: root.appending(path: path, directoryHint: .isDirectory), path: path + "/", isFolder: true))
                }
            }
        }
        return files
    }

    /// The file (or, with `folders`, folder) named exactly by `text`: relative to a root,
    /// prefixed with a root's name, or an absolute or `~/…` path anywhere on disk. Checked
    /// directly, so it doesn't wait for `collect`. Pasted quotes, backslash-escaped spaces and
    /// trailing newlines are accepted. A path outside every root gets its full path as `path`.
    public static func exact(_ text: String, roots: [URL], folders: Bool = false) -> Self? {
        var query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.count > 1, let quote = query.first, "\"'".contains(quote), query.last == quote {
            query = String(query.dropFirst().dropLast())
        }
        query = query.replacingOccurrences(of: "\\ ", with: " ")
        guard !query.isEmpty else { return nil }
        func match(_ url: URL, root: URL, path: String) -> Self? {
            var isDirectory: ObjCBool = false
            guard !path.isEmpty, FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return nil }
            if !isDirectory.boolValue { return Self(root: root, url: url, path: path) }
            guard folders else { return nil }
            return Self(root: root, url: url, path: path.hasSuffix("/") ? path : path + "/", isFolder: true)
        }
        let expanded = (query as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") {
            let url = URL(fileURLWithPath: expanded).standardizedFileURL
            // A lone `/` browses commands in the command bar, so the disk root never matches.
            guard url.path != "/" else { return nil }
            let resolved = url.resolvingSymlinksInPath().path
            for root in roots {
                let rootPath = root.resolvingSymlinksInPath().standardizedFileURL.path + "/"
                if resolved.hasPrefix(rootPath) {
                    return match(url, root: root, path: String(resolved.dropFirst(rootPath.count)))
                }
            }
            return match(url, root: url.deletingLastPathComponent(), path: url.path)
        }
        for root in roots {
            var relatives = [query]
            let name = root.lastPathComponent + "/"
            if query.hasPrefix(name) { relatives.append(String(query.dropFirst(name.count))) }
            let rootPath = root.standardizedFileURL.path + "/"
            for relative in relatives {
                let url = root.appendingPathComponent(relative).standardizedFileURL
                if url.path.hasPrefix(rootPath), let found = match(url, root: root, path: String(url.path.dropFirst(rootPath.count))) {
                    return found
                }
            }
        }
        return nil
    }
}
