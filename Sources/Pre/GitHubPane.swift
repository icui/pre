import AppKit
import EditorCore
import PreWorkspaceUI
import SwiftUI

enum GitHubPaneSegment: String, CaseIterable, Identifiable {
    case currentPR
    case pullRequests
    case issues

    var id: Self { self }

    var title: String {
        switch self {
        case .currentPR: "Current PR"
        case .pullRequests: "Pull Requests"
        case .issues: "Issues"
        }
    }

    var filterPlaceholder: String {
        switch self {
        case .currentPR: "Filter comments…"
        case .pullRequests: "Filter pull requests…"
        case .issues: "Filter issues…"
        }
    }
}

@MainActor
final class GitHubPaneState: ObservableObject {
    @Published var segment: GitHubPaneSegment = .currentPR
    @Published var query = ""

    func reset() {
        query = ""
        segment = .currentPR
    }
}

/// On-demand GitHub pane: current branch's PR & all comments, repository PR list, and Issue list.
struct GitHubPaneView: View {
    @ObservedObject var model: WorkspaceWindowModel
    @ObservedObject var state: GitHubPaneState

    var body: some View {
        let gh = model.gitHub
        VStack(spacing: 0) {
            header(gh)
            Divider()
            content(gh)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear {
            model.refreshGitHub()
            model.refreshGitHubLists()
        }
        .onChange(of: model.gitHub.access) {
            if case .signedIn = model.gitHub.access {
                model.refreshGitHubLists()
            }
        }
        .onChange(of: model.gitHub.repository) { model.refreshGitHubLists() }
        .onExitCommand { model.escape() }
        .environment(\.chatSyntax, ChatSyntax(registry: model.registry, settings: model.settings))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("PreGitHubPaneView")
    }

    /// The pull request and issue lists, when they belong to the current repository.
    private var lists: GitHubListsState {
        model.gitHubLists.repository == model.gitHub.repository ? model.gitHubLists : GitHubListsState()
    }

    private func header(_ gh: GitHubState) -> some View {
        let lists = self.lists
        return         HStack(spacing: 10) {
            CardHeaderCapsule(accessibilityLabel: "GitHub") {
                ForEach(GitHubPaneSegment.allCases) { segment in
                    ToolbarTextSegment(
                        title: segmentTitle(segment, gh: gh),
                        isSelected: state.segment == segment,
                        helpText: segment.title
                    ) {
                        state.segment = segment
                    }
                }
            }

            PaneSearchField(placeholder: state.segment.filterPlaceholder, text: $state.query,
                            accessibilityID: "PreGitHubFilter")

            if gh.isLoading || lists.isLoading {
                ProgressView().controlSize(.small)
            }

            Button {
                model.refreshGitHub(force: true)
                model.refreshGitHubLists(force: true)
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise").labelStyle(.iconOnly)
            }
            .buttonStyle(FlatToolbarButtonStyle())
            .disabled(gh.isLoading || lists.isLoading || gh.repository == nil)
            .help("Refresh GitHub pull requests, issues, and comments")
            .accessibilityIdentifier("PreGitHubRefreshButton")

            if let repo = gh.repository {
                Button { model.openOnGitHub(repo.webURL) } label: {
                    Label("Open Repository on GitHub", systemImage: "arrow.up.forward.square").labelStyle(.iconOnly)
                }
                .buttonStyle(FlatToolbarButtonStyle())
                .help("Open \(repo.owner)/\(repo.name) on GitHub")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func segmentTitle(_ segment: GitHubPaneSegment, gh: GitHubState) -> String {
        let lists = self.lists
        switch segment {
        case .currentPR:
            return gh.pullRequest.map { "PR #\($0.number)" } ?? "Current PR"
        case .pullRequests:
            return lists.pullRequestsLoaded ? "PRs (\(lists.pullRequests.count))" : "PRs"
        case .issues:
            return lists.issuesLoaded ? "Issues (\(lists.issues.count))" : "Issues"
        }
    }

    @ViewBuilder
    private func content(_ gh: GitHubState) -> some View {
        if gh.repository == nil {
            ContentUnavailableView(
                "No GitHub Remote",
                systemImage: SmartEntry.Kind.github.symbolName,
                description: Text("This repository doesn’t have a GitHub remote configured.")
            )
        } else if case .missing = gh.access {
            ContentUnavailableView(
                "GitHub CLI Not Installed",
                systemImage: SmartEntry.Kind.github.symbolName,
                description: Text("Install the GitHub CLI (gh) and run “\(gh.repository?.loginCommand ?? "gh auth login")” in a terminal to see pull requests, issues, and review comments.")
            )
        } else if case .signedOut(let message) = gh.access {
            ContentUnavailableView(
                "Sign In to GitHub",
                systemImage: SmartEntry.Kind.github.symbolName,
                description: Text("Run “\(gh.repository?.loginCommand ?? "gh auth login")” in a terminal to connect Pre to GitHub.\n\(message)")
            )
        } else {
            switch state.segment {
            case .currentPR:
                currentPRContent(gh)
            case .pullRequests:
                pullRequestsContent(gh)
            case .issues:
                issuesContent(gh)
            }
        }
    }

    // MARK: - Current PR

    @ViewBuilder
    private func currentPRContent(_ gh: GitHubState) -> some View {
        if let pr = gh.pullRequest {
            let filter = state.query.trimmingCharacters(in: .whitespacesAndNewlines)
            let filteredConversation = gh.conversationComments.filter { matches($0, query: filter) }
            let allThreads = model.showResolvedReviewComments
                ? gh.reviewThreads
                : gh.reviewThreads.filter { !$0.isResolved }
            let filteredThreads = allThreads.filter { matches($0, query: filter) }
            let unresolvedCount = gh.unresolvedReviewCount
            let resolvedCount = gh.resolvedReviewCount

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    currentPRHeaderCard(pr, gh: gh)

                    if let error = gh.reviewCommentsError {
                        Label(gh.reviewThreads.isEmpty && gh.conversationComments.isEmpty
                              ? error
                              : "Couldn’t refresh comments: \(error)",
                              systemImage: "exclamationmark.triangle")
                            .font(.callout)
                            .foregroundStyle(.paneSecondary)
                            .textSelection(.enabled)
                    }

                    if !gh.hasAnyPRComments, gh.reviewCommentsError == nil {
                        Text("No comments on this pull request yet.")
                            .font(.callout)
                            .foregroundStyle(.paneSecondary)
                            .padding(.horizontal, 4)
                    } else if !filter.isEmpty, filteredConversation.isEmpty, filteredThreads.isEmpty {
                        ContentUnavailableView.search(text: filter)
                            .padding(.top, 20)
                    } else {
                        if !filteredConversation.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                sectionHeader("Conversation & Reviews", count: filteredConversation.count)
                                ForEach(filteredConversation) { comment in
                                    PRConversationCommentRow(comment: comment, model: model)
                                }
                            }
                        }

                        if !gh.reviewThreads.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 6) {
                                    sectionHeader("Review Threads",
                                                  count: unresolvedCount > 0 ? unresolvedCount : gh.reviewThreads.count)
                                    if unresolvedCount > 0, resolvedCount > 0 {
                                        Text("(\(resolvedCount) resolved)")
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.paneTertiary)
                                    }
                                    Spacer()
                                    if resolvedCount > 0 {
                                        Button(model.showResolvedReviewComments ? "Hide Resolved" : "Show Resolved (\(resolvedCount))") {
                                            model.showResolvedReviewComments.toggle()
                                        }
                                        .buttonStyle(.borderless)
                                        .font(.caption)
                                        .accessibilityIdentifier("PreToggleResolvedCommentsButton")
                                    }
                                }

                                if filteredThreads.isEmpty, filter.isEmpty {
                                    HStack(spacing: 8) {
                                        Text("All \(resolvedCount) review \(resolvedCount == 1 ? "thread is" : "threads are") resolved.")
                                            .foregroundStyle(.paneSecondary)
                                        Button("Show Resolved") { model.showResolvedReviewComments = true }
                                            .buttonStyle(.link)
                                    }
                                    .font(.callout)
                                    .padding(.horizontal, 8)
                                } else {
                                    ForEach(filteredThreads) { thread in
                                        GitHubPaneReviewThreadRow(thread: thread, model: model)
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .forwardReadOnlyTyping()
        } else if !gh.pullRequestLoaded, gh.error == nil {
            ProgressView("Looking for a pull request…")
                .controlSize(.small)
        } else if let error = gh.error {
            ContentUnavailableView(
                "Couldn’t Load Pull Request",
                systemImage: "exclamationmark.triangle",
                description: Text(error)
            )
        } else {
            ContentUnavailableView {
                Label("No Pull Request for “\(gh.branch)”", systemImage: "arrow.triangle.pull")
            } description: {
                Text(!model.canCreatePullRequest && gh.branch == gh.defaultBranch
                     ? "You’re on the repository’s default branch."
                     : "Create a pull request from this branch to see its checks and review comments here.")
            } actions: {
                if model.canCreatePullRequest, let repo = model.git {
                    Button("Create Pull Request…") { model.beginPullRequest() }
                        .buttonStyle(.borderedProminent)
                        .popover(isPresented: $model.showsCreatePullRequest, arrowEdge: .bottom) {
                            CreatePullRequestView(model: model, repo: repo)
                        }
                }
            }
        }
    }

    private func currentPRHeaderCard(_ pr: GitHubPullRequest, gh: GitHubState) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Button { model.openOnGitHub(pr.url) } label: {
                    Text("#\(pr.number) \(pr.title)")
                        .font(.headline)
                        .monospacedDigit()
                        .multilineTextAlignment(.leading)
                }
                .buttonStyle(.plain)
                .help("Open pull request #\(pr.number) on GitHub")

                PullRequestStateBadge(pr: pr)
                if pr.state == .open, pr.checks.total > 0 {
                    ChecksBadge(model: model, checks: pr.checks)
                }
                Spacer(minLength: 4)
                AddToChatAction(window: model, title: "Add to Chat", systemImage: "plus.bubble") {
                    model.pullRequestChatContext(pr)
                }
                .buttonStyle(FlatToolbarButtonStyle(isCompact: true))
                .help("Attach this pull request to a chat")
                Button { model.openOnGitHub(pr.url) } label: {
                    Label("Open on GitHub", systemImage: "arrow.up.forward.square").labelStyle(.iconOnly)
                }
                .buttonStyle(FlatToolbarButtonStyle(isCompact: true))
                .help("Open pull request #\(pr.number) on GitHub")
            }

            HStack(spacing: 8) {
                if !pr.headRefName.isEmpty, !pr.baseRefName.isEmpty {
                    Text("\(pr.headRefName) → \(pr.baseRefName)")
                        .font(.caption.monospaced())
                        .foregroundStyle(.paneSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if let author = pr.author {
                    Text("by \(author)")
                        .font(.caption)
                        .foregroundStyle(.paneSecondary)
                }
                if let date = try? Date(pr.updatedAt, strategy: .iso8601) {
                    Text("· updated " + date.formatted(.relative(presentation: .named)))
                        .font(.caption)
                        .foregroundStyle(.paneTertiary)
                }
            }

            if !pr.body.isEmpty {
                GitHubMarkdownView(markdown: pr.body, isMuted: true, allowTextSelection: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 8)
                .fill(.fill.quaternary)
        }
    }

    // MARK: - Pull Requests List

    @ViewBuilder
    private func pullRequestsContent(_ gh: GitHubState) -> some View {
        let lists = self.lists
        let filter = state.query.trimmingCharacters(in: .whitespacesAndNewlines)
        let rows = lists.pullRequests.filter { matches($0, query: filter) }
        let partitioned = GitHubBranchRelevance.partitionPullRequests(rows, context: model.gitHubBranchContext)

        if !lists.pullRequestsLoaded, lists.isLoading {
            ProgressView("Loading pull requests…")
                .controlSize(.small)
        } else if let error = lists.pullRequestsError, lists.pullRequests.isEmpty {
            ContentUnavailableView(
                "Couldn’t Load Pull Requests",
                systemImage: "exclamationmark.triangle",
                description: Text(error)
            )
        } else if rows.isEmpty {
            if !filter.isEmpty {
                ContentUnavailableView.search(text: filter)
            } else {
                ContentUnavailableView(
                    "No Open Pull Requests",
                    systemImage: "arrow.triangle.pull",
                    description: Text("Open pull requests in this repository appear here.")
                )
            }
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if let error = lists.pullRequestsError {
                        Label("Couldn’t refresh: \(error)", systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.paneSecondary)
                            .padding(.horizontal, 8)
                            .padding(.bottom, 4)
                    }
                    if !partitioned.related.isEmpty {
                        sectionHeader("Related to This Branch", count: partitioned.related.count)
                            .padding(.top, 2)
                            .padding(.bottom, 4)
                            .accessibilityIdentifier("PreGitHubRelatedPRsHeader")
                        ForEach(partitioned.related) { pr in
                            PullRequestListRow(
                                pr: pr,
                                isCurrentBranch: pr.number == gh.pullRequest?.number,
                                model: model
                            )
                        }
                        if !partitioned.others.isEmpty {
                            sectionHeader("Other Pull Requests", count: partitioned.others.count)
                                .padding(.top, 10)
                                .padding(.bottom, 4)
                        }
                    }
                    ForEach(partitioned.others) { pr in
                        PullRequestListRow(
                            pr: pr,
                            isCurrentBranch: pr.number == gh.pullRequest?.number,
                            model: model
                        )
                    }
                }
                .padding(8)
            }
            .forwardReadOnlyTyping()
        }
    }

    // MARK: - Issues List

    @ViewBuilder
    private func issuesContent(_ gh: GitHubState) -> some View {
        let lists = self.lists
        let filter = state.query.trimmingCharacters(in: .whitespacesAndNewlines)
        let rows = lists.issues.filter { matches($0, query: filter) }
        let partitioned = GitHubBranchRelevance.partitionIssues(rows, context: model.gitHubBranchContext)

        if !lists.issuesLoaded, lists.isLoading {
            ProgressView("Loading issues…")
                .controlSize(.small)
        } else if let error = lists.issuesError, lists.issues.isEmpty {
            ContentUnavailableView(
                "Couldn’t Load Issues",
                systemImage: "exclamationmark.triangle",
                description: Text(error)
            )
        } else if rows.isEmpty {
            if !filter.isEmpty {
                ContentUnavailableView.search(text: filter)
            } else {
                ContentUnavailableView(
                    "No Open Issues",
                    systemImage: "exclamationmark.circle",
                    description: Text("Open issues in this repository appear here.")
                )
            }
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if let error = lists.issuesError {
                        Label("Couldn’t refresh: \(error)", systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.paneSecondary)
                            .padding(.horizontal, 8)
                            .padding(.bottom, 4)
                    }
                    if !partitioned.related.isEmpty {
                        sectionHeader("Related to This Branch", count: partitioned.related.count)
                            .padding(.top, 2)
                            .padding(.bottom, 4)
                            .accessibilityIdentifier("PreGitHubRelatedIssuesHeader")
                        ForEach(partitioned.related) { issue in
                            IssueListRow(issue: issue, model: model)
                        }
                        if !partitioned.others.isEmpty {
                            sectionHeader("Other Issues", count: partitioned.others.count)
                                .padding(.top, 10)
                                .padding(.bottom, 4)
                        }
                    }
                    ForEach(partitioned.others) { issue in
                        IssueListRow(issue: issue, model: model)
                    }
                }
                .padding(8)
            }
            .forwardReadOnlyTyping()
        }
    }

    // MARK: - Helpers

    private func sectionHeader(_ title: String, count: Int) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.paneSecondary)
                .textCase(.uppercase)
            Text("\(count)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.paneTertiary)
        }
        .padding(.horizontal, 4)
    }

    private func matches(_ comment: GitHubPRComment, query: String) -> Bool {
        guard !query.isEmpty else { return true }
        return comment.author.localizedCaseInsensitiveContains(query)
            || comment.body.localizedCaseInsensitiveContains(query)
            || (comment.reviewStateTitle?.localizedCaseInsensitiveContains(query) ?? false)
    }

    private func matches(_ thread: GitHubReviewThread, query: String) -> Bool {
        guard !query.isEmpty else { return true }
        if thread.path.localizedCaseInsensitiveContains(query) { return true }
        return thread.comments.contains {
            $0.author.localizedCaseInsensitiveContains(query) || $0.body.localizedCaseInsensitiveContains(query)
        }
    }

    private func matches(_ pr: GitHubPullRequest, query: String) -> Bool {
        guard !query.isEmpty else { return true }
        return "#\(pr.number)".localizedCaseInsensitiveContains(query)
            || pr.title.localizedCaseInsensitiveContains(query)
            || pr.headRefName.localizedCaseInsensitiveContains(query)
            || (pr.author?.localizedCaseInsensitiveContains(query) ?? false)
    }

    private func matches(_ issue: GitHubIssue, query: String) -> Bool {
        guard !query.isEmpty else { return true }
        return "#\(issue.number)".localizedCaseInsensitiveContains(query)
            || issue.title.localizedCaseInsensitiveContains(query)
            || issue.author.localizedCaseInsensitiveContains(query)
            || issue.labels.contains { $0.name.localizedCaseInsensitiveContains(query) }
    }
}

