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
        if label.kind == .changes { return attachment.kind == .changes }
        guard attachment.kind == label.kind, attachment.path == label.path,
              attachment.title == label.title else { return false }
        // Different selections on the same line have identical pill labels.
        return label.kind != .selection || attachment.text == snapshot().text
    }
}

extension WorkspaceWindowModel {
    /// The whole entry for the sidebar's Add to Context: a file's current text or a terminal's
    /// output, never just its selection or the name-only fallback of a diff view.
    func sidebarChatContext(_ entry: SmartEntry) async -> ChatAttachment? {
        switch entry.kind {
        case .file:
            return entry.url.flatMap(fileChatContext)
        case .terminal, .build:
            if let output = outputChatContext(entry) { return output }
            return await chatSuggestion(for: entry).capture()
        default:
            return await chatSuggestion(for: entry).capture()
        }
    }

    func chatSuggestions(for id: SmartEntry.ID, composer: ChatComposer,
                         pinned: [PinnedChatContext]) -> [ChatSuggestion] {
        let explicit = pinned.map(\.attachment) + composer.attachments
        let suggestions = area.chatContextEntries.compactMap { source -> ChatSuggestion? in
            guard source != id, let entry = entry(id: source),
                  entry.id != SmartEntry.chatLauncherID, entry.id != SmartEntry.terminalLauncherID else { return nil }
            let suggestion = chatSuggestion(for: entry)
            let hasPinnedSource = pinned.contains { pin in
                pin.source == source && (pin.attachment.kind != .selection || suggestion.label.kind != .selection)
            }
            guard !hasPinnedSource, !explicit.contains(where: suggestion.matches) else { return nil }
            return suggestion
        }
        // Give selected text first use of the model's context budget, keeping layout order otherwise.
        return suggestions.filter { $0.label.kind == .selection } + suggestions.filter { $0.label.kind != .selection }
    }

    private func chatSuggestion(for entry: SmartEntry) -> ChatSuggestion {
        let fallback = ChatAttachment(kind: .pane, title: entry.title,
                                      text: "Open pane: " + entry.title,
                                      path: entry.url.map(chatPath(for:)))
        switch entry.kind {
        case .changes:
            let label = ChatAttachment(kind: .changes, title: "Uncommitted Changes (\(git?.status.changes.count ?? 0))", text: "")
            return ChatSuggestion(id: entry.id, label: label, snapshot: { label }, loadSnapshot: {
                await self.gitChangesChatContext() ?? ChatAttachment(
                    kind: .changes, title: "Uncommitted Changes (0)", text: "No uncommitted Git changes.")
            })
        case .file:
            if let url = entry.url {
                let canonical = FileNode.canonical(url)
                if let buffer = loadedBuffer(for: url), buffer.failure == nil,
                   (fileModes[entry.id] ?? .file) == .file {
                    let path = chatPath(for: url)
                    let label = editorSelection(in: buffer, includeText: false) ?? .file("", path: path)
                    return ChatSuggestion(id: entry.id, label: label) {
                        self.editorContext(buffer) ?? fallback
                    }
                }
                if isImageChatFile(canonical), (fileModes[entry.id] ?? .file) == .file {
                    let label = ChatAttachment(kind: .image, title: canonical.lastPathComponent, text: "", path: canonical.path)
                    return ChatSuggestion(id: entry.id, label: label) {
                        self.imageChatContext(canonical) ?? fallback
                    }
                }
            }
        case .find:
            let label = findViewState.results.isEmpty ? fallback : ChatAttachment(
                kind: .findResults, title: "Find “\(findViewState.currentQuery.pattern)”", text: "")
            return ChatSuggestion(id: entry.id, label: label) { self.findChatContext() ?? fallback }
        case .problems:
            let count = problemCount
            let label = count == 0 ? fallback : ChatAttachment(
                kind: .problems, title: count == 1 ? "1 Problem" : "\(count) Problems", text: "")
            return ChatSuggestion(id: entry.id, label: label) { self.problemsChatContext() ?? fallback }
        case .terminal, .build:
            if let selection = outputSelectionChatContext(entry) {
                return ChatSuggestion(id: entry.id, label: selection) {
                    self.outputSelectionChatContext(entry) ?? selection
                }
            }
            return ChatSuggestion(id: entry.id, label: fallback) { self.outputChatContext(entry) ?? fallback }
        case .plan:
            let label = ChatAttachment(kind: .pane, title: "Plan", text: "")
            return ChatSuggestion(id: entry.id, label: label) {
                self.projectPlan.map { ChatAttachment(kind: .pane, title: "Plan", text: $0.summaryText) } ?? fallback
            }
        default:
            break
        }
        return ChatSuggestion(id: entry.id, label: fallback) { fallback }
    }
}
