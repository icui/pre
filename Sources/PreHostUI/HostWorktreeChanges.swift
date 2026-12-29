import EditorCore
import PreCore
import PreHostClient
import PreWorkspaceUI
import SwiftUI

/// What each worktree on its own branch has that its last commit doesn't: the list first, and a
/// file's contents once it's opened. Kept by the window, in memory only.
@MainActor
public final class HostWorktreeChanges: ObservableObject {
    struct Key: Hashable {
        let worktree: ManagedWorktreeStatus.ID
        let changed: Int?
        let head: CommitID?
        let ended: Int
    }

    @Published public private(set) var lists: [String: HostChangeList] = [:]
    @Published private(set) var problems: [String: String] = [:]
    @Published private(set) var refreshing: Set<String> = []
    /// Why the last commit in a worktree wasn't made.
    @Published public private(set) var failures: [String: String] = [:]
    @Published private(set) var committing: Set<String> = []
    @Published public var messages: [String: String] = [:]
    /// Contents by worktree and path, for the revision in `lists`.
    @Published private var changes: [String: [String: RunFileChange]] = [:]
    @Published private var omitted: [String: [String: WorktreeChanges.Omission.Reason]] = [:]

    func change(_ path: String, in worktree: String) -> RunFileChange? { changes[worktree]?[path] }
    func omission(_ path: String, in worktree: String) -> WorktreeChanges.Omission.Reason? {
        omitted[worktree]?[path] ?? lists[worktree]?.entries.first { $0.path == path }?.omission
    }

    func reset() {
        (lists, problems, failures, messages, changes, omitted) = ([:], [:], [:], [:], [:], [:])
    }

    public func refresh(_ worktree: String, sync: HostSync, root: URL, host: ExecutionHostProfile) async {
        refreshing.insert(worktree)
        defer { refreshing.remove(worktree) }
        do {
            let list = try await sync.changesSource(root: root, host: host).source.changeList(of: worktree)
            guard !Task.isCancelled else { return }
            if lists[worktree]?.revision != list.revision || lists[worktree]?.baseline != list.baseline {
                (changes[worktree], omitted[worktree]) = (nil, nil)
            }
            lists[worktree] = list
            problems[worktree] = nil
        } catch {
            if !Task.isCancelled { problems[worktree] = error.localizedDescription }
        }
    }

    /// Read one file's two versions, as the list has it.
    func load(_ path: String, in worktree: String, sync: HostSync, root: URL, host: ExecutionHostProfile) async {
        guard let list = lists[worktree], change(path, in: worktree) == nil, omission(path, in: worktree) == nil,
              list.entries.contains(where: { $0.path == path }) else { return }
        do {
            let result = try await sync.changesSource(root: root, host: host).source
                .contents(of: [path], in: list, folder: worktree, approved: [])
            let review = await Task.detached(priority: .userInitiated) {
                RunReview(host: result, afterMessageID: nil, reported: [], elsewhere: [])
            }.value
            guard !Task.isCancelled, lists[worktree]?.revision == list.revision else { return }
            if let reason = result.omitted.first(where: { $0.path == path })?.reason { omitted[worktree, default: [:]][path] = reason }
            if let change = review.changes.first(where: { $0.path == path }), result.files[path] != nil { changes[worktree, default: [:]][path] = change }
            problems[worktree] = nil
        } catch {
            if !Task.isCancelled { problems[worktree] = error.localizedDescription }
        }
    }

    public func commit(_ worktree: String, sync: HostSync, root: URL, host: ExecutionHostProfile) async {
        guard let list = lists[worktree], !committing.contains(worktree) else { return }
        committing.insert(worktree)
        defer { committing.remove(worktree) }
        failures[worktree] = nil
        do {
            try await sync.commit(worktree, revision: list.revision, message: messages[worktree] ?? "", root: root, on: host)
            messages[worktree] = nil
        } catch { failures[worktree] = error.localizedDescription }
        await refresh(worktree, sync: sync, root: root, host: host)
    }
}

extension HostSync {
    func refreshAllWorktrees(root: URL) async {
        for host in hostsWithWorktrees(root: root) {
            guard !Task.isCancelled else { return }
            await refreshWorktrees(root: root, on: host)
        }
    }
}

/// Under the files here: what the synced copy changed, then each worktree by itself.
public struct HostChangesSections: View {
    let remote: RemoteChangesSection?
    let worktrees: HostWorktreeSections

    public var body: some View {
        remote
        worktrees
    }
}

public struct HostWorktreeSections: View {
    @ObservedObject var sync: HostSync
    let context: RemoteChangesContext
    @ObservedObject var state: HostWorktreeChanges

    private struct Row: Identifiable {
        let host: ExecutionHostProfile
        let status: ManagedWorktreeStatus
        var id: String { status.id }
    }