// MARK: - Rows

private struct PRConversationCommentRow: View {
    let comment: GitHubPRComment
    @ObservedObject var model: WorkspaceWindowModel
    @StateObject private var hover = HoverState()

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: iconName)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(iconColor)
                .frame(width: 18, height: 18, alignment: .center)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(comment.author)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    if comment.isBot {
                        ReviewTagBadge(title: "Bot", color: .purple)
                    }
                    if let verdict = comment.reviewStateTitle {
                        ReviewTagBadge(title: verdict, color: verdictColor)
                    }
                    if let date = try? Date(comment.createdAt, strategy: .iso8601) {
                        Text(date, format: .relative(presentation: .named))
                            .font(.caption)
                            .foregroundStyle(.paneSecondary)
                            .lineLimit(1)
                            .help(date.formatted(date: .abbreviated, time: .shortened))
                    }
                    Spacer(minLength: 4)
                    HStack(spacing: 0) {
                        AddToChatAction(window: model, title: "Add to Chat", systemImage: "plus.bubble") {
                            model.pullRequestCommentChatContext(comment)
                        }
                        .help("Attach this comment to a chat")
                        if let url = comment.url {
                            Button { model.openOnGitHub(url) } label: {
                                Label("Open on GitHub", systemImage: "arrow.up.forward.square").labelStyle(.iconOnly)
                            }
                            .help("Open comment on GitHub")
                        }
                    }
                    .buttonStyle(FlatToolbarButtonStyle(isCompact: true))
                    .font(.system(size: 12))
                    .padding(.vertical, -3)
                    .opacity(hover.isHovering ? 1 : 0)
                    .allowsHitTesting(hover.isHovering)
                }

                if !comment.body.isEmpty {
                    GitHubMarkdownView(markdown: comment.body, allowTextSelection: true)
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 6)
                .fill(hover.isHovering ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.clear))
        }
        .onHover { hover.isHovering = $0 }
        .contextMenu {
            AddToChatAction(window: model, title: "Add to Chat") {
                model.pullRequestCommentChatContext(comment)
            }
            if let url = comment.url {
                Divider()
                Button("Open on GitHub") { model.openOnGitHub(url) }
            }
            if !comment.body.isEmpty {
                Button("Copy Comment") { model.copyToPasteboard(comment.body) }
            }
        }
    }

    private var iconName: String {
        guard case .review(let state) = comment.kind else { return "bubble.left" }
        switch state.uppercased() {
        case "APPROVED": return "checkmark.circle"
        case "CHANGES_REQUESTED": return "exclamationmark.circle"
        default: return "text.bubble"
        }
    }

    private var iconColor: Color {
        guard case .review(let state) = comment.kind else { return .paneSecondary }
        switch state.uppercased() {
        case "APPROVED": return .green
        case "CHANGES_REQUESTED": return .red
        default: return .accentColor
        }
    }

    private var verdictColor: Color {
        guard case .review(let state) = comment.kind else { return .secondary }
        switch state.uppercased() {
        case "APPROVED": return .green
        case "CHANGES_REQUESTED": return .red
        default: return .secondary
        }
    }
}

