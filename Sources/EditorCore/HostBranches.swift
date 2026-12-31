import Foundation
import PreCore
import PreExecution

/// Which project on a host a checkout can use, offered before its first run there.
public struct HostProjectOptions: Equatable, Sendable {
    /// Those with the same first commit, the likeliest one first: probably this project, sent from another device.
    public let matches: [HostProjectPlace]
    /// For a project of its own.
    public let newFolder: String

    /// `name` is the checkout's folder name.
    public init(_ places: HostWorktreePlaces, initialCommit: CommitID, name: String) {
        let base = (places.location as NSString).appendingPathComponent(BranchWorktreeManager.folderName(name)), taken = Set(places.projects.map(\.folder))
        let same = places.projects.filter { $0.initialCommit == initialCommit }
        matches = same.filter { $0.folder == base } + same.filter { $0.folder != base }
        newFolder = taken.contains(base) ? (2...).lazy.map { "\(base)-\($0)" }.first { !taken.contains($0) }! : base
    }

    /// The folder of a match, or of a project of its own.
    public func folder(of project: Identity<Workspace>?) -> String { matches.first { $0.id == project }?.folder ?? newFolder }
}

/// What has to happen before a run starts in a branch's worktree on a host. The host comes first, then the files here.
public enum HostRunStep: Equatable, Sendable {
    /// Nothing can run there, and why.
    case refuse(String)
    /// The host's last commit has files nobody chose. They're kept or undone before it comes here.
    case settleHooks(HookAdditions)
    /// The host has commits this device lacks. Nothing else is offered until they're here.
    case bringCommits
    case resolveDivergence
    /// New commits here can't go there because of what's in the way.
    case askAboutLocalCommits(EnsuredBranchWorktree.Hold)
    /// Only the files here differ from the branch's last commit.
    case askAboutLocalEdits
    case run

    /// `hasLocalEdits` is about the files here, when the branch is the one checked out.
    public init(_ ensured: EnsuredBranchWorktree, hasLocalEdits: Bool) {
        let status = ensured.status
        self = if let problem = status.problem {
            .refuse(problem)
        } else if let additions = status.hookAdditions {
            .settleHooks(additions)
        } else {
            switch ensured.relation {
            case .remoteAhead: .bringCommits
            // A merge that settles it can be the one in progress. Whoever resolves that has to get in.
            case .diverged: status.operation == nil ? .resolveDivergence : .run
            case .localAhead: .askAboutLocalCommits(ensured.hold ?? .uncommittedEdits)
            // Committing here would leave commits that can't go there while it has edits.
            case .equal: hasLocalEdits && status.isClean ? .askAboutLocalEdits : .run
            }
        }
    }
}

/// How a branch here and its worktree on a host stood when they were last compared. Kept in memory only.
public struct HostBranchStanding: Equatable, Sendable {
    public let branch: String
    public let local: CommitID
    public let host: CommitID
    public let relation: BranchRelation
    /// Subjects of the commits only one side has, newest first.
    public let localCommits: [String]
    public let hostCommits: [String]
    /// Files here in the way of the host's commits.
    public var blocking: [String]

    public init(branch: String, local: CommitID, host: CommitID, relation: BranchRelation, localCommits: [String] = [], hostCommits: [String] = [], blocking: [String] = []) {
        self.branch = branch
        self.local = local
        self.host = host
        self.relation = relation
        self.localCommits = localCommits
        self.hostCommits = hostCommits
        self.blocking = blocking
    }
}

/// A worktree on a host, with what this device knows about its branch.
public struct HostWorktreeEntry: Equatable, Sendable, Identifiable {
    public enum State: String, Equatable, Sendable {
        case inUse = "In use"
        case uncommittedEdits = "Uncommitted edits"
        case unpulledCommits = "Unpulled commits"
        case notOnThisDevice = "Branch not on this device"
    }

    public let status: BranchWorktreeStatus
    /// Checked out here now.
    public let isActive: Bool
    public let isOnThisDevice: Bool
    /// The default branch here, or the one checked out, has all of the host's. Never true of those two.
    public let isMerged: Bool
    /// The host's last commit isn't on the branch here or, without one, on any other.
    public let isUnpulled: Bool

    public var id: String { status.branch }

    /// `holders` are the local branches that have the host's last commit. `bases` are those a branch counts as merged into.
    public init(_ status: BranchWorktreeStatus, active: String?, isOnThisDevice: Bool, holders: [String], bases: Set<String>) {
        self.status = status
        isActive = status.branch == active
        self.isOnThisDevice = isOnThisDevice
        // Every branch made from the default one has its commits. That doesn't make it unused.
        isMerged = !bases.contains(status.branch) && holders.contains(where: bases.contains)
        isUnpulled = isOnThisDevice ? !holders.contains(status.branch) && !isMerged : holders.isEmpty
    }

    private var isBusy: Bool { status.inUse || status.isCommitting }

    public var states: [State] {
        var states: [State] = []
        if isBusy { states.append(.inUse) }
        if status.problem == nil, !status.isClean { states.append(.uncommittedEdits) }
        if isUnpulled { states.append(.unpulledCommits) }
        if !isOnThisDevice { states.append(.notOnThisDevice) }
        return states
    }

    /// Whether Clean Inactive Build Caches includes it. Edits don't matter: cleaning leaves them.
    public var isInactive: Bool { !isActive && !isBusy && status.problem == nil }
    /// Whether Delete Clean Unused Worktrees includes it.
    public var isUnused: Bool {
        isInactive && status.isClean && !status.hasSavedState && status.hookAdditions == nil && !isUnpulled && (!isOnThisDevice || isMerged)
    }
}
