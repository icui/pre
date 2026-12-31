import Foundation
import PreCore
import PreExecution

/// Moving a branch's commits between this device and a host, with the Mac's `git` or the iPad's embedded one. Only commits
/// move. How the two sides stand is worked out from Git each time and never saved.
public struct BranchTransferGit: Sendable {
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

    /// The branch checked out at `root` with its last commit. Throws why it can't be sent, such as a detached HEAD or a branch without commits.
    public let checkout: @Sendable (_ root: URL) async throws -> GitTransfer.CommitPreview
    /// A local branch's last commit, or nil without that branch.
    public let tip: @Sendable (_ branch: String, _ root: URL) async throws -> CommitID?
    /// The tips of local branches, and whether `commit` is here on a branch, remote ones included.
    public let known: @Sendable (_ commit: CommitID, _ root: URL) async throws -> Known
    /// A bundle of one commit with its history but not what `haves` reach, or nil when that's all of it.
    public let bundle: @Sendable (_ commit: CommitID, _ haves: [CommitID], _ root: URL) async throws -> Data?
    /// Import `bundle`, or nothing when the commit is here, check that it holds `commit` and point the host's tracking ref at that. No
    /// local branch or file changes.
    public let receive: @Sendable (_ bundle: URL?, _ commit: CommitID, _ host: UUID, _ branch: String, _ root: URL) async throws -> Void
    /// How `local` stands to `remote`. Both have to be here.
    public let relation: @Sendable (_ local: CommitID, _ remote: CommitID, _ root: URL) async throws -> BranchRelation
    /// The files that differ between two commits that are here, whatever their histories.
    public let changedFiles: @Sendable (_ from: CommitID, _ to: CommitID, _ root: URL) async throws -> [String]
    /// Move a local branch forward to a commit that's here, with the files where it's checked out. Returns the local files that are in the
    /// way, and then nothing changed. Other local edits stay. Refused when the branch has commits of its own.
    public let fastForward: @Sendable (_ branch: String, _ commit: CommitID, _ root: URL) async throws -> [String]
    /// Move a local branch from `old`, its last commit, to a commit that takes its place, such as an amended one or its parent, with the
    /// files where it's checked out. Returns the local files that are in the way, and then nothing changed. Other local edits stay.
    public let replace: @Sendable (_ branch: String, _ old: CommitID, _ new: CommitID, _ root: URL) async throws -> [String]
    /// The local branches that have `commit`, which may not be here at all.
    public let holders: @Sendable (_ commit: CommitID, _ root: URL) async throws -> [String]
    /// Subjects of the commits in `commit` that `other` lacks, newest first. Both have to be here.
    public let subjects: @Sendable (_ commit: CommitID, _ other: CommitID, _ root: URL) async throws -> [String]
    /// Uncommitted files as a commit on top of the last one, on no branch. Nothing here changes.
    public let snapshot: @Sendable (_ paths: [String], _ root: URL) async throws -> CommitID
    /// Put those files back to the last commit. Refused, changing nothing, when they aren't what `snapshot` has any more.
    public let discard: @Sendable (_ snapshot: CommitID, _ paths: [String], _ root: URL) async throws -> Void
    /// Whether commits made here are signed.
    public let signs: @Sendable (_ root: URL) async -> Bool
    /// Drop the host's tracking ref, once its branch is gone there.
    public let forget: @Sendable (_ host: UUID, _ branch: String, _ root: URL) async -> Void

    public init(checkout: @escaping @Sendable (URL) async throws -> GitTransfer.CommitPreview,
                tip: @escaping @Sendable (String, URL) async throws -> CommitID?,
                known: @escaping @Sendable (CommitID, URL) async throws -> Known,
                bundle: @escaping @Sendable (CommitID, [CommitID], URL) async throws -> Data?,
                receive: @escaping @Sendable (URL?, CommitID, UUID, String, URL) async throws -> Void,
                relation: @escaping @Sendable (CommitID, CommitID, URL) async throws -> BranchRelation,
                changedFiles: @escaping @Sendable (CommitID, CommitID, URL) async throws -> [String],
                fastForward: @escaping @Sendable (String, CommitID, URL) async throws -> [String],
                replace: @escaping @Sendable (String, CommitID, CommitID, URL) async throws -> [String],
                holders: @escaping @Sendable (CommitID, URL) async throws -> [String],
                subjects: @escaping @Sendable (CommitID, CommitID, URL) async throws -> [String],
                snapshot: @escaping @Sendable ([String], URL) async throws -> CommitID,
                discard: @escaping @Sendable (CommitID, [String], URL) async throws -> Void,
                signs: @escaping @Sendable (URL) async -> Bool,
                forget: @escaping @Sendable (UUID, String, URL) async -> Void) {
        self.checkout = checkout
        self.tip = tip
        self.known = known
        self.bundle = bundle
        self.receive = receive
        self.relation = relation
        self.changedFiles = changedFiles
        self.fastForward = fastForward
        self.replace = replace
        self.holders = holders
        self.subjects = subjects
        self.snapshot = snapshot
        self.discard = discard
        self.signs = signs
        self.forget = forget
    }

