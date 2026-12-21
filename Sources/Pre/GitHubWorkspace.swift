import AppKit
import EditorCore
import SwiftUI

/// A GitHub Actions job's failed-step log in the checks popover.
enum CheckLogState: Equatable {
    case loading
    case loaded(String)
    case failed(String)
}

/// What Pre knows about GitHub for the window's repository. Local Git never waits on it.
struct GitHubState: Equatable {
    /// The selected remote's GitHub repository; nil when it isn't on GitHub (or there's no remote).
    var repository: GitHubRepository?
    /// gh's state for the repository's host; nil until checked.
    var access: GitHubAccess?
    /// Root, remote and branch the branch-specific fields below belong to.
    var scope = ""
    /// The branch the pull request below belongs to.
    var branch = ""
    var pullRequest: GitHubPullRequest?
    /// Whether gh has answered for `branch`, so a missing pull request really means none.
    var pullRequestLoaded = false
    /// The ref file links point at (a pushed commit or a remote branch) and the files it has.
    var fileRef: String?
    var publishedPaths: Set<String> = []
    /// HEAD's commits that aren't on the remote yet, which GitHub can't show.
    var unpushedCommits: Set<String> = []
    /// The remote's default branch, the base for new pull requests.
    var defaultBranch: String?
    /// gh's message when reading the pull request failed (offline, rate-limited).
    var error: String?
    /// Review comment threads on `pullRequest`, sorted by file path and line.
    var reviewThreads: [GitHubReviewThread] = []
    /// General PR conversation comments and review summaries on `pullRequest`.
    var conversationComments: [GitHubPRComment] = []
    /// gh's message when reading review comments failed (the PR itself may still be loaded).
    var reviewCommentsError: String?
    /// Commit messages (subject and body) unique to `branch` (`base..HEAD`).
    var branchCommitMessages: [String] = []
    /// Repo-relative file paths changed on `branch` (`base...HEAD`).
    var branchChangedPaths: [String] = []
    var isLoading = false
    var key = ""
    var refreshedAt: Date?

    var unresolvedReviewCount: Int { reviewThreads.filter { !$0.isResolved }.count }
    var resolvedReviewCount: Int { reviewThreads.filter(\.isResolved).count }
    var hasAnyPRComments: Bool { !reviewThreads.isEmpty || !conversationComments.isEmpty }

    /// Whether a pull request can be created from `branch` against `defaultBase`.
    func canCreatePullRequest(defaultBase: String?) -> Bool {
        guard case .signedIn = access, repository != nil, pullRequestLoaded, pullRequest?.state != .open,
              !branch.isEmpty, branch != "(detached)" else { return false }
        return branch != defaultBase
    }
}

/// The repository's open pull requests and issues for the GitHub pane. Repository-scoped, so a
/// branch change or a pull request refresh leaves them alone.
struct GitHubListsState: Equatable {
    var repository: GitHubRepository?
    var pullRequests: [GitHubPullRequest] = []
    var pullRequestsLoaded = false
    var pullRequestsError: String?
    var issues: [GitHubIssue] = []
    var issuesLoaded = false
    var issuesError: String?
    var isLoading = false
    var refreshedAt: Date?
}

