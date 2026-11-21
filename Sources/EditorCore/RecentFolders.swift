import Foundation

/// The folders behind File › Open Recent, most recent first. Stored as paths so the list
/// survives in user defaults; the app is unsandboxed, so no security-scoped bookmarks.
public struct RecentFolders: Equatable, Sendable {
    public static let defaultLimit = 10

    public private(set) var urls: [URL]
    public let limit: Int

    public init(paths: [String] = [], limit: Int = RecentFolders.defaultLimit) {
        self.limit = limit
        var seen = Set<String>()
        urls = paths.map { URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL }
            .filter { seen.insert($0.path).inserted }
        urls = Array(urls.prefix(limit))
    }

    public var paths: [String] { urls.map(\.path) }

    /// Moves `url` to the front, dropping an older copy and anything past the limit.
    public mutating func note(_ url: URL) {
        let url = url.standardizedFileURL
        urls.removeAll { $0.path == url.path }
        urls.insert(url, at: 0)
        if urls.count > limit { urls.removeLast(urls.count - limit) }
    }

    public mutating func remove(_ url: URL) {
        let path = url.standardizedFileURL.path
        urls.removeAll { $0.path == path }
    }

    /// Drops folders that no longer exist, so the menu never offers a dead entry.
    public mutating func removeMissing(fileManager: FileManager = .default) {
        urls.removeAll { url in
            var isDirectory: ObjCBool = false
            return !fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) || !isDirectory.boolValue
        }
    }

    public mutating func clear() { urls.removeAll() }
}
