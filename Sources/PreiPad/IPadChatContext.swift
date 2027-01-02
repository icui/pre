#if os(iOS)
import EditorCore
import PreHostUI
import PreWorkspaceUI
import SwiftUI

/// The iPad's side of chat context. What can be attached and how it's captured is shared with the Mac
/// (`ChatContextSource`).
extension IPadModel: ChatContextSource {
    var chatFind: FindInFilesState { findInFiles }
    var chatGuide: GuideLibrary { guide }
    var chatBranchChanges: BranchChangesState { branchChanges }
    var configurationProblems: [String] { tasksCatalog.problemMessages }
    var focusedEditorURL: URL? { activeURL.flatMap { buffers[$0] == nil ? nil : $0 } }

    /// Never the app container's path, which means nothing to an agent on a host.
    func chatPath(for url: URL) -> String { relativePath(for: url) ?? projectName ?? url.lastPathComponent }

    func chatFileMode(_ entry: SmartEntry) -> FileViewMode {
        entry.url.map(previews.contains) == true ? .preview : .file
    }

    func editorSelectionContext(_ entry: SmartEntry, includeText: Bool) -> ChatAttachment? {
        guard let url = entry.url, let range = editorSelections[url], range.length > 0, let buffer = buffers[url] else { return nil }
        let text = buffer.text as NSString
        guard NSMaxRange(range) <= text.length else { return nil }
        let lines = LineIndex(text)
        let selection = ChatAttachment.selection(includeText ? text.substring(with: range) : "", path: chatPath(for: url),
                                                 firstLine: lines.lineAndColumn(at: range.location).line,
                                                 lastLine: lines.lineAndColumn(at: NSMaxRange(range) - 1).line)
        return includeText ? selection.from(localOrigin(of: url, hasUnsavedEdits: buffer.isEdited)) : selection
    }

    func loadFileContext(_ url: URL) async -> ChatAttachment? {
        guard let root = workspace?.root, let path = relativePath(for: url) else { return nil }
        let buffer = buffers[url] ?? buffers[FileNode.canonical(url)]
        if let buffer {
            return .file(buffer.text, path: path).from(localOrigin(of: url, hasUnsavedEdits: buffer.isEdited))
        }
        let isImage = FilePreviewCatalog.builtIn.descriptor(for: url)?.id == "image"
        let attachment = await Task.detached { () -> ChatAttachment? in
            if isImage {
                return (try? CoordinatedFiles.searchData(url)).flatMap { try? ChatImages.save($0, title: url.lastPathComponent, main: root) }
            }
            if let text = try? CoordinatedFiles.read(url).text { return .file(text, path: path) }
            // Not text, such as a PDF: the agent opens it by its path.
            return (try? CoordinatedFiles.searchData(url)) == nil ? nil : .file("", path: path)
        }.value
        guard let attachment else {
            message = "Pre couldn’t read “\(url.lastPathComponent)”."
            return nil
        }
        return attachment.from(localOrigin(of: url))
    }

    func selectedOutput(_ id: SmartEntry.ID) -> String? { hostTerminals[id]?.terminalSelection ?? outputSelections[id] }

    func liveOutput(_ id: SmartEntry.ID) -> String? {
        if let terminal = hostTerminals[id] { return String(decoding: terminal.view.getTerminal().getBufferAsData(), as: UTF8.self) }
        guard taskRuns.run(id) != nil else { return nil }
        return OutputLinkDetector.stripANSI(taskOutput(for: id)?.text ?? "")
    }

    func rankedContextFiles(for draft: String) async -> [URL] {
        await WorkspaceNameIndex.shared.rankedFiles(for: draft, roots: searchRoots, gitExecutable: nil).prefix(10).map(\.fileURL)
    }

    func reportContextProblem(_ problem: String) { message = problem }

    // MARK: Selections

    /// Selected text in a task's output, or nil once nothing is.
    func noteOutputSelection(_ text: String?, in id: SmartEntry.ID) {
        guard outputSelections[id] != text else { return }
        outputSelections[id] = text
        chatSelectionChanged { $0.entry(id: id).flatMap { [weak self] in self?.outputSelectionChatContext($0) } }
    }

    /// Updates the chats in view once a selection settles, not at every step of a drag.
    func chatSelectionChanged(_ capture: @escaping (IPadModel) -> ChatAttachment?) {
        chatSelectionRefresh?.cancel()
        chatSelectionRefresh = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard let self, !Task.isCancelled else { return }
            if let selection = capture(self) { lastChatSelection = selection }
            if area.shownEntries.contains(where: { self.chats.session($0) != nil }) { objectWillChange.send() }
        }
    }

    // MARK: Attaching

    /// Pins a snapshot for the chat's next messages.
    func pin(_ attachment: ChatAttachment, to id: String, source: SmartEntry.ID? = nil) {
        chats.update(id) { $0.pinContext(attachment, source: source) }
        chatImages[id]?.removeAll { $0.id == attachment.id }
        saveChats()
    }

    /// Add to Context: pins the whole entry to the chat, or to a new one.
    func addToContext(_ entry: SmartEntry, of chatID: String?) {
        Task {
            guard let attachment = await sidebarChatContext(entry) else { return }
            let chat = chatID.flatMap { chats.session($0) } ?? addChat()
            pin(attachment, to: chat.id)
            if !area.shownEntries.contains(chat.id) { open(chat.entry) }
        }
    }
}

/// Add to Context: goes to the chat in view. With several in view, or none, it asks which.
struct IPadAddToContextButton: View {
    @EnvironmentObject private var model: IPadModel
    let entry: SmartEntry

    var body: some View {
        let shown = model.chats.active.filter { model.area.shownEntries.contains($0.id) }
        let choices = shown.isEmpty ? model.chats.active : shown
        if shown.count == 1 || choices.isEmpty {
            Button("Add to Context", systemImage: "paperclip") { model.addToContext(entry, of: shown.first?.id) }
        } else {
            Menu("Add to Context", systemImage: "paperclip") {
                ForEach(choices, id: \.id) { chat in
                    Button(chat.title) { model.addToContext(entry, of: chat.id) }
                }
                Divider()
                Button("New Chat") { model.addToContext(entry, of: nil) }
            }
        }
    }
}
#endif