extension WorkspaceWindowModel {
    /// Trimmed `workspace.defaultBranch` setting, or nil when empty (auto-detect).
    var configuredDefaultBranch: String? {
        let trimmed = settings.string(for: .workspaceDefaultBranch).trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Default base branch for new pull requests: `workspace.defaultBranch` when set and different
    /// from the current branch, else the remote's default branch.
    var defaultPullRequestBase: String? {
        if let configured = GitBranchDiff.normalizedBranchName(
            configuredDefaultBranch,
            remote: gitHub.repository?.remote,
            remotes: git?.remotes ?? []
        ), configured != gitHub.branch {
            return configured
        }
        return gitHub.defaultBranch
    }

    var canCreatePullRequest: Bool {
        gitHub.canCreatePullRequest(defaultBase: defaultPullRequestBase)
    }

    /// Current branch context (branch name, current PR, branch commits, and changed paths) for
    /// ranking related GitHub pull requests and issues.
    var gitHubBranchContext: GitHubBranchContext {
        var paths = gitHub.branchChangedPaths
        if let changes = git?.status.changes {
            for change in changes {
                paths.append(change.path)
            }
        }
        return GitHubBranchContext(
            branch: git?.status.branch ?? gitHub.branch,
            repositoryOwner: gitHub.repository?.owner,
            defaultBranch: defaultPullRequestBase ?? gitHub.defaultBranch,
            currentPullRequest: gitHub.pullRequest,
            commitMessages: gitHub.branchCommitMessages,
            changedPaths: paths
        )
    }

    /// `gh`, or a fixture script set with `-PreGHExecutable` (docs/TEMPORARY.md).
    var ghExecutable: String {
        UserDefaults.standard.string(forKey: "PreGHExecutable").flatMap { $0.isEmpty ? nil : $0 } ?? "gh"
    }

    func runGH(_ args: [String], stdin: Data? = nil, timeout: TimeInterval = 30) async -> ProcessOutput {
        await runProcess(ghExecutable, arguments: args, workingDirectory: git?.root,
                         environmentAdditions: GitHubCLI.environment, stdin: stdin,
                         refreshStatus: false, timeout: timeout)
    }

    /// Re-reads the selected remote, gh access and the current branch's pull request. Runs after
    /// every Git refresh but reaches GitHub at most once a minute unless the branch, HEAD or
    /// remote changed, or `force` is set (after a push, a new pull request, or Refresh).
    func refreshGitHub(force: Bool = false) {
        guard let git else {
            gitHubRefresh?.cancel()
            if gitHub != GitHubState() { gitHub = GitHubState() }
            return
        }
        let remote = GitHubRepository.selectedRemote(upstream: git.status.upstream, remotes: git.remotes)
        let branch = git.status.branch
        let scope = [git.root.path, remote ?? "", branch].joined(separator: "\n")
        let key = scope + "\n" + git.status.oid
        if !force, key == gitHub.key, gitHub.isLoading
            || gitHub.refreshedAt.map({ Date().timeIntervalSince($0) < 60 }) == true { return }
        gitHubRefresh?.cancel()
        let root = git.root
        let status = git.status
        // Another branch or remote: drop the old pull request and links now, not when gh answers.
        if gitHub.scope != scope {
            gitHub = GitHubState(repository: gitHub.repository?.remote == remote ? gitHub.repository : nil,
                                 access: gitHub.access, scope: scope, branch: branch)
        }
        gitHub.key = key
        gitHub.isLoading = true
        gitHubRefresh = Task {
            var state = GitHubState(scope: scope, branch: branch, key: key, refreshedAt: Date())
            defer { if !Task.isCancelled { gitHub = state } }
            guard let remote else { return }
            let url = await gitCommand(["remote", "get-url", "--", remote], at: root)
            guard !Task.isCancelled, url.outcome.isSuccess,
                  let repository = GitHubRepository(remote: remote, url: url.stdoutText) else { return }
            state.repository = repository
            let remoteHeadRef = await gitCommand(["symbolic-ref", "-q", "refs/remotes/\(remote)/HEAD"], at: root)
                .stdoutText
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let remoteHeadShort = remoteHeadRef.hasPrefix("refs/remotes/")
                ? String(remoteHeadRef.dropFirst("refs/remotes/".count))
                : ""
            state.defaultBranch = repository.defaultBranch(symbolicRef: remoteHeadShort)
            let configuredBase = GitBranchDiff.normalizedBranchName(
                configuredDefaultBranch,
                remote: remote,
                remotes: git.remotes
            )
            let isDefaultBranch: Bool = {
                if let defaultName = configuredBase ?? state.defaultBranch {
                    return branch == defaultName
                }
                let lower = branch.lowercased()
                return lower == "main" || lower == "master"
            }()
            var branchRefs: [String] = []
            var historyBaseRef: String?
            if !branch.isEmpty, branch != "(detached)", !isDefaultBranch {
                let refOutput = await gitCommand(GitBranchDiff.refArguments, at: root)
                branchRefs = GitBranchDiff.refs(refOutput.stdout).filter {
                    $0 != "refs/heads/\(branch)" && $0 != "refs/remotes/\(remote)/\(branch)"
                }
                let knownPRBase = gitHub.scope == scope ? gitHub.pullRequest?.baseRefName : nil
                historyBaseRef = GitBranchDiff.automaticBase(
                    pullRequestBase: knownPRBase,
                    configuredDefaultBranch: configuredDefaultBranch,
                    remote: remote,
                    remoteHead: remoteHeadRef,
                    refs: branchRefs
                )?.ref
                if let historyBaseRef {
                    let history = await readBranchHistory(baseRef: historyBaseRef, at: root)
                    state.branchCommitMessages = history.messages
                    state.branchChangedPaths = history.paths
                }
            }
            // What GitHub has, from local remote-tracking refs, so links never point at local-only work.
            let target = Self.fileLinkTarget(status: status, remote: remote, defaultBranch: state.defaultBranch)
            if let target {
                let tree = await gitCommand(["ls-tree", "-r", "--name-only", "-z", target.local, "--"], at: root)
                if tree.outcome.isSuccess {
                    state.fileRef = target.url
                    state.publishedPaths = Set(tree.stdoutText.split(separator: "\0").map(String.init))
                }
            }
            if status.oid.count >= 40 {
                let unpushed = await gitCommand(["rev-list", "--max-count=5000", "HEAD", "--not", "--remotes=\(remote)"], at: root)
                state.unpushedCommits = Set(unpushed.stdoutText.split(whereSeparator: \.isNewline).map(String.init))
            }
            guard !Task.isCancelled else { return }
            // Links are ready before gh answers; the pull request stays as it was meanwhile.
            var interim = state
            interim.access = gitHub.access
            interim.pullRequest = gitHub.pullRequest
            interim.pullRequestLoaded = gitHub.pullRequestLoaded
            interim.error = gitHub.error
            interim.reviewThreads = gitHub.reviewThreads
            interim.conversationComments = gitHub.conversationComments
            interim.reviewCommentsError = gitHub.reviewCommentsError
            interim.isLoading = true
            gitHub = interim
            let auth = await runGH(GitHubAccess.statusArguments(host: repository.host), timeout: 15)
            guard !Task.isCancelled else { return }
            state.access = GitHubAccess.parse(outcome: auth.outcome, stdout: auth.stdoutText, stderr: auth.stderrText)
            guard case .signedIn = state.access, !branch.isEmpty, branch != "(detached)" else { return }
            let list = await runGH(GitHubPullRequest.listArguments(repository: repository, branch: branch))
            guard !Task.isCancelled else { return }
            if list.outcome.isSuccess {
                state.pullRequest = try? GitHubPullRequest.current(fromList: list.stdout, repository: repository)
                state.pullRequestLoaded = true
            } else {
                state.error = Self.ghMessage(list, fallback: "Couldn’t read pull requests")
                // Keep showing what was there before a transient failure (same branch: see `scope`).
                state.pullRequest = gitHub.pullRequest
                state.pullRequestLoaded = gitHub.pullRequestLoaded
                state.reviewThreads = gitHub.reviewThreads
                state.conversationComments = gitHub.conversationComments
            }
            if let pr = state.pullRequest {
                if !isDefaultBranch, !pr.baseRefName.isEmpty, !branchRefs.isEmpty {
                    let prBaseRef = GitBranchDiff.automaticBase(
                        pullRequestBase: pr.baseRefName,
                        configuredDefaultBranch: configuredDefaultBranch,
                        remote: remote,
                        remoteHead: remoteHeadRef,
                        refs: branchRefs
                    )?.ref
                    if let prBaseRef, prBaseRef != historyBaseRef {
                        let history = await readBranchHistory(baseRef: prBaseRef, at: root)
                        guard !Task.isCancelled else { return }
                        state.branchCommitMessages = history.messages
                        state.branchChangedPaths = history.paths
                    }
                }
                switch await fetchPullRequestComments(repository: repository, pullRequestNumber: pr.number) {
                case .loaded(let threads, let conversationComments):
                    guard !Task.isCancelled else { return }
                    state.reviewThreads = threads
                    state.conversationComments = conversationComments
                    state.reviewCommentsError = nil
                case .failed(let message):
                    guard !Task.isCancelled else { return }
                    state.reviewCommentsError = message
                    if gitHub.pullRequest?.number == pr.number {
                        state.reviewThreads = gitHub.reviewThreads
                        state.conversationComments = gitHub.conversationComments
                    }
                }
            }
        }
    }

    private func readBranchHistory(baseRef: String, at root: URL) async -> (messages: [String], paths: [String]) {
        let branchLog = await gitCommand(
            ["log", "-z", "--no-merges", "--format=%B", "-50", baseRef + "..HEAD", "--"],
            at: root
        )
        let messages: [String] = branchLog.outcome.isSuccess
            ? branchLog.stdoutText
                .split(separator: "\0")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            : []
        let branchFiles = await gitCommand(
            ["diff", "--name-only", "-z", baseRef + "...HEAD", "--"],
            at: root
        )
        let paths: [String] = branchFiles.outcome.isSuccess
            ? branchFiles.stdoutText
                .split(separator: "\0")
                .map(String.init)
                .filter { !$0.isEmpty }
            : []
        return (messages, paths)
    }

    static func ghMessage(_ output: ProcessOutput, fallback: String) -> String {
        if case .failedToLaunch = output.outcome { return "The GitHub CLI (gh) isn’t installed." }
        if output.outcome.isCancelled { return fallback + " (gh took too long)." }
        return [output.stderrText, output.stdoutText]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? fallback + "."
    }

    // MARK: Open on GitHub

    /// Where file links point: HEAD's commit once pushed (a permalink), else the upstream branch,
    /// else the default branch, as the URL ref and the local ref holding the same tree.
    static func fileLinkTarget(status: GitStatus, remote: String, defaultBranch: String?) -> (url: String, local: String)? {
        if status.upstream.hasPrefix(remote + "/") {
            if status.ahead == 0, status.oid.count >= 40 { return (status.oid, "HEAD") }
            return (String(status.upstream.dropFirst(remote.count + 1)), "refs/remotes/" + status.upstream)
        }
        return defaultBranch.map { ($0, "refs/remotes/\(remote)/\($0)") }
    }

    /// The file on GitHub, or nil when GitHub doesn't have it at the linked ref (new or unpushed).
    func gitHubFileURL(_ url: URL, line: Int? = nil) -> URL? {
        guard let git, let repository = gitHub.repository, let ref = gitHub.fileRef else { return nil }
        let rootPath = git.root.resolvingSymlinksInPath().standardizedFileURL.path
        let filePath = url.resolvingSymlinksInPath().standardizedFileURL.path
        guard filePath.hasPrefix(rootPath + "/") else { return nil }
        let path = String(filePath.dropFirst(rootPath.count + 1))
        guard gitHub.publishedPaths.contains(path) else { return nil }
        return repository.fileURL(ref: ref, path: path, line: line)
    }

    /// Opens a file on GitHub at the insertion point's line when the file matches what's pushed
    /// (saved, unchanged in Git), else the file itself.
    func openFileOnGitHub(_ url: URL) {
        var line: Int?
        if let buffer = loadedBuffer(for: url), !buffer.isDirty, git?.change(for: url) == nil {
            line = buffer.currentLineAndColumn.line
        }
        openOnGitHub(gitHubFileURL(url, line: line))
    }

    /// The commit on GitHub, or nil while it exists only locally.
    func gitHubCommitURL(_ sha: String) -> URL? {
        guard !gitHub.unpushedCommits.contains(sha) else { return nil }
        return gitHub.repository?.commitURL(sha)
    }

    func openOnGitHub(_ url: URL?) {
        guard let url else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: PR Review Comments & Repository Lists

    private enum PRCommentsFetchResult {
        case loaded([GitHubReviewThread], [GitHubPRComment])
        case failed(String)
    }

    /// Fetches all pages of review threads (plus top-level conversation comments and review
    /// summaries on the first page) so large PRs don't silently drop threads or replies.
    private func fetchPullRequestComments(repository: GitHubRepository, pullRequestNumber: Int) async -> PRCommentsFetchResult {
        let maxPages = 20
        var allThreads: [GitHubReviewThread] = []
        var conversationComments: [GitHubPRComment] = []
        var commentCursors: [String: String] = [:]
        var nextCursor: String? = nil

        for pageIndex in 0..<maxPages {
            let output = await runGH(GitHubReviewThread.fetchArguments(repository: repository,
                                                                       pullRequestNumber: pullRequestNumber,
                                                                       after: nextCursor))
            if Task.isCancelled { return .failed("Cancelled.") }
            guard output.outcome.isSuccess else {
                return .failed(Self.ghMessage(output, fallback: "Couldn’t read review comments"))
            }
            guard let page = try? GitHubReviewThread.parsePage(graphQLData: output.stdout) else {
                return .failed("Couldn’t read review comments.")
            }
            if pageIndex == 0 {
                conversationComments = page.conversationComments
            }
            allThreads.append(contentsOf: page.threads)
            for (threadID, cursor) in page.truncatedCommentCursors {
                commentCursors[threadID] = cursor
            }
            nextCursor = page.nextCursor
            if nextCursor == nil { break }
        }

        if !commentCursors.isEmpty {
            for index in allThreads.indices {
                let thread = allThreads[index]
                var cursor = commentCursors[thread.id]
                guard cursor != nil else { continue }
                var combinedComments = thread.comments
                for _ in 0..<maxPages {
                    guard let currentCursor = cursor else { break }
                    let output = await runGH(GitHubReviewThread.fetchCommentsArguments(repository: repository,
                                                                                       threadID: thread.id,
                                                                                       after: currentCursor))
                    if Task.isCancelled { return .failed("Cancelled.") }
                    guard output.outcome.isSuccess else {
                        return .failed(Self.ghMessage(output, fallback: "Couldn’t read review comments"))
                    }
                    guard let page = try? GitHubReviewThread.parseCommentsPage(graphQLData: output.stdout) else {
                        return .failed("Couldn’t read review comments.")
                    }
                    combinedComments.append(contentsOf: page.comments)
                    cursor = page.nextCursor
                }
                allThreads[index] = GitHubReviewThread(
                    id: thread.id,
                    path: thread.path,
                    startLine: thread.startLine,
                    line: thread.line,
                    diffSide: thread.diffSide,
                    isResolved: thread.isResolved,
                    isOutdated: thread.isOutdated,
                    comments: combinedComments
                )
            }
        }

        return .loaded(GitHubReviewThread.sorted(allThreads), conversationComments)
    }

    var gitHubEntry: SmartEntry {
        .github(pinned: false,
                detail: gitHub.repository.map { "\($0.owner)/\($0.name)" },
                unresolvedCount: gitHub.unresolvedReviewCount)
    }

    /// Opens the GitHub pane (or focuses it where it is), optionally selecting a segment.
    func showGitHub(_ segment: GitHubPaneSegment? = nil, asPopup: Bool? = nil) {
        guard git != nil else { return }
        if let segment {
            gitHubViewState.query = ""
            gitHubViewState.segment = segment
        }
        markGitHubShown()
        sidebarClose.unhide(SmartEntry.githubID)
        if let asPopup {
            open(entry(id: SmartEntry.githubID) ?? gitHubEntry, asPopup: asPopup)
        } else if let pane = area.layout.pane(containing: SmartEntry.githubID) {
            focusPane(pane)
        } else if area.popup?.entry != SmartEntry.githubID {
            open(entry(id: SmartEntry.githubID) ?? gitHubEntry)
        }
        refreshGitHubLists()
    }

    /// Fetches the repository's open pull requests and open issues on demand for the GitHub pane.
    /// Kept apart from `gitHub`, which `refreshGitHub` replaces wholesale on every refresh.
    func refreshGitHubLists(force: Bool = false) {
        guard let repository = gitHub.repository, case .signedIn = gitHub.access else { return }
        if gitHubLists.repository != repository {
            gitHubListsRefresh?.cancel()
            gitHubLists = GitHubListsState(repository: repository)
        } else if !force, gitHubLists.isLoading
                    || gitHubLists.refreshedAt.map({ Date().timeIntervalSince($0) < 60 }) == true {
            return
        }
        gitHubListsRefresh?.cancel()
        gitHubLists.isLoading = true
        gitHubListsRefresh = Task {
            async let prsOut = runGH(GitHubPullRequest.repoListArguments(repository: repository))
            async let issuesOut = runGH(GitHubIssue.listArguments(repository: repository))
            let (prOutput, issueOutput) = await (prsOut, issuesOut)
            guard !Task.isCancelled, gitHubLists.repository == repository else { return }
            var updated = gitHubLists
            updated.isLoading = false
            updated.refreshedAt = Date()
            if prOutput.outcome.isSuccess, let prs = try? GitHubPullRequest.parseList(data: prOutput.stdout) {
                updated.pullRequests = prs
                updated.pullRequestsLoaded = true
                updated.pullRequestsError = nil
            } else {
                updated.pullRequestsError = Self.ghMessage(prOutput, fallback: "Couldn’t load pull requests")
            }
            if issueOutput.outcome.isSuccess, let issues = try? GitHubIssue.parseList(data: issueOutput.stdout) {
                updated.issues = issues
                updated.issuesLoaded = true
                updated.issuesError = nil
            } else {
                updated.issuesError = Self.ghMessage(issueOutput, fallback: "Couldn’t load issues")
            }
            gitHubLists = updated
        }
    }

    func pullRequestCommentChatContext(_ comment: GitHubPRComment) -> ChatAttachment {
        .pullRequestComment(comment, pullRequestNumber: gitHub.pullRequest?.number)
    }

    func pullRequestChatContext(_ pr: GitHubPullRequest) -> ChatAttachment {
        .pullRequest(pr)
    }

    func issueChatContext(_ issue: GitHubIssue) -> ChatAttachment {
        .issue(issue)
    }

    func startChatForIssue(_ issue: GitHubIssue) {
        let attachment = issueChatContext(issue)
        newChat(prompt: "Help me work on issue #\(issue.number): \(issue.title)", attachments: [attachment])
    }

    /// Repo-relative path for a file URL inside the main Git repository, or nil.
    func repoRelativePath(for url: URL) -> String? {
        guard let git else { return nil }
        let rootPath = git.root.resolvingSymlinksInPath().standardizedFileURL.path
        let filePath = url.resolvingSymlinksInPath().standardizedFileURL.path
        guard filePath.hasPrefix(rootPath + "/") else { return nil }
        return String(filePath.dropFirst(rootPath.count + 1))
    }

    /// Review threads on the current branch's PR that reference `url`.
    func reviewThreads(for url: URL) -> [GitHubReviewThread] {
        guard !gitHub.reviewThreads.isEmpty, let relative = repoRelativePath(for: url) else { return [] }
        return gitHub.reviewThreads.filter { $0.path == relative }
    }

    /// Opens the file referenced by a PR review thread and jumps to its line (or selects its line range).
    func openReviewThread(_ thread: GitHubReviewThread) {
        guard let git else { return }
        let fileURL = git.root.appending(path: thread.path)
        let canonical = FileNode.canonical(fileURL)
        guard FileManager.default.fileExists(atPath: canonical.path) else {
            NSSound.beep()
            return
        }
        focusedReviewThreadID = thread.id
        reviewCommentsRequest = thread.id
        if thread.isResolved { showResolvedReviewComments = true }
        let targetLine = thread.isAnchoredToCurrentFile ? thread.targetLine ?? 1 : 1
        openProblemLocation(canonical, line: targetLine, column: 1)
    }

    /// Builds a `ChatAttachment` for a PR review thread, including the referenced source lines
    /// only when the local file matches the pushed PR revision (no unsaved, uncommitted, or unpushed edits).
    func reviewCommentChatContext(_ thread: GitHubReviewThread) -> ChatAttachment {
        var snippet: String?
        if let git, thread.isAnchoredToCurrentFile, let range = thread.lineRange,
           !git.status.upstream.isEmpty, git.status.ahead == 0, git.status.behind == 0 {
            let fileURL = FileNode.canonical(git.root.appending(path: thread.path))
            let buffer = loadedBuffer(for: fileURL)
            if buffer?.isDirty != true, git.change(for: fileURL) == nil {
                let text: String? = if let buffer {
                    buffer.storage.string
                } else if case .text(let file) = DiskSync.read(fileURL) {
                    file.text
                } else {
                    nil
                }
                if let text {
                    let allLines = text.components(separatedBy: .newlines)
                    if range.lowerBound <= allLines.count {
                        let start = max(1, range.lowerBound)
                        let end = max(start, min(range.upperBound, allLines.count))
                        snippet = (start...end).map { "\($0): \(allLines[$0 - 1])" }.joined(separator: "\n")
                    }
                }
            }
        }
        return .reviewComment(thread, pullRequestNumber: gitHub.pullRequest?.number, codeSnippet: snippet)
    }

    // MARK: PR Checks

    /// Shows a failed Actions check's log in the checks popover; other checks open on GitHub.
    func showCheck(_ check: GitHubCheck) {
        guard check.hasLog, let job = check.actionsJob else {
            openOnGitHub(check.url)
            return
        }
        shownCheckID = check.id
        if case .loaded = checkLogs[job.jobID] { return }
        if checkLogs[job.jobID] == .loading { return }
        loadCheckLog(job)
    }

    /// Fetches the job's failed-step log with `gh run view --job <id> --log-failed`.
    func loadCheckLog(_ job: GitHubCheck.ActionsJob) {
        checkLogs[job.jobID] = .loading
        Task {
            let output = await runGH(GitHubCheck.logArguments(job), timeout: 60)
            if output.outcome.isSuccess {
                var text = GitHubCheckLog.clean(output.stdoutText)
                if text.count > Self.checkLogLimit {
                    text = "… (earlier lines omitted; Open on GitHub for the full log)\n" + String(text.suffix(Self.checkLogLimit))
                }
                checkLogs[job.jobID] = text.isEmpty ? .failed("GitHub has no failed-step log for this job.") : .loaded(text)
            } else {
                checkLogs[job.jobID] = .failed(Self.ghMessage(output, fallback: "Couldn’t read the check’s log"))
            }
        }
    }

    /// The most log text kept for display: the end, where the errors usually are.
    static let checkLogLimit = 200_000

    /// The failing check and its loaded log, for a chat.
    func failingCheckChatContext(_ check: GitHubCheck) -> ChatAttachment? {
        guard let job = check.actionsJob, case .loaded(let log) = checkLogs[job.jobID] else { return nil }
        return .failingCheck(check, log: log, pullRequestNumber: gitHub.pullRequest?.number)
    }

    /// Starts a new chat with the failing check's log attached and a prompt to fix it, ready to send.
    func fixFailingCheck(_ check: GitHubCheck) {
        guard let attachment = failingCheckChatContext(check) else { return }
        showsPullRequestChecks = false
        newChat(prompt: "Fix the failing check “\(check.name)”. Its failed-step log is attached.", attachments: [attachment])
    }

    // MARK: Create Pull Request

    var currentPullRequestDraft: Binding<GitHubPullRequestDraft> {
        let branch = gitHub.branch
        return Binding(get: { [weak self] in self?.pullRequestDrafts[branch] ?? GitHubPullRequestDraft() },
                       set: { [weak self] in self?.pullRequestDrafts[branch] = $0 })
    }

    /// Opens the Create Pull Request popover, filling in the base and, when the fields are
    /// empty, a drafted title and summary.
    func beginPullRequest() {
        guard canCreatePullRequest else { return }
        let branch = gitHub.branch
        var draft = pullRequestDrafts[branch] ?? GitHubPullRequestDraft()
        if draft.trimmedBase.isEmpty { draft.base = defaultPullRequestBase ?? "" }
        pullRequestDrafts[branch] = draft
        pullRequestError = nil
        showsCreatePullRequest = true
        if draft.trimmedTitle.isEmpty, draft.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            draftPullRequestText()
        }
    }

    /// Who drafts the title and summary (Settings › Intelligence › Pull Requests).
    var pullRequestDrafter: PullRequestDrafter {
        PullRequestDrafter(rawValue: settings.string(for: .intelligencePullRequestDrafter)) ?? .onDevice
    }

    /// The drafter as the popover names it, with the CLI model when one is set: "Claude Code (sonnet)".
    var pullRequestDrafterLabel: String {
        let drafter = pullRequestDrafter
        guard let key = drafter.chatProvider?.descriptor.modelSettingKey else { return drafter.label }
        let model = settings.string(for: key).trimmingCharacters(in: .whitespacesAndNewlines)
        return model.isEmpty || model == AgentModelOption.defaultValue ? drafter.label : "\(drafter.label) (\(model))"
    }

    /// Whether the Create Pull Request popover offers a draft: a CLI drafter always, the
    /// on-device model only while it's available.
    var canDraftPullRequest: Bool {
        pullRequestDrafter != .onDevice || intelligenceAvailability.isAvailable
    }

    /// Drafts a title and summary from the branch's commits and diff, with the on-device model or
    /// the agent CLI chosen in Settings. Fills only fields the user hasn't changed while it ran.
    func draftPullRequestText() {
        guard let git, let repository = gitHub.repository, !isDraftingPullRequest else { return }
        let drafter = pullRequestDrafter
        let drafterLabel = pullRequestDrafterLabel
        let provider = intelligenceProvider
        guard drafter != .onDevice || provider.availability().isAvailable else { return }
        let branch = gitHub.branch
        let starting = pullRequestDrafts[branch] ?? GitHubPullRequestDraft()
        let base = starting.trimmedBase.isEmpty ? (defaultPullRequestBase ?? "") : starting.trimmedBase
        guard !base.isEmpty else { return }
        isDraftingPullRequest = true
        if drafter != .onDevice { pullRequestError = nil }
        Task {
            defer { isDraftingPullRequest = false }
            // Prefer the remote's base so local commits on base don't count as the branch's.
            let remoteBase = "refs/remotes/\(repository.remote)/\(base)"
            let baseRef = await gitCommand(["rev-parse", "--verify", "-q", remoteBase], at: git.root).outcome.isSuccess
                ? remoteBase : base
            let log = await gitCommand(["log", "-z", "--no-merges", "--format=%s", "-50", baseRef + "..HEAD", "--"], at: git.root)
            let subjects = log.stdoutText.split(separator: "\0").map(String.init).filter { !$0.isEmpty }
            let stat = await gitCommand(["diff", "--numstat", "-z", baseRef + "...HEAD", "--"], at: git.root)
            let files = GitLineStat.parse(numstatZ: stat.stdout)
                .sorted { $0.key < $1.key }
                .map { CommitMessageFileSummary(path: $0.key, status: "M", addedLines: $0.value.added, removedLines: $0.value.removed) }
            guard !subjects.isEmpty || !files.isEmpty else { return }
            let hint = planStore?.document.flatMap { doc in
                chats.sessions.compactMap(\.stepID).last.flatMap { doc.step(id: $0) }.map { "Plan step \($0.id): \($0.title)" }
            }
            let request = PullRequestDraftRequest(branch: branch, base: base, commitSubjects: subjects,
                                                  files: files, contextHint: hint)
            let text: PullRequestDraftText?
            if drafter == .onDevice {
                text = await provider.draftPullRequest(request)
            } else {
                let diff = await gitCommand(["diff", "--no-color", "--no-ext-diff", baseRef + "...HEAD", "--"], at: git.root)
                text = await draftPullRequestWithCLI(drafter, request: request, diff: diff.stdoutText, folder: git.root)
            }
            guard let text else { return }
            var current = pullRequestDrafts[branch] ?? GitHubPullRequestDraft()
            let fillsTitle = current.title == starting.title, fillsBody = current.body == starting.body
            if fillsTitle { current.title = text.title }
            if fillsBody { current.body = text.body }
            if fillsTitle || fillsBody { current.draftedBy = drafterLabel }
            pullRequestDrafts[branch] = current
        }
    }

    /// Runs `claude -p` (no tools), `codex exec` (read-only sandbox) or `agy -p=<prompt>` (plan
    /// mode, sandboxed) once with the branch's commits and diff. On failure, shows the CLI's
    /// message in the popover.
    private func draftPullRequestWithCLI(_ drafter: PullRequestDrafter, request: PullRequestDraftRequest,
                                         diff: String, folder: URL) async -> PullRequestDraftText? {
        guard let chatProvider = drafter.chatProvider else { return nil }
        let model = chatProvider.descriptor.modelSettingKey.map { settings.string(for: $0) }
        let outputFile = FileManager.default.temporaryDirectory
            .appending(path: "pre-pr-draft-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: outputFile) }
        let promptText = PullRequestCLIDraft.prompt(for: request, diff: diff)
        // The window's agent profile picks the account, as in chats.
        let profile = chatProvider.agentProvider.flatMap { agent in agentProfile.map { (agent, $0) } }
        let output = await runProcess(agentExecutable(chatProvider),
                                      arguments: (profile.map { $1.arguments(for: $0) } ?? [])
                                          + PullRequestCLIDraft.arguments(for: drafter, model: model,
                                                                          outputFile: outputFile, prompt: promptText),
                                      workingDirectory: folder,
                                      environmentAdditions: profile.map { $1.environment(for: $0) } ?? [:],
                                      stdin: drafter == .antigravity ? nil : Data(promptText.utf8),
                                      refreshStatus: false, timeout: 180)
        let name = chatProvider.descriptor.displayName
        guard output.outcome.isSuccess else {
            pullRequestError = switch output.outcome {
            case .failedToLaunch: "\(name) isn’t installed. Set its binary in Settings › Agents."
            case .cancelled: "\(name) took too long to draft the title and summary."
            default: [output.stderrText, output.stdoutText]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty }
                .map { "\(name) couldn’t draft the title and summary: \(String($0.prefix(300)))" }
                ?? "\(name) couldn’t draft the title and summary."
            }
            return nil
        }
        let reply = drafter == .codex ? ((try? String(contentsOf: outputFile, encoding: .utf8)) ?? "") : output.stdoutText
        guard let text = PullRequestCLIDraft.parse(reply) else {
            pullRequestError = "\(name) didn’t return a title and summary."
            return nil
        }
        return text
    }

    /// Pushes the branch if GitHub doesn't have all of it yet, then runs `gh pr create`.
    /// The title and body stay in place until gh succeeds.
    func createPullRequest() {
        guard let git, let repository = gitHub.repository, !isCreatingPullRequest else { return }
        let branch = gitHub.branch
        let draft = pullRequestDrafts[branch] ?? GitHubPullRequestDraft()
        if let blocker = draft.blocker(branch: branch) {
            pullRequestError = blocker
            return
        }
        isCreatingPullRequest = true
        pullRequestError = nil
        Task {
            defer { isCreatingPullRequest = false }
            if git.status.upstream.isEmpty || git.status.ahead > 0 {
                guard git.pushArguments != nil else {
                    pullRequestError = "There’s no remote to push “\(branch)” to."
                    return
                }
                guard await runRemote("Pushing…", { try await $0.push(force: false) }) else {
                    pullRequestError = gitActionError ?? "Couldn’t push “\(branch)”."
                    gitActionError = nil
                    return
                }
            }
            let output = await runGH(draft.createArguments(repository: repository, branch: branch),
                                     stdin: Data(draft.body.utf8), timeout: 60)
            guard output.outcome.isSuccess else {
                pullRequestError = Self.ghMessage(output, fallback: "Couldn’t create the pull request")
                return
            }
            pullRequestDrafts[branch] = nil
            showsCreatePullRequest = false
            refreshGitHub(force: true)
        }
    }
}

// MARK: - Views

/// The current branch's pull request (or how to get one) under the branch row in Changes.
struct GitHubPullRequestRow: View {
    @ObservedObject var model: WorkspaceWindowModel
    let repo: GitWorkspace

