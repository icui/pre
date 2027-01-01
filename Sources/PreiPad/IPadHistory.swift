#if os(iOS)
import EditorCore
import PreCore
import PreHostClient
import PreHostUI
import PreWorkspaceUI
import SwiftUI
import UIKit

extension IPadModel {
    /// Go › History (`⌘Y`): opens History where entries open, or focuses it where it is.
    /// `segment` selects that list first (Show All in History from a sidebar row).
    func showHistory(_ segment: HistorySegment? = nil, asPopup: Bool? = nil) {
        guard workspace != nil else { return }
        if let segment {
            historyViewState.query = ""
            historyViewState.segment = segment
        }
        sidebarClose.unhide(SmartEntry.historyID)
        let historyEntry = entry(id: SmartEntry.historyID) ?? .history()
        if let asPopup {
            open(historyEntry, asPopup: asPopup)
        } else if area.isLaunchingPopup {
            openFromView(historyEntry)
        } else if let pane = area.layout.pane(containing: SmartEntry.historyID) {
            if !area.popups.isEmpty {
                let dismissed = area.popups.map(\.entry)
                area.closeAllPopups()
                removeEmptyChats(dismissed)
            }
            focus(pane)
        } else if area.popup?.entry != SmartEntry.historyID {
            open(historyEntry)
        }
    }

    /// The History segment that lists `entry`, when it is a past chat or closed terminal.
    func historySegment(for entry: SmartEntry) -> HistorySegment? {
        guard workspace != nil, let segment = HistorySegment(entry) else { return nil }
        if segment == .chats, chats.session(entry.id)?.isFinished != true { return nil }
        return segment
    }

    /// Past chats, newest finished first.
    var pastChats: [ChatSession] {
        chats.sessions.filter(\.isFinished).sorted { $0.finished! > $1.finished! }
    }

    /// Asks before deleting a past chat or closed terminal for good.
    func confirmDeleteHistory(_ entry: SmartEntry) {
        deletingHistoryEntry = entry
    }

    /// Deletes a past chat or closed terminal for good.
    func deleteHistory(_ entry: SmartEntry) {
        withAnimation(reduceMotion ? nil : Motion.spring) {
            if entry.kind == .chat {
                removeChat(entry.id)
            } else {
                updateTerminalHistory(removing: entry.id)
            }
        }
        pins.remove(entry.id)
        sidebarClose.remove(entry.id)
    }

    /// Reads or updates `.pre/terminal-history.json` for the open project.
    func updateTerminalHistory(adding record: TerminalHistory? = nil, removing removedID: String? = nil,
                               titles: [String: String] = [:]) {
        guard let root = workspace?.root else { return }
        do {
            let updated = try TerminalHistory.update(
                main: root,
                adding: record,
                removing: removedID,
                titles: titles,
                limit: settings.int(for: .terminalHistoryLimit),
                keepOutOfGit: true
            )
            if updated != terminalHistory {
                let removed = Set(terminalHistory.map(\.id)).subtracting(updated.map(\.id))
                terminalHistory = updated
                if !removed.isEmpty {
                    area.prune { !removed.contains($0) }
                    pins.prune { !removed.contains($0) }
                    for id in removed {
                        recent.remove(id)
                        sidebarClose.remove(id)
                    }
                }
            }
        } catch {
            message = "Terminal history: \(error.localizedDescription)"
        }
    }

    /// Bounded chat attachment for a past chat or closed terminal row in History.
    func historyChatContext(for entry: SmartEntry) -> ChatAttachment? {
        if entry.kind == .chat, let chat = chats.session(entry.id) {
            var lines = ["Chat: \(chat.title) (\(chat.provider.displayName))"]
            for message in chat.messages.suffix(20) {
                let body = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !body.isEmpty else { continue }
                let role: String
                switch message.role {
                case .user: role = "User"
                case .assistant: role = "Assistant"
                case .notice: role = "Notice"
                case .activity, .approval: continue
                }
                lines.append("\(role): \(body)")
            }
            return ChatAttachment(kind: .pane, title: "Chat · \(chat.title)",
                                  text: ChatAttachment.bounded(lines.joined(separator: "\n\n")))
        }
        if let history = terminalHistory.first(where: { $0.id == entry.id }) {
            let folder = history.directory.lastPathComponent
            let title = "Terminal · \(history.title) · \(folder) · \(history.closed.formatted(date: .abbreviated, time: .standard))"
            let text = String(history.output.trimmingCharacters(in: .newlines).suffix(ChatAttachment.textLimit))
            return ChatAttachment(kind: .terminal, title: title, text: text)
        }
        return nil
    }

    func addHistoryToContext(_ entry: SmartEntry, of chatID: String) {
        guard let attachment = historyChatContext(for: entry) else { return }
        pin(attachment, to: chatID)
        if let chat = chats.session(chatID), !area.shownEntries.contains(chatID) { open(chat.entry) }
    }

    func newChat(withHistory entry: SmartEntry) {
        guard let attachment = historyChatContext(for: entry) else { return }
        let chat = addChat()
        pin(attachment, to: chat.id)
        open(chat.entry)
    }
}

struct IPadHistoryView: View {
    @EnvironmentObject private var model: IPadModel

