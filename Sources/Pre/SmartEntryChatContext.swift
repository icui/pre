import EditorCore
import Foundation
import PreHostUI

extension WorkspaceWindowModel {
    /// Bounded metadata, file stat, and diff for a Git commit entry (`git-commit/<hash>`).
    func gitCommitChatContext(for entry: SmartEntry) async -> ChatAttachment {
        let hash = String(entry.id.dropFirst("git-commit/".count))
        let shortHash = String(hash.prefix(7))
        let title = commitContextTitle(for: entry, shortHash: shortHash)
        guard let service = gitService, [40, 64].contains(hash.count), hash.allSatisfy(\.isHexDigit) else {
            return ChatAttachment(kind: .changes, title: title, text: "Commit \(entry.title) is unavailable (no Git repository).")
        }
        var text: String
        do {
            let detail = try await service.commitDetail(hash)
            text = "Commit: \(detail.id)\nAuthor: \(detail.author)\nDate: \(detail.date.formatted(.iso8601))\n\n\(detail.message)"
        } catch {
            text = "Commit: \(hash)\nSummary unavailable: \(error.localizedDescription)"
        }
        text += "\n\nSnapshot captured when attached. Diff excerpt may omit files or hunks; binary changes have no text diff."
        do {
            let summary = try await service.summary(.commit(hash))
            let files = summary.files.prefix(30).map { file in
                "\(file.status) \(file.path)" + (file.original.map { " (from \($0))" } ?? "")
            }
            text += "\n\nFiles (\(summary.files.count)):\n" + files.joined(separator: "\n")
            if summary.files.count > files.count { text += "\n[\(summary.files.count - files.count) more file paths omitted]" }
            let budgetedDiff = CommitDiffBudgeter.budget(String(decoding: summary.patch, as: UTF8.self), maxTotalChars: 6000)
            if !budgetedDiff.isEmpty {
                text += "\n\nDiff:\n" + budgetedDiff
            }
        } catch {
            text += "\nDiff unavailable: " + error.localizedDescription
        }
        return ChatAttachment(kind: .changes, title: title, text: ChatAttachment.bounded(text))
    }

    func commitContextTitle(for entry: SmartEntry, shortHash: String? = nil) -> String {
        let short = shortHash ?? String(entry.id.dropFirst("git-commit/".count).prefix(7))
        if short.isEmpty || entry.title.hasPrefix(short) {
            return "Commit \(entry.title)"
        }
        return "Commit \(short) · \(entry.title)"
    }

    /// Bounded diff for a chat run's `RunFileChange` popup/pane.
    func runDiffChatContext(for ref: SmartEntry.RunDiffRef) -> ChatAttachment {
        let name = (ref.path as NSString).lastPathComponent
        let title = "Run Diff · \(name)"
        guard let review = chats.session(ref.chatID)?.reviews.first(where: { $0.id == ref.reviewID }),
              let change = review.changes.first(where: { $0.path == ref.path }) else {
            return ChatAttachment(kind: .changes, title: title, text: "Run diff for \(ref.path) is unavailable.", path: ref.path)
        }
        return changeAttachment(change, title: title)
    }

    /// What a host changed in a file, or the text of one it didn't, as the open pane last loaded it.
    func hostFileChatContext(_ ref: SmartEntry.RemoteDiff, title: String) -> ChatAttachment {
        guard let change = remoteChangesState.cachedChange(for: ref) else {
            if let root = git?.root, let text = remoteChangesState.readText(of: ref, root: root) {
                let host = ExecutionHostsModel.shared.list.hosts.first { $0.id == ref.host }?.name ?? "the host"
                let branch = ref.worktree.flatMap { hostSync.status(of: $0, root: root, host: ref.host)?.branch?.name }.map { " (worktree on branch \($0))" } ?? ""
                return ChatAttachment(kind: .changes, title: title, text: ChatAttachment.bounded("File on \(host)\(branch): \(ref.path)\n\n\(text)"), path: ref.path)
            }
            return ChatAttachment(kind: .changes, title: title, text: "Remote diff for \(ref.path) is unavailable.", path: ref.path)
        }
        return changeAttachment(change, title: title)
    }

