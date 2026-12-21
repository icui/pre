import EditorCore
import Foundation

/// `GitService` on libgit2, for local iPad repositories (and the contract harness on Mac).
/// Every call opens the repository afresh, so nothing is cached between calls and the value is Sendable.
public struct EmbeddedGitService: GitService {
    /// The author and committer for a commit; the default reads `user.name` and `user.email`.
    public typealias Signature = @Sendable (GitRepository) throws -> GitSignature

    public let root: URL
    private let signature: Signature

    public init(root: URL, signature: @escaping Signature = EmbeddedGitService.configuredSignature) {
        self.root = root
        self.signature = signature
    }

    public static let configuredSignature: Signature = { repository in
        guard let name = try repository.configString("user.name"), !name.isEmpty,
              let email = try repository.configString("user.email"), !email.isEmpty else {
            throw GitServiceError.failed("Set your name and email for commits (user.name and user.email) first.")
        }
        return GitSignature(name: name, email: email)
    }

    public func limitations() async -> [String] {
        GitRepository.limitations(at: root).map(\.description)
    }

    // MARK: Reads

    public func status() async throws -> GitStatus {
        try withRepository { repository in
            let status = try repository.status()
            return GitStatus(
                branch: status.branch ?? "(detached)", oid: status.head ?? "(initial)",
                upstream: status.upstream ?? "", tracking: status.upstream == nil ? "" : "+\(status.ahead) -\(status.behind)",
                changes: status.entries.map { entry in
                    GitChange(path: entry.path, original: entry.original, index: Character(entry.index),
                              worktree: Character(entry.worktree), conflicted: entry.conflicted)
                })
        }
    }

    public func operation() async throws -> GitOperation? {
        try withRepository { repository in
            switch repository.operation() {
            case "merge": .merge
            case "rebase": .rebase
            case "cherry-pick": .cherryPick
            default: nil
            }
        }
    }

    public func history(limit: Int, skip: Int, path: String?) async throws -> [GitHistoryEntry] {
        try withRepository { try $0.history(limit: limit, skip: skip, path: path) }
    }

    public func diff(staged: Bool) async throws -> [GitFileDiff] {
        try withRepository { try $0.diff(staged: staged) }
    }

    public func patch(_ path: String, staged: Bool) async throws -> Data {
        try withRepository { try $0.patchText(for: path, staged: staged) }
    }

    public func displayPatch(_ source: GitPatchSource) async throws -> Data {
        try withRepository { try $0.displayPatch(source) }
    }

    public func branches() async throws -> [GitBranchInfo] {
        try withRepository { try $0.branches() }
    }

    public func remotes() async throws -> [String] {
        try withRepository { try $0.remotes() }
    }

    public func branchRefs() async throws -> [GitBranchRef] {
        try withRepository { try $0.branchRefs() }
    }

    public func remoteHead(_ remote: String) async throws -> String? {
        try withRepository { try $0.remoteHead(remote) }
    }

    public func compareBranch(base: String) async throws -> GitBranchComparison {
        try withRepository { try $0.compareBranch(base: base) }
    }

    public func commitDetail(_ id: String) async throws -> GitCommitDetail {
        try withRepository { repository in
            guard let info = id == "HEAD" ? try repository.headCommit() : try repository.commit(id) else {
                throw GitServiceError.failed("There is no commit yet.")
            }
            return GitCommitDetail(id: info.id, parents: info.parents, message: info.message.trimmingCharacters(in: .whitespacesAndNewlines),
                                   author: "\(info.author.name) <\(info.author.email)>", date: info.author.date)
        }
    }

    public func summary(_ source: GitSummarySource) async throws -> GitChangeSummary {
        try withRepository { try $0.summary(source) }
    }

    public func lineStats(staged: Bool) async throws -> [String: GitLineStat] {
        try withRepository { try $0.lineStats(staged: staged).mapValues { GitLineStat(added: $0.added, removed: $0.removed) } }
    }

    public func mergeMessage() async throws -> String? {
        try withRepository { repository in
            (try? String(contentsOf: repository.gitDirectory.appending(path: "MERGE_MSG"), encoding: .utf8))
                .map(GitOperation.mergeMessage)
        }
    }

    public func conflicts() async throws -> [GitConflict] {
        try withRepository { try $0.conflicts() }
    }

    // MARK: Writes