    var body: some View {
        HistoryPaneView(state: model.historyViewState, pastChats: model.pastChats,
                        terminalHistory: model.terminalHistory) { entry in
            model.openLink(entry)
        } compactRowMenu: { entry in
            ContextMenuItem.button("Open", systemImage: entry.kind.symbolName) {
                model.openLink(entry)
            }
            ContextMenuItem.button("Open in Pane", systemImage: "rectangle.inset.filled") {
                model.openLink(entry, placement: .pane)
            }
            ContextMenuItem.button(EditorCommand.openRight.descriptor.title, systemImage: "rectangle.righthalf.inset.filled") {
                model.openLink(entry, placement: .split(.right))
            }
            ContextMenuItem.divider
            addToContextItem(for: entry)
            ContextMenuItem.divider
            ContextMenuItem.button("Delete…", systemImage: "trash", role: .destructive) {
                model.confirmDeleteHistory(entry)
            }
        }
    }

    private func addToContextItem(for entry: SmartEntry) -> ContextMenuItem {
        let shown = model.chats.active.filter { model.area.shownEntries.contains($0.id) }
        let choices = shown.isEmpty ? model.chats.active : shown
        if shown.count == 1, let chat = shown.first {
            return .button("Add to Context", systemImage: "paperclip") {
                model.addHistoryToContext(entry, of: chat.id)
            }
        }
        if choices.isEmpty {
            return .button("Add to Context", systemImage: "paperclip") {
                model.newChat(withHistory: entry)
            }
        }
        return .submenu("Add to Context", systemImage: "paperclip") {
            choices.map { chat in
                ContextMenuItem.button(chat.title) {
                    model.addHistoryToContext(entry, of: chat.id)
                }
            } + [
                ContextMenuItem.divider,
                ContextMenuItem.button("New Chat", systemImage: "bubble.left") {
                    model.newChat(withHistory: entry)
                }
            ]
        }
    }
}

/// A closed terminal's saved output and directory, with a button to open a new terminal on the same host.
struct IPadTerminalHistoryPane: View {
    @EnvironmentObject private var model: IPadModel
    @EnvironmentObject private var hosts: HostsModel
    let history: TerminalHistory
    @StateObject private var find = TextFindController()

    private var matchingHost: ExecutionHostProfile? {
        history.hostID.flatMap { id in hosts.list.hosts.first { $0.id == id } }
    }

    private var locationLabel: String {
        [history.hostName, history.directory.path].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(locationLabel)
                    .font(.callout)
                    .foregroundStyle(.paneSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                if let host = matchingHost {
                    Button(history.hostBranch.map { "New Terminal on \(host.name) · \($0)" } ?? "New Terminal Here") {
                        model.newHostTerminal(on: host, directory: history.hostBranch == nil ? history.directory.path : nil, branch: history.hostBranch)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .lineLimit(1)
                    .fixedSize()
                } else if let host = model.runHost {
                    Button("New Terminal on \(model.runPlace?.title ?? host.name)") {
                        model.newHostTerminal(on: host)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .lineLimit(1)
                    .fixedSize()
                } else {
                    Button("New Terminal…") {
                        model.showTerminalOptions()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .lineLimit(1)
                    .fixedSize()
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()

            if history.output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ContentUnavailableView("No Output", systemImage: SmartEntry.Kind.terminal.symbolName,
                                       description: Text("This terminal closed without saved output."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                FindPane(find, title: "Find in Terminal") {
                    TerminalHistoryOutputView(text: history.output, find: find)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }
}

private struct TerminalHistoryOutputView: UIViewRepresentable {
    let text: String
    let find: TextFindController

    func makeCoordinator() -> Coordinator { Coordinator(find) }

    func makeUIView(context: Context) -> FindTextView {
        let view = FindTextView(usingTextLayoutManager: true)
        view.delegate = context.coordinator
        find.attach(view)
        view.isEditable = false
        view.isSelectable = true
        view.backgroundColor = .clear
        view.textColor = .paneLabel
        view.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        view.textContainerInset = UIEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        view.alwaysBounceVertical = true
        return view
    }

    func updateUIView(_ view: FindTextView, context: Context) {
        if view.text != text { view.text = text }
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        let find: TextFindController
        init(_ find: TextFindController) { self.find = find }
        func textViewDidChangeSelection(_ textView: UITextView) { find.selectionDidChange() }
    }
}

/// Asks before deleting a past chat or closed terminal from History.
struct IPadDeleteHistoryModifier: ViewModifier {
    @EnvironmentObject private var model: IPadModel

    func body(content: Content) -> some View {
        content.alert(
            model.deletingHistoryEntry.map { "Delete “\($0.title)”?" } ?? "",
            isPresented: Binding(
                get: { model.deletingHistoryEntry != nil },
                set: { if !$0 { model.deletingHistoryEntry = nil } }
            ),
            presenting: model.deletingHistoryEntry
        ) { entry in
            Button("Delete", role: .destructive) { model.deleteHistory(entry) }
            Button("Cancel", role: .cancel) {}
        } message: { entry in
            Text("This deletes its saved \(entry.kind == .chat ? "transcript" : "output"). You can’t undo this.")
        }
    }
}
#endif
