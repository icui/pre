import EditorCore
import Foundation

/// A temporary copy of a host's binary file, because PDF and Quick Look previews need a file. It has
/// the file's own name, and is deleted with the last reference to it.
final class HostFileCopy: Equatable, Sendable {
    let url: URL

    /// Emptied when the app first needs it, of copies left by a crash or by quitting.
    private static let folder: URL = {
        let name = "\(Bundle.main.bundleIdentifier ?? "Pre")-host-files"
        let folder = FileManager.default.temporaryDirectory.appending(path: name, directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: folder)
        return folder
    }()

    init(name: String) throws {
        let own = Self.folder.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        url = own.appending(path: name, directoryHint: .notDirectory)
        try Data().write(to: url, options: .withoutOverwriting)
    }

    deinit { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

    static func == (a: HostFileCopy, b: HostFileCopy) -> Bool { a === b }
}

extension SmartEntry.RemoteDiff {
    /// Opens as a preview of the whole file rather than as text.
    var isBinaryPreview: Bool { FilePreviewCatalog.builtIn.isBinaryPreviewFile(URL(filePath: path)) }
}
