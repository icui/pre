#if os(iOS)
import EditorCore
import Foundation
import PreHostUI
import PreWorkspaceUI
import SwiftUI
#if canImport(PreGit)
import PreGit
import PreSSH
#endif

/// Confirmation prompts for destructive Git actions on iPad. Cancel is always the default.
enum IPadGitConfirmation: Identifiable {
    /// `reach`: the synced copies that follow the discard.
    case discard([GitChange], reach: RemoteChangesState.DiscardReach)
    case discardHunk(path: String, patch: Data, reach: RemoteChangesState.DiscardReach)
    case abort(GitOperation)
    case deleteBranch(name: String, force: Bool)
    case takeConflictSide(change: GitChange, choice: GitConflictChoice)
    /// Conflicted files to stage, and those that still hold conflict markers.
    case markResolved([GitChange], marked: [String])
    case revertTo(hash: String, subject: String)
    case removeStaleLocks([String])

    var id: String {
        switch self {
        case .discard(let changes, _): "discard:\(changes.map(\.path).joined(separator: ","))"
        case .discardHunk(let path, _, _): "discardHunk:\(path)"
        case .abort(let op): "abort:\(op)"
        case .deleteBranch(let name, let force): "deleteBranch:\(name):\(force)"
        case .takeConflictSide(let change, let choice): "takeSide:\(change.path):\(choice == .ours)"
        case .markResolved(_, let marked): "markResolved:\(marked.joined(separator: ","))"
        case .revertTo(let hash, _): "revertTo:\(hash)"
        case .removeStaleLocks(let locks): "staleLocks:\(locks.joined(separator: ","))"
        }
    }

    /// The same wording as the Mac's confirmation sheets.
    private var prompt: GitDiscard.Prompt {
        switch self {
        case .discard(let changes, let reach):
            reach.prompt(for: changes) ?? .init(message: "There is nothing to discard.", information: "", confirmTitle: "OK")
        case .discardHunk(let path, _, let reach): reach.hunkPrompt(file: path)
        case .abort(let operation): GitPrompts.abort(operation)
        case .deleteBranch(let name, let force): GitPrompts.deleteBranch(name, unmerged: force)
        case .takeConflictSide(let change, let choice):
            GitPrompts.takeConflictSide(change, choice)
        case .markResolved(_, let marked): GitPrompts.markResolved(marked)
        case .revertTo(let hash, _): GitPrompts.revertTo(hash)
        case .removeStaleLocks(let locks):
            .init(message: "Remove stale Git lock files?",
                  information: "Only remove lock files if no other Git operation is running:\n\(locks.joined(separator: ", "))",
                  confirmTitle: "Remove Lock Files")
        }
    }

