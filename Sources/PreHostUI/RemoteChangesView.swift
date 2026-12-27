import EditorCore
import PreCore
import PreHostClient
import PreWorkspaceUI
import SwiftUI

/// Provides `GitRemoteChangesInfo` and an inline Remote Changes section for `GitWorkingChangesList`
/// when a host has a synced copy of `context.root`.
public struct HostWorkingChanges<Content: View>: View {
    private let sync: HostSync?
    private let context: RemoteChangesContext
    private let content: (GitRemoteChangesInfo?, RemoteChangesSection?) -> Content

    public init(sync: HostSync?, context: RemoteChangesContext,
                @ViewBuilder content: @escaping (GitRemoteChangesInfo?, RemoteChangesSection?) -> Content) {
        self.sync = sync
        self.context = context
        self.content = content
    }

    public var body: some View {
        if let sync {
            Synced(sync: sync, context: context, state: context.state, content: content)
        } else {
            content(nil, nil)
        }
    }

    private struct Synced: View {
        @ObservedObject var sync: HostSync
        let context: RemoteChangesContext
        @ObservedObject var state: RemoteChangesState
        let content: (GitRemoteChangesInfo?, RemoteChangesSection?) -> Content
        @State private var pickedHost: UUID?

        /// Read again after every sync, which a chat's turn ends with, and after a task.
        private struct RefreshKey: Hashable {
            let root: URL
            let host: UUID
            let synced: Date?
            let changes: String?
            let workEnded: Int
        }

        private func activeHost(in hosts: [ExecutionHostProfile]) -> ExecutionHostProfile {
            if let picked = hosts.first(where: { $0.id == pickedHost }) { return picked }
            if let chosen = hosts.first(where: { $0.id == context.chosenHost }),
               (sync.record(root: context.root, host: chosen.id).changes?.retrievableCount ?? 0) > 0 {
                return chosen
            }
            if let withChanges = hosts.first(where: {
                (sync.record(root: context.root, host: $0.id).changes?.retrievableCount ?? 0) > 0
            }) {
                return withChanges
            }
            return hosts.first { $0.id == context.chosenHost } ?? hosts[0]
        }

        var body: some View {
            let hosts = sync.hostsWithSyncedFolder(root: context.root)
            if hosts.isEmpty {
                content(nil, nil)
            } else {
                let host = activeHost(in: hosts)
                let record = sync.record(root: context.root, host: host.id)
                let openRetrieve: () -> Void = {
                    Task {
                        await sync.retrieve(context.root, from: host) {
                            Task { _ = await sync.syncNow(context.root, on: host, showingChanges: true) }
                        }
                    }
                }
                let info = GitRemoteChangesInfo(
                    hostName: host.name,
                    fileCount: state.entries.count,
                    omittedCount: state.omitted.count,
                    isTruncated: state.isTruncated,
                    isBusy: state.isApplying,
                    isUnverified: !state.hasCurrentList(sync, root: context.root, host: host.id),
                    commit: { message, thenPush in
                        Task { await state.commitAll(context, message: message, thenPush: thenPush) }
                    },
                    openRetrieve: openRetrieve
                )
                let section = RemoteChangesSection(
                    sync: sync, context: context, state: state, host: host, hosts: hosts,
                    pickedHost: $pickedHost, openRetrieve: openRetrieve
                )
                content(info, section)
                    .task(id: RefreshKey(root: context.root, host: host.id, synced: record.synced,
                                         changes: record.changes?.revision, workEnded: sync.workEnded[host.id] ?? 0)) {
                        await state.refresh(sync, root: context.root, host: host, drafts: context.drafts)
                    }
                    .onChange(of: context.localRevision) {
                        Task { await state.compare(context.drafts()) }
                    }
            }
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
    /// Surfaces a retrieve-and-commit failure in the shared Changes error banner.
    let onCommitError: (String) -> Void
    /// Kept by the window, so expanded diffs outlive pane switches.
    let state: RemoteChangesState
    let service: (any GitService)?
    /// Commits the files at these paths through `service`, optionally pushing afterward, also when the window has another project open by then.
    let commit: (any GitService, Set<String>, String, Bool) async -> CommitResult

    public enum CommitResult: Sendable { case made(String), failed(String) }

    public init(root: URL, chosenHost: UUID?, localRevision: Int, state: RemoteChangesState, service: (any GitService)?,
                drafts: @escaping () -> [String: Data], onApply: @escaping () -> Void,
                onCommitError: @escaping (String) -> Void = { _ in },
                commit: @escaping (any GitService, Set<String>, String, Bool) async -> CommitResult) {
        self.state = state
        self.service = service
        self.commit = commit
        self.root = root
        self.chosenHost = chosenHost
        self.localRevision = localRevision
        self.drafts = drafts
        self.onApply = onApply
        self.onCommitError = onCommitError
    }
}

/// What one host's synced folder changed: the list first, and each file's contents once opened or committed.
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
    @Published private(set) var expanded: Set<String> = []
    @Published private(set) var isRefreshing = false
    @Published private(set) var isApplying = false
    @Published private(set) var problem: String?
    /// Why the last retrieve-and-commit didn't finish.
    @Published var failure: String?
    /// The commit last made from here.
    @Published private(set) var committed: String?

