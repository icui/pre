import Foundation
import PreHostClient

public extension ChatAttachment {
    /// A selection in a file, with its 1-based line range in the title.
    static func selection(_ text: String, path: String, firstLine: Int, lastLine: Int) -> ChatAttachment {
        let name = (path as NSString).lastPathComponent
        let range = firstLine == lastLine ? "\(firstLine)" : "\(firstLine)–\(lastLine)"
        return ChatAttachment(kind: .selection, title: "\(name):\(range)", text: bounded(text), path: path)
    }

    static func file(_ text: String, path: String) -> ChatAttachment {
        ChatAttachment(kind: .file, title: (path as NSString).lastPathComponent, text: bounded(text), path: path)
    }

    /// Find in Files results: the search, then each file's matched lines (never whole files).
    /// Stops adding files at `textLimit` and says how many were left out.
    static func findResults(_ query: SearchQuery, results: [SearchFileResult], wasTruncated: Bool = false,
                                   limit: Int = textLimit) -> ChatAttachment {
        let matchCount = results.reduce(0) { $0 + $1.matches.count }
        var options: [String] = []
        if query.isRegex { options.append("regex") }
        if query.isCaseSensitive { options.append("case-sensitive") }
        if query.isWholeWord { options.append("whole word") }
        if !query.includeGlobs.isEmpty { options.append("include " + query.includeGlobs.joined(separator: ", ")) }
        if !query.excludeGlobs.isEmpty { options.append("exclude " + query.excludeGlobs.joined(separator: ", ")) }
        let plus = wasTruncated ? "+" : ""
        var text = "Find in Files for “\(query.pattern)”" + (options.isEmpty ? "" : " (\(options.joined(separator: "; ")))")
            + ": \(matchCount)\(plus) \(matchCount == 1 ? "match" : "matches") in \(results.count) "
            + (results.count == 1 ? "file" : "files") + ".\n"
        var omitted = 0
        for (index, file) in results.enumerated() {
            var block = "\n" + file.relativePath + "\n"
            for match in file.matches {
                block += "  \(match.line): \(match.previewText)\n"
            }
            if file.wasTruncated { block += "  … more matches in this file\n" }
            if text.count + block.count > limit {
                omitted = results.count - index
                break
            }
            text += block
        }
        if omitted > 0 { text += "\n… \(omitted) more \(omitted == 1 ? "file" : "files") not included\n" }
        return ChatAttachment(kind: .findResults, title: "Find “\(query.pattern)”", text: text)
    }

    /// The Problems list: one `path:line:column: severity: message` line each, errors first,
    /// after any task-configuration errors.
    static func problems(_ problems: [TaskProblem], configurationErrors: [String] = [],
                                limit: Int = textLimit) -> ChatAttachment {
        let sorted = problems.enumerated().sorted {
            ($0.element.severity.rank, $0.offset) < ($1.element.severity.rank, $1.offset)
        }.map(\.element)
        let count = sorted.count + configurationErrors.count
        var text = "Problems: \(count) \(count == 1 ? "problem" : "problems").\n"
        var lines = configurationErrors.map { "tasks.json: error: \($0)" }
        lines += sorted.map { problem in
            let column = problem.column.map { ":\($0)" } ?? ""
            return "\(problem.displayPath):\(problem.line)\(column): \(problem.severity.rawValue): \(problem.message)"
                + " [\(problem.taskLabel)]"
        }
        for (index, line) in lines.enumerated() {
            if text.count + line.count + 1 > limit {
                let left = lines.count - index
                text += "… \(left) more not included\n"
                break
            }
            text += line + "\n"
        }
        let title = count == 1 ? "1 Problem" : "\(count) Problems"
        return ChatAttachment(kind: .problems, title: title, text: text)
    }

    /// A run's changed files and diffs, for reviewing changes in another chat.
    /// Lists every changed file first, then includes diffs up to `limit`.
    /// The author's final reply from each of the card's runs comes first, oldest first, so a
    /// reviewer can answer its stated decisions instead of re-raising them.
    static func runChanges(_ review: RunReview, replies: [String] = [],
                                  limit: Int = textLimit) -> ChatAttachment {
        let count = review.changedCount
        let title = "Changed \(count) \(count == 1 ? "file" : "files")"
        var text = ""
        var limit = limit
        let replies = replies.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        if replies.count == 1 {
            text += "The author's final reply (its own account; check it against the diff):\n"
                + bounded(replies[0], limit: 3_000) + "\n\n"
        } else if !replies.isEmpty {
            // The replies share one budget, and what they use past a single reply's extends
            // `limit`, so a stack's diffs get as much room as one run's.
            let replyLimit = min(3_000, 9_000 / replies.count)
            text += "The author's final replies, one per stacked run, oldest first (its own account; later replies may supersede earlier ones; check them against the diff):\n"
            for (index, reply) in replies.enumerated() {
                text += "\n[Reply \(index + 1) of \(replies.count)]\n" + bounded(reply, limit: replyLimit) + "\n"
            }
            text += "\n"
            limit += max(0, text.count - 3_000)
        }
        text += title + ".\n"
        if review.isTruncated {
            text += "The folder has more than 20,000 files; changes past those weren’t checked.\n"
        }
        for change in review.changes {
            var line = "- \(change.kind.code) \(change.path)"
            if change.hasDiff {
                line += " (+\(change.added) -\(change.removed))"
            } else {
                line += " (diff unavailable)"
            }
            if !change.isReported {
                line += " [observed during this run]"
            }
            text += line + "\n"
        }
        let unsent = review.omitted ?? []
        for file in unsent.prefix(50) { text += "- \(file.path) (changed, not included: \(file.reason.label))\n" }
        if unsent.count > 50 { text += "- …and \(unsent.count - 50) more changed files, not included\n" }
        var omitted = 0
        for (index, change) in review.changes.enumerated() where change.hasDiff && !change.hunks.isEmpty {
            var block = "\n--- \(change.path) ---\n"
            for hunk in change.hunks {
                block += hunk.text + "\n"
            }
            if text.count + block.count > limit {
                omitted = review.changes[index...].filter { $0.hasDiff && !$0.hunks.isEmpty }.count
                break
            }
            text += block
        }
        if omitted > 0 {
            text += "\n… diff omitted for \(omitted) \(omitted == 1 ? "file" : "files") (inspect in workspace)\n"
        }
        return ChatAttachment(kind: .changes, title: title, text: text)
    }

