import EditorCore
import AppKit
import SwiftUI

extension SmartEntry {
    static func gitDiff(group: String, path: String) -> SmartEntry {
        SmartEntry(id: "git-diff/" + group + "/" + path, kind: .diff, title: path, detail: group)
    }
}

extension FileViewMode {
    var emptyMessage: String {
        switch self {
        case .conflicts: "No conflicts."
        case .staged: "No staged changes."
        case .unstaged: "No unstaged changes."
        default: "No differences."
        }
    }

    var showChangesTitle: String {
        switch self {
        case .conflicts: "Show Conflicts"
        case .staged: "Show Staged Changes"
        default: "Show Unstaged Changes"
        }
    }

    var peekChangesTitle: String {
        switch self {
        case .conflicts: "Peek Conflicts"
        case .staged: "Peek Staged Changes"
        default: "Peek Unstaged Changes"
        }
    }
}

/// A commit made from the commit box, remembered so it can be undone.
struct MadeCommit: Equatable {
    let hash: String
    let previous: String?
    let message: String
    let amended: Bool
}

struct GitWorkspace: Equatable {
    let root: URL
    let status: GitStatus
    let commits: [SmartEntry]
    /// Local branch names.
    let branches: [String]
    /// Remote names, for publishing a branch that has no upstream yet.
    let remotes: [String]
    /// A merge, rebase or cherry-pick Git stopped in the middle of.
    let operation: GitOperation?
    /// Worktrees reported by `git worktree list --porcelain -z`.
    let worktrees: [GitWorktree]
    /// Uncommitted change counts keyed by `GitWorktree.path`.
    let worktreeChangeCounts: [String: Int]
    /// Per-file added/removed line counts for Staged, Unstaged and Untracked changes.
    let stagedLineStats: [String: GitLineStat]
    let unstagedLineStats: [String: GitLineStat]
    let untrackedLineStats: [String: GitLineStat]

    let badges: [String: String]
    /// Changed files by absolute path.
    let changesByPath: [String: GitChange]

    init(root: URL, status: GitStatus, commits: [SmartEntry], branches: [String] = [],
         remotes: [String] = [], operation: GitOperation? = nil,
         worktrees: [GitWorktree] = [], worktreeChangeCounts: [String: Int] = [:],
         stagedLineStats: [String: GitLineStat] = [:],
         unstagedLineStats: [String: GitLineStat] = [:],
         untrackedLineStats: [String: GitLineStat] = [:]) {
        self.root = root
        self.status = status
        self.commits = commits
        self.branches = branches
        self.remotes = remotes
        self.operation = operation
        self.worktrees = worktrees
        self.worktreeChangeCounts = worktreeChangeCounts
        self.stagedLineStats = stagedLineStats
        self.unstagedLineStats = unstagedLineStats
        self.untrackedLineStats = untrackedLineStats
        self.changesByPath = Dictionary(status.changes.map {
            (root.appending(path: $0.path).standardizedFileURL.path, $0)
        }, uniquingKeysWith: { first, _ in first })
        self.badges = changesByPath.mapValues { String([$0.index, $0.worktree]) }
    }

    /// The change for a file in the main folder, if Git reports one.
    func change(for url: URL) -> GitChange? {
        lookup(url, in: changesByPath)
    }

    /// The porcelain `XY` status code for a file in the main folder, if Git reports one.
    func badge(for url: URL) -> String? {
        lookup(url, in: badges)
    }

    private func lookup<Value>(_ url: URL, in table: [String: Value]) -> Value? {
        guard !table.isEmpty else { return nil }
        let standardized = url.standardizedFileURL
        if let value = table[standardized.path] { return value }
        // Resolve symlinks on the parent directory (e.g. /tmp -> /private/tmp) without
        // following a symlink file itself to its target.
        let parent = standardized.deletingLastPathComponent().resolvingSymlinksInPath()
        let resolved = parent.appending(path: standardized.lastPathComponent, directoryHint: .notDirectory).standardizedFileURL.path
        return table[resolved]
    }

    var changes: SmartEntry { .changes(count: status.changes.count) }
    var worktreesEntry: SmartEntry { .worktrees(count: worktrees.count) }
    var mainWorktree: GitWorktree? { GitWorktree.mainWorktree(in: worktrees) }
    var currentWorktree: GitWorktree? { GitWorktree.current(for: root, in: worktrees) }
    /// Non-nil when this window's folder is a linked worktree rather than the main checkout.
    var mainCheckout: GitWorktree? { GitWorktree.mainCheckout(for: root, in: worktrees) }

    var pushArguments: [String]? { GitRemote.pushArguments(status: status, remotes: remotes) }

    /// Where Push sends the branch, for its help text.
    var pushTarget: String? {
        guard pushArguments != nil else { return nil }
        return status.upstream.isEmpty ? GitRemote.publishRemote(remotes).map { "\($0)/\(status.branch)" } : status.upstream
    }

    /// The last commit, for Amend; nil before the first commit.
    var head: CommitHead? {
        guard status.oid != "(initial)", !status.oid.isEmpty else { return nil }
        return CommitHead(shortHash: String(status.oid.prefix(7)), pushed: status.headIsPushed)
    }

    /// The changes listed under a Changes group, in status order.
    func changes(in group: String) -> [GitChange] {
        let titles = Set(diffs(group).map(\.title))
        return status.changes.filter { titles.contains($0.path) }
    }

    func diffs(_ group: String) -> [SmartEntry] {
        status.changes.compactMap { change in
            let matches = switch group {
            case "Conflicts": change.conflicted
            case "Untracked": change.worktree == "?"
            case "Staged": !change.conflicted && change.index != "."
            default: !change.conflicted && change.worktree != "." && change.worktree != "?"
            }
            guard matches else { return nil }
            return SmartEntry.gitDiff(group: group, path: change.path)
        }
    }

    static let groups = ["Conflicts", "Staged", "Unstaged", "Untracked"]

    /// The status letters a diff row shows: just the column its group is about.
    func code(for diff: SmartEntry) -> String {
        guard let change = status.changes.first(where: { $0.path == diff.title }) else { return "" }
        return switch diff.detail {
        case "Conflicts": String([change.index, change.worktree])
        case "Untracked": ".?"
        case "Staged": String([change.index, "."])
        default: String([".", change.worktree])
        }
    }

    /// Added and removed line counts for one row in the Changes pane.
    func lineStat(for diff: SmartEntry) -> GitLineStat? {
        switch diff.detail {
        case "Staged": stagedLineStats[diff.title]
        case "Unstaged": unstagedLineStats[diff.title]
        case "Untracked": untrackedLineStats[diff.title]
        default: nil
        }
    }

    /// Total added and removed line counts across all files in a Changes section.
    func totalLineStat(for group: String) -> GitLineStat? {
        let total = GitLineStat.total(of: diffs(group).compactMap { lineStat(for: $0) })
        return total.isNonZero ? total : nil
    }
}

struct CommitSuggestionContextKey: Equatable {
    let root: URL
    let oid: String
    let branch: String
    let changes: [GitChange]
    let stagedLineStats: [String: GitLineStat]
    let unstagedLineStats: [String: GitLineStat]
    let untrackedLineStats: [String: GitLineStat]
    let scope: CommitScope
    let operation: GitOperation?
}

extension WorkspaceWindowModel {
    func gitCommand(_ args: [String], at folder: URL) async -> ProcessOutput {
        await runProcess("git", arguments: ["--literal-pathspecs", "--no-pager"] + args,
                         workingDirectory: folder, environmentAdditions: [
                            "GIT_TERMINAL_PROMPT": "0", "GIT_OPTIONAL_LOCKS": "0", "LC_ALL": "C"
                         ], refreshStatus: false)
    }