    var isTruncated: Bool { list.map { $0.count > $0.entries.count } ?? false }

    private var target: Target?
    private var folder: ManagedWorktreeStatus?
    private var files: [String: WorktreeChanges.File] = [:]
    /// Reasons found only by reading a file.
    private var unreadable: [String: WorktreeChanges.Omission.Reason] = [:]
    private var review: ChangeRetrieval?
    /// Raised by whatever makes answers still on their way out of date.
    private var generation = 0
    /// What the window asked to show while files were being committed, perhaps another project's.
    private var next: (sync: HostSync, root: URL, host: ExecutionHostProfile, drafts: () -> [String: Data])?

    func hasCurrentList(_ sync: HostSync, root: URL, host: UUID) -> Bool {
        target?.sync === sync && target?.root == root && target?.host.id == host
            && list != nil && !isRefreshing && problem == nil
    }

    func isLoaded(_ path: String) -> Bool { files[path] != nil }

    /// Read the list again. Loaded contents stay for files that are the same as before.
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
        (loading, expanded) = ([], [])
        (committed, failure) = (nil, nil)
    }

    private func show(_ remaining: [HostChangeList.Entry], of list: HostChangeList, in folder: ManagedWorktreeStatus) {
        let known = Dictionary(uniqueKeysWithValues: (self.list?.entries ?? []).map { ($0.path, $0) })
        let same = Set(remaining.filter { known[$0.path] == $0 }.map(\.path))
        files = files.filter { same.contains($0.key) }
        items = items.filter { same.contains($0.key) }
        unreadable = unreadable.filter { same.contains($0.key) }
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
            if let reason = unreadable[entry.path] ?? entry.omission {
                omitted.append(.init(path: entry.path, reason: reason))
            } else {
                entries.append(entry)
            }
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
        let current = generation, root = target.root, storage = target.sync.retrievalFolder
        let key = Self.key(target.project, folder), position = folder.uses.count, compared = result
        do {
            let review = try await Task.detached(priority: .userInitiated) {
                try ChangeRetrieval(result: compared, root: root, drafts: drafts, key: key, position: position, offersTheirs: true,
                                    approved: [], isPartial: true, storage: storage)
            }.value
            // Something loaded meanwhile compares again itself.
            guard current == generation, files == compared.files else { return }
            self.review = review
            items = Dictionary(uniqueKeysWithValues: review.items.map { ($0.id, $0) })
        } catch {
            if current == generation { problem = error.localizedDescription }
        }
    }