    var title: String { prompt.message }
    var message: String { prompt.information }
    var actionTitle: String { prompt.confirmTitle }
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
    nonisolated static let authorNameKey = "PreGitAuthorName"
    nonisolated static let authorEmailKey = "PreGitAuthorEmail"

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
        return EmbeddedGitService(root: root, signature: Self.commitSignature, credentials: gitCredentials, ssh: Self.gitSSH)
        #else
        return nil
        #endif
    }

    #if canImport(PreGit)
    /// Who commits are by, here and in a host's worktree: the repository's own setting, then Settings › Git.
    nonisolated static let commitSignature: EmbeddedGitService.Signature = { repository in
        func value(_ config: String, _ setting: String) -> String {
            let own = (try? repository.configString(config))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return own.isEmpty ? (UserDefaults.standard.string(forKey: setting) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) : own
        }
        let name = value("user.name", authorNameKey), email = value("user.email", authorEmailKey)
        guard !name.isEmpty, !email.isEmpty else {
            throw GitServiceError.failed("Set your author name and email in Settings › Git before committing.")
        }
        return GitSignature(name: name, email: email)
    }
    #endif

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
                    let recentHistory = (try? await service.history(limit: SettingKey<Int>.loadedCommitCount, skip: 0, path: nil)) ?? []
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
                // Amend was meant for the commit that was HEAD.
                if commitOptions.amend, let old = git, old.root == gitWorkspace.root,
                   old.status.oid != status.oid || old.status.branch != status.branch {
                    setAmend(false)
                }
                // Creating a branch keeps the same tip, but Undo would now move a different ref.
                if git?.status.branch != status.branch { lastCommit = nil }
                git = gitWorkspace
                gitRevision += 1
                if gitWorkspace.operation == .merge, previousOperation != .merge,
                   GitCommit.isBlank(commitMessage), let mergeMessage, !mergeMessage.isEmpty {
                    commitMessage = mergeMessage
                    mergePrefill = mergeMessage
                }
                if let last = lastCommit, last.hash != gitWorkspace.status.oid {
                    lastCommit = nil
                }
                reconcileAutoCommitMessage()
                scheduleAutoCommitMessageIfNeeded()
            case .unsupported(let error):
                git = nil
                gitRepositoryError = error
                gitLimitations = [error]
                gitStaleLocks = []
                clearAutoCommitMessage()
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
        amendPrefill = nil
        mergePrefill = nil
        commitOptions = .remembered
        commitHistory.filePath = nil
        branchChanges.reset()
        clearAutoCommitMessage()
        commitMessageTask?.cancel()
        commitMessageTask = nil
        isGeneratingCommitMessage = false
        remoteChanges.reset()
        gitRevision += 1
    }

    // MARK: Remote Prefetch & On-Device Commit Messages

    func isHostBusy(_ hostID: UUID) -> Bool {
        chats.sessions.contains { $0.isRunning && $0.place?.host.hostID == hostID && $0.place?.worktree == nil }
            || remoteTasks.contains { id, remote in
                remote.record.hostID == hostID && remote.record.worktree == nil && taskRuns.run(id)?.isRunning == true
            }
    }

    func scheduleRemotePrefetch() {
        guard let root = git?.root, let hostSync else { return }
        remoteChanges.scheduleBackgroundPrefetch(
            sync: hostSync,
            root: root,
            chosenHost: runHost?.id,
            drafts: { [weak self] in self?.unsavedDrafts(in: root) ?? [:] },
            policy: settings.remotePrefetchPolicy,
            isHostBusy: { [weak self] hostID in self?.isHostBusy(hostID) ?? false },
            onReady: { [weak self] in self?.scheduleAutoCommitMessageIfNeeded() }
        )
    }

    var intelligenceProvider: any InterfaceIntelligenceProvider {
        guard settings.bool(for: .intelligenceEnabled) else {
            return CuratedInterfaceIntelligence(availability: .disabledInSettings)
        }
        if let fixtureName = UserDefaults.standard.string(forKey: "PreIntelligenceFixture"), !fixtureName.isEmpty {
            if fixtureName.lowercased() == "unavailable" {
                return FixtureInterfaceIntelligence.unavailable(.appleIntelligenceNotEnabled)
            }
            return FixtureInterfaceIntelligence(
                availability: .available(variant: "Fixture AFM3", contextSize: 8192),
                defaultCommitMessage: "Update workspace changes",
                registry: SettingsRegistry.builtIn
            )
        }
        return AFM3InterfaceIntelligence.shared
    }

    var intelligenceAvailability: InterfaceModelAvailability {
        intelligenceProvider.availability()
    }

    var commitShortcutEnabled: Bool { true }
    var canGenerateCommitMessages: Bool { intelligenceAvailability.isAvailable }
    var autoGenerateCommitMessageEnabled: Bool {
        settings.bool(for: .intelligenceEnabled)
            && settings.bool(for: .intelligenceAutoGenerateCommitMessage)
    }

    func commitSuggestionContextKey(for git: GitWorkspace, options: CommitOptions) -> CommitSuggestionContextKey {
        let remoteKey: RemoteCommitSuggestionKey? =
            git.status.changes.isEmpty && git.operation == nil && !options.amend
                ? remoteChanges.suggestionKey(for: git.root)
                : nil
        return CommitSuggestionContextKey(
            root: git.root, oid: git.status.oid, branch: git.status.branch, changes: git.status.changes,
            stagedLineStats: git.stagedLineStats, unstagedLineStats: git.unstagedLineStats,
            untrackedLineStats: git.untrackedLineStats, scope: options.scope, operation: git.operation,
            remote: remoteKey
        )
    }

    var activeSuggestedCommitMessage: String? {
        guard autoGenerateCommitMessageEnabled,
              !commitOptions.amend,
              let git,
              let suggested = suggestedCommitMessage,
              !GitCommit.isBlank(suggested),
              suggestedCommitMessageKey == commitSuggestionContextKey(for: git, options: commitOptions) else {
            return nil
        }
        return suggested
    }

    var effectiveCommitMessage: String {
        if !GitCommit.isBlank(commitMessage) {
            return commitMessage
        }
        if let suggested = activeSuggestedCommitMessage {
            return suggested
        }
        return commitMessage
    }

    func cancelAutoCommitMessageGeneration() {
        autoCommitMessageTask?.cancel()
        autoCommitMessageTask = nil
        autoCommitMessageInFlightKey = nil
        isAutoGeneratingCommitMessage = false
        promoteAutoCommitMessage = false
    }

    func clearAutoCommitMessage() {
        cancelAutoCommitMessageGeneration()
        suggestedCommitMessage = nil
        suggestedCommitMessageKey = nil
    }

    func reconcileAutoCommitMessage() {
        guard let git else {
            clearAutoCommitMessage()
            return
        }
        let contextKey = commitSuggestionContextKey(for: git, options: commitOptions)
        if suggestedCommitMessageKey != contextKey {
            suggestedCommitMessage = nil
            suggestedCommitMessageKey = nil
        }
        if autoCommitMessageInFlightKey != contextKey {
            cancelAutoCommitMessageGeneration()
        }
    }

    var branchChangesContext: BranchChangesContext {
        BranchChangesContext(git: git, service: gitService, revision: gitRevision, defaultBranch: settings.configuredDefaultBranch,
                             targets: { [weak self] worktree in self?.git.flatMap { self?.hostSync?.branchTarget(worktree, root: $0.root) } })
    }

    func scheduleAutoCommitMessageIfNeeded() {
        guard autoGenerateCommitMessageEnabled,
              let git,
              !isCommitting else {
            clearAutoCommitMessage()
            return
        }
        if commitOptions.amend { return }
        let options = commitOptions
        let contextKey = commitSuggestionContextKey(for: git, options: options)
        let targetsRemote = contextKey.remote != nil
        let plan = GitCommit.plan(message: "x", status: git.status, options: options, head: git.head,
                                  operation: git.operation)
        if targetsRemote {
            guard contextKey.remote?.hasLoadedDiffs == true else {
                if suggestedCommitMessageKey != contextKey {
                    suggestedCommitMessage = nil
                    suggestedCommitMessageKey = nil
                }
                return
            }
        } else {
            guard plan.blocker == nil else {
                clearAutoCommitMessage()
                return
            }
        }
        let provider = intelligenceProvider
        guard provider.availability().isAvailable else {
            clearAutoCommitMessage()
            return
        }
        if suggestedCommitMessageKey != contextKey {
            suggestedCommitMessage = nil
            suggestedCommitMessageKey = nil
        }
        if suggestedCommitMessageKey == contextKey && suggestedCommitMessage != nil {
            return
        }
        if autoCommitMessageInFlightKey == contextKey && autoCommitMessageTask != nil {
            return
        }
        guard GitCommit.isBlank(commitMessage), !isGeneratingCommitMessage else {
            return
        }

        autoCommitMessageTask?.cancel()
        autoCommitMessageInFlightKey = contextKey
        promoteAutoCommitMessage = false
        isAutoGeneratingCommitMessage = true
        let root = git.root

        autoCommitMessageTask = Task {
            defer {
                if self.autoCommitMessageInFlightKey == contextKey {
                    self.autoCommitMessageInFlightKey = nil
                    self.autoCommitMessageTask = nil
                    self.isAutoGeneratingCommitMessage = false
                    self.promoteAutoCommitMessage = false
                }
            }
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled,
                  self.autoGenerateCommitMessageEnabled,
                  self.git?.root == root,
                  let currentGit = self.git,
                  self.commitSuggestionContextKey(for: currentGit, options: self.commitOptions) == contextKey else {
                return
            }
            let request: CommitMessageRequest
            if targetsRemote {
                guard let remoteRequest = self.remoteChanges.commitMessageRequest(
                    for: currentGit.root, branch: currentGit.status.branch
                ) else { return }
                request = remoteRequest
            } else {
                guard let service = self.gitService else { return }
                var newCommitOptions = self.commitOptions
                newCommitOptions.amend = false
                let currentPlan = GitCommit.plan(message: "x", status: currentGit.status, options: newCommitOptions,
                                                 head: currentGit.head, operation: currentGit.operation)
                guard currentPlan.blocker == nil else { return }
                request = await GitCommitMessageBuilder.build(
                    for: currentGit, plan: currentPlan, amend: false, service: service
                )
            }
            guard !Task.isCancelled,
                  self.autoGenerateCommitMessageEnabled,
                  self.git?.root == root,
                  let latestGit = self.git,
                  self.commitSuggestionContextKey(for: latestGit, options: self.commitOptions) == contextKey else {
                return
            }
            if let generated = await provider.generateCommitMessage(request) {
                guard !Task.isCancelled,
                      self.autoGenerateCommitMessageEnabled,
                      self.git?.root == root,
                      let finalGit = self.git,
                      self.commitSuggestionContextKey(for: finalGit, options: self.commitOptions) == contextKey else {
                    return
                }
                self.suggestedCommitMessage = generated
                self.suggestedCommitMessageKey = contextKey
                if self.promoteAutoCommitMessage && GitCommit.isBlank(self.commitMessage) {
                    self.commitMessage = generated
                }
            }
        }
    }

    func generateCommitMessage() {
        guard let git, !isGeneratingCommitMessage, !isCommitting else { return }
        let options = commitOptions
        let contextKey = commitSuggestionContextKey(for: git, options: options)
        let targetsRemote = contextKey.remote != nil
        let plan = GitCommit.plan(message: "x", status: git.status, options: options, head: git.head,
                                  operation: git.operation)
        guard targetsRemote || plan.blocker == nil else { return }
        let provider = intelligenceProvider
        guard provider.availability().isAvailable else { return }

        if let suggested = activeSuggestedCommitMessage {
            commitMessage = suggested
            return
        }

        if isAutoGeneratingCommitMessage, autoCommitMessageInFlightKey == contextKey, GitCommit.isBlank(commitMessage) {
            promoteAutoCommitMessage = true
            return
        }

        let root = git.root
        let startingMessage = commitMessage
        commitMessageTask?.cancel()
        cancelAutoCommitMessageGeneration()
        isGeneratingCommitMessage = true
        gitActionError = nil

        commitMessageTask = Task {
            defer {
                isGeneratingCommitMessage = false
                commitMessageTask = nil
            }
            let request: CommitMessageRequest
            var requestRemoteKey: RemoteCommitSuggestionKey?
            if targetsRemote {
                if !self.remoteChanges.hasLoadedDiffs {
                    _ = await self.remoteChanges.ensureDiffsForCommitMessage(
                        for: git.root,
                        drafts: { [weak self] in self?.unsavedDrafts(in: git.root) ?? [:] },
                        maxBytes: max(4 << 20, self.settings.remotePrefetchPolicy.maxBytes)
                    )
                }
                guard !Task.isCancelled, self.git?.root == root,
                      let currentRemoteKey = self.remoteChanges.suggestionKey(for: git.root),
                      let expectedRemoteKey = contextKey.remote,
                      currentRemoteKey.matchesTarget(expectedRemoteKey),
                      let remoteRequest = self.remoteChanges.commitMessageRequest(
                          for: git.root, branch: git.status.branch
                      ) else {
                    if !Task.isCancelled, self.git?.root == root,
                       self.remoteChanges.suggestionKey(for: git.root)?.hostID == contextKey.remote?.hostID {
                        self.gitActionError = "Couldn’t generate a commit message."
                    }
                    return
                }
                requestRemoteKey = currentRemoteKey
                request = remoteRequest
            } else {
                guard let service = self.gitService else { return }
                request = await GitCommitMessageBuilder.build(
                    for: git, plan: plan, amend: options.amend, service: service
                )
            }
            guard !Task.isCancelled, self.git?.root == root else { return }
            if let generated = await provider.generateCommitMessage(request) {
                guard !Task.isCancelled, let currentGit = self.git, currentGit.root == root else { return }
                let finalKey = self.commitSuggestionContextKey(for: currentGit, options: self.commitOptions)
                if let requestRemoteKey {
                    guard let currentRemote = finalKey.remote, currentRemote.matchesTarget(requestRemoteKey) else { return }
                }
                if self.autoGenerateCommitMessageEnabled, !options.amend,
                   requestRemoteKey != nil || finalKey == contextKey {
                    self.suggestedCommitMessage = generated
                    self.suggestedCommitMessageKey = finalKey
                }
                if self.commitMessage == startingMessage {
                    self.commitMessage = generated
                }
            } else if !Task.isCancelled, self.git?.root == root {
                if let requestRemoteKey,
                   self.remoteChanges.suggestionKey(for: root)?.matchesTarget(requestRemoteKey) != true {
                    return
                }
                self.gitActionError = "Couldn’t generate a commit message."
            }
        }
    }

    // MARK: Writes

    /// A write that `movesBranch` is refused while a remote commit is being made.
    @discardableResult
    func runGitWrite<T>(movesBranch: Bool = false, _ action: @escaping @Sendable (any GitService) async throws -> T,
                        reloadFiles: Bool = false) async -> T? {
        if movesBranch, isCommittingRemoteChanges {
            gitActionError = GitServiceError.committingRemoteChanges.message
            return nil
        }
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
        // Conflict markers left in a file are probably a mistake, so ask before staging them.
        let marked = changes.filter(\.conflicted).filter { change in
            let url = root.appending(path: change.path)
            guard let text = buffers[url]?.text ?? (try? String(contentsOf: url, encoding: .utf8)) else { return false }
            return GitConflictMarkers(text).hasMarkers
        }
        guard marked.isEmpty else {
            gitConfirmation = .markResolved(changes, marked: marked.map(\.path))
            return
        }
        stageNow(changes)
    }

    private func stageNow(_ changes: [GitChange]) {
        guard let root = git?.root else { return }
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
        gitConfirmation = .discardHunk(path: path, patch: patch, reach: discardReach(of: [path]))
    }

    private func discardReach(of paths: [String], untracked: [String] = []) -> RemoteChangesState.DiscardReach {
        guard let root = git?.root, let hostSync else { return .init() }
        return remoteChanges.discardReach(of: paths, untracked: untracked, root: root, chosenHost: runHost?.id, sync: hostSync)
    }

    func discard(_ changes: [GitChange]) {
        guard !changes.isEmpty else { return }
        gitConfirmation = .discard(changes, reach: discardReach(of: changes.map(\.path), untracked: GitDiscard.untracked(changes)))
    }

    func commit(thenPush: Bool) {
        guard let repo = git, !isCommitting else { return }
        let messageText = effectiveCommitMessage
        let plan = GitCommit.plan(message: messageText, status: repo.status, options: commitOptions,
                                  head: repo.head, operation: repo.operation)
        guard plan.blocker == nil else {
            gitActionError = plan.blocker
            return
        }
        let previous = repo.status.oid == "(initial)" ? nil : repo.status.oid
        let request = plan.request
        isCommitting = true
        gitActionError = nil
        Task {
            defer { isCommitting = false }
            guard let newHash = await runGitWrite({ try await $0.commit(messageText, request) }) else { return }
            if commitMessage == messageText { commitMessage = "" }
            clearAutoCommitMessage()
            commitOptions.amend = false
            amendPrefill = nil
            mergePrefill = nil
            lastCommit = MadeCommit(hash: newHash, previous: previous, message: messageText, amended: request.amend)
            if let service = gitService {
                await markCommittedChatReviews(in: repo.root, service: service, amendedFrom: request.amend ? previous : nil)
            }
            if thenPush { push() }
        }
    }

    /// Commits files Remote Changes just wrote, always in the repository they're in. The window's own state changes
    /// only while that project is still open. After a failure the files stay under Working Changes, with the message.
    func commitRetrieved(_ paths: Set<String>, from hostID: UUID, message: String, options: CommitOptions, thenPush: Bool, service: any GitService) async -> RemoteChangesContext.CommitResult {
        var isOpen: Bool { git?.root == service.root }
        guard !isOpen || !isCommitting else { return .failed("Another commit is running.") }
        let previous = git?.status.oid
        let marksCommitting = isOpen
        if marksCommitting { isCommitting = true }
        defer {
            if marksCommitting { isCommitting = false }
            if isOpen { refreshGit() }
        }
        let made: String
        do {
            made = try await service.commit(paths: paths, message: message, signOff: options.signOff, skipHooks: options.skipHooks)
        } catch {
            if isOpen, GitCommit.isBlank(commitMessage) { commitMessage = message }
            return .failed(error.localizedDescription)
        }
        if isOpen {
            gitActionError = nil
            if commitMessage == message { commitMessage = "" }
            clearAutoCommitMessage()
            lastCommit = MadeCommit(hash: made, previous: previous == "(initial)" ? nil : previous, message: message, amended: false)
            await markCommittedChatReviews(in: service.root, service: service, amendedFrom: nil, retrievedFrom: (hostID, paths))
            if thenPush { push() }
        }
        return .made(made)
    }

    /// Marks unreviewed agent runs as reviewed when their non-reverted files were included in
    /// the commit just made and have no remaining uncommitted changes or unretrieved host changes.
    private func markCommittedChatReviews(
        in root: URL,
        service: any GitService,
        amendedFrom: String?,
        retrievedFrom: (host: UUID, paths: Set<String>)? = nil
    ) async {
        guard chats.sessions.contains(where: { $0.reviews.contains(where: { !$0.isReviewed }) }) else { return }
        let source: GitSummarySource = if let amendedFrom, !amendedFrom.isEmpty {
            .commits(from: amendedFrom, to: "HEAD")
        } else {
            .commit("HEAD")
        }
        guard let committed = try? await service.summary(source), let status = try? await service.status() else { return }

        let resolvedRoot = root.resolvingSymlinksInPath()
        let canonical = { (base: URL, relative: String) in
            base.appending(path: relative, directoryHint: .notDirectory).standardizedFileURL.path
        }

        let committedPaths = Set(committed.files.flatMap { [$0.path] + ($0.original.map { [$0] } ?? []) }
            .map { canonical(resolvedRoot, $0) })
        guard !committedPaths.isEmpty else { return }

        var dirtyPaths: Set<String> = []
        for change in status.changes {
            dirtyPaths.insert(canonical(resolvedRoot, change.path))
            if let original = change.original {
                dirtyPaths.insert(canonical(resolvedRoot, original))
            }
        }

        var updated = chats
        if updated.markReviewedForCommit(
            committedPaths: committedPaths,
            dirtyPaths: dirtyPaths,
            normalize: { canonical(resolvedRoot, $0) },
            normalizeHostPath: { canonical(resolvedRoot, $0) },
            isPendingOnHost: { [hostSync] hostID, path, editedAt in
                if let retrievedFrom, retrievedFrom.host == hostID, retrievedFrom.paths.contains(path) {
                    return false
                }
                return hostSync?.isPendingOnHost(hostID, path: path, editedAt: editedAt, in: root, retrievedFrom: retrievedFrom) ?? true
            }
        ) > 0 {
            chats = updated
            saveChats()
        }
    }

    /// Turning on Amend fills an empty field with the last commit's message; turning it off
    /// takes it back out if it wasn't edited.
    func setAmend(_ on: Bool) {
        commitOptions.amend = on
        if on {
            cancelAutoCommitMessageGeneration()
            guard let service = gitService, let root = git?.root, GitCommit.isBlank(commitMessage) else { return }
            Task {
                guard let text = try? await service.commitDetail("HEAD").message, git?.root == root,
                      commitOptions.amend, GitCommit.isBlank(commitMessage) else { return }
                commitMessage = text
                amendPrefill = text
            }
        } else {
            if commitMessage == amendPrefill { commitMessage = "" }
            amendPrefill = nil
            scheduleAutoCommitMessageIfNeeded()
        }
    }

    func undoLastCommit() {
        guard let made = lastCommit, let branch = git?.status.branch else { return }
        let hash = made.hash
        let previous = made.previous
        let restoredMessage = made.message
        Task {
            guard await runGitWrite(movesBranch: true, { service in
                let current = try await service.status()
                guard current.branch == branch, current.oid == hash else {
                    throw GitServiceError.failed("The branch or its latest commit changed. Nothing was undone.")
                }
                return try await service.undoCommit(previous: previous)
            }) != nil else { return }
            lastCommit = nil
            if !made.amended, GitCommit.isBlank(commitMessage) { commitMessage = restoredMessage }
        }
    }

    /// Undoes the latest commit however it was made: the branch moves back one commit,
    /// its changes stay staged and its message returns to an empty field.
    func undoHeadCommit(_ hash: String) {
        guard let git, git.status.oid == hash, git.operation == nil else { return }
        Task {
            guard let detail = await runGitWrite(movesBranch: true, { service -> GitCommitDetail in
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
        Task { await runGitWrite(movesBranch: true, { try await $0.switchBranch(name) }, reloadFiles: true) }
    }

    func newBranch() {
        newBranchName = ""
        newBranchStart = nil
        isCreatingBranch = true
    }

    /// Asks for a name, then creates the branch at `hash` and switches to it.
    func newBranchFromCommit(_ hash: String) {
        newBranchName = ""
        newBranchStart = hash
        isCreatingBranch = true
    }

    func confirmCreateBranch() {
        let name = newBranchName.trimmingCharacters(in: .whitespacesAndNewlines)
        let start = newBranchStart
        guard !name.isEmpty else { return }
        isCreatingBranch = false
        Task { await runGitWrite(movesBranch: true, { try await $0.createBranch(name, at: start) }, reloadFiles: start != nil) }
    }

    /// Merges `name` into the current branch. Conflicts leave the merge in progress, which Changes shows.
    func mergeBranch(_ name: String) {
        guard name != git?.status.branch, git?.operation == nil else { return }
        Task { await runGitWrite(movesBranch: true, { try await $0.merge(name) }, reloadFiles: true) }
    }

    /// Cherry-picks a commit or branch tip onto the current branch.
    func cherryPick(_ ref: String) {
        let ref = ref.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ref.isEmpty, git?.operation == nil else { return }
        Task { await runGitWrite(movesBranch: true, { try await $0.cherryPick(ref) }, reloadFiles: true) }
    }

    func promptCherryPick() {
        cherryPickRevision = ""
        isChoosingCherryPick = true
    }

    /// Asks, then stages the files exactly as they were at `hash` and prefills a commit message,
    /// so committing undoes every later change without rewriting history.
    func revertToCommit(_ hash: String, subject: String) {
        guard let git, git.operation == nil, hash != git.status.oid else { return }
        gitConfirmation = .revertTo(hash: hash, subject: subject)
    }

    func deleteBranch(_ name: String) {
        gitConfirmation = .deleteBranch(name: name, force: false)
    }

    func fetch() {
        Task { await runRemote("Fetching…", retry: { [weak self] in self?.fetch() }, reloadFiles: false) { try await $0.fetch() } }
    }

    /// Fast-forwards, or merges and commits; a conflict leaves the merge in Changes.
    func pull() {
        guard !isCommittingRemoteChanges else {
            gitActionError = GitServiceError.committingRemoteChanges.message
            return
        }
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
            // The repository or branch changed meanwhile: Pull, Force Push and a retry would act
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
        if let project = library.projects.first(where: { $0.location == .appManaged(name: name) }) { openProject(project.id) }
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
        case .discard(let changes, let reach):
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
                if let root, let hostSync { reach.sync(hostSync, root: root) }
            }
        case .discardHunk(_, let patch, let reach):
            let root = git?.root
            Task {
                guard await runGitWrite({ try await $0.discardHunk(patch) }, reloadFiles: true) != nil else { return }
                if let root, let hostSync { reach.sync(hostSync, root: root) }
            }
        case .abort:
            Task {
                guard await runGitWrite({ try await $0.abortOperation() }, reloadFiles: true) != nil else { return }
                if commitMessage == mergePrefill { commitMessage = "" }
                mergePrefill = nil
            }
        case .markResolved(let changes, _):
            stageNow(changes)
        case .revertTo(let hash, let subject):
            Task {
                guard await runGitWrite(movesBranch: true, { try await $0.revertTo(hash) }, reloadFiles: true) != nil else { return }
                if GitCommit.isBlank(commitMessage) { commitMessage = GitCommit.revertToMessage(hash: hash, subject: subject) }
            }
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
        openLink(diff)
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
