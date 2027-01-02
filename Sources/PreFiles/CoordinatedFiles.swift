import Foundation

/// Whether a file's contents are on this device.
public enum FileAvailability: Hashable, Sendable {
    case local
    /// A cloud file (iCloud Drive) whose contents haven't been downloaded.
    case notDownloaded
}

public enum CoordinatedFileError: LocalizedError, Equatable, Sendable {
    /// The file changed since it was read; saving would overwrite someone else's edit.
    case changedOnDisk(name: String)
    /// The file exists but its current contents can't be read, so it can't be safely replaced.
    case unreadable(name: String)

    public var errorDescription: String? {
        switch self {
        case .changedOnDisk(let name): "“\(name)” changed since you opened it."
        case .unreadable(let name): "“\(name)” can’t be read right now, so it was left unchanged."
        }
    }
}

/// Reads, writes and lists through `NSFileCoordinator`, so file providers (iCloud Drive and
/// others in Files) see each access and other apps' writes don't interleave with Pre's.
/// Synchronous: call off the main actor, since a provider may download before returning.
public enum CoordinatedFiles {
    public static func searchData(_ url: URL) throws -> Data {
        #if os(iOS)
        guard availability(of: url) == .local else {
            throw CoordinatedFileError.unreadable(name: url.lastPathComponent)
        }
        return try coordinate(reading: url) { try Data(contentsOf: $0) }
        #else
        return try Data(contentsOf: url, options: .mappedIfSafe)
        #endif
    }

    public static func read(_ url: URL) throws -> DiskText {
        try coordinate(reading: url) { try TextFile.read($0) }
    }

    public static func children(of folder: URL, in workspace: LocalWorkspace) throws -> [FileNode] {
        try coordinate(reading: folder) { _ in try workspace.children(of: folder, in: workspace.id) }.map { node in
            var node = node
            node.availability = availability(of: node.url)
            return node
        }
    }

    /// Writes atomically, refusing when the file no longer matches `expected` (the digest it had
    /// when read). Pass nil to create a new file. On any failure the file is left as it was.
    @discardableResult
    public static func write(_ text: String, format: TextFormat, to url: URL,
                             replacing expected: DiskDigest?) throws -> DiskDigest {
        var coordinationError: NSError?
        var result: Result<DiskDigest, Error> = .failure(CocoaError(.fileWriteUnknown))
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: .forReplacing,
                                                         error: &coordinationError) { target in
            result = Result {
                let name = target.lastPathComponent
                if let expected, FileManager.default.fileExists(atPath: target.path) {
                    guard let current = TextFile.digest(of: target) else { throw CoordinatedFileError.unreadable(name: name) }
                    guard current == expected else { throw CoordinatedFileError.changedOnDisk(name: name) }
                }
                return try TextFile.write(text, format: format, to: target)
            }
        }
        if let coordinationError { throw coordinationError }
        return try result.get()
    }

    public static func availability(of url: URL) -> FileAvailability {
        let values = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
        guard values?.isUbiquitousItem == true, let status = values?.ubiquitousItemDownloadingStatus else { return .local }
        return status == .current ? .local : .notDownloaded
    }

    /// Asks the provider to fetch a cloud file; it becomes `.local` once downloaded.
    public static func startDownloading(_ url: URL) throws {
        try FileManager.default.startDownloadingUbiquitousItem(at: url)
    }

    private static func coordinate<T>(reading url: URL, _ body: (URL) throws -> T) throws -> T {
        var coordinationError: NSError?
        var result: Result<T, Error> = .failure(CocoaError(.fileReadUnknown))
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: url, options: [], error: &coordinationError) { target in
            result = Result { try body(target) }
        }
        if let coordinationError { throw coordinationError }
        return try result.get()
    }
}