    /// A Git command the user asked for. Unlike background reads it may take the index lock;
    /// it refreshes status when done and reports Git's message if it fails.
    @discardableResult
    func runGitAction(_ args: [String], stdin: Data? = nil, environment: [String: String] = [:], refreshStatus: Bool = true) async -> Bool {
        guard let root = git?.root else { return false }
        // No editor can open without a terminal; `true` accepts Git's prepared message.
        let output = await runProcess("git", arguments: ["--literal-pathspecs", "--no-pager"] + args,
                                      workingDirectory: root, environmentAdditions: [
                                        "GIT_TERMINAL_PROMPT": "0", "LC_ALL": "C", "GIT_EDITOR": "true"
                                      ].merging(environment) { $1 }, stdin: stdin, refreshStatus: refreshStatus)
        if output.outcome.isSuccess {
            gitActionError = nil
        } else {
            let message = [output.stderrText, output.stdoutText]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty }
            gitActionError = message ?? "git \(args.first ?? "") failed (\(output.outcome))."
        }
        return output.outcome.isSuccess
    }

    var autoGenerateCommitMessageEnabled: Bool {
        settings.bool(for: .intelligenceEnabled)
            && settings.bool(for: .intelligenceAutoGenerateCommitMessage)
    }

    func commitSuggestionContextKey(for git: GitWorkspace, options: CommitOptions) -> CommitSuggestionContextKey {
        CommitSuggestionContextKey(
            root: git.root,
            oid: git.status.oid,
            branch: git.status.branch,
            changes: git.status.changes,
            stagedLineStats: git.stagedLineStats,
            unstagedLineStats: git.unstagedLineStats,
            untrackedLineStats: git.untrackedLineStats,
            scope: options.scope,
            operation: git.operation
        )
    }

    /// The auto-generated suggestion only applies when it matches the current repo & commit options
    /// and the setting is enabled. It is for a new commit, so Amend sets it aside (the field gets the
    /// last commit's message instead) and unchecking brings it back without regenerating.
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

    /// The message that will actually be committed: typed text if non-blank, otherwise the active
    /// auto-generated suggestion when enabled.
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
        pendingAutoCommitMessageAfterAgentEdit = false
    }

    /// Discards any cached or in-flight auto-generated commit message whose context key no longer
    /// matches the current repository state and commit options.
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

    /// Silently pre-drafts a commit message after an AI edit completes, once Git status catches up.
    func scheduleAutoCommitMessageAfterAgentEdit() {
        guard autoGenerateCommitMessageEnabled,
              !isCommitting,
              !isGeneratingCommitMessage,
              GitCommit.isBlank(commitMessage),
              !hasRunningWriteChat,
              intelligenceProvider.availability().isAvailable else {
            return
        }
        pendingAutoCommitMessageAfterAgentEdit = true
        refreshGit()
    }

    /// Automatically drafts a commit message in the background for the Changes commit box when enabled.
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
        let plan = GitCommit.plan(message: "x", status: git.status, options: options, head: git.head,
                                  operation: git.operation)
        guard plan.blocker == nil else {
            clearAutoCommitMessage()
            return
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
            var newCommitOptions = self.commitOptions
            newCommitOptions.amend = false
            let currentPlan = GitCommit.plan(message: "x", status: currentGit.status, options: newCommitOptions,
                                             head: currentGit.head, operation: currentGit.operation)
            guard currentPlan.blocker == nil else { return }

            let request = await buildCommitMessageRequest(for: currentGit, plan: currentPlan, amend: false)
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

    /// Pastes the auto-generated commit message as editable text if already available,
    /// or drafts a commit message from the changes included in the current commit plan using AFM.
    /// Drops the result if the user edits the field or switches workspaces while the model runs.
    func generateCommitMessage() {
        guard let git, !isGeneratingCommitMessage, !isCommitting else { return }
        let options = commitOptions
        let plan = GitCommit.plan(message: "x", status: git.status, options: options, head: git.head,
                                  operation: git.operation)
        guard plan.blocker == nil else { return }
        let provider = intelligenceProvider
        guard provider.availability().isAvailable else { return }

        if let suggested = activeSuggestedCommitMessage {
            commitMessage = suggested
            return
        }

        let contextKey = commitSuggestionContextKey(for: git, options: options)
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
            let request = await buildCommitMessageRequest(for: git, plan: plan, amend: options.amend)
            guard !Task.isCancelled, self.git?.root == root else { return }
            if let generated = await provider.generateCommitMessage(request) {
                guard !Task.isCancelled, self.git?.root == root else { return }
                if self.autoGenerateCommitMessageEnabled,
                   !options.amend,
                   let currentGit = self.git,
                   self.commitSuggestionContextKey(for: currentGit, options: self.commitOptions) == contextKey {
                    self.suggestedCommitMessage = generated
                    self.suggestedCommitMessageKey = contextKey
                }
                if self.commitMessage == startingMessage {
                    self.commitMessage = generated
                }
            } else if !Task.isCancelled, self.git?.root == root {
                self.gitActionError = "Couldn’t generate a commit message."
            }
        }
    }

    private func buildCommitMessageRequest(
        for git: GitWorkspace,
        plan: CommitPlan,
        amend: Bool
    ) async -> CommitMessageRequest {
        let nonConflicted = git.status.changes.filter { !$0.conflicted }
        let includedChanges: [GitChange] = switch plan.scope {
        case .staged, .automatic:
            nonConflicted.filter { $0.index != "." }
        case .tracked:
            nonConflicted.filter { $0.index != "." || ($0.worktree != "." && $0.worktree != "?") }
        case .all:
            nonConflicted
        }

        let diffBudget = 8000
        var files: [CommitMessageFileSummary]
        var diffParts: [String] = []
        if amend {
            let hasParent = await gitCommand(["rev-parse", "--verify", "-q", "HEAD~1"], at: git.root).outcome.isSuccess
            let base = hasParent ? "HEAD~1" : "4b825dc642cb6eb9a060e54bf8d69288fbee4904"
            let cachedFlag = plan.scope == .staged ? ["--cached"] : []
            let nameStatus = await gitCommand(["diff"] + cachedFlag + ["--name-status", "-z", base], at: git.root).stdoutText
            files = Self.parseNameStatusZ(nameStatus)
            if plan.scope == .all {
                let existing = Set(files.map(\.path))
                for change in includedChanges where change.worktree == "?" && !existing.contains(change.path) {
                    let stat = git.untrackedLineStats[change.path]
                    files.append(CommitMessageFileSummary(path: change.path, status: "A",
                                                          addedLines: stat?.added ?? 0, removedLines: stat?.removed ?? 0))
                }
            }
            let diffOutput = await gitCommand(["diff"] + cachedFlag + ["--no-ext-diff", "--unified=1", base], at: git.root)
            if !diffOutput.stdoutText.isEmpty {
                diffParts.append(CommitDiffBudgeter.budget(diffOutput.stdoutText, maxTotalChars: diffBudget))
            }
        } else {
            files = includedChanges.map { change in
                let status: String = if change.worktree == "?" {
                    "A"
                } else if plan.scope == .staged {
                    String(change.index)
                } else {
                    change.index != "." ? String(change.index) : String(change.worktree)
                }
                var added = 0
                var removed = 0
                if plan.scope == .staged {
                    if let stat = git.stagedLineStats[change.path] {
                        added += stat.added
                        removed += stat.removed
                    }
                } else {
                    if let stat = git.stagedLineStats[change.path] {
                        added += stat.added
                        removed += stat.removed
                    }
                    if let stat = git.unstagedLineStats[change.path] {
                        added += stat.added
                        removed += stat.removed
                    }
                    if plan.scope == .all, let stat = git.untrackedLineStats[change.path] {
                        added += stat.added
                        removed += stat.removed
                    }
                }
                return CommitMessageFileSummary(path: change.path, status: status, addedLines: added, removedLines: removed)
            }

            if plan.scope == .staged {
                let output = await gitCommand(["diff", "--cached", "--no-ext-diff", "--unified=1"], at: git.root)
                if !output.stdoutText.isEmpty {
                    diffParts.append(CommitDiffBudgeter.budget(output.stdoutText, maxTotalChars: diffBudget))
                }
            } else {
                let diffArgs = git.head != nil
                    ? ["diff", "HEAD", "--no-ext-diff", "--unified=1"]
                    : ["diff", "--cached", "--no-ext-diff", "--unified=1"]
                let output = await gitCommand(diffArgs, at: git.root)
                if !output.stdoutText.isEmpty {
                    diffParts.append(CommitDiffBudgeter.budget(output.stdoutText, maxTotalChars: diffBudget))
                }
            }
        }

        if plan.scope == .all {
            let untracked = includedChanges.filter { $0.worktree == "?" }
            var remaining = max(0, diffBudget - diffParts.joined(separator: "\n").count)
            for change in untracked.prefix(6) where remaining > 120 {
                let url = git.root.appending(path: change.path)
                guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
                      !data.prefix(1024).contains(0),
                      let text = String(data: data.prefix(min(remaining, 800)), encoding: .utf8) else { continue }
                let snippet = "New file \(change.path):\n\(text)"
                diffParts.append(snippet)
                remaining -= snippet.count
            }
        }

        let recentSubjects = (amend ? git.commits.dropFirst() : git.commits[...]).prefix(5).map(\.title)
        let includedPaths = Set(files.map(\.path))
        let contextHint: String? = {
            // The most recently used chat that edited these files, not the first one started.
            let touching = chats.sessions.filter { session in
                session.reviews.flatMap(\.changes).contains { includedPaths.contains($0.path) }
            }
            guard let session = touching.max(by: { ($0.lastUsedAt ?? 0) < ($1.lastUsedAt ?? 0) }) else { return nil }
            if let stepID = session.stepID, let step = planStore?.document?.step(id: stepID) {
                return "Plan step \(step.id): \(step.title)"
            }
            return "Recent chat: \(session.title)"
        }()
        return CommitMessageRequest(
            branch: git.status.branch,
            files: files,
            diffExcerpt: diffParts.joined(separator: "\n"),
            recentCommitSubjects: recentSubjects,
            isAmend: amend,
            contextHint: contextHint
        )
    }

    private static func parseNameStatusZ(_ text: String) -> [CommitMessageFileSummary] {
        let tokens = text.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
        var result: [CommitMessageFileSummary] = []
        var i = 0
        while i + 1 < tokens.count {
            let statusToken = tokens[i]
            if statusToken.isEmpty { i += 1; continue }
            let code = String(statusToken.prefix(1))
            if (code == "R" || code == "C") && i + 2 < tokens.count {
                result.append(CommitMessageFileSummary(path: tokens[i + 2], status: code))
                i += 3
            } else {
                result.append(CommitMessageFileSummary(path: tokens[i + 1], status: code))
                i += 2
            }
        }
        return result
    }

    /// Commits as the commit box's plan says; the field clears only on success, so a failed
    /// commit (a hook, missing identity) keeps the message.
    func commit(thenPush: Bool = false) {
        guard let git, !isCommitting else { return }
        let message = effectiveCommitMessage
        let options = commitOptions
        let plan = GitCommit.plan(message: message, status: git.status, options: options, head: git.head,
                                  operation: git.operation)
        guard plan.blocker == nil else { return }
        let previous = git.status.oid == "(initial)" ? nil : git.status.oid
        isCommitting = true
        Task {
            defer { isCommitting = false }
            if let prepare = plan.prepare, await !runGitAction(prepare) { return }
            guard await runGitAction(plan.arguments, stdin: GitCommit.message(message)) else { return }
            let made = await gitCommand(["rev-parse", "HEAD"], at: git.root).stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
            lastCommit = MadeCommit(hash: made, previous: previous, message: message, amended: options.amend)
            if commitMessage == message { commitMessage = "" }
            clearAutoCommitMessage()
            commitOptions.amend = false
            amendPrefill = nil
            mergePrefill = nil
            await markCommittedChatReviews(in: git.root, amendedFrom: options.amend ? previous : nil)
            if thenPush { await pushNow() }
        }
    }

    /// Marks unreviewed agent runs as reviewed when their non-reverted files were included in
    /// the commit just made and have no remaining uncommitted changes.
    private func markCommittedChatReviews(in root: URL, amendedFrom: String?) async {
        guard let mainFolder,
              chats.sessions.contains(where: { $0.reviews.contains(where: { !$0.isReviewed }) }) else { return }
        let diffArgs: [String] = if let amendedFrom, !amendedFrom.isEmpty {
            ["diff-tree", "--no-commit-id", "--name-only", "-r", "-z", amendedFrom, "HEAD"]
        } else {
            ["diff-tree", "--no-commit-id", "--name-only", "-r", "--root", "-m", "--first-parent", "-z", "HEAD"]
        }
        let committedOutput = await gitCommand(diffArgs, at: root)
        guard committedOutput.outcome.isSuccess else { return }
        let statusOutput = await gitCommand(["status", "--porcelain=v2", "-z", "-uall"], at: root)
        guard statusOutput.outcome.isSuccess else { return }

        let resolvedRoot = root.resolvingSymlinksInPath()
        let resolvedMain = mainFolder.resolvingSymlinksInPath()
        let canonical = { (base: URL, relative: String) in
            base.appending(path: relative, directoryHint: .notDirectory).standardizedFileURL.path
        }

        let committedPaths = Set(
            committedOutput.stdout
                .split(separator: 0)
                .map { String(decoding: $0, as: UTF8.self) }
                .filter { !$0.isEmpty }
                .map { canonical(resolvedRoot, $0) }
        )
        guard !committedPaths.isEmpty else { return }

        let status = GitStatus(porcelain: statusOutput.stdout)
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
            normalize: { canonical(resolvedMain, $0) }
        ) > 0 {
            chats = updated
        }
    }

    /// The environment for commands that reach a remote: SSH in batch mode on top of the
    /// user's own SSH command, so a passphrase or host-key question fails instead of hanging.
    private func remoteEnvironment() async -> [String: String] {
        guard let root = git?.root else { return [:] }
        let configured = await gitCommand(["config", "--get", "core.sshCommand"], at: root).stdoutText
        let inherited = await AppEnvironmentStore.shared.environment()["GIT_SSH_COMMAND"]
        return ["GIT_SSH_COMMAND": GitRemote.sshCommand(configured: configured.isEmpty ? inherited : configured)]
    }

    /// Runs one remote command at a time, showing `title` while it runs.
    @discardableResult
    func runRemote(_ title: String, _ args: [String]) async -> Bool {
        remoteAction = title
        defer { remoteAction = nil }
        return await runGitAction(args, environment: await remoteEnvironment())
    }

    func fetch() {
        guard remoteAction == nil else { return }
        Task { await runRemote("Fetching…", GitRemote.fetchArguments) }
    }

    /// Pulls with the user's `pull.rebase`/`pull.ff` choice, or merges when they made none.
    /// A conflict leaves Git mid-merge or mid-rebase, which the Changes view shows.
    func pull() {
        guard remoteAction == nil, let root = git?.root else { return }
        remoteAction = "Pulling…"
        Task {
            let configured = await gitCommand(GitRemote.pullConfigArguments, at: root).outcome.isSuccess
            await runRemote("Pulling…", GitRemote.pullArguments(reconcileConfigured: configured))
        }
    }

    func push() {
        guard remoteAction == nil else { return }
        Task { await pushNow() }
    }

    /// Pushes; when the remote has commits this branch lacks, offers Pull or Force Push.
    private func pushNow() async {
        guard let git, let args = git.pushArguments else { return }
        if await runRemote("Pushing…", args) { refreshGitHub(force: true); return }
        guard GitRemote.rejectedAsBehind(gitActionError ?? ""),
              let force = GitRemote.pushArguments(status: git.status, remotes: git.remotes, force: true) else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "The remote has commits that “\(git.status.branch)” doesn’t have."
        alert.informativeText = "Pull to bring them in, then push again. Force pushing replaces them with your branch, and they are lost from \(git.status.upstream)."
        alert.addButton(withTitle: "Pull")
        let forceButton = alert.addButton(withTitle: "Force Push")
        forceButton.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        let handle: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            MainActor.assumeIsolated {
                guard let self else { return }
                switch response {
                case .alertFirstButtonReturn: self.gitActionError = nil; self.pull()
                case .alertSecondButtonReturn: Task { await self.runRemote("Force pushing…", force) }
                default: break
                }
            }
        }
        if let window { alert.beginSheetModal(for: window, completionHandler: handle) } else { handle(alert.runModal()) }
    }

    func abortOperation() {
        guard let operation = git?.operation else { return }
        let title: String
        switch operation {
        case .merge: title = "Abort the merge?"
        case .rebase: title = "Abort the rebase?"
        case .cherryPick: title = "Abort the cherry-pick?"
        }
        confirmDestructive(message: title,
                           information: "The branch goes back to where it was before, and conflict resolutions are lost.",
                           confirmTitle: "Abort") { [weak self] in
            Task {
                guard let self, await self.runGitAction(operation.abortArguments) else { return }
                if self.commitMessage == self.mergePrefill { self.commitMessage = "" }
                self.mergePrefill = nil
            }
        }
    }

    func continueOperation() {
        guard let args = git?.operation?.continueArguments else { return }
        Task { await runGitAction(args) }
    }

    /// Checking Amend fills an empty field with the last commit's message; unchecking takes
    /// it back out if it wasn't edited.
    func setAmend(_ on: Bool) {
        commitOptions.amend = on
        if on {
            guard let root = git?.root, GitCommit.isBlank(commitMessage) else { return }
            Task {
                let text = await gitCommand(["log", "-1", "--format=%B"], at: root).stdoutText
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard commitOptions.amend, GitCommit.isBlank(commitMessage) else { return }
                commitMessage = text
                amendPrefill = text
            }
        } else {
            if commitMessage == amendPrefill { commitMessage = "" }
            amendPrefill = nil
        }
    }

    /// Moves the branch back to before the commit Pre just made, keeping its changes staged.
    /// A plain commit's message returns to the field; an amended one stays as it was.
    func undoLastCommit() {
        guard let made = lastCommit, git?.status.oid == made.hash, git?.operation == nil else { return }
        Task {
            guard await runGitAction(GitCommit.undoArguments(previous: made.previous)) else { return }
            if !made.amended && GitCommit.isBlank(commitMessage) { commitMessage = made.message }
            lastCommit = nil
        }
    }

    /// Undoes the latest commit however it was made (Pre, an agent, the terminal): the branch
    /// moves back one commit, its changes stay staged and its message returns to an empty field.
    func undoHeadCommit(_ hash: String) {
        guard let git, git.status.oid == hash, git.operation == nil else { return }
        let root = git.root
        Task {
            let parent = await gitCommand(["rev-parse", "--verify", "-q", "\(hash)^"], at: root)
            let previous = parent.outcome.isSuccess
                ? parent.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines) : nil
            let message = await gitCommand(["log", "-1", "--format=%B", hash], at: root)
                .stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard await runGitAction(GitCommit.undoArguments(previous: previous)) else { return }
            if GitCommit.isBlank(commitMessage) { commitMessage = message }
            lastCommit = nil
        }
    }

    func stage(_ changes: [GitChange]) {
        guard !changes.isEmpty, let root = git?.root else { return }
        var marked: [String] = []
        for change in changes where change.conflicted {
            let url = root.appendingPathComponent(change.path)
            if let buffer = existingBuffer(for: .file(url, relativeTo: mainFolder)), buffer.isDirty {
                do { try buffer.save() } catch { gitActionError = error.localizedDescription; return }
            }
            if let disk = try? TextFile.read(url), GitConflictMarkers(disk.text).hasMarkers {
                marked.append(change.path)
            }
        }
        if !marked.isEmpty {
            let alert = NSAlert()
            alert.messageText = "Stage files with remaining conflict markers?"
            alert.informativeText = marked.joined(separator: "\n")
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Mark Resolved")
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        Task { await runGitAction(GitIndexCommand.stage(changes)) }
    }

    func unstage(_ changes: [GitChange]) {
        guard let git, !changes.isEmpty else { return }
        Task { await runGitAction(GitIndexCommand.unstage(changes, hasHead: git.status.oid != "(initial)")) }
    }

    func switchBranch(_ name: String) {
        guard name != git?.status.branch else { return }
        Task { await runGitAction(GitBranch.switchArguments(name)) }
    }

    /// Merges `name` into the current branch. Conflicts leave Git mid-merge, which Changes shows.
    func mergeBranch(_ name: String) {
        guard name != git?.status.branch, git?.operation == nil else { return }
        guard let args = GitBranch.mergeArguments(name) else {
            gitActionError = "“\(name)” is not a valid branch name."
            return
        }
        Task { await runGitAction(args) }
    }

    /// Cherry-picks a commit or branch tip onto the current branch.
    func cherryPick(_ ref: String) {
        guard git?.operation == nil else { return }
        guard let args = GitBranch.cherryPickArguments(ref) else {
            gitActionError = "“\(ref)” is not a valid commit or branch."
            return
        }
        Task { await runGitAction(args) }
    }

    /// Prompts for a commit SHA or branch name to cherry-pick onto the current branch.
    func promptCherryPick() {
        let alert = NSAlert()
        alert.messageText = "Cherry-Pick Commit"
        alert.informativeText = "Enter a commit hash or branch name to apply its commit onto the current branch."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = "Commit hash or branch"
        alert.accessoryView = field
        alert.addButton(withTitle: "Cherry-Pick")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        alert.window.initialFirstResponder = field
        let handle: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            MainActor.assumeIsolated {
                self?.cherryPick(field.stringValue)
            }
        }
        if let window { alert.beginSheetModal(for: window, completionHandler: handle) } else { handle(alert.runModal()) }
    }

    /// Asks, then deletes a local branch with `git branch -d`. If Git refuses because the
    /// branch has unmerged commits, asks again before forcing with `-D`.
    func deleteBranch(_ name: String) {
        guard name != git?.status.branch else { return }
        confirmDestructive(message: "Delete branch “\(name)”?",
                           information: "Git deletes it only if its commits are merged into the current branch or its upstream.",
                           confirmTitle: "Delete") { [weak self] in
            Task {
                // On failure runGitAction leaves Git's stderr in gitActionError.
                guard let self, await !self.runGitAction(GitBranch.deleteArguments(name)),
                      GitBranch.failedAsUnmerged(self.gitActionError ?? "") else { return }
                self.gitActionError = nil
                self.confirmDestructive(message: "“\(name)” has commits that aren’t merged.",
                                        information: "Deleting it anyway can lose those commits.",
                                        confirmTitle: "Delete Anyway") { [weak self] in
                    Task { await self?.runGitAction(GitBranch.deleteArguments(name, force: true)) }
                }
            }
        }
    }

    /// Asks for a name, then creates the branch at HEAD and switches to it.
    func newBranch() {
        let alert = NSAlert()
        alert.messageText = "New Branch"
        alert.informativeText = "The branch starts at the current commit. Your changes come along."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = "Branch name"
        alert.accessoryView = field
        alert.addButton(withTitle: "Create")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        alert.window.initialFirstResponder = field
        let handle: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            MainActor.assumeIsolated {
                guard let self else { return }
                guard let args = GitBranch.createArguments(field.stringValue) else {
                    self.gitActionError = "“\(field.stringValue)” is not a valid branch name."
                    return
                }
                Task { await self.runGitAction(args) }
            }
        }
        if let window { alert.beginSheetModal(for: window, completionHandler: handle) } else { handle(alert.runModal()) }
    }

    /// Stages the files exactly as they were at `hash` and prefills a commit message, so
    /// committing undoes every later change without rewriting history. Always asks first.
    func revertToCommit(_ hash: String, subject: String) {
        guard let git, git.operation == nil, hash != git.status.oid else { return }
        guard let args = GitCommit.revertToArguments(hash) else { return }
        let run: @MainActor () -> Void = { [weak self] in
            Task {
                guard let self, await self.runGitAction(args) else { return }
                if GitCommit.isBlank(self.commitMessage) {
                    self.commitMessage = GitCommit.revertToMessage(hash: hash, subject: subject)
                }
            }
        }
        // Always ask: Git status can't show ignored files, which the restore also overwrites.
        confirmDestructive(message: "Revert to \(hash.prefix(7))?",
                           information: "Every file this commit has is restored to its version there, replacing uncommitted changes and any untracked or ignored file at the same path. Other untracked and ignored files stay.",
                           confirmTitle: "Revert", confirmed: run)
    }

    /// Asks for a branch name, then creates it at `hash`, either switching this checkout to it
    /// or in a new worktree that opens in its own window. The worktree is the default while a
    /// chat or task runs here, so they keep the code they started with.
    func newBranchFromCommit(_ hash: String) {
        guard let git, mainFolder != nil else { return }
        let alert = NSAlert()
        alert.messageText = "New Branch from \(hash.prefix(7))"
        alert.informativeText = "In this checkout, your uncommitted changes come along when they don’t conflict. A new worktree leaves this checkout as it is."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = "Branch name"
        let toggle = NSSwitch()
        toggle.controlSize = .small
        let busy = chats.sessions.contains(where: \.isRunning) || !taskRuns.running.isEmpty
        toggle.state = busy ? .on : .off
        let label = NSTextField(labelWithString: "Create in New Worktree")
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        let row = NSStackView(views: [toggle, label])
        row.spacing = 6
        let stack = NSStackView(views: [field, row])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.frame = NSRect(x: 0, y: 0, width: 260, height: 58)
        field.widthAnchor.constraint(equalToConstant: 260).isActive = true
        alert.accessoryView = stack
        alert.addButton(withTitle: "Create")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        alert.window.initialFirstResponder = field
        let handle: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            MainActor.assumeIsolated {
                guard let self, let mainFolder = self.mainFolder else { return }
                let name = field.stringValue.trimmingCharacters(in: .whitespaces)
                if toggle.state == .on {
                    let state = self.worktreeCreationState
                    state.prepare(for: git, sourceFolder: mainFolder)
                    state.newBranchName = name
                    state.startPoint = hash
                    state.updateDefaultDestination(mainCheckout: git.mainWorktree?.url ?? git.root)
                    self.createWorktree()
                    // A refused name is explained in the New Worktree form; Git's own errors show in Changes.
                    if state.validationError != nil { self.openFromView(git.worktreesEntry) }
                } else {
                    guard let args = GitBranch.createArguments(name, startPoint: hash) else {
                        self.gitActionError = "“\(field.stringValue)” is not a valid branch name."
                        return
                    }
                    Task { await self.runGitAction(args) }
                }
            }
        }
        if let window { alert.beginSheetModal(for: window, completionHandler: handle) } else { handle(alert.runModal()) }
    }

    /// Asks before throwing away worktree edits: tracked files go back to their staged
    /// content and untracked files move to the Trash.
    func discard(_ changes: [GitChange]) {
        guard let root = git?.root, let prompt = GitDiscard.prompt(for: changes) else { return }
        confirmDestructive(prompt) { [weak self] in
            guard let self else { return }
            Task {
                if let args = GitDiscard.restore(changes) { await self.runGitAction(args) }
                var failures: [String] = []
                for path in GitDiscard.untracked(changes) {
                    do { try FileManager.default.trashItem(at: root.appending(path: path), resultingItemURL: nil) }
                    catch { failures.append(error.localizedDescription) }
                }
                if !failures.isEmpty { self.gitActionError = failures.joined(separator: "\n") }
                self.refreshGit()
            }
        }
    }

    /// Asks, then reverses one unstaged hunk in the file on disk.
    func discardHunk(_ patch: Data, file: String) {
        confirmDestructive(GitDiscard.hunkPrompt(file: file)) { [weak self] in
            Task { await self?.runGitAction(GitDiscard.hunkArguments, stdin: patch) }
        }
    }

    private func confirmDestructive(_ prompt: GitDiscard.Prompt, confirmed: @escaping @MainActor () -> Void) {
        confirmDestructive(message: prompt.message, information: prompt.information,
                           confirmTitle: prompt.confirmTitle, confirmed: confirmed)
    }

    /// A warning sheet whose destructive button is not the Return default.
    func confirmDestructive(message: String, information: String, confirmTitle: String,
                            confirmed: @escaping @MainActor () -> Void) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = message
        alert.informativeText = information
        let discard = alert.addButton(withTitle: confirmTitle)
        discard.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        // Return should not destroy work; make Cancel the default button.
        discard.keyEquivalent = ""
        alert.buttons[1].keyEquivalent = "\r"
        let handle: (NSApplication.ModalResponse) -> Void = { response in
            if response == .alertFirstButtonReturn { MainActor.assumeIsolated { confirmed() } }
        }
        if let window { alert.beginSheetModal(for: window, completionHandler: handle) } else { handle(alert.runModal()) }
    }

    func refreshGit(immediate: Bool = false) {
        gitRefresh?.cancel()
        guard let mainFolder else { return }
        gitRefresh = Task {
            if !immediate {
                try? await Task.sleep(for: .milliseconds(200))
            }
            guard !Task.isCancelled else { return }
            let probe = await gitCommand(["rev-parse", "--show-toplevel"], at: mainFolder)
            guard !Task.isCancelled else { return }
            guard probe.outcome.isSuccess else {
                git = nil
                gitProblem = probe.stderrText.contains("not a git repository") ? "" : probe.stderrText
                pruneUnavailableGitEntries()
                refreshGitHub()
                return
            }
            let root = URL(filePath: String(probe.stdoutText.dropLast()))
            let result = await gitCommand(["status", "--porcelain=v2", "-z", "--branch", "-uall"], at: root)
            guard !Task.isCancelled else { return }
            guard result.outcome.isSuccess else {
                gitProblem = result.stderrText
                pendingAutoCommitMessageAfterAgentEdit = false
                return
            }
            let status = GitStatus(porcelain: result.stdout)
            var commits: [SmartEntry] = []
            if status.oid != "(initial)" {
                let log = await gitCommand(["log", "-\(SettingKey.loadedCommitCount)", "-z", "--format=%H%x00%s"], at: root)
                var fields = log.stdout.split(separator: 0, omittingEmptySubsequences: false).makeIterator()
                while let hash = fields.next(), let subject = fields.next() {
                    let sha = String(decoding: hash, as: UTF8.self)
                    commits.append(.init(id: "git-commit/" + sha, kind: .commit,
                                         title: subject.isEmpty ? "Untitled commit" : String(decoding: subject, as: UTF8.self)))
                }
            }
            let refs = await gitCommand(GitBranch.listArguments, at: root)
            let branches = refs.outcome.isSuccess ? GitBranch.names(refs.stdout) : []
            let remotes = GitRemote.remotes(await gitCommand(["remote"], at: root).stdoutText)
            let paths = await gitCommand(GitOperation.probeArguments, at: root).stdoutText
                .split(separator: "\n").map(String.init)
            let operation = GitOperation.inProgress(paths: paths) {
                FileManager.default.fileExists(atPath: $0.hasPrefix("/") ? $0 : root.appending(path: $0).path)
            }
            let wtOutput = await gitCommand(GitWorktree.listArguments, at: root)
            let worktrees = wtOutput.outcome.isSuccess ? GitWorktree.parse(porcelainZ: wtOutput.stdout) : []
            let removing = worktreeCreationState.removingPaths
            var worktreeChangeCounts: [String: Int] = [:]
            var othersToCheck: [GitWorktree] = []
            for wt in worktrees where !wt.isBare && !wt.isPrunable && !removing.contains(wt.path) {
                if wt.matches(folder: root) {
                    worktreeChangeCounts[wt.path] = status.changes.count
                } else {
                    othersToCheck.append(wt)
                }
            }
            if !othersToCheck.isEmpty {
                let counts = await withTaskGroup(of: (String, Int?).self) { group in
                    for wt in othersToCheck {
                        group.addTask {
                            let wtStatus = await self.gitCommand(["status", "--porcelain=v2", "-z", "-uall"], at: wt.url)
                            guard wtStatus.outcome.isSuccess else { return (wt.path, nil) }
                            return (wt.path, GitStatus(porcelain: wtStatus.stdout).changes.count)
                        }
                    }
                    var result: [String: Int] = [:]
                    for await (path, count) in group {
                        if let count { result[path] = count }
                    }
                    return result
                }
                for (path, count) in counts { worktreeChangeCounts[path] = count }
            }
            var mergeMessage: String?
            if operation == .merge, git?.operation != .merge, GitCommit.isBlank(commitMessage),
               let file = paths.first.map({ $0.hasPrefix("/") ? URL(filePath: $0) : root.appending(path: $0) }),
               let text = try? String(contentsOf: file.deletingLastPathComponent().appending(path: "MERGE_MSG"), encoding: .utf8) {
                mergeMessage = GitOperation.mergeMessage(text)
            }
            let hasStaged = status.changes.contains { !$0.conflicted && $0.index != "." }
            let hasUnstaged = status.changes.contains { !$0.conflicted && $0.worktree != "." && $0.worktree != "?" }
            let stagedStatsOutput = hasStaged ? await gitCommand(["diff", "--cached", "--numstat", "-z"], at: root) : nil
            let unstagedStatsOutput = hasUnstaged ? await gitCommand(["diff", "--numstat", "-z"], at: root) : nil
            let stagedLineStats = stagedStatsOutput.flatMap { $0.outcome.isSuccess ? GitLineStat.parse(numstatZ: $0.stdout) : nil } ?? [:]
            let unstagedLineStats = unstagedStatsOutput.flatMap { $0.outcome.isSuccess ? GitLineStat.parse(numstatZ: $0.stdout) : nil } ?? [:]
            let untrackedPaths = status.changes.filter { $0.worktree == "?" }.prefix(500).map(\.path)
            let untrackedLineStats: [String: GitLineStat] = untrackedPaths.isEmpty ? [:] : await Task.detached(priority: .utility) {
                var stats: [String: GitLineStat] = [:]
                let fm = FileManager.default
                for path in untrackedPaths {
                    let url = root.appending(path: path, directoryHint: .notDirectory)
                    guard let attrs = try? fm.attributesOfItem(atPath: url.path),
                          attrs[.type] as? FileAttributeType == .typeRegular,
                          let size = (attrs[.size] as? NSNumber)?.intValue,
                          size <= (1 << 20),
                          let data = try? Data(contentsOf: url),
                          let stat = GitLineStat.forUntracked(data) else { continue }
                    stats[path] = stat
                }
                return stats
            }.value
            guard !Task.isCancelled else { return }
            gitProblem = ""
            git = GitWorkspace(root: root, status: status, commits: commits, branches: branches,
                               remotes: remotes, operation: operation,
                               worktrees: worktrees, worktreeChangeCounts: worktreeChangeCounts,
                               stagedLineStats: stagedLineStats,
                               unstagedLineStats: unstagedLineStats,
                               untrackedLineStats: untrackedLineStats)
            refreshGitHub()
            // Fill in Git's merge message once, when a merge stops on a conflict.
            if let mergeMessage, GitCommit.isBlank(commitMessage) {
                commitMessage = mergeMessage
                mergePrefill = mergeMessage
            }
            if pendingAutoCommitMessageAfterAgentEdit {
                pendingAutoCommitMessageAfterAgentEdit = false
                if !hasRunningWriteChat {
                    scheduleAutoCommitMessageIfNeeded()
                }
            }
        }
    }

    func gitEntry(_ id: String) -> SmartEntry? {
        guard let git else { return nil }
        if id == git.changes.id { return git.changes }
        if id == git.worktreesEntry.id { return git.worktreesEntry }
        if id.hasPrefix("git-commit/") {
            let hash = id.dropFirst("git-commit/".count)
            guard [40, 64].contains(hash.count), hash.allSatisfy(\.isHexDigit) else { return nil }
            return git.commits.first { $0.id == id } ?? commitHistoryState.commitEntry(id) ?? SmartEntry(id: id, kind: .commit, title: String(id.dropFirst(11).prefix(8)))
        }
        if id.hasPrefix(SmartEntry.branchDiffPrefix) {
            let path = id.dropFirst(SmartEntry.branchDiffPrefix.count)
            return path.isEmpty ? nil : .branchDiff(path: String(path))
        }
        let parts = id.split(separator: "/", maxSplits: 2)
        guard parts.count == 3, parts[0] == "git-diff", GitWorkspace.groups.contains(String(parts[1])) else { return nil }
        return SmartEntry(id: id, kind: .diff, title: String(parts[2]), detail: String(parts[1]))
    }

    func patch(_ entry: SmartEntry, in repo: GitWorkspace) async -> (String, GitHunkPatch?) {
        let args: [String]
        let options = ["--no-color", "--no-ext-diff", "--no-textconv"]
        if entry.kind == .commit {
            args = ["show"] + options + [String(entry.id.dropFirst("git-commit/".count)), "--"]
        } else if entry.detail == "Untracked" {
            guard repo.status.changes.contains(where: { $0.path == entry.title && $0.worktree == "?" }) else { return ("No differences.", nil) }
            args = ["diff", "--no-index"] + options + ["--", "/dev/null", entry.title]
        } else {
            let staged = entry.detail == "Staged"
            let change = repo.status.changes.first { $0.path == entry.title }
            let original = (staged ? change?.index : change?.worktree) == "R" ? change?.original : nil
            args = ["diff", "--src-prefix=a/", "--dst-prefix=b/", "--no-relative", "--unified=3"] + options + (staged ? ["--cached"] : []) + ["--"] + [original, entry.title].compactMap { $0 }
        }
        let output = await gitCommand(args, at: repo.root)
        let actionable = entry.kind == .diff && ["Staged", "Unstaged"].contains(entry.detail)
        let hunks = actionable && output.outcome.isSuccess && output.stdout.count <= 512_000
            ? GitHunkPatch(output.stdout) : nil
        if output.outcome.isSuccess && output.stdout.isEmpty && entry.kind == .diff {
            return ((entry.detail == "Staged" ? FileViewMode.staged : .unstaged).emptyMessage, nil)
        }
        return (render(output, noIndex: entry.detail == "Untracked"), hunks)
    }

    /// Everything that changed in a file since the last commit, staged or not, as one patch.
    func filePatch(_ change: GitChange, in repo: GitWorkspace) async -> String {
        let options = ["--no-color", "--no-ext-diff", "--no-textconv"]
        let noIndex = change.worktree == "?" || repo.status.oid == "(initial)"
        let args = noIndex
            ? ["diff", "--no-index"] + options + ["--", "/dev/null", change.path]
            : ["diff", "-M"] + options + ["HEAD", "--"] + [change.original, change.path].compactMap { $0 }
        return render(await gitCommand(args, at: repo.root), noIndex: noIndex)
    }

    private func render(_ output: ProcessOutput, noIndex: Bool) -> String {
        if !output.outcome.isSuccess && !(noIndex && output.outcome == .exited(1)) {
            return output.stderrText
        }
        if output.stdout.count > 512_000 {
            return String(decoding: output.stdout.prefix(512_000), as: UTF8.self) + "\n… Preview limited to 512 KB."
        }
        return output.stdout.isEmpty ? "No differences." : output.stdoutText
    }
}