private struct GitHubPaneReviewThreadRow: View {
    let thread: GitHubReviewThread
    @ObservedObject var model: WorkspaceWindowModel
    @StateObject private var hover = HoverState()

    var body: some View {
        let root = thread.rootComment
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: thread.isResolved ? "checkmark.bubble" : "text.bubble")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(thread.isResolved ? Color.green : Color.accentColor)
                .frame(width: 18, height: 18, alignment: .center)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(thread.path)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let lineLabel = thread.lineLabel {
                        Text(lineLabel)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.paneSecondary)
                    }
                    if let root {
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
                    Spacer(minLength: 4)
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
                    .padding(.vertical, -3)
                    .opacity(hover.isHovering ? 1 : 0)
                    .allowsHitTesting(hover.isHovering)
                }

                if let body = root?.body, !body.isEmpty {
                    GitHubMarkdownView(markdown: body, isMuted: thread.isResolved)
                }

                ForEach(thread.comments.dropFirst()) { reply in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            ReviewCommentByline(comment: reply)
                            if reply.isBot {
                                ReviewTagBadge(title: "Bot", color: .purple)
                            }
                        }
                        GitHubMarkdownView(markdown: reply.body, isMuted: thread.isResolved)
                    }
                    .padding(.leading, 8)
                    .overlay(alignment: .leading) {
                        Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 2)
                    }
                    .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background {
            RoundedRectangle(cornerRadius: 6)
                .fill(hover.isHovering ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.clear))
        }
        .contentShape(RoundedRectangle(cornerRadius: 6))
        .onTapGesture { model.openReviewThread(thread) }
        .onHover { hover.isHovering = $0 }
        .help("Open \(thread.locationLabel)")
        .contextMenu {
            Button("Open at \(thread.lineLabel ?? "File")") { model.openReviewThread(thread) }
            AddToChatAction(window: model, title: "Add to Chat") {
                model.reviewCommentChatContext(thread)
            }
            if let url = thread.url {
                Divider()
                Button("Open on GitHub") { model.openOnGitHub(url) }
            }
            if let body = root?.body {
                Button("Copy Comment") { model.copyToPasteboard(body) }
            }
        }
    }
}