    private func changeAttachment(_ change: RunFileChange, title: String) -> ChatAttachment {
        var text = "File: \(change.path) (\(change.kind.rawValue))"
        if !change.hasDiff {
            text += "\n\nBinary or over 1 MB; diff unavailable."
        } else if change.hunks.isEmpty {
            text += "\n\nNo textual differences."
        } else {
            let raw = change.hunks.map(\.text).joined(separator: "\n")
            text += "\n\nDiff:\n" + CommitDiffBudgeter.budget(raw, maxTotalChars: 8000)
        }
        return ChatAttachment(kind: .changes, title: title, text: text, path: change.path)
    }

    /// Bounded diff for a `.diff` smart entry (working-tree diff or branch diff).
    func gitDiffChatContext(for entry: SmartEntry) async -> ChatAttachment {
        let name = (entry.title as NSString).lastPathComponent
        let isBranchDiff = entry.detail == SmartEntry.branchDiffDetail || entry.id.hasPrefix(SmartEntry.branchDiffPrefix)
        let labelPrefix = isBranchDiff ? "Branch Diff" : (entry.detail ?? "Diff")
        let title = "\(labelPrefix) · \(name)"
        guard let git else {
            return ChatAttachment(kind: .changes, title: title, text: "Diff for \(entry.title) is unavailable (no Git repository).", path: entry.title)
        }

        if let ref = SmartEntry.RemoteDiff(entry.id) {
            return hostFileChatContext(ref, title: title)
        }

        if isBranchDiff {
            let worktree = SmartEntry.branchDiffWorktree(entry.id)
            let context = branchChangesContext.showing(worktree), state = branchChangesState.state(for: worktree)
            if state.base(for: context.branch) == nil { await state.refresh(context) }
            guard worktree == nil || context.target != nil, let base = state.base(for: context.branch) else {
                return ChatAttachment(kind: .changes, title: title,
                                      text: "Branch: \(context.branch)\nFile: \(entry.title)\nNo base branch selected in Changes › Branch Changes.",
                                      path: entry.title)
            }
            let file = state.snapshot?.files.first { $0.path == entry.title }
                ?? GitBranchDiff.File(path: entry.title, status: "M")
            var text = "Branch: \(context.branch)\nBase: \(GitBranchDiff.displayName(base))\nFile: \(entry.title) [\(file.status)]"
            do {
                let patch = try await hostGit(at: git.root).displayPatch(.branch(file.path, original: file.original, base: base, branch: context.tip))
                text += patch.isEmpty
                    ? "\n\nNo committed changes to this file since \(GitBranchDiff.displayName(base))."
                    : "\n\nDiff:\n" + CommitDiffBudgeter.budget(String(decoding: patch, as: UTF8.self), maxTotalChars: 8000)
            } catch {
                text += "\n\nDiff unavailable: " + error.localizedDescription
            }
            return ChatAttachment(kind: .changes, title: title, text: ChatAttachment.bounded(text), path: entry.title)
        }

        let (patchText, _) = await patch(entry, in: git)
        let budgeted = CommitDiffBudgeter.budget(patchText, maxTotalChars: 8000)
        let body = budgeted.isEmpty ? patchText : budgeted
        let text = "Branch: \(git.status.branch)\nScope: \(entry.detail ?? "Diff")\nFile: \(entry.title)\n\n\(body)"
        return ChatAttachment(kind: .changes, title: title, text: ChatAttachment.bounded(text), path: entry.title)
    }