/// A file's changes since the last commit, shown in place of its editor.
struct FileChangesView: View {
    let url: URL
    let entryID: SmartEntry.ID
    @ObservedObject var model: WorkspaceWindowModel
    @StateObject private var patch: PatchContent

    init(url: URL, entryID: SmartEntry.ID, model: WorkspaceWindowModel) {
        self.url = url
        self.entryID = entryID
        self.model = model
        _patch = StateObject(wrappedValue: model.patchContent(for: "comparison:" + entryID, entryID: entryID))
    }

    var body: some View {
        DiffPatchView(
            document: patch.splitDocument,
            unifiedText: patch.text,
            entryID: entryID,
            title: "Find in Comparison",
            window: model
        )
        .task(id: model.gitRevision) {
            let key = String(model.gitRevision)
            guard patch.loadedKey != key, let repo = model.git, let change = repo.change(for: url) else { return }
            let raw = await model.filePatch(change, in: repo)
            let text = GitColors.patch(raw)
            let split = SplitDiffDocument.parse(raw)
            if !Task.isCancelled {
                patch.loadedKey = key
                patch.text = text
                patch.splitDocument = split
            }
        }
        .id(url)
    }
}

/// Hosts `EditorFindBar` (when presented) above `PatchText` and registers its
/// `ReadOnlyTextFindController` with the workspace window.
struct SearchablePatchView: View {
    let text: AttributedString
    let entryID: SmartEntry.ID
    var title: String = "Find in Diff"
    @ObservedObject var window: WorkspaceWindowModel
    @StateObject private var findController = ReadOnlyTextFindController()

