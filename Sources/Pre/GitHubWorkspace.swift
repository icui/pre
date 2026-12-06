import AppKit
import EditorCore
import SwiftUI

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
    var isLoading = false
    var key = ""
    var refreshedAt: Date?

    /// Whether a pull request can be created from `branch`.
    var canCreatePullRequest: Bool {
        guard case .signedIn = access, repository != nil, pullRequestLoaded, pullRequest?.state != .open,
              !branch.isEmpty, branch != "(detached)" else { return false }
        return branch != defaultBranch
    }
}

extension WorkspaceWindowModel {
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
            let head = await gitCommand(["symbolic-ref", "--short", "refs/remotes/\(remote)/HEAD"], at: root)
            state.defaultBranch = repository.defaultBranch(symbolicRef: head.stdoutText)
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
            }
        }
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

    // MARK: Create Pull Request

    var currentPullRequestDraft: Binding<GitHubPullRequestDraft> {
        let branch = gitHub.branch
        return Binding(get: { [weak self] in self?.pullRequestDrafts[branch] ?? GitHubPullRequestDraft() },
                       set: { [weak self] in self?.pullRequestDrafts[branch] = $0 })
    }

    /// Opens the Create Pull Request popover, filling in the base and, when the fields are
    /// empty, a drafted title and summary.
    func beginPullRequest() {
        guard gitHub.canCreatePullRequest else { return }
        let branch = gitHub.branch
        var draft = pullRequestDrafts[branch] ?? GitHubPullRequestDraft()
        if draft.trimmedBase.isEmpty { draft.base = gitHub.defaultBranch ?? "" }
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
        let base = starting.trimmedBase.isEmpty ? (gitHub.defaultBranch ?? "") : starting.trimmedBase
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
        let output = await runProcess(agentExecutable(chatProvider),
                                      arguments: PullRequestCLIDraft.arguments(for: drafter, model: model,
                                                                               outputFile: outputFile, prompt: promptText),
                                      workingDirectory: folder,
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
                guard let push = git.pushArguments else {
                    pullRequestError = "There’s no remote to push “\(branch)” to."
                    return
                }
                guard await runRemote("Pushing…", push) else {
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
                content(state, access: access)
                Spacer(minLength: 8)
                if state.isLoading { ProgressView().controlSize(.small) }
                menu(state, repository: repository)
            }
            .font(.callout)
        }
    }

    @ViewBuilder
    private func content(_ state: GitHubState, access: GitHubAccess) -> some View {
        switch access {
        case .missing:
            Text("Install the GitHub CLI (gh) to see pull requests.")
                .foregroundStyle(.paneSecondary)
        case .signedOut(let message):
            Text("Run “gh auth login” in a terminal to see pull requests.")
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
                    ChecksBadge(checks: pr.checks)
                }
                if pr.state != .open, state.canCreatePullRequest { createButton }
            } else if !state.pullRequestLoaded, state.error == nil {
                Text("Looking for a pull request…").foregroundStyle(.paneSecondary)
            } else if let error = state.error {
                Text(error)
                    .foregroundStyle(.paneSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(error)
            } else if state.canCreatePullRequest {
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

private struct PullRequestStateBadge: View {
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

private struct ChecksBadge: View {
    let checks: GitHubChecks

    var body: some View {
        let (symbol, color): (String, Color) = switch checks.state {
        case .failing: ("xmark.circle.fill", .red)
        case .pending: ("clock.fill", .orange)
        case .passing: ("checkmark.circle.fill", .green)
        case .none: ("circle", .secondary)
        }
        HStack(spacing: 3) {
            Image(systemName: symbol).foregroundStyle(color)
            if checks.state == .failing {
                Text("\(checks.failed)").monospacedDigit()
            }
        }
        .fixedSize()
        .help(checks.summary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Checks: \(checks.summary)")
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
        let base = draft.trimmedBase.isEmpty ? (model.gitHub.defaultBranch ?? "the default branch") : draft.trimmedBase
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
                TextField("Base", text: binding.base, prompt: Text(model.gitHub.defaultBranch ?? "Default branch"))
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
