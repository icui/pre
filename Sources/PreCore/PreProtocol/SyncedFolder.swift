import Foundation

/// The folder on a host that follows this workspace's files: one per workspace and host, shared
/// by its tasks and terminals. Local files are sent to it. A file changed on the host stays as it
/// is there until it matches the local one or the person agrees to replace it.
public struct SyncedFolder: Codable, Equatable, Sendable {
    public let worktree: Worktree
    public let path: String
    /// The version sent, or the last one sent when `isPaused`.
    public let baseline: CommitID
    /// Files written or deleted by this sync.
    public var updated: Int
    /// What the host has that this device doesn't. None of it was written over.
    public var changes: HostChanges?
    /// Every file left as the host has it. `changes` lists only the first ones.
    public var hostPaths: [String]
    /// Nothing at all was written, because `changes` can't be left alone file by file.
    public var isPaused: Bool
    /// A commit made there that the client has to take, or undo, first. Nothing was written.
    public var commit: SyncedCommit?

    public init(worktree: Worktree, path: String, baseline: CommitID, updated: Int = 0, changes: HostChanges? = nil,
                hostPaths: [String] = [], isPaused: Bool = false, commit: SyncedCommit? = nil) {
        self.worktree = worktree
        self.path = path
        self.baseline = baseline
        self.updated = updated
        self.changes = changes
        self.hostPaths = hostPaths
        self.isPaused = isPaused
        self.commit = commit
    }
}

/// A file changed, added or deleted on the host since it was last in step.
public struct HostFile: Codable, Equatable, Hashable, Sendable, Identifiable {
    public let path: String
    /// Names what the host has there now: Git's mode and blob ID, all zeros once deleted.
    public let version: String
    /// It changed here too, so neither side can be taken without asking.
    public let isConflict: Bool

    public var id: String { path }

    public init(path: String, version: String, isConflict: Bool) {
        self.path = path
        self.version = version
        self.isConflict = isConflict
    }
}

/// What was done on the host in a synced folder since the last sync.
public struct HostChanges: Codable, Equatable, Hashable, Sendable {
    /// How many files `files` lists at most.
    public static let listed = 200

    /// The first `listed`, those also changed here first.
    public var files: [HostFile]
    public var count: Int
    /// Files eligible for the text preview, before truncating the replacement list.
    public var retrievableCount = 0
    /// How many also changed here.
    public var conflicts: Int
    /// A commit or branch switch ("Now on branch fix at 1a2b3c4d5"), or nil when HEAD is as Pre left it.
    public var head: String?
    /// Set with `head` when it moved to commits that directly follow the client's, which can then take them.
    public var commits: Commits?
    /// Why the files can't be told apart or left alone one by one, if so.
    public var problem: String?
    /// The exact changes described here. Replacing them is refused once there are others.
    public var revision: String

    /// Commits an agent or a terminal made in the synced folder.
    public struct Commits: Codable, Equatable, Hashable, Sendable {
        /// From the client's commit to the latest one there.
        public let range: SyncedCommit
        public let count: Int

        public init(range: SyncedCommit, count: Int) {
            self.range = range
            self.count = count
        }

        /// "2 commits made there aren’t on this device yet."
        public var summary: String { count == 1 ? "1 commit made there isn’t on this device yet." : "\(count) commits made there aren’t on this device yet." }
    }

    public init(files: [HostFile], head: String? = nil, problem: String? = nil, revision: String) {
        self.files = Array(files.sorted { ($0.isConflict ? 0 : 1, $0.path) < ($1.isConflict ? 0 : 1, $1.path) }.prefix(Self.listed))
        count = files.count
        conflicts = files.count(where: \.isConflict)
        self.head = head
        self.problem = problem
        self.revision = revision
    }

    /// Only the whole folder can be replaced, not single files.
    public var needsWholeReplacement: Bool { head != nil || problem != nil }

    /// "2 files changed on the host. Now on branch fix at 1a2b3c4d5."
    public var summary: String {
        var parts: [String] = []
        if count > 0 { parts.append(count == 1 ? "1 file changed on the host." : "\(count) files changed on the host.") }
        if conflicts > 0 { parts.append(conflicts == 1 ? "1 also changed here." : "\(conflicts) also changed here.") }
        if let commits { parts.append(commits.summary) } else if let head { parts.append(head + ".") }
        if let problem { parts.append(problem) }
        return parts.joined(separator: " ")
    }
}

/// Host changes the person agreed to lose. Anything that changed since they looked is kept.
public struct HostReplacement: Codable, Equatable, Sendable {
    /// All of them, as `HostChanges.revision` names them.
    public var revision: String?
    /// Single files, by path, with the `HostFile.version` that may go.
    public var files: [String: String]

    public init(revision: String? = nil, files: [String: String] = [:]) {
        self.revision = revision
        self.files = files
    }
}

/// What kind of folder on a host a shell works in.
public enum HostPlace: String, Codable, Equatable, Hashable, Sendable {
    /// The workspace's synced folder, the default.
    case syncedFolder
    /// One of the host's own folders. Local files aren't sent to it.
    case hostFolder
    /// A worktree on a branch of its own. Local files aren't sent to it.
    case worktree
}