    var body: some View {
        let state = model.gitHub
        if let repository = state.repository, let access = state.access {
            HStack(spacing: 8) {
                Image(systemName: "arrow.triangle.pull")
                    .foregroundStyle(.paneSecondary)
                    .accessibilityHidden(true)
                content(state, access: access, repository: repository)
                Spacer(minLength: 8)
                if state.isLoading { ProgressView().controlSize(.small) }
                menu(state, repository: repository)
            }
            .font(.callout)
        }
    }

    @ViewBuilder
    private func content(_ state: GitHubState, access: GitHubAccess, repository: GitHubRepository) -> some View {
        switch access {
        case .missing:
            Text("Install the GitHub CLI (gh) to see pull requests.")
                .foregroundStyle(.paneSecondary)
        case .signedOut(let message):
            Text("Run “\(repository.loginCommand)” in a terminal to see pull requests.")
                .foregroundStyle(.paneSecondary)
                .help(message)
        case .signedIn:
            if let pr = state.pullRequest {
                Button { model.openOnGitHub(pr.url) } label: {
                    Text("#\(pr.number) \(pr.title)")
                        .monospacedDigit()
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .buttonStyle(.link)
                .help("Open pull request #\(pr.number) on GitHub")
                PullRequestStateBadge(pr: pr)
                if pr.state == .open, pr.checks.total > 0 {
                    ChecksBadge(model: model, checks: pr.checks)
                }
                if state.hasAnyPRComments {
                    ReviewCommentsBadge(unresolved: state.unresolvedReviewCount,
                                        total: state.reviewThreads.count + state.conversationComments.count) {
                        model.showGitHub(.currentPR)
                    }
                }
                if pr.state != .open, model.canCreatePullRequest { createButton }
            } else if !state.pullRequestLoaded, state.error == nil {
                Text("Looking for a pull request…").foregroundStyle(.paneSecondary)
            } else if let error = state.error {
                Text(error)
                    .foregroundStyle(.paneSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(error)
            } else if model.canCreatePullRequest {
                Text("No pull request").foregroundStyle(.paneSecondary)
                createButton
            } else {
                Text(state.branch == state.defaultBranch ? "Default branch" : "No pull request")
                    .foregroundStyle(.paneSecondary)
            }
        }
    }

    private var createButton: some View {
        Button("Create Pull Request…") { model.beginPullRequest() }
            .buttonStyle(.borderless)
            .disabled(model.isCreatingPullRequest)
            .accessibilityIdentifier("PreCreatePullRequestButton")
            .popover(isPresented: $model.showsCreatePullRequest, arrowEdge: .bottom) {
                CreatePullRequestView(model: model, repo: repo)
            }
    }

    private func menu(_ state: GitHubState, repository: GitHubRepository) -> some View {
        Menu {
            Button("Open GitHub Pane") { model.showGitHub(.currentPR) }
            Divider()
            if let pr = state.pullRequest {
                Button("Open Pull Request on GitHub") { model.openOnGitHub(pr.url) }
                Button("Copy Pull Request URL") { model.copyToPasteboard(pr.url.absoluteString) }
                Divider()
            }
            Button("Open Repository on GitHub") { model.openOnGitHub(repository.webURL) }
            if repo.head != nil, let commitURL = model.gitHubCommitURL(repo.status.oid) {
                Button("Open Last Commit on GitHub") { model.openOnGitHub(commitURL) }
            }
            Divider()
            Button("Refresh") { model.refreshGitHub(force: true) }
                .disabled(state.isLoading)
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("GitHub (\(repository.owner)/\(repository.name) via \(repository.remote))")
        .accessibilityLabel("GitHub actions")
    }
}

struct PullRequestStateBadge: View {
    let pr: GitHubPullRequest

    var body: some View {
        let color: Color = switch pr.state {
        case .open: pr.isDraft ? .secondary : .green
        case .merged: .purple
        case .closed: .red
        }
        Text(pr.stateTitle)
            .font(.caption.weight(.medium))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .overlay(Capsule().strokeBorder(color.opacity(0.6)))
            .fixedSize()
            .accessibilityLabel("State: \(pr.stateTitle)")
    }
}

/// The checks rollup; opens the list of checks in a popover.
struct ChecksBadge: View {
    @ObservedObject var model: WorkspaceWindowModel
    let checks: GitHubChecks

    var body: some View {
        Button {
            model.shownCheckID = nil
            model.showsPullRequestChecks.toggle()
        } label: {
            HStack(spacing: 3) {
                CheckResultIcon(state: checks.state)
                if checks.state == .failing {
                    Text("\(checks.failed)").monospacedDigit()
                }
            }
        }
        .buttonStyle(.borderless)
        .fixedSize()
        .help(checks.summary + " — show checks")
        .accessibilityLabel("Checks: \(checks.summary)")
        .accessibilityIdentifier("PrePullRequestChecksButton")
        .popover(isPresented: $model.showsPullRequestChecks, arrowEdge: .bottom) {
            PullRequestChecksPopover(model: model)
        }
    }
}

struct CheckResultIcon: View {
    let symbol: String
    let color: Color

    init(state: GitHubChecks.State) {
        (symbol, color) = switch state {
        case .failing: ("xmark.circle.fill", .red)
        case .pending: ("clock.fill", .orange)
        case .passing: ("checkmark.circle.fill", .green)
        case .none: ("circle", .secondary)
        }
    }

    init(result: GitHubCheck.Result) {
        (symbol, color) = switch result {
        case .failed: ("xmark.circle.fill", .red)
        case .pending: ("clock.fill", .orange)
        case .passed: ("checkmark.circle.fill", .green)
        case .skipped: ("minus.circle", .secondary)
        }
    }

    var body: some View {
        Image(systemName: symbol).foregroundStyle(color)
    }
}

/// The pull request's checks, failures first; a failed Actions check opens its log in place.
struct PullRequestChecksPopover: View {
    @ObservedObject var model: WorkspaceWindowModel

    var body: some View {
        let checks = model.gitHub.pullRequest?.checks ?? GitHubChecks()
        if let id = model.shownCheckID, let check = checks.items.first(where: { $0.id == id }) {
            CheckLogView(model: model, check: check)
        } else {
            list(checks)
        }
    }

    private func list(_ checks: GitHubChecks) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(checks.items) { check in
                    CheckRow(model: model, check: check)
                }
            }
            .padding(.horizontal, 8)
        }
        .contentMargins(.top, 6, for: .scrollContent)
        // Without a footer, the popover's 1 pt border eats into the bottom margin; 7.5 pt matches the top gap.
        .contentMargins(.bottom, 7.5, for: .scrollContent)
        .scrollEdgeEffectStyle(.soft, for: .vertical)
        .safeAreaBar(edge: .top, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("Checks").font(.headline)
                Spacer()
                Text(checks.summary)
                    .font(.caption)
                    .foregroundStyle(.paneSecondary)
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 8)
        }
        .frame(width: 380)
        .frame(maxHeight: 440)
    }
}

