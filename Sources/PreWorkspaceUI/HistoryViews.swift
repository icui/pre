import EditorCore
import SwiftUI

/// The History pane's segment and filter (Go › History, `⌘Y`).
@MainActor
public final class HistoryViewState: ObservableObject {
    @Published public var segment: HistorySegment = .chats
    @Published public var query = ""

    public init() {}

    public func reset() {
        query = ""
        segment = .chats
    }
}

/// Shared History pane for Mac and iPad: Chats and Terminals segments, filter field, count,
/// empty states, and rows using `HistoryRow`. Opening a row and its context menu are supplied
/// by the platform (`open`, `rowMenu` / `compactRowMenu`).
public struct HistoryPaneView<RowMenu: View>: View {
    @ObservedObject var state: HistoryViewState
    let pastChats: [ChatSession]
    let terminalHistory: [TerminalHistory]
    let open: (SmartEntry) -> Void
    let rowMenu: (SmartEntry) -> RowMenu
    let compactRowMenu: (@MainActor (SmartEntry) -> [ContextMenuItem])?

    public init(state: HistoryViewState, pastChats: [ChatSession], terminalHistory: [TerminalHistory],
                open: @escaping (SmartEntry) -> Void,
                @ViewBuilder rowMenu: @escaping (SmartEntry) -> RowMenu) {
        self.state = state
        self.pastChats = pastChats
        self.terminalHistory = terminalHistory
        self.open = open
        self.rowMenu = rowMenu
        self.compactRowMenu = nil
    }

    public init(state: HistoryViewState, pastChats: [ChatSession], terminalHistory: [TerminalHistory],
                open: @escaping (SmartEntry) -> Void,
                @ContextMenuItemsBuilder compactRowMenu: @escaping @MainActor (SmartEntry) -> [ContextMenuItem])
    where RowMenu == EmptyView {
        self.state = state
        self.pastChats = pastChats
        self.terminalHistory = terminalHistory
        self.open = open
        self.rowMenu = { _ in EmptyView() }
        self.compactRowMenu = compactRowMenu
    }

    public var body: some View {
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
                                open(row.entry)
                            }
                            .modifier(PlatformRowMenu(swiftUIMenu: { rowMenu(row.entry) },
                                                      compactMenu: compactRowMenu.map { builder in { builder(row.entry) } }))
                        }
                    }
                    .padding(8)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("PreHistoryView")
    }

    private var allRows: [HistoryRowModel] {
        switch state.segment {
        case .chats:
            return pastChats.map { chat in
                HistoryRowModel(entry: chat.entry, title: chat.title,
                                detail: chat.provider.displayName, date: chat.finished,
                                searchText: [chat.title, chat.provider.displayName])
            }
        case .terminals:
            return terminalHistory.map { history in
                let folder = history.hostID == nil
                    ? history.directory.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
                    : history.directory.path
                let place = [history.hostName, folder].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                let status = history.exitCode.map { $0 == 0 ? "exited" : "exit \($0)" }
                return HistoryRowModel(entry: history.entry, title: history.title,
                                       detail: [place, status].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "),
                                       date: history.closed,
                                       searchText: [history.title, history.command, history.hostName, folder, history.output])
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
    let title: String
    let detail: String
    let date: Date?
    let searchText: [String?]
    var prefixes: [String] = []
    var id: SmartEntry.ID { entry.id }
}
