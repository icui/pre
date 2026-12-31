import Foundation

/// One run that worked in a managed worktree.
public struct WorktreeUse: Codable, Equatable, Hashable, Sendable {
    public let run: ProcessRunID
    public let label: String
    public let started: Date
    /// Nil while it runs, and for good when Pre or the host stopped before the run ended.
    public var ended: Date?

    public init(run: ProcessRunID, label: String, started: Date, ended: Date? = nil) {
        self.run = run
        self.label = label
        self.started = started
        self.ended = ended
    }
}

/// Files hooks put in a commit beyond the ones the person chose.
public struct HookAdditions: Codable, Equatable, Hashable, Sendable {
    public let commit: CommitID
    /// What undoing goes back to.
    public let parent: CommitID
    /// All of them in the host's record, the first `listed` in a status.
    public var files: [String]
    public let count: Int

    public static let listed = 50

    public init(commit: CommitID, parent: CommitID, files: [String]) {
        self.commit = commit
        self.parent = parent
        self.files = files
        count = files.count
    }
}

/// How a commit on a host went, once its checks passed and Git and the hooks ran.
public struct HostCommitResult: Codable, Equatable, Sendable {
    /// nil when a hook or Git stopped it, or it was canceled in time. What the hooks changed and staged is still there.
    public let commit: CommitID?
    /// What was printed when no commit was made.
    public let output: String
    public let isCanceled: Bool
    public let additions: HookAdditions?

    public init(commit: CommitID?, output: String = "", isCanceled: Bool = false, additions: HookAdditions? = nil) {
        self.commit = commit
        self.output = output
        self.isCanceled = isCanceled
        self.additions = additions
    }
}

/// Who a commit made on a host is by.
public struct GitIdentity: Codable, Equatable, Sendable {
    public let name: String
    public let email: String

    public init(name: String, email: String) {
        self.name = name
        self.email = email
    }
}