    /// Fetch `paths` on demand when a row is expanded.
    private func load(_ paths: Set<String>, drafts: () -> [String: Data]) async {
        let wanted = paths.subtracting(files.keys).subtracting(loading)
        guard let target, let list, let folder, !wanted.isEmpty else { return }
        let current = generation
        loading.formUnion(wanted)
        do {
            let result = try await target.source.contents(of: wanted, in: list, folder: folder.id, approved: [])
            guard current == generation else { return }
            loading.subtract(wanted)
            files.merge(result.files) { $1 }
            for file in result.omitted where file.reason != .overLimit {
                unreadable[file.path] = file.reason
            }
            if !result.omitted.isEmpty {
                let held = omitted.map(\.path) + entries.map(\.path)
                arrange(list.entries.filter { Set(held).contains($0.path) })
                expanded.subtract(result.omitted.map(\.path))
            }
            await compare(drafts())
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

    /// Retrieve every eligible remote change and commit them locally.
    func commitAll(_ context: RemoteChangesContext, message: String, thenPush: Bool = false) async {
        guard !entries.isEmpty, !GitCommit.isBlank(message), !isApplying,
              let target, let list, let folder, let service = context.service else { return }
        guard !isTruncated else {
            let reason = "Too many remote files for one commit. Use Retrieve Changes…"
            failure = reason
            context.onCommitError(reason)
            return
        }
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
            let status = try await service.status()
            guard !status.changes.contains(where: \.conflicted), try await service.operation() == nil else {
                throw GitServiceError.refused("Finish the merge, rebase or cherry-pick first.")
            }
            guard status.changes.isEmpty else {
                throw GitServiceError.refused("Local working changes appeared. Commit local changes or use Retrieve Changes…")
            }
            let latest = try await target.source.changeList().list
            let key = Self.key(target.project, folder), storage = target.sync.retrievalFolder
            let remainingNow = await Task.detached {
                ChangeRetrieval.remaining(latest, root: target.root, key: key, storage: storage)
            }.value
            let eligibleNow = remainingNow.filter { (self.unreadable[$0.path] ?? $0.omission) == nil }
            guard latest.baseline == list.baseline, latest.count == latest.entries.count, eligibleNow == entries else {
                throw GitSnapshot.Failure.refused("Files changed on \(target.host.name). Check them and commit again.")
            }
            let allPaths = Set(entries.map(\.path))
            let missing = allPaths.subtracting(files.keys)
            if !missing.isEmpty {
                let result = try await target.source.contents(of: missing, in: list, folder: folder.id, approved: [])
                if result.omitted.contains(where: { $0.reason == .overLimit }) {
                    throw GitSnapshot.Failure.refused("Too much data for one commit. Use Retrieve Changes…")
                }
                for file in result.omitted { unreadable[file.path] = file.reason }
                if !result.omitted.isEmpty {
                    throw GitSnapshot.Failure.refused("Some files couldn’t be retrieved automatically. Use Retrieve Changes…")
                }
                files.merge(result.files) { $1 }
            }
            var compared = WorktreeChanges(baseline: list.baseline, revision: list.revision.value)
            compared.files = files.filter { allPaths.contains($0.key) }
            let drafts = context.drafts()
            let position = folder.uses.count
            let review = try await Task.detached(priority: .userInitiated) {
                try ChangeRetrieval(result: compared, root: target.root, drafts: drafts, key: key, position: position,
                                    offersTheirs: true, approved: [], isPartial: true, storage: storage)
            }.value
            self.review = review
            let fresh = Dictionary(uniqueKeysWithValues: review.items.map { ($0.id, $0) })
            self.items = fresh
            for path in allPaths.sorted() {
                if let warning = fresh[path]?.warning {
                    expanded.insert(path)
                    throw GitSnapshot.Failure.refused("\(path): \(warning)")
                }
                if let caution = fresh[path]?.caution {
                    expanded.insert(path)
                    throw GitSnapshot.Failure.refused("\(path): \(caution) Use Retrieve Changes… to resolve it.")
                }
            }
            let toApply = Set(fresh.keys).intersection(allPaths)
            guard !toApply.isEmpty else {
                throw GitSnapshot.Failure.refused("Nothing new to commit.")
            }
            // The user can edit or stage files while the host is sending contents.
            guard try await service.status().changes.isEmpty else {
                throw GitServiceError.refused("Local working changes appeared. Commit local changes or use Retrieve Changes…")
            }
            try review.apply(toApply, latest: review.result, drafts: context.drafts()) { applied[$0] = $1 }
        } catch {
            failure = error.localizedDescription
        }
        // A failure partway can leave some files written.
        if !applied.isEmpty {
            context.onApply()
            if failure == nil {
                switch await context.commit(service, Set(applied.keys), message, thenPush) {
                case .made(let hash):
                    committed = hash
                case .failed(let reason):
                    failure = "The files were retrieved but not committed. \(reason)"
                }
            }
            // Publish the updated host menu and badge before reloading the remote list.
            await target.sync.noteRetrieved(applied, for: target.root, from: target.host)
        }
        isApplying = false
        let shown = next ?? (target.sync, target.root, target.host, context.drafts)
        next = nil
        await refresh(shown.sync, root: shown.root, host: shown.host, drafts: shown.drafts)
        if shown.root == target.root {
            self.failure = failure
            if let failure { context.onCommitError(failure) }
        }
    }
}

/// Inline Remote Changes list inside Working Changes.
public struct RemoteChangesSection: View {
    @ObservedObject var sync: HostSync
    let context: RemoteChangesContext
    @ObservedObject var state: RemoteChangesState
    let host: ExecutionHostProfile
    let hosts: [ExecutionHostProfile]
    @Binding var pickedHost: UUID?
    let openRetrieve: () -> Void

