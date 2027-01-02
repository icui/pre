import Foundation
import PreFiles

/// A file or folder the command bar finds by name or path, on Mac and iPad.
public struct QuickOpenFile: Equatable, Sendable {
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
            let url = onDisk(URL(fileURLWithPath: expanded).standardizedFileURL, below: URL(fileURLWithPath: "/"))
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
                let url = onDisk(root.appendingPathComponent(relative).standardizedFileURL, below: root.standardizedFileURL)
                if url.path.hasPrefix(rootPath), let found = match(url, root: root, path: String(url.path.dropFirst(rootPath.count))) {
                    return found
                }
            }
        }
        return nil
    }

    /// `url` with each name below `base` in the letter case it has on disk, so that on a case-insensitive
    /// volume `readme.md` opens the same entry and buffer as `README.md`. Symbolic links aren't followed.
    private static func onDisk(_ url: URL, below base: URL) -> URL {
        let names = url.pathComponents, depth = base.pathComponents.count
        guard names.count > depth, names.starts(with: base.pathComponents) else { return url }
        return names.dropFirst(depth).reduce(base) { folder, name in
            let typed = folder.appendingPathComponent(name)
            guard let found = try? typed.resourceValues(forKeys: [.nameKey]).name else { return typed }
            return folder.appendingPathComponent(found)
        }
    }

    /// Files matching `query` with their `CommandRegistry` score, unsorted. `exact` comes above every
    /// scored match. Empty once the surrounding task is cancelled.
    public static func scored(_ query: String, files: [Self], exact: Self?) -> [(score: Int, file: Self)] {
        var matches: [(score: Int, file: Self)] = []
        if let exact { matches.append((Int.max, exact)) }
        guard !query.isEmpty else { return matches }
        for file in files where !(file.path == exact?.path && file.root == exact?.root) {
            if Task.isCancelled { return [] }
            guard let score = CommandRegistry.score(query, in: file.path) else { continue }
            matches.append((score, file))
        }
        return matches
    }
}

// MARK: - One project (iPad)

public extension QuickOpenFile {
    /// Every file and folder in the project, whether or not it was browsed, by the rules Find in Files
    /// uses without `git`: `.gitignore` applies, and symbolic links aren't followed. Empty when cancelled.
    @concurrent static func collect(in workspace: LocalWorkspace) async -> [Self] {
        let found = WorkspaceSearchEngine.walkFiles(root: workspace.root, respectGitignore: true)
        guard !Task.isCancelled else { return [] }
        func item(_ path: String, isFolder: Bool) -> Self {
            Self(root: workspace.root, url: FileNode.canonical(workspace.root.appending(path: path)),
                 path: isFolder ? path + "/" : path, isFolder: isFolder)
        }
        return found.files.map { item($0, isFolder: false) } + found.folders.map { item($0, isFolder: true) }
    }

    /// The item `text` names exactly, only inside the project: Files grants access to nothing else.
    static func exact(_ text: String, in workspace: LocalWorkspace) -> Self? {
        guard let found = exact(text, roots: [workspace.root], folders: true), !found.path.hasPrefix("/") else { return nil }
        let url = FileNode.canonical(workspace.root.appending(path: found.path))
        guard (try? workspace.relativePath(of: url)) != nil else { return nil }
        return Self(root: workspace.root, url: url, path: found.path, isFolder: found.isFolder)
    }

    /// The best matches for what was typed, off the main actor so typing stays smooth in a large project.
    struct Lookup: Sendable {
        public var query = ""
        public var exact: QuickOpenFile?
        public var files: [QuickOpenFile] = []

        public init() {}
    }

    /// Nil when cancelled, as when more was typed.
    @concurrent static func lookup(_ query: String, files: [Self], in workspace: LocalWorkspace,
                                   limit: Int = 200) async -> Lookup? {
        var lookup = Lookup()
        lookup.query = query
        lookup.exact = exact(query, in: workspace)
        let scored = scored(query, files: files, exact: lookup.exact)
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.file.path < $1.file.path }
        guard !Task.isCancelled else { return nil }
        lookup.files = scored.prefix(limit).map(\.file)
        return lookup
    }
}
