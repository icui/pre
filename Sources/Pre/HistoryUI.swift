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

/// The Changes pane's loaded commit log.
@MainActor
final class CommitHistoryState: ObservableObject {
    @Published private(set) var commits: [HistoryCommit] = []
    @Published var filePath: String?
    @Published private(set) var canLoadMoreCommits = false
    @Published private(set) var isLoadingCommits = false
    @Published private(set) var commitError: String?
    private struct Log: Equatable {
        let root: URL
        let head: String
        let path: String?
    }

    private var currentLog: Log?
    private var loadTask: Task<Void, Never>?

    var hasLoadedLog: Bool { currentLog != nil && !isLoadingCommits || !commits.isEmpty }

    func loadCommits(in window: WorkspaceWindowModel, more: Bool = false) {
        guard let git = window.git, git.status.oid != "(initial)" else {
            loadTask?.cancel()
            currentLog = nil
            commits = []
            canLoadMoreCommits = false
            isLoadingCommits = false
            commitError = nil
            return
        }
        let log = Log(root: git.root, head: git.status.oid, path: filePath)
        if more {
            guard currentLog == log, canLoadMoreCommits, !isLoadingCommits else { return }
        } else {
            guard currentLog != log || commitError != nil else { return }
            loadTask?.cancel()
            currentLog = log
            commits = []
            canLoadMoreCommits = false
        }
        commitError = nil
        guard let service = window.gitService else { return }
        let skip = commits.count, path = filePath
        isLoadingCommits = true
        loadTask = Task { [weak self] in
            let result: Result<[GitHistoryEntry], Error>
            do { result = .success(try await service.history(limit: HistoryCommit.pageSize + 1, skip: skip, path: path)) }
            catch { result = .failure(error) }
            guard !Task.isCancelled, let self else { return }
            self.isLoadingCommits = false
            switch result {
            case .success(let page):
                self.canLoadMoreCommits = page.count > HistoryCommit.pageSize
                self.commits.append(contentsOf: page.prefix(HistoryCommit.pageSize).map(HistoryCommit.init))
            case .failure(let error):
                self.commitError = error.localizedDescription
            }
        }
    }

    /// The loaded commit with `id`, so an older commit opened from Commit History keeps its subject.
    func commitEntry(_ id: SmartEntry.ID) -> SmartEntry? {
        commits.first { $0.id == id }?.entry
    }
}

extension WorkspaceWindowModel {
    /// Go › History (`⌘Y`): opens History where Navigation entries open, or focuses it where it is.
    /// `segment` selects that list first (Show All in History from a sidebar row).
    func showHistory(_ segment: HistorySegment? = nil) {
        if let segment {
            historyViewState.query = ""
            historyViewState.segment = segment
        }
        markHistoryShown()
        sidebarClose.unhide(SmartEntry.historyID)
        if let pane = area.layout.pane(containing: SmartEntry.historyID) {
            focusPane(pane)
        } else if area.popup?.entry != SmartEntry.historyID {
            open(entry(id: SmartEntry.historyID) ?? .history())
        }
    }

