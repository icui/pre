import CryptoKit
import Foundation

/// A buffer's unsaved text, kept on this device while it is dirty so a crash or a forced quit
/// doesn't lose it. Removed once the buffer is saved, reverted or discarded.
public struct Draft: Codable, Equatable, Sendable {
    public enum Owner: Codable, Hashable, Sendable {
        case file(path: String)
        /// An untitled buffer of the window whose main folder is `workspace`.
        case untitled(workspace: String, id: String)
    }

    public var owner: Owner
    public var text: String
    /// The untitled buffer's title.
    public var title: String?
    /// The disk revision the edits started from; nil for untitled buffers.
    public var base: DiskDigest?
    public var savedAt: Date

    public init(owner: Owner, text: String, title: String? = nil, base: DiskDigest? = nil, savedAt: Date = .now) {
        self.owner = owner
        self.text = text
        self.title = title
        self.base = base
        self.savedAt = savedAt
    }
}

/// One JSON file per draft in Application Support (`Drafts/`), named by a hash of its owner.
public struct DraftStore: Sendable {
    public let folder: URL

    public init(folder: URL = AppSupport.folder().appending(path: "Drafts", directoryHint: .isDirectory)) {
        self.folder = folder
    }

    public func save(_ draft: Draft) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(draft)
        try data.write(to: url(for: draft.owner), options: [.atomic, .completeFileProtection])
    }

    public func remove(_ owner: Draft.Owner) {
        try? FileManager.default.removeItem(at: url(for: owner))
    }

    public func draft(for owner: Draft.Owner) -> Draft? {
        guard let data = try? Data(contentsOf: url(for: owner)),
              let draft = try? JSONDecoder().decode(Draft.self, from: data), draft.owner == owner else { return nil }
        return draft
    }

    public func all() -> [Draft] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.compactMap { url in
            (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(Draft.self, from: $0) }
        }
    }

    func url(for owner: Draft.Owner) -> URL {
        let key = switch owner {
        case let .file(path): "file\n\(path)"
        case let .untitled(workspace, id): "untitled\n\(workspace)\n\(id)"
        }
        let name = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return folder.appending(path: "\(name).json")
    }
}