    /// Bounded diff for a `.file` entry currently shown in a Git diff or comparison view mode.
    func fileDiffModeChatContext(for entry: SmartEntry, mode: FileViewMode) async -> ChatAttachment? {
        guard let url = entry.url else { return nil }
        let path = chatPath(for: url)
        let prefix: String
        switch mode {
        case .comparison: prefix = "Changes"
        case .staged: prefix = "Staged"
        case .conflicts: prefix = "Conflicts"
        default: prefix = "Unstaged"
        }
        guard let git, let change = change(for: entry), (mode != .conflicts || change.conflicted) else {
            return ChatAttachment(kind: .changes, title: "\(prefix) · \(url.lastPathComponent)",
                                  text: mode.emptyMessage, path: path)
        }
        if mode == .comparison {
            let patchText = await filePatch(change, in: git)
            let budgeted = CommitDiffBudgeter.budget(patchText, maxTotalChars: 8000)
            let body = budgeted.isEmpty ? patchText : budgeted
            let text = "Branch: \(git.status.branch)\nScope: All changes since HEAD\nFile: \(change.path)\n\n\(body)"
            return ChatAttachment(kind: .changes, title: "Changes · \(url.lastPathComponent)",
                                  text: ChatAttachment.bounded(text), path: path)
        }
        let group: String
        switch mode {
        case .staged: group = "Staged"
        case .conflicts: group = "Conflicts"
        default: group = change.conflicted ? "Conflicts" : (change.worktree == "?" ? "Untracked" : "Unstaged")
        }
        let diffEntry = SmartEntry.gitDiff(group: group, path: change.path)
        return await gitDiffChatContext(for: diffEntry)
    }