    /// Opens Changes with its Commit History section visible (from a sidebar commit row).
    func showCommitHistory(filePath: String? = nil) {
        commitHistoryState.filePath = filePath
        guard let changes = git?.changes else { return }
        UserDefaults.standard.set(true, forKey: "changes.showCommitHistory")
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

                CardHeaderCapsule(accessibilityLabel: "History") {
                    ForEach(HistorySegment.allCases) { segment in
                        ToolbarTextSegment(title: segment.title, isSelected: state.segment == segment,
                                           helpText: "Show past " + segment.title.lowercased()) {
                            state.segment = segment
                        }
                    }
                }

                Text(summary)
                    .font(.caption.monospacedDigit())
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
                            HistoryRow(row: row) { window.openLink(row.entry, placement: .forClick) }
                                .contextMenu {
                                    Button("Open") { window.openLink(row.entry) }
                                    Button("Open in Pane") { window.openLink(row.entry, placement: .pane) }
                                    Button("Open to the Right") { window.openLink(row.entry, placement: .split(.right)) }
                                    Divider()
                                    AddToChatAction(window: window, title: "Add to Context") { await window.sidebarChatContext(row.entry) }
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

struct CommitHistoryView: View {
    @ObservedObject var window: WorkspaceWindowModel
    @ObservedObject var state: CommitHistoryState
    @Binding var query: String

    var body: some View {
        let commits = query.isEmpty ? state.commits : state.commits.filter {
            HistoryFilter.matches(query, [$0.subject, $0.author], prefixes: [$0.hash])
        }
        return VStack(spacing: 0) {
            if let path = state.filePath {
                HStack {
                    Text(path).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Show All Commits") { state.filePath = nil }
                }.padding(.horizontal, 12)
            }
            HStack(spacing: 10) {
                PaneSearchField(placeholder: "Filter commits…", text: $query,
                                accessibilityID: "PreCommitHistoryFilter")

                Text(commits.count == state.commits.count ? "\(commits.count)" : "\(commits.count) of \(state.commits.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.paneSecondary)
                    .opacity(state.hasLoadedLog ? 1 : 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()

            if commits.isEmpty {
                emptyView
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(commits) { commit in
                            let row = historyRow(commit)
                            HistoryRow(row: row) { window.openLink(row.entry, placement: .forClick) }
                                .contextMenu {
                                    Button("Open") { window.openLink(row.entry) }
                                    Button("Open in Pane") { window.openLink(row.entry, placement: .pane) }
                                    Button("Open to the Right") { window.openLink(row.entry, placement: .split(.right)) }
                                    Divider()
                                    AddToChatAction(window: window, title: "Add to Context") { await window.sidebarChatContext(row.entry) }
                                    Divider()
                                    Button("Copy Commit Hash") {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(String(row.entry.id.dropFirst("git-commit/".count)), forType: .string)
                                    }
                                    if let gitHubURL = window.gitHubCommitURL(String(row.entry.id.dropFirst("git-commit/".count))) {
                                        Button("Open on GitHub") { window.openOnGitHub(gitHubURL) }
                                    }
                                    Divider()
                                    let hash = String(row.entry.id.dropFirst("git-commit/".count))
                                    if hash == window.git?.status.oid {
                                        Button("Undo Commit") { window.undoHeadCommit(hash) }
                                            .disabled(window.git?.operation != nil)
                                    }
                                    Button("Revert to This Commit") { window.revertToCommit(hash, subject: row.title) }
                                        .disabled(hash == window.git?.status.oid || window.git?.operation != nil)
                                    Button("New Branch from Commit…") { window.newBranchFromCommit(hash) }
                                }
                        }
                        if state.canLoadMoreCommits, query.isEmpty {
                            Button(state.isLoadingCommits ? "Loading…" : "Load More Commits") {
                                state.loadCommits(in: window, more: true)
                            }
                            .id(state.commits.last?.id)
                            .onAppear { if state.commitError == nil { state.loadCommits(in: window, more: true) } }
                            .disabled(state.isLoadingCommits)
                            .padding(8)
                        }
                    }
                    .padding(8)
                }
                .forwardReadOnlyTyping()
                .onExitCommand { window.escape() }
            }
        }
        .onAppear { state.loadCommits(in: window) }
        // A new commit, checkout or pull changes the log's head.
        .onChange(of: state.filePath) { query = ""; state.loadCommits(in: window) }
        .onChange(of: window.git?.status.oid) { state.loadCommits(in: window) }
        .onExitCommand { window.escape() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("PreCommitHistoryView")
    }

    private func historyRow(_ commit: HistoryCommit) -> HistoryRowModel {
        HistoryRowModel(entry: commit.entry, symbol: SmartEntry.Kind.commit.symbolName, title: commit.entry.title,
                        detail: String(commit.hash.prefix(8)) + " · " + commit.author, date: commit.date,
                        searchText: [], prefixes: [])
    }

    @ViewBuilder private var emptyView: some View {
        if let git = window.git, git.status.oid != "(initial)", !state.hasLoadedLog {
            Color.clear
        } else if !query.isEmpty {
            ContentUnavailableView.search(text: query)
        } else if let error = state.commitError {
            ContentUnavailableView("Can't Read Commits", systemImage: "exclamationmark.triangle",
                                   description: Text(error))
        } else {
            ContentUnavailableView("No Commits", systemImage: SmartEntry.Kind.commit.symbolName,
                                   description: Text(window.git == nil
                                                     ? "The main folder isn't a Git repository."
                                                     : "Commits appear here once the repository has some."))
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

private struct HistoryRow: View {
    @StateObject private var hover = ResultRowHoverState()
    let row: HistoryRowModel
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                EntryIconView(entry: row.entry, isInPane: false, size: 14)
                    .foregroundStyle(.paneSecondary)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.title)
                        .font(.callout)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(row.detail)
                        .font(.caption)
                        .foregroundStyle(.paneSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let date = row.date {
                    Text(date, format: .relative(presentation: .named))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.paneSecondary)
                        .help(date.formatted(date: .abbreviated, time: .shortened))
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(hover.isHovering ? Color.secondary.opacity(0.1) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover.isHovering = $0 }
        .accessibilityLabel(row.title)
        .accessibilityHint(row.detail)
    }
}
