import EditorCore
import SwiftUI

private extension TerminalHistory {
    var contextTitle: String {
        let folder = directory.lastPathComponent
        let subject = command.map { String($0.prefix(80)) + " · " + folder } ?? folder
        return subject + " · " + closed.formatted(date: .abbreviated, time: .standard)
    }
}

extension WorkspaceWindowModel {
    var chatOutputEntries: [SmartEntry] {
        terminals.entries + taskRuns.entries + terminalHistory.map(\.entry)
    }

    /// Text selected in a terminal or task view: a selection pill titled with the view's
    /// name and a very short preview, like `zsh · “swift bui…”`.
    func outputSelectionChatContext(_ entry: SmartEntry, text: String) -> ChatAttachment? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return ChatAttachment(kind: .selection, title: entry.title + " · " + ChatAttachment.preview(of: trimmed),
                              text: ChatAttachment.bounded(trimmed))
    }

    /// The live selection in a terminal or task view, if any.
    func outputSelectionChatContext(_ entry: SmartEntry) -> ChatAttachment? {
        guard let text = (terminalControllers[entry.id] ?? taskControllers[entry.id])?.view.selectedText else { return nil }
        return outputSelectionChatContext(entry, text: text)
    }

    func outputChatContext(_ entry: SmartEntry) -> ChatAttachment? {
        var title = entry.title
        let output: String
        if let controller = terminalControllers[entry.id] ?? taskControllers[entry.id] {
            output = String(decoding: controller.view.getTerminal().getBufferAsData(), as: UTF8.self)
        } else if let history = terminalHistory.first(where: { $0.id == entry.id }) {
            title = history.contextTitle
            output = history.output
        } else {
            return nil
        }
        let isBuild = taskRuns.run(entry.id) != nil
        return ChatAttachment(kind: isBuild ? .build : .terminal,
                              title: (isBuild ? "Build · " : "Terminal · ") + title,
                              text: String(output.trimmingCharacters(in: .newlines).suffix(ChatAttachment.textLimit)))
    }
}

struct AddToChatAction: View {
    let window: WorkspaceWindowModel
    var title = "Add to Chat"
    let attachment: () -> ChatAttachment?

    var body: some View {
        if window.chats.active.count > 1 {
            Menu(title) {
                ForEach(window.chats.active) { chat in
                    Button(chat.title) { attach(to: chat.id) }
                }
            }
        } else {
            Button(title) {
                attach(to: window.chats.active.first?.id)
            }
        }
    }

    private func attach(to id: SmartEntry.ID?) {
        if let attachment = attachment() { window.addChatContext(attachment, to: id) }
    }
}

@MainActor
private final class PickerState: ObservableObject {
    @Published var files: [QuickOpenFile] = []
    @Published var query = ""
    @Published var loading = true
    @Published var historyExpanded = false
}

struct ChatContextPicker: View {
    let window: WorkspaceWindowModel
    let chatID: SmartEntry.ID
    let pick: (ChatAttachment) -> Void
    let pickSkill: (AgentSkill) -> Void
    @StateObject private var state = PickerState()

    private var matchingSkills: [AgentSkill] {
        let pinned = Set((window.chats.session(chatID)?.pinnedSkills ?? []).map { $0.lowercased() })
        return window.skillCatalog.skills.filter { skill in
            guard !pinned.contains(skill.id) else { return false }
            guard !state.query.isEmpty else { return true }
            return skill.name.localizedCaseInsensitiveContains(state.query)
                || skill.description.localizedCaseInsensitiveContains(state.query)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Search files and skills", text: $state.query)
                .paneTextField()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 7) {
                    let skills = matchingSkills
                    if !skills.isEmpty {
                        Text("Skills")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        ForEach(skills) { skill in
                            Button {
                                pickSkill(skill)
                            } label: {
                                Label(skill.name, systemImage: "sparkles")
                            }
                            .help(skill.description.isEmpty ? "Attach \(skill.name) skill" : skill.description)
                        }
                        Divider()
                    }
                    if state.query.isEmpty {
                        if let selection = window.lastChatSelection {
                            Button("Selection · " + selection.title) { pick(selection) }
                        }
                        if !window.findViewState.results.isEmpty {
                            Button("Current Find Results") {
                                if let attachment = window.findChatContext() { pick(attachment) }
                            }
                        }
                        if window.problemCount > 0 {
                            Button("Current Problems") {
                                if let attachment = window.problemsChatContext() { pick(attachment) }
                            }
                        }
                        ForEach(window.terminals.entries + window.taskRuns.entries) { entry in
                            Button((window.taskRuns.run(entry.id) == nil ? "Terminal · " : "Build · ") + entry.title) {
                                if let attachment = window.outputChatContext(entry) { pick(attachment) }
                            }
                        }
                        if !window.terminalHistory.isEmpty {
                            DisclosureGroup("Terminal History (\(window.terminalHistory.count))", isExpanded: $state.historyExpanded) {
                                ForEach(window.terminalHistory) { record in
                                    Button(record.contextTitle) {
                                        if let attachment = window.outputChatContext(record.entry) { pick(attachment) }
                                    }
                                }
                            }
                        }
                        if let session = window.chats.session(chatID) {
                            ForEach(session.messages.reversed()) { message in
                                ForEach(message.attachments) { attachment in
                                    Button("Use Again · " + attachment.title) { pick(attachment) }
                                        .help(String(message.text.prefix(100)))
                                }
                            }
                        }
                        Divider()
                    }
                    let matches = state.files.filter { state.query.isEmpty || $0.path.localizedCaseInsensitiveContains(state.query) }
                    if state.loading {
                        ProgressView().controlSize(.small)
                    } else if matches.isEmpty && skills.isEmpty {
                        Text("No matching files or skills").foregroundStyle(.secondary)
                    }
                    ForEach(matches.prefix(100), id: \.url) { file in
                        Button(window.folders.references.isEmpty ? file.path : file.root.lastPathComponent + "/" + file.path) {
                            if let attachment = window.fileChatContext(file.url) { pick(attachment) }
                        }
                    }
                }
                .buttonStyle(.link)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(12)
        .frame(width: 320, height: 300)
        .task {
            let roots = [window.mainFolder].compactMap { $0 } + window.folders.references
            let scan = Task.detached(priority: .utility) {
                QuickOpenFile.collect(roots).sorted { $0.path < $1.path }
            }
            state.files = await withTaskCancellationHandler { await scan.value } onCancel: { scan.cancel() }
            state.loading = false
        }
    }
}
