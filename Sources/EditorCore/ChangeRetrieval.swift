import Foundation
import PreCore
import PreExecution
import CryptoKit

/// A cumulative review advances each selected path independently. A run's original
/// comparison stays immutable, even when the retained copy changes again.
public struct ChangeRetrieval: Sendable {
    struct Receipt: Codable, Equatable, Sendable {
        let version: WorktreeChanges.File
        let revision: String
        let position: Int
    }
    public struct Item: Identifiable, Sendable {
        public var id: String { change.path }
        public let change: RunFileChange
        /// Why it can't be applied.
        public let warning: String?
        /// Applying it discards local edits.
        public let caution: String?
        public let modeChange: String?
        let permissions: Int?
        let executable: Bool
        let current: Data?
        let output: Data?
        let version: WorktreeChanges.File

        /// The retrieved version as `HostFile.version` names it.
        var hostVersion: String { ChangeRetrieval.hostVersion(version) }
    }

    private static func hostVersion(_ version: WorktreeChanges.File) -> String {
        hostVersion(version.after, executable: version.afterExecutable)
    }

    private static func hostVersion(_ after: Data?, executable: Bool) -> String {
        guard let after else { return "000000 " + String(repeating: "0", count: 40) }
        let blob = Insecure.SHA1.hash(data: Data("blob \(after.count)\0".utf8) + after).map { String(format: "%02x", $0) }.joined()
        return (executable ? "100755 " : "100644 ") + blob
    }

    public let result: WorktreeChanges
    public private(set) var items: [Item] = []
    private let root: URL
    private let ledger: URL
    private let position: Int
    /// Files that may hold secrets, which the person chose to copy anyway.
    private let approved: Set<String>
    private var receipts: [String: Receipt]

