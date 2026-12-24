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

/// A managed execution worktree as its machine sees it now, for lists on either client.
public struct ManagedWorktreeStatus: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let path: String
    public let label: String
    public let created: Date
    /// Its current HEAD, or nil before the first commit.
    public var head: CommitID?
    public var headSubject: String?
    public var savedResults: [ProcessRunID] = []
    public var uses: [WorktreeUse]
    /// A run or a shell holds a lease on it.
    public var inUse: Bool
    public var kept: Bool
    /// Opened in another app, which can't say when it's done; held until released.
    public var openedOutside: Bool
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

    public init(id: String, path: String, label: String, created: Date, head: CommitID? = nil, headSubject: String? = nil,
                uses: [WorktreeUse] = [], inUse: Bool = false, kept: Bool = false, openedOutside: Bool = false,
                awaitingReview: Bool = false, changedFiles: Int? = nil, headMoved: Bool = false, problem: String? = nil) {
        self.id = id
        self.path = path
        self.label = label
        self.created = created
        self.head = head
        self.headSubject = headSubject
        self.uses = uses
        self.inUse = inUse
        self.kept = kept
        self.openedOutside = openedOutside
        self.awaitingReview = awaitingReview
        self.changedFiles = changedFiles
        self.headMoved = headMoved
        self.problem = problem
    }

    /// Nothing in it would be missed: no changes, nobody using or keeping it, nothing to review.
    public var isDisposable: Bool {
        problem == nil && !inUse && !kept && !openedOutside && !awaitingReview && changedFiles == 0 && !hasSavedState && !headMoved
    }

    /// "In use · 2 changed files · Kept", for a row or a terminal listing.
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
        if kept { parts.append("Kept") }
        if openedOutside { parts.append("Open in another app") }
        return parts.joined(separator: " · ")
    }
}

/// What a snapshot holds beyond HEAD, by repository-relative path.
public struct SnapshotInputs: Codable, Equatable, Hashable, Sendable {
    public var staged: [String]
    public var unstaged: [String]
    public var untracked: [String]
    /// Unsaved editor text the person approved for this snapshot.
    public var drafts: [String]

    public init(staged: [String] = [], unstaged: [String] = [], untracked: [String] = [], drafts: [String] = []) {
        self.staged = staged
        self.unstaged = unstaged
        self.untracked = untracked
        self.drafts = drafts
    }

    public var isEmpty: Bool { staged.isEmpty && unstaged.isEmpty && untracked.isEmpty && drafts.isEmpty }

    /// "2 staged, 1 unstaged, 1 unsaved" or "No local changes".
    public var summary: String {
        let parts = [(staged.count, "staged"), (unstaged.count, "unstaged"), (untracked.count, "untracked"), (drafts.count, "unsaved")]
            .filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }
        return parts.isEmpty ? "No local changes" : parts.joined(separator: ", ")
    }
}
