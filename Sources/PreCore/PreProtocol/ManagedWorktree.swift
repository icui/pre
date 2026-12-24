import Foundation

/// One run that worked in a managed worktree.
public struct WorktreeUse: Codable, Equatable, Hashable, Sendable {
    public var approvedBaseline: CommitID?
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

/// A host's managed worktree (the synced folder, or a separate copy) as the host sees it now.
public struct ManagedWorktreeStatus: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let path: String
    public let label: String
    public let created: Date
    public var savedResults: [ProcessRunID] = []
    public var uses: [WorktreeUse]
    /// A run or a shell holds a lease on it.
    public var inUse: Bool
    /// STEP 8 (remote chats): only separate copies set it. See `RunWorktree.awaitingReview`.
    public var awaitingReview: Bool
    /// Files that differ from the approved baseline, or nil when they couldn't be read.
    public var changedFiles: Int?
    /// Chats, tasks or settings someone saved in its `.pre/`.
    public var hasSavedState = false
    /// Commits were made in it, or its HEAD moved.
    public var headMoved: Bool
    /// The workspace's synced folder rather than a separate copy.
    public var isSyncedFolder = false
    /// Why Pre can't vouch that it owns this copy. It is then never changed or removed.
    public var problem: String?

    public init(id: String, path: String, label: String, created: Date,
                uses: [WorktreeUse] = [], inUse: Bool = false,
                awaitingReview: Bool = false, changedFiles: Int? = nil, headMoved: Bool = false, problem: String? = nil) {
        self.id = id
        self.path = path
        self.label = label
        self.created = created
        self.uses = uses
        self.inUse = inUse
        self.awaitingReview = awaitingReview
        self.changedFiles = changedFiles
        self.headMoved = headMoved
        self.problem = problem
    }

    /// Nothing in it would be missed: no changes, nobody using it, nothing to review.
    public var isDisposable: Bool {
        problem == nil && !inUse && !awaitingReview && changedFiles == 0 && !hasSavedState && !headMoved
    }

    /// "In use · 2 changed files · Awaiting review", for a row or a terminal listing.
    public var summary: String {
        if let problem { return problem }
        var parts: [String] = []
        if inUse { parts.append("In use") }
        switch changedFiles {
        case nil: parts.append("Changes unknown")
        case 0?: if !headMoved && !hasSavedState { parts.append("No changes") }
        case 1?: parts.append("1 changed file")
        case let count?: parts.append("\(count) changed files")
        }
        if hasSavedState { parts.append("Saved chats or settings") }
        if headMoved { parts.append("HEAD moved") }
        if awaitingReview { parts.append("Awaiting review") }
        return parts.joined(separator: " · ")
    }
}