    /// An inline code review's output handed back to the origin chat.
    static func agentReview(_ text: String, reviewer: String, limit: Int = textLimit) -> ChatAttachment {
        ChatAttachment(kind: .reviewComment, title: "Review · \(reviewer)", text: bounded(text, limit: limit))
    }

    /// A pull request review comment thread, optionally paired with the referenced source lines.
    static func reviewComment(
        _ thread: GitHubReviewThread,
        pullRequestNumber: Int? = nil,
        codeSnippet: String? = nil,
        limit: Int = textLimit
    ) -> ChatAttachment {
        let rangePart: String = if let range = thread.lineRange {
            range.lowerBound == range.upperBound ? ":\(range.lowerBound)" : ":\(range.lowerBound)–\(range.upperBound)"
        } else {
            ""
        }
        let authorTag = thread.rootComment.map { $0.isBot ? "\($0.author) [bot]" : "@\($0.author)" } ?? "PR Comment"
        let title = "\(thread.fileName)\(rangePart) · \(authorTag)"

        let prPrefix = pullRequestNumber.map { "PR #\($0) review comment" } ?? "PR review comment"
        var flags: [String] = [thread.isResolved ? "resolved" : "unresolved"]
        if thread.isOutdated { flags.append("outdated") }
        if thread.diffSide == .left { flags.append("old side") }
        var text = "\(prPrefix) on \(thread.locationLabel) (\(flags.joined(separator: ", "))).\n"
        if let url = thread.url {
            text += "URL: \(url.absoluteString)\n"
        }
        for comment in thread.comments {
            let role = comment.isBot ? " [bot]" : ""
            text += "\n@\(comment.author)\(role):\n\(comment.body)\n"
        }
        if let snippet = codeSnippet?.trimmingCharacters(in: .newlines), !snippet.isEmpty {
            let label = thread.lineLabel.map { "Referenced code (\($0)):" } ?? "Referenced code:"
            text += "\n\(label)\n\(snippet)\n"
        }
        return ChatAttachment(kind: .reviewComment, title: title, text: bounded(text, limit: limit), path: thread.path)
    }

    /// A top-level PR conversation comment or review summary.
    static func pullRequestComment(
        _ comment: GitHubPRComment,
        pullRequestNumber: Int? = nil,
        limit: Int = textLimit
    ) -> ChatAttachment {
        let authorTag = comment.isBot ? "\(comment.author) [bot]" : "@\(comment.author)"
        let titlePrefix = pullRequestNumber.map { "PR #\($0)" } ?? "PR Comment"
        let title = "\(titlePrefix) · \(authorTag)"
        var text = pullRequestNumber.map { "PR #\($0)" } ?? "PR"
        if let verdict = comment.reviewStateTitle {
            text += " review (\(verdict.lowercased()))"
        } else {
            text += " comment"
        }
        text += " by \(authorTag).\n"
        if let url = comment.url { text += "URL: \(url.absoluteString)\n" }
        if !comment.body.isEmpty { text += "\n\(comment.body)\n" }
        return ChatAttachment(kind: .reviewComment, title: title, text: bounded(text, limit: limit))
    }

    /// A GitHub pull request summary, for discussing or reviewing it in a chat.
    static func pullRequest(_ pr: GitHubPullRequest, limit: Int = textLimit) -> ChatAttachment {
        var text = "GitHub Pull Request #\(pr.number): \(pr.title)\n"
        text += "State: \(pr.stateTitle)"
        if !pr.headRefName.isEmpty || !pr.baseRefName.isEmpty {
            text += " (\(pr.headRefName) → \(pr.baseRefName))"
        }
        text += "\n"
        if let author = pr.author { text += "Author: @\(author)\n" }
        text += "URL: \(pr.url.absoluteString)\n"
        if pr.checks.total > 0 { text += "Checks: \(pr.checks.summary)\n" }
        if !pr.body.isEmpty { text += "\n\(pr.body)\n" }
        return ChatAttachment(kind: .reviewComment, title: "PR #\(pr.number) · \(pr.title)", text: bounded(text, limit: limit))
    }

    /// A GitHub issue summary, for planning or implementing it in a chat.
    static func issue(_ issue: GitHubIssue, limit: Int = textLimit) -> ChatAttachment {
        var text = "GitHub Issue #\(issue.number): \(issue.title)\n"
        text += "State: \(issue.stateTitle)\n"
        text += "Author: @\(issue.author)\n"
        if !issue.labels.isEmpty {
            text += "Labels: \(issue.labels.map(\.name).joined(separator: ", "))\n"
        }
        text += "URL: \(issue.url.absoluteString)\n"
        if !issue.body.isEmpty { text += "\n\(issue.body)\n" }
        return ChatAttachment(kind: .reviewComment, title: "Issue #\(issue.number) · \(issue.title)", text: bounded(text, limit: limit))
    }

