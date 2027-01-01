import Foundation

/// Committing: what the commit box offers and why it may be unavailable.
public enum GitCommit {
    /// Why Commit is unavailable, or nil when it can run.
    public static func blocker(message: String, status: GitStatus) -> String? {
        if status.changes.contains(where: \.conflicted) { return "Resolve conflicts before committing." }
        if !status.changes.contains(where: { !$0.conflicted && $0.index != "." && $0.index != "?" }) {
            return "Stage changes to commit."
        }
        if isBlank(message) { return "Enter a commit message." }
        return nil
    }

    /// True when nothing is left once Git strips whitespace. `#` lines are kept, so a
    /// message like "#123 Fix" commits as typed.
    public static func isBlank(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// Which changes a commit takes in. `automatic` commits what is staged when anything is,
/// and otherwise every tracked change, like a "smart commit".
public enum CommitScope: String, CaseIterable, Sendable {
    case automatic, staged, tracked, all

    public var title: String {
        switch self {
        case .automatic: "Automatic"
        case .staged: "Staged Only"
        case .tracked: "All Tracked Changes"
        case .all: "All Including New Files"
        }
    }

    public var help: String {
        switch self {
        case .automatic: "Commit staged changes if there are any, otherwise every tracked change."
        case .staged: "Commit only what is staged."
        case .tracked: "Stage edits and deletions to tracked files, then commit."
        case .all: "Stage every change, including new files, then commit."
        }
    }
}

public struct CommitOptions: Equatable, Sendable {
    public var scope: CommitScope = .automatic
    public var amend = false
    public var signOff = false
    public var skipHooks = false

    public init(scope: CommitScope = .automatic, amend: Bool = false, signOff: Bool = false, skipHooks: Bool = false) {
        self.scope = scope
        self.amend = amend
        self.signOff = signOff
        self.skipHooks = skipHooks
    }
}

extension CommitOptions {
    private static let scopeKey = "PreCommitScope"

    /// Fresh options with the Include scope last chosen in any window or project.
    public static var remembered: CommitOptions {
        CommitOptions(scope: UserDefaults.standard.string(forKey: scopeKey).flatMap(CommitScope.init(rawValue:)) ?? .automatic)
    }

    public func remember() {
        UserDefaults.standard.set(scope.rawValue, forKey: Self.scopeKey)
    }
}

/// The last commit, for amending and for the already-pushed warning.
public struct CommitHead: Equatable, Sendable {
    public let shortHash: String
    public let pushed: Bool

    public init(shortHash: String, pushed: Bool) {
        self.shortHash = shortHash
        self.pushed = pushed
    }
}

/// Exactly what pressing the commit button will do, worked out from the status and options.
public struct CommitPlan: Equatable, Sendable {
    /// What the commit takes in, for `GitService.commit`.
    public let request: GitCommitRequest
    /// The resolved scope; never `automatic`.
    public var scope: CommitScope { request.scope }
    /// Why the button is disabled, or nil.
    public let blocker: String?
    /// One line saying what will be committed.
    public let summary: String
    public let buttonTitle: String
    /// The files the commit takes in beyond what the amended commit already has.
    public let files: [String]
    public var fileCount: Int { files.count }

    /// "a.swift, b.swift, c.swift and 3 more", without folders, for a line that says what a commit takes in. `count` is more than `files` when only the first are known.
    public static func names(_ files: [String], count: Int? = nil) -> String {
        let shown = files.prefix(3).map { ($0 as NSString).lastPathComponent }, rest = max(count ?? files.count, files.count) - shown.count
        return shown.joined(separator: ", ") + (rest > 0 ? " and \(rest) more" : "")
    }
}

extension GitCommit {
    /// `operation` is a merge, rebase or cherry-pick Git stopped in: committing concludes a merge
    /// (even with nothing new staged) but would only add a stray commit to a rebase or cherry-pick.
    public static func plan(message: String, status: GitStatus, options: CommitOptions, head: CommitHead?,
                            operation: GitOperation? = nil) -> CommitPlan {
        let merging = operation == .merge
        let changes = status.changes.filter { !$0.conflicted }
        let staged = changes.filter { $0.index != "." }
        let tracked = changes.filter { $0.index != "." || ($0.worktree != "." && $0.worktree != "?") }
        let untracked = changes.filter { $0.worktree == "?" }
        let amend = options.amend && head != nil

        var scope = options.scope
        if scope == .automatic {
            // Amending only adds what is staged, so it never sweeps in edits by surprise.
            scope = !staged.isEmpty || amend ? .staged : .tracked
        }
        let included = switch scope {
        case .staged, .automatic: staged
        case .tracked: tracked
        case .all: tracked + untracked
        }
        let count = included.count

        let blocker: String? = if status.changes.contains(where: \.conflicted) {
            "Resolve conflicts before committing."
        } else if operation == .rebase {
            "Continue or abort the rebase."
        } else if operation == .cherryPick {
            "Continue or abort the cherry-pick."
        } else if options.amend && head == nil {
            "There is no commit to amend yet."
        } else if count == 0 && !amend && !merging {
            switch scope {
            case .staged where !changes.isEmpty: "Stage changes, or commit all changes."
            case .tracked where !untracked.isEmpty: "Only new files changed. Stage them, or include new files."
            default: "No changes to commit."
            }
        } else if isBlank(message) {
            "Enter a commit message."
        } else {
            nil
        }

        let files = count == 1 ? "1 file" : "\(count) files"
        var summary: String
        if merging && !amend {
            summary = count == 0 ? "Concludes the merge" : "Concludes the merge with \(files)"
        } else if amend, let head {
            summary = count == 0 ? "Rewords \(head.shortHash)" : "Adds \(files) to \(head.shortHash)"
            if head.pushed { summary += ". Already pushed, so you’ll need to force push." }
        } else {
            // Say what is left out, so a partial commit is never a surprise.
            let leftOut = changes.contains { $0.worktree != "." }
            summary = switch scope {
            case .tracked: (count == 1 ? "1 changed file" : "\(count) changed files") + (untracked.isEmpty ? "" : ", new files left out")
            case .all: untracked.isEmpty ? files : "\(files), including \(untracked.count) new"
            default: (count == 1 ? "1 staged file" : "\(count) staged files") + (leftOut ? ", other changes left out" : "")
            }
        }
        let title = amend ? "Amend" : merging ? "Commit Merge" : scope == .staged ? "Commit" : "Commit All"
        let request = GitCommitRequest(scope: scope, amend: amend, signOff: options.signOff, skipHooks: options.skipHooks)
        return CommitPlan(request: request, blocker: blocker, summary: summary, buttonTitle: title, files: included.map(\.path))
    }

    /// The prefilled message for a revert to `commit`, such as `Revert to 1a2b3c4 (Fix login)`.
    public static func revertToMessage(hash: String, subject: String) -> String {
        let short = String(hash.prefix(7))
        return subject.isEmpty ? "Revert to \(short)" : "Revert to \(short) (\(subject))"
    }
}

extension GitCommitRequest {
    /// Host Git's commit arguments. The message goes on stdin (`-F -`), so it can be any length,
    /// span lines or begin with a dash.
    public var arguments: [String] {
        var arguments = ["commit", "--quiet", "--cleanup=whitespace"]
        if scope == .tracked { arguments.append("--all") }
        if amend { arguments.append("--amend") }
        if signOff { arguments.append("--signoff") }
        if skipHooks { arguments.append("--no-verify") }
        return arguments + ["-F", "-"]
    }

    /// Run before the commit (`add --all` for new files); nil when not needed.
    public var prepare: [String]? { scope == .all ? ["add", "--all"] : nil }
}

extension GitStatus {
    /// True when the branch has an upstream and HEAD is not ahead of it, so the last
    /// commit is already there.
    public var headIsPushed: Bool {
        guard let ahead = tracking.split(separator: " ").first, ahead.hasPrefix("+") else { return false }
        return ahead == "+0"
    }
}

/// Builds bounded `CommitMessageRequest` payloads for local Git changes across Mac and iPad.
public enum GitCommitMessageBuilder {
    /// `sessions` are the chats whose turns may explain the changes; local ones work in `chatFolder`.
    public static func build(
        for git: GitWorkspace,
        plan: CommitPlan,
        amend: Bool,
        service: any GitService,
        sessions: [ChatSession] = [],
        chatFolder: URL? = nil,
        diffBudget: Int = 8000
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

        var files: [CommitMessageFileSummary]
        var rawDiffParts: [String] = []
        var versions: [CommitFileVersions] = []
        if amend {
            let summary = try? await service.summary(.sinceParent(staged: plan.scope == .staged))
            files = (summary?.files ?? []).map { CommitMessageFileSummary(path: $0.path, status: String($0.status)) }
            if plan.scope == .all {
                let existing = Set(files.map(\.path))
                for change in includedChanges where change.worktree == "?" && !existing.contains(change.path) {
                    let stat = git.untrackedLineStats[change.path]
                    files.append(CommitMessageFileSummary(path: change.path, status: "A",
                                                          addedLines: stat?.added ?? 0, removedLines: stat?.removed ?? 0))
                }
            }
            if let patch = summary?.patch, !patch.isEmpty {
                rawDiffParts.append(String(decoding: patch, as: UTF8.self))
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
            if let patch = try? await service.summary(plan.scope == .staged ? .staged : .sinceHead).patch, !patch.isEmpty {
                let text = String(decoding: patch, as: UTF8.self)
                rawDiffParts.append(text)
                versions = CommitFileVersions.parse(patch: text)
            }
        }

        if plan.scope == .all {
            let untracked = includedChanges.filter { $0.worktree == "?" }
            for change in untracked.prefix(6) {
                let url = git.root.appending(path: change.path)
                guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
                      !data.prefix(1024).contains(0) else { continue }
                let text = String(decoding: data.prefix(2000), as: UTF8.self)
                rawDiffParts.append("New file \(change.path):\n\(text)")
            }
        }

        var notes: [CommitMessageNote] = []
        // Amending takes in the last commit too, which the chats' changes aren't compared with.
        if !amend, sessions.contains(where: { !$0.reviews.isEmpty }) {
            let root = git.root.resolvingSymlinksInPath().standardizedFileURL.path + "/"
            let base = (chatFolder ?? git.root).resolvingSymlinksInPath().standardizedFileURL.path + "/"
            let folder = base.hasPrefix(root) ? String(base.dropFirst(root.count)) : ""
            let untracked = plan.scope == .all ? includedChanges.filter { $0.worktree == "?" }.map(\.path) : []
            let tracked = versions
            notes = await Task.detached(priority: .utility) {
                let added = untracked.map { path in
                    let url = git.root.appending(path: path, directoryHint: .notDirectory)
                    let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? .max
                    let data = size <= RunSnapshotLimits.standard.maxFileBytes ? try? Data(contentsOf: url) : nil
                    return CommitFileVersions(path: path, committed: .absent, current: data.map(CommitFileVersions.blob) ?? .unknown)
                }
                return CommitChatNotes.notes(for: tracked + added, in: sessions, folder: folder)
            }.value
        }

        let diffExcerpt = CommitDiffBudgeter.budget(rawDiffParts.joined(separator: "\n"), maxTotalChars: diffBudget)
        return CommitMessageRequest(
            branch: git.status.branch,
            files: files,
            diffExcerpt: diffExcerpt,
            isAmend: amend,
            notes: notes
        )
    }
}
