import EditorCore
import Foundation
import PreHostClient
import PreWorkspaceUI

public extension ChatContextSource {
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
        return ChatAttachment(kind: .changes, title: title, text: ChatAttachment.bounded(text), origin: localOrigin())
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
        guard let session = chats.session(ref.chatID), let review = session.reviews.first(where: { $0.id == ref.reviewID }),
              let change = review.changes.first(where: { $0.path == ref.path }) else {
            return ChatAttachment(kind: .changes, title: title, text: "Run diff for \(ref.path) is unavailable.", path: ref.path)
        }
        return changeAttachment(change, title: title).from(runOrigin(session))
    }

    /// A file on a host as `mode` shows it: what the host changed in it, or its text. One without changes gives its text. Uses what an open pane loaded, else asks the host.
    func hostFileChatContext(_ ref: SmartEntry.HostFile, mode: FileViewMode, title: String) async -> ChatAttachment {
        func shownChange() -> RunFileChange? { mode == .hostChanges ? hostChanges.shownChange(for: ref) : nil }
        let host = hostProfile(ref.host), name = host?.name ?? "the host"
        if shownChange() == nil, hostChanges.readText(of: ref) == nil,
           let sync = chatBranches, let root = git?.root, let host {
            if mode == .hostChanges, let branch = ref.branch {
                if ref.place.flatMap({ hostChanges.lists[$0] }) == nil { await hostChanges.refresh(branch, sync: sync, root: root, host: host) }
                await hostChanges.load(ref.path, in: branch, sync: sync, root: root, host: host)
            }
            if shownChange() == nil, !ref.isBinaryPreview {
                await hostChanges.readFile(ref, sync: sync, root: root, host: host)
            }
        }
        // The text is read by itself, so it isn't tied to the list's snapshot.
        if let change = shownChange() {
            let list = ref.place.flatMap { hostChanges.lists[$0] }
            return changeAttachment(change, title: title)
                .from(hostOrigin(name, branch: ref.branch, detail: list.map { "uncommitted changes since \($0.baseline.prefix(7)), snapshot \($0.revision.value.prefix(7))" }))
        }
        let origin = hostOrigin(name, branch: ref.branch)
        if let text = hostChanges.readText(of: ref) {
            return ChatAttachment(kind: .changes, title: title, text: ChatAttachment.bounded("File: \(ref.path)\n\n\(text)"), path: ref.path, origin: origin)
        }
        return ChatAttachment(kind: .changes, title: title, text: "The host’s version of \(ref.path) is unavailable as text.", path: ref.path, origin: origin)
    }

    func hostFileContextTitle(_ ref: SmartEntry.HostFile, mode: FileViewMode) -> String {
        "\(mode == .hostChanges ? ref.entry.detail ?? mode.rawValue : mode.rawValue) · \((ref.path as NSString).lastPathComponent)"
    }

    /// Changes here, and those hosts have on the branch checked out here.
    var uncommittedChangeCount: Int { (git?.status.changes.count ?? 0) + checkedOutHostChanges.reduce(0) { $0 + $1.list.count } }

    private var checkedOutHostChanges: [(place: HostBranchPlace, list: HostChangeList)] {
        guard let branch = git?.checkedOutBranch else { return [] }
        return hostChanges.lists.filter { $0.key.branch == branch && $0.value.count > 0 }.map { ($0.key, $0.value) }
            .sorted { $0.place.host.uuidString < $1.place.host.uuidString }
    }

    /// Bounded summary and diff of uncommitted Git changes, or nil when clean. A host's are listed without contents.
    func gitChangesChatContext() async -> ChatAttachment? {
        guard let git, let service = gitService else { return nil }
        let changes = git.status.changes, count = uncommittedChangeCount
        guard count > 0 else { return nil }
        var text = "Branch: \(git.status.branch)"
        for (place, list) in checkedOutHostChanges {
            text += "\n\nChanged files on \(hostProfile(place.host)?.name ?? "a host") (\(list.count), since \(list.baseline.prefix(7)), contents not included):\n"
                + list.entries.prefix(30).map { "\($0.code) \($0.path) (+\($0.added) -\($0.removed))" }.joined(separator: "\n")
            if list.count > 30 { text += "\n[\(list.count - 30) more file paths omitted]" }
        }
        if !changes.isEmpty {
            let summaryLines = changes.prefix(30).map { "[\($0.index)\($0.worktree)] \($0.path)" }
            var patch = ""
            var diffProblem: String?
            do { patch = String(decoding: try await service.summary(.sinceHead).patch, as: UTF8.self) }
            catch { diffProblem = error.localizedDescription }
            let budgetedDiff = CommitDiffBudgeter.budget(patch, maxTotalChars: 6000)
            text += (checkedOutHostChanges.isEmpty ? "\n" : "\n\nOn this device:\n") + "Changed files (\(changes.count)):\n" + summaryLines.joined(separator: "\n")
            if changes.count > summaryLines.count {
                text += "\n[\(changes.count - summaryLines.count) more file paths omitted]"
            }
            text += "\n\nSnapshot captured when attached. Diff excerpt may omit files or hunks. Untracked file contents are not included; binary changes have no text diff."
            if git.head == nil { text += " Before the first commit, the diff includes staged changes only." }
            if let diffProblem { text += "\nDiff unavailable: " + diffProblem }
            if !budgetedDiff.isEmpty { text += "\n\nDiff:\n" + budgetedDiff }
        }
        return ChatAttachment(kind: .changes, title: "Uncommitted Changes (\(count))", text: ChatAttachment.bounded(text), origin: localOrigin())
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
        if let shown = hostFile(shownBy: entry) {
            return await hostFileChatContext(shown.file, mode: shown.mode, title: hostFileContextTitle(shown.file, mode: shown.mode))
        }
        guard let git, let service = gitService else {
            return ChatAttachment(kind: .changes, title: title, text: "Diff for \(entry.title) is unavailable (no Git repository).", path: entry.title)
        }

        if isBranchDiff {
            let context = branchChangesContext, state = chatBranchChanges
            if state.base(for: context.branch) == nil { await state.refresh(context) }
            guard let base = state.base(for: context.branch) else {
                return ChatAttachment(kind: .changes, title: title,
                                      text: "Branch: \(context.branch)\nFile: \(entry.title)\nNo base branch selected in Changes › Branch Changes.",
                                      path: entry.title)
            }
            let file = state.snapshot?.files.first { $0.path == entry.title }
                ?? GitBranchDiff.File(path: entry.title, status: "M")
            var text = "Branch: \(context.branch)\nBase: \(GitBranchDiff.displayName(base))\nFile: \(entry.title) [\(file.status)]"
            do {
                let patch = try await service.displayPatch(.branch(file.path, original: file.original, base: base, branch: "HEAD"))
                text += patch.isEmpty
                    ? "\n\nNo committed changes to this file since \(GitBranchDiff.displayName(base))."
                    : "\n\nDiff:\n" + CommitDiffBudgeter.budget(String(decoding: patch, as: UTF8.self), maxTotalChars: 8000)
            } catch {
                text += "\n\nDiff unavailable: " + error.localizedDescription
            }
            return ChatAttachment(kind: .changes, title: title, text: ChatAttachment.bounded(text), path: entry.title, origin: localOrigin(of: git.root.appending(path: entry.title)))
        }

        let change = git.status.changes.first { $0.path == entry.title }
        let source: GitPatchSource
        switch entry.detail {
        case "Untracked": source = .untracked(entry.title)
        case "Staged": source = .staged(entry.title, original: change?.index == "R" ? change?.original : nil)
        default: source = .unstaged(entry.title, original: change?.worktree == "R" ? change?.original : nil)
        }
        let body = await patchText(source, service)
        let text = "Branch: \(git.status.branch)\nScope: \(entry.detail ?? "Diff")\nFile: \(entry.title)\n\n\(body)"
        return ChatAttachment(kind: .changes, title: title, text: ChatAttachment.bounded(text), path: entry.title, origin: localOrigin(of: git.root.appending(path: entry.title)))
    }

    private func patchText(_ source: GitPatchSource, _ service: any GitService) async -> String {
        do {
            let patch = String(decoding: try await service.displayPatch(source).prefix(512_000), as: UTF8.self)
            guard !patch.isEmpty else { return "No differences." }
            let budgeted = CommitDiffBudgeter.budget(patch, maxTotalChars: 8000)
            return budgeted.isEmpty ? patch : budgeted
        } catch { return "Diff unavailable: " + error.localizedDescription }
    }

    /// Bounded diff for a file currently shown in a Git diff or comparison view mode.
    func fileDiffModeChatContext(_ url: URL, mode: FileViewMode) async -> ChatAttachment {
        let path = chatPath(for: url), title = "\(mode.chatContextPrefix) · \(url.lastPathComponent)"
        guard let git, let service = gitService, let change = git.change(for: url), mode != .conflicts || change.conflicted else {
            return ChatAttachment(kind: .changes, title: title, text: mode.emptyMessage, path: path)
        }
        if mode == .comparison {
            let body = await patchText(.sinceHead(change.path, original: change.original, untracked: change.worktree == "?"), service)
            let text = "Branch: \(git.status.branch)\nScope: All changes since HEAD\nFile: \(change.path)\n\n\(body)"
            return ChatAttachment(kind: .changes, title: title, text: ChatAttachment.bounded(text), path: path, origin: localOrigin(of: url))
        }
        let group: String
        switch mode {
        case .staged: group = "Staged"
        case .conflicts: group = "Conflicts"
        default: group = change.conflicted ? "Conflicts" : (change.worktree == "?" ? "Untracked" : "Unstaged")
        }
        return await gitDiffChatContext(for: SmartEntry.gitDiff(group: group, path: change.path))
    }

    // MARK: Selections, results and output

    /// Text selected in a terminal or task view: a selection pill titled with the view's
    /// name and a very short preview, like `zsh · “swift bui…”`.
    func outputSelectionChatContext(_ entry: SmartEntry, text: String) -> ChatAttachment? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return ChatAttachment(kind: .selection, title: entry.title + " · " + ChatAttachment.preview(of: trimmed),
                              text: ChatAttachment.bounded(trimmed), origin: outputOrigin(entry.id))
    }

    /// The live selection in a terminal or task view, if any.
    func outputSelectionChatContext(_ entry: SmartEntry) -> ChatAttachment? {
        selectedOutput(entry.id).flatMap { outputSelectionChatContext(entry, text: $0) }
    }

    /// The end of a terminal's or task's output. A task's starts with its command and result.
    func outputChatContext(_ entry: SmartEntry) -> ChatAttachment? {
        let run = taskRuns.run(entry.id)
        var title = entry.title
        let output: String
        if let live = liveOutput(entry.id) {
            output = live
        } else if let history = terminalHistory.first(where: { $0.id == entry.id }) {
            title = history.contextTitle
            output = history.output
        } else {
            return nil
        }
        var text = ""
        // A command can hold a whole selection, so it leaves room for the output.
        if let run { text = "Command: \(ChatAttachment.bounded(run.resolvedCommand, limit: 2000))\nStatus: \(run.contextStatus)\n\n" }
        let trimmed = output.trimmingCharacters(in: .newlines), room = ChatAttachment.textLimit - text.count
        if trimmed.count > room { text += "… (earlier output omitted)\n" }
        text += trimmed.isEmpty ? "(No output)" : String(trimmed.suffix(room))
        return ChatAttachment(kind: run != nil ? .build : .terminal, title: (run != nil ? "Build · " : "Terminal · ") + title,
                              text: text, origin: outputOrigin(entry.id))
    }

    /// The current Find in Files results (matched lines only), or nil with none.
    func findChatContext() -> ChatAttachment? {
        let state = chatFind
        guard !state.results.isEmpty else { return nil }
        return .findResults(state.currentQuery, results: state.results, wasTruncated: state.summary?.wasTruncated == true).from(localOrigin())
    }

    /// The window's Problems, or nil with none.
    func problemsChatContext() -> ChatAttachment? {
        guard contextProblemCount > 0 else { return nil }
        let places = Set(problems.runOrder.compactMap { taskRuns.run($0)?.placeTitle }).sorted().joined(separator: ", ")
        return .problems(problems.all, configurationErrors: configurationProblems).from(places.isEmpty ? localOrigin() : hostOrigin(places, branch: nil))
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
        #if os(macOS)
        if displayPath != canonical.path {
            lines.append("Full path: \(canonical.path)")
        }
        #endif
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
                              path: displayPath, origin: localOrigin(of: canonical))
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

    /// Currently viewed Pre Help topic for `.help`.
    func helpGuideChatContext() -> ChatAttachment {
        let selected = chatGuide.topics.first { $0.id == chatGuide.selection } ?? chatGuide.topics.first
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

    /// Context for a `.recentlyClosed` entry: reads its file or folder if available, otherwise summarizes metadata.
    func recentlyClosedChatContext(for entry: SmartEntry) async -> ChatAttachment {
        if let url = entry.url {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) {
                if isDir.boolValue {
                    return folderChatContext(for: entry)
                }
                if let file = await loadFileContext(url) {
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

private extension TerminalHistory {
    var contextTitle: String {
        title + " · " + directory.lastPathComponent + " · " + closed.formatted(date: .abbreviated, time: .standard)
    }
}

extension TaskRun {
    /// Says whether a build failed, for the agent and for on-device suggestions.
    var contextStatus: String {
        switch state {
        case .running: "running"
        case .exited(0): "succeeded"
        case .exited(let code): "failed with exit code \(code)"
        case .stopped: "stopped"
        }
    }
}

extension FileViewMode {
    var chatContextPrefix: String {
        switch self {
        case .comparison: "Changes"
        case .staged: "Staged"
        case .conflicts: "Conflicts"
        default: "Unstaged"
        }
    }
}
