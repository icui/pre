import Foundation
import PreCore

/// How the commits of a host's worktree stand here: kept under a private ref, and as an ordinary
/// local branch while nothing but Pre moves it.
public struct ReturnedBranch: Codable, Equatable, Sendable {
    /// Why the local branch isn't moved to the host's latest commit.
    public enum Hold: String, Codable, Equatable, Sendable {
        /// Someone deleted it here.
        case deletedHere
        /// A branch by that name was here that Pre didn't make.
        case nameTaken
        /// It has commits of its own, or was moved.
        case changedHere
        /// The host's branch no longer contains what was brought here before.
        case rewritten
        /// It's checked out in the project or one of its local worktrees.
        case checkedOut
    }

    /// What may happen to the local branch.
    public enum Move: Equatable, Sendable { case none, create, fastForward, hold(Hold) }

    /// The worktree's branch, still needed once the host no longer lists the worktree.
    public let name: String
    /// The host's commit that is here with its history.
    public var commit: CommitID?
    /// Where Pre last left the local branch.
    public var left: CommitID?
    public var hold: Hold?
    /// Why the last attempt failed.
    public var problem: String?

    public init(name: String) { self.name = name }

    /// Only a branch that's still where Pre left it moves, and only forward. `followsLeft` is whether `commit`
    /// has `left` in its history.
    public static func move(from local: CommitID?, left: CommitID?, to commit: CommitID, isCheckedOut: Bool, followsLeft: Bool) -> Move {
        guard let local else { return left == nil ? .create : .hold(.deletedHere) }
        if local == commit || left == commit { return .none }
        guard let left else { return .hold(.nameTaken) }
        if local != left { return .hold(.changedHere) }
        if !followsLeft { return .hold(.rewritten) }
        return isCheckedOut ? .hold(.checkedOut) : .fastForward
    }

    /// Keeps a worktree's commits here whatever happens to the local branch.
    public static func ref(_ worktree: String) -> String { "refs/pre/worktrees/\(worktree)" }
    /// What a host calls `commit` in a bundle.
    public static func bundled(_ commit: CommitID) -> String { "refs/pre/commits/\(commit)" }

    public static func isCheckedOut(_ branch: String) -> GitSnapshot.Failure {
        .refused("The branch \(branch) is checked out on this device. Switch to another branch here first.")
    }

    static func mismatch(_ commit: CommitID) -> GitSnapshot.Failure { .git("The transfer doesn’t hold commit \(commit.value.prefix(9)).") }
}

/// Bringing a host worktree's commits into the repository here, with the Mac's `git` or the iPad's
/// embedded one. HEAD, the index, files and remotes are never changed.
public struct WorktreeBranchGit: Sendable {
    public struct Known: Sendable {
        /// Commits a transfer can leave out, with their history.
        public let tips: [CommitID]
        /// The commit asked about is here with its history.
        public let isHere: Bool

        public init(tips: [CommitID], isHere: Bool) {
            self.tips = tips
            self.isHere = isHere
        }
    }

    public let known: @Sendable (_ commit: CommitID, _ root: URL) async throws -> Known
    /// Import `bundle`, or nothing when the commit is here, check that it holds `commit` and keep that under the worktree's private ref.
    public let receive: @Sendable (_ bundle: URL?, _ commit: CommitID, _ worktree: String, _ root: URL) async throws -> Void
    /// Bring the local branch to a received commit if `ReturnedBranch.move` allows, or say why not.
    public let move: @Sendable (_ branch: String, _ commit: CommitID, _ left: CommitID?, _ root: URL) async throws -> ReturnedBranch.Hold?
    /// A local branch's latest commit, or nil without that branch.
    public let tip: @Sendable (_ branch: String, _ root: URL) async throws -> CommitID?
    /// Whether `commit` is here and in the history of `other`.
    public let contains: @Sendable (_ commit: CommitID, _ other: CommitID, _ root: URL) async throws -> Bool
    /// Whether this Git merges `commit` into HEAD without conflicts. Nothing changes.
    public let mergesCleanly: @Sendable (_ commit: CommitID, _ root: URL) async throws -> Bool
    /// Point a local branch that's still at `old` to a commit that's here, or delete it with nil. Refused while it's checked out.
    public let replace: @Sendable (_ branch: String, _ old: CommitID, _ commit: CommitID?, _ root: URL) async throws -> Void
    /// Drop the private ref of a worktree that's gone. The local branch stays.
    public let forget: @Sendable (_ worktree: String, _ root: URL) async -> Void

