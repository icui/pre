import EditorCore
import Foundation
import PreWorkspaceUI

public extension MainAreaState {
    var chatContextEntries: [SmartEntry.ID] {
        let panes = layout.leaves.map(\.entry)
        guard let popup, !panes.contains(popup.entry) else { return panes }
        return panes + [popup.entry]
    }
}

/// Shows the label immediately and captures view contents only when included.
public struct ChatSuggestion: Identifiable {
    public let id: SmartEntry.ID
    public let label: ChatAttachment
    let snapshot: () -> ChatAttachment
    var loadSnapshot: (@MainActor () async -> ChatAttachment)? = nil

    public init(id: SmartEntry.ID, label: ChatAttachment, snapshot: @escaping () -> ChatAttachment,
                loadSnapshot: (@MainActor () async -> ChatAttachment)? = nil) {
        self.id = id
        self.label = label
        self.snapshot = snapshot
        self.loadSnapshot = loadSnapshot
    }

    @MainActor public func capture() async -> ChatAttachment {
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

public extension ChatContextSource {
    /// The whole entry for the sidebar's Add to Context: a file's current text or a terminal's
    /// output, never just its selection or a name-only fallback.
    func sidebarChatContext(_ entry: SmartEntry) async -> ChatAttachment? {
        switch entry.kind {
        case .file:
            if let shown = hostFile(shownBy: entry) { return await hostFileChatContext(shown.file, mode: shown.mode, title: "Remote · \(entry.title)") }
            if let url = entry.url { return await loadFileContext(url) }
        case .terminal, .build:
            if let output = outputChatContext(entry) { return output }
            if entry.kind == .build, let task = configuredTaskChatContext(for: entry) { return task }
            reportContextProblem("Open “\(entry.title)” first, so Pre can read its output.")
            return nil
        default: break
        }
        return await chatSuggestion(for: entry)?.capture()
    }

    func chatSuggestions(for id: SmartEntry.ID, unsent: [ChatAttachment],
                         pinned: [PinnedChatContext]) -> [ChatSuggestion] {
        let explicit = pinned.map(\.attachment) + unsent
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
            let label = ChatAttachment(kind: .changes, title: "Uncommitted Changes (\(uncommittedChangeCount))", text: "")
            return ChatSuggestion(id: entry.id, label: label, snapshot: { label }, loadSnapshot: {
                if let attachment = await self.gitChangesChatContext() { return attachment }
                let branch = self.git.map { "Branch: \($0.status.branch)\n" } ?? ""
                return ChatAttachment(kind: .changes, title: "Uncommitted Changes (0)",
                                      text: branch + "No uncommitted Git changes.", origin: self.localOrigin())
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
            let label = ChatAttachment(kind: .changes, title: hostFile(shownBy: entry).map { hostFileContextTitle($0.file, mode: $0.mode) } ?? "\(prefix) · \(name)", text: "", path: entry.title)
            return ChatSuggestion(id: entry.id, label: label, snapshot: { label }, loadSnapshot: {
                await self.gitDiffChatContext(for: entry)
            })

        case .file:
            let mode = chatFileMode(entry)
            guard let url = entry.url else {
                return otherChatSuggestion(entry) ?? ChatSuggestion(id: entry.id, label: fallback) { fallback }
            }
            let canonical = FileNode.canonical(url)
            let path = chatPath(for: url)
            if let shown = hostFile(shownBy: entry) {
                let label = ChatAttachment(kind: .changes, title: "Remote · \(canonical.lastPathComponent)", text: "", path: path)
                return ChatSuggestion(id: entry.id, label: label, snapshot: { label }, loadSnapshot: {
                    await self.hostFileChatContext(shown.file, mode: shown.mode, title: label.title)
                })
            }
            if mode == .staged || mode == .unstaged || mode == .comparison || mode == .conflicts {
                let label = ChatAttachment(kind: .changes, title: "\(mode.chatContextPrefix) · \(canonical.lastPathComponent)", text: "", path: path)
                return ChatSuggestion(id: entry.id, label: label, snapshot: { label }, loadSnapshot: {
                    await self.fileDiffModeChatContext(url, mode: mode)
                })
            }
            if FilePreviewCatalog.builtIn.descriptor(for: canonical)?.id == "image" {
                let label = ChatAttachment(kind: .image, title: canonical.lastPathComponent, text: "", path: canonical.path)
                return ChatSuggestion(id: entry.id, label: label, snapshot: { label }, loadSnapshot: {
                    await self.loadFileContext(canonical) ?? fallback
                })
            }
            let selection = mode == .file ? editorSelectionContext(entry, includeText: false) : nil
            let label = selection ?? .file("", path: path)
            return ChatSuggestion(id: entry.id, label: label, snapshot: {
                self.editorSelectionContext(entry, includeText: true) ?? label
            }, loadSnapshot: {
                if selection != nil, let current = self.editorSelectionContext(entry, includeText: true) { return current }
                return await self.loadFileContext(canonical) ?? fallback
            })

        case .mainFolder, .referenceFolder, .folder:
            let label = ChatAttachment(kind: .pane, title: entry.title, text: "", path: entry.url.map(chatPath(for:)))
            return ChatSuggestion(id: entry.id, label: label) {
                self.folderChatContext(for: entry)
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

        case .find:
            let label = chatFind.results.isEmpty
                ? ChatAttachment(kind: .findResults, title: "Find", text: "")
                : ChatAttachment(kind: .findResults, title: "Find “\(chatFind.currentQuery.pattern)”", text: "")
            return ChatSuggestion(id: entry.id, label: label) {
                self.findChatContext() ?? ChatAttachment(kind: .findResults, title: "Find", text: "Find in Files: no results.")
            }

        case .problems:
            let count = contextProblemCount
            let label = count == 0
                ? ChatAttachment(kind: .problems, title: "Problems", text: "")
                : ChatAttachment(kind: .problems, title: count == 1 ? "1 Problem" : "\(count) Problems", text: "")
            return ChatSuggestion(id: entry.id, label: label) {
                self.problemsChatContext() ?? ChatAttachment(kind: .problems, title: "Problems", text: "No build or task problems.")
            }

        case .help:
            let topic = chatGuide.topics.first { $0.id == chatGuide.selection } ?? chatGuide.topics.first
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

        case .github, .worktrees, .tasksEditor, .home:
            return otherChatSuggestion(entry)

        case .popupLauncher: return nil
        case .recentlyClosed:
            return ChatSuggestion(id: entry.id, label: fallback, snapshot: { fallback }, loadSnapshot: {
                await self.recentlyClosedChatContext(for: entry)
            })
        }
    }
}
