import Foundation

/// Single-item actions from a provider-backed project. Coordinate the directory
/// containing both names, and never fall back to permanent deletion.
public enum ProjectFileAction: String, Sendable, Identifiable {
    case file = "New File"
    case folder = "New Folder"
    case rename = "Rename"
    case duplicate = "Duplicate"
    case trash = "Move to Trash"

    public var id: Self { self }

    public func perform(at url: URL, name: String, in workspace: LocalWorkspace) throws -> URL {
        let creating = self == .file || self == .folder
        let parent = creating ? url : url.deletingLastPathComponent()
        guard try workspace.relativePath(of: url) != nil || creating else {
            throw FileOperationError.cannotModifyRoot
        }
        if creating { _ = try FileOperations.validateName(name, allowSubpaths: false).get() }
        var error: NSError?
        var result: Result<URL, Error> = .failure(CocoaError(.fileWriteUnknown))
        NSFileCoordinator().coordinate(writingItemAt: parent, options: [], error: &error) { directory in
            result = Result {
                _ = try workspace.relativePath(of: directory)
                let source = directory.appending(path: url.lastPathComponent)
                switch self {
                case .file: return try FileOperations.createFile(named: name, in: directory).url
                case .folder: return try FileOperations.createFolder(named: name, in: directory).url
                case .rename: return try FileOperations.rename(from: source, to: name)
                case .duplicate: return try FileOperations.duplicate(at: source)
                case .trash: return try FileOperations.moveToTrash(at: source)
                }
            }
        }
        if let error { throw error }
        return try result.get()
    }
}