    var body: some View {
        SearchablePatchContent(
            text: text,
            title: title,
            findController: findController,
            findState: findController.findState
        )
        .registerPaneFind(findController, entryID: entryID, in: window)
    }
}

private struct SearchablePatchContent: View {
    let text: AttributedString
    let title: String
    let findController: ReadOnlyTextFindController
    @ObservedObject var findState: EditorFindState

    var body: some View {
        VStack(spacing: 0) {
            if findState.isPresented {
                EditorFindBar(buffer: findController, state: findState, title: title)
                Divider()
            }
            PatchText(text: text, findController: findController)
        }
    }
}

/// A read-only, selectable patch. It uses an `NSTextView` because one SwiftUI `Text` holding a
/// large commit (hundreds of lines, or a very long line) exceeds what a single layer can draw
/// and shows nothing; the text view draws only the visible part.
struct PatchText: NSViewRepresentable {
    let text: AttributedString
    var findController: ReadOnlyTextFindController? = nil
    @Environment(\.isOccludedByPopup) private var isOccluded

    func makeNSView(context: Context) -> ScrollView {
        let scroll = ScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false

        let storage = NSTextStorage()
        let layoutManager = FindHighlightLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = false
        layoutManager.addTextContainer(container)

        let textView = ReadOnlyTextView(frame: .zero, textContainer: container)
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.isRichText = true
        textView.textContainerInset = NSSize(width: 16, height: 16)
        textView.isHorizontallyResizable = true
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        scroll.documentView = textView

        context.coordinator.layoutManager = layoutManager
        findController?.attach(textView: textView, layoutManager: layoutManager)
        return scroll
    }