    /// A failing pull request check and the end of its failed-step log, where errors usually are.
    static func failingCheck(_ check: GitHubCheck, log: String, pullRequestNumber: Int?,
                                    limit: Int = textLimit) -> ChatAttachment {
        let name = check.workflowName.map { "\($0) / \(check.name)" } ?? check.name
        var text = "Failing GitHub Actions check “\(name)” (\(check.resultTitle.lowercased()))"
        text += pullRequestNumber.map { " on pull request #\($0)" } ?? ""
        text += ".\n"
        if let url = check.url { text += "URL: \(url.absoluteString)\n" }
        text += "\nFailed-step log:\n"
        let room = max(0, limit - text.count)
        let body = log.count > room ? "… (earlier lines omitted)\n" + String(log.suffix(max(0, room - 30))) : log
        return ChatAttachment(kind: .check, title: "Check · " + check.name, text: text + body)
    }

    /// A very short quoted preview for a pill: the first line, cut to `length` characters.
    static func preview(of text: String, length: Int = 12) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        let multiline = text.contains(where: \.isNewline)
        let short = trimmed.count > length || multiline
            ? String(trimmed.prefix(length)).trimmingCharacters(in: .whitespaces) + "…" : trimmed
        return "“" + short + "”"
    }
}

/// Why a chat's writing run hasn't started: another chat in the workspace is editing files
/// without asking, and only one such run goes at a time (step 20e).
public struct ChatWriteWait: Equatable, Sendable {
    public var holderID: SmartEntry.ID
    public var holderTitle: String
    /// Waiting chats start in this order.
    public let since: Date

    public init(holderID: SmartEntry.ID, holderTitle: String, since: Date = .now) {
        self.holderID = holderID
        self.holderTitle = holderTitle
        self.since = since
    }

    public var reason: String { "Waiting for “\(holderTitle)” to finish editing this workspace." }
}

/// A snapshot kept for later turns in the same chat.
public struct PinnedChatContext: Identifiable, Equatable, Codable, Sendable {
    public let attachment: ChatAttachment
    public let source: SmartEntry.ID?
    public var id: UUID { attachment.id }

    public init(attachment: ChatAttachment, source: SmartEntry.ID?) {
        self.attachment = attachment
        self.source = source
    }
}

public extension ChatSession {
    /// Keeps a snapshot for the chat's next messages, in place of the ones it replaces.
    mutating func pinContext(_ attachment: ChatAttachment, source: SmartEntry.ID? = nil) {
        let index = pinnedContext.firstIndex { attachment.replaces($0.attachment) }
        let pin = PinnedChatContext(attachment: attachment, source: source ?? index.flatMap { pinnedContext[$0].source })
        pinnedContext.removeAll { attachment.replaces($0.attachment) }
        pinnedContext.insert(pin, at: index ?? pinnedContext.endIndex)
    }
}

public extension ChatAttachment {
    /// Whether this makes `other` redundant: the same content, perhaps captured again, or an earlier copy of
    /// the same file. Different excerpts of one file stay side by side.
    func replaces(_ other: ChatAttachment) -> Bool {
        id == other.id || (kind == other.kind && path == other.path && (kind == .file || (title == other.title && text == other.text)))
    }
}

/// Where a chat's agent runs. Fixed by the chat's first message: changing Run on later affects only
/// new chats.
public struct ChatPlace: Codable, Equatable, Sendable {
    public var host: TaskHost
    /// The folder there: the branch's worktree on a host. Nil on this Mac for the workspace's own
    /// folder, so moving the workspace doesn't strand its chats.
    public var folder: String?
    /// The branch whose worktree on the host it works in. Nil on this Mac.
    public var branch: String?
    /// Opened for this branch, so it stays here even before anything was sent.
    public var isFixed: Bool

    public init(host: TaskHost, folder: String? = nil, branch: String? = nil, isFixed: Bool = false) {
        self.host = host
        self.folder = folder
        self.branch = branch
        self.isFixed = isFixed
    }

    /// "nuc · quiet-harbor", or "This Mac".
    public var title: String { branch.map { "\(host.displayName) · \($0)" } ?? host.displayName }

    /// What a chat on `host` works with, before its first message.
    public static func explanation(host: String, branch: String?) -> String {
        "It uses the CLI and account set up on \(host), and works in this workspace’s checkout there\(branch.map { ", on \($0) now" } ?? ""). Your new commits are sent before each message."
    }

    /// Whether both work on the same files, so only one of them edits at a time. A host has one
    /// worktree per branch.
    public func sharesFiles(with other: ChatPlace) -> Bool {
        if let id = host.hostID { return id == other.host.hostID && branch == other.branch }
        return other.host == .thisMac && folder == other.folder
    }
}

