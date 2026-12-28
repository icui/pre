import EditorCore
import SwiftUI

/// The Changes pane's loaded commit log, paged through `GitService.history`.
@MainActor
public final class CommitHistoryState: ObservableObject {
    @Published public private(set) var commits: [HistoryCommit] = []
    @Published public var filePath: String?
    @Published public private(set) var canLoadMoreCommits = false
    @Published public private(set) var isLoadingCommits = false
    @Published public private(set) var commitError: String?
    private struct Log: Equatable {
        let root: URL
        let head: String
        let path: String?
    }

    private var currentLog: Log?
    private var loadTask: Task<Void, Never>?

    public init() {}

    public var hasLoadedLog: Bool { currentLog != nil && !isLoadingCommits || !commits.isEmpty }

    /// Loads the first page for `git`'s HEAD (again only when HEAD or the file changed, or after
    /// an error), or the next page with `more`.
    public func loadCommits(git: GitWorkspace?, service: (any GitService)?, more: Bool = false) {
        guard let git, git.status.oid != "(initial)" else {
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
        guard let service else { return }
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
    public func commitEntry(_ id: SmartEntry.ID) -> SmartEntry? {
        commits.first { $0.id == id }?.entry
    }
}

/// Commit History: a filter, the loaded commits newest first and Load More. Opening a row and
/// its context menu are the platform's (`open`, `rowMenu`).
public struct CommitHistoryView<RowMenu: View>: View {
    @ObservedObject var state: CommitHistoryState
    let git: GitWorkspace?
    let service: (any GitService)?
    @Binding var query: String
    let open: (SmartEntry) -> Void
    let rowMenu: (HistoryCommit) -> RowMenu
    let compactRowMenu: (@MainActor (HistoryCommit) -> [ContextMenuItem])?

    public init(state: CommitHistoryState, git: GitWorkspace?, service: (any GitService)?, query: Binding<String>,
                open: @escaping (SmartEntry) -> Void,
                @ViewBuilder rowMenu: @escaping (HistoryCommit) -> RowMenu) {
        self.state = state
        self.git = git
        self.service = service
        self._query = query
        self.open = open
        self.rowMenu = rowMenu
        self.compactRowMenu = nil
    }

    public init(state: CommitHistoryState, git: GitWorkspace?, service: (any GitService)?, query: Binding<String>,
                open: @escaping (SmartEntry) -> Void,
                @ContextMenuItemsBuilder compactRowMenu: @escaping @MainActor (HistoryCommit) -> [ContextMenuItem])
    where RowMenu == EmptyView {
        self.state = state
        self.git = git
        self.service = service
        self._query = query
        self.open = open
        self.rowMenu = { _ in EmptyView() }
        self.compactRowMenu = compactRowMenu
    }

    public var body: some View {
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
                            HistoryRow(entry: commit.entry, title: commit.entry.title,
                                       detail: String(commit.hash.prefix(8)) + " · " + commit.author,
                                       date: commit.date) { open(commit.entry) }
                                .modifier(PlatformRowMenu(swiftUIMenu: { rowMenu(commit) },
                                                          compactMenu: compactRowMenu.map { builder in { builder(commit) } }))
                        }
                        if state.canLoadMoreCommits, query.isEmpty {
                            Button(state.isLoadingCommits ? "Loading…" : "Load More Commits") {
                                state.loadCommits(git: git, service: service, more: true)
                            }
                            .id(state.commits.last?.id)
                            .onAppear { if state.commitError == nil { state.loadCommits(git: git, service: service, more: true) } }
                            .disabled(state.isLoadingCommits)
                            .padding(8)
                        }
                    }
                    .padding(8)
                }
            }
        }
        .onAppear { state.loadCommits(git: git, service: service) }
        // A new commit, checkout or pull changes the log's head.
        .onChange(of: state.filePath) { query = ""; state.loadCommits(git: git, service: service) }
        .onChange(of: git?.status.oid) { state.loadCommits(git: git, service: service) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("PreCommitHistoryView")
    }

    @ViewBuilder private var emptyView: some View {
        if let git, git.status.oid != "(initial)", !state.hasLoadedLog {
            Color.clear
        } else if !query.isEmpty {
            ContentUnavailableView.search(text: query)
        } else if let error = state.commitError {
            ContentUnavailableView("Can't Read Commits", systemImage: "exclamationmark.triangle",
                                   description: Text(error))
        } else {
            ContentUnavailableView("No Commits", systemImage: SmartEntry.Kind.commit.symbolName,
                                   description: Text(git == nil
                                                     ? "The main folder isn't a Git repository."
                                                     : "Commits appear here once the repository has some."))
        }
    }
}

/// One row of History or Commit History: the entry's icon, title, detail and relative date.
public struct HistoryRow: View {
    private final class Hover: ObservableObject {
        @Published var isHovering = false
    }

    @StateObject private var hover = Hover()
    let entry: SmartEntry
    let title: String
    let detail: String
    let date: Date?
    let open: () -> Void

    public init(entry: SmartEntry, title: String, detail: String, date: Date?, open: @escaping () -> Void) {
        self.entry = entry
        self.title = title
        self.detail = detail
        self.date = date
        self.open = open
    }

    public var body: some View {
        Button(action: open) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                EntryIconView(entry: entry, isInPane: false, size: 14)
                    .foregroundStyle(.paneSecondary)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.callout)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.paneSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let date {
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
        .accessibilityLabel(title)
        .accessibilityHint(detail)
    }
}

/// Plain search field used at the top of main-area panes (Problems, Settings, History), matching the
/// Find in Files query row: 13 pt secondary magnifier, 13 pt primary text, no fill, tertiary clear button.
public struct PaneSearchField: View {
    let placeholder: String
    @Binding var text: String
    var accessibilityID: String?

    public init(placeholder: String, text: Binding<String>, accessibilityID: String? = nil) {
        self.placeholder = placeholder
        self._text = text
        self.accessibilityID = accessibilityID
    }

    public var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13))
                .foregroundStyle(.paneSecondary)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .frame(maxWidth: .infinity, minHeight: 22, maxHeight: 22)
                .accessibilityIdentifier(accessibilityID ?? "")
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.paneTertiary)
                }
                .buttonStyle(.plain)
                .help("Clear Filter")
                .accessibilityLabel("Clear filter")
            }
        }
    }
}