private struct PullRequestListRow: View {
    let pr: GitHubPullRequest
    let isCurrentBranch: Bool
    @ObservedObject var model: WorkspaceWindowModel
    @StateObject private var hover = HoverState()

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "arrow.triangle.pull")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(pr.isDraft ? Color.paneSecondary : Color.green)
                .frame(width: 18, height: 18, alignment: .center)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text("#\(pr.number)")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.paneSecondary)
                    Text(pr.title)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if pr.isDraft {
                        ReviewTagBadge(title: "Draft", color: .secondary)
                    }
                    if isCurrentBranch {
                        ReviewTagBadge(title: "Current", color: .accentColor)
                    }
                    if pr.checks.total > 0 {
                        CheckResultIcon(state: pr.checks.state)
                            .font(.caption)
                            .help(pr.checks.summary)
                    }
                    Spacer(minLength: 4)
                    HStack(spacing: 0) {
                        AddToChatAction(window: model, title: "Add to Chat", systemImage: "plus.bubble") {
                            model.pullRequestChatContext(pr)
                        }
                        .help("Attach this pull request to a chat")
                        Button { model.openOnGitHub(pr.url) } label: {
                            Label("Open on GitHub", systemImage: "arrow.up.forward.square").labelStyle(.iconOnly)
                        }
                        .help("Open pull request #\(pr.number) on GitHub")
                    }
                    .buttonStyle(FlatToolbarButtonStyle(isCompact: true))
                    .font(.system(size: 12))
                    .padding(.vertical, -3)
                    .opacity(hover.isHovering ? 1 : 0)
                    .allowsHitTesting(hover.isHovering)
                }

                HStack(spacing: 6) {
                    if !pr.headRefName.isEmpty {
                        Text("\(pr.headRefName) → \(pr.baseRefName)")
                            .font(.caption.monospaced())
                            .foregroundStyle(.paneSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    if let author = pr.author {
                        Text("· \(author)")
                            .font(.caption)
                            .foregroundStyle(.paneSecondary)
                            .lineLimit(1)
                    }
                    if let date = try? Date(pr.updatedAt, strategy: .iso8601) {
                        Text("· " + date.formatted(.relative(presentation: .named)))
                            .font(.caption)
                            .foregroundStyle(.paneTertiary)
                            .lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background {
            RoundedRectangle(cornerRadius: 6)
                .fill(hover.isHovering ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.clear))
        }
        .contentShape(RoundedRectangle(cornerRadius: 6))
        .onTapGesture {
            if isCurrentBranch {
                model.gitHubViewState.segment = .currentPR
            } else {
                model.openOnGitHub(pr.url)
            }
        }
        .onHover { hover.isHovering = $0 }
        .help(isCurrentBranch ? "Show comments for pull request #\(pr.number)" : "Open pull request #\(pr.number) on GitHub")
        .contextMenu {
            if isCurrentBranch {
                Button("Show Comments") { model.gitHubViewState.segment = .currentPR }
            }
            Button("Open on GitHub") { model.openOnGitHub(pr.url) }
            if let repo = model.git, !pr.headRefName.isEmpty,
               repo.branches.contains(pr.headRefName), repo.status.branch != pr.headRefName {
                Button("Switch to Branch “\(pr.headRefName)”") { model.switchBranch(pr.headRefName) }
                    .disabled(model.isCommittingRemoteChanges)
            }
            Divider()
            AddToChatAction(window: model, title: "Add to Chat") {
                model.pullRequestChatContext(pr)
            }
            Button("Copy URL") { model.copyToPasteboard(pr.url.absoluteString) }
        }
    }
}

private struct IssueListRow: View {
    let issue: GitHubIssue
    @ObservedObject var model: WorkspaceWindowModel
    @StateObject private var hover = HoverState()

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: issue.state == .open ? "exclamationmark.circle" : "checkmark.circle")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(issue.state == .open ? Color.green : Color.purple)
                .frame(width: 18, height: 18, alignment: .center)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text("#\(issue.number)")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.paneSecondary)
                    Text(issue.title)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    ForEach(issue.labels.prefix(3), id: \.name) { label in
                        ReviewTagBadge(title: label.name, color: Self.labelColor(hex: label.color))
                    }
                    Spacer(minLength: 4)
                    HStack(spacing: 0) {
                        Button { model.startChatForIssue(issue) } label: {
                            Label("Start Chat", systemImage: "bubble.left.and.text.bubble.right").labelStyle(.iconOnly)
                        }
                        .help("Start a chat with issue #\(issue.number) attached")
                        AddToChatAction(window: model, title: "Add to Chat", systemImage: "plus.bubble") {
                            model.issueChatContext(issue)
                        }
                        .help("Attach this issue to a chat")
                        Button { model.openOnGitHub(issue.url) } label: {
                            Label("Open on GitHub", systemImage: "arrow.up.forward.square").labelStyle(.iconOnly)
                        }
                        .help("Open issue #\(issue.number) on GitHub")
                    }
                    .buttonStyle(FlatToolbarButtonStyle(isCompact: true))
                    .font(.system(size: 12))
                    .padding(.vertical, -3)
                    .opacity(hover.isHovering ? 1 : 0)
                    .allowsHitTesting(hover.isHovering)
                }

                HStack(spacing: 6) {
                    Text(issue.author)
                        .font(.caption)
                        .foregroundStyle(.paneSecondary)
                        .lineLimit(1)
                    if issue.commentsCount > 0 {
                        HStack(spacing: 2) {
                            Image(systemName: "bubble.left")
                                .font(.system(size: 10))
                            Text("\(issue.commentsCount)")
                                .monospacedDigit()
                        }
                        .font(.caption)
                        .foregroundStyle(.paneSecondary)
                    }
                    if let date = try? Date(issue.updatedAt, strategy: .iso8601) {
                        Text("· " + date.formatted(.relative(presentation: .named)))
                            .font(.caption)
                            .foregroundStyle(.paneTertiary)
                            .lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background {
            RoundedRectangle(cornerRadius: 6)
                .fill(hover.isHovering ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.clear))
        }
        .contentShape(RoundedRectangle(cornerRadius: 6))
        .onTapGesture { model.openOnGitHub(issue.url) }
        .onHover { hover.isHovering = $0 }
        .help("Open issue #\(issue.number) on GitHub")
        .contextMenu {
            Button("Open on GitHub") { model.openOnGitHub(issue.url) }
            Divider()
            Button("Start Chat for Issue") { model.startChatForIssue(issue) }
            AddToChatAction(window: model, title: "Add to Chat") {
                model.issueChatContext(issue)
            }
            Button("Copy URL") { model.copyToPasteboard(issue.url.absoluteString) }
        }
    }

    private static func labelColor(hex: String) -> Color {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        guard cleaned.count == 6, let value = UInt64(cleaned, radix: 16) else { return .secondary }
        let r = Double((value >> 16) & 0xFF) / 255
        let g = Double((value >> 8) & 0xFF) / 255
        let b = Double(value & 0xFF) / 255
        return Color(red: r, green: g, blue: b)
    }
}