    public init(known: @escaping @Sendable (CommitID, URL) async throws -> Known,
                receive: @escaping @Sendable (URL?, CommitID, String, URL) async throws -> Void,
                move: @escaping @Sendable (String, CommitID, CommitID?, URL) async throws -> ReturnedBranch.Hold?,
                tip: @escaping @Sendable (String, URL) async throws -> CommitID?,
                contains: @escaping @Sendable (CommitID, CommitID, URL) async throws -> Bool,
                mergesCleanly: @escaping @Sendable (CommitID, URL) async throws -> Bool,
                replace: @escaping @Sendable (String, CommitID, CommitID?, URL) async throws -> Void,
                forget: @escaping @Sendable (String, URL) async -> Void) {
        self.known = known
        self.receive = receive
        self.move = move
        self.tip = tip
        self.contains = contains
        self.mergesCleanly = mergesCleanly
        self.replace = replace
        self.forget = forget
    }

    #if os(macOS)
    private static func found(_ ref: String, _ root: URL) async throws -> (commit: CommitID, isCheckedOut: Bool)? {
        let fields = try await GitSnapshot.runner.text(["for-each-ref", "--format=%(refname)%00%(objectname)%00%(worktreepath)", ref], in: root.path)
            .split(separator: "\n").map { $0.split(separator: "\0", omittingEmptySubsequences: false).map(String.init) }.first { $0.first == ref }
        return try fields.map { (try CommitID($0[1]), !$0[2].isEmpty) }
    }

    public static let system = WorktreeBranchGit(
        known: { commit, root in
            let git = GitSnapshot.runner
            let tips = try await git.text(["for-each-ref", "--format=%(objectname)", "refs/heads/", "refs/pre/worktrees/"], in: root.path)
            // Fails for a commit that isn't here at all.
            let holder = try? await git.text(["for-each-ref", "--count=1", "--contains=\(commit)", "--format=%(refname)",
                                              "refs/heads/", "refs/remotes/", "refs/pre/worktrees/"], in: root.path)
            return Known(tips: Array(Set(try tips.split(separator: "\n").map { try CommitID(String($0)) })), isHere: holder?.isEmpty == false)
        },
        receive: { bundle, commit, worktree, root in
            let git = GitSnapshot.runner, ref = ReturnedBranch.ref(worktree)
            if let bundle {
                _ = try await git.data(["fetch", "--quiet", "--no-tags", "--no-prune", "--no-write-fetch-head", "--no-auto-maintenance",
                                        "--no-recurse-submodules", bundle.path, "+\(ReturnedBranch.bundled(commit)):\(ref)"], in: root.path)
            } else {
                _ = try await git.data(["update-ref", ref, commit.value], in: root.path)
            }
            guard try await git.text(["rev-parse", "--verify", ref + "^{commit}"], in: root.path) == commit.value else {
                throw ReturnedBranch.mismatch(commit)
            }
        },
        move: { branch, commit, left, root in
            let git = GitSnapshot.runner, ref = "refs/heads/" + branch
            let found = try await found(ref, root), local = found?.commit
            let follows = if let left, left != commit { await git.succeeds(["merge-base", "--is-ancestor", left.value, commit.value], in: root.path) } else { true }
            switch ReturnedBranch.move(from: local, left: left, to: commit, isCheckedOut: found?.isCheckedOut == true, followsLeft: follows) {
            case .none: return nil
            case .hold(let hold): return hold
            case .create, .fastForward:
                // Refused if it moved since it was read. Zeros mean it must not exist.
                _ = try await git.data(["update-ref", "-m", "pre: commits from a host", ref, commit.value, local?.value ?? String(repeating: "0", count: 40)], in: root.path)
                return nil
            }
        },
        tip: { branch, root in try await found("refs/heads/" + branch, root)?.commit },
        contains: { commit, other, root in await GitSnapshot.runner.succeeds(["merge-base", "--is-ancestor", commit.value, other.value], in: root.path) },
        // The host checked with the same merge.
        mergesCleanly: { _, _ in true },
        replace: { branch, old, commit, root in
            let ref = "refs/heads/" + branch
            guard try await found(ref, root)?.isCheckedOut != true else { throw ReturnedBranch.isCheckedOut(branch) }
            _ = try await GitSnapshot.runner.data(["update-ref"] + (commit.map { ["-m", "pre: rewritten on a host", ref, $0.value, old.value] } ?? ["-d", ref, old.value]),
                                                  in: root.path)
        },
        forget: { worktree, root in _ = try? await GitSnapshot.runner.data(["update-ref", "-d", ReturnedBranch.ref(worktree)], in: root.path) })
    #endif
}
