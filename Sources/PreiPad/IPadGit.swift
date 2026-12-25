#if os(iOS)
import EditorCore
import Foundation
import PreWorkspaceUI
import SwiftUI
#if canImport(PreGit)
import PreGit
import PreSSH
#endif

/// Confirmation prompts for destructive Git actions on iPad. Cancel is always the default.
enum IPadGitConfirmation: Identifiable {
    case discard([GitChange])
    case discardHunk(path: String, patch: Data)
    case abort(GitOperation)
    case deleteBranch(name: String, force: Bool)
    case takeConflictSide(change: GitChange, choice: GitConflictChoice)
    case removeStaleLocks([String])

    var id: String {
        switch self {
        case .discard(let changes): "discard:\(changes.map(\.path).joined(separator: ","))"
        case .discardHunk(let path, _): "discardHunk:\(path)"
        case .abort(let op): "abort:\(op)"
        case .deleteBranch(let name, let force): "deleteBranch:\(name):\(force)"
        case .takeConflictSide(let change, let choice): "takeSide:\(change.path):\(choice == .ours)"
        case .removeStaleLocks(let locks): "staleLocks:\(locks.joined(separator: ","))"
        }
    }

    var title: String {
        switch self {
        case .discard(let changes):
            return changes.count == 1 ? "Discard changes to “\(changes[0].path)”?" : "Discard changes to \(changes.count) files?"
        case .discardHunk(let path, _):
            return "Discard this hunk in “\(path)”?"
        case .abort(let op):
            switch op {
            case .merge: return "Abort this merge?"
            case .rebase: return "Abort this rebase?"
            case .cherryPick: return "Abort this cherry-pick?"
            }
        case .deleteBranch(let name, let force):
            return force ? "Force delete unmerged branch “\(name)”?" : "Delete branch “\(name)”?"
        case .takeConflictSide(let change, let choice):
            let deleted = (choice == .ours ? change.index : change.worktree) == "D"
            return deleted ? "Resolve by deleting “\(change.path)”?"
                : "Replace “\(change.path)” with \(choice == .ours ? "Ours" : "Theirs")?"
        case .removeStaleLocks:
            return "Remove stale Git lock files?"
        }
    }

    var message: String {
        switch self {
        case .discard(let changes):
            let hasUntracked = changes.contains { $0.worktree == "?" }
            let hasTracked = changes.contains { $0.worktree != "?" }
            if hasUntracked && hasTracked {
                return "Tracked files return to their staged content; staged changes survive. Untracked files move to the Trash."
            } else if hasUntracked {
                return "Untracked files will be moved to the Trash."
            }
            return "Worktree edits return to their staged content. Staged changes survive."
        case .discardHunk:
            return "Reverses only this hunk in the working file. Staged changes survive."
        case .abort:
            return "Returns the repository to its state before the operation started."
        case .deleteBranch(_, let force):
            return force ? "Commits unique to this branch may become unreachable." : "Deletes the local branch."
        case .takeConflictSide(let change, _):
            return change.path
        case .removeStaleLocks(let locks):
            return "Only remove lock files if no other Git operation is running:\n\(locks.joined(separator: ", "))"
        }
    }

    var actionTitle: String {
        switch self {
        case .discard: "Discard"
        case .discardHunk: "Discard Hunk"
        case .abort: "Abort"
        case .deleteBranch(_, let force): force ? "Force Delete" : "Delete"
        case .takeConflictSide(_, let choice): choice == .ours ? "Take Ours" : "Take Theirs"
        case .removeStaleLocks: "Remove Lock Files"
        }
    }
}

/// Servers that asked for the typed credentials, recorded from libgit2's callback thread.
final class GitCredentialKeys: @unchecked Sendable {
    private let lock = NSLock()
    private var keys: Set<String> = []

    func insert(_ key: String) { lock.withLock { _ = keys.insert(key) } }

    /// The keys so far, clearing them.
    func take() -> Set<String> { lock.withLock { defer { keys = [] }; return keys } }
}

/// A server asking for credentials: shown as a prompt, then `retry` runs the operation again.
struct GitCredentialRequest: Identifiable {
    struct Entered: Sendable {
        var user: String
        var secret: String
    }

    /// `scheme://host[:port]`, the Keychain key.
    let key: String
    let host: String
    /// True when credentials were offered and refused, rather than none being stored.
    let refused: Bool
    var user: String
    var secret = ""
    let retry: @MainActor () -> Void