// MARK: - GitHub Markdown Rendering

enum GitHubMarkdown {
    enum Segment: Equatable {
        case block(ChatMarkdownBlock)
        case fencedCode(language: String?, code: String)
    }

    private static let htmlCommentPattern = try! NSRegularExpression(
        pattern: #"<!--.*?-->"#,
        options: [.dotMatchesLineSeparators]
    )

    static func normalize(_ markdown: String) -> String {
        markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    private static func stripHTMLComments(_ text: String) -> String {
        let range = NSRange(text.startIndex..., in: text)
        return htmlCommentPattern.stringByReplacingMatches(in: text, range: range, withTemplate: "")
    }

    static func inlinePreview(_ markdown: String) -> AttributedString {
        let cleaned = stripHTMLComments(normalize(markdown))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (try? AttributedString(
            markdown: cleaned,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace,
                           failurePolicy: .returnPartiallyParsedIfPossible)
        )) ?? AttributedString(cleaned)
    }

    static func parse(_ markdown: String) -> [Segment] {
        let lines = normalize(markdown).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var segments: [Segment] = []
        var proseBuffer: [String] = []
        var fenceChar: Character?
        var fenceCount = 0
        var fenceLanguage: String?
        var fenceLines: [String] = []

        func flushProse() {
            let raw = proseBuffer.joined(separator: "\n")
            proseBuffer.removeAll(keepingCapacity: true)
            let chunk = stripHTMLComments(raw).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !chunk.isEmpty else { return }
            for block in ChatMarkdownBlock.parse(chunk, math: false) {
                segments.append(.block(block))
            }
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let char = fenceChar {
                let closingCount = trimmed.prefix(while: { $0 == char }).count
                if closingCount >= fenceCount && trimmed.dropFirst(closingCount).isEmpty {
                    segments.append(.fencedCode(language: fenceLanguage, code: fenceLines.joined(separator: "\n")))
                    fenceChar = nil
                    fenceCount = 0
                    fenceLanguage = nil
                    fenceLines.removeAll(keepingCapacity: true)
                } else {
                    fenceLines.append(line)
                }
                continue
            }

            let leadingSpaces = line.prefix(while: { $0 == " " }).count
            if leadingSpaces <= 3, let first = trimmed.first, first == "`" || first == "~" {
                let count = trimmed.prefix(while: { $0 == first }).count
                let rest = trimmed.dropFirst(count).trimmingCharacters(in: .whitespaces)
                if count >= 3 && (first == "~" || !rest.contains("`")) {
                    flushProse()
                    fenceChar = first
                    fenceCount = count
                    fenceLanguage = rest.isEmpty ? nil : rest
                    continue
                }
            }

            proseBuffer.append(line)
        }

        if fenceChar != nil {
            segments.append(.fencedCode(language: fenceLanguage, code: fenceLines.joined(separator: "\n")))
        } else {
            flushProse()
        }
        return segments
    }
}