    public var body: some View {
        let record = sync.record(root: context.root, host: host.id)
        Section {
            if let problem = state.problem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
                    .listRowBackground(Color.clear)
            }
            if let head = record.changes?.head {
                Label("Syncing is paused. \(head)", systemImage: "pause.circle")
                    .foregroundStyle(.orange)
                    .listRowBackground(Color.clear)
            }
            if let list = state.list {
                if state.entries.isEmpty {
                    Text(state.omitted.isEmpty ? "No remote changes" : "No retrievable text changes")
                        .foregroundStyle(.paneSecondary)
                        .listRowBackground(Color.clear)
                } else {
                    ForEach(state.entries) { entry in
                        row(entry)
                            .listRowBackground(Color.clear)
                    }
                    if list.count > list.entries.count {
                        Text("Showing the first \(list.entries.count) of \(list.count) changed files. Use Retrieve… to select files.")
                            .font(.caption)
                            .foregroundStyle(.paneSecondary)
                            .listRowBackground(Color.clear)
                    }
                }
            }
        } header: {
            header
        }
        if !state.omitted.isEmpty {
            Section {
                ForEach(state.omitted, id: \.path) { file in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: file.path)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(file.reason.label)
                            .font(.caption)
                            .foregroundStyle(.paneSecondary)
                    }
                    .listRowBackground(Color.clear)
                }
            } header: {
                HStack(spacing: 6) {
                    Text("Omitted on \(host.name)")
                    Text("\(state.omitted.count)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.paneSecondary)
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            if hosts.count > 1 {
                Text("Remote")
                Menu {
                    ForEach(hosts) { other in
                        Toggle(other.name, isOn: Binding(get: { other.id == host.id }, set: { _ in pickedHost = other.id }))
                    }
                } label: {
                    #if os(iOS)
                    HStack(spacing: 4) {
                        Text(host.name).lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down").font(.caption2)
                    }
                    #else
                    Text(host.name)
                    #endif
                }
                #if os(macOS)
                .menuStyle(.borderlessButton)
                #endif
                .fixedSize()
                .accessibilityLabel("Host")
            } else {
                Text("Remote · \(host.name)")
            }
            if !state.entries.isEmpty {
                Text("\(state.entries.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.paneSecondary)
                let total = GitLineStat(added: state.entries.reduce(0) { $0 + $1.added },
                                        removed: state.entries.reduce(0) { $0 + $1.removed })
                if total.isNonZero { GitLineStatLabel(stat: total) }
            }
            Spacer(minLength: 8)
            if state.isRefreshing {
                ProgressView().controlSize(.small)
            } else {
                Button {
                    Task { await state.refresh(sync, root: context.root, host: host, drafts: context.drafts) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .help("Check \(host.name) for changes")
                .accessibilityLabel("Refresh remote changes")
            }
            Button("Retrieve…") { openRetrieve() }
                .buttonStyle(.borderless)
                .font(.caption)
                .disabled(state.isApplying)
                .help("Choose files to retrieve from \(host.name), approve omitted files, or replace with local")
        }
    }

    private func row(_ entry: HostChangeList.Entry) -> some View {
        let path = entry.path, item = state.items[path], isExpanded = state.expanded.contains(path)
        let isLoaded = state.isLoaded(path)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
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
                Text(caution + " Use Retrieve… to choose which version to keep.").font(.caption).foregroundStyle(.orange)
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
