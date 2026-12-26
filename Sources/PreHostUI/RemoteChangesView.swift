import EditorCore
import PreCore
import PreHostClient
import PreWorkspaceUI
import SwiftUI

/// The Changes pane, with Remote Changes when a host has a synced copy of the repository at `root`.
public struct HostChangesLayout<Working: View, Branch: View, History: View>: View {
    private let sync: HostSync?
    private let remote: RemoteChangesContext
    private let working: Working
    private let branch: Branch
    private let history: History

    public init(sync: HostSync?, remote: RemoteChangesContext, @ViewBuilder workingChanges: () -> Working,
                @ViewBuilder branchChanges: () -> Branch, @ViewBuilder history: () -> History) {
        self.sync = sync
        self.remote = remote
        working = workingChanges()
        branch = branchChanges()
        self.history = history()
    }

    public var body: some View {
        if let sync {
            Synced(sync: sync, layout: self)
        } else {
            layout(remote: nil)
        }
    }

    private func layout(remote: RemoteChangesList?) -> some View {
        GitChangesLayout(workingChanges: { working }, branchChanges: { branch }, remoteChanges: remote, history: { history })
    }

    private struct Synced: View {
        @ObservedObject var sync: HostSync
        let layout: HostChangesLayout

        var body: some View {
            let hosts = sync.hostsWithSyncedFolder(root: layout.remote.root)
            layout.layout(remote: hosts.isEmpty ? nil : RemoteChangesList(sync: sync, context: layout.remote, hosts: hosts))
        }
    }
}

/// What Remote Changes reads from its window.
public struct RemoteChangesContext {
    let root: URL
    /// Where the workspace's work runs, shown first.
    let chosenHost: UUID?
    /// Changes with every local Git refresh, after which files here may differ.
    let localRevision: Int
    let drafts: () -> [String: Data]
    let onApply: () -> Void
    /// Kept by the window, so a message and choices outlive the pane.
    let state: RemoteChangesState
    let service: (any GitService)?
    /// Commits the files at these paths through `service`, also when the window has another project open by then. The window shows what went wrong under Working Changes too.
    let commit: (any GitService, Set<String>, String) async -> CommitResult

    public enum CommitResult: Sendable { case made(String), failed(String) }

    public init(root: URL, chosenHost: UUID?, localRevision: Int, state: RemoteChangesState, service: (any GitService)?,
                drafts: @escaping () -> [String: Data], onApply: @escaping () -> Void,
                commit: @escaping (any GitService, Set<String>, String) async -> CommitResult) {
        self.state = state
        self.service = service
        self.commit = commit
        self.root = root
        self.chosenHost = chosenHost
        self.localRevision = localRevision
        self.drafts = drafts
        self.onApply = onApply
    }
}

/// What one host's synced folder changed: the list first, and each file's contents once it's opened
/// or selected.
@MainActor
public final class RemoteChangesState: ObservableObject {
    public init() {}

    private struct Target {
        let sync: HostSync
        let root: URL
        let host: ExecutionHostProfile
        let source: HostWorktreeSource
        let project: Identity<Workspace>
    }

    @Published private(set) var list: HostChangeList?
    /// Files with something left to retrieve, and those that can't be.
    @Published private(set) var entries: [HostChangeList.Entry] = []
    @Published private(set) var omitted: [WorktreeChanges.Omission] = []
    /// Loaded files that can be compared, by path.
    @Published private(set) var items: [String: ChangeRetrieval.Item] = [:]
    @Published private(set) var loading: Set<String> = []
    @Published private(set) var selected: Set<String> = []
    @Published private(set) var expanded: Set<String> = []
    @Published private(set) var isRefreshing = false
    @Published private(set) var isApplying = false
    @Published private(set) var problem: String?
    /// Why the last Apply or Commit didn't finish. The sync after it refreshes the list, which mustn't hide this,
    /// so it stays until it's dismissed or tried again.
    @Published var failure: String?
    @Published var message = ""
    /// The commit last made from here.
    @Published private(set) var committed: String?
    /// What else a commit would take in, while the person is asked.
    @Published var commitQuestion: String?

