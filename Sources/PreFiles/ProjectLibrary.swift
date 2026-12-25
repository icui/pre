import Foundation
import PreCore

/// Where a project's folder lives.
public enum ProjectLocation: Hashable, Codable, Sendable {
    /// A folder in the app's own Documents (On My iPad › Pre in Files), found by its name.
    case appManaged(name: String)
    /// A folder chosen in Files, reopened through its bookmark.
    case external(bookmark: Data)
}

public struct Project: Identifiable, Hashable, Codable, Sendable {
    public let id: Identity<Workspace>
    public var name: String
    public var location: ProjectLocation
    /// The execution host this device runs the project's tasks and terminals on.
    public var runHost: UUID?

    public var isAppManaged: Bool {
        if case .appManaged = location { return true }
        return false
    }
}

/// The project and file to reopen at launch.
public struct OpenedPlace: Hashable, Codable, Sendable {
    public var project: Identity<Workspace>
    public var file: RelativePath?

    public init(project: Identity<Workspace>, file: RelativePath?) {
        self.project = project
        self.file = file
    }
}

public enum ProjectAccessError: LocalizedError, Equatable, Sendable {
    /// The bookmark no longer resolves, or the folder can't be read: access was revoked, the
    /// provider was removed, or the folder was moved where the bookmark can't follow.
    case accessLost(name: String)
    /// An app-managed folder that has since been deleted or renamed in Files.
    case missing(name: String)
    case unknownProject
    case invalidName(String)
    case alreadyExists(String)

    public var errorDescription: String? {
        switch self {
        case .accessLost(let name): "Pre can no longer open “\(name)”. Choose the folder again in Files."
        case .missing(let name): "“\(name)” is no longer in Pre’s folder."
        case .unknownProject: "This project is no longer in the list."
        case .invalidName(let name): "“\(name)” can’t be used as a folder name."
        case .alreadyExists(let name): "A folder named “\(name)” already exists."
        }
    }
}

/// An open project folder. Holds the folder's security scope until released, so every read
/// and write in the workspace happens while access is granted.
public final class ProjectFolder: @unchecked Sendable {
    public let workspace: LocalWorkspace
    private let scopedURL: URL?

    init(workspace: LocalWorkspace, scopedURL: URL?) {
        self.workspace = workspace
        self.scopedURL = scopedURL
    }

    deinit { scopedURL?.stopAccessingSecurityScopedResource() }
}

/// The projects this device knows about: every folder in the app's Documents, plus folders
/// chosen in Files and kept by bookmark. Each keeps a stable workspace identity across launches.
public struct ProjectLibrary: Sendable {
    public let documents: URL
    public let listURL: URL
    public private(set) var projects: [Project] = []
    public var lastOpened: OpenedPlace?

    private struct Stored: Codable {
        var projects: [Project]
        var lastOpened: OpenedPlace?
    }

    /// Loads the saved list, then picks up folders added to or removed from Documents in Files.
    /// A missing list starts empty; an unreadable one is replaced on the next save.
    public init(documents: URL, listURL: URL, fileManager: FileManager = .default) {
        self.documents = FileNode.canonical(documents)
        self.listURL = listURL
        if let data = try? Data(contentsOf: listURL), let stored = try? JSONDecoder().decode(Stored.self, from: data) {
            projects = stored.projects
            lastOpened = stored.lastOpened
        }
        reconcile(fileManager: fileManager)
    }

    public func save() throws {
        try FileManager.default.createDirectory(at: listURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(Stored(projects: projects, lastOpened: lastOpened)).write(to: listURL, options: .atomic)
    }

    public func project(_ id: Identity<Workspace>) -> Project? {
        projects.first { $0.id == id }
    }

    /// Documents is the source of truth for app-managed projects: a folder added in Files
    /// appears, and one deleted or renamed there drops out (a rename comes back as new).
    public mutating func reconcile(fileManager: FileManager = .default) {
        let names = Set(((try? FileTree.children(of: documents, fileManager: fileManager)) ?? [])
            .filter(\.isDirectory).map(\.name))
        projects.removeAll { project in
            if case .appManaged(let name) = project.location { return !names.contains(name) }
            return false
        }
        let known = Set(projects.compactMap { project -> String? in
            if case .appManaged(let name) = project.location { return name }
            return nil
        })
        for name in names.subtracting(known) {
            projects.append(Project(id: .init(), name: name, location: .appManaged(name: name)))
        }
        sort()
    }

    /// Creates an empty folder in Documents and adds it.
    @discardableResult
    public mutating func createProject(named rawName: String, fileManager: FileManager = .default) throws -> Project {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"), !name.contains(":") else {
            throw ProjectAccessError.invalidName(rawName)
        }
        let folder = documents.appending(path: name, directoryHint: .isDirectory)
        guard !fileManager.fileExists(atPath: folder.path) else { throw ProjectAccessError.alreadyExists(name) }
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        let project = Project(id: .init(), name: name, location: .appManaged(name: name))
        projects.append(project)
        sort()
        return project
    }