/// One chat in a window: its transcript, run state and place in the sidebar. Active chats are
/// persistent entries; a finished chat becomes a non-persistent past chat (DESIGN.md §3–4).
public struct ChatSession: Identifiable, Equatable, Sendable {
    public let id: SmartEntry.ID
    public var title: String
    public var provider: ChatProvider
    /// The permission level the next message is sent with.
    public var permission: AgentPermissionLevel
    /// Skill names (`SKILL.md`) pinned for this chat, carried onto each message until removed.
    public var pinnedSkills: [String] = []
    /// Local link to a plan step ID (stored only in `.pre/chats/`, never inside plan JSON).
    public var stepID: String?
    public var messages: [ChatMessage] = []
    public var pinnedContext: [PinnedChatContext] = []
    public var run = AgentRunState()
    /// Follow-ups typed while a turn runs, sent in order when it ends.
    public var queue: [ChatDraft] = []
    /// Retained until the host acknowledges a follow-up, including across detachment.
    public var pendingSteer: ChatDraft?
    /// Set while this chat's next writing run waits for another chat's to end (step 20e); the
    /// held message is the first in `queue`. Kept in memory only.
    public var writeWait: ChatWriteWait?
    /// When the person finished the chat; it is a past chat from then on.
    public var finished: Date?
    /// The assistant message receiving streamed text in the current turn.
    public var streamingMessageID: UUID?
    /// A turn ended (done or failed) while the chat wasn't shown; cleared when it is shown.
    /// Separate from `run.hasUnreviewedEdits`: seeing the reply isn't reviewing its edits.
    public var isUnread = false
    /// Turns started in this session (steering joins the running turn). A restored chat with
    /// messages counts as one, so AFM names only a chat's first turn. Kept in memory only.
    public var turnCount = 0
    /// Each finished run's changed files, compared with its pre-run snapshot. Kept in memory only.
    public var reviews: [RunReview] = []
    /// Approvals the person allowed for the session (`AgentApprovalRequest.sessionGrantKey`);
    /// matching requests are allowed without asking. Kept in memory only.
    public var sessionGrants: Set<String> = []
    /// The CLI's own session (`system:init` `session_id`), resumed by follow-ups and saved with the chat.
    public var codexSandbox: CodexSandboxMode?
    public var agentSessionID: String?
    /// The execution account (local/host + profile) that owns `agentSessionID` and `sessionGrants`.
    /// Changing profile clears `agentSessionID` and `sessionGrants` so the next turn starts a new
    /// session with recent chat history instead of resuming across accounts.
    public var accountBinding: AgentAccountBinding?
    /// Where the agent runs, or nil until the first message is sent.
    public var place: ChatPlace?
    /// The reply running on a host, or nil without one. Saved, so it can be followed after a relaunch.
    public var hostRun: HostChatRun?
    /// When an agent on a host last reported editing a file, by path in the workspace. Saved, since
    /// edits already received aren't sent again after a relaunch.
    public var hostEdits: [String: Date] = [:]
    /// The composer's model and effort for the next message; nil follows settings and CLI defaults.
    public var model: String? { didSet { if model != oldValue { recordUse() } } }
    public var effort: String? { didSet { if effort != oldValue { recordUse() } } }
    /// When the chat was started, used to keep restored chats in creation order.
    public var createdAt: Date
    /// User activity only. Streaming replies and archive writes must not affect provider recall.
    public internal(set) var lastUsedAt: TimeInterval?

    mutating func recordUse() {
        lastUsedAt = Date.now.timeIntervalSince1970
    }

    public init(id: SmartEntry.ID, title: String, provider: ChatProvider,
                permission: AgentPermissionLevel = .ask, pinnedSkills: [String] = [],
                stepID: String? = nil, createdAt: Date = Date()) {
        self.id = id
        self.title = title
        self.provider = provider
        self.permission = permission
        self.stepID = stepID
        self.createdAt = createdAt
        for skill in pinnedSkills { pinSkill(skill) }
    }

    /// The provider is fixed after the first message: it keeps its own session.
    public var canChangeProvider: Bool { !messages.contains { $0.role == .user } && queue.isEmpty }

    /// Switches provider before the first message. Models belong to a provider, so the model
    /// and effort choice resets.
    @discardableResult
    public mutating func select(provider: ChatProvider) -> Bool {
        guard canChangeProvider else { return provider == self.provider }
        guard provider != self.provider else { return true }
        self.provider = provider
        recordUse()
        model = nil
        effort = nil
        return true
    }

