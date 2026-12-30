import Foundation
import PreCore
import PreExecution

/// A file in a commit made on a host that also differs from the last commit here, or did when it was last synced.
/// Versions are "mode hash", as `HostFile.version` names them, with mode 000000 for no file.
public struct SyncedFile: Equatable, Sendable {
    public let path: String
    /// What both sides last had.
    public let base: String
    public let here: String
    /// The host's version, or the commit's.
    public let there: String

    public enum Outcome: Equatable, Sendable {
        /// The file here stays: it's the same, or has everything the other one has.
        case asIs
        /// The file here has nothing of its own, so it becomes the commit's.
        case committed
        case merged(Data, mode: String)
    }

    public static let missing = "000000 " + String(repeating: "0", count: 40)

    public init(path: String, base: String?, here: String?, there: String?) {
        self.path = path
        self.base = base ?? Self.missing
        self.here = here ?? Self.missing
        self.there = there ?? Self.missing
    }

    public static func isMissing(_ version: String) -> Bool { version.hasPrefix("000000") }

    /// What happens to the file here when no contents have to be merged, else nil.
    public var simpleOutcome: Outcome? {
        if here == there || there == base { return .asIs }
        return here == base ? .committed : nil
    }

    /// The blobs a merge reads, or none when one side has no ordinary file to merge.
    public var blobs: Set<String> {
        let parts = [base, here, there].map { $0.split(separator: " ") }
        guard parts.allSatisfy({ $0.count == 2 && ["100644", "100755"].contains($0[0]) }) else { return [] }
        return Set(parts.map { String($0[1]) })
    }

    /// What happens to the file here, or nil when both sides changed it in ways that can't be merged.
    public func outcome(_ contents: [String: Data]) -> Outcome? {
        if let simpleOutcome { return simpleOutcome }
        guard !blobs.isEmpty else { return nil }
        let parts = [base, here, there].map { $0.split(separator: " ").map(String.init) }
        let mode = parts[1][0] == parts[0][0] ? parts[2][0] : parts[1][0]
        let data = parts.compactMap { contents[$0[1]] }
        guard data.count == 3 else { return nil }
        // One side may have changed only the permissions.
        if data[1] == data[0] || data[1] == data[2] { return .merged(data[2], mode: mode) }
        if data[2] == data[0] { return .merged(data[1], mode: mode) }
        let texts = data.compactMap { $0.count <= WorktreeChanges.maxFileBytes && !$0.contains(0) ? String(data: $0, encoding: .utf8) : nil }
        guard texts.count == 3 else { return nil }
        let merge = ThreeWayMerge(base: texts[0], mine: texts[1], theirs: texts[2])
        return merge.hasConflicts ? nil : .merged(Data(merge.text().utf8), mode: mode)
    }
}

/// What a file here becomes as the branch moves to the commit.
public struct SettledFile: Equatable, Sendable {
    public let path: String
    /// The last commit's version here, and the new one's.
    public let head: String
    public let there: String
    public let outcome: SyncedFile.Outcome

    public init(path: String, head: String?, there: String?, outcome: SyncedFile.Outcome) {
        self.path = path
        self.head = head ?? SyncedFile.missing
        self.there = there ?? SyncedFile.missing
        self.outcome = outcome
    }
}

/// Files about to be written, which are put back exactly as they were if that can't be finished.
public enum FileBackup {
    /// `body` gets a private folder, removed afterwards.
    public static func protecting(_ paths: [String], in root: URL, isolation: isolated (any Actor)? = #isolation,
                                  _ body: (URL) async throws -> Void) async throws {
        let folder = try copy(paths, in: root)
        do { try await body(folder) } catch { throw restore(paths, in: root, from: folder) ?? error }
        try? FileManager.default.removeItem(at: folder)
    }

    public static func protecting(_ paths: [String], in root: URL, _ body: () throws -> Void) throws {
        let folder = try copy(paths, in: root)
        do { try body() } catch { throw restore(paths, in: root, from: folder) ?? error }
        try? FileManager.default.removeItem(at: folder)
    }

    private static func copy(_ paths: [String], in root: URL) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "pre-backup-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        do {
            for (index, path) in paths.enumerated() {
                let file = root.appending(path: path)
                guard !WorktreeFiles.isDirectory(file.path) else { throw GitSnapshot.Failure.refused("\(path) is a folder here. Move it away first.") }
                if WorktreeFiles.exists(file.path) { try FileManager.default.copyItem(at: file, to: folder.appending(path: "\(index)")) }
            }
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        return folder
    }

    /// Returns why it couldn't put every file back. The copies then stay.
    private static func restore(_ paths: [String], in root: URL, from folder: URL) -> (any Error)? {
        do {
            for (index, path) in paths.enumerated() {
                let file = root.appending(path: path), copy = folder.appending(path: "\(index)")
                try remove(file)
                guard WorktreeFiles.exists(copy.path) else { continue }
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: copy, to: file)
            }
            try? FileManager.default.removeItem(at: folder)
            return nil
        } catch {
            return GitSnapshot.Failure.refused("Some files couldn’t be put back as they were. Copies are in \(folder.path). \(error.localizedDescription)")
        }
    }

    public static func remove(_ file: URL) throws {
        if WorktreeFiles.exists(file.path) { try FileManager.default.removeItem(at: file) }
    }
}
