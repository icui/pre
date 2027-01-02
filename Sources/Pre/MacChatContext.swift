import AppKit
import EditorCore
import PreHostUI
import PreWorkspaceUI
import SwiftUI

/// The Mac's side of chat context: its editors, terminals and the panes only it has.
extension WorkspaceWindowModel: ChatContextSource {
    var chatFind: FindInFilesState { findViewState }
    var chatGuide: GuideLibrary { guideLibrary }
    var chatBranchChanges: BranchChangesState { branchChangesState }
    var referenceFolders: [URL] { folders.references }
    var focusedEditorURL: URL? { activeEditorBuffer?.url }

    var chatReviewComments: [ChatReviewCommentContext] {
        gitHub.reviewThreads.map { thread in
            ChatReviewCommentContext(id: thread.id, title: "\(thread.locationLabel) · \(thread.rootComment?.author ?? "comment")",
                                     help: thread.rootComment?.body ?? "") { self.reviewCommentChatContext(thread) }
        }
    }

    func chatFileMode(_ entry: SmartEntry) -> FileViewMode { fileModes[entry.id] ?? .file }

    func editorSelectionContext(_ entry: SmartEntry, includeText: Bool) -> ChatAttachment? {
        guard let buffer = existingBuffer(for: entry), buffer.failure == nil else { return nil }
        return editorSelection(in: buffer, includeText: includeText)
    }

    func loadFileContext(_ url: URL) async -> ChatAttachment? { fileChatContext(url) }

    func selectedOutput(_ id: SmartEntry.ID) -> String? { (terminalControllers[id] ?? taskControllers[id])?.view.selectedText }

    func liveOutput(_ id: SmartEntry.ID) -> String? {
        (terminalControllers[id] ?? taskControllers[id]).map { String(decoding: $0.view.getTerminal().getBufferAsData(), as: UTF8.self) }
    }

    func reportContextProblem(_ problem: String) {
        let alert = NSAlert()
        alert.messageText = "Nothing to attach"
        alert.informativeText = problem
        if let window { alert.beginSheetModal(for: window) }
    }

    func rankedContextFiles(for draft: String) async -> [URL] {
        let env = await AppEnvironmentStore.shared.environment()
        let gitPath = ShellEnvironment.resolveExecutable(named: "git", in: env)?.path ?? "/usr/bin/git"
        return await WorkspaceNameIndex.shared.rankedFiles(for: draft, roots: searchRoots, gitExecutable: gitPath, environment: env)
            .prefix(10).map(\.fileURL)
    }

    func otherChatSuggestion(_ entry: SmartEntry) -> ChatSuggestion? {
        func pane(_ title: String, _ snapshot: @escaping () -> ChatAttachment) -> ChatSuggestion {
            ChatSuggestion(id: entry.id, label: ChatAttachment(kind: .pane, title: title, text: ""), snapshot: snapshot)
        }
        switch entry.kind {
        case .file:
            // An untitled buffer.
            guard let buffer = existingBuffer(for: entry), buffer.failure == nil else { return nil }
            let label = editorSelection(in: buffer, includeText: false) ?? .file("", path: buffer.displayName)
            return ChatSuggestion(id: entry.id, label: label) { self.editorContext(buffer) ?? label }
        case .github:
            if let pr = gitHub.pullRequest { return pane("GitHub · PR #\(pr.number)", gitHubPaneChatContext) }
            return pane(gitHub.repository.map { "GitHub · \($0.owner)/\($0.name)" } ?? "GitHub", gitHubPaneChatContext)
        case .worktrees: return pane(git.map { "Worktrees (\($0.worktrees.count))" } ?? "Worktrees", worktreesChatContext)
        case .tasksEditor: return pane("Tasks Configuration", tasksEditorChatContext)
        case .home: return pane("Home", homeChatContext)
        default: return nil
        }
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
}

enum AddToChatTarget {
    /// Attach straight to this chat; nil opens a new draft.
    case chat(SmartEntry.ID?)
    case choose([ChatSession], offerNew: Bool)
}

struct AddToChatAction: View {
    let window: WorkspaceWindowModel
    var title = "Add to Chat"
    /// When set, shows only this symbol (the title stays as the accessibility label and tooltip).
    var systemImage: String? = nil
    let attachment: @MainActor () async -> ChatAttachment?

    var body: some View {
        if let systemImage {
            // Always a plain Button so callers' button styles (hit area, hover) apply;
            // when a choice is needed, choose from a menu at the pointer.
            Button {
                switch window.addToChatTarget {
                case .chat(let id):
                    attach(to: id)
                case .choose(let chats, let offerNew):
                    let menu = NSMenu()
                    for chat in chats {
                        menu.addItem(ActionMenuItem(chat.title) { attach(to: chat.id) })
                    }
                    if offerNew {
                        menu.addItem(.separator())
                        menu.addItem(ActionMenuItem("New Chat") { attach(to: nil) })
                    }
                    menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
                }
            } label: {
                Label(title, systemImage: systemImage).labelStyle(.iconOnly)
            }
        } else {
            switch window.addToChatTarget {
            case .chat(let id):
                Button(title) { attach(to: id) }
            case .choose(let chats, let offerNew):
                Menu {
                    ForEach(chats) { chat in
                        Button(chat.title) { attach(to: chat.id) }
                    }
                    if offerNew {
                        Divider()
                        Button("New Chat") { attach(to: nil) }
                    }
                } label: {
                    Text(title)
                }
            }
        }
    }

    private func attach(to id: SmartEntry.ID?) {
        Task { @MainActor in
            if let attachment = await attachment() { window.addChatContext(attachment, to: id) }
        }
    }
}
