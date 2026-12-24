import Foundation

/// The folder on a host that follows this workspace's files: one per workspace and host, shared
/// by its tasks and terminals. Local files are sent to it; nothing on the host is overwritten
/// without the person's confirmation.
public struct SyncedFolder: Codable, Equatable, Sendable {
    public let worktree: Worktree
    public let path: String
    /// The version the folder holds, or last held before `blocked`.
    public let baseline: CommitID
    /// Files written or deleted by this sync.
    public var updated: Int
    /// Why nothing was written: the host's copy has changes this device doesn't.
    public var blocked: HostChanges?

    public init(worktree: Worktree, path: String, baseline: CommitID, updated: Int = 0, blocked: HostChanges? = nil) {
        self.worktree = worktree
        self.path = path
        self.baseline = baseline
        self.updated = updated
        self.blocked = blocked
    }
}

/// What was done on the host in a synced folder since the last sync.
public struct HostChanges: Codable, Equatable, Hashable, Sendable {
    /// How many paths `files` lists at most.
    public static let listed = 200

    /// Changed, added or deleted files, sorted; the first `listed`.
    public var files: [String]
    public var count: Int
    /// A commit or branch switch ("On branch fix at 1a2b3c4d5"), or nil when HEAD is as Pre left it.
    public var head: String?
    /// Why the changes couldn't be worked out, if so.
    public var problem: String?
    /// The exact state described here. Replacing it is refused once the folder changed again.
    public var revision: String

    public init(files: [String], head: String? = nil, problem: String? = nil, revision: String) {
        self.files = Array(files.sorted().prefix(Self.listed))
        count = files.count
        self.head = head
        self.problem = problem
        self.revision = revision
    }

    /// "2 files changed. On branch fix at 1a2b3c4d5."
    public var summary: String {
        var parts: [String] = []
        if count > 0 { parts.append(count == 1 ? "1 file changed on the host." : "\(count) files changed on the host.") }
        if let head { parts.append(head + ".") }
        if let problem { parts.append(problem) }
        return parts.joined(separator: " ")
    }
}
