import EditorCore
import SwiftUI

struct AddToChatAction: View {
    let window: WorkspaceWindowModel
    let attachment: () -> ChatAttachment?

    var body: some View {
        if window.chats.active.count > 1 {
            Menu("Add to Chat") {
                ForEach(window.chats.active) { chat in
                    Button(chat.title) { attach(to: chat.id) }
                }
            }
        } else {
            Button("Add to Chat") {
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
}

struct ChatContextPicker: View {
    let window: WorkspaceWindowModel
    let chatID: SmartEntry.ID
    let pick: (ChatAttachment) -> Void
    @StateObject private var state = PickerState()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Search workspace files", text: $state.query)
                .paneTextField()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 7) {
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
                    } else if matches.isEmpty {
                        Text("No matching files").foregroundStyle(.secondary)
                    }
                    ForEach(matches.prefix(100), id: \.url) { file in
                        Button(window.folders.references.isEmpty ? file.path : file.root.lastPathComponent + "/" + file.path) {
                            if let attachment = window.fileChatContext(file.url) { pick(attachment) }
                        }
                    }
                    if matches.count > 100 { Text("Type to narrow the file list").font(.caption) }
                }
                .buttonStyle(.link)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(12)
        .frame(width: 320, height: 290)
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
