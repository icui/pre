import EditorCore
import Foundation

/// `GitService` on libgit2, for local iPad repositories (and the contract harness on Mac).
/// Every call opens the repository afresh, so nothing is cached between calls and the value is Sendable.
public struct EmbeddedGitService: GitService {
    /// The author and committer for a commit; the default reads `user.name` and `user.email`.
    public typealias Signature = @Sendable (GitRepository) throws -> GitSignature

    /// The credential to offer a server, given the remote URL; nil sends none. Called at most
    /// once per URL and operation, so refused credentials fail at once instead of looping.
    public typealias Credentials = @Sendable (_ url: String) -> GitCredential?

    /// Keys for SSH remotes, asked for anew for each operation; without it they fail.
    public typealias SSH = @Sendable () -> GitSSHAccess?

    public let root: URL
    private let signature: Signature
    private let credentials: Credentials
    private let ssh: SSH

    public init(root: URL, signature: @escaping Signature = EmbeddedGitService.configuredSignature,
                credentials: @escaping Credentials = { _ in nil }, ssh: @escaping SSH = { nil }) {
        self.ssh = ssh
        self.root = root
        self.signature = signature
        self.credentials = credentials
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

    public func branchBase(_ branch: String) async throws -> String? {
        try withRepository { try $0.configString(GitBranch.baseKey(branch)) }
    }

    public func setBranchBase(_ base: String?, for branch: String) async throws {
        try withRepository { try $0.setConfigString(GitBranch.baseKey(branch), value: base) }
    }

    public func aheadBehind(base: String) async throws -> (ahead: Int, behind: Int) {
        try withRepository { try $0.aheadBehind(base: base) }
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

    public func compareBranch(base: String, branch: String) async throws -> GitBranchComparison {
        try withRepository { try $0.compareBranch(base: base, branch: branch) }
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

    public func ignored(_ paths: Set<String>) async throws -> Set<String> {
        try withRepository { repository in try paths.filter { try repository.isIgnored($0) } }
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
        try write(.commit, skippingHooks: request.skipHooks) { repository in
            let author = try signature(repository)
            if request.scope == .tracked || request.scope == .all {
                let changes = try repository.status().entries.filter { entry in
                    !entry.conflicted && entry.worktree != "." && (request.scope == .all || entry.worktree != "?")
                }
                try repository.stage(changes.map(\.path))
            }
            if request.amend { return try repository.amend(message: message, committer: author, signOff: request.signOff) }
            return try repository.commit(message: message, author: author, signOff: request.signOff)
        }
    }

    public func undoCommit(previous: String?) async throws {
        try write(.branch) { try $0.undoCommit(previous: previous) }
    }

    public func revertTo(_ commit: String) async throws {
        let commit = try GitName.checked(commit, "commit")
        try write(.checkout) { try $0.revertTo(commit) }
    }

    public func createBranch(_ name: String, at startPoint: String?) async throws {
        let name = try GitName.checked(name, "branch name")
        if let startPoint = try startPoint.map({ try GitName.checked($0, "commit") }) {
            try write(.checkout) { try $0.createBranch(name, at: startPoint) }
        } else {
            try write(.branch) {
                let base = try $0.currentBranch()
                try $0.createBranch(name)
                // Only a default for the branch menu, so a failure doesn't fail the branch.
                if let base { try? $0.setConfigString(GitBranch.baseKey(name), value: base) }
            }
        }
    }

    public func deleteBranch(_ name: String, force: Bool) async throws {
        let deleted = try write(.branch) { try $0.deleteBranch(name, force: force) }
        if !deleted {
            throw GitServiceError.unmerged("The branch ‘\(name)’ is not fully merged.")
        }
    }

    public func merge(_ branch: String) async throws {
        let branch = try GitName.checked(branch, "branch name")
        try write(.commit) { repository in try repository.merge(branch, committer: { try signature(repository) }) }
    }

    public func mergeCommit(_ commit: String, message: String) async throws {
        let commit = try GitName.checked(commit, "commit")
        try write(.commit) { repository in try repository.mergeCommit(commit, title: message, committer: { try signature(repository) }) }
    }

    public func cherryPick(_ ref: String) async throws {
        let ref = try GitName.checked(ref, "commit or branch")
        try write(.commit) { repository in try repository.cherryPick(ref, committer: { try signature(repository) }) }
    }

    // MARK: Remotes

    public func fetch() async throws {
        try network { repository, transport in try repository.fetchAll(transport: transport) }
    }

    public func pull() async throws {
        try network(.checkout) { repository, transport in
            try repository.pull(transport: transport, committer: { try signature(repository) })
        }
    }

    public func push(force: Bool) async throws {
        do {
            try network { repository, transport in _ = try repository.push(force: force, transport: transport) }
        } catch let rejection as GitPushRejection {
            throw rejection.behind && !force ? GitServiceError.pushRejected(rejection.message) : GitServiceError.failed(rejection.message)
        }
    }

    public static func previewBranch(_ url: String, credentials: @escaping Credentials, ssh: SSH = { nil }) throws -> String {
        if let problem = GitRemoteURL.problem(url) { throw GitRemoteError.unsupportedURL(problem) }
        let transport = transport(credentials, ssh)
        do {
            return try GitRepository.defaultBranch(url, transport: transport)
        } catch let error as GitError {
            throw remoteError(error, url: url, transport: transport)
        }
    }

    /// Clones `url` into `folder` (which may exist only if empty) and checks out the default branch.
    /// A failed clone leaves no repository behind.
    public static func clone(_ url: String, into folder: URL, credentials: @escaping Credentials, ssh: SSH = { nil }) async throws {
        if let problem = GitRemoteURL.problem(url) { throw GitRemoteError.unsupportedURL(problem) }
        let transport = transport(credentials, ssh)
        do {
            _ = try GitRepository.clone(url, to: folder, transport: transport)
        } catch let error as GitError {
            // libgit2 removes what it wrote into the folder; an empty folder the caller made stays theirs.
            throw remoteError(error, url: url, transport: transport)
        }
    }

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

    private static func transport(_ credentials: @escaping Credentials, _ ssh: SSH) -> GitTransportCallbacks {
        let transport = GitTransportCallbacks()
        transport.ssh = ssh()
        transport.credentials = { url, attempt in
            attempt == 1 ? credentials(url).map { ($0.user, $0.secret) } : nil
        }
        return transport
    }

    /// Authentication, SSH key and certificate failures as `GitRemoteError`, others with libgit2's message.
    private static func remoteError(_ error: GitError, url: String?, transport: GitTransportCallbacks) -> Error {
        if let keyError = transport.ssh?.keyError { return keyError }
        if let host = transport.untrustedHost ?? (error.isCertificate ? url.map(GitRemoteURL.displayHost) : nil) {
            return GitRemoteError.untrustedServer(host: host)
        }
        if error.isAuthentication, let url, let key = GitRemoteURL.credentialKey(url) {
            return GitRemoteError.authentication(key: key, url: url)
        }
        return GitServiceError.failed(error.message)
    }

    /// A network operation, refused first when a limitation blocks `kind`.
    private func network(_ kind: GitWriteKind? = nil, _ body: (GitRepository, GitTransportCallbacks) throws -> Void) throws {
        let transport = Self.transport(credentials, ssh)
        let repository: GitRepository
        do { repository = try GitRepository.open(at: root) } catch let error as GitError {
            throw GitServiceError.refused(GitLimitation.unsupportedRepository(error.message).description)
        }
        if let kind, let limitation = try? repository.blockingLimitation(for: kind) {
            throw GitServiceError.refused(limitation.description)
        }
        do { try body(repository, transport) } catch let error as GitError {
            let url = (try? repository.pushDestination()).flatMap { try? repository.remoteURL($0.remote, push: true) }
                ?? (try? repository.remotes().first.map { try repository.remoteURL($0) }) ?? nil
            throw Self.remoteError(error, url: transport.lastCredentialURL ?? url, transport: transport)
        }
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
    private func write<T>(_ kind: GitWriteKind, skippingHooks: Bool = false, _ body: (GitRepository) throws -> T) throws -> T {
        try withRepository { repository in
            if let limitation = try repository.blockingLimitation(for: kind, skippingHooks: skippingHooks) {
                throw GitServiceError.refused(limitation.description)
            }
            return try body(repository)
        }
    }
}