    private var target: Target?
    private var folder: ManagedWorktreeStatus?
    private var files: [String: WorktreeChanges.File] = [:]
    /// Files that may hold secrets, chosen with Copy Anyway.
    private var approved: Set<String> = []
    /// Reasons found only by reading a file.
    private var unreadable: [String: WorktreeChanges.Omission.Reason] = [:]
    private var review: ChangeRetrieval?
    /// Raised by whatever makes answers still on their way out of date.
    private var generation = 0
    /// What the window asked to show while files were being applied, perhaps another project's.
    private var next: (sync: HostSync, root: URL, host: ExecutionHostProfile, drafts: () -> [String: Data])?

    func isLoaded(_ path: String) -> Bool { files[path] != nil }

    /// Read the list again. Loaded contents and choices stay for files that are the same as before.
    func refresh(_ sync: HostSync, root: URL, host: ExecutionHostProfile, drafts: @escaping () -> [String: Data]) async {
        guard !isApplying else { return next = (sync, root, host, drafts) }
        generation += 1
        let current = generation
        if target?.root != root || target?.host.id != host.id || target?.sync !== sync { clear() }
        isRefreshing = true
        defer { if current == generation { isRefreshing = false } }
        do {
            let (source, project) = try sync.changesSource(root: root, host: host)
            let target = Target(sync: sync, root: root, host: host, source: source, project: project)
            self.target = target
            let (folder, list) = try await source.changeList()
            let key = Self.key(project, folder), storage = sync.retrievalFolder
            let remaining = await Task.detached { ChangeRetrieval.remaining(list, root: root, key: key, storage: storage) }.value
            guard current == generation, !Task.isCancelled else { return }
            show(remaining, of: list, in: folder)
            problem = nil
            await compare(drafts())
            await load(expanded.subtracting(files.keys), drafts: drafts)
        } catch {
            guard current == generation, !Task.isCancelled else { return }
            problem = error.localizedDescription
        }
    }

    private func clear() {
        (list, folder, review, problem) = (nil, nil, nil, nil)
        (entries, omitted, items, files, unreadable) = ([], [], [:], [:], [:])
        (loading, selected, expanded, approved) = ([], [], [], [])
        (message, committed, commitQuestion, failure) = ("", nil, nil, nil)
    }

    private func show(_ remaining: [HostChangeList.Entry], of list: HostChangeList, in folder: ManagedWorktreeStatus) {
        let known = Dictionary(uniqueKeysWithValues: (self.list?.entries ?? []).map { ($0.path, $0) })
        let same = Set(remaining.filter { known[$0.path] == $0 }.map(\.path))
        files = files.filter { same.contains($0.key) }
        items = items.filter { same.contains($0.key) }
        unreadable = unreadable.filter { same.contains($0.key) }
        approved.formIntersection(same)
        selected.formIntersection(same)
        self.list = list
        self.folder = folder
        loading = []
        arrange(remaining)
        expanded.formIntersection(entries.map(\.path))
    }

    /// Splits `remaining` by whether each file can be retrieved.
    private func arrange(_ remaining: [HostChangeList.Entry]) {
        var entries: [HostChangeList.Entry] = [], omitted: [WorktreeChanges.Omission] = []
        for entry in remaining {
            let reason = unreadable[entry.path] ?? entry.omission
            if let reason, !(reason.canCopyAnyway && approved.contains(entry.path)) {
                omitted.append(.init(path: entry.path, reason: reason))
            } else { entries.append(entry) }
        }
        self.entries = entries
        self.omitted = omitted
    }

    private static func key(_ project: Identity<Workspace>, _ folder: ManagedWorktreeStatus) -> String { "\(project.value)/\(folder.id)" }

    /// Compare what's loaded with the files here as they are now.
    func compare(_ drafts: [String: Data]) async {
        guard let target, let list, let folder else { return }
        var result = WorktreeChanges(baseline: list.baseline, revision: list.revision.value)
        result.files = files
        let current = generation, approved = approved, root = target.root, storage = target.sync.retrievalFolder
        let key = Self.key(target.project, folder), position = folder.uses.count, compared = result
        do {
            let review = try await Task.detached(priority: .userInitiated) {
                try ChangeRetrieval(result: compared, root: root, drafts: drafts, key: key, position: position, offersTheirs: true,
                                    approved: approved, isPartial: true, storage: storage)
            }.value
            // Something loaded meanwhile compares again itself.
            guard current == generation, files == compared.files else { return }
            let fresh = Dictionary(uniqueKeysWithValues: review.items.map { ($0.id, $0) })
            // A choice made before a conflict showed isn't a choice to discard the version here.
            selected = selected.filter { path in
                guard let item = fresh[path] else { return false }
                return item.warning == nil && (item.caution == nil || items[path]?.caution != nil)
            }
            self.review = review
            items = fresh
        } catch {
            if current == generation { problem = error.localizedDescription }
        }
    }