struct CheckRow: View {
    @ObservedObject var model: WorkspaceWindowModel
    let check: GitHubCheck
    @StateObject private var hover = HoverState()

    var body: some View {
        let action: String? = check.hasLog ? "Show Log" : check.url == nil ? nil : "Open on GitHub"
        HStack(spacing: 8) {
            CheckResultIcon(result: check.result)
                .font(.system(size: 12))
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(check.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let workflow = check.workflowName {
                    Text(workflow)
                        .font(.caption)
                        .foregroundStyle(.paneSecondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Text(check.resultTitle)
                .font(.caption)
                .foregroundStyle(check.result == .failed ? Color.red : Color.paneSecondary)
            if action != nil {
                Image(systemName: check.hasLog ? "chevron.right" : "arrow.up.forward.square")
                    .font(.caption)
                    .foregroundStyle(.paneSecondary)
                    .frame(width: 14)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 6)
                .fill(hover.isHovering && action != nil ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.clear))
        }
        .contentShape(RoundedRectangle(cornerRadius: 6))
        .onTapGesture { if action != nil { model.showCheck(check) } }
        .onHover { hover.isHovering = $0 }
        .help(action.map { "\($0): \(check.name)" } ?? check.name)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(action != nil ? .isButton : [])
        .accessibilityAction { if action != nil { model.showCheck(check) } }
        .contextMenu {
            if check.hasLog {
                Button("Show Log") { model.showCheck(check) }
            }
            if let url = check.url {
                Button("Open on GitHub") { model.openOnGitHub(url) }
            }
            Button("Copy Name") { model.copyToPasteboard(check.name) }
        }
    }
}

/// A failed Actions check's failed-step log, with the chat handoff.
struct CheckLogView: View {
    @ObservedObject var model: WorkspaceWindowModel
    let check: GitHubCheck

    var body: some View {
        let state = check.actionsJob.flatMap { model.checkLogs[$0.jobID] } ?? .loading
        let isLoaded = if case .loaded = state { true } else { false }
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Button { model.shownCheckID = nil } label: {
                    Label("Checks", systemImage: "chevron.left")
                }
                .buttonStyle(FlatToolbarButtonStyle(flexibleWidth: true))
                .fixedSize()
                .help("Back to all checks")
                CheckResultIcon(result: check.result)
                VStack(alignment: .leading, spacing: 0) {
                    Text(check.name).font(.headline).lineLimit(1).truncationMode(.middle)
                    Text([check.workflowName, check.resultTitle].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(.paneSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if let url = check.url {
                    Button { model.openOnGitHub(url) } label: {
                        Label("Open on GitHub", systemImage: "arrow.up.forward.square").labelStyle(.iconOnly)
                    }
                    .buttonStyle(FlatToolbarButtonStyle())
                    .help("Open the full log on GitHub")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            Divider()
            Group {
                switch state {
                case .loading:
                    ProgressView("Loading failed-step log…")
                        .controlSize(.small)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .failed(let message):
                    VStack(spacing: 10) {
                        Label(message, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.paneSecondary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack {
                            if let job = check.actionsJob {
                                Button("Try Again") { model.loadCheckLog(job) }
                            }
                            if let url = check.url {
                                Button("Open on GitHub") { model.openOnGitHub(url) }
                            }
                        }
                    }
                    .padding(20)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .loaded(let log):
                    PatchText(text: Self.styled(log))
                }
            }
            .frame(height: 380)
            Divider()
            HStack(spacing: 8) {
                Text("Attaches the end of the log to a chat.")
                    .font(.caption)
                    .foregroundStyle(.paneSecondary)
                Spacer(minLength: 8)
                AddToChatAction(window: model, title: "Add to Chat") { model.failingCheckChatContext(check) }
                    .fixedSize()
                    .disabled(!isLoaded)
                Button("Fix Failing Check") { model.fixFailingCheck(check) }
                    .buttonStyle(.borderedProminent)
                    .disabled(!isLoaded)
                    .help("Start a chat with this log attached, ready to send")
                    .accessibilityIdentifier("PreFixFailingCheckButton")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .frame(width: 640)
    }

    /// Step headings bold, error lines red.
    private static func styled(_ log: String) -> AttributedString {
        var result = AttributedString()
        for line in log.split(separator: "\n", omittingEmptySubsequences: false) {
            var part = AttributedString(line + "\n")
            if line.hasPrefix("── ") {
                part.inlinePresentationIntent = .stronglyEmphasized
            } else if line.hasPrefix("##[error]") || line.localizedCaseInsensitiveContains("error:") {
                part.foregroundColor = .red
            }
            result += part
        }
        return result
    }
}

private struct ReviewCommentsBadge: View {
    let unresolved: Int
    let total: Int
    let action: () -> Void

    var body: some View {
        let allResolved = unresolved == 0
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: allResolved ? "checkmark.bubble" : "text.bubble")
                    .foregroundStyle(allResolved ? Color.green : Color.accentColor)
                Text("\(allResolved ? total : unresolved)")
                    .monospacedDigit()
                    .foregroundStyle(allResolved ? Color.paneSecondary : Color.primary)
            }
        }
        .buttonStyle(.borderless)
        .fixedSize()
        .help(allResolved
              ? "\(total) \(total == 1 ? "comment" : "comments") — open in GitHub pane"
              : "\(unresolved) unresolved of \(total) \(total == 1 ? "comment" : "comments") — open in GitHub pane")
        .accessibilityLabel(allResolved
                            ? "\(total) comments, open in GitHub pane"
                            : "\(unresolved) unresolved review comments, open in GitHub pane")
        .accessibilityIdentifier("PreReviewCommentsBadge")
    }
}

struct ReviewTagBadge: View {
    let title: String
    let color: Color

    var body: some View {
        Text(title)
            .font(.caption2.weight(.medium))
            .foregroundStyle(color)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .overlay(Capsule().strokeBorder(color.opacity(0.5)))
            .fixedSize()
    }
}

/// Pane header button showing the current PR's review comment count for a file; opens the comments in a popover.
struct FileReviewCommentsButton: View {
    @MainActor
    final class PopoverState: ObservableObject {
        @Published var isPresented = false
    }

    let entry: SmartEntry
    let url: URL
    @ObservedObject var model: WorkspaceWindowModel
    @StateObject private var popover = PopoverState()

    var body: some View {
        let threads = model.reviewThreads(for: url)
        if !threads.isEmpty {
            let unresolved = threads.count { !$0.isResolved }
            Button {
                popover.isPresented.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: unresolved == 0 ? "checkmark.bubble" : "text.bubble")
                    Text("\(unresolved == 0 ? threads.count : unresolved)")
                        .font(.callout.monospacedDigit())
                }
            }
            .buttonStyle(FlatToolbarButtonStyle(isSelected: popover.isPresented, flexibleWidth: true))
            .fixedSize()
            .help(Self.helpText(unresolved: unresolved, resolved: threads.count - unresolved))
            .accessibilityLabel("PR Review Comments")
            .accessibilityIdentifier("PreFileReviewCommentsButton")
            .popover(isPresented: $popover.isPresented, arrowEdge: .bottom) {
                FileReviewCommentsPopover(threads: threads, model: model, jump: jump)
            }
            .onAppear { takeRequest(threads) }
            .onChange(of: model.reviewCommentsRequest) { takeRequest(threads) }
        }
    }

    private static func helpText(unresolved: Int, resolved: Int) -> String {
        if unresolved == 0 {
            return "\(resolved) resolved PR review \(resolved == 1 ? "comment" : "comments")"
        }
        var text = "\(unresolved) PR review \(unresolved == 1 ? "comment" : "comments")"
        if resolved > 0 { text += ", \(resolved) resolved" }
        return text
    }

    /// Opens the popover when a gutter marker or the Changes list asked to show a thread in this file.
    private func takeRequest(_ threads: [GitHubReviewThread]) {
        guard let id = model.reviewCommentsRequest, threads.contains(where: { $0.id == id }) else { return }
        model.reviewCommentsRequest = nil
        DispatchQueue.main.async { popover.isPresented = true }
    }

    private func jump(_ thread: GitHubReviewThread) {
        model.focusedReviewThreadID = thread.id
        if thread.isAnchoredToCurrentFile, let line = thread.targetLine {
            model.existingBuffer(for: entry)?.goToLine(line, column: 1, showFindIndicator: true)
        }
    }
}

/// Laid out like the chat Outline popover: header with a summary, rounded hover rows, and a
/// footer toggle only when resolved comments can be shown or hidden.
private struct FileReviewCommentsPopover: View {
    let threads: [GitHubReviewThread]
    @ObservedObject var model: WorkspaceWindowModel
    let jump: (GitHubReviewThread) -> Void

    private var unresolvedCount: Int { threads.count { !$0.isResolved } }
    private var resolvedCount: Int { threads.count - unresolvedCount }
    private var hasFooter: Bool { resolvedCount > 0 && unresolvedCount > 0 }

    private var visibleThreads: [GitHubReviewThread] {
        if model.showResolvedReviewComments || unresolvedCount == 0 {
            return threads
        }
        return threads.filter { !$0.isResolved || $0.id == model.focusedReviewThreadID }
    }

    var body: some View {
        let visible = visibleThreads
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(visible) { thread in
                        FileReviewThreadRow(thread: thread,
                                            isFocused: thread.id == model.focusedReviewThreadID,
                                            model: model,
                                            jump: { jump(thread) })
                            .id(thread.id)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.bottom, hasFooter ? 6 : 0)
            }
            .contentMargins(.top, 6, for: .scrollContent)
            // Without a footer, the popover's 1 pt border eats into the bottom margin; 7.5 pt shows the
            // same gap as above the first row. With a bottom safeAreaBar, bottom scrollContent margin
            // inflates the bar's height upward, so spacing above the bar lives on the inner VStack instead.
            .contentMargins(.bottom, hasFooter ? 0 : 7.5, for: .scrollContent)
            .scrollEdgeEffectStyle(.soft, for: .vertical)
            .onAppear {
                if let id = model.focusedReviewThreadID { proxy.scrollTo(id, anchor: .center) }
            }
            .onChange(of: model.focusedReviewThreadID) {
                if let id = model.focusedReviewThreadID {
                    withAnimation { proxy.scrollTo(id, anchor: .center) }
                }
            }
        }
        .environment(\.chatSyntax, ChatSyntax(registry: model.registry, settings: model.settings))
        .safeAreaBar(edge: .top, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("Review Comments")
                    .font(.headline)
                Spacer()
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(.paneSecondary)
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 8)
        }
        .safeAreaBar(edge: .bottom, spacing: 0) {
            if hasFooter {
                HStack(spacing: 4) {
                    Spacer()
                    ChatOutlineFooterButton(
                        title: model.showResolvedReviewComments ? "Hide Resolved" : "Show Resolved (\(resolvedCount))",
                        symbol: model.showResolvedReviewComments ? "eye.slash" : "eye",
                        helpText: model.showResolvedReviewComments ? "Hide resolved comments" : "Show resolved comments"
                    ) {
                        model.showResolvedReviewComments.toggle()
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
            }
        }
        .frame(width: 340)
        .frame(maxHeight: 440)
    }

    private var summary: String {
        var parts: [String] = []
        if unresolvedCount > 0 { parts.append("\(unresolvedCount) unresolved") }
        if resolvedCount > 0 { parts.append("\(resolvedCount) resolved") }
        return parts.joined(separator: " · ")
    }
}

/// One review thread in a file's PR review comments popover, styled like a chat Outline row. The current
/// thread shows every reply; others show the first comment and a reply count. Actions appear on hover.
private struct FileReviewThreadRow: View {
    let thread: GitHubReviewThread
    let isFocused: Bool
    @ObservedObject var model: WorkspaceWindowModel
    let jump: () -> Void
    @StateObject private var hover = HoverState()

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: thread.isResolved ? "checkmark.bubble" : "text.bubble")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(thread.isResolved ? Color.green : Color.accentColor)
                .frame(width: 18, height: 18, alignment: .center)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if let lineLabel = thread.lineLabel {
                        Text(lineLabel)
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(isFocused ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.paneSecondary))
                    }
                    if let root = thread.rootComment {
                        ReviewCommentByline(comment: root)
                    }
                    if thread.isFromBot {
                        ReviewTagBadge(title: "Bot", color: .purple)
                    }
                    if thread.isResolved {
                        ReviewTagBadge(title: "Resolved", color: .green)
                    }
                    if thread.isOutdated {
                        ReviewTagBadge(title: "Outdated", color: .orange)
                    }
                    Spacer(minLength: 0)
                    actions
                }

                if let root = thread.rootComment {
                    commentBody(root, lineLimit: isFocused ? nil : 3)
                }

                if isFocused {
                    ForEach(thread.comments.dropFirst()) { reply in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                ReviewCommentByline(comment: reply)
                                if reply.isBot {
                                    ReviewTagBadge(title: "Bot", color: .purple)
                                }
                            }
                            commentBody(reply, lineLimit: nil)
                        }
                        .padding(.leading, 8)
                        .overlay(alignment: .leading) {
                            Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 2)
                        }
                        .padding(.top, 3)
                    }
                } else if thread.comments.count > 1 {
                    let replies = thread.comments.count - 1
                    Text("\(replies) \(replies == 1 ? "reply" : "replies")")
                        .font(.caption)
                        .foregroundStyle(.paneSecondary)
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 6)
                .fill(hover.isHovering ? AnyShapeStyle(.fill.tertiary)
                      : isFocused ? AnyShapeStyle(.fill.quaternary)
                      : AnyShapeStyle(.clear))
        }
        .contentShape(RoundedRectangle(cornerRadius: 6))
        .onTapGesture(perform: jump)
        .onHover { hover.isHovering = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isButton)
        .help(thread.isAnchoredToCurrentFile ? "Go to \(thread.lineLabel ?? "file")" : "Comment on the pull request’s version of this file")
        .contextMenu {
            if thread.isAnchoredToCurrentFile, let lineLabel = thread.lineLabel {
                Button("Go to \(lineLabel)", action: jump)
            }
            AddToChatAction(window: model, title: "Add to Chat") {
                model.reviewCommentChatContext(thread)
            }
            if let url = thread.url {
                Divider()
                Button("Open on GitHub") { model.openOnGitHub(url) }
            }
            if let body = thread.rootComment?.body {
                Button("Copy Comment") { model.copyToPasteboard(body) }
            }
        }
    }

    /// Add to Chat and Open on GitHub, shown while the row is hovered or current. They keep their space
    /// otherwise so the row doesn't reflow, and use the header buttons' flat style for a full-size target.
    private var actions: some View {
        HStack(spacing: 0) {
            AddToChatAction(window: model, title: "Add to Chat", systemImage: "plus.bubble") {
                model.reviewCommentChatContext(thread)
            }
            .help("Attach this review comment to a chat")
            .accessibilityIdentifier("PreAttachReviewCommentButton-\(thread.id)")

            if let url = thread.url {
                Button { model.openOnGitHub(url) } label: {
                    Label("Open on GitHub", systemImage: "arrow.up.forward.square").labelStyle(.iconOnly)
                }
                .help("Open comment on GitHub")
            }
        }
        .buttonStyle(FlatToolbarButtonStyle(isCompact: true))
        .font(.system(size: 12))
        // Let the 22 pt targets overhang the byline instead of making the top line taller.
        .padding(.vertical, -3)
        .opacity(hover.isHovering || isFocused ? 1 : 0)
        .allowsHitTesting(hover.isHovering || isFocused)
    }

    @ViewBuilder
    private func commentBody(_ comment: GitHubReviewComment, lineLimit: Int?) -> some View {
        if let lineLimit {
            Text(GitHubMarkdown.inlinePreview(comment.body))
                .font(.callout)
                .foregroundStyle(thread.isResolved ? .paneSecondary : .primary)
                .lineLimit(lineLimit)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            GitHubMarkdownView(markdown: comment.body, isMuted: thread.isResolved)
        }
    }
}