    /// Those with something to commit, or that need a look.
    private var rows: [Row] {
        sync.hostsWithWorktrees(root: context.root).flatMap { host in
            sync.worktrees(root: context.root, host: host.id)
                .filter { $0.changedFiles != 0 || $0.isOnOtherBranch || $0.problem != nil }.map { Row(host: host, status: $0) }
        }
    }

    public var body: some View {
        ForEach(rows) { HostWorktreeSection(sync: sync, context: context, state: state, host: $0.host, status: $0.status) }
    }
}

private struct HostWorktreeSection: View {
    @ObservedObject var sync: HostSync
    let context: RemoteChangesContext
    @ObservedObject var state: HostWorktreeChanges
    let host: ExecutionHostProfile
    let status: ManagedWorktreeStatus

    private var branch: String { status.branch?.name ?? status.label }
    private var entries: [HostChangeList.Entry] { state.lists[status.id]?.entries ?? [] }
    private var isBusy: Bool { state.committing.contains(status.id) || sync.activity[host.id] != nil }

    var body: some View {
        Section {
            Group {
                if let problem = status.problem ?? state.problems[status.id] {
                    Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                }
                if status.isOnOtherBranch {
                    Label("\(status.currentBranch.map { "This worktree is now on \($0)" } ?? "This worktree is on no branch"), not \(branch). To commit here, switch back to \(branch) in a terminal there.",
                          systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
                ForEach(entries) { row($0) }
                if let list = state.lists[status.id], list.count > list.entries.count {
                    Text("Showing the first \(list.entries.count) of \(list.count) changed files. Commit includes all of them.")
                        .font(.caption).foregroundStyle(.paneSecondary)
                }
                if !entries.isEmpty, !status.isOnOtherBranch, status.problem == nil { commitBox }
            }
            .listRowBackground(Color.clear)
        } header: { header }
        .task(id: HostWorktreeChanges.Key(worktree: status.id, changed: status.changedFiles, head: status.head, ended: sync.workEnded[host.id] ?? 0)) {
            await refresh()
        }
    }

    private func refresh() async { await state.refresh(status.id, sync: sync, root: context.root, host: host) }

    private var header: some View {
        HStack(spacing: 6) {
            Label("\(branch) · \(host.name)", systemImage: "arrow.triangle.branch").lineLimit(1).truncationMode(.middle)
            if !entries.isEmpty {
                Text("\(state.lists[status.id]?.count ?? entries.count)").font(.caption.monospacedDigit()).foregroundStyle(.paneSecondary)
                let total = GitLineStat(added: entries.reduce(0) { $0 + $1.added }, removed: entries.reduce(0) { $0 + $1.removed })
                if total.isNonZero { GitLineStatLabel(stat: total) }
            }
            Spacer(minLength: 8)
            if state.refreshing.contains(status.id) {
                ProgressView().controlSize(.small)
            } else {
                Button("Refresh", systemImage: "arrow.clockwise") {
                    Task {
                        await sync.refreshWorktrees(root: context.root, on: host)
                        await refresh()
                    }
                }
                .labelStyle(.iconOnly).buttonStyle(.borderless).font(.caption)
                .help("Check this worktree for changes")
            }
            Menu {
                HostWorktreeActions(sync: sync, root: context.root, host: host, status: status)
            } label: { Image(systemName: "ellipsis.circle") }
                #if os(macOS)
                .menuStyle(.borderlessButton)
                #endif
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("Worktree actions")
        }
        .accessibilityIdentifier("PreWorktreeSection")
    }

    private func row(_ entry: HostChangeList.Entry) -> some View {
        let diff = SmartEntry.RemoteDiff(host: host.id, path: entry.path, worktree: status.id).entry
        return Button { context.openDiff(diff, .forClick) } label: {
            HStack(spacing: 6) {
                GitStatusLabel(code: entry.code, compact: true)
                Text(entry.path).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 8)
                let stat = GitLineStat(added: entry.added, removed: entry.removed)
                if let omission = entry.omission {
                    Text(omission.label).font(.caption).foregroundStyle(.paneSecondary)
                } else if stat.isNonZero { GitLineStatLabel(stat: stat) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { ChangeOpenMenu { context.openDiff(diff, $0) } }
    }

    private var commitBox: some View {
        let message = Binding(get: { state.messages[status.id] ?? "" }, set: { state.messages[status.id] = $0 })
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                TextField("Commit message", text: message, axis: .vertical)
                    .lineLimit(1...5)
                    #if os(iOS)
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .paneInputSurface()
                    #else
                    .textFieldStyle(.roundedBorder)
                    #endif
                    .accessibilityIdentifier("PreWorktreeCommitMessage")
                Button("Commit") { Task { await state.commit(status.id, sync: sync, root: context.root, host: host) } }
                    .disabled(isBusy || state.refreshing.contains(status.id) || message.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("PreWorktreeCommit")
            }
            Text("Commits every file above to \(branch) on \(host.name), with your name and email. Your commit signing and hooks don’t run there.")
                .font(.caption).foregroundStyle(.paneSecondary).fixedSize(horizontal: false, vertical: true)
            if let failure = state.failures[status.id] { Text(failure).font(.caption).foregroundStyle(.orange) }
        }
    }
}

/// A file in a worktree, read only: its text, its uncommitted changes or its preview. It isn't a version
/// of the file here, so nothing offers to apply it.
struct HostWorktreeFilePane<FileText: View, Preview: View, BinaryPreview: View, Diff: View>: View {
    let ref: SmartEntry.RemoteDiff
    let worktree: String
    let mode: FileViewMode
    @ObservedObject var state: RemoteChangesState
    @ObservedObject var worktrees: HostWorktreeChanges
    @ObservedObject var sync: HostSync
    let root: URL
    let text: (String, RemoteChangesState.ShownFile?) -> FileText
    let preview: (String) -> Preview
    let binaryPreview: (URL) -> BinaryPreview
    let diff: (SplitDiffDocument) -> Diff
    @State private var requests = 0

    private struct LoadKey: Hashable {
        let isDiff: Bool
        let requests: Int
        let link: UUID?
        let ended: Int
    }

    /// Refreshing anywhere can drop the contents shown, so they're read again after each refresh.
    private struct ContentsKey: Hashable {
        let isWaiting: Bool
        let revision: CommitID?
    }

    private var status: ManagedWorktreeStatus? { sync.status(of: worktree, root: root, host: ref.host) }
    private var shown: RemoteChangesState.ShownFile? { state.shownFiles[ref.entry.id] }
    private var read: RemoteChangesState.FileRead? { state.fileRead(ref, root: root) }
    private var isLoading: Bool { mode == .hostChanges ? worktrees.refreshing.contains(worktree) : read?.isLoading == true }

    var body: some View {
        if let host = sync.host(ref.host), let status {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Label("\(host.name) · \(status.branch?.name ?? status.label) · Read Only", systemImage: "arrow.triangle.branch").lineLimit(1)
                    Spacer(minLength: 8)
                    if isLoading { ProgressView().controlSize(.small) }
                    Button("Refresh", systemImage: "arrow.clockwise") { requests += 1 }
                        .labelStyle(.iconOnly).disabled(isLoading).help("Check \(host.name) again")
                }
                .buttonStyle(.borderless)
                .font(.callout)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                if mode != .hostChanges, read?.isTruncated == true {
                    Text("Showing the first 1 MB.").font(.callout).foregroundStyle(.secondary)
                }
                Divider()
                content(host).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .task(id: LoadKey(isDiff: mode == .hostChanges, requests: requests, link: shown?.request, ended: sync.workEnded[ref.host] ?? 0)) {
                if mode == .hostChanges {
                    await worktrees.refresh(worktree, sync: sync, root: root, host: host)
                } else {
                    await state.readFile(ref, sync: sync, root: root, host: host, drafts: { [:] })
                }
            }
            .task(id: ContentsKey(isWaiting: mode != .hostChanges || worktrees.refreshing.contains(worktree), revision: worktrees.lists[worktree]?.revision)) {
                guard mode == .hostChanges, !worktrees.refreshing.contains(worktree) else { return }
                await worktrees.load(ref.path, in: worktree, sync: sync, root: root, host: host)
            }
        } else {
            ContentUnavailableView("Worktree Unavailable", systemImage: "arrow.triangle.branch",
                                   description: Text("This worktree was deleted, or its host is no longer in Settings › Hosts."))
        }
    }

    @ViewBuilder private func content(_ host: ExecutionHostProfile) -> some View {
        if mode == .hostChanges {
            if let change = worktrees.change(ref.path, in: worktree) {
                ChangeDiffDocument(change: change, content: diff)
            } else if let omission = worktrees.omission(ref.path, in: worktree) {
                ContentUnavailableView("Can’t Show These Changes", systemImage: "eye.slash", description: Text("\(omission.label). Choose Remote File above to read it."))
            } else if let problem = worktrees.problems[worktree] {
                failure(problem, host)
            } else if let list = worktrees.lists[worktree], !isLoading, !list.entries.contains(where: { $0.path == ref.path }) {
                ContentUnavailableView("No Uncommitted Changes", systemImage: "checkmark.circle", description: Text("Choose Remote File above to read the file."))
            } else { ProgressView() }
        } else if let contents = read?.text {
            if mode == .hostPreview { preview(contents) } else { text(contents, shown) }
        } else if let copy = read?.copy {
            binaryPreview(copy.url)
        } else if let problem = read?.problem, read?.isLoading != true {
            failure(problem, host)
        } else if let progress = read?.progress {
            ProgressView("Downloading from \(host.name)…", value: progress).frame(maxWidth: 240).padding()
        } else { ProgressView() }
    }

    private func failure(_ problem: String, _ host: ExecutionHostProfile) -> some View {
        ContentUnavailableView {
            Label("Can’t Show the File on \(host.name)", systemImage: "exclamationmark.triangle")
        } description: { Text(problem) } actions: { Button("Try Again") { requests += 1 } }
    }
}