    /// Fetch `paths`, then select the ones in `selecting` that don't discard anything here.
    private func load(_ paths: Set<String>, selecting: Set<String> = [], drafts: () -> [String: Data]) async {
        let wanted = paths.subtracting(files.keys).subtracting(loading)
        guard let target, let list, let folder, !wanted.isEmpty else { return }
        let current = generation
        loading.formUnion(wanted)
        do {
            let result = try await target.source.contents(of: wanted, in: list, folder: folder.id, approved: approved)
            guard current == generation else { return }
            loading.subtract(wanted)
            files.merge(result.files) { $1 }
            // Over the limit says nothing about the file: it fits in another request.
            let waiting = result.omitted.count { $0.reason == .overLimit }
            for file in result.omitted where file.reason != .overLimit {
                unreadable[file.path] = file.reason
                approved.remove(file.path)
            }
            if !result.omitted.isEmpty {
                let held = omitted.map(\.path) + entries.map(\.path)
                arrange(list.entries.filter { Set(held).contains($0.path) })
                expanded.subtract(result.omitted.map(\.path))
            }
            if waiting > 0 {
                problem = "\(waiting) more \(waiting == 1 ? "file is" : "files are") over the limit for one retrieval. Apply these first, or choose Select All again to add more."
            }
            await compare(drafts())
            guard current == generation else { return }
            for path in selecting {
                guard let item = items[path] else { continue }
                if item.warning == nil, item.caution == nil { selected.insert(path) } else { expanded.insert(path) }
            }
        } catch {
            guard current == generation else { return }
            loading.subtract(wanted)
            expanded.subtract(wanted)
            problem = error.localizedDescription
        }
    }

    // MARK: Actions

    func setExpanded(_ path: String, _ isExpanded: Bool, drafts: () -> [String: Data]) async {
        if isExpanded { expanded.insert(path) } else { expanded.remove(path) }
        if isExpanded { await load([path], drafts: drafts) }
    }

    func setSelected(_ path: String, _ isSelected: Bool, drafts: () -> [String: Data]) async {
        guard isSelected else { return _ = selected.remove(path) }
        if let item = items[path] {
            if item.warning == nil { selected.insert(path) }
        } else { await load([path], selecting: [path], drafts: drafts) }
    }

    /// Files whose local edits would be discarded are chosen one by one.
    private var selectable: Set<String> {
        Set(entries.map(\.path).filter { path in
            guard files[path] != nil else { return true }
            return items[path].map { $0.warning == nil && $0.caution == nil } ?? false
        })
    }

    var selectsAll: Bool { !selectable.isEmpty && selectable.isSubset(of: selected) }
    var canSelectAll: Bool { selectable.count > 1 }

    func toggleAll(drafts: () -> [String: Data]) async {
        if selectsAll { return selected = [] }
        let all = selectable
        selected.formUnion(all.intersection(items.keys))
        await load(all, selecting: all, drafts: drafts)
    }

    func copyAnyway(_ path: String, drafts: () -> [String: Data]) async {
        guard let list else { return }
        approved.insert(path)
        unreadable[path] = nil
        let shown = Set(entries.map(\.path) + omitted.map(\.path))
        arrange(list.entries.filter { shown.contains($0.path) })
        await load([path], selecting: [path], drafts: drafts)
    }

    /// Write the selected files here, if the host still has the versions that were shown.
    func apply(drafts: @escaping () -> [String: Data], onApply: () -> Void) async {
        await write(drafts: drafts, onApply: onApply)
    }

    var canCommit: Bool { !selected.isEmpty && !GitCommit.isBlank(message) }