    // MARK: Names and refusals both kinds of Git share

    /// What a host calls `commit` in a bundle.
    public static func bundled(_ commit: CommitID) -> String { "refs/pre/commits/\(commit)" }

    private static func tracking(_ host: UUID) -> String { "refs/remotes/pre/\(host.uuidString.lowercased())/" }
    /// The host's branch as last received here.
    public static func trackingRef(_ host: UUID, _ branch: String) -> String { tracking(host) + branch }

    /// Tracking refs of the host's that Git can't have beside one for `branch`: `topic` and `topic/one`. The host can't have both
    /// branches either, so the others are gone there.
    public static func isStale(_ ref: String, beside branch: String, on host: UUID) -> Bool {
        let new = trackingRef(host, branch)
        return ref.hasPrefix(tracking(host)) && (ref.hasPrefix(new + "/") || new.hasPrefix(ref + "/"))
    }

    static func mismatch(_ commit: CommitID) -> GitSnapshot.Failure { .git("The transfer doesn’t hold commit \(commit.value.prefix(9)).") }
    public static func missing(_ branch: String) -> GitSnapshot.Failure { .refused("There’s no branch “\(branch)” on this device.") }
    public static func diverged(_ branch: String) -> GitSnapshot.Failure { .refused("“\(branch)” has commits on this device that the host doesn’t have.") }
    public static func moved(_ branch: String) -> GitSnapshot.Failure { .refused("“\(branch)” has another last commit on this device now. Nothing was changed.") }
    public static func unfinished(_ operation: String, on branch: String) -> GitSnapshot.Failure {
        .refused("A \(operation) is in progress on “\(branch)” on this device. Finish or cancel it first.")
    }

    /// Refuses a merge that would write over files Git doesn't track. It replaces ignored ones without a word. `changes` are from the
    /// branch here to the commit merged, and `incoming` the files that commit's side changed: one only untracked here stays as it is.
    public static func checkUntracked(_ changes: [(path: String, status: Character)], incoming: Set<String>, at root: String) throws {
        let files = WorktreeFiles.inTheWay(of: changes.filter { $0.status != "A" || incoming.contains($0.path) }, edited: [], at: root)
        guard !files.isEmpty else { return }
        throw GitServiceError.refused("These files on this device would be overwritten: \(files.prefix(5).joined(separator: ", "))\(files.count > 5 ? " and \(files.count - 5) more" : ""). Move them away, then try again. Nothing was changed.")
    }

    #if os(macOS)
    public static let system = system { nil }

