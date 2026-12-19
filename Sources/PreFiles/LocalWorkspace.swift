import Foundation
import PreCore

/// What a person may do with a local file. File access is separate from execution:
/// `ExecutionService.capabilities` says which runs a host offers, and neither implies the other.
public struct FileAccess: OptionSet, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let read = FileAccess(rawValue: 1 << 0)
    public static let write = FileAccess(rawValue: 1 << 1)
}

public enum LocalWorkspaceError: LocalizedError, Equatable, Sendable {
    /// The request named a workspace other than this one.
    case wrongWorkspace
    /// Not a `file:` URL, so not a folder on this device.
    case notLocal(String)
    /// The path leaves the folder, lexically or through a symbolic link.
    case outsideRoot(String)

    public var errorDescription: String? {
        switch self {
        case .wrongWorkspace: "This request is for a different workspace."
        case .notLocal(let url): "“\(url)” isn’t a folder on this Mac."
        case .outsideRoot(let path): "“\(path)” is outside the workspace folder."
        }
    }
}

/// A folder on this device, browsed and checked without any execution service, server or
/// process runner. Its identity is created when the folder opens and never depends on where
/// runs execute, so choosing an execution host can't change it.
public struct LocalWorkspace: Sendable {
    public let id: Identity<Workspace>
    public let root: URL

    public init(root: URL, id: Identity<Workspace> = .init()) throws {
        guard root.isFileURL else { throw LocalWorkspaceError.notLocal(root.absoluteString) }
        self.root = FileNode.canonical(root)
        self.id = id
    }

    /// A file system path is always local.
    public init(path: String, id: Identity<Workspace> = .init()) {
        root = FileNode.canonical(URL(filePath: path, directoryHint: .isDirectory))
        self.id = id
    }

    /// `path` under the root, or the root itself when nil.
    public func url(for path: RelativePath?) -> URL {
        guard let path else { return root }
        return FileNode.canonical(root.appending(path: path.value, directoryHint: .notDirectory))
    }

    /// The path of `url` inside the root, nil for the root itself. Rejects URLs that aren't local
    /// and any that leave the root, including through a symbolic link that resolves outside it.
    public func relativePath(of url: URL) throws -> RelativePath? {
        guard url.isFileURL else { throw LocalWorkspaceError.notLocal(url.absoluteString) }
        let target = FileNode.canonical(url)
        if target == root { return nil }
        guard let relative = FileNode.relativePath(of: target, from: root),
              let path = try? RelativePath(relative) else {
            throw LocalWorkspaceError.outsideRoot(target.path)
        }
        let resolvedRoot = FileNode.canonical(root.resolvingSymlinksInPath())
        let resolved = FileNode.canonical(target.resolvingSymlinksInPath())
        guard resolved == resolvedRoot || FileNode.relativePath(of: resolved, from: resolvedRoot) != nil else {
            throw LocalWorkspaceError.outsideRoot(target.path)
        }
        return path
    }

    /// One folder level, as the explorer shows it. Errors from the file system (a missing or
    /// unreadable folder) pass through unchanged.
    public func children(of folder: URL, in workspace: Identity<Workspace>,
                         fileManager: FileManager = .default) throws -> [FileNode] {
        try check(workspace)
        return try FileTree.children(of: url(for: relativePath(of: folder)), fileManager: fileManager)
    }

    /// Whether the item can be read and written right now, from its file permissions alone.
    public func access(to item: URL, in workspace: Identity<Workspace>,
                       fileManager: FileManager = .default) throws -> FileAccess {
        try check(workspace)
        let path = url(for: try relativePath(of: item)).path
        var access: FileAccess = []
        if fileManager.isReadableFile(atPath: path) { access.insert(.read) }
        if fileManager.isWritableFile(atPath: path) { access.insert(.write) }
        return access
    }

    private func check(_ workspace: Identity<Workspace>) throws {
        guard workspace == id else { throw LocalWorkspaceError.wrongWorkspace }
    }
}
