import EditorCore
import Foundation

extension MainAreaState {
    var chatContextEntries: [SmartEntry.ID] {
        let panes = layout.leaves.map(\.entry)
        guard let popup, !panes.contains(popup.entry) else { return panes }
        return panes + [popup.entry]
    }
}

/// Shows the label immediately and captures view contents only when included.
struct ChatSuggestion: Identifiable {
    let id: SmartEntry.ID
    let label: ChatAttachment
    let snapshot: () -> ChatAttachment
    var loadSnapshot: (@MainActor () async -> ChatAttachment)? = nil

    @MainActor func capture() async -> ChatAttachment {
        if let loadSnapshot { return await loadSnapshot() }
        return snapshot()
    }

    func matches(_ attachment: ChatAttachment) -> Bool {
        if label.kind == .changes, label.title.hasPrefix("Uncommitted Changes (") {
            return attachment.kind == .changes && attachment.title.hasPrefix("Uncommitted Changes (")
        }
        guard attachment.kind == label.kind, attachment.path == label.path,
              attachment.title == label.title else { return false }
        // Different selections on the same line have identical pill labels.
        return label.kind != .selection || attachment.text == snapshot().text
    }
}

extension WorkspaceWindowModel {
    /// The whole entry for the sidebar's Add to Context: a file's current text or a terminal's
    /// output, never just its selection or a name-only fallback.
    func sidebarChatContext(_ entry: SmartEntry) async -> ChatAttachment? {
        switch entry.kind {
        case .file:
            if let url = entry.url { return fileChatContext(url) }
            if let buffer = existingBuffer(for: entry) {
                return editorContext(buffer, wholeFileWithoutSelection: true)
            }
            return nil
        case .terminal, .build:
            if let output = outputChatContext(entry) { return output }
            if entry.kind == .build, let task = configuredTaskChatContext(for: entry) { return task }
            return await chatSuggestion(for: entry)?.capture()
        default:
            return await chatSuggestion(for: entry)?.capture()
        }
    }

    func chatSuggestions(for id: SmartEntry.ID, composer: ChatComposer,
                         pinned: [PinnedChatContext]) -> [ChatSuggestion] {
        let explicit = pinned.map(\.attachment) + composer.attachments
        let suggestions = area.chatContextEntries.compactMap { source -> ChatSuggestion? in
            guard source != id, let entry = entry(id: source),
                  entry.id != SmartEntry.chatLauncherID, entry.id != SmartEntry.terminalLauncherID else { return nil }
            guard let suggestion = chatSuggestion(for: entry) else { return nil }
            let hasPinnedSource = pinned.contains { pin in
                pin.source == source && (pin.attachment.kind != .selection || suggestion.label.kind != .selection)
            }
            guard !hasPinnedSource, !explicit.contains(where: suggestion.matches) else { return nil }
            return suggestion
        }
        // Give selected text first use of the model's context budget, keeping layout order otherwise.
        return suggestions.filter { $0.label.kind == .selection } + suggestions.filter { $0.label.kind != .selection }
    }