    /// `environment` has any filter programs this repository's files need, as for commits made here.
    static func system(environment: @escaping @Sendable () async -> [String: String]?) -> BranchTransferGit {
        let git = GitSnapshot.runner(base: environment)
        @Sendable func found(_ branch: String, _ root: URL) async throws -> (commit: CommitID, folder: String)? {
            let ref = "refs/heads/" + branch
            // A pattern also matches whole folders of refs.
            let fields = try await git.text(["for-each-ref", "--format=%(refname)%00%(objectname)%00%(worktreepath)", ref], in: root.path)
                .split(separator: "\n").map { $0.split(separator: "\0", omittingEmptySubsequences: false).map(String.init) }.first { $0.first == ref }
            return try fields.map { (try CommitID($0[1]), $0[2]) }
        }
        /// `advance` moves the checked-out branch and its files, and checks again by itself.
        @Sendable func move(_ branch: String, _ tip: CommitID, in folder: String, to commit: CommitID, _ root: URL, _ advance: () async throws -> Void) async throws -> [String] {
            guard !folder.isEmpty else {
                // Refused if it moved since it was read.
                _ = try await git.data(["update-ref", "-m", "pre: commits from a host", "refs/heads/" + branch, commit.value, tip.value], in: root.path)
                return []
            }
            if let operation = try await GitBaselines.operation(at: folder, git: git) { throw unfinished(operation, on: branch) }
            let status = try await git.data(["status", "--porcelain", "-z", "--no-renames", "--untracked-files=all"], in: folder)
            let edited = Set(status.split(separator: 0).map { String(decoding: $0.dropFirst(3), as: UTF8.self) })
            let changes = try await GitBaselines.changedFiles(from: tip.value, to: commit.value, in: folder, git: git)
            let inTheWay = WorktreeFiles.inTheWay(of: changes, edited: edited, at: folder)
            guard inTheWay.isEmpty else { return inTheWay }
            // `read-tree` takes a file saved again without a change for an edited one.
            _ = try? await git.data(["update-index", "-q", "--refresh"], in: folder)
            try await advance()
            return []
        }
        return BranchTransferGit(
            checkout: { try await GitTransfer.commitPreview(workspace: $0) },
            tip: { try await found($0, $1)?.commit },
            known: { commit, root in
                let tips = try await git.text(["for-each-ref", "--format=%(objectname)", "refs/heads/"], in: root.path)
                // Fails for a commit that isn't here at all.
                let holder = try? await git.text(["for-each-ref", "--count=1", "--contains=\(commit)", "--format=%(refname)", "refs/heads/", "refs/remotes/"], in: root.path)
                return Known(tips: Array(Set(try tips.split(separator: "\n").map { try CommitID(String($0)) })), isHere: holder?.isEmpty == false)
            },
            bundle: { try await GitTransfer.bundle(commit: $0, excluding: $1, root: $2) },
            receive: { bundle, commit, host, branch, root in
                if let bundle {
                    // Without a ref of its own, so one that holds something else changes nothing.
                    _ = try await git.data(["fetch", "--quiet", "--no-tags", "--no-prune", "--no-write-fetch-head", "--no-auto-maintenance",
                                            "--no-recurse-submodules", bundle.path, bundled(commit)], in: root.path)
                }
                guard await git.succeeds(["cat-file", "-e", commit.value + "^{commit}"], in: root.path) else { throw mismatch(commit) }
                for ref in try await git.text(["for-each-ref", "--format=%(refname)", tracking(host)], in: root.path).split(separator: "\n").map(String.init)
                where isStale(ref, beside: branch, on: host) {
                    _ = try await git.data(["update-ref", "-d", ref], in: root.path)
                }
                _ = try await git.data(["update-ref", trackingRef(host, branch), commit.value], in: root.path)
            },
            relation: { try await GitBaselines.relation(of: $0, to: $1, in: $2.path, git: git) },
            changedFiles: { try await GitBaselines.changedPaths(from: $0.value, to: $1.value, in: $2.path, git: git) },
            fastForward: { branch, commit, root in
                guard let (tip, folder) = try await found(branch, root) else { throw missing(branch) }
                if tip == commit { return [] }
                guard try await GitBaselines.relation(of: tip, to: commit, in: root.path, git: git) == .remoteAhead else { throw diverged(branch) }
                return try await move(branch, tip, in: folder, to: commit, root) {
                    _ = try await git.data(["merge", "--ff-only", "--no-overwrite-ignore", "--no-verify-signatures", "--quiet", commit.value], in: folder)
                }
            },
            replace: { branch, old, new, root in
                guard let (tip, folder) = try await found(branch, root) else { throw missing(branch) }
                guard tip == old else { throw moved(branch) }
                return try await move(branch, tip, in: folder, to: new, root) {
                    // Unlike `reset --keep`, this leaves what's staged in other files.
                    _ = try await git.data(["read-tree", "-m", "-u", tip.value, new.value], in: folder)
                    do {
                        _ = try await git.data(["update-ref", "-m", "pre: commits from a host", "refs/heads/" + branch, new.value, tip.value], in: folder)
                    } catch {
                        _ = try? await git.data(["read-tree", "-m", "-u", new.value, tip.value], in: folder)
                        throw error
                    }
                }
            },
            holders: { commit, root in
                guard await git.succeeds(["cat-file", "-e", commit.value + "^{commit}"], in: root.path) else { return [] }
                return try await git.text(["for-each-ref", "--contains=\(commit)", "--format=%(refname:lstrip=2)", "refs/heads/"], in: root.path)
                    .split(separator: "\n").map(String.init)
            },
            subjects: { commit, other, root in
                try await git.text(["log", "--no-show-signature", "--format=%s", commit.value, "^" + other.value, "--"], in: root.path)
                    .split(separator: "\n", omittingEmptySubsequences: false).map(String.init).filter { !$0.isEmpty }
            },
            snapshot: { try await GitBaselines.snapshot(of: $0, at: $1.path, git: git) },
            discard: { try await GitBaselines.discard($0, of: $1, at: $2.path, git: git) },
            signs: { (try? await git.text(["config", "--type=bool", "--get", "commit.gpgsign"], in: $0.path)) == "true" },
            forget: { host, branch, root in _ = try? await git.data(["update-ref", "-d", trackingRef(host, branch)], in: root.path) })
    }
    #endif
}