    /// Adds a folder chosen in Files, or returns the existing project for the same folder.
    /// `url` must still carry the picker's security scope.
    @discardableResult
    public mutating func addFolder(_ url: URL) throws -> Project {
        let folder = FileNode.canonical(url)
        if folder == documents || DiskPath.isAtOrUnder(folder, documents) {
            // Pre's own folder (or one inside it) is already listed as app-managed.
            if let name = FileNode.relativePath(of: folder, from: documents)?.split(separator: "/").first,
               let existing = projects.first(where: { $0.location == .appManaged(name: String(name)) }) {
                return existing
            }
        }
        if let existing = projects.first(where: { resolvedURL(of: $0) == folder }) { return existing }
        let project = Project(id: .init(), name: url.lastPathComponent, location: .external(bookmark: try Self.bookmark(for: url)))
        projects.append(project)
        sort()
        return project
    }

    /// Points a project whose access was lost at a newly chosen folder, keeping its identity.
    public mutating func reconnect(_ id: Identity<Workspace>, to url: URL) throws {
        guard let index = projects.firstIndex(where: { $0.id == id }) else { throw ProjectAccessError.unknownProject }
        projects[index].location = .external(bookmark: try Self.bookmark(for: url))
        projects[index].name = url.lastPathComponent
        sort()
    }

    public mutating func setRunHost(_ host: UUID?, for id: Identity<Workspace>) {
        guard let index = projects.firstIndex(where: { $0.id == id }) else { return }
        projects[index].runHost = host
    }

    /// Removes a Files folder from the list; its contents are untouched.
    public mutating func remove(_ id: Identity<Workspace>) {
        projects.removeAll { $0.id == id && !$0.isAppManaged }
        if lastOpened?.project == id { lastOpened = nil }
    }

    /// Resolves the folder and starts access. A stale bookmark is refreshed in place (save
    /// afterwards). Access counts as lost unless the folder can actually be listed.
    public mutating func open(_ id: Identity<Workspace>, fileManager: FileManager = .default) throws -> ProjectFolder {
        guard let index = projects.firstIndex(where: { $0.id == id }) else { throw ProjectAccessError.unknownProject }
        let project = projects[index]
        switch project.location {
        case .appManaged(let name):
            let url = documents.appending(path: name, directoryHint: .isDirectory)
            guard Self.canList(url, fileManager: fileManager) else { throw ProjectAccessError.missing(name: name) }
            return ProjectFolder(workspace: LocalWorkspace(path: url.path, id: id), scopedURL: nil)
        case .external(let bookmark):
            var isStale = false
            guard let url = try? URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil,
                                     bookmarkDataIsStale: &isStale) else {
                throw ProjectAccessError.accessLost(name: project.name)
            }
            let scoped = url.startAccessingSecurityScopedResource()
            guard Self.canList(url, fileManager: fileManager) else {
                if scoped { url.stopAccessingSecurityScopedResource() }
                throw ProjectAccessError.accessLost(name: project.name)
            }
            if isStale, let fresh = try? Self.bookmark(for: url) {
                projects[index].location = .external(bookmark: fresh)
            }
            return ProjectFolder(workspace: LocalWorkspace(path: url.path, id: id), scopedURL: scoped ? url : nil)
        }
    }

    private func resolvedURL(of project: Project) -> URL? {
        guard case .external(let bookmark) = project.location else { return nil }
        var isStale = false
        return (try? URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &isStale))
            .map(FileNode.canonical)
    }

    private mutating func sort() {
        projects.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func bookmark(for url: URL) throws -> Data {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    static func canList(_ url: URL, fileManager: FileManager) -> Bool {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else { return false }
        return (try? fileManager.contentsOfDirectory(atPath: url.path)) != nil
    }
}

enum DiskPath {
    static func isAtOrUnder(_ url: URL, _ folder: URL) -> Bool {
        url == folder || url.path.hasPrefix(folder.path + "/")
    }
}