    private func chatSuggestion(for entry: SmartEntry) -> ChatSuggestion? {
        let fallback = ChatAttachment(kind: .pane, title: entry.title,
                                      text: "Open pane: " + entry.title,
                                      path: entry.url.map(chatPath(for:)))
        switch entry.kind {
        case .changes:
            let label = ChatAttachment(kind: .changes, title: "Uncommitted Changes (\(git?.status.changes.count ?? 0))", text: "")
            return ChatSuggestion(id: entry.id, label: label, snapshot: { label }, loadSnapshot: {
                if let attachment = await self.gitChangesChatContext() { return attachment }
                let branch = self.git.map { "Branch: \($0.status.branch)\n" } ?? ""
                return ChatAttachment(kind: .changes, title: "Uncommitted Changes (0)",
                                      text: branch + "No uncommitted Git changes.")
            })

        case .commit:
            let label = ChatAttachment(kind: .changes, title: commitContextTitle(for: entry), text: "")
            return ChatSuggestion(id: entry.id, label: label, snapshot: { label }, loadSnapshot: {
                await self.gitCommitChatContext(for: entry)
            })

        case .diff:
            if let ref = SmartEntry.parseRunDiff(entry.id) {
                let name = (ref.path as NSString).lastPathComponent
                let label = ChatAttachment(kind: .changes, title: "Run Diff · \(name)", text: "", path: ref.path)
                return ChatSuggestion(id: entry.id, label: label, snapshot: { label }, loadSnapshot: {
                    self.runDiffChatContext(for: ref)
                })
            }
            let name = (entry.title as NSString).lastPathComponent
            let isBranchDiff = entry.detail == SmartEntry.branchDiffDetail || entry.id.hasPrefix(SmartEntry.branchDiffPrefix)
            let prefix = isBranchDiff ? "Branch Diff" : (entry.detail ?? "Diff")
            let label = ChatAttachment(kind: .changes, title: "\(prefix) · \(name)", text: "", path: entry.title)
            return ChatSuggestion(id: entry.id, label: label, snapshot: { label }, loadSnapshot: {
                await self.gitDiffChatContext(for: entry)
            })

        case .file:
            let mode = fileModes[entry.id] ?? .file
            if let url = entry.url {
                let canonical = FileNode.canonical(url)
                let path = chatPath(for: url)
                if let shown = hostFile(shownBy: entry) {
                    let label = ChatAttachment(kind: .changes, title: "Remote · \(canonical.lastPathComponent)", text: "", path: path)
                    return ChatSuggestion(id: entry.id, label: label, snapshot: { label }, loadSnapshot: {
                        self.hostFileChatContext(shown.file, title: label.title)
                    })
                }
                if mode == .staged || mode == .unstaged || mode == .comparison || mode == .conflicts {
                    let prefix: String
                    switch mode {
                    case .comparison: prefix = "Changes"
                    case .staged: prefix = "Staged"
                    case .conflicts: prefix = "Conflicts"
                    default: prefix = "Unstaged"
                    }
                    let label = ChatAttachment(kind: .changes, title: "\(prefix) · \(canonical.lastPathComponent)", text: "", path: path)
                    return ChatSuggestion(id: entry.id, label: label, snapshot: { label }, loadSnapshot: {
                        await self.fileDiffModeChatContext(for: entry, mode: mode) ?? fallback
                    })
                }
                if isImageChatFile(canonical) {
                    let label = ChatAttachment(kind: .image, title: canonical.lastPathComponent, text: "", path: canonical.path)
                    return ChatSuggestion(id: entry.id, label: label) {
                        self.imageChatContext(canonical) ?? fallback
                    }
                }
                if mode == .file, let buffer = loadedBuffer(for: url), buffer.failure == nil {
                    let label = editorSelection(in: buffer, includeText: false) ?? .file("", path: path)
                    return ChatSuggestion(id: entry.id, label: label) {
                        self.editorContext(buffer) ?? fallback
                    }
                }
                let label = ChatAttachment.file("", path: path)
                return ChatSuggestion(id: entry.id, label: label) {
                    self.fileChatContext(canonical) ?? fallback
                }
            }
            if let buffer = existingBuffer(for: entry), buffer.failure == nil {
                let label = editorSelection(in: buffer, includeText: false) ?? .file("", path: buffer.displayName)
                return ChatSuggestion(id: entry.id, label: label) {
                    self.editorContext(buffer) ?? fallback
                }
            }
            return ChatSuggestion(id: entry.id, label: fallback) { fallback }

        case .mainFolder, .referenceFolder, .folder:
            let label = ChatAttachment(kind: .pane, title: entry.title, text: "", path: entry.url.map(chatPath(for:)))
            return ChatSuggestion(id: entry.id, label: label) {
                self.folderChatContext(for: entry)
            }

        case .github:
            let title: String
            if let pr = gitHub.pullRequest {
                title = "GitHub · PR #\(pr.number)"
            } else if let repo = gitHub.repository {
                title = "GitHub · \(repo.owner)/\(repo.name)"
            } else {
                title = "GitHub"
            }
            let label = ChatAttachment(kind: .pane, title: title, text: "")
            return ChatSuggestion(id: entry.id, label: label) {
                self.gitHubPaneChatContext()
            }

        case .worktrees:
            let title = git.map { "Worktrees (\($0.worktrees.count))" } ?? "Worktrees"
            let label = ChatAttachment(kind: .pane, title: title, text: "")
            return ChatSuggestion(id: entry.id, label: label) {
                self.worktreesChatContext()
            }

        case .chat:
            let label = ChatAttachment(kind: .pane, title: "Chat · \(entry.title)", text: "")
            return ChatSuggestion(id: entry.id, label: label) {
                self.chatSessionChatContext(for: entry)
            }

        case .plan:
            if let stepID = SmartEntry.parsePlanStepID(entry.id), let step = plan.document?.step(id: stepID) {
                let label = ChatAttachment(kind: .pane, title: "Step \(step.id) · \(step.title)", text: "")
                return ChatSuggestion(id: entry.id, label: label) {
                    let details = [
                        "Step \(step.id): \(step.title) (\(step.status.displayName))",
                        step.instruction.isEmpty ? nil : "Instruction:\n\(step.instruction)",
                        step.completionCheck.isEmpty ? nil : "Completion check:\n\(step.completionCheck)",
                        step.notes.isEmpty ? nil : "Notes:\n\(step.notes)"
                    ].compactMap { $0 }.joined(separator: "\n\n")
                    return ChatAttachment(kind: .pane, title: "Step \(step.id) · \(step.title)", text: details)
                }
            }
            let label = ChatAttachment(kind: .pane, title: "Plan", text: "")
            return ChatSuggestion(id: entry.id, label: label) {
                self.plan.document.map { ChatAttachment(kind: .pane, title: "Plan", text: $0.summaryText) }
                    ?? ChatAttachment(kind: .pane, title: "Plan", text: "No project plan in this workspace.")
            }

        case .terminal:
            if let selection = outputSelectionChatContext(entry) {
                return ChatSuggestion(id: entry.id, label: selection) {
                    self.outputSelectionChatContext(entry) ?? selection
                }
            }
            let label = ChatAttachment(kind: .terminal, title: "Terminal · \(entry.title)", text: "")
            return ChatSuggestion(id: entry.id, label: label) {
                self.outputChatContext(entry) ?? fallback
            }

        case .build:
            if let selection = outputSelectionChatContext(entry) {
                return ChatSuggestion(id: entry.id, label: selection) {
                    self.outputSelectionChatContext(entry) ?? selection
                }
            }
            let label = ChatAttachment(kind: .build, title: "Build · \(entry.title)", text: "")
            return ChatSuggestion(id: entry.id, label: label) {
                self.outputChatContext(entry) ?? self.configuredTaskChatContext(for: entry) ?? fallback
            }

        case .tasksEditor:
            let label = ChatAttachment(kind: .pane, title: "Tasks Configuration", text: "")
            return ChatSuggestion(id: entry.id, label: label) {
                self.tasksEditorChatContext()
            }

        case .find:
            let label = findViewState.results.isEmpty
                ? ChatAttachment(kind: .findResults, title: "Find", text: "")
                : ChatAttachment(kind: .findResults, title: "Find “\(findViewState.currentQuery.pattern)”", text: "")
            return ChatSuggestion(id: entry.id, label: label) {
                self.findChatContext() ?? ChatAttachment(kind: .findResults, title: "Find", text: "Find in Files: no results.")
            }

        case .problems:
            let count = problemCount
            let label = count == 0
                ? ChatAttachment(kind: .problems, title: "Problems", text: "")
                : ChatAttachment(kind: .problems, title: count == 1 ? "1 Problem" : "\(count) Problems", text: "")
            return ChatSuggestion(id: entry.id, label: label) {
                self.problemsChatContext() ?? ChatAttachment(kind: .problems, title: "Problems", text: "No build or task problems.")
            }

        case .help:
            let topic = guideLibrary.topics.first { $0.id == guideLibrary.selection } ?? guideLibrary.topics.first
            let title = topic.map { "Help · \($0.title)" } ?? "Pre Help"
            let label = ChatAttachment(kind: .helpTopic, title: title, text: "")
            return ChatSuggestion(id: entry.id, label: label) {
                self.helpGuideChatContext()
            }

        case .history:
            let label = ChatAttachment(kind: .pane, title: "History", text: "")
            return ChatSuggestion(id: entry.id, label: label) {
                self.historyChatContext()
            }

        case .settings:
            let label = ChatAttachment(kind: .pane, title: "Settings", text: "")
            return ChatSuggestion(id: entry.id, label: label) {
                self.settingsChatContext()
            }

        case .home:
            let label = ChatAttachment(kind: .pane, title: "Home", text: "")
            return ChatSuggestion(id: entry.id, label: label) {
                self.homeChatContext()
            }

        case .popupLauncher: return nil
        case .recentlyClosed:
            return ChatSuggestion(id: entry.id, label: fallback) {
                self.recentlyClosedChatContext(for: entry)
            }
        }
    }
}