    /// Write the selected files here and commit them. Asks first if that takes in more than what the host changed.
    func commit(_ context: RemoteChangesContext, confirmed: Bool = false) async {
        guard canCommit, !isApplying, let service = context.service else { return }
        commitQuestion = nil
        do {
            let status = try await service.status()
            guard !status.changes.contains(where: \.conflicted), try await service.operation() == nil else {
                throw GitServiceError.refused("Finish the merge, rebase or cherry-pick under Working Changes first.")
            }
            if !confirmed, let question = question(status) { return commitQuestion = question }
        } catch { return failure = error.localizedDescription }
        let message = message
        await write(drafts: context.drafts, onApply: context.onApply) { [self] paths in
            switch await context.commit(service, paths, message) {
            case .made(let hash):
                committed = hash
                if self.message == message { self.message = "" }
                return nil
            case .failed(let reason):
                return "The files were applied but not committed. Finish under Working Changes. \(reason)"
            }
        }
    }

    private func question(_ status: GitStatus) -> String? {
        func names(_ paths: [String]) -> String {
            paths.sorted().prefix(5).joined(separator: ", ") + (paths.count > 5 ? " and \(paths.count - 5) more" : "")
        }
        // Where the host's version replaces the one here, no local edits are left to commit.
        let edited = status.changes.filter { selected.contains($0.path) && items[$0.path]?.caution == nil }.map(\.path)
        let staged = status.changes.filter { !selected.contains($0.path) && $0.index != "." && $0.index != "?" }.map(\.path)
        let reasons = Dictionary(uniqueKeysWithValues: (list?.entries ?? []).map { ($0.path, $0.omission) })
        let secret = selected.filter { approved.contains($0) || reasons[$0] == .secretName }
        var parts: [String] = []
        if !edited.isEmpty { parts.append("Your own uncommitted edits to these files are included: \(names(edited)).") }
        if !staged.isEmpty { parts.append("Changes you already staged are included: \(names(staged)).") }
        if !secret.isEmpty { parts.append("These files may hold secrets: \(names(Array(secret))).") }
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }

    /// `then` runs once every selected file is written, before they sync back, and returns what went wrong.
    private func write(drafts: @escaping () -> [String: Data], onApply: () -> Void, then: ((Set<String>) async -> String?)? = nil) async {
        guard let target, let list, let review, !selected.isEmpty, !isApplying else { return }
        isApplying = true
        problem = nil
        self.failure = nil
        committed = nil
        // Loads still on their way would change what's being applied.
        generation += 1
        loading = []
        isRefreshing = false
        var applied: [String: String] = [:]
        var failure: String?
        do {
            let latest = try await target.source.changeList().list
            let now = Dictionary(uniqueKeysWithValues: latest.entries.map { ($0.path, $0) })
            let shown = Dictionary(uniqueKeysWithValues: list.entries.map { ($0.path, $0) })
            guard latest.baseline == list.baseline, selected.allSatisfy({ now[$0] != nil && now[$0] == shown[$0] }) else {
                throw GitSnapshot.Failure.refused("Files changed on \(target.host.name). Check them and apply again.")
            }
            try review.apply(selected, latest: review.result, drafts: drafts()) { applied[$0] = $1 }
        } catch { failure = error.localizedDescription }
        // A failure partway can leave some files written.
        if !applied.isEmpty {
            selected.subtract(applied.keys)
            onApply()
            if failure == nil, let then { failure = await then(Set(applied.keys)) }
            let sync = target.sync, files = applied
            Task { await sync.noteRetrieved(files, for: target.root, from: target.host) }
        }
        isApplying = false
        let shown = next ?? (target.sync, target.root, target.host, drafts)
        next = nil
        await refresh(shown.sync, root: shown.root, host: shown.host, drafts: shown.drafts)
        if shown.root == target.root { self.failure = failure }
    }
}

/// Remote Changes beside Working Changes.
struct RemoteChangesList: View {
    @ObservedObject var sync: HostSync
    let context: RemoteChangesContext
    let hosts: [ExecutionHostProfile]
    @ObservedObject private var state: RemoteChangesState
    @FocusState private var isMessageFocused: Bool
    @State private var pickedHost: UUID?

    init(sync: HostSync, context: RemoteChangesContext, hosts: [ExecutionHostProfile]) {
        self.sync = sync
        self.context = context
        self.hosts = hosts
        state = context.state
    }

    private var host: ExecutionHostProfile {
        hosts.first { $0.id == pickedHost } ?? hosts.first { $0.id == context.chosenHost } ?? hosts[0]
    }