    func updateNSView(_ scroll: ScrollView, context: Context) {
        scroll.isOccludedByPopup = isOccluded
        guard let textView = scroll.documentView as? NSTextView else { return }
        if let layoutManager = context.coordinator.layoutManager, findController?.textView !== textView {
            findController?.attach(textView: textView, layoutManager: layoutManager)
        }
        guard context.coordinator.shown != text else { return }
        context.coordinator.shown = text
        textView.textStorage?.setAttributedString(Self.appKitString(text))
        findController?.textDidChange()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var shown: AttributedString?
        var layoutManager: FindHighlightLayoutManager?
    }

    final class ScrollView: NSScrollView, PopupOccludableView {
        var isOccludedByPopup = false
    }

    /// Typing in a patch goes to the window's input box, as it does elsewhere.
    final class ReadOnlyTextView: NSTextView {
        override func keyDown(with event: NSEvent) {
            if !event.forwardToUnifiedInput() { super.keyDown(with: event) }
        }
    }

    /// Converts `GitColors.patch` output (SwiftUI colors, bold meta lines) to AppKit attributes.
    private static func appKitString(_ text: AttributedString) -> NSAttributedString {
        let size = NSFont.systemFontSize
        let regular = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        let bold = NSFont.monospacedSystemFont(ofSize: size, weight: .bold)
        let result = NSMutableAttributedString()
        for run in text.runs {
            let strong = run.inlinePresentationIntent?.contains(.stronglyEmphasized) == true
            result.append(NSAttributedString(string: String(text[run.range].characters), attributes: [
                .font: strong ? bold : regular,
                .foregroundColor: run.foregroundColor.map { NSColor($0) } ?? NSColor.labelColor,
            ]))
        }
        return result
    }
}

/// A loaded Git diff, shared through `WorkspaceWindowModel.patchContent(for:entryID:)`.
final class PatchContent: ObservableObject {
    let entryID: SmartEntry.ID
    /// What the diff was loaded for (such as the Git revision); a view skips reloading it.
    var loadedKey: String?
    init(entryID: SmartEntry.ID) { self.entryID = entryID }

    @Published var text = AttributedString()
    @Published var splitDocument = SplitDiffDocument(preamble: [], files: [], hasSplitContent: false)
    @Published var hunks: GitHunkPatch?
    @Published var hunkLineNumberWidth = 0
    @Published var renderedHeader = AttributedString()
    @Published var renderedHunks: [AttributedString] = []
    @Published var splitHunks: [SplitDiffDocument.Hunk] = []
}

private struct HunkDiffView: View {
    let entry: SmartEntry
    let findEntryID: SmartEntry.ID
    let hunks: GitHunkPatch
    let hunkLineNumberWidth: Int
    let renderedHeader: AttributedString
    let renderedHunks: [AttributedString]
    let splitHunks: [SplitDiffDocument.Hunk]
    @ObservedObject var model: WorkspaceWindowModel
    @StateObject private var findController = SegmentedFindController()
    @StateObject private var outlineController = DiffOutlineController()

    var body: some View {
        HunkDiffContent(
            entry: entry,
            hunks: hunks,
            hunkLineNumberWidth: hunkLineNumberWidth,
            renderedHeader: renderedHeader,
            renderedHunks: renderedHunks,
            splitHunks: splitHunks,
            model: model,
            findController: findController,
            findState: findController.findState,
            outlineController: outlineController
        )
        .registerPaneFind(findController, entryID: findEntryID, in: model)
        .registerDiffOutline(outlineController, entryID: findEntryID, in: model)
    }
}

private struct HunkDiffContent: View {
    let entry: SmartEntry
    let hunks: GitHunkPatch
    let hunkLineNumberWidth: Int
    let renderedHeader: AttributedString
    let renderedHunks: [AttributedString]
    let splitHunks: [SplitDiffDocument.Hunk]
    @ObservedObject var model: WorkspaceWindowModel
    @ObservedObject var findController: SegmentedFindController
    @ObservedObject var findState: EditorFindState
    @ObservedObject var outlineController: DiffOutlineController

    private var prefersSplit: Bool {
        DiffLayoutMode.from(model.settings) == .split
    }

    private var hasStructuredHunks: Bool {
        splitHunks.count == hunks.hunks.count && !splitHunks.isEmpty
    }

    var body: some View {
        let _ = findController.highlightRevision
        GeometryReader { geometry in
            let effectiveLayout: DiffLayoutMode = (prefersSplit
                && geometry.size.width >= DiffLayoutMode.splitMinimumWidth)
                ? .split
                : .unified
            let structured = hasStructuredHunks
            VStack(spacing: 0) {
                if findState.isPresented {
                    EditorFindBar(buffer: findController, state: findState, title: "Find in Diff")
                    Divider()
                }
                if structured {
                    structuredBody(layout: effectiveLayout)
                } else {
                    rawFallbackBody
                }
            }
            .onAppear {
                syncSegments(structured: structured, layout: effectiveLayout)
                syncOutline(structured: structured)
            }
            .onChange(of: renderedHunks) {
                syncSegments(structured: structured, layout: effectiveLayout)
                syncOutline(structured: structured)
                if findState.isPresented {
                    findController.updateFindMatches(jumpToNearest: false)
                }
            }
            .onChange(of: effectiveLayout) { _, newLayout in
                syncSegments(structured: structured, layout: newLayout)
                if findState.isPresented {
                    findController.updateFindMatches(jumpToNearest: false)
                }
            }
            .onChange(of: structured) { _, newStructured in
                syncSegments(structured: newStructured, layout: effectiveLayout)
                syncOutline(structured: newStructured)
                if findState.isPresented {
                    findController.updateFindMatches(jumpToNearest: false)
                }
            }
        }
    }

    @ViewBuilder
    private func hunkActionButtons(index: Int) -> some View {
        HStack(spacing: 6) {
            Button(entry.detail == "Staged" ? "Unstage Hunk" : "Stage Hunk") {
                let reverse = entry.detail == "Staged" ? ["-R"] : []
                Task {
                    await model.runGitAction(["apply", "--cached", "--whitespace=nowarn"] + reverse + ["-"],
                                             stdin: hunks.patch(for: index))
                }
            }
            .controlSize(.small)
            if entry.detail == "Unstaged" {
                Button("Discard Hunk…") { model.discardHunk(hunks.patch(for: index), file: entry.title) }
                    .controlSize(.small)
            }
        }
    }

    private var headerModeChange: String? {
        let headerText = String(decoding: hunks.header, as: UTF8.self)
        return SplitDiffDocument.parse(headerText).files.first?.modeChange
    }