    /// Folder path, role, and bounded top-level listing for `.mainFolder`, `.referenceFolder`, and `.folder`.
    func folderChatContext(for entry: SmartEntry) -> ChatAttachment {
        let role: String
        switch entry.kind {
        case .mainFolder: role = "Main folder"
        case .referenceFolder: role = "Reference folder"
        default: role = "Folder"
        }
        guard let url = entry.url else {
            return ChatAttachment(kind: .pane, title: entry.title, text: "\(role): \(entry.title)")
        }
        let canonical = FileNode.canonical(url)
        let displayPath = chatPath(for: canonical)
        var lines: [String] = ["\(role): \(displayPath)"]
        if displayPath != canonical.path {
            lines.append("Full path: \(canonical.path)")
        }
        if let items = try? FileManager.default.contentsOfDirectory(
            at: canonical,
            includingPropertiesForKeys: [.isDirectoryKey, .isHiddenKey],
            options: [.skipsHiddenFiles]
        ) {
            let sorted = items.sorted { lhs, rhs in
                let lDir = (try? lhs.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                let rDir = (try? rhs.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                if lDir != rDir { return lDir && !rDir }
                return lhs.lastPathComponent.localizedStandardCompare(rhs.lastPathComponent) == .orderedAscending
            }
            let maxItems = 100
            lines.append("")
            if sorted.isEmpty {
                lines.append("(Empty folder)")
            } else {
                lines.append("Top-level contents (\(sorted.count)):")
                for item in sorted.prefix(maxItems) {
                    let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                    lines.append("- \(item.lastPathComponent)\(isDir ? "/" : "")")
                }
                if sorted.count > maxItems {
                    lines.append("[\(sorted.count - maxItems) more items omitted]")
                }
            }
        }
        return ChatAttachment(kind: .pane, title: entry.title,
                              text: ChatAttachment.bounded(lines.joined(separator: "\n")),
                              path: displayPath)
    }

    /// Summary of the GitHub pane: repository, current PR (with checks and comments), and loaded PR/issue lists.
    func gitHubPaneChatContext() -> ChatAttachment {
        let gh = gitHub
        let title: String
        if let pr = gh.pullRequest {
            title = "GitHub · PR #\(pr.number)"
        } else if let repo = gh.repository {
            title = "GitHub · \(repo.owner)/\(repo.name)"
        } else {
            title = "GitHub"
        }

        var lines: [String] = []
        if let repo = gh.repository {
            lines.append("Repository: \(repo.owner)/\(repo.name) (\(repo.webURL.absoluteString))")
        } else {
            lines.append("No GitHub repository configured for this workspace.")
            return ChatAttachment(kind: .pane, title: title, text: lines.joined(separator: "\n"))
        }
        if !gh.branch.isEmpty {
            lines.append("Branch: \(gh.branch)")
        }
        lines.append("Active view: \(gitHubViewState.segment.title)")
        if let error = gh.error, !error.isEmpty {
            lines.append("Status error: \(error)")
        }

        if let pr = gh.pullRequest {
            lines.append("")
            lines.append("Current Pull Request: #\(pr.number) \(pr.title)")
            lines.append("State: \(pr.stateTitle)\(pr.isDraft ? " (Draft)" : "") · \(pr.baseRefName) ← \(pr.headRefName)")
            if let author = pr.author { lines.append("Author: @\(author)") }
            lines.append("URL: \(pr.url.absoluteString)")
            if pr.checks.total > 0 {
                lines.append("Checks: \(pr.checks.summary)")
                let failing = pr.checks.items.filter { $0.result == .failed }
                for check in failing.prefix(10) {
                    let detail = check.detail.isEmpty ? "" : " — \(check.detail)"
                    lines.append("  - Failed: \(check.name)\(detail)")
                }
            }
            if !pr.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                lines.append("")
                lines.append("Description:")
                lines.append(String(pr.body.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1500)))
            }
            let unresolved = gh.reviewThreads.filter { !$0.isResolved }
            if !unresolved.isEmpty {
                lines.append("")
                lines.append("Unresolved review threads (\(unresolved.count)):")
                for thread in unresolved.prefix(15) {
                    let author = thread.rootComment?.author ?? "reviewer"
                    let body = (thread.rootComment?.body ?? "")
                        .replacingOccurrences(of: "\n", with: " ")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    lines.append("- \(thread.locationLabel) (@\(author)): \(String(body.prefix(240)))")
                }
                if unresolved.count > 15 {
                    lines.append("[\(unresolved.count - 15) more unresolved threads omitted]")
                }
            }
            if !gh.conversationComments.isEmpty {
                lines.append("")
                lines.append("Conversation comments (\(gh.conversationComments.count)):")
                for comment in gh.conversationComments.suffix(10) {
                    let body = comment.body
                        .replacingOccurrences(of: "\n", with: " ")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let review = comment.reviewStateTitle.map { " [\($0)]" } ?? ""
                    lines.append("- @\(comment.author)\(review): \(String(body.prefix(240)))")
                }
            }
        } else if gh.pullRequestLoaded {
            lines.append("")
            lines.append("No pull request for branch \(gh.branch).")
        }

        let lists = gitHubLists.repository == gh.repository ? gitHubLists : GitHubListsState()
        if !lists.pullRequests.isEmpty {
            lines.append("")
            lines.append("Open Pull Requests (\(lists.pullRequests.count)):")
            for pr in lists.pullRequests.prefix(20) {
                let author = pr.author.map { " by @\($0)" } ?? ""
                let draft = pr.isDraft ? " [Draft]" : ""
                lines.append("- #\(pr.number)\(draft) \(pr.title) (\(pr.baseRefName) ← \(pr.headRefName))\(author)")
            }
            if lists.pullRequests.count > 20 {
                lines.append("[\(lists.pullRequests.count - 20) more pull requests omitted]")
            }
        }
        if !lists.issues.isEmpty {
            lines.append("")
            lines.append("Open Issues (\(lists.issues.count)):")
            for issue in lists.issues.prefix(20) {
                let labels = issue.labels.isEmpty ? "" : " [\(issue.labels.map(\.name).joined(separator: ", "))]"
                lines.append("- #\(issue.number) \(issue.title)\(labels)")
            }
            if lists.issues.count > 20 {
                lines.append("[\(lists.issues.count - 20) more issues omitted]")
            }
        }

        return ChatAttachment(kind: .pane, title: title, text: ChatAttachment.bounded(lines.joined(separator: "\n")))
    }

