import Foundation

/// An approved working version of a repository, kept as two private commits so HEAD, the
/// staged state and the working files travel and come back apart:
///
///     snapshot (tree: working files) ── parent ─▶ index (tree: staged) ── parent ─▶ HEAD
///
/// The index commit has no parent when the repository has no commits yet, so an empty history
/// needs no visible user commit. Both commits live only under `refs/pre/snapshots/<snapshot>`.
public struct GitBaseline: Codable, Equatable, Hashable, Sendable {
    public let snapshot: CommitID
    public let index: CommitID
    /// The commit HEAD named, or nil before the first commit.
    public let head: CommitID?
    /// The branch HEAD named (`main`), or nil when detached.
    public let branch: String?

    public init(snapshot: CommitID, index: CommitID, head: CommitID?, branch: String?) {
        self.snapshot = snapshot
        self.index = index
        self.head = head
        self.branch = branch
    }

    public static func snapshotRef(_ snapshot: CommitID) -> String { "refs/pre/snapshots/\(snapshot)" }
}

/// A project whose worktrees are on a host, for every device that uses it there.
public struct HostProjectPlace: Codable, Hashable, Sendable {
    public let id: Identity<Workspace>
    /// Where its branches' worktrees go, `~/…` when it's in the home folder.
    public let folder: String
    /// The first commit of its history, following first parents.
    public let initialCommit: CommitID

    public init(id: Identity<Workspace>, folder: String, initialCommit: CommitID) {
        self.id = id
        self.folder = folder
        self.initialCommit = initialCommit
    }
}

/// Where worktrees go on a host.
public struct HostWorktreePlaces: Codable, Equatable, Sendable {
    /// New projects get a folder in here unless the person chooses another.
    public let location: String
    public let projects: [HostProjectPlace]

    public init(location: String, projects: [HostProjectPlace]) {
        self.location = location
        self.projects = projects
    }
}

/// The private repository that holds a project on a host, and whether this transfer made it.
public struct HostProject: Codable, Equatable, Sendable {
    public let path: String
    public let created: Bool

    public init(path: String, created: Bool) {
        self.path = path
        self.created = created
    }
}