    private func structuredBody(layout: DiffLayoutMode) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 0) {
                    Color.clear.frame(height: 0).id(SplitDiffSegmentID.top)
                    if let modeChange = headerModeChange {
                        HStack(spacing: 8) {
                            Text("File mode")
                                .font(.caption)
                                .foregroundStyle(.paneSecondary)
                            Text(modeChange)
                                .font(.caption.monospaced())
                                .foregroundStyle(.paneSecondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Color(nsColor: .quaternaryLabelColor).opacity(0.25)))
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(SplitDiffColors.fileHeader)
                        SplitDiffColors.divider.frame(height: 1)
                    }
                    ForEach(hunks.hunks.indices, id: \.self) { index in
                        if index > 0 {
                            SplitDiffColors.divider.frame(height: 1)
                        }
                        let hunk = splitHunks[index]
                        SplitDiffHunkHeaderRow(
                            header: hunk.header,
                            fragmentLength: hunk.fragmentLength,
                            segmentID: SplitDiffSegmentID.hunkHeader(file: 0, hunk: index),
                            findController: findController
                        ) {
                            hunkActionButtons(index: index)
                        }
                        SplitDiffColors.divider.frame(height: 1)
                        switch layout {
                        case .split:
                            LazyVStack(alignment: .leading, spacing: 0) {
                                ForEach(hunk.rows, id: \.id) { row in
                                    SplitDiffRowView(
                                        row: row,
                                        fileID: 0,
                                        hunkID: index,
                                        lineNumberWidth: hunkLineNumberWidth,
                                        findController: findController
                                    )
                                    .id(SplitDiffSegmentID.row(file: 0, hunk: index, row: row.id))
                                }
                            }
                        case .unified:
                            let segmentID = SplitDiffSegmentID.unifiedHunk(file: 0, hunk: index)
                            UnifiedHunkTextView(
                                rows: hunk.unifiedRows,
                                lineNumberWidth: hunkLineNumberWidth,
                                segmentID: segmentID,
                                findController: findController,
                                scrollRequest: findController.scrollRequest
                            )
                            .id(segmentID)
                        }
                    }
                    Color.clear.frame(height: 0).id(SplitDiffSegmentID.bottom)
                }
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(SplitDiffColors.border, lineWidth: 0.75)
                )
                .padding(12)
                .popupSafeTextSelection()
                .forwardReadOnlyTyping()
            }
            .onChange(of: findController.scrollRequest) {
                if let target = findController.activeMatchTarget {
                    scrollToDiffMatch(target, using: proxy)
                }
            }
            .onChange(of: outlineController.scrollRequest) {
                guard let target = outlineController.pendingTarget else { return }
                switch target {
                case .top:
                    proxy.scrollTo(SplitDiffSegmentID.top, anchor: .top)
                case .bottom:
                    proxy.scrollTo(SplitDiffSegmentID.bottom, anchor: .bottom)
                case .segment(let segment):
                    proxy.scrollTo(segment, anchor: .top)
                default:
                    break
                }
            }
        }
    }

    private var rawFallbackBody: some View {
        ScrollViewReader { proxy in
            ScrollView([.vertical, .horizontal]) {
                LazyVStack(alignment: .leading, spacing: 8) {
                    Text(findController.highlighted(renderedHeader, segment: 0))
                        .id(0)
                    ForEach(hunks.hunks.indices, id: \.self) { index in
                        hunkActionButtons(index: index)
                        if renderedHunks.indices.contains(index) {
                            Text(findController.highlighted(renderedHunks[index], segment: index + 1))
                                .id(index + 1)
                        }
                    }
                }
                .font(.body.monospaced()).popupSafeTextSelection().forwardReadOnlyTyping().padding()
            }
            .onChange(of: findController.scrollRequest) {
                if let target = findController.activeMatchSegment {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        proxy.scrollTo(target, anchor: .center)
                    }
                }
            }
            .onChange(of: outlineController.scrollRequest) {
                guard let target = outlineController.pendingTarget else { return }
                switch target {
                case .top:
                    proxy.scrollTo(0, anchor: .top)
                case .bottom:
                    proxy.scrollTo(hunks.hunks.count, anchor: .bottom)
                case .rawHunk(let index):
                    proxy.scrollTo(index + 1, anchor: .top)
                default:
                    break
                }
            }
        }
    }

    private func syncOutline(structured: Bool) {
        outlineController.onShowFind = { [weak findController] query in
            findController?.presentFind(query: query)
        }
        outlineController.update(fromHunks: structured ? splitHunks : [], rawCount: hunks.hunks.count)
    }

    private func syncSegments(structured: Bool, layout: DiffLayoutMode) {
        if structured {
            let hunksCopy = splitHunks
            findController.structuredSegments = {
                var segments: [SegmentedFindController.Segment] = []
                for (hunkIndex, hunk) in hunksCopy.enumerated() {
                    segments.append(.init(
                        id: SplitDiffSegmentID.hunkHeader(file: 0, hunk: hunkIndex),
                        text: hunk.header
                    ))
                    switch layout {
                    case .split:
                        for row in hunk.rows {
                            if let left = row.left, !left.text.isEmpty {
                                segments.append(.init(
                                    id: SplitDiffSegmentID.cell(file: 0, hunk: hunkIndex, row: row.id, isRight: false),
                                    text: left.text
                                ))
                            }
                            if let right = row.right, !right.text.isEmpty {
                                segments.append(.init(
                                    id: SplitDiffSegmentID.cell(file: 0, hunk: hunkIndex, row: row.id, isRight: true),
                                    text: right.text
                                ))
                            }
                        }
                    case .unified:
                        let joined = hunk.unifiedRows.map(\.text).joined(separator: "\n")
                        if !joined.isEmpty {
                            segments.append(.init(
                                id: SplitDiffSegmentID.unifiedHunk(file: 0, hunk: hunkIndex),
                                text: joined
                            ))
                        }
                    }
                }
                return segments
            }
        } else {
            findController.structuredSegments = nil
            let headerString = String(renderedHeader.characters)
            let hunkStrings = renderedHunks.map { String($0.characters) }
            findController.segments = { [headerString] + hunkStrings }
        }
    }
}

private final class ChangesHistoryFilter: ObservableObject {
    @Published var query = ""
}

struct GitContent: View {
    let entry: SmartEntry
    @ObservedObject var model: WorkspaceWindowModel
    var openWindowAction: OpenWindowAction? = nil
    /// False for a conflicted file's Unstaged view, which shows the combined diff. A Conflicts
    /// diff entry (only for files outside the main folder, which have no file entry) shows the resolver.
    var showsConflictResolver = true
    var deferNativeEditor = false
    /// When showing a `.file` entry's Staged/Unstaged diff, registers Find under the `.file` entry's ID.
    var findEntryID: SmartEntry.ID? = nil
    @Environment(\.openWindow) private var envOpenWindow
    @StateObject private var patch: PatchContent

    init(entry: SmartEntry, model: WorkspaceWindowModel, openWindowAction: OpenWindowAction? = nil,
         showsConflictResolver: Bool = true, deferNativeEditor: Bool = false, findEntryID: SmartEntry.ID? = nil) {
        self.entry = entry
        self.model = model
        self.openWindowAction = openWindowAction
        self.showsConflictResolver = showsConflictResolver
        self.deferNativeEditor = deferNativeEditor
        self.findEntryID = findEntryID
        _patch = StateObject(wrappedValue: model.patchContent(for: entry.id, entryID: findEntryID ?? entry.id))
    }

    private var openWindow: OpenWindowAction { openWindowAction ?? envOpenWindow }
    private var effectiveFindEntryID: SmartEntry.ID { findEntryID ?? entry.id }

    var body: some View {
        if let repo = model.git {
            if entry.kind == .changes {
                changesLayout(repo)
            } else if entry.detail == SmartEntry.branchDiffDetail {
                BranchFileDiffView(entry: entry, model: model, state: model.branchChangesState)
            } else if showsConflictResolver, entry.detail == "Conflicts",
                      let change = repo.status.changes.first(where: { $0.path == entry.title && $0.conflicted }) {
                GitConflictView(model: model, change: change, buffer: model.buffer(for: repo.root.appendingPathComponent(change.path)),
                                deferNativeEditor: deferNativeEditor)
                    .id(entry.id)
            } else {
                VStack(spacing: 0) {
                    if let hunks = patch.hunks {
                        HunkDiffView(
                            entry: entry,
                            findEntryID: effectiveFindEntryID,
                            hunks: hunks,
                            hunkLineNumberWidth: patch.hunkLineNumberWidth,
                            renderedHeader: patch.renderedHeader,
                            renderedHunks: patch.renderedHunks,
                            splitHunks: patch.splitHunks,
                            model: model
                        )
                    } else {
                        DiffPatchView(
                            document: patch.splitDocument,
                            unifiedText: patch.text,
                            entryID: effectiveFindEntryID,
                            title: entry.kind == .commit ? "Find in Commit" : "Find in Diff",
                            prefersFileOutline: entry.kind == .commit,
                            window: model
                        )
                    }
                    if let error = model.gitActionError {
                        Text(error).foregroundStyle(.red).popupSafeTextSelection()
                    }
                }
                .task(id: model.gitRevision) {
                    let key = String(model.gitRevision)
                    guard patch.loadedKey != key else { return }
                    let (text, hunks) = await model.patch(entry, in: repo)
                    guard !Task.isCancelled else { return }
                    patch.loadedKey = key
                    let width = hunks.map { GitColors.lineNumberWidth(forHunks: $0.hunks) } ?? 0
                    patch.hunks = hunks
                    patch.hunkLineNumberWidth = width
                    if let hunks {
                        patch.renderedHeader = GitColors.patch(String(decoding: hunks.header, as: UTF8.self))
                        patch.renderedHunks = hunks.hunks.map {
                            GitColors.patch(String(decoding: $0, as: UTF8.self), insideFile: true, minLineNumberWidth: width)
                        }
                        patch.splitHunks = hunks.hunks.compactMap { data in
                            let raw = String(decoding: data, as: UTF8.self)
                            return SplitDiffDocument.parse(raw, insideFile: true, minLineNumberWidth: width)
                                .files.first?.hunks.first
                        }
                        patch.text = AttributedString()
                        patch.splitDocument = SplitDiffDocument(preamble: [], files: [], hasSplitContent: false)
                    } else {
                        patch.renderedHeader = AttributedString()
                        patch.renderedHunks = []
                        patch.splitHunks = []
                        patch.text = GitColors.patch(text)
                        patch.splitDocument = SplitDiffDocument.parse(text)
                    }
                }
                .id(entry.id)
            }
        }
    }

    @StateObject private var historyFilter = ChangesHistoryFilter()
    @AppStorage("changes.showCommitHistory") private var showsHistory = true
    @AppStorage("changes.showsBranchChanges") private var showsBranchChanges = false

    @AppStorage("changes.sideBySideFraction") private var sideBySideFraction = 0.6
    @AppStorage("changes.stackedFraction") private var stackedFraction = 0.6

    private func changesLayout(_ repo: GitWorkspace) -> some View {
        GeometryReader { geometry in
            let sideBySide = geometry.size.width >= 720 && geometry.size.width > geometry.size.height
            VStack(spacing: 0) {
                HStack {
                    CardHeaderCapsule(accessibilityLabel: "Changes") {
                        ToolbarTextSegment(
                            title: "Working Changes",
                            isSelected: !showsBranchChanges,
                            helpText: "Uncommitted edits in the working tree"
                        ) {
                            showsBranchChanges = false
                        }
                        ToolbarTextSegment(
                            title: "Branch Changes",
                            isSelected: showsBranchChanges,
                            helpText: "What this branch’s commits change against a base branch"
                        ) {
                            showsBranchChanges = true
                        }
                    }
                    Spacer()
                    let historyAction = showsHistory ? "Hide Commit History" : "Show Commit History"
                    Button {
                        showsHistory.toggle()
                    } label: {
                        Label(historyAction, systemImage: "clock.arrow.circlepath")
                            .labelStyle(.iconOnly)
                    }
                    .buttonStyle(FlatToolbarButtonStyle())
                    .help(historyAction)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                Divider()
                if !showsHistory {
                    changesList(repo)
                } else {
                    historySplit(repo, sideBySide: sideBySide)
                }
            }
        }
    }

    private func historySplit(_ repo: GitWorkspace, sideBySide: Bool) -> some View {
        GeometryReader { geometry in
            let handle: CGFloat = 8
            let extent = sideBySide ? geometry.size.width : geometry.size.height
            let available = max(0, extent - handle)
            let fraction = sideBySide ? $sideBySideFraction : $stackedFraction
            let minimum = min(sideBySide ? 350.0 : 60.0, available / 2)
            let maximum = available - min(sideBySide ? 220.0 : 60.0, available / 2)
            let length = min(max(available * fraction.wrappedValue, minimum), maximum)
            let resize: (CGFloat) -> Void = { position in
                guard available > 0 else { return }
                fraction.wrappedValue = min(max(position, minimum), maximum) / available
            }
            let layout = sideBySide ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            layout {
                changesList(repo)
                    .frame(width: sideBySide ? length : nil, height: sideBySide ? nil : length)
                Color.clear
                    .overlay {
                        Rectangle().fill(.separator)
                            .frame(width: sideBySide ? 1 : nil, height: sideBySide ? nil : 1)
                    }
                    .frame(width: sideBySide ? handle : nil, height: sideBySide ? nil : handle)
                    .contentShape(Rectangle())
                    .pointerStyle(sideBySide ? .columnResize : .rowResize)
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("changesSplit"))
                        .onChanged { drag in
                            resize((sideBySide ? drag.location.x : drag.location.y) - handle / 2)
                        })
                    .accessibilityElement()
                    .accessibilityLabel("Commit history divider")
                    .accessibilityValue(Text(length / max(available, 1), format: .percent))
                    .accessibilityAdjustableAction { direction in
                        resize(length + (direction == .increment ? 0.05 : -0.05) * available)
                    }
                commitHistory.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .coordinateSpace(name: "changesSplit")
        }
    }