/// Author name and relative time for a review comment.
struct ReviewCommentByline: View {
    let comment: GitHubReviewComment

    var body: some View {
        HStack(spacing: 4) {
            Text(comment.author)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
            if let date = try? Date(comment.createdAt, strategy: .iso8601) {
                Text(date, format: .relative(presentation: .named))
                    .font(.caption)
                    .foregroundStyle(.paneSecondary)
                    .lineLimit(1)
                    .help(date.formatted(date: .abbreviated, time: .shortened))
            }
        }
    }
}

/// Title, summary, base and Draft for a new pull request from the current branch.
struct CreatePullRequestView: View {
    @ObservedObject var model: WorkspaceWindowModel
    let repo: GitWorkspace
    @FocusState private var focus: Field?

    private enum Field { case title, body, base }

    var body: some View {
        let binding = model.currentPullRequestDraft
        let draft = binding.wrappedValue
        let branch = model.gitHub.branch
        let blocker = draft.blocker(branch: branch)
        let pushes = repo.status.upstream.isEmpty || repo.status.ahead > 0
        let base = draft.trimmedBase.isEmpty ? (model.defaultPullRequestBase ?? "the default branch") : draft.trimmedBase
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("Create Pull Request").font(.headline)
                Spacer(minLength: 8)
                if let source = model.isDraftingPullRequest ? "Drafting with \(model.pullRequestDrafterLabel)…"
                    : draft.draftedBy.map({ "Drafted by \($0)" }) {
                    Text(source)
                        .font(.caption)
                        .foregroundStyle(.paneSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(source)
                }
                if model.canDraftPullRequest {
                    Button { model.draftPullRequestText() } label: {
                        if model.isDraftingPullRequest {
                            ProgressView().controlSize(.small).scaleEffect(0.7).frame(width: 16, height: 16)
                        } else {
                            Image(systemName: "sparkles")
                        }
                    }
                    .buttonStyle(.borderless)
                    .disabled(model.isDraftingPullRequest)
                    .help(model.isDraftingPullRequest ? "Drafting title and summary…"
                          : model.pullRequestDrafter == .onDevice
                              ? "Replace the title and summary with an on-device draft"
                              : "Replace the title and summary with a draft from \(model.pullRequestDrafter.label)")
                    .accessibilityLabel("Draft title and summary")
                }
            }
            TextField("Title", text: binding.title, prompt: Text(model.isDraftingPullRequest ? "Drafting…" : "Title"))
                .textFieldStyle(.roundedBorder)
                .focused($focus, equals: .title)
                .accessibilityLabel("Pull request title")
            ZStack(alignment: .topLeading) {
                TextEditor(text: binding.body)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .focused($focus, equals: .body)
                    .onKeyPress(keys: [.tab]) { press in
                        guard press.modifiers.isDisjoint(with: [.command, .control, .option]) else { return .ignored }
                        focus = press.modifiers.contains(.shift) ? .title : .base
                        return .handled
                    }
                    .accessibilityLabel("Pull request summary")
                if draft.body.isEmpty {
                    Text("Summary (Markdown)")
                        .foregroundStyle(Color(nsColor: .placeholderTextColor))
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .frame(minHeight: 110, maxHeight: 220)
            .padding(4)
            .paneInputSurface(isFocused: focus == .body, cornerRadius: 6)
            HStack(spacing: 8) {
                Text("\(branch) →").foregroundStyle(.paneSecondary).lineLimit(1).truncationMode(.middle)
                TextField("Base", text: binding.base, prompt: Text(model.defaultPullRequestBase ?? "Default branch"))
                    .textFieldStyle(.roundedBorder)
                    .focused($focus, equals: .base)
                    .accessibilityLabel("Base branch")
                Toggle("Draft", isOn: binding.isDraft)
                    .toggleStyle(.checkbox)
                    .help("Open as a draft pull request that can’t be merged yet")
            }
            if let error = model.pullRequestError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
                    .font(.callout)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Text(model.isCreatingPullRequest ? (model.remoteAction ?? "Creating…")
                     : pushes ? "Pushes “\(branch)” first, then opens it against \(base)."
                     : "Opens “\(branch)” against \(base).")
                    .font(.caption)
                    .foregroundStyle(.paneSecondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("Cancel") { model.showsCreatePullRequest = false }
                    .keyboardShortcut(.cancelAction)
                Button(draft.isDraft ? "Create Draft" : "Create") { model.createPullRequest() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(blocker != nil || model.isCreatingPullRequest || model.remoteAction != nil)
                    .help(blocker ?? "Create the pull request on GitHub (⌘Return)")
            }
        }
        .padding(14)
        .frame(width: 460)
        .onAppear { focus = .title }
    }
}