    public func stage(_ changes: [GitChange]) async throws {
        guard !changes.isEmpty else { return }
        try write(.stage) { try $0.stage(changes.flatMap { $0.paths(side: $0.worktree) }) }
    }

    public func unstage(_ changes: [GitChange]) async throws {
        guard !changes.isEmpty else { return }
        try write(.unstage) { try $0.unstage(changes.flatMap { $0.paths(side: $0.index) }) }
    }

    public func applyToIndex(_ patch: Data, reverse: Bool) async throws {
        try write(.applyToIndex) { try $0.applyToIndex(patch, reverse: reverse) }
    }

    public func discardHunk(_ patch: Data) async throws {
        try write(.discard) { try $0.applyToWorktree(patch, reverse: true) }
    }

    public func commit(_ message: String, _ request: GitCommitRequest) async throws -> String {
        if request.amend { throw GitServiceError.unsupported("Amending isn’t available in embedded Git yet.") }
        if request.signOff { throw GitServiceError.unsupported("Sign-off isn’t available in embedded Git yet.") }
        return try write(.commit) { repository in
            let author = try signature(repository)
            if request.scope == .tracked || request.scope == .all {
                let changes = try repository.status().entries.filter { entry in
                    !entry.conflicted && entry.worktree != "." && (request.scope == .all || entry.worktree != "?")
                }
                try repository.stage(changes.map(\.path))
            }
            return try repository.commit(message: message, author: author)
        }
    }

    public func undoCommit(previous: String?) async throws {
        try write(.branch) { try $0.undoCommit(previous: previous) }
    }
    public func revertTo(_ commit: String) async throws { throw Self.later("Reverting to a commit") }

    public func createBranch(_ name: String, at startPoint: String?) async throws {
        let name = try GitName.checked(name, "branch name")
        if startPoint != nil { throw Self.later("Branching from another commit") }
        try write(.branch) { try $0.createBranch(name) }
    }

    public func deleteBranch(_ name: String, force: Bool) async throws {
        let deleted = try write(.branch) { try $0.deleteBranch(name, force: force) }
        if !deleted {
            throw GitServiceError.unmerged("The branch ‘\(name)’ is not fully merged.")
        }
    }
    public func merge(_ branch: String) async throws { throw Self.later("Merging") }
    public func cherryPick(_ ref: String) async throws { throw Self.later("Cherry-picking") }
    public func fetch() async throws { throw Self.later("Fetching") }
    public func pull() async throws { throw Self.later("Pulling") }
    public func push(force: Bool) async throws { throw Self.later("Pushing") }

    public func switchBranch(_ name: String) async throws {
        try write(.checkout) { try $0.switchBranch(name) }
    }

    public func discard(_ changes: [GitChange]) async throws {
        let paths = changes.filter { $0.worktree != "?" && !$0.conflicted && $0.worktree != "." }
            .flatMap { $0.paths(side: $0.worktree) }
        guard !paths.isEmpty else { return }
        try write(.discard) { try $0.discard(paths) }
    }

    public func takeConflictSide(_ change: GitChange, _ choice: GitConflictChoice) async throws {
        try write(.checkout) { try $0.takeConflictSide(change.path, ours: choice == .ours) }
    }

    public func abortOperation() async throws {
        try write(.checkout) { try $0.abortOperation() }
    }

    public func continueOperation() async throws {
        try write(.commit) { repository in
            let committer = try signature(repository)
            try repository.continueOperation(committer: committer)
        }
    }

    // MARK: Helpers

    /// An operation embedded Git gains in a later plan step.
    private static func later(_ what: String) -> GitServiceError {
        .unsupported("\(what) isn’t available in embedded Git yet.")
    }

    private func withRepository<T>(_ body: (GitRepository) throws -> T) throws -> T {
        let repository: GitRepository
        do { repository = try GitRepository.open(at: root) } catch let error as GitError {
            throw GitServiceError.refused(GitLimitation.unsupportedRepository(error.message).description)
        }
        do { return try body(repository) } catch let error as GitError {
            throw GitServiceError.failed(error.message)
        }
    }

    /// Refuses before writing when a limitation (hooks for commits, filters, submodules) applies.
    private func write<T>(_ kind: GitWriteKind, _ body: (GitRepository) throws -> T) throws -> T {
        try withRepository { repository in
            if let limitation = try repository.blockingLimitation(for: kind) {
                throw GitServiceError.refused(limitation.description)
            }
            return try body(repository)
        }
    }
}