    /// Summary of Git worktrees in the workspace.
    func worktreesChatContext() -> ChatAttachment {
        guard let git else {
            return ChatAttachment(kind: .pane, title: "Worktrees", text: "No Git repository open.")
        }
        let worktrees = git.worktrees
        let title = "Worktrees (\(worktrees.count))"
        var lines: [String] = ["Repository root: \(git.root.path)", "Worktrees (\(worktrees.count)):"]
        for wt in worktrees {
            var tags: [String] = []
            if wt.isMain { tags.append("main") }
            if let mainFolder, wt.matches(folder: mainFolder) { tags.append("current window") }
            if let count = git.worktreeChangeCounts[wt.path], count > 0 {
                tags.append("\(count) uncommitted \(count == 1 ? "change" : "changes")")
            }
            if let locked = wt.lockedReason {
                tags.append(locked.isEmpty ? "locked" : "locked: \(locked)")
            }
            if let prunable = wt.prunableReason {
                tags.append(prunable.isEmpty ? "prunable" : "prunable: \(prunable)")
            }
            let suffix = tags.isEmpty ? "" : " [\(tags.joined(separator: ", "))]"
            lines.append("- \(wt.path) · \(wt.displayRef)\(suffix)")
        }
        return ChatAttachment(kind: .pane, title: title, text: ChatAttachment.bounded(lines.joined(separator: "\n")))
    }