    /// Pins a skill by name for this chat (case-insensitive deduplication).
    public mutating func pinSkill(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !pinnedSkills.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) else { return }
        pinnedSkills.append(trimmed)
    }

    /// Removes a pinned skill by name (case-insensitive).
    public mutating func unpinSkill(_ name: String) {
        pinnedSkills.removeAll { $0.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// Prepares this chat to start a turn under `account`.
    /// If the chat previously ran under a different account/profile, clears the old CLI session ID,
    /// session approval grants, and any stale pending approvals so the next turn starts a new
    /// session with recent chat history. Returns `true` when the account changed.
    @discardableResult
    public mutating func prepareForTurn(under account: AgentAccountBinding) -> Bool {
        guard let previous = accountBinding else {
            accountBinding = account
            return false
        }
        guard !previous.isSameAccount(as: account) else {
            accountBinding = account
            return false
        }
        agentSessionID = nil
        sessionGrants.removeAll()
        run.pendingApprovals.removeAll { !$0.isValid(for: account, sessionID: nil) }
        accountBinding = account
        messages.append(ChatMessage(
            role: .notice,
            text: "Switched profile to \(account.displayName); starting a new session with recent chat history."
        ))
        streamingMessageID = nil
        return true
    }

    /// Whether `request` is still pending and valid for `account` and this chat's current session.
    public func isApprovalValid(_ request: AgentApprovalRequest, for account: AgentAccountBinding) -> Bool {
        guard run.pendingApprovals.contains(where: { $0.id == request.id }) else { return false }
        if let bound = accountBinding, bound != account { return false }
        return request.isValid(for: account, sessionID: agentSessionID)
    }

    /// Filters restored pending approvals to only those still valid for `sessionID` and `account`.
    public mutating func restorePendingApprovals(
        _ approvals: [AgentApprovalRequest],
        forSession sessionID: String?,
        account: AgentAccountBinding
    ) -> (accepted: [AgentApprovalRequest], rejected: [AgentApprovalRequest]) {
        var accepted: [AgentApprovalRequest] = []
        var rejected: [AgentApprovalRequest] = []
        for approval in approvals {
            let matchesBoundAccount = accountBinding == nil || accountBinding == account
            if matchesBoundAccount && approval.isValid(for: account, sessionID: sessionID) {
                accepted.append(approval)
            } else {
                rejected.append(approval)
            }
        }
        run.pendingApprovals = accepted
        return (accepted, rejected)
    }

    public static func == (lhs: ChatSession, rhs: ChatSession) -> Bool {
        lhs.id == rhs.id && lhs.title == rhs.title && lhs.provider == rhs.provider
            && lhs.permission == rhs.permission && lhs.pinnedSkills == rhs.pinnedSkills
            && lhs.stepID == rhs.stepID && lhs.createdAt == rhs.createdAt && lhs.lastUsedAt == rhs.lastUsedAt
            && lhs.pinnedContext == rhs.pinnedContext && lhs.messages == rhs.messages && lhs.run == rhs.run && lhs.queue == rhs.queue
            && lhs.finished == rhs.finished && lhs.streamingMessageID == rhs.streamingMessageID
            && lhs.isUnread == rhs.isUnread && lhs.writeWait == rhs.writeWait && lhs.reviews == rhs.reviews && lhs.sessionGrants == rhs.sessionGrants
            && lhs.codexSandbox == rhs.codexSandbox && lhs.turnCount == rhs.turnCount
            && lhs.agentSessionID == rhs.agentSessionID && lhs.accountBinding == rhs.accountBinding
            && lhs.model == rhs.model && lhs.effort == rhs.effort
            && lhs.place == rhs.place && lhs.pendingSteer == rhs.pendingSteer && lhs.hostRun == rhs.hostRun && lhs.hostEdits == rhs.hostEdits
    }

    /// The window also checks for unsent text and attachments in the composer.
    public var isEmptyForFinish: Bool { messages.isEmpty && pinnedContext.isEmpty && queue.isEmpty }

    /// True when the active chat has no messages, pinned context/skills, queued turns, or linked
    /// plan step. Callers also check unsent composer text/attachments and sidebar pin state.
    public var isEmptyForMinimize: Bool {
        !isFinished && isEmptyForFinish && pinnedSkills.isEmpty && stepID == nil && !isRunning
    }

    public var isFinished: Bool { finished != nil }
    public var isRunning: Bool { run.isRunning }

    public var entry: SmartEntry {
        if let finished {
            var entry = SmartEntry(id: id, kind: .chat, title: title,
                                   detail: "Finished " + finished.formatted(.relative(presentation: .named)),
                                   chatProvider: provider)
            entry.isUnread = isUnread
            return entry
        }
        let badge: SmartEntry.Badge? = switch run.badge {
        case .running: .running
        case .needsYou: .needsYou
        case .review: .review
        case .failed: .failed
        case .idle, .done: nil
        }
        var entry = SmartEntry(id: id, kind: .chat, title: title, detail: detail,
                               badge: badge, isPersistent: true, chatProvider: provider)
        entry.isUnread = isUnread
        return entry
    }

    /// The row detail: the provider and host, then the permission level when it differs from Ask.
    /// Rows cut off the end, so the least important part goes last.
    public var detail: String {
        if writeWait != nil { return "Waiting to edit · \(provider.shortName)" }
        let name = place?.host.hostID == nil ? provider.shortName : "\(provider.shortName) · \(place!.host.displayName)"
        return permission == .ask ? name : "\(name) · \(permission.shortName)"
    }

    /// A chat's title: the first line of its first message, shortened.
    public static func title(for prompt: String, limit: Int = 40) -> String {
        let line = prompt.split(whereSeparator: \.isNewline).first.map(String.init)?
            .trimmingCharacters(in: .whitespaces) ?? ""
        guard !line.isEmpty else { return "New Chat" }
        guard line.count > limit else { return line }
        let cut = line.prefix(limit)
        let word = cut.lastIndex(of: " ").map { cut[..<$0] } ?? cut
        return word.trimmingCharacters(in: .whitespaces) + "…"
    }

    /// What AFM3 needs to name this chat, once its first turn has ended without an empty failure.
    /// Nil for a chat linked to a plan step (its first line already names the step), after a second
    /// turn, when turn 1 failed before producing any reply or edits, or once the title is no longer
    /// the first-line title, so each chat is named at most once.
    public var titleRequest: ChatTitleRequest? {
        guard turnCount == 1, hasFirstLineTitle, !run.isRunning,
              let first = messages.first(where: { $0.role == .user }) else { return nil }
        let reply = messages.filter { $0.role == .assistant }.map(\.text).joined(separator: "\n")
        let edited = reviews.flatMap { $0.changes.map(\.path) }
        if run.lastFailure != nil, reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, edited.isEmpty {
            return nil
        }
        return ChatTitleRequest(firstMessage: first.text, attachmentTitles: first.attachments.map(\.title),
                                replyExcerpt: reply, editedFiles: edited)
    }

    /// The title is still the first line of the first message, in a chat not linked to a plan step.
    public var hasFirstLineTitle: Bool {
        guard stepID == nil, let first = messages.first(where: { $0.role == .user }) else { return false }
        return title == Self.title(for: first.text)
    }

    // MARK: Review

    /// The agent's last reply in each run on `review`'s card, oldest first. Skips a run that
    /// (since its user message) sent no text, such as one stopped before replying.
    public func finalReplies(for review: RunReview) -> [String] {
        review.runEndMessageIDs.compactMap(finalReply(endingAt:))
    }

    func finalReply(endingAt end: UUID) -> String? {
        guard let endIndex = messages.firstIndex(where: { $0.id == end }) else { return nil }
        for message in messages[...endIndex].reversed() {
            if message.role == .user { return nil }
            if message.role == .assistant { return message.text }
        }
        return nil
    }

    /// Adds a finished run's changes below the transcript's current end; a run that changed
    /// nothing adds nothing.
    public mutating func addReview(changes: [RunFileChange], isTruncated: Bool = false, changesUnavailable: Bool = false) {
        guard changesUnavailable || !changes.isEmpty else { return }
        reviews.append(RunReview(afterMessageID: messages.last?.id, changes: changes, isTruncated: isTruncated, changesUnavailable: changesUnavailable))
        run.hasUnreviewedEdits = true
    }

    /// Adds what a turn on a host changed, which arrives a little after the turn ended.
    public mutating func addHostReview(_ review: RunReview) {
        guard review.changesUnavailable || review.changedCount > 0 else {
            // Everything it edited is back as it was.
            if reviews.allSatisfy(\.isReviewed) { run.markEditsReviewed() }
            return
        }
        reviews.append(review)
        run.hasUnreviewedEdits = true
    }

    /// When an agent on a host last changed `path`, whether it reported the edit or a turn's card found it.

    /// Marks one run's changes reviewed, or every run's when `id` is nil. The review badge
    /// clears once none is left.
    public mutating func markReviewed(_ id: UUID? = nil) {
        for index in reviews.indices where id == nil || reviews[index].id == id {
            reviews[index].isReviewed = true
        }
        if id == nil || reviews.allSatisfy(\.isReviewed) { run.markEditsReviewed() }
    }

    /// Marks any unreviewed run whose non-reverted files were included in a user commit and have
    /// no remaining uncommitted changes. Returns true if at least one run changed state.
    @discardableResult
    public mutating func markReviewedForCommit(
        committedPaths: Set<String>,
        dirtyPaths: Set<String>,
        normalize: (String) -> String = { $0 }
    ) -> Bool {
        // A host's changes aren't in a commit made here.
        guard !committedPaths.isEmpty, place?.host.hostID == nil else { return false }
        var changed = false
        for index in reviews.indices where !reviews[index].isReviewed {
            let review = reviews[index]
            let activeRaw = review.changes
                .filter { !review.revertedPaths.contains($0.path) }
                .map(\.path)
            guard !activeRaw.isEmpty else { continue }
            let active = activeRaw.map(normalize)
            guard active.contains(where: committedPaths.contains),
                  active.allSatisfy({ !dirtyPaths.contains($0) }) else { continue }
            reviews[index].isReviewed = true
            changed = true
        }
        if changed && reviews.allSatisfy(\.isReviewed) { run.markEditsReviewed() }
        return changed
    }

    /// The run card just before `reviewID`'s, which Stack Previous would merge into it.
    public func review(before reviewID: UUID) -> RunReview? {
        guard let index = reviews.firstIndex(where: { $0.id == reviewID }), index > 0 else { return nil }
        return reviews[index - 1]
    }

    /// Replaces `stacked`'s card and the one before it with `stacked` (see `RunReview.stacking`).
    /// Does nothing if either card changed since `stacked` was made from them.
    @discardableResult
    public mutating func applyStack(_ stacked: RunReview, earlier: RunReview, later: RunReview) -> Bool {
        guard let index = reviews.firstIndex(where: { $0.id == later.id }), index > 0,
              reviews[index] == later, reviews[index - 1] == earlier else { return false }
        reviews[index] = stacked
        reviews.remove(at: index - 1)
        if reviews.allSatisfy(\.isReviewed) { run.markEditsReviewed() } else { run.hasUnreviewedEdits = true }
        return true
    }

    /// Records files reverted from one run's card.
    public mutating func markReverted(_ paths: some Sequence<String>, in reviewID: UUID) {
        guard let index = reviews.firstIndex(where: { $0.id == reviewID }) else { return }
        reviews[index].revertedPaths.formUnion(paths)
    }

    /// Sets or updates the inline agent review on one run's card.
    public mutating func setAgentReview(_ agentReview: RunAgentReview, in reviewID: UUID) {
        guard let index = reviews.firstIndex(where: { $0.id == reviewID }) else { return }
        reviews[index].agentReview = agentReview
    }

    /// Mutates the inline agent review on one run's card when present.
    public mutating func updateAgentReview(in reviewID: UUID, _ mutate: (inout RunAgentReview) -> Void) {
        guard let index = reviews.firstIndex(where: { $0.id == reviewID }),
              var current = reviews[index].agentReview else { return }
        mutate(&current)
        reviews[index].agentReview = current
    }

    /// Takes review findings the agent never got out of `drafts`, so their card offers Send to Chat again.
    /// Returns the drafts that are left.
    public mutating func takeBackFeedback(in drafts: [ChatDraft]) -> [ChatDraft] {
        drafts.filter { draft in
            guard let findings = draft.attachments.first(where: { $0.kind == .reviewComment }),
                  let index = reviews.lastIndex(where: { review in
                      guard let agentReview = review.agentReview, agentReview.sentBack,
                            let sent = agentReview.feedback(permission: draft.permission, skills: draft.skills) else { return false }
                      return sent.text == draft.text && sent.attachments.first?.text == findings.text
                  }) else { return true }
            reviews[index].agentReview?.sentBack = false
            return false
        }
    }

    /// Takes the last message back out of the transcript if it's review findings, for a copy saved before a host has them.
    public mutating func takeBackUnconfirmedFeedback() {
        guard let sent = messages.last(where: { $0.role == .user }) else { return }
        let draft = ChatDraft(text: sent.text, displayText: sent.displayText, attachments: sent.attachments,
                              permission: sent.permission ?? permission, skills: sent.skills)
        if takeBackFeedback(in: [draft]).isEmpty { takeBack(sent.id) }
    }

    // MARK: Turns

    /// Adds the person's message and starts a turn. A turn already running queues it instead;
    /// returns false then.
    @discardableResult
    public mutating func send(_ draft: ChatDraft, helpTopic: String? = nil) -> Bool {
        recordUse()
        if run.isRunning {
            queue.append(draft)
            return false
        }
        if !messages.contains(where: { $0.role == .user }) { title = Self.title(for: draft.visibleText) }
        turnCount += 1
        finished = nil
        messages.append(ChatMessage(role: .user, text: draft.text, displayText: draft.displayText,
                                    attachments: draft.attachments, helpTopic: helpTopic,
                                    permission: draft.permission, skills: draft.skills))
        streamingMessageID = nil
        run.apply(.turnStarted(turnID: nil))
        return true
    }

    /// Undoes `send` for a message that never reached the agent. A chat with nothing else in it can
    /// run anywhere again.
    public mutating func takeBack(_ messageID: UUID) {
        guard let index = messages.lastIndex(where: { $0.id == messageID }) else { return }
        messages.remove(at: index)
        turnCount = max(0, turnCount - 1)
        run.isRunning = false
        streamingMessageID = nil
        guard !messages.contains(where: { $0.role == .user }) else { return }
        title = "New Chat"
        releasePlace()
        accountBinding = nil
    }

    /// Nothing was sent, so the chat follows Run On again, unless it was opened for a branch: sent again, a prompt
    /// about that branch must not edit another one.
    public mutating func releasePlace() {
        if place?.isFixed != true { place = nil }
    }

    /// Adds a message the running turn took mid-reply (steering). The reply continues in a new
    /// assistant message below it.
    public mutating func steer(_ draft: ChatDraft, helpTopic: String? = nil) {
        recordUse()
        messages.append(ChatMessage(role: .user, text: draft.text, displayText: draft.displayText,
                                    attachments: draft.attachments, helpTopic: helpTopic,
                                    permission: draft.permission, skills: draft.skills))
        streamingMessageID = nil
    }

    /// A held write can only be taken by the code releasing its wait.
    public mutating func dequeue(releasingWait: Bool = false) -> ChatDraft? {
        guard !run.isRunning, !queue.isEmpty, (writeWait != nil) == releasingWait else { return nil }
        writeWait = nil
        return queue.removeFirst()
    }

    /// Applies an adapter event, marking the chat unread when a turn ends (done or failed)
    /// while it isn't shown in a pane or popup.
    public mutating func apply(_ event: AgentEvent, isShown: Bool) {
        apply(event)
        switch event {
        case .turnCompleted, .failed: if !isShown { isUnread = true }
        default: break
        }
    }

    /// Applies an adapter event to the transcript and the run state (badge).
    public mutating func apply(_ event: AgentEvent) {
        switch event {
        case let .assistantTextDelta(_, text):
            appendAssistant(text, replacing: false)
        case let .assistantMessage(_, text):
            appendAssistant(text, replacing: true)
        case let .toolStarted(tool):
            notice("\(tool.name): \(tool.summary)", role: .activity)
        case let .toolCompleted(tool) where tool.isError || tool.status == .failed || tool.status == .declined:
            notice("\(tool.name) \(tool.status == .declined ? "declined" : "failed"): \(tool.summary)")
        case let .fileEdited(edits):
            let paths = edits.map(\.path).joined(separator: ", ")
            notice("Edited \(paths)", role: .activity)
        case let .approvalRequested(request):
            notice("Waiting for approval: \(request.summary)", role: .approval)
        case let .userInputRequested(request):
            let summary = request.title ?? request.questions.first?.question ?? "User input requested"
            notice("Waiting for your answer: \(summary)")
        case let .permissionDenied(denial):
            notice("Denied \(denial.toolName): \(denial.summary)", role: .approval)
        case let .failed(_, message):
            notice(message)
        case let .cancelled(message):
            notice(message ?? "Stopped.")
        case let .sessionStarted(sessionID, _, _) where provider.agentProvider != nil:
            agentSessionID = sessionID
        default:
            break
        }
        switch event {
        case .turnCompleted, .failed, .cancelled: streamingMessageID = nil
        default: break
        }
        run.apply(event)
    }

    private mutating func appendAssistant(_ text: String, replacing: Bool) {
        if let id = streamingMessageID, let index = messages.lastIndex(where: { $0.id == id }),
           index == messages.count - 1 {
            if replacing { messages[index].text = text } else { messages[index].text += text }
            return
        }
        let message = ChatMessage(role: .assistant, text: text)
        streamingMessageID = message.id
        messages.append(message)
    }

    private mutating func notice(_ text: String, role: ChatMessage.Role = .notice) {
        messages.append(ChatMessage(role: role, text: text))
        // Text after a notice starts a new assistant message.
        streamingMessageID = nil
    }
}

/// The window's chats: active ones first in the order started, then past chats.
public struct ChatSessions: Equatable, Sendable {
    public private(set) var sessions: [ChatSession] = []

    public init() {}

    public static let idPrefix = "chat:"

    public var active: [ChatSession] { sessions.filter { !$0.isFinished } }
    public var past: [ChatSession] { sessions.filter(\.isFinished) }
    /// Every chat's entry, active and past.
    public var entries: [SmartEntry] { sessions.map(\.entry) }
    /// The chats, led by the Chat launcher while none is active (as the Terminal entry).
    /// Past chats follow, newest finished first, so a sidebar limit keeps the latest ones.
    public var sidebarEntries: [SmartEntry] {
        let finished = sessions.filter(\.isFinished).sorted { $0.finished! > $1.finished! }
        return (active.isEmpty ? [SmartEntry.chatLauncher] : []) + sessions.filter { !$0.isFinished }.map(\.entry)
            + finished.map(\.entry)
    }

    public func session(_ id: SmartEntry.ID) -> ChatSession? { sessions.first { $0.id == id } }

    /// The model and effort of the most recently used chat on `provider`, for "New Chat with Claude".
    /// Nil without one, so the new chat follows settings.
    public func lastChoice(for provider: ChatProvider) -> (model: String?, effort: String?)? {
        sessions.reversed().filter { $0.provider == provider }
            .max { ($0.lastUsedAt ?? 0) < ($1.lastUsedAt ?? 0) }
            .map { ($0.model, $0.effort) }
    }

    /// All local chats linked to `stepID` (active and past), in the order started.
    public func sessions(forStep stepID: String) -> [ChatSession] {
        sessions.filter { $0.stepID == stepID }
    }

    @discardableResult
    public mutating func add(provider: ChatProvider, permission: AgentPermissionLevel = .ask,
                             pinnedSkills: [String] = [], stepID: String? = nil,
                             title: String = "New Chat") -> ChatSession {
        var session = ChatSession(id: Self.idPrefix + UUID().uuidString.lowercased(), title: title, provider: provider,
                                  permission: permission, pinnedSkills: pinnedSkills, stepID: stepID)
        session.recordUse()
        sessions.append(session)
        return session
    }

    public mutating func update(_ id: SmartEntry.ID, _ change: (inout ChatSession) -> Void) {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        change(&sessions[index])
    }

    /// Clears the unread state of every chat in `shown` (the main area's panes and popup).
    public mutating func markRead(_ shown: Set<SmartEntry.ID>) {
        for index in sessions.indices where sessions[index].isUnread && shown.contains(sessions[index].id) {
            sessions[index].isUnread = false
        }
    }

    /// Marks matching unreviewed runs across all chats as reviewed after a user commit.
    /// Returns the number of chats updated.
    @discardableResult
    public mutating func markReviewedForCommit(
        committedPaths: Set<String>,
        dirtyPaths: Set<String>,
        normalize: (String) -> String = { $0 }
    ) -> Int {
        var count = 0
        for index in sessions.indices {
            if sessions[index].markReviewedForCommit(
                committedPaths: committedPaths,
                dirtyPaths: dirtyPaths,
                normalize: normalize
            ) {
                count += 1
            }
        }
        return count
    }

    /// Everything uncommitted in a branch's worktree on a host was committed there, so the runs of idle chats in it count as reviewed.
    public mutating func markReviewed(committedIn branch: String, on host: UUID) {
        for index in sessions.indices where sessions[index].place?.host.hostID == host && sessions[index].place?.branch == branch && !sessions[index].run.isRunning {
            if sessions[index].reviews.contains(where: { !$0.isReviewed }) { sessions[index].markReviewed() }
        }
    }

    /// Finishing an active chat makes it a past chat; its transcript stays readable.
    public mutating func finish(_ id: SmartEntry.ID, at date: Date = Date()) {
        update(id) { session in
            guard session.finished == nil else { return }
            session.queue.removeAll()
            session.finished = date
        }
    }

    public mutating func remove(_ id: SmartEntry.ID) {
        sessions.removeAll { $0.id == id }
    }

    /// Adds chats read back from disk (`ChatArchive.load`), skipping ids already here.
    public mutating func restore(_ saved: [ChatSession]) {
        for session in saved where self.session(session.id) == nil {
            sessions.append(session)
        }
    }
}

/// A chat message split into prose and fenced code blocks, so code gets a Copy button.
/// An unclosed fence (a reply still streaming) is a code block up to the end.
public enum ChatSegment: Equatable, Sendable {
    case prose(String)
    case code(language: String?, text: String)
    /// A display equation: `$$…$$` or `\[…\]` starting a line.
    case math(String)

    /// A reply's text as the transcript shows it, without its Markdown syntax: what Find in Chat searches.
    public static func shownText(_ markdown: String) -> String {
        let lines = parse(markdown).flatMap { segment -> [String] in
            let blocks: [ChatMarkdownBlock]
            switch segment {
            case let .code(_, text): return [text]
            case let .prose(text): blocks = ChatMarkdownBlock.parse(text)
            case let .math(latex): blocks = ChatMarkdownBlock.parse("$$\(latex)$$")
            }
            return blocks.flatMap { block -> [String] in
                switch block {
                case let .paragraph(text, _), let .heading(text, _), let .listItem(text, _, _, _, _):
                    [String(text.characters)]
                case let .table(header, rows): (header + rows.joined()).map { String($0.characters) }
                case let .code(text): [text]
                case .rule: []
                }
            }
        }
        return lines.joined(separator: "\n")
    }

    public static func parse(_ markdown: String) -> [ChatSegment] {
        var segments: [ChatSegment] = []
        var prose: [Substring] = []
        var code: [Substring]?
        var language: String?
        func flushProse() {
            let text = prose.joined(separator: "\n").trimmingCharacters(in: .newlines)
            if !text.isEmpty { segments.append(.prose(text)) }
            prose = []
        }
        var math: (closer: String, lines: [Substring])?
        for line in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            // An equation ends at its first closing delimiter; text after it on that line
            // ("$$x$$." or "$$a$$ and $$b$$") stays prose.
            func finish(_ body: String, trailing: Substring) {
                segments.append(.math(body.trimmingCharacters(in: .whitespacesAndNewlines)))
                let rest = trailing.trimmingCharacters(in: .whitespaces)
                if !rest.isEmpty { prose.append(Substring(rest)) }
            }
            if let open = math {
                if let close = line.range(of: open.closer) {
                    let body = (open.lines + [line[..<close.lowerBound]]).joined(separator: "\n")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    finish(String(body.dropFirst(2)), trailing: line[close.upperBound...])
                    math = nil
                } else {
                    math!.lines.append(line)
                }
            } else if code == nil, let closer = trimmed.hasPrefix("$$") ? "$$" : trimmed.hasPrefix("\\[") ? "\\]" : nil {
                flushProse()
                let rest = trimmed.dropFirst(2)
                if let close = rest.range(of: closer) {
                    finish(String(rest[..<close.lowerBound]), trailing: rest[close.upperBound...])
                } else {
                    math = (closer, [line])
                }
            } else if trimmed.hasPrefix("```") {
                if let lines = code {
                    segments.append(.code(language: language, text: lines.joined(separator: "\n")))
                    code = nil
                } else {
                    flushProse()
                    let tag = trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces)
                    language = tag.isEmpty ? nil : tag
                    code = []
                }
            } else if code != nil {
                code!.append(line)
            } else {
                prose.append(line)
            }
        }
        if let lines = code { segments.append(.code(language: language, text: lines.joined(separator: "\n"))) }
        if let open = math { prose += open.lines }
        flushProse()
        return segments
    }
}