    var id: String { key }
}

extension IPadModel: GitChangesModel {
    static let authorNameKey = "PreGitAuthorName"
    static let authorEmailKey = "PreGitAuthorEmail"

    var gitAuthorName: String {
        get { UserDefaults.standard.string(forKey: Self.authorNameKey) ?? "" }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.authorNameKey)
            objectWillChange.send()
        }
    }

    var gitAuthorEmail: String {
        get { UserDefaults.standard.string(forKey: Self.authorEmailKey) ?? "" }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.authorEmailKey)
            objectWillChange.send()
        }
    }

    /// True when the open project has a `.git` folder or file, whether or not embedded Git can open it.
    var hasGitDirectory: Bool {
        guard let root = workspace?.root else { return false }
        return FileManager.default.fileExists(atPath: root.appending(path: ".git").path)
    }

    var gitService: (any GitService)? {
        #if canImport(PreGit)
        guard let root = git?.root else { return nil }
        let fallbackName = gitAuthorName.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackEmail = gitAuthorEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        return EmbeddedGitService(root: root, signature: { repository in
            let configName = (try? repository.configString("user.name"))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let configEmail = (try? repository.configString("user.email"))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let name = configName.isEmpty ? fallbackName : configName
            let email = configEmail.isEmpty ? fallbackEmail : configEmail
            guard !name.isEmpty, !email.isEmpty else {
                throw GitServiceError.failed("Set your author name and email in Settings › Git before committing.")
            }
            return GitSignature(name: name, email: email)
        }, credentials: gitCredentials, ssh: Self.gitSSH)
        #else
        return nil
        #endif
    }

    // MARK: Repository lifecycle & refresh

    func initializeRepository() {
        #if canImport(PreGit)
        guard let root = workspace?.root else { return }
        gitActionError = nil
        Task {
            let result = await Task.detached {
                Result { _ = try GitRepository.create(at: root, initialBranch: "main") }
            }.value
            switch result {
            case .success:
                refreshGit()
                open(.changes(count: 0))
            case .failure(let error):
                message = "Couldn’t initialize Git repository: \(error.localizedDescription)"
            }
        }
        #else
        message = "Embedded Git isn’t available in this build."
        #endif
    }

    func refreshGit() {
        #if canImport(PreGit)
        guard let root = workspace?.root else {
            clearGitState()
            return
        }
        guard FileManager.default.fileExists(atPath: root.appending(path: ".git").path) else {
            clearGitState()
            return
        }
        let token = UUID()
        gitRefreshToken = token
        let fallbackName = gitAuthorName
        let fallbackEmail = gitAuthorEmail
        Task {
            let outcome = await Task.detached { () -> GitRefreshOutcome in
                do {
                    let repo = try GitRepository.open(at: root)
                    let rawLimitations = (try? repo.limitations()) ?? []
                    let staleLocks = rawLimitations.flatMap { limitation -> [String] in
                        if case .staleLocks(let paths) = limitation { return paths }
                        return []
                    }
                    let nonLockLimitations = rawLimitations.filter {
                        if case .staleLocks = $0 { return false }
                        return true
                    }.map(\.description)
                    let service = EmbeddedGitService(root: root) { _ in
                        GitSignature(name: fallbackName, email: fallbackEmail)
                    }
                    let status = try await service.status()
                    let operation = try await service.operation()
                    let branches = (try? await service.branches().map(\.name)) ?? []
                    let remotes = (try? await service.remotes()) ?? []
                    let stagedStats = (try? await service.lineStats(staged: true)) ?? [:]
                    let unstagedStats = (try? await service.lineStats(staged: false)) ?? [:]
                    let untrackedStats = Self.untrackedLineStats(for: status.changes, root: root)
                    let recentHistory = (try? await service.history(limit: 5, skip: 0, path: nil)) ?? []
                    let commits = recentHistory.map { HistoryCommit($0).entry }
                    let mergeMsg = operation == .merge ? (try? await service.mergeMessage()) : nil
                    let canTrash = (try? FileManager.default.url(for: .trashDirectory, in: .userDomainMask,
                                                                 appropriateFor: root, create: true)) != nil
                    return .loaded(
                        status: status, canTrashUntracked: canTrash, commits: commits, branches: branches, remotes: remotes,
                        operation: operation, stagedLineStats: stagedStats, unstagedLineStats: unstagedStats,
                        untrackedLineStats: untrackedStats, limitations: nonLockLimitations,
                        staleLocks: staleLocks, mergeMessage: mergeMsg
                    )
                } catch let error as GitError {
                    return .unsupported(GitLimitation.unsupportedRepository(error.message).description)
                } catch {
                    return .unsupported(error.localizedDescription)
                }
            }.value
            guard gitRefreshToken == token, workspace?.root == root else { return }
            switch outcome {
            case .loaded(let status, let canTrashUntracked, let commits, let branches, let remotes, let operation,
                         let stagedLineStats, let unstagedLineStats, let untrackedLineStats,
                         let limitations, let staleLocks, let mergeMessage):
                let gitWorkspace = GitWorkspace(
                    root: root,
                    status: status,
                    canTrashUntracked: canTrashUntracked,
                    commits: commits,
                    branches: branches,
                    remotes: remotes,
                    operation: operation,
                    stagedLineStats: stagedLineStats,
                    unstagedLineStats: unstagedLineStats,
                    untrackedLineStats: untrackedLineStats
                )
                gitRepositoryError = nil
                gitLimitations = limitations
                gitStaleLocks = staleLocks
                let previousOperation = git?.operation
                // Creating a branch keeps the same tip, but Undo would now move a different ref.
                if git?.status.branch != status.branch { lastCommit = nil }
                git = gitWorkspace
                gitRevision += 1
                if gitWorkspace.operation == .merge, previousOperation != .merge,
                   GitCommit.isBlank(commitMessage), let mergeMessage, !mergeMessage.isEmpty {
                    commitMessage = mergeMessage
                }
                if let last = lastCommit, last.hash != gitWorkspace.status.oid {
                    lastCommit = nil
                }
            case .unsupported(let error):
                git = nil
                gitRepositoryError = error
                gitLimitations = [error]
                gitStaleLocks = []
                gitRevision += 1
            }
        }
        #else
        clearGitState()
        #endif
    }

    private enum GitRefreshOutcome: Sendable {
        case loaded(
            status: GitStatus,
            canTrashUntracked: Bool,
            commits: [SmartEntry],
            branches: [String],
            remotes: [String],
            operation: GitOperation?,
            stagedLineStats: [String: GitLineStat],
            unstagedLineStats: [String: GitLineStat],
            untrackedLineStats: [String: GitLineStat],
            limitations: [String],
            staleLocks: [String],
            mergeMessage: String?
        )
        case unsupported(String)
    }

    private nonisolated static func untrackedLineStats(for changes: [GitChange], root: URL) -> [String: GitLineStat] {
        var result: [String: GitLineStat] = [:]
        for change in changes where change.worktree == "?" {
            let url = root.appending(path: change.path)
            guard let data = try? Data(contentsOf: url), !data.contains(0) else { continue }
            let count = data.isEmpty ? 0 : data.reduce(0) { $0 + ($1 == 10 ? 1 : 0) } + (data.last == 10 ? 0 : 1)
            if count > 0 { result[change.path] = GitLineStat(added: count, removed: 0) }
        }
        return result
    }

    func clearGitState() {
        gitRefreshToken = nil
        git = nil
        gitRepositoryError = nil
        gitLimitations = []
        gitStaleLocks = []
        gitActionError = nil
        lastCommit = nil
        commitMessage = ""
        commitOptions = CommitOptions()
        commitHistory.filePath = nil
        changesTab = 0
        gitRevision += 1
    }

    // MARK: GitChangesModel (on-device generation not used on iPad yet)

    var commitShortcutEnabled: Bool { true }
    var canGenerateCommitMessages: Bool { false }
    var isGeneratingCommitMessage: Bool { false }
    var isAutoGeneratingCommitMessage: Bool { false }
    var activeSuggestedCommitMessage: String? { nil }
    var effectiveCommitMessage: String { commitMessage }
    var autoGenerateCommitMessageEnabled: Bool { false }

    func commitSuggestionContextKey(for git: GitWorkspace, options: CommitOptions) -> CommitSuggestionContextKey {
        CommitSuggestionContextKey(
            root: git.root, oid: git.status.oid, branch: git.status.branch, changes: git.status.changes,
            stagedLineStats: git.stagedLineStats, unstagedLineStats: git.unstagedLineStats,
            untrackedLineStats: git.untrackedLineStats, scope: options.scope, operation: git.operation
        )
    }

    func scheduleAutoCommitMessageIfNeeded() {}
    func generateCommitMessage() {}

    // MARK: Writes

    @discardableResult
    func runGitWrite<T>(_ action: @escaping @Sendable (any GitService) async throws -> T,
                        reloadFiles: Bool = false) async -> T? {
        guard let service = gitService else {
            gitActionError = gitRepositoryError ?? "No Git repository is open."
            return nil
        }
        gitActionError = nil
        defer {
            // Continue can write the next conflict before reporting it as an error.
            if reloadFiles { refreshContents() } else { refreshGit() }
        }
        do {
            return try await action(service)
        } catch {
            gitActionError = error.localizedDescription
            return nil
        }
    }

    func stage(_ changes: [GitChange]) {
        guard !changes.isEmpty, let root = git?.root else { return }
        Task {
            // Both the resolver and Changes (including Mark All Resolved) stage from disk.
            for change in changes where change.conflicted {
                guard git?.root == root, await saveAsync(root.appending(path: change.path)) else { return }
            }
            guard git?.root == root else { return }
            await runGitWrite { try await $0.stage(changes) }
        }
    }

    func unstage(_ changes: [GitChange]) {
        guard !changes.isEmpty else { return }
        Task { await runGitWrite { try await $0.unstage(changes) } }
    }

    func applyHunk(_ patch: Data, reverse: Bool) {
        Task { await runGitWrite { try await $0.applyToIndex(patch, reverse: reverse) } }
    }

    func requestDiscardHunk(path: String, patch: Data) {
        gitConfirmation = .discardHunk(path: path, patch: patch)
    }

    func discard(_ changes: [GitChange]) {
        guard !changes.isEmpty else { return }
        gitConfirmation = .discard(changes)
    }

    func commit(thenPush: Bool) {
        guard let repo = git, !isCommitting else { return }
        let plan = GitCommit.plan(message: commitMessage, status: repo.status, options: commitOptions,
                                  head: repo.head, operation: repo.operation)
        guard plan.blocker == nil else {
            gitActionError = plan.blocker
            return
        }
        let messageText = commitMessage
        let previous = repo.status.oid == "(initial)" ? nil : repo.status.oid
        let request = plan.request
        isCommitting = true
        gitActionError = nil
        Task {
            defer { isCommitting = false }
            guard let newHash = await runGitWrite({ try await $0.commit(messageText, request) }) else { return }
            commitMessage = ""
            commitOptions.amend = false
            lastCommit = MadeCommit(hash: newHash, previous: previous, message: messageText, amended: request.amend)
            if thenPush { push() }
        }
    }

    func setAmend(_ on: Bool) {
        commitOptions.amend = on
    }

    func undoLastCommit() {
        guard let made = lastCommit, let branch = git?.status.branch else { return }
        let hash = made.hash
        let previous = made.previous
        let restoredMessage = made.message
        Task {
            guard await runGitWrite({ service in
                let current = try await service.status()
                guard current.branch == branch, current.oid == hash else {
                    throw GitServiceError.failed("The branch or its latest commit changed. Nothing was undone.")
                }
                return try await service.undoCommit(previous: previous)
            }) != nil else { return }
            lastCommit = nil
            if GitCommit.isBlank(commitMessage) { commitMessage = restoredMessage }
        }
    }

    /// Undoes the latest commit however it was made: the branch moves back one commit,
    /// its changes stay staged and its message returns to an empty field.
    func undoHeadCommit(_ hash: String) {
        guard let git, git.status.oid == hash, git.operation == nil else { return }
        Task {
            guard let detail = await runGitWrite({ service -> GitCommitDetail in
                let detail = try await service.commitDetail(hash)
                try await service.undoCommit(previous: detail.parents.first)
                return detail
            }) else { return }
            if GitCommit.isBlank(commitMessage) { commitMessage = detail.message }
            lastCommit = nil
        }
    }

    func switchBranch(_ name: String) {
        guard git?.status.branch != name else { return }
        Task { await runGitWrite({ try await $0.switchBranch(name) }, reloadFiles: true) }
    }

    func newBranch() {
        newBranchName = ""
        isCreatingBranch = true
    }

    func confirmCreateBranch() {
        let name = newBranchName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        isCreatingBranch = false
        Task { await runGitWrite { try await $0.createBranch(name) } }
    }

    func mergeBranch(_ name: String) {
        gitActionError = "Merging branches isn’t available in embedded Git yet."
    }

    func cherryPick(_ ref: String) {
        gitActionError = "Cherry-picking isn’t available in embedded Git yet."
    }

    func promptCherryPick() {
        gitActionError = "Cherry-picking isn’t available in embedded Git yet."
    }

    func deleteBranch(_ name: String) {
        gitConfirmation = .deleteBranch(name: name, force: false)
    }

    func fetch() {
        Task { await runRemote("Fetching…", retry: { [weak self] in self?.fetch() }, reloadFiles: false) { try await $0.fetch() } }
    }

    /// Fast-forwards, or merges and commits; a conflict leaves the merge in Changes.
    func pull() {
        Task { await runRemote("Pulling…", retry: { [weak self] in self?.pull() }, reloadFiles: true) { try await $0.pull() } }
    }

    func push() {
        Task { await runRemote("Pushing…", retry: { [weak self] in self?.push() }, reloadFiles: false) { try await $0.push(force: false) } }
    }

    /// `--force-with-lease`: replaces the remote branch only while it is where this iPad last saw it.
    func forcePush() {
        Task {
            await runRemote("Force pushing…", retry: { [weak self] in self?.forcePush() }, reloadFiles: false) {
                try await $0.push(force: true)
            }
        }
    }

    /// Runs one remote command at a time. Refused or missing credentials ask for new ones and
    /// run it again; a push the remote rejects as behind offers Pull or Force Push. Local work
    /// is never touched by a failure here.
    private func runRemote(_ title: String, retry: @escaping @MainActor () -> Void, reloadFiles: Bool,
                           _ body: @escaping @Sendable (any GitService) async throws -> Void) async {
        guard remoteAction == nil else { return }
        guard let service = gitService else {
            gitActionError = gitRepositoryError ?? "No Git repository is open."
            return
        }
        let root = git?.root
        let branch = git?.status.branch
        remoteAction = title
        gitActionError = nil
        defer {
            remoteAction = nil
            if reloadFiles { refreshContents() } else { refreshGit() }
        }
        do {
            try await body(service)
            saveEnteredCredentials()
        } catch {
            // Reads the server's key first, so what follows still checks the project in front.
            let serverRequest = await GitServerRequest.make(for: error, retry: retry)
            // Another project or branch opened meanwhile: Pull, Force Push and a retry would act
            // on it, not on what this command ran in, so only report the failure.
            guard git?.root == root, git?.status.branch == branch else {
                pendingGitCredentials = [:]
                gitActionError = error.localizedDescription
                return
            }
            if case GitServiceError.pushRejected = error {
                pushRejectedBranch = branch
            } else if let serverRequest {
                pendingGitCredentials = [:]
                gitServerRequest = serverRequest
            } else {
                handleRemoteFailure(error, retry: retry)
            }
        }
    }

    func handleRemoteFailure(_ error: Error, retry: @escaping @MainActor () -> Void) {
        #if canImport(PreGit)
        if case GitRemoteError.authentication(let key, let url) = error {
            let entered = pendingGitCredentials.removeValue(forKey: key)
            let stored = GitCredentialStore().credential(for: url)
            gitCredentialRequest = GitCredentialRequest(key: key, host: GitRemoteURL.displayHost(url),
                                                        refused: entered != nil || stored != nil,
                                                        user: entered?.user ?? stored?.user ?? "", retry: retry)
            return
        }
        #endif
        gitActionError = error.localizedDescription
    }

    /// Offers what the user typed on the next attempt; it reaches the Keychain only after it works.
    func submitCredentials(_ request: GitCredentialRequest) {
        gitCredentialRequest = nil
        let user = request.user.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !user.isEmpty, !request.secret.isEmpty else { return }
        pendingGitCredentials[request.key] = .init(user: user, secret: request.secret)
        request.retry()
    }

    /// Saves typed credentials a server asked for during the operation that just succeeded;
    /// ones never requested (a public repository) aren't proof of anything and are dropped.
    func saveEnteredCredentials() {
        #if canImport(PreGit)
        let entered = pendingGitCredentials
        pendingGitCredentials = [:]
        let requested = requestedGitCredentialKeys.take()
        for (key, credential) in entered where requested.contains(key) {
            do {
                try GitCredentialStore().save(GitCredential(user: credential.user, secret: credential.secret), for: key)
            } catch {
                gitActionError = error.localizedDescription
            }
        }
        #endif
    }

    #if canImport(PreGit)
    /// Typed credentials first, then the Keychain's, for the server a URL names.
    var gitCredentials: EmbeddedGitService.Credentials {
        let entered = pendingGitCredentials
        let requested = requestedGitCredentialKeys
        return { url in
            if let key = GitRemoteURL.credentialKey(url), let typed = entered[key] {
                requested.insert(key)
                return GitCredential(user: typed.user, secret: typed.secret)
            }
            return GitCredentialStore().credential(for: url)
        }
    }

    /// SSH remotes sign in with this iPad's own key, to servers trusted in Pre.
    nonisolated static let gitSSH: EmbeddedGitService.SSH = {
        GitSSHAccess(key: try? DeviceSSHKey.loadOrCreate(), trustedKeys: .trusted)
    }
    #endif

    enum CloneOutcome {
        case cloned
        case preview(String)
        case failed(String)
        /// The server wants credentials (`refused`: the ones offered didn't work).
        case needsCredentials(host: String, refused: Bool)
        /// An SSH server's key or this iPad's needs attention first.
        case server(GitServerRequest)
    }

    /// Clones `url` into a new project in On My iPad › Pre, offering `credential` (typed in
    /// the clone sheet) before the Keychain's. The clone is made in a temporary folder and moved
    /// into place only when complete, so an interrupted clone leaves no project behind.
    func cloneRepository(from rawURL: String, named rawName: String, credential: GitCredentialRequest.Entered?, preview: Bool = false) async -> CloneOutcome {
        #if canImport(PreGit)
        let url = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"), !name.contains(":") else {
            return .failed("Choose a folder name without “/” or “:” that doesn’t start with a period.")
        }
        let destination = library.documents.appending(path: name, directoryHint: .isDirectory)
        guard !FileManager.default.fileExists(atPath: destination.path) else { return .failed("A project named “\(name)” already exists.") }
        let staging = FileManager.default.temporaryDirectory.appending(path: "Clone-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: staging) }
        _ = requestedGitCredentialKeys.take()
        if let credential, let key = GitRemoteURL.credentialKey(url) { pendingGitCredentials = [key: credential] }
        let credentials = gitCredentials
        do {
            if preview {
                defer { pendingGitCredentials = [:] }
                return .preview(try await Task.detached { try EmbeddedGitService.previewBranch(url, credentials: credentials, ssh: Self.gitSSH) }.value)
            }
            try await Task.detached { try await EmbeddedGitService.clone(url, into: staging, credentials: credentials, ssh: Self.gitSSH) }.value
            try FileManager.default.moveItem(at: staging, to: destination)
        } catch {
            if case GitRemoteError.authentication(let key, let url) = error {
                let offered = pendingGitCredentials.removeValue(forKey: key) != nil || GitCredentialStore().credential(for: url) != nil
                return .needsCredentials(host: GitRemoteURL.displayHost(url), refused: offered)
            }
            pendingGitCredentials = [:]
            if let request = await GitServerRequest.make(for: error, retry: {}) { return .server(request) }
            return .failed(error.localizedDescription)
        }
        saveEnteredCredentials()
        refreshProjects()
        if let project = library.projects.first(where: { $0.location == .appManaged(name: name) }) { select(project.id) }
        return .cloned
        #else
        return .failed("Embedded Git isn’t available in this build.")
        #endif
    }

    func continueOperation() {
        Task { await runGitWrite({ try await $0.continueOperation() }, reloadFiles: true) }
    }

    func abortOperation() {
        guard let op = git?.operation else { return }
        gitConfirmation = .abort(op)
    }

    func requestTakeConflictSide(_ change: GitChange, _ choice: GitConflictChoice) {
        gitConfirmation = .takeConflictSide(change: change, choice: choice)
    }

    func requestRemoveStaleLocks() {
        guard !gitStaleLocks.isEmpty else { return }
        gitConfirmation = .removeStaleLocks(gitStaleLocks)
    }

    func confirmGitAction(_ confirmation: IPadGitConfirmation) {
        gitConfirmation = nil
        switch confirmation {
        case .discard(let changes):
            let tracked = changes.filter { $0.worktree != "?" && !$0.conflicted && $0.worktree != "." }
            let untracked = changes.filter { $0.worktree == "?" }
            let root = git?.root
            Task {
                if !untracked.isEmpty, let root {
                    for change in untracked {
                        let url = root.appending(path: change.path)
                        do {
                            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                        } catch {
                            gitActionError = "Couldn’t move “\(change.path)” to the Trash: \(error.localizedDescription)"
                            continue
                        }
                        if buffers[url]?.isEdited != true {
                            dropFileState(at: url)
                        }
                    }
                }
                if !tracked.isEmpty {
                    await runGitWrite({ try await $0.discard(tracked) }, reloadFiles: true)
                } else {
                    refreshContents()
                    refreshGit()
                }
            }
        case .discardHunk(_, let patch):
            Task { await runGitWrite({ try await $0.discardHunk(patch) }, reloadFiles: true) }
        case .abort:
            Task { await runGitWrite({ try await $0.abortOperation() }, reloadFiles: true) }
        case .deleteBranch(let name, let force):
            Task {
                guard let service = gitService else { return }
                gitActionError = nil
                do {
                    try await service.deleteBranch(name, force: force)
                    refreshGit()
                } catch GitServiceError.unmerged {
                    gitConfirmation = .deleteBranch(name: name, force: true)
                } catch {
                    gitActionError = error.localizedDescription
                }
            }
        case .takeConflictSide(let change, let choice):
            Task {
                guard await runGitWrite({ try await $0.takeConflictSide(change, choice) }, reloadFiles: true) != nil else { return }
                if let root = git?.root {
                    let url = root.appending(path: change.path)
                    let deleted = (choice == .ours ? change.index : change.worktree) == "D"
                    if deleted {
                        dropFileState(at: url)
                    } else {
                        reload(url)
                    }
                }
            }
        case .removeStaleLocks:
            #if canImport(PreGit)
            guard let root = git?.root ?? workspace?.root else { return }
            Task {
                let result = await Task.detached {
                    Result { try GitRepository.open(at: root).removeStaleLocks() }
                }.value
                switch result {
                case .success:
                    gitActionError = nil
                    refreshGit()
                case .failure(let error):
                    gitActionError = error.localizedDescription
                }
            }
            #endif
        }
    }

    func showChanges(_ diff: SmartEntry, of change: GitChange?, group: String) {
        open(diff)
    }

    // MARK: Diff & patch loading

    func loadPatch(for entry: SmartEntry) async -> (text: String, hunks: GitHunkPatch?) {
        guard let service = gitService, let repo = git else { return ("", nil) }
        if entry.kind == .commit {
            let hash = entry.detail ?? String(entry.id.dropFirst("git-commit/".count))
            let data = (try? await service.displayPatch(.commit(hash))) ?? Data()
            return (String(decoding: data, as: UTF8.self), nil)
        }
        guard entry.kind == .diff, let group = entry.detail else { return ("", nil) }
        let path = entry.title
        let change = repo.status.changes.first { $0.path == path }
        switch group {
        case "Staged":
            let raw = (try? await service.patch(path, staged: true)) ?? Data()
            if let hunkPatch = GitHunkPatch(raw) {
                return (String(decoding: raw, as: UTF8.self), hunkPatch)
            }
            let display = (try? await service.displayPatch(.staged(path, original: change?.original))) ?? Data()
            return (String(decoding: display, as: UTF8.self), nil)
        case "Unstaged":
            let raw = (try? await service.patch(path, staged: false)) ?? Data()
            if let hunkPatch = GitHunkPatch(raw) {
                return (String(decoding: raw, as: UTF8.self), hunkPatch)
            }
            let display = (try? await service.displayPatch(.unstaged(path, original: change?.original))) ?? Data()
            return (String(decoding: display, as: UTF8.self), nil)
        case "Untracked":
            let display = (try? await service.displayPatch(.untracked(path))) ?? Data()
            return (String(decoding: display, as: UTF8.self), nil)
        default:
            let display = (try? await service.displayPatch(.sinceHead(path, original: change?.original, untracked: change?.worktree == "?"))) ?? Data()
            return (String(decoding: display, as: UTF8.self), nil)
        }
    }
}
#endif