/// Renders GitHub-flavored Markdown (headings, lists, blockquotes, tables, rules, inline styles,
/// and syntax-highlighted fenced code blocks) for PR descriptions and comments.
struct GitHubMarkdownView: View {
    let markdown: String
    var isMuted: Bool = false
    var allowTextSelection: Bool = false

    private var segments: [GitHubMarkdown.Segment] {
        GitHubMarkdown.parse(markdown)
    }

    var body: some View {
        let content = VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                segmentView(segment)
            }
        }
        .font(.callout)
        .foregroundStyle(isMuted ? AnyShapeStyle(.paneSecondary) : AnyShapeStyle(.primary))
        .frame(maxWidth: .infinity, alignment: .leading)

        if allowTextSelection {
            content.textSelection(.enabled)
        } else {
            content
        }
    }

    @ViewBuilder
    private func segmentView(_ segment: GitHubMarkdown.Segment) -> some View {
        switch segment {
        case .block(let block):
            blockView(block)
        case let .fencedCode(language, code):
            GitHubCodeBlock(language: language, code: code)
        }
    }

    @ViewBuilder
    private func blockView(_ block: ChatMarkdownBlock) -> some View {
        switch block {
        case let .heading(text, level):
            Text(text)
                .font(headingFont(level))
                .padding(.top, level <= 2 ? 2 : 0)
                .fixedSize(horizontal: false, vertical: true)
        case let .paragraph(text, quoteDepth):
            quoted(depth: quoteDepth) {
                Text(text)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case let .listItem(text, marker, checked, depth, quoteDepth):
            quoted(depth: quoteDepth) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let checked {
                        if let marker, marker != "•" {
                            Text(marker)
                                .foregroundStyle(.paneSecondary)
                                .monospacedDigit()
                                .frame(minWidth: 18, alignment: .trailing)
                        }
                        Image(systemName: checked ? "checkmark.square.fill" : "square")
                            .foregroundStyle(checked ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.paneSecondary))
                            .frame(minWidth: 14, alignment: .center)
                            .accessibilityLabel(checked ? "Checked" : "Unchecked")
                    } else {
                        Text(marker ?? "")
                            .foregroundStyle(.paneSecondary)
                            .monospacedDigit()
                            .frame(minWidth: marker == "•" ? 10 : 18, alignment: .trailing)
                    }
                    Text(text)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.leading, CGFloat(max(depth - 1, 0)) * 16)
            }
        case let .table(header, rows):
            ScrollView(.horizontal, showsIndicators: true) {
                Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 6) {
                    if !header.isEmpty {
                        GridRow {
                            ForEach(header.indices, id: \.self) { col in
                                Text(header[col]).bold()
                            }
                        }
                        Divider()
                    }
                    ForEach(rows.indices, id: \.self) { row in
                        GridRow {
                            ForEach(rows[row].indices, id: \.self) { col in
                                Text(rows[row][col])
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                .padding(8)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(.separator))
        case let .code(text):
            GitHubCodeBlock(language: nil, code: text)
        case .rule:
            Divider().padding(.vertical, 2)
        }
    }

    private func headingFont(_ level: Int) -> Font {
        switch level {
        case 1: return .title3.weight(.semibold)
        case 2: return .headline
        default: return .callout.weight(.semibold)
        }
    }

    @ViewBuilder
    private func quoted<Content: View>(depth: Int, @ViewBuilder content: () -> Content) -> some View {
        if depth > 0 {
            HStack(alignment: .top, spacing: 8) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(.separator)
                    .frame(width: 3)
                content().foregroundStyle(.paneSecondary)
            }
            .padding(.leading, CGFloat(max(depth - 1, 0)) * 12)
        } else {
            content()
        }
    }
}

private struct GitHubCodeBlock: View {
    let language: String?
    let code: String
    @ObservedObject private var syntax = SyntaxPreferences.shared
    @Environment(\.chatSyntax) private var chatSyntax

    private var styled: AttributedString {
        let name = language?.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
        guard let grammar = chatSyntax.registry.named(name) else { return AttributedString(code) }
        let palette = syntax.palette(forThemeName: chatSyntax.settings.editorSettings(forLanguage: grammar.id).theme)
        let colored = NSMutableAttributedString(string: code)
        grammar.enumerate(code, in: chatSyntax.registry) { kind, range in
            if let color = palette[kind] { colored.addAttribute(.foregroundColor, value: color, range: range) }
        }
        return (try? AttributedString(colored, including: \.appKit)) ?? AttributedString(code)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language ?? "code")
                    .font(.caption)
                    .foregroundStyle(.paneSecondary)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .help("Copy Code")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            Divider()
            ScrollView(.horizontal, showsIndicators: true) {
                Text(styled)
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(8)
            }
        }
        .paneCardSurface(cornerRadius: 6)
    }
}
