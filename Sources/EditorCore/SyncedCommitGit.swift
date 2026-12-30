import Foundation
import PreCore

/// Taking a commit made in a host's synced folder onto the branch checked out here, with the Mac's `git` or
/// the iPad's embedded one.
public struct SyncedCommitGit: Sendable {
    /// What has to hold still for the branch to move.
    public struct State: Equatable, Sendable {
        /// nil when HEAD is detached.
        public let branch: String?
        public let head: String
        /// Nothing uncommitted, untracked files included.
        public let isClean: Bool
        /// A merge, rebase or cherry-pick is in progress.
        public let hasOperation: Bool

        public init(_ status: GitStatus, operation: GitOperation?) {
            branch = status.branch == "(detached)" ? nil : status.branch
            head = status.oid
            isClean = status.changes.isEmpty
            hasOperation = operation != nil
        }
    }

    public let state: @Sendable (_ root: URL) async throws -> State
    /// Whether a commit here would run hooks.
    public let hasHooks: @Sendable (_ root: URL) async throws -> Bool
    /// The commit as it goes on the branch: signed when signing is on here, else as it is. No ref moves.
    public let signed: @Sendable (_ commit: CommitID, _ root: URL) async throws -> CommitID
    /// Move HEAD and its branch forward to a commit that's here, with the files. Refused when that would overwrite
    /// anything local, ignored files included.
    public let fastForward: @Sendable (_ commit: CommitID, _ root: URL) async throws -> Void

    public init(state: @escaping @Sendable (URL) async throws -> State, hasHooks: @escaping @Sendable (URL) async throws -> Bool,
                signed: @escaping @Sendable (CommitID, URL) async throws -> CommitID,
                fastForward: @escaping @Sendable (CommitID, URL) async throws -> Void) {
        self.state = state
        self.hasHooks = hasHooks
        self.signed = signed
        self.fastForward = fastForward
    }

    /// The hooks `git commit` runs.
    public static let hooks: Set<String> = ["pre-commit", "prepare-commit-msg", "commit-msg", "post-commit"]

    #if os(macOS)
    /// `environment` has the signing program, its settings and any filters, as for commits made here.
    static func system(environment: @escaping @Sendable () async -> [String: String]?) -> SyncedCommitGit {
        let git = GitSnapshot.runner(base: environment)
        return SyncedCommitGit(
            state: { root in
                let status = GitStatus(porcelain: try await git.data(["status", "--porcelain=v2", "-z", "--branch", "-uall"], in: root.path))
                let paths = try await git.text(GitOperation.probeArguments, in: root.path).split(separator: "\n").map(String.init)
                return State(status, operation: GitOperation.inProgress(paths: paths) {
                    FileManager.default.fileExists(atPath: $0.hasPrefix("/") ? $0 : root.appending(path: $0).path)
                })
            },
            hasHooks: { root in
                // The last one is the runner's own, which turns hooks off.
                let chosen = try await git.text(["config", "--type=path", "--get-all", "core.hooksPath"], in: root.path).split(separator: "\n").dropLast().last
                let folder = if let chosen { String(chosen) } else {
                    try await git.text(["rev-parse", "--path-format=absolute", "--git-common-dir"], in: root.path) + "/hooks"
                }
                let url = folder.hasPrefix("/") ? URL(fileURLWithPath: folder) : root.appending(path: folder)
                return hooks.contains { FileManager.default.isExecutableFile(atPath: url.appending(path: $0).path) }
            },
            signed: { commit, root in
                guard (try? await git.text(["config", "--type=bool", "--get", "commit.gpgsign"], in: root.path)) == "true" else { return commit }
                let fields = try await git.text(["log", "-1", "--format=%T%n%P%n%an%n%ae%n%ad", "--date=raw", commit.value], in: root.path)
                    .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
                let raw = try await git.data(["cat-file", "commit", commit.value], in: root.path)
                guard fields.count == 5, let blank = raw.firstRange(of: Data("\n\n".utf8)) else { throw GitSnapshot.Failure.git("Can’t read commit \(commit.value.prefix(9)).") }
                let parents = fields[1].split(separator: " ").flatMap { ["-p", String($0)] }
                let made = try await git.data(["commit-tree", "-S"] + parents + ["-F", "-", fields[0]], in: root.path,
                                              environment: ["GIT_AUTHOR_NAME": fields[2], "GIT_AUTHOR_EMAIL": fields[3], "GIT_AUTHOR_DATE": fields[4]],
                                              stdin: Data(raw[blank.upperBound...]))
                return try CommitID(String(decoding: made, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
            },
            fastForward: { commit, root in
                _ = try await git.data(["merge", "--ff-only", "--no-overwrite-ignore", "--no-verify-signatures", "--quiet", commit.value], in: root.path)
            })
    }
    #endif
}