    /// Bounded transcript summary for another `.chat` smart entry.
    func chatSessionChatContext(for entry: SmartEntry) -> ChatAttachment {
        let title = "Chat · \(entry.title)"
        guard let session = chats.session(entry.id) else {
            return ChatAttachment(kind: .pane, title: title, text: "Chat: \(entry.title) (no messages).")
        }
        var header: [String] = [
            "Chat: \(session.title)",
            "Provider: \(session.provider.displayName) · Permission: \(session.permission.displayName)"
        ]
        if let stepID = session.stepID {
            header.append("Linked plan step: \(stepID)")
        }
        let status = session.isRunning ? "Running" : (session.isFinished ? "Finished" : "Active")
        header.append("Status: \(status)")

        let conversation = session.messages.filter { $0.role.isConversation && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if conversation.isEmpty {
            header.append("")
            header.append("(No messages yet)")
            return ChatAttachment(kind: .pane, title: title, text: header.joined(separator: "\n"))
        }

        let headerText = header.joined(separator: "\n") + "\n\n"
        let budget = max(1000, ChatAttachment.textLimit - headerText.count - 120)
        var included: [String] = []
        var used = 0
        for message in conversation.reversed() {
            let role = message.role == .user ? "User" : "Assistant"
            let snippet = "\(role):\n\(message.text.trimmingCharacters(in: .whitespacesAndNewlines))"
            if used + snippet.count + 2 > budget, !included.isEmpty {
                break
            }
            included.append(snippet)
            used += snippet.count + 2
        }
        included.reverse()
        let omitted = conversation.count - included.count
        var body = headerText
        if omitted > 0 {
            body += "[\(omitted) earlier \(omitted == 1 ? "message" : "messages") omitted]\n\n"
        }
        body += included.joined(separator: "\n\n")
        return ChatAttachment(kind: .pane, title: title, text: ChatAttachment.bounded(body))
    }

    /// Task definition context for an idle configured `.build` entry that has no run output yet.
    func configuredTaskChatContext(for entry: SmartEntry) -> ChatAttachment? {
        guard let task = configuredTask(for: entry.id) else { return nil }
        var lines: [String] = [
            "Configured task: \(task.label)",
            "Source: \(task.source.displayName)",
            "Command: \(task.commandPreview)",
            "Shell: \(task.shell ? "yes" : "no")"
        ]
        if let cwd = task.cwd, !cwd.isEmpty {
            lines.append("Working directory: \(cwd)")
        }
        if !task.env.isEmpty {
            lines.append("Environment keys: \(task.env.keys.sorted().joined(separator: ", "))")
        }
        lines.append("Status: Not run yet in this session.")
        return ChatAttachment(kind: .build, title: "Build · \(task.label)", text: lines.joined(separator: "\n"))
    }

    /// Summary of workspace and global tasks configuration for `.tasksEditor`.
    func tasksEditorChatContext() -> ChatAttachment {
        var lines: [String] = ["Tasks Configuration"]
        if let url = workspaceTasksURL {
            lines.append("Workspace tasks file: \(chatPath(for: url))\(tasksCatalog.workspace.fileExists ? "" : " (not created yet)")")
        }
        if !tasksCatalog.workspace.tasks.isEmpty {
            lines.append("")
            lines.append("Workspace tasks (\(tasksCatalog.workspace.tasks.count)):")
            for task in tasksCatalog.workspace.tasks {
                let cwd = task.cwd.map { " (cwd: \($0))" } ?? ""
                lines.append("- \(task.label): `\(task.commandPreview)`\(cwd)")
            }
        }
        if !tasksCatalog.global.tasks.isEmpty {
            lines.append("")
            lines.append("Global tasks (\(tasksCatalog.global.tasks.count)):")
            for task in tasksCatalog.global.tasks {
                let cwd = task.cwd.map { " (cwd: \($0))" } ?? ""
                lines.append("- \(task.label): `\(task.commandPreview)`\(cwd)")
            }
        }
        if !tasksCatalog.detected.isEmpty {
            lines.append("")
            lines.append("Detected from build files (\(tasksCatalog.detected.count)):")
            for task in tasksCatalog.detected {
                lines.append("- `\(task.commandPreview)`")
            }
        }
        if tasksCatalog.workspace.tasks.isEmpty && tasksCatalog.global.tasks.isEmpty && tasksCatalog.detected.isEmpty {
            lines.append("")
            lines.append("No tasks configured yet.")
        }
        let problems = tasksCatalog.problemMessages
        if !problems.isEmpty {
            lines.append("")
            lines.append("Configuration issues (\(problems.count)):")
            for message in problems {
                lines.append("- \(message)")
            }
        }
        return ChatAttachment(kind: .pane, title: "Tasks Configuration", text: ChatAttachment.bounded(lines.joined(separator: "\n")))
    }

    /// Currently viewed Pre Help topic for `.help`.
    func helpGuideChatContext() -> ChatAttachment {
        let selected = guideLibrary.topics.first { $0.id == guideLibrary.selection } ?? guideLibrary.topics.first
        guard let topic = selected else {
            return ChatAttachment(kind: .helpTopic, title: "Pre Help", text: "Pre Help is unavailable.")
        }
        let content = (try? String(contentsOf: topic.id, encoding: .utf8)) ?? topic.headings.joined(separator: "\n")
        return ChatAttachment(kind: .helpTopic, title: "Help · \(topic.title)", text: ChatAttachment.bounded(content))
    }

    /// Summary of finished chats and closed terminals for `.history`.
    func historyChatContext() -> ChatAttachment {
        var lines: [String] = ["History (active tab: \(historyViewState.segment.rawValue))"]
        if !pastChats.isEmpty {
            lines.append("")
            lines.append("Finished chats (\(pastChats.count)):")
            for chat in pastChats.prefix(20) {
                let date = chat.finished?.formatted(date: .abbreviated, time: .shortened) ?? ""
                let suffix = date.isEmpty ? "" : " · \(date)"
                lines.append("- \(chat.title) (\(chat.provider.displayName)\(suffix))")
            }
            if pastChats.count > 20 {
                lines.append("[\(pastChats.count - 20) more chats omitted]")
            }
        }
        if !terminalHistory.isEmpty {
            lines.append("")
            lines.append("Closed terminals (\(terminalHistory.count)):")
            for record in terminalHistory.prefix(20) {
                let status = record.exitCode.map { $0 == 0 ? "exit 0" : "exit \($0)" } ?? "closed"
                let folder = record.directory.lastPathComponent
                lines.append("- \(record.title) · \(folder) (\(status))")
            }
            if terminalHistory.count > 20 {
                lines.append("[\(terminalHistory.count - 20) more terminals omitted]")
            }
        }
        if pastChats.isEmpty && terminalHistory.isEmpty {
            lines.append("")
            lines.append("No finished chats or closed terminals.")
        }
        return ChatAttachment(kind: .pane, title: "History", text: ChatAttachment.bounded(lines.joined(separator: "\n")))
    }

    /// Non-default workspace and global settings summary for `.settings`.
    func settingsChatContext() -> ChatAttachment {
        var lines: [String] = ["Settings (non-default overrides)"]
        if !settings.global.values.isEmpty {
            lines.append("")
            lines.append("Global settings:")
            if let data = try? JSONC.encodeObject(settings.global.values),
               let json = String(data: data, encoding: .utf8) {
                lines.append(json.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
        if let workspace = settings.workspace, !workspace.values.isEmpty {
            lines.append("")
            lines.append("Workspace settings (.pre/settings.json):")
            if let data = try? JSONC.encodeObject(workspace.values),
               let json = String(data: data, encoding: .utf8) {
                lines.append(json.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
        if settings.global.values.isEmpty && (settings.workspace?.values.isEmpty ?? true) {
            lines.append("")
            lines.append("All settings are at their defaults.")
        }
        let diagnostics = settings.global.diagnostics + (settings.workspace?.diagnostics ?? [])
        if !diagnostics.isEmpty {
            lines.append("")
            lines.append("Diagnostics (\(diagnostics.count)):")
            for diag in diagnostics.prefix(20) {
                lines.append("- \(diag.formatted)")
            }
        }
        return ChatAttachment(kind: .pane, title: "Settings", text: ChatAttachment.bounded(lines.joined(separator: "\n")))
    }

    /// Workspace folders and recent projects summary for `.home`.
    func homeChatContext() -> ChatAttachment {
        var lines: [String] = ["Workspace Home"]
        if let mainFolder {
            lines.append("Main folder: \(mainFolder.path)")
        } else {
            lines.append("Main folder: None")
        }
        if !folders.references.isEmpty {
            lines.append("Reference folders:")
            for ref in folders.references {
                lines.append("- \(ref.path)")
            }
        }
        let recents = WorkspaceRegistry.shared.recents.urls
        if !recents.isEmpty {
            lines.append("")
            lines.append("Recent projects (\(recents.count)):")
            for url in recents.prefix(15) {
                lines.append("- \(url.lastPathComponent) (\(url.path))")
            }
        }
        return ChatAttachment(kind: .pane, title: "Home", text: ChatAttachment.bounded(lines.joined(separator: "\n")))
    }

    /// Context for a `.recentlyClosed` entry: reads its file or folder if available, otherwise summarizes metadata.
    func recentlyClosedChatContext(for entry: SmartEntry) -> ChatAttachment {
        if let url = entry.url {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) {
                if isDir.boolValue {
                    return folderChatContext(for: entry)
                }
                if let file = fileChatContext(url) {
                    return file
                }
            }
        }
        let detail = entry.detail.map { " (\($0))" } ?? ""
        return ChatAttachment(kind: .pane, title: entry.title,
                              text: "Recently closed: \(entry.title)\(detail)",
                              path: entry.url.map(chatPath(for:)))
    }
}