    private var commitHistory: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Commit History").font(.headline).padding(.horizontal, 12).padding(.top, 6)
            CommitHistoryView(window: model, state: model.commitHistoryState,
                              query: $historyFilter.query)
        }
    }

    @ViewBuilder
    private func changesList(_ repo: GitWorkspace) -> some View {
        if showsBranchChanges {
            BranchChangesList(model: model, state: model.branchChangesState, repo: repo)
        } else {
            workingChanges(repo)
        }
    }

    private func workingChanges(_ repo: GitWorkspace) -> some View {
        List {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Menu {
                        ForEach(repo.branches, id: \.self) { name in
                            Toggle(name, isOn: Binding(get: { name == repo.status.branch },
                                                       set: { _ in model.switchBranch(name) }))
                        }
                        if !repo.branches.isEmpty { Divider() }
                        Button("New Branch…") { model.newBranch() }
                        let others = repo.branches.filter { $0 != repo.status.branch }
                        if !others.isEmpty {
                            Menu("Merge Branch") {
                                ForEach(others, id: \.self) { name in
                                    Button("Merge “\(name)” into “\(repo.status.branch)”") {
                                        model.mergeBranch(name)
                                    }
                                    .disabled(repo.operation != nil)
                                }
                            }
                            Menu("Cherry-Pick Branch Tip") {
                                ForEach(others, id: \.self) { name in
                                    Button(name) { model.cherryPick(name) }
                                        .disabled(repo.operation != nil)
                                }
                            }
                        }
                        Button("Cherry-Pick Commit…") { model.promptCherryPick() }
                            .disabled(repo.operation != nil)
                        if !others.isEmpty {
                            Divider()
                            Menu("Delete Branch") {
                                ForEach(others, id: \.self) { name in
                                    Button(name + "…") { model.deleteBranch(name) }
                                }
                            }
                        }
                    } label: {
                        Label([repo.status.branch, repo.status.branch == "(detached)" ? String(repo.status.oid.prefix(8)) : ""]
                                .filter { !$0.isEmpty }.joined(separator: " "),
                              systemImage: "arrow.triangle.branch")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Switch, create, merge, cherry-pick or delete a branch")
                    Spacer()
                    RemoteButtons(model: model, repo: repo)
                }
                GitHubPullRequestRow(model: model, repo: repo)
            }
            if let mainCheckout = repo.mainCheckout {
                HStack(spacing: 8) {
                    Image(systemName: "square.stack.3d.up")
                        .foregroundStyle(.paneSecondary)
                    Text("Worktree of \(mainCheckout.name)")
                        .font(.caption)
                        .foregroundStyle(.paneSecondary)
                    Spacer()
                    Button("Open Main Checkout") {
                        model.openMainCheckout(openWindow: openWindow)
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                    .accessibilityIdentifier("PreChangesOpenMainCheckoutButton")
                }
            }
            if let operation = repo.operation {
                HStack {
                    let labelTitle = switch operation {
                    case .merge: "Merging"
                    case .rebase: "Rebasing"
                    case .cherryPick: "Cherry-picking"
                    }
                    let nextStep = switch operation {
                    case .merge: "Commit to finish the merge."
                    case .rebase: "Continue to the next commit."
                    case .cherryPick: "Continue to finish the cherry-pick."
                    }
                    Label(labelTitle, systemImage: "arrow.triangle.merge")
                    Text(repo.status.changes.contains(where: \.conflicted)
                         ? "Resolve conflicts, then \(operation == .merge ? "commit" : "continue")."
                         : nextStep)
                        .foregroundStyle(.paneSecondary)
                    Spacer()
                    if operation.continueArguments != nil {
                        Button("Continue") { model.continueOperation() }
                            .disabled(repo.status.changes.contains(where: \.conflicted))
                            .help(operation == .cherryPick ? "Commit the resolved cherry-pick" : "Commit the resolved changes and go on with the rebase")
                    }
                    Button("Abort…") { model.abortOperation() }
                        .help("Go back to before the \(operation == .merge ? "merge" : operation == .rebase ? "rebase" : "cherry-pick")")
                }
            }
            if let error = model.gitActionError {
                HStack(alignment: .firstTextBaseline) {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                        .popupSafeTextSelection()
                    Spacer()
                    Button("Dismiss") { model.gitActionError = nil }
                        .buttonStyle(.borderless)
                }
            }
            CommitBox(model: model, repo: repo)
                .listRowSeparator(.hidden, edges: .top)
            if repo.status.changes.isEmpty { Text("Working tree clean") }
            ForEach(GitWorkspace.groups, id: \.self) { group in
                let entries = repo.diffs(group)
                if !entries.isEmpty {
                    let action = GitIndexAction(group: group)
                    Section {
                        ForEach(entries) { diff in
                            let change = repo.status.changes.first { $0.path == diff.title }
                            HStack {
                                Button { model.openChanges(diff, of: change, group: group, placement: .forClick) } label: {
                                    HStack(spacing: 6) {
                                        GitStatusLabel(code: repo.code(for: diff), compact: true)
                                        Text(diff.title)
                                    }
                                }
                                Spacer(minLength: 8)
                                if let stat = repo.lineStat(for: diff), stat.isNonZero {
                                    GitLineStatLabel(stat: stat)
                                }
                                if let change {
                                    Button { action.run(on: [change], model: model) } label: {
                                        Image(systemName: action.symbol)
                                    }
                                    .buttonStyle(.borderless)
                                    .help(action.title)
                                    .accessibilityLabel("\(action.title) \(diff.title)")
                                    if GitIndexAction.discardable(group) {
                                        Button { model.discard([change]) } label: {
                                            Image(systemName: "arrow.uturn.backward.circle")
                                        }
                                        .buttonStyle(.borderless)
                                        .help("Discard Changes…")
                                        .accessibilityLabel("Discard Changes to \(diff.title)")
                                    }
                                }
                            }
                                .contextMenu {
                                    Button("Open") { model.openChanges(diff, of: change, group: group, placement: .popup) }
                                    Button("Open in Pane") { model.openChanges(diff, of: change, group: group, placement: .pane) }
                                    Button("Open to the Right") { model.openChanges(diff, of: change, group: group, placement: .split(.right)) }
                                    Divider()
                                    if let change {
                                        ForEach(GitFileCommand.available(in: group), id: \.self) { command in
                                            Button(command == .discard ? "Discard Changes…" : command.title) {
                                                model.run(command, path: change.path, group: group)
                                            }
                                        }
                                        Divider()
                                    }
                                    AddToChatAction(window: model, title: "Add to Context") { await model.sidebarChatContext(diff) }
                                    if let change {
                                        Divider()
                                        let fileURL = repo.root.appending(path: change.path)
                                        if FileManager.default.fileExists(atPath: fileURL.path) {
                                            Button("Open File in Background") { model.openInBackground([fileURL]) }
                                        }
                                        Button(EditorCommand.openContainingFolder.descriptor.title) {
                                            model.openContainingFolder(fileURL)
                                        }
                                        .disabled(!model.canOpenContainingFolder(fileURL))
                                        if change.worktree != "?", change.index != "A", let gitHubURL = model.gitHubFileURL(fileURL) {
                                            Button("Open on GitHub") { model.openOnGitHub(gitHubURL) }
                                        }
                                    }
                                }
                        }
                    } header: {
                        HStack(spacing: 6) {
                            Text(group)
                            Text("\(entries.count)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.paneSecondary)
                            if let total = repo.totalLineStat(for: group) {
                                GitLineStatLabel(stat: total)
                            }
                            Spacer()
                            if GitIndexAction.discardable(group) {
                                Button("Discard All…") { model.discard(repo.changes(in: group)) }
                                    .buttonStyle(.borderless)
                                    .font(.caption)
                            }
                            Button(action.allTitle) { action.run(on: repo.changes(in: group), model: model) }
                                .buttonStyle(.borderless)
                                .font(.caption)
                        }
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
    }

}

/// Fetch, Pull and Push beside the branch menu. Pull and Push carry the behind and ahead
/// counts; one remote command runs at a time.
private struct RemoteButtons: View {
    @ObservedObject var model: WorkspaceWindowModel
    let repo: GitWorkspace

    var body: some View {
        let busy = model.remoteAction != nil
        let upstream = repo.status.upstream
        HStack(spacing: 10) {
            if let action = model.remoteAction {
                ProgressView().controlSize(.small)
                Text(action).foregroundStyle(.paneSecondary)
            }
            Button { model.fetch() } label: {
                Image(systemName: "arrow.triangle.2.circlepath")
            }
            .disabled(busy || repo.remotes.isEmpty)
            .help(repo.remotes.isEmpty ? "No remotes to fetch from" : "Fetch from all remotes")
            .accessibilityLabel("Fetch")
            Button { model.pull() } label: {
                count(repo.status.behind, systemImage: "arrow.down")
            }
            .disabled(busy || upstream.isEmpty)
            .help(upstream.isEmpty ? "This branch has no upstream to pull from"
                  : "Pull from \(upstream)" + (repo.status.behind > 0 ? " (\(repo.status.behind) behind)" : ""))
            .accessibilityLabel("Pull")
            Button { model.push() } label: {
                count(repo.status.ahead, systemImage: "arrow.up")
            }
            .disabled(busy || repo.pushArguments == nil)
            .help(repo.pushTarget.map { upstream.isEmpty ? "Publish this branch to \($0)" : "Push to \($0)"
                    + (repo.status.ahead > 0 ? " (\(repo.status.ahead) ahead)" : "") }
                  ?? (repo.remotes.isEmpty ? "No remote to push to" : "Choose a remote: none is named origin"))
            .accessibilityLabel("Push")
        }
        .buttonStyle(.borderless)
    }

    private func count(_ n: Int, systemImage: String) -> some View {
        HStack(spacing: 2) {
            Image(systemName: systemImage)
            if n > 0 { Text("\(n)").monospacedDigit() }
        }
    }
}

/// The commit message field and the controls around it. The button's title and the line
/// beside it always say what pressing it will do (`GitCommit.plan`). ⌘Return commits.
struct CommitBox: View {
    @ObservedObject var model: WorkspaceWindowModel
    let repo: GitWorkspace
    var autoFocus: Bool = false
    @FocusState private var isCommitFieldFocused: Bool

    private struct AutoGenerateTrigger: Equatable {
        let contextKey: CommitSuggestionContextKey
        let enabled: Bool
        let isBlank: Bool
    }

    private var autoGenerateTrigger: AutoGenerateTrigger {
        AutoGenerateTrigger(
            contextKey: model.commitSuggestionContextKey(for: repo, options: model.commitOptions),
            enabled: model.autoGenerateCommitMessageEnabled,
            isBlank: GitCommit.isBlank(model.commitMessage)
        )
    }

    var body: some View {
        let options = model.commitOptions
        let suggested = model.activeSuggestedCommitMessage
        let plan = GitCommit.plan(message: model.effectiveCommitMessage, status: repo.status, options: options,
                                  head: repo.head, operation: repo.operation)
        let placeholder = suggested ?? (options.amend ? "Message for the amended commit" : "Commit message")
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topLeading) {
                if model.commitMessage.isEmpty {
                    Text(placeholder)
                        .foregroundStyle(Color(nsColor: .placeholderTextColor))
                        .lineLimit(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .allowsHitTesting(false)
                }
                TextField("", text: $model.commitMessage, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...8)
                    .focused($isCommitFieldFocused)
                    .accessibilityLabel("Commit message")
                    .accessibilityValue(model.commitMessage.isEmpty ? (suggested ?? "") : model.commitMessage)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .paneInputSurface(isFocused: isCommitFieldFocused, cornerRadius: 6)
            .contentShape(Rectangle())
            .onTapGesture { isCommitFieldFocused = true }
            CommitControlsLayout {
                Menu {
                    Picker("Include", selection: $model.commitOptions.scope) {
                        ForEach(CommitScope.allCases, id: \.self) { scope in
                            Text(scope.title).tag(scope)
                        }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Text(options.scope == .automatic ? "Automatic: \(plan.scope == .staged ? "Staged" : "All")" : options.scope.title)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .menuStyle(.borderlessButton)
                .help(options.scope.help)
                .accessibilityLabel("What to commit")

                Toggle("Amend", isOn: Binding(get: { options.amend }, set: { model.setAmend($0) }))
                    .toggleStyle(.checkbox)
                    .fixedSize()
                    .disabled(repo.head == nil)
                    .help("Replace the last commit with this message and anything staged")

                HStack(spacing: 10) {
                    if model.intelligenceAvailability.isAvailable {
                        let canGenerate = GitCommit.plan(message: "x", status: repo.status, options: options,
                                                         head: repo.head, operation: repo.operation).blocker == nil
                        let isBusy = model.isGeneratingCommitMessage || model.isAutoGeneratingCommitMessage
                        Button {
                            model.generateCommitMessage()
                            if suggested != nil {
                                isCommitFieldFocused = true
                            }
                        } label: {
                            if isBusy {
                                ProgressView()
                                    .controlSize(.small)
                                    .scaleEffect(0.7)
                                    .frame(width: 16, height: 16)
                            } else {
                                Image(systemName: "sparkles")
                            }
                        }
                        .buttonStyle(.borderless)
                        .disabled(!canGenerate || model.isGeneratingCommitMessage || model.isCommitting)
                        .help(isBusy ? "Generating commit message…"
                              : !canGenerate ? "No changes to summarize"
                              : suggested != nil ? "Insert suggested commit message to edit"
                              : "Generate commit message with on-device model")
                        .accessibilityLabel("Generate commit message")
                        .accessibilityIdentifier("PreGenerateCommitMessageButton")
                    }
                    Menu {
                        Toggle("Sign Off", isOn: $model.commitOptions.signOff)
                        Toggle("Skip Hooks", isOn: $model.commitOptions.skipHooks)
                        Divider()
                        Button(plan.buttonTitle + " & Push") { model.commit(thenPush: true) }
                            .disabled(plan.blocker != nil || model.isCommitting || repo.pushArguments == nil
                                      || model.remoteAction != nil)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Commit options")
                    .accessibilityLabel("Commit options")
                }
                .fixedSize()

                Button(plan.buttonTitle) { model.commit() }
                    .fixedSize()
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(plan.blocker != nil || model.isCommitting)
                    .help("\(plan.buttonTitle) (⌘Return)")
            }
            let optionTags = [options.signOff ? "Signed off" : nil, options.skipHooks ? "Hooks skipped" : nil]
                .compactMap { $0 }
                .joined(separator: " · ")
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if let made = model.lastCommit, made.hash == repo.status.oid, !options.amend, repo.operation == nil {
                    Text((made.amended ? "Amended " : "Committed ") + String(made.hash.prefix(7)) + ".")
                    Button("Undo") { model.undoLastCommit() }
                        .buttonStyle(.link)
                        .foregroundStyle(.tint)
                        .help("Move the branch back and keep the changes staged")
                    if !optionTags.isEmpty {
                        Text("· " + optionTags)
                    }
                } else {
                    let statusText = plan.blocker == "Enter a commit message." || plan.blocker == nil ? plan.summary : plan.blocker!
                    Text(optionTags.isEmpty ? statusText : "\(statusText) · \(optionTags)")
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(.caption)
            .foregroundStyle(.paneSecondary)
        }
        .padding(.vertical, 4)
        .onAppear {
            model.scheduleAutoCommitMessageIfNeeded()
            if autoFocus {
                isCommitFieldFocused = true
            }
        }
        .onChange(of: autoGenerateTrigger) { _, _ in
            model.scheduleAutoCommitMessageIfNeeded()
        }
        // No cancel on disappear: List recycles this row when it scrolls out of view, which
        // used to drop the draft. The task checks the repo state before storing its result.
    }
}

/// Lays out CommitBox's 4 controls (scope, Amend, tools, Commit) on one row when wide enough
/// (Changes pane), or splits cleanly into two balanced rows in narrow panes and popovers:
/// Row 1: scope (leading) + Amend (trailing); Row 2: tools (leading) + Commit (trailing).
private struct CommitControlsLayout: Layout {
    var spacing: CGFloat = 10
    var minGap: CGFloat = 12
    var rowSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 4 else { return .zero }
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let oneRowWidth = sizes[0].width + spacing + sizes[1].width + minGap + sizes[2].width + spacing + sizes[3].width
        let available = proposal.width ?? oneRowWidth
        if oneRowWidth <= available {
            let height = sizes.map(\.height).max() ?? 0
            return CGSize(width: proposal.width ?? oneRowWidth, height: height)
        }
        let row1Height = max(sizes[0].height, sizes[1].height)
        let row2Height = max(sizes[2].height, sizes[3].height)
        return CGSize(width: available, height: row1Height + rowSpacing + row2Height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 4 else { return }
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let oneRowWidth = sizes[0].width + spacing + sizes[1].width + minGap + sizes[2].width + spacing + sizes[3].width
        if oneRowWidth <= bounds.width {
            let midY = bounds.midY
            subviews[0].place(at: CGPoint(x: bounds.minX, y: midY), anchor: .leading,
                              proposal: ProposedViewSize(sizes[0]))
            subviews[1].place(at: CGPoint(x: bounds.minX + sizes[0].width + spacing, y: midY), anchor: .leading,
                              proposal: ProposedViewSize(sizes[1]))
            subviews[3].place(at: CGPoint(x: bounds.maxX, y: midY), anchor: .trailing,
                              proposal: ProposedViewSize(sizes[3]))
            subviews[2].place(at: CGPoint(x: bounds.maxX - sizes[3].width - spacing, y: midY), anchor: .trailing,
                              proposal: ProposedViewSize(sizes[2]))
        } else {
            let row1Height = max(sizes[0].height, sizes[1].height)
            let row2Height = max(sizes[2].height, sizes[3].height)
            let row1MidY = bounds.minY + row1Height / 2
            let row2MidY = bounds.minY + row1Height + rowSpacing + row2Height / 2
            let maxScopeWidth = max(0, bounds.width - sizes[1].width - spacing)
            let scopeWidth = min(sizes[0].width, maxScopeWidth)
            subviews[0].place(at: CGPoint(x: bounds.minX, y: row1MidY), anchor: .leading,
                              proposal: ProposedViewSize(width: scopeWidth, height: sizes[0].height))
            subviews[1].place(at: CGPoint(x: bounds.maxX, y: row1MidY), anchor: .trailing,
                              proposal: ProposedViewSize(sizes[1]))
            subviews[2].place(at: CGPoint(x: bounds.minX, y: row2MidY), anchor: .leading,
                              proposal: ProposedViewSize(sizes[2]))
            subviews[3].place(at: CGPoint(x: bounds.maxX, y: row2MidY), anchor: .trailing,
                              proposal: ProposedViewSize(sizes[3]))
        }
    }
}

/// What a Changes group's buttons do: staged files unstage, everything else stages
/// (staging a conflicted file marks it resolved, as `git add` does).
private enum GitIndexAction {
    case stage, unstage, markResolved

    init(group: String) {
        self = switch group {
        case "Staged": .unstage
        case "Conflicts": .markResolved
        default: .stage
        }
    }

    var title: String {
        switch self {
        case .stage: "Stage"
        case .unstage: "Unstage"
        case .markResolved: "Mark Resolved"
        }
    }

    var allTitle: String {
        switch self {
        case .stage: "Stage All"
        case .unstage: "Unstage All"
        case .markResolved: "Mark All Resolved"
        }
    }

    /// Groups whose worktree edits can be thrown away.
    static func discardable(_ group: String) -> Bool { group == "Unstaged" || group == "Untracked" }

    var symbol: String { self == .unstage ? "minus.circle" : "plus.circle" }

    @MainActor func run(on changes: [GitChange], model: WorkspaceWindowModel) {
        if self == .unstage { model.unstage(changes) } else { model.stage(changes) }
    }
}

/// Git's default terminal colors, adapted so each stays readable in light and dark mode.
enum GitColors {
    static let added = adaptive(light: .systemGreen, dark: .systemGreen)
    static let removed = adaptive(light: .systemRed, dark: .systemRed)
    static let fragment = adaptive(light: NSColor(srgbRed: 0, green: 0.52, blue: 0.62, alpha: 1), dark: .systemCyan)
    static let commit = adaptive(light: NSColor(srgbRed: 0.62, green: 0.48, blue: 0, alpha: 1), dark: .systemYellow)
    static let renamed = adaptive(light: .systemBlue, dark: .systemBlue)

    private static func adaptive(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }

    static func color(_ tone: GitTone) -> Color? {
        switch tone {
        case .added: added
        case .removed: removed
        case .fragment: fragment
        case .commit, .modified: commit
        case .renamed: renamed
        case .plain, .meta: nil
        }
    }

    static let gutterNumber = Color(nsColor: .paneSecondaryLabel)
    static let gutterSeparator = Color(nsColor: .paneTertiaryLabel)

    /// Shared line-number column width across separate hunk chunks of one file diff.
    static func lineNumberWidth(forHunks hunks: [Data]) -> Int {
        hunks.reduce(0) { width, data in
            let lines = String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
            return max(width, GitPatchColors.lineNumberWidth(for: GitPatchColors.parseLines(lines, insideFile: true)))
        }
    }

    /// `git diff`/`git show` output colored the way git colors it in a terminal, with old/new
    /// line numbers in a muted gutter beside hunk lines.
    static func patch(_ text: String, insideFile: Bool = false, minLineNumberWidth: Int = 0) -> AttributedString {
        let lines = GitPatchColors.splitLines(text)
        let parsed = GitPatchColors.parseLines(lines, insideFile: insideFile)
        let width = max(minLineNumberWidth, GitPatchColors.lineNumberWidth(for: parsed))
        var result = AttributedString()
        for (offset, (line, info)) in zip(lines, parsed).enumerated() {
            if let gutter = GitPatchColors.gutterText(for: info, width: width) {
                var numbers = AttributedString(gutter)
                numbers.foregroundColor = gutterNumber
                var sep = AttributedString(" │ ")
                sep.foregroundColor = gutterSeparator
                result += numbers
                result += sep
            }
            let tone = info.tone
            var head = AttributedString(tone == .fragment ? String(line.prefix(GitPatchColors.fragmentLength(line))) : String(line))
            if tone == .meta { head.inlinePresentationIntent = .stronglyEmphasized }
            if let color = color(tone) { head.foregroundColor = color }
            result += head
            if tone == .fragment { result += AttributedString(String(line.dropFirst(GitPatchColors.fragmentLength(line)))) }
            if offset < lines.count - 1 { result += AttributedString("\n") }
        }
        return result
    }
}

/// Added and removed line counts (`+N −M`) for a file row or Changes section header.
struct GitLineStatLabel: View {
    let stat: GitLineStat

    var body: some View {
        HStack(spacing: 4) {
            if stat.added > 0 {
                Text("+\(stat.added)").foregroundStyle(GitColors.added)
            }
            if stat.removed > 0 {
                Text("−\(stat.removed)").foregroundStyle(GitColors.removed)
            }
        }
        .font(.caption.monospacedDigit())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(stat.added) added, \(stat.removed) removed")
    }
}

/// A single right-aligned status letter with a leading staging annotation (`✓` when staged,
/// half-filled circle when partially staged), colored by letter.
struct GitStatusLabel: View {
    let code: String
    var emphasized = false

    /// Drops staging annotations, for rows in Changes that already group by side.
    var compact = false

    var body: some View {
        let badge = GitStatusColors.badge(for: code)
        let color = emphasized ? Color.white : (GitColors.color(badge.tone) ?? .secondary)
        HStack(spacing: 2) {
            if !compact {
                switch badge.staging {
                case .staged:
                    Image(systemName: "checkmark")
                        .font(.system(size: 8.5, weight: .bold))
                case .partial:
                    Image(systemName: "circle.lefthalf.filled")
                        .font(.system(size: 8.5, weight: .semibold))
                case .unstaged:
                    EmptyView()
                }
            }
            Text(verbatim: String(badge.letter))
                .font(.caption.weight(.semibold).monospaced())
                .frame(minWidth: 11, alignment: .center)
        }
        .foregroundStyle(color)
    }
}

extension CommitOptions {
    private static let scopeKey = "PreCommitScope"

    /// Fresh options with the Include scope last chosen in any window.
    static var remembered: CommitOptions {
        CommitOptions(scope: UserDefaults.standard.string(forKey: scopeKey).flatMap(CommitScope.init(rawValue:)) ?? .automatic)
    }

    func remember() {
        UserDefaults.standard.set(scope.rawValue, forKey: Self.scopeKey)
    }
}
