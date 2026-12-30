import Foundation

/// The files a synced folder changed since its baseline, without their contents.
public struct HostChangeList: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable, Identifiable {
        public let path: String
        /// "mode hash", as `HostFile.version` names them. Mode 000000 is no file.
        public let before: String
        public let after: String
        public let added: Int
        public let removed: Int
        /// Why it can't be retrieved, as far as that shows without reading it.
        public let omission: WorktreeChanges.Omission.Reason?
        /// Whether the change is staged, for a worktree on its own branch. nil when it isn't.
        public var staging: Staging?
        /// In the synced folder: `before` already has edits the client hasn't committed, so a commit there includes them.
        public var includesClientEdits = false
        public var id: String { path }

        public enum Staging: String, Codable, Sendable { case staged, partial }

        /// The status letter shown beside the path.
        public var code: String { before.hasPrefix("000000") ? "A" : after.hasPrefix("000000") ? "D" : "M" }

        /// `code` as Git's two status columns, so a badge can show what's staged.
        public var statusCode: String {
            switch staging {
            case .staged: code + "."
            // The badge shows the second letter. AA and DD would be conflicts.
            case .partial: "M" + code
            case nil: "." + code
            }
        }

        public init(path: String, before: String, after: String, added: Int = 0, removed: Int = 0,
                    omission: WorktreeChanges.Omission.Reason? = nil) {
            self.path = path
            self.before = before
            self.after = after
            self.added = added
            self.removed = removed
            self.omission = omission
        }
    }

    /// How many files `entries` lists at most.
    public static let listed = 2000

    public let baseline: String
    /// The tree the entries describe. Their contents can still be read after later edits.
    public let revision: CommitID
    public var entries: [Entry]
    public let count: Int
    /// Files whose staged version is neither the last commit's nor the one on disk, which isn't changed.
    public var stagedOnly: [String] = []

    public init(baseline: String, revision: CommitID, entries: [Entry], count: Int) {
        self.baseline = baseline
        self.revision = revision
        self.entries = entries
        self.count = count
    }
}