    private static func load(_ url: URL) throws -> [String: Receipt] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        return try JSONDecoder().decode([String: Receipt].self, from: Data(contentsOf: url))
    }

    private struct LocalFile: Equatable {
        let data: Data
        let permissions: Int
        var executable: Bool { permissions & 0o100 != 0 }
    }

    private static func isAllowed(_ path: String, _ approved: Set<String>) -> Bool {
        WorktreeChanges.isSafe(path) && (approved.contains(path) || !WorktreeChanges.looksSecret(path))
    }

    private static func read(_ path: String, root: URL, approved: Set<String>) throws -> LocalFile? {
        guard isAllowed(path, approved) else { throw GitSnapshot.Failure.refused("Unsafe path.") }
        var url = root
        let components = path.components(separatedBy: "/")
        for (i, name) in components.enumerated() {
            url.appendPathComponent(name)
            if !WorktreeFiles.exists(url.path) { return nil }
            if i == components.count - 1, WorktreeFiles.isRegular(url.path),
               (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max) <= 1 << 20 {
                let data = try Data(contentsOf: url)
                if !data.contains(0), String(data: data, encoding: .utf8) != nil,
                   let permissions = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int {
                    return LocalFile(data: data, permissions: permissions)
                }
            }
            guard WorktreeFiles.isDirectory(url.path), i < components.count - 1,
                  !WorktreeFiles.exists(url.appendingPathComponent(".git").path) else {
                throw GitSnapshot.Failure.refused("Cannot safely replace \(path).")
            }
        }
        return nil
    }

    /// The listed files that still have something to retrieve: neither the same here nor accepted before.
    public static func remaining(_ list: HostChangeList, root: URL, key: String, storage: URL) -> [HostChangeList.Entry] {
        let receipts = (try? load(ledger(key, list.baseline, in: storage))) ?? [:]
        return list.entries.filter { entry in
            if let receipt = receipts[entry.path], hostVersion(receipt.version) == entry.after { return false }
            guard let local = try? read(entry.path, root: root, approved: [entry.path]) else {
                // Missing here, or something `read` refuses, which stays listed.
                return !entry.after.hasPrefix("000000") || WorktreeFiles.exists(root.appendingPathComponent(entry.path).path)
            }
            return hostVersion(local.data, executable: local.executable) != entry.after
        }
    }

    /// A folder for each `key`, with a file for each baseline.
    private static func ledger(_ key: String, _ baseline: String, in storage: URL) -> URL {
        ledgers(key, in: storage).appendingPathComponent(digest(baseline))
    }

    private static func ledgers(_ key: String, in storage: URL) -> URL { storage.appendingPathComponent(digest(key)) }

    private static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Offer `paths` again although they were accepted before.
    public static func forget(_ paths: Set<String>, key: String, storage: URL) throws {
        let folder = ledgers(key, in: storage)
        for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            let receipts = try load(file), kept = receipts.filter { !paths.contains($0.key) }
            if kept.count < receipts.count { try JSONEncoder().encode(kept).write(to: file, options: .atomic) }
        }
    }

    /// The file here as `HostFile.version` names it. Throws unless the host could send it back:
    /// a text file up to 1 MB that doesn't look secret.
    public static func movableVersion(_ path: String, root: URL) throws -> String {
        let local = try read(path, root: root, approved: [])
        if let local, GitBaselines.holdsPrivateKey(String(decoding: local.data, as: UTF8.self)) {
            throw GitSnapshot.Failure.refused("\(path) contains a private key.")
        }
        return hostVersion(local?.data, executable: local?.executable ?? false)
    }

    /// `isPartial`: `result` holds only some of the changed files, so a missing one says nothing.
    /// With `offersTheirs`, a file that can't be merged may be applied as it is there, with a caution.
    public init(result: WorktreeChanges, root: URL, drafts: [String: Data], key: String, position: Int, offersTheirs: Bool = false,
                approved: Set<String> = [], isPartial: Bool = false,
                storage: URL = HostProjectIDs.defaultURL().deletingLastPathComponent().appendingPathComponent("Retrieval")) throws {
        self.result = result
        self.root = root
        self.position = position
        self.approved = approved
        ledger = Self.ledger(key, result.baseline, in: storage)
        receipts = try Self.load(ledger)
        var files = result.files
        // Only a complete diff proves that an absent path returned to baseline.
        if result.skipped == 0, !isPartial {
            for (path, receipt) in receipts where files[path] == nil {
                files[path] = .init(before: receipt.version.before, after: receipt.version.before,
                                    beforeExecutable: receipt.version.beforeExecutable, afterExecutable: receipt.version.beforeExecutable)
            }
        }
        for path in files.keys.sorted() {
            guard let file = files[path], Self.isAllowed(path, approved) else { continue }
            let prior = receipts[path]
            if let prior, prior.position > position || prior.revision == result.revision { continue }
            let base = prior == nil ? file.before : prior?.version.after
            let baseExecutable = prior?.version.afterExecutable ?? file.beforeExecutable
            guard base != file.after || baseExecutable != file.afterExecutable else { continue }
            var blocked: String?, conflict: String?
            var local: LocalFile?
            do { local = try Self.read(path, root: root, approved: approved) }
            catch { blocked = error.localizedDescription }
            var current = local?.data
            let localExecutable = local?.executable ?? false
            var executable = baseExecutable == file.afterExecutable && base != nil ? localExecutable : file.afterExecutable
            if local != nil && base == nil && localExecutable != file.afterExecutable ||
                local != nil && file.after == nil && localExecutable != baseExecutable ||
                local == nil && base != nil && file.after != nil {
                conflict = "Conflicting creation or deletion."
            }
            if let draft = drafts[path] { current = draft; blocked = "Save unsaved edits first." }
            var output = file.after
            if current != base && current != file.after {
                if let base, let current, let after = file.after {
                    let merge = ThreeWayMerge(base: String(decoding: base, as: UTF8.self),
                                              mine: String(decoding: current, as: UTF8.self),
                                              theirs: String(decoding: after, as: UTF8.self))
                    if merge.hasConflicts { conflict = "Conflict with local edits." }
                    else { output = Data(merge.text().utf8) }
                } else { conflict = "Conflicting creation or deletion." }
            }
            let caution = blocked == nil && offersTheirs ? conflict : nil
            let warning = blocked ?? (caution == nil ? conflict : nil)
            if caution != nil {
                output = file.after
                executable = file.after != nil && file.afterExecutable
            }
            if warning == nil && current == output && localExecutable == executable { continue }
            let modeChange = output != nil && executable != localExecutable
                ? (executable ? "Make executable" : "Remove execute permission") : nil
            let old = warning == nil ? current : base
            let change = RunFileChange(path: path, kind: old == nil ? .created : output == nil ? .deleted : .modified,
                                       before: old.map { .text(String(decoding: $0, as: UTF8.self)) },
                                       after: output.map { .text(String(decoding: $0, as: UTF8.self)) }, isReported: false)
            items.append(Item(change: change, warning: warning, caution: caution, modeChange: modeChange, permissions: local?.permissions,
                              executable: executable, current: current, output: output, version: file))
        }
    }

    /// `onApplied` gets each file's path and host version once it's written, also when a later one fails.
    @MainActor public func apply(_ selected: Set<String>, latest: WorktreeChanges, drafts: [String: Data],
                                 onApplied: (String, String) -> Void = { _, _ in }) throws {
        let choices = items.filter { selected.contains($0.id) }
        let stale = GitSnapshot.Failure.refused("Files changed. Retrieve again before applying.")
        guard latest == result, try Self.load(ledger) == receipts,
              Set(choices.map { $0.id.lowercased() }).count == selected.count else { throw stale }
        func check(_ item: Item) throws {
            let local = try Self.read(item.id, root: root, approved: approved)
            guard item.warning == nil, drafts[item.id] == nil, local?.data == item.current,
                  local?.permissions == item.permissions else { throw stale }
        }
        try choices.forEach(check)
        try FileManager.default.createDirectory(at: ledger.deletingLastPathComponent(), withIntermediateDirectories: true)
        var updated = receipts
        for item in choices {
            try check(item)
            let url = root.appendingPathComponent(item.id)
            if let output = item.output {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                if output != item.current { try output.write(to: url, options: .atomic) }
                if item.permissions != nil || item.executable {
                    // Match Git's owner execute bit. Only grant execution to readers.
                    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
                    guard var mode = item.permissions ?? (attributes[.posixPermissions] as? Int) else { throw stale }
                    if item.modeChange != nil {
                        mode = item.executable ? mode | 0o100 | ((mode & 0o044) >> 2) : mode & ~0o111
                    }
                    try FileManager.default.setAttributes([.posixPermissions: mode & 0o777], ofItemAtPath: url.path)
                }
            } else {
                try FileManager.default.removeItem(at: url)
            }
            onApplied(item.id, item.hostVersion)
            updated[item.id] = Receipt(version: item.version, revision: result.revision, position: position)
            try JSONEncoder().encode(updated).write(to: ledger, options: .atomic)
        }
    }
}
