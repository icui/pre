import AppKit
import EditorCore
import PreWorkspaceUI
import SwiftUI

/// The History pane's segment and filter (Go › History, `⌘Y`).
@MainActor
final class HistoryViewState: ObservableObject {
    @Published var segment: HistorySegment = .chats
    @Published var query = ""

    func reset() {
        query = ""
        segment = .chats
    }
}

extension WorkspaceWindowModel {
    /// Go › History (`⌘Y`, `⌥⌘Y` for popup): opens History where Navigation entries open, or focuses it where it is.
    /// `segment` selects that list first (Show All in History from a sidebar row).
    func showHistory(_ segment: HistorySegment? = nil, asPopup: Bool? = nil) {
        if let segment {
            historyViewState.query = ""
            historyViewState.segment = segment
        }
        markHistoryShown()
        sidebarClose.unhide(SmartEntry.historyID)
        if let asPopup {
            open(entry(id: SmartEntry.historyID) ?? .history(), asPopup: asPopup)
        } else if let pane = area.layout.pane(containing: SmartEntry.historyID) {
            focusPane(pane)
        } else if area.popup?.entry != SmartEntry.historyID {
            open(entry(id: SmartEntry.historyID) ?? .history())
        }
    }

    /// Opens Changes with its Commit History section visible (from a sidebar commit row).
    func showCommitHistory(filePath: String? = nil) {
        commitHistoryState.filePath = filePath
        guard let changes = git?.changes else { return }
        UserDefaults.standard.set(true, forKey: ChangesLayoutKeys.showsHistory)
        sidebarClose.unhide(changes.id)
        if let pane = area.layout.pane(containing: changes.id) {
            focusPane(pane)
        } else if area.popup?.entry != changes.id {
            open(changes)
        }
    }

    /// The History segment that lists `entry`, when it is a past chat or closed terminal.
    func historySegment(for entry: SmartEntry) -> HistorySegment? {
        guard mainFolder != nil, let segment = HistorySegment(entry) else { return nil }
        if segment == .chats, chats.session(entry.id)?.isFinished != true { return nil }
        return segment
    }

    /// Deletes a past chat or closed terminal for good, asking first.
    func confirmDeleteHistory(_ entry: SmartEntry) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Delete “\(entry.title)”?"
        alert.informativeText = "This deletes its saved \(entry.kind == .chat ? "transcript" : "output"). You can’t undo this."
        alert.addButton(withTitle: "Delete").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        let delete = { [weak self] in
            guard let self else { return }
            withAnimation(Motion.spring) {
                if entry.kind == .chat { self.removeChat(entry.id) } else { self.updateTerminalHistory(removing: entry.id) }
            }
            self.sidebarPins.remove(entry.id)
            self.sidebarClose.remove(entry.id)
        }
        if let window {
            alert.beginSheetModal(for: window) { if $0 == .alertFirstButtonReturn { delete() } }
        } else if alert.runModal() == .alertFirstButtonReturn {
            delete()
        }
    }

    /// Past chats, newest finished first.
    var pastChats: [ChatSession] {
        chats.sessions.filter(\.isFinished).sorted { $0.finished! > $1.finished! }
    }
}

struct HistoryView: View {
    @ObservedObject var window: WorkspaceWindowModel
    @ObservedObject var state: HistoryViewState

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                PaneSearchField(placeholder: "Filter \(state.segment.title.lowercased())…", text: $state.query,
                                accessibilityID: "PreHistoryFilter")
                    .frame(minWidth: 60)

                let picker = Picker("History", selection: $state.segment) {
                    ForEach(HistorySegment.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                ViewThatFits(in: .horizontal) {
                    picker.pickerStyle(.tabs).fixedSize()
                    picker.pickerStyle(.menu).fixedSize()
                }
                .layoutPriority(1)

                Text(summary)
                    .font(.caption.monospacedDigit())
                    .fixedSize()
                    .foregroundStyle(.paneSecondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()

            if rows.isEmpty {
                emptyView
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(rows) { row in
                            HistoryRow(entry: row.entry, title: row.title, detail: row.detail, date: row.date) {
                                window.openLink(row.entry, placement: .forClick)
                            }
                                .contextMenu {
                                    Button("Open") { window.openLink(row.entry) }
                                    Button("Open in Pane") { window.openLink(row.entry, placement: .pane) }
                                    Button("Open to the Right") { window.openLink(row.entry, placement: .split(.right)) }
                                    Divider()
                                    AddToChatAction(window: window, title: "Add to Context") { await window.sidebarChatContext(row.entry) }
                                    Divider()
                                    Button("Delete…", role: .destructive) { window.confirmDeleteHistory(row.entry) }
                                }
                        }
                    }
                    .padding(8)
                }
                .forwardReadOnlyTyping()
                .onExitCommand { window.escape() }
            }
        }
        .onExitCommand { window.escape() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("PreHistoryView")
    }

    private var allRows: [HistoryRowModel] {
        switch state.segment {
        case .chats:
            return window.pastChats.map { chat in
                HistoryRowModel(entry: chat.entry, symbol: SmartEntry.Kind.chat.symbolName, title: chat.title,
                                detail: chat.provider.displayName, date: chat.finished,
                                searchText: [chat.title, chat.provider.displayName])
            }
        case .terminals:
            return window.terminalHistory.map { history in
                let folder = history.directory.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
                let status = history.exitCode.map { $0 == 0 ? "exited" : "exit \($0)" }
                return HistoryRowModel(entry: history.entry, symbol: SmartEntry.Kind.terminal.symbolName, title: history.title,
                                       detail: [folder, status].compactMap { $0 }.joined(separator: " · "), date: history.closed,
                                       searchText: [history.title, history.command, folder, history.output])
            }
        }
    }

    private var rows: [HistoryRowModel] {
        allRows.filter { HistoryFilter.matches(state.query, $0.searchText, prefixes: $0.prefixes) }
    }

    private var summary: String {
        let all = allRows.count
        let shown = rows.count
        return shown == all ? "\(all)" : "\(shown) of \(all)"
    }

    @ViewBuilder private var emptyView: some View {
        if !state.query.isEmpty {
            ContentUnavailableView.search(text: state.query)
        } else {
            switch state.segment {
            case .chats:
                ContentUnavailableView("No Past Chats", systemImage: SmartEntry.Kind.chat.symbolName,
                                       description: Text("Finished chats appear here."))
            case .terminals:
                ContentUnavailableView("No Closed Terminals", systemImage: SmartEntry.Kind.terminal.symbolName,
                                       description: Text("Closed terminals appear here with their output."))
            }
        }
    }
}

private struct HistoryRowModel: Identifiable {
    let entry: SmartEntry
    let symbol: String
    let title: String
    let detail: String
    let date: Date?
    let searchText: [String?]
    var prefixes: [String] = []
    var id: SmartEntry.ID { entry.id }
}
