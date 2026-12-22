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

/// The ordinary checkout that holds a project on a host, and whether this transfer created it.
public struct HostProject: Codable, Equatable, Sendable {
    public let path: String
    public let created: Bool

    public init(path: String, created: Bool) {
        self.path = path
        self.created = created
    }
}