    /// Read again after every sync, which a chat's turn ends with, and after a task.
    private struct RefreshKey: Hashable {
        let root: URL
        let host: UUID
        let synced: Date?
        let changes: String?
        let workEnded: Int
    }

    var body: some View {
        let host = host, record = sync.record(root: context.root, host: host.id)
        VStack(spacing: 0) {
            List {
                Group {
                    header(host)
                    if let failure = state.failure {
                        HStack(alignment: .firstTextBaseline) {
                            Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                            Spacer()
                            Button("Dismiss") { state.failure = nil }.buttonStyle(.borderless)
                        }
                    }
                    if let problem = state.problem {
                        Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                    }
                    if let committed = state.committed {
                        Label("Committed \(String(committed.prefix(7))).", systemImage: "checkmark.circle").foregroundStyle(.paneSecondary)
                    }
                    if let head = record.changes?.head {
                        Label("Syncing is paused. \(head)", systemImage: "pause.circle").foregroundStyle(.orange)
                    }
                    files
                    omittedFiles
                }
                .listRowBackground(Color.clear)
            }
            #if os(iOS)
            .listStyle(.plain)
            #endif
            .scrollContentBackground(.hidden)
            if !state.entries.isEmpty {
                Divider()
                TextField("Commit message", text: $state.message, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...5)
                    .focused($isMessageFocused)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .paneInputSurface(isFocused: isMessageFocused, cornerRadius: 6)
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                HStack {
                    if state.canSelectAll {
                        Button(state.selectsAll ? "Select None" : "Select All") { Task { await state.toggleAll(drafts: context.drafts) } }
                    }
                    Spacer()
                    if state.isApplying { ProgressView().controlSize(.small) }
                    Button("Apply Selected (\(state.selected.count))") {
                        Task { await state.apply(drafts: context.drafts, onApply: context.onApply) }
                    }
                    .buttonStyle(.bordered)
                    .disabled(state.selected.isEmpty || !state.loading.isEmpty)
                    .help("Write the host’s versions to your files here")
                    Button("Commit") { Task { await state.commit(context) } }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(!state.canCommit || !state.loading.isEmpty || context.service == nil)
                        .help("Apply the selected files and commit them here (⌘Return)")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
        }
        .disabled(state.isApplying)
        .alert("Commit More Than the Host’s Changes?", isPresented: Binding(get: { state.commitQuestion != nil }, set: { if !$0 { state.commitQuestion = nil } }),
               presenting: state.commitQuestion) { _ in
            Button("Commit") { Task { await state.commit(context, confirmed: true) } }
            Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
        } message: { Text($0) }
        .task(id: RefreshKey(root: context.root, host: host.id, synced: record.synced, changes: record.changes?.revision,
                             workEnded: sync.workEnded[host.id] ?? 0)) { await refresh() }
        .onChange(of: context.localRevision) { Task { await state.compare(context.drafts()) } }
    }

    private func refresh() async { await state.refresh(sync, root: context.root, host: host, drafts: context.drafts) }

    private func header(_ host: ExecutionHostProfile) -> some View {
        HStack(spacing: 6) {
            Text("Synced copy on").foregroundStyle(.paneSecondary)
            if hosts.count > 1 {
                Menu(host.name) {
                    ForEach(hosts) { other in
                        Toggle(other.name, isOn: Binding(get: { other.id == host.id }, set: { _ in pickedHost = other.id }))
                    }
                }
                #if os(macOS)
                .menuStyle(.borderlessButton)
                #endif
                .fixedSize()
                .accessibilityLabel("Host")
            } else {
                Text(host.name)
            }
            Spacer(minLength: 8)
            if state.isRefreshing {
                ProgressView().controlSize(.small)
            } else {
                Button { Task { await refresh() } } label: { Label("Refresh", systemImage: "arrow.clockwise").labelStyle(.iconOnly) }
                    .buttonStyle(FlatToolbarButtonStyle(isCompact: true))
                    .help("Check \(host.name) for changes")
            }
        }
    }

    @ViewBuilder private var files: some View {
        if let list = state.list {
            if state.entries.isEmpty {
                Text(state.omitted.isEmpty ? "No changes to retrieve." : "No text changes to retrieve.").foregroundStyle(.paneSecondary)
            } else {
                Section {
                    ForEach(state.entries) { row($0) }
                } header: {
                    HStack(spacing: 6) {
                        Text(state.entries.count == 1 ? "1 file" : "\(state.entries.count) files")
                        let total = GitLineStat(added: state.entries.reduce(0) { $0 + $1.added }, removed: state.entries.reduce(0) { $0 + $1.removed })
                        if total.isNonZero { GitLineStatLabel(stat: total) }
                    }
                } footer: {
                    if list.count > list.entries.count {
                        Text("Showing the first \(list.entries.count) of \(list.count) changed files.")
                    }
                }
            }
        }
    }

    private func row(_ entry: HostChangeList.Entry) -> some View {
        let path = entry.path, item = state.items[path], isExpanded = state.expanded.contains(path)
        let isLoaded = state.isLoaded(path)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Toggle("Select \(path)", isOn: Binding(
                    get: { state.selected.contains(path) },
                    set: { on in Task { await state.setSelected(path, on, drafts: context.drafts) } }))
                    .labelsHidden()
                    .fileSelectionStyle()
                    .disabled(isLoaded && (item == nil || item?.warning != nil))
                Button { Task { await state.setExpanded(path, !isExpanded, drafts: context.drafts) } } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(.paneSecondary)
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        GitStatusLabel(code: entry.code, compact: true)
                        Text(path).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 8)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(isExpanded ? "Hide" : "Show") changes to \(path)")
                if state.loading.contains(path) { ProgressView().controlSize(.small) }
                let stat = GitLineStat(added: entry.added, removed: entry.removed)
                if stat.isNonZero { GitLineStatLabel(stat: stat) }
            }
            if let warning = item?.warning { Text(warning).font(.caption).foregroundStyle(.orange) }
            if let caution = item?.caution {
                Text(caution + " Applying takes the host’s version and discards yours.").font(.caption).foregroundStyle(.orange)
            }
            if isExpanded {
                if let item {
                    if let mode = item.modeChange { Text(mode).font(.caption) }
                    ForEach(Array(item.change.hunks.enumerated()), id: \.offset) { HunkText(hunk: $1) }
                } else if isLoaded {
                    Text("Nothing new for your file here.").font(.caption).foregroundStyle(.paneSecondary)
                }
            }
        }
    }

    @ViewBuilder private var omittedFiles: some View {
        if !state.omitted.isEmpty {
            Section("Omitted files (\(state.omitted.count))") {
                ForEach(state.omitted, id: \.path) { file in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(verbatim: file.path).lineLimit(1).truncationMode(.middle)
                            Text(file.reason.label).font(.caption).foregroundStyle(.paneSecondary)
                        }
                        if file.reason.canCopyAnyway {
                            Spacer()
                            Button("Copy Anyway") { Task { await state.copyAnyway(file.path, drafts: context.drafts) } }
                                .buttonStyle(.bordered)
                                .help("Show this file above, selected to copy with Apply Selected")
                                .accessibilityLabel("Copy \(file.path) anyway")
                        }
                    }
                }
            }
        }
    }
}

/// One hunk as unified text, colored like the other diffs.
private struct HunkText: View {
    let hunk: DiffHunk

    var body: some View {
        Text(text)
            .font(.system(.caption, design: .monospaced))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var text: AttributedString {
        var result = AttributedString(hunk.header)
        result.foregroundColor = GitToneColors.fragment
        for line in hunk.lines {
            let mark = switch line.kind {
            case .context: " "
            case .added: "+"
            case .removed: "-"
            }
            var part = AttributedString("\n" + mark + line.text)
            switch line.kind {
            case .context: break
            case .added: part.foregroundColor = GitToneColors.added
            case .removed: part.foregroundColor = GitToneColors.removed
            }
            result += part
        }
        return result
    }
}

private extension View {
    /// A file list's checkbox; iPadOS has none, so a circle as in other selectable lists.
    @ViewBuilder func fileSelectionStyle() -> some View {
        #if os(macOS)
        toggleStyle(.checkbox)
        #else
        toggleStyle(SelectionCircleStyle())
        #endif
    }
}

#if os(iOS)
private struct SelectionCircleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            Image(systemName: configuration.isOn ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(configuration.isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .imageScale(.large)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
    }
}
#endif
