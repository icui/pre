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
    private let content: (GitRemoteChangesInfo?, HostChangesSections?) -> Content

    public init(sync: HostSync?, context: RemoteChangesContext,
                @ViewBuilder content: @escaping (GitRemoteChangesInfo?, HostChangesSections?) -> Content) {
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
        let content: (GitRemoteChangesInfo?, HostChangesSections?) -> Content

        private func activeHost(in hosts: [ExecutionHostProfile]) -> ExecutionHostProfile {
            RemoteChangesState.activeHost(in: hosts, chosenHost: context.chosenHost, pickedHost: state.pickedHost, sync: sync, root: context.root)
        }

        var body: some View {
            let hosts = sync.hostsWithSyncedFolder(root: context.root)
            let worktrees = HostWorktreeSections(sync: sync, context: context, state: state.worktrees)
            Group {
            if hosts.isEmpty {
                content(nil, HostChangesSections(remote: nil, worktrees: worktrees))
            } else {
                let host = activeHost(in: hosts)
                let refreshKey = RemoteChangesState.RefreshKey(sync, root: context.root, host: host.id)
                let openRetrieve: () -> Void = {
                    Task {
                        await sync.retrieve(context.root, from: host) {
                            Task { _ = await sync.syncNow(context.root, on: host, showingChanges: true) }
                        }
                    }
                }
                let info = GitRemoteChangesInfo(hostName: host.name, isBusy: state.isApplying) { changes in
                    Task { await state.moveToHost(changes, context, sync: sync, host: host) }
                }
                let section = RemoteChangesSection(
                    sync: sync, context: context, state: state, host: host, hosts: hosts,
                    refreshKey: refreshKey, pickedHost: $state.pickedHost, openRetrieve: openRetrieve
                )
                content(info, HostChangesSections(remote: section, worktrees: worktrees))
                    .task(id: refreshKey) {
                        await state.refresh(
                            sync, root: context.root, host: host, drafts: context.drafts,
                            refreshKey: refreshKey, force: false,
                            prefetchPolicy: context.prefetchPolicy, isHostBusy: context.isHostBusy,
                            onPrefetchReady: context.onPrefetchReady
                        )
                    }
                    .onChange(of: context.localRevision) {
                        Task { await state.compare(context.drafts()) }
                    }
                    .modifier(ApplyLocallyQuestion(state: state, context: context, hostName: host.name))
            }
            }
            .task(id: context.root) { await sync.refreshAllWorktrees(root: context.root) }
            .task(id: HostWorktreeChanges.BranchesKey(sync, root: context.root, localRevision: context.localRevision)) {
                await state.worktrees.compareBranches(sync, root: context.root, service: context.service)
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
    let openDiff: (SmartEntry, LinkPlacement) -> Void
    let onApply: () -> Void
    /// Opens Branch Changes on a worktree's branch.
    let showBranch: (String) -> Void
    /// Surfaces a failed move or apply in the shared Changes error banner.
    let onMoveError: (String) -> Void
    /// Kept by the window, so cached diffs outlive pane switches.
    let state: RemoteChangesState
    let service: (any GitService)?
    /// Limits and timing for silent background prefetch into memory.
    let prefetchPolicy: RemotePrefetchPolicy
    /// True while a remote chat turn or remote task is actively running on `hostID`.
    let isHostBusy: (UUID) -> Bool
    /// Called after background prefetch populates diffs, so auto commit messages can run.
    let onPrefetchReady: () -> Void
    /// Runs a Git write that moves the branch or files here, and then shows the result.
    let changeCheckout: CheckoutChange
    /// What the hosts' commit boxes need, where they show.
    let commit: HostCommitContext?
    /// Pushes the branch here, if the window still shows this project.
    let push: () async -> Void

    public typealias CheckoutChange = @MainActor (_ write: @escaping @Sendable (any GitService) async throws -> Void) async throws -> Void

    public init(root: URL, chosenHost: UUID?, localRevision: Int, state: RemoteChangesState, service: (any GitService)?,
                prefetchPolicy: RemotePrefetchPolicy = RemotePrefetchPolicy(),
                isHostBusy: @escaping (UUID) -> Bool = { _ in false },
                onPrefetchReady: @escaping () -> Void = {},
                drafts: @escaping () -> [String: Data], onApply: @escaping () -> Void,
                openDiff: @escaping (SmartEntry, LinkPlacement) -> Void = { _, _ in },
                showBranch: @escaping (String) -> Void = { _ in },
                onMoveError: @escaping (String) -> Void = { _ in },
                changeCheckout: CheckoutChange? = nil, commit: HostCommitContext? = nil,
                push: @escaping () async -> Void = {}) {
        self.changeCheckout = changeCheckout ?? { write in if let service { try await write(service) } }
        self.state = state
        self.service = service
        self.prefetchPolicy = prefetchPolicy
        self.isHostBusy = isHostBusy
        self.onPrefetchReady = onPrefetchReady
        self.commit = commit
        self.push = push
        self.root = root
        self.chosenHost = chosenHost
        self.localRevision = localRevision
        self.drafts = drafts
        self.openDiff = openDiff
        self.onApply = onApply
        self.showBranch = showBranch
        self.onMoveError = onMoveError
    }
}

/// Asks before applying a change locally that would replace local edits.
/// Only the view that started it (`pane`, or the Remote section) asks.
struct ApplyLocallyQuestion: ViewModifier {
    @ObservedObject var state: RemoteChangesState
    let context: RemoteChangesContext
    let hostName: String
    var pane: String?

    func body(content: Content) -> some View {
        content.alert(
            "Replace Your Version?",
            isPresented: Binding(get: { state.confirming.map { $0.pane == pane } == true && !state.isApplying },
                                 set: { if !$0 { state.confirming = nil } }),
            presenting: state.confirming
        ) { file in
            Button("Replace", role: .destructive) {
                Task { await state.applyLocally([file.path], context, confirmed: file, pane: pane) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { file in
            Text("\(file.path) changed here and on \(hostName) in ways that can’t be merged. Applying it locally discards your local edits to it.")
        }
    }
}

/// What one host's synced folder changed: the list first, and each file's contents once opened,
/// prefetched in the background, or committed.
@MainActor
public final class RemoteChangesState: ObservableObject {
    public init() {}

    /// Read again after every sync, which a chat's turn ends with, and after a task.
    struct RefreshKey: Hashable, Sendable {
        let root: URL
        let host: UUID
        let synced: Date?
        let changes: String?
        let workEnded: Int

        /// As `host` stands now.
        @MainActor init(_ sync: HostSync, root: URL, host: UUID) {
            let record = sync.record(root: root, host: host)
            (self.root, self.host, synced, changes) = (root, host, record.synced, record.changes?.revision)
            workEnded = sync.workEnded[host] ?? 0
        }
    }

    static func activeHost(in hosts: [ExecutionHostProfile], chosenHost: UUID?, pickedHost: UUID? = nil,
                           sync: HostSync, root: URL) -> ExecutionHostProfile {
        if let picked = hosts.first(where: { $0.id == pickedHost }) { return picked }
        if let chosen = hosts.first(where: { $0.id == chosenHost }),
           (sync.record(root: root, host: chosen.id).changes?.retrievableCount ?? 0) > 0 {
            return chosen
        }
        if let withChanges = hosts.first(where: {
            (sync.record(root: root, host: $0.id).changes?.retrievableCount ?? 0) > 0
        }) {
            return withChanges
        }
        return hosts.first { $0.id == chosenHost } ?? hosts[0]
    }

    struct Target {
        let sync: HostSync
        let root: URL
        let host: ExecutionHostProfile
        let source: HostWorktreeSource
        let project: Identity<Workspace>
    }

    public func prepareForChat(_ place: ChatPlace) {
        UserDefaults.standard.set(ChangesListKind.working.rawValue, forKey: ChangesLayoutKeys.list)
        // Worktrees have their own sections, independent of the synced copy picker.
        if place.worktree == nil { pickedHost = place.host.hostID }
    }

    /// Host manually picked in the Remote Changes header, shared so background prefetch respects it.
    @Published public var pickedHost: UUID?
    @Published private(set) var contentRevision = 0
    /// What worktrees on their own branches changed, apart from the synced folder.
    public let worktrees = HostWorktreeChanges()
    @Published private(set) var list: HostChangeList?
    /// Files with something left to retrieve, and those that can't be.
    @Published public private(set) var entries: [HostChangeList.Entry] = []
    @Published public private(set) var omitted: [WorktreeChanges.Omission] = []
    /// Both of them as listed, which is what a commit has to match.
    private var remaining: [HostChangeList.Entry] = []
    /// Loaded files that can be compared, by path.
    @Published private(set) var items: [String: ChangeRetrieval.Item] = [:]
    @Published private(set) var loading: Set<String> = []
    @Published private(set) var isRefreshing = false
    @Published private(set) var isApplying = false
    /// What `isApplying` is for, shown under the Remote section's header or commit box.
    @Published private(set) var activity: String?
    /// A file whose local apply waits for an answer.
    @Published var confirming: Confirmation?

    struct Confirmation {
        let path: String
        let host: UUID
        /// It conflicts with the file here, which it would replace.
        let replacement: ChangeRetrieval
        /// The file pane that asked, which shows the question; nil for the Remote section.
        var pane: String?
    }

    /// True from the start of a commit on the host until it's on the branch here, while moving the branch would keep it away.
    @Published public private(set) var isCommitting = false
    @Published private(set) var problem: String?
    /// Why the last commit or move didn't finish.
    @Published public internal(set) var failure: String?
    /// What Git or a hook on the host printed when it stopped the last commit.
    @Published private(set) var commitOutput: String?

    /// Why the last commit on the host wasn't made or didn't come here.
    @Published private(set) var commitFailure: String?
    /// The synced copy's commit message, by host.
    @Published public var messages: [UUID: String] = [:]
    /// Sign Off and Skip Hooks for commits in the synced copy.
    @Published public var commitOptions = CommitOptions()
    /// The drafted message for the changes in its key.
    @Published private var suggestion: (key: RemoteCommitSuggestionKey, text: String)?
    /// The changes a message is being drafted for.
    @Published private var drafting: RemoteCommitSuggestionKey?
    /// The person asked for the draft, so it goes in the field.
    private var insertsDraft = false
    private var draftTask: Task<Void, Never>?
    var isDrafting: Bool { drafting != nil }

    /// What a commit on the host takes in, as far as it's listed.
    var listedPaths: [String] { remaining.map(\.path) }
    /// Files a commit on the host takes in.
    var changedCount: Int { isTruncated ? list?.count ?? 0 : entries.count + omitted.count }
    /// Whether a commit on the host takes edits to `path` along that were made here and synced.
    func includesYourEdits(_ path: String) -> Bool { includesYourEdits.contains(path) }
    private var includesYourEdits: Set<String> = []
    var isTruncated: Bool { list.map { $0.count > $0.entries.count } ?? false }
    /// Total `before + after` bytes currently cached in memory for remote diffs.
    public var cachedContentBytes: Int {
        files.values.reduce(0) { $0 + ($1.before?.count ?? 0) + ($1.after?.count ?? 0) }
    }
    /// True once at least one eligible remote entry has its diff loaded in memory.
    public var hasLoadedDiffs: Bool {
        entries.contains { items[$0.path] != nil }
    }

    public func cachedChange(for ref: SmartEntry.RemoteDiff) -> RunFileChange? {
        if let worktree = ref.worktree { return worktrees.change(ref.path, in: worktree) }
        guard target?.host.id == ref.host else { return nil }
        return items[ref.path]?.change
    }

    var activeProfile: ExecutionHostProfile? { target?.host }
    private(set) var target: Target?
    private var folder: ManagedWorktreeStatus?
    private var files: [String: WorktreeChanges.File] = [:]
    /// Reasons found only by reading a file.
    private var unreadable: [String: WorktreeChanges.Omission.Reason] = [:]
    private var review: ChangeRetrieval?
    /// Raised by whatever makes answers still on their way out of date.
    private var generation = 0
    /// What the window asked to show while files were being committed, perhaps another project's.
    private var next: (sync: HostSync, root: URL, host: ExecutionHostProfile, drafts: () -> [String: Data])?
    private var prefetchTask: Task<Void, Never>?
    private var lastRefreshKey: RefreshKey?

    /// Whether the list was read since the host's last known work and sync.
    func hasCurrentList(_ sync: HostSync, root: URL, host: UUID) -> Bool {
        target?.sync === sync && target?.root == root && target?.host.id == host
            && list != nil && !isRefreshing && problem == nil && lastRefreshKey == RefreshKey(sync, root: root, host: host)
    }

    /// The files `host` has its own versions of, as far as is known without asking it. An older list
    /// adds to what the last sync found, since either may have seen changes the other didn't.
    private func ownFiles(of host: UUID, sync: HostSync, root: URL) -> Set<String> {
        let isCurrent = hasCurrentList(sync, root: root, host: host) && !isTruncated
        var own = isCurrent ? [] : Set(sync.record(root: root, host: host).changes?.files.map(\.path) ?? [])
        if target?.sync === sync, target?.root == root, target?.host.id == host {
            own.formUnion(entries.map(\.path))
            own.formUnion(omitted.map(\.path))
        }
        return own
    }

    func isLoaded(_ path: String) -> Bool { files[path] != nil }
    /// Both versions of a loaded file.
    func file(_ path: String) -> WorktreeChanges.File? { files[path] }

    /// Which host's version a file shows, by path, and the line a link asked for.
    @Published public private(set) var shownFiles: [String: ShownFile] = [:]

    public struct ShownFile: Equatable, Sendable {
        public let host: UUID
        public let line: Int?
        /// Another click on the same link jumps again.
        public let request = UUID()
    }

    /// Go to a line of a file in a worktree or outside, reading it again.
    public func showFile(_ ref: SmartEntry.RemoteDiff, line: Int? = nil, root: URL) {
        guard ref.worktree != nil else { return showFile(ref.path, on: ref.host, line: line) }
        reads[key(ref, root)] = nil
        shownFiles[ref.entry.id] = ShownFile(host: ref.host, line: line)
    }

    /// The list is read again for it: a chat that is still running may have edited the file since.
    public func showFile(_ path: String, on host: UUID, line: Int? = nil) {
        lastRefreshKey = nil
        for key in reads.keys where key.host == host && key.path == path { reads[key] = nil }
        shownFiles[path] = ShownFile(host: host, line: line)
    }

    /// A file read by itself: outside the synced folder, or not among its changes.
    struct FileRead: Equatable {
        /// Nil until the first answer, or when `problem` says why there is none.
        var text: String?
        /// A binary file, whole, in place of `text`.
        var copy: HostFileCopy?
        /// How much of a binary file has arrived, from 0 to 1.
        var progress: Double?
        var isTruncated = false
        var problem: String?
        var isLoading = false
        /// The file here is known to have the same contents, which a failed or partial read can't tell.
        var matchesLocal = false
    }

    private struct FileKey: Hashable {
        let root: URL
        let host: UUID
        let path: String
        var worktree: String?
    }

    private func key(_ ref: SmartEntry.RemoteDiff, _ root: URL) -> FileKey {
        FileKey(root: root, host: ref.host, path: ref.path, worktree: ref.worktree)
    }

    /// The files read last. In memory only.
    @Published private var reads: [FileKey: FileRead] = [:]
    private var readOrder: [FileKey] = []
    private static let readsKept = 10

    func fileRead(_ ref: SmartEntry.RemoteDiff, root: URL) -> FileRead? { reads[key(ref, root)] }
    /// The text of a file opened by itself, for a chat's context.
    public func readText(of ref: SmartEntry.RemoteDiff, root: URL) -> String? { fileRead(ref, root: root)?.text }
    /// Where a binary file opened by itself was downloaded, if it's still kept.
    public func readCopy(of ref: SmartEntry.RemoteDiff, root: URL) -> URL? { fileRead(ref, root: root)?.copy?.url }
    func forgetRead(_ ref: SmartEntry.RemoteDiff, root: URL) { reads[key(ref, root)] = nil }

    /// Read `ref` from the host again, keeping what was shown meanwhile.
    func readFile(_ ref: SmartEntry.RemoteDiff, sync: HostSync, root: URL, host: ExecutionHostProfile, drafts: () -> [String: Data]) async {
        let key = key(ref, root)
        readOrder.removeAll { $0 == key }
        readOrder.append(key)
        while readOrder.count > Self.readsKept { reads[readOrder.removeFirst()] = nil }
        reads[key, default: FileRead()].isLoading = true
        var result = FileRead()
        do {
            let source = try sync.changesSource(root: root, host: host).source
            if ref.isBinaryPreview {
                let copy = try HostFileCopy(name: (ref.path as NSString).lastPathComponent)
                try await source.downloadFile(ref.path, in: ref.worktree, to: copy.url) { reads[key]?.progress = $0 }
                result.copy = copy
                if !ref.isApart {
                    let url = ref.url(in: root)
                    result.matchesLocal = await Task.detached { FileManager.default.contentsEqual(atPath: url.path, andPath: copy.url.path) }.value
                }
            } else {
                let file = try await source.readFile(ref.path, in: ref.worktree)
                result.isTruncated = file.isTruncated
                if file.data.contains(0) {
                    result.problem = "It isn’t a text file."
                } else {
                    result.text = String(decoding: file.data, as: UTF8.self)
                }
                if !ref.isApart, !file.isTruncated {
                    let draft = drafts()[ref.path], url = ref.url(in: root)
                    result.matchesLocal = await Task.detached {
                        // One byte more than the host sends, so a longer file here doesn't match.
                        let here = draft ?? (try? FileHandle(forReadingFrom: url)).flatMap { try? $0.read(upToCount: ServerProtocol.maxFileRead + 1) ?? Data() }
                        return here == file.data
                    }.value
                }
            }
        } catch {
            result.problem = error.localizedDescription
        }
        // Closed or asked again meanwhile, or the project was left.
        guard reads[key] != nil else { return }
        if Task.isCancelled {
            reads[key]?.isLoading = false
            reads[key]?.progress = nil
        } else {
            reads[key] = result
        }
    }

    /// A host whose version of `path` differs from the one here, as far as is known without asking it.
    func differingHost(for path: String, sync: HostSync, root: URL, chosenHost: UUID?) -> ExecutionHostProfile? {
        let hosts = sync.hostsWithSyncedFolder(root: root)
        guard !hosts.isEmpty else { return nil }
        func differs(_ host: ExecutionHostProfile) -> Bool {
            ownFiles(of: host.id, sync: sync, root: root).contains(path) || reads[FileKey(root: root, host: host.id, path: path)]?.matchesLocal == false
        }
        let first = Self.activeHost(in: hosts, chosenHost: chosenHost, pickedHost: pickedHost, sync: sync, root: root)
        return differs(first) ? first : hosts.first(where: differs)
    }

    /// Key identifying the current remote change set for auto-generated commit messages, or nil when unavailable.
    public func suggestionKey(for root: URL) -> RemoteCommitSuggestionKey? {
        guard let target, target.root == root, let list, !entries.isEmpty, !isTruncated, problem == nil else {
            return nil
        }
        return RemoteCommitSuggestionKey(
            hostID: target.host.id,
            baseline: list.baseline,
            revision: list.revision.value,
            files: entries.map(\.path),
            hasLoadedDiffs: hasLoadedDiffs
        )
    }

    /// The drafted message, while it's for the changes shown and drafts are on.
    func suggestedMessage(_ context: RemoteChangesContext) -> String? {
        guard context.commit?.draftsAutomatically == true, let suggestion, !GitCommit.isBlank(suggestion.text),
              suggestionKey(for: context.root)?.matchesTarget(suggestion.key) == true else { return nil }
        return suggestion.text
    }

    /// Draft a message for the synced copy's changes. Unless the person `asked`, only while drafts are on,
    /// the field is empty and diffs are already here.
    public func draftMessage(_ context: RemoteChangesContext, asked: Bool) {
        guard let commit = context.commit, commit.provider.availability().isAvailable, !isApplying,
              let key = suggestionKey(for: context.root) else { return }
        if asked {
            dismissCommitFailure()
            if let text = suggestedMessage(context) { return messages[key.hostID] = text }
        } else {
            guard commit.draftsAutomatically, key.hasLoadedDiffs, GitCommit.isBlank(messages[key.hostID] ?? ""),
                  suggestion.map({ !$0.key.matchesTarget(key) }) ?? true else { return }
        }
        if let drafting, drafting.matchesTarget(key) {
            if asked { insertsDraft = true }
            return
        }
        draftTask?.cancel()
        drafting = key
        insertsDraft = asked
        let typed = messages[key.hostID] ?? ""
        draftTask = Task {
            if !hasLoadedDiffs {
                _ = await ensureDiffsForCommitMessage(for: context.root, drafts: context.drafts, maxBytes: max(4 << 20, commit.maxDraftBytes))
            }
            var text: String?
            if !Task.isCancelled, suggestionKey(for: context.root)?.matchesTarget(key) == true,
               let request = commitMessageRequest(for: context.root, branch: commit.repo.status.branch) {
                text = await commit.provider.generateCommitMessage(request)
            }
            // Whatever canceled it took over.
            guard !Task.isCancelled else { return }
            let inserts = insertsDraft
            cancelDraft()
            guard suggestionKey(for: context.root)?.matchesTarget(key) == true else { return }
            if let text {
                suggestion = (key, text)
                if inserts, messages[key.hostID] ?? "" == typed { messages[key.hostID] = text }
            } else if inserts {
                commitFailure = "Couldn’t generate a commit message."
            }
        }
    }

    /// Puts `message` in the box of the synced copy shown in Changes, if there's something to commit there.
    public func prepareMessage(_ message: String, sync: HostSync, root: URL, chosenHost: UUID?) -> Bool {
        let hosts = sync.hostsWithSyncedFolder(root: root)
        guard !hosts.isEmpty else { return false }
        let host = Self.activeHost(in: hosts, chosenHost: chosenHost, pickedHost: pickedHost, sync: sync, root: root)
        guard !ownFiles(of: host.id, sync: sync, root: root).isEmpty else { return false }
        messages[host.id] = message
        return true
    }

    func dismissCommitFailure() { (commitFailure, commitOutput) = (nil, nil) }

    private func cancelDraft() {
        draftTask?.cancel()
        (draftTask, drafting, insertsDraft) = (nil, nil, false)
    }

    /// Clears the message of a commit made on `host` that's on the branch here now.
    public func noteCommitted(_ message: String, on host: UUID) {
        if messages[host] == message { messages[host] = nil }
        if target?.host.id == host { dismissCommitFailure() }
    }

    /// Clears what was typed or chosen for commits in the synced copy.
    public func resetCommit() {
        cancelDraft()
        (messages, commitOptions, suggestion, commitFailure) = ([:], CommitOptions(), nil, nil)
    }

    /// Builds a bounded `CommitMessageRequest` from the current remote change list and loaded diffs.
    public func commitMessageRequest(for root: URL, branch: String?, diffBudget: Int = 8000) -> CommitMessageRequest? {
        guard target?.root == root, !entries.isEmpty, !isTruncated else { return nil }
        let summaries = entries.map {
            CommitMessageFileSummary(path: $0.path, status: $0.code, addedLines: $0.added, removedLines: $0.removed)
        }
        var diffParts: [String] = []
        for entry in entries {
            guard let item = items[entry.path], !item.change.hunks.isEmpty else { continue }
            var section = ["diff --git a/\(entry.path) b/\(entry.path)"]
            for hunk in item.change.hunks {
                section.append(hunk.header)
                for line in hunk.lines {
                    let prefix = switch line.kind {
                    case .context: " "
                    case .added: "+"
                    case .removed: "-"
                    }
                    section.append(prefix + line.text)
                }
            }
            diffParts.append(section.joined(separator: "\n"))
        }
        let excerpt = CommitDiffBudgeter.budget(diffParts.joined(separator: "\n"), maxTotalChars: diffBudget)
        return CommitMessageRequest(branch: branch, files: summaries, diffExcerpt: excerpt, isAmend: false)
    }

    /// Ensures diffs for the most-changed remote files are loaded in memory for an explicit commit message draft.
    public func ensureDiffsForCommitMessage(for root: URL, drafts: () -> [String: Data],
                                            maxFiles: Int = 30, maxBytes: Int = 4 << 20) async -> Bool {
        guard let target, target.root == root, let list, let folder, !entries.isEmpty, !isTruncated, !isApplying else {
            return false
        }
        if hasLoadedDiffs { return true }
        let prioritized = entries
            .sorted { ($0.added + $0.removed) > ($1.added + $1.removed) }
            .prefix(maxFiles)
            .map(\.path)
        let wanted = Set(prioritized).subtracting(files.keys).subtracting(loading)
        guard !wanted.isEmpty else {
            await compare(drafts())
            return hasLoadedDiffs
        }
        let current = generation
        do {
            let result = try await target.source.contents(of: wanted, in: list, folder: folder.id, maxBytes: maxBytes)
            guard current == generation, !Task.isCancelled, !isApplying,
                  self.list?.revision == list.revision, self.list?.baseline == list.baseline else {
                return hasLoadedDiffs
            }
            applyFetchedContents(result, in: list)
            await compare(drafts())
        } catch {
            return hasLoadedDiffs
        }
        return hasLoadedDiffs
    }

    /// Drops cached file contents and diffs (e.g. under memory pressure) while keeping the file list visible.
    public func releaseCachedContents() {
        prefetchTask?.cancel()
        prefetchTask = nil
        files = [:]
        items = [:]
        review = nil
        loading = []
        contentRevision += 1
    }

    /// Clears all state (e.g. when leaving a project).
    public func reset() {
        clear()
        resetCommit()
        worktrees.reset()
        shownFiles = [:]
        (reads, readOrder) = ([:], [])
        pickedHost = nil
        target = nil
        lastRefreshKey = nil
    }

    /// Read the list again. Loaded contents stay for files that are the same as before.
    func refresh(_ sync: HostSync, root: URL, host: ExecutionHostProfile, drafts: @escaping () -> [String: Data],
                 refreshKey: RefreshKey? = nil, force: Bool = true,
                 prefetchPolicy: RemotePrefetchPolicy? = nil,
                 isHostBusy: @escaping (UUID) -> Bool = { _ in false },
                 onPrefetchReady: @escaping () -> Void = {}) async {
        guard !isApplying else { return next = (sync, root, host, drafts) }
        if !force, let refreshKey, lastRefreshKey == refreshKey, hasCurrentList(sync, root: root, host: host.id) {
            if let prefetchPolicy {
                schedulePrefetchAfterRefresh(policy: prefetchPolicy, drafts: drafts, isHostBusy: isHostBusy,
                                             requireConnected: false, onReady: onPrefetchReady)
            }
            return
        }
        // As of before the read, so work that ends meanwhile counts as newer.
        let refreshKey = refreshKey ?? RefreshKey(sync, root: root, host: host.id)
        prefetchTask?.cancel()
        prefetchTask = nil
        generation += 1
        let current = generation
        if target?.root != root || target?.host.id != host.id || target?.sync !== sync {
            clear()
            target = nil
            lastRefreshKey = nil
        }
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
            lastRefreshKey = refreshKey
            show(remaining, of: list, in: folder)
            problem = nil
            await compare(drafts())
            if let prefetchPolicy, current == generation {
                schedulePrefetchAfterRefresh(policy: prefetchPolicy, drafts: drafts, isHostBusy: isHostBusy,
                                             requireConnected: false, onReady: onPrefetchReady)
            }
        } catch {
            guard current == generation, !Task.isCancelled else { return }
            problem = error.localizedDescription
        }
    }

    /// Silently refreshes and prefetches remote changes into memory after remote work settles,
    /// even when the Changes pane is closed. Never wakes a disconnected host or surfaces errors.
    public func scheduleBackgroundPrefetch(sync: HostSync, root: URL, chosenHost: UUID?,
                                           drafts: @escaping () -> [String: Data],
                                           policy: RemotePrefetchPolicy,
                                           isHostBusy: @escaping (UUID) -> Bool,
                                           requireConnected: Bool = true,
                                           onReady: @escaping () -> Void = {}) {
        guard !ProcessInfo.processInfo.isLowPowerModeEnabled,
              !sync.isNetworkConstrained, !isApplying else {
            prefetchTask?.cancel()
            prefetchTask = nil
            return
        }
        let hosts = sync.hostsWithSyncedFolder(root: root)
        guard !hosts.isEmpty else { return }
        let host = Self.activeHost(in: hosts, chosenHost: chosenHost, pickedHost: pickedHost, sync: sync, root: root)
        guard !isHostBusy(host.id), !requireConnected || sync.isConnected(host) else {
            prefetchTask?.cancel()
            prefetchTask = nil
            return
        }
        let record = sync.record(root: root, host: host.id)
        let knownCount = record.changes?.retrievableCount ?? 0
        let key = RefreshKey(sync, root: root, host: host.id)
        // Finished commands need a fresh file count even with content prefetch off.
        let canPrefetch = policy.enabled && knownCount <= policy.maxFiles
        guard canPrefetch || (key.workEnded > 0 && lastRefreshKey != key) else {
            prefetchTask?.cancel()
            prefetchTask = nil
            return
        }
        let hasSignal = knownCount > 0 || key.workEnded > 0
        guard hasSignal else { return }
        if lastRefreshKey == key, hasCurrentList(sync, root: root, host: host.id) {
            let missing = Set(entries.map(\.path)).subtracting(files.keys)
            if entries.isEmpty || missing.isEmpty || cachedContentBytes >= policy.maxBytes {
                if hasLoadedDiffs { onReady() }
                return
            }
        }

        prefetchTask?.cancel()
        prefetchTask = Task { [weak self] in
            guard let self else { return }
            if policy.settleDelay > .zero {
                try? await Task.sleep(for: policy.settleDelay)
            }
            guard !Task.isCancelled, !isApplying,
                  !ProcessInfo.processInfo.isLowPowerModeEnabled,
                  !sync.isNetworkConstrained,
                  !isHostBusy(host.id),
                  !requireConnected || sync.isConnected(host) else { return }
            if lastRefreshKey != key || !hasCurrentList(sync, root: root, host: host.id) {
                let ok = await silentRefresh(sync, root: root, host: host, refreshKey: key, drafts: drafts)
                guard ok, !Task.isCancelled else { return }
            }
            if await prefetchNow(policy: policy, drafts: drafts, isHostBusy: isHostBusy,
                                 requireConnected: requireConnected) {
                onReady()
            }
        }
    }

    private func schedulePrefetchAfterRefresh(policy: RemotePrefetchPolicy, drafts: @escaping () -> [String: Data],
                                              isHostBusy: @escaping (UUID) -> Bool, requireConnected: Bool,
                                              onReady: @escaping () -> Void) {
        guard policy.enabled, !isApplying, !entries.isEmpty, !isTruncated,
              entries.count <= policy.maxFiles,
              let host = target?.host, !isHostBusy(host.id),
              !ProcessInfo.processInfo.isLowPowerModeEnabled,
              target?.sync.isNetworkConstrained != true else { return }
        let missing = Set(entries.map(\.path)).subtracting(files.keys).subtracting(loading)
        if missing.isEmpty {
            if hasLoadedDiffs { onReady() }
            return
        }
        guard cachedContentBytes < policy.maxBytes else {
            if hasLoadedDiffs { onReady() }
            return
        }
        let current = generation
        prefetchTask?.cancel()
        prefetchTask = Task { [weak self] in
            guard let self else { return }
            if policy.settleDelay > .zero {
                try? await Task.sleep(for: policy.settleDelay)
            }
            guard !Task.isCancelled, current == generation else { return }
            if await prefetchNow(policy: policy, drafts: drafts, isHostBusy: isHostBusy,
                                 requireConnected: requireConnected) {
                onReady()
            }
        }
    }

    /// Silent `changeList` refresh used by background prefetch; never writes `problem` on failure.
    private func silentRefresh(_ sync: HostSync, root: URL, host: ExecutionHostProfile,
                               refreshKey: RefreshKey, drafts: () -> [String: Data]) async -> Bool {
        // A visible refresh already reads the list, then schedules its own prefetch.
        guard !isApplying, !isRefreshing else { return false }
        generation += 1
        let current = generation
        if target?.root != root || target?.host.id != host.id || target?.sync !== sync {
            clear(cancellingPrefetch: false)
            target = nil
            lastRefreshKey = nil
        }
        do {
            let (source, project) = try sync.changesSource(root: root, host: host)
            let target = Target(sync: sync, root: root, host: host, source: source, project: project)
            self.target = target
            let (folder, list) = try await source.changeList()
            let key = Self.key(project, folder), storage = sync.retrievalFolder
            let remaining = await Task.detached(priority: .utility) {
                ChangeRetrieval.remaining(list, root: root, key: key, storage: storage)
            }.value
            guard current == generation, !Task.isCancelled, !isApplying else { return false }
            lastRefreshKey = refreshKey
            show(remaining, of: list, in: folder)
            problem = nil
            await compare(drafts(), priority: .utility, silent: true)
            return true
        } catch {
            return false
        }
    }

    /// Fetches any uncached eligible remote files within `policy`'s file-count and byte budgets.
    @discardableResult
    func prefetchNow(policy: RemotePrefetchPolicy, drafts: () -> [String: Data],
                     isHostBusy: (UUID) -> Bool = { _ in false },
                     requireConnected: Bool = false) async -> Bool {
        guard policy.enabled, !isApplying, let target, let list, let folder,
              !entries.isEmpty, !isTruncated, entries.count <= policy.maxFiles,
              !isHostBusy(target.host.id),
              !requireConnected || target.sync.isConnected(target.host),
              !ProcessInfo.processInfo.isLowPowerModeEnabled,
              !target.sync.isNetworkConstrained else { return false }
        let missing = Set(entries.map(\.path)).subtracting(files.keys).subtracting(loading)
        if missing.isEmpty {
            if items.isEmpty, !files.isEmpty { await compare(drafts(), priority: .utility, silent: true) }
            return hasLoadedDiffs
        }
        let remainingBudget = policy.maxBytes - cachedContentBytes
        guard remainingBudget > 0 else { return hasLoadedDiffs }
        let current = generation
        do {
            let result = try await target.source.contents(of: missing, in: list, folder: folder.id,
                                                          maxBytes: remainingBudget)
            guard current == generation, !Task.isCancelled, !isApplying,
                  !isHostBusy(target.host.id),
                  self.list?.revision == list.revision, self.list?.baseline == list.baseline else {
                return false
            }
            applyFetchedContents(result, in: list)
            await compare(drafts(), priority: .utility, silent: true)
            return hasLoadedDiffs
        } catch {
            return false
        }
    }

    private func applyFetchedContents(_ result: WorktreeChanges, in list: HostChangeList) {
        files.merge(result.files) { $1 }
        for file in result.omitted where file.reason != .overLimit {
            unreadable[file.path] = file.reason
        }
        if !result.omitted.isEmpty {
            let held = omitted.map(\.path) + entries.map(\.path)
            arrange(list.entries.filter { Set(held).contains($0.path) })
        }
    }

    private func clear(cancellingPrefetch: Bool = true) {
        if cancellingPrefetch {
            prefetchTask?.cancel()
            prefetchTask = nil
        }
        (list, folder, review, problem) = (nil, nil, nil, nil)
        (remaining, entries, omitted, items, files, unreadable) = ([], [], [], [:], [:], [:])
        includesYourEdits = []
        loading = []
        (commitFailure, commitOutput, failure, confirming) = (nil, nil, nil, nil)
        cancelDraft()
    }

    private func show(_ remaining: [HostChangeList.Entry], of list: HostChangeList, in folder: ManagedWorktreeStatus) {
        let known = Dictionary(uniqueKeysWithValues: (self.list?.entries ?? []).map { ($0.path, $0) })
        let same = Set(remaining.filter { known[$0.path] == $0 }.map(\.path))
        files = files.filter { same.contains($0.key) }
        items = items.filter { same.contains($0.key) }
        unreadable = unreadable.filter { same.contains($0.key) }
        self.list = list
        self.folder = folder
        self.remaining = remaining
        includesYourEdits = Set(remaining.filter(\.includesClientEdits).map(\.path))
        loading = []
        arrange(remaining)
        contentRevision += 1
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
        if let target, let lastRefreshKey, !isTruncated {
            target.sync.noteListedCount(entries.count, project: target.project, key: lastRefreshKey)
        }
    }

    private static func key(_ project: Identity<Workspace>, _ folder: ManagedWorktreeStatus) -> String { key(project, folder.id) }
    static func key(_ project: Identity<Workspace>, _ folder: String) -> String { "\(project.value)/\(folder)" }

    /// Compare what's loaded with the files here as they are now.
    func compare(_ drafts: [String: Data], priority: TaskPriority = .userInitiated, silent: Bool = false) async {
        guard let target, let list, let folder else { return }
        if files.isEmpty {
            review = nil
            items = [:]
            return
        }
        var result = WorktreeChanges(baseline: list.baseline, revision: list.revision.value)
        result.files = files
        let current = generation, root = target.root, storage = target.sync.retrievalFolder
        let key = Self.key(target.project, folder), position = folder.uses.count, compared = result
        do {
            let review = try await Task.detached(priority: priority) {
                try ChangeRetrieval(result: compared, root: root, drafts: drafts, key: key, position: position, offersTheirs: true,
                                    isPartial: true, storage: storage)
            }.value
            // Something loaded meanwhile compares again itself.
            guard current == generation, files == compared.files else { return }
            self.review = review
            items = Dictionary(uniqueKeysWithValues: review.items.map { ($0.id, $0) })
        } catch {
            if current == generation, !silent { problem = error.localizedDescription }
        }
    }

    func loadDiff(_ path: String, drafts: () -> [String: Data]) async {
        guard !isLoaded(path), !loading.contains(path) else { return }
        let wanted: Set<String> = [path]
        guard let target, let list, let folder else { return }
        let current = generation
        loading.formUnion(wanted)
        do {
            let result = try await target.source.contents(of: wanted, in: list, folder: folder.id)
            guard current == generation else { return }
            loading.subtract(wanted)
            problem = nil
            applyFetchedContents(result, in: list)
            await compare(drafts())
        } catch {
            guard current == generation else { return }
            loading.subtract(wanted)
            // Closing the diff cancels its load, which isn't a failure.
            guard !Task.isCancelled else { return }
            problem = error.localizedDescription
        }
    }

    // MARK: Actions

    /// Commit every change shown on the host, with its hooks, and bring the commit to the branch here.
    public func commitOnHost(_ context: RemoteChangesContext, message: String, expectedHost: UUID? = nil, thenPush: Bool = false) async {
        guard let target, let list, !remaining.isEmpty, !GitCommit.isBlank(message) else { return }
        if let expectedHost, target.host.id != expectedHost { return }
        await changeHostCommit(context, target.sync, target.host, "Committing on \(target.host.name)…") { [remaining] in
            try await target.sync.commitSyncedFolder(list, shown: remaining, message: message, options: commitOptions,
                                                     drafts: Set(context.drafts().keys), root: target.root, on: target.host)
            if thenPush { await context.push() }
        }
    }

    /// Try again to bring the commit made on `host` here.
    public func bringHostCommit(_ context: RemoteChangesContext, sync: HostSync, host: ExecutionHostProfile) async {
        await changeHostCommit(context, sync, host, "Bringing the commit here…") {
            try await sync.ready(for: context.root, on: host, purpose: .background).connection.close()
        }
    }

    /// Bring commits an agent or a terminal made on `host` to the branch here.
    public func bringCommits(_ context: RemoteChangesContext, sync: HostSync, host: ExecutionHostProfile) async {
        await changeHostCommit(context, sync, host, "Bringing commits here…") {
            // Also chosen from the location button's menu, without Changes open.
            do { try await sync.bringCommits(root: context.root, on: host) } catch {
                if !(error is CancellationError) { sync.bringProblem = error.localizedDescription }
            }
        }
    }

    /// Take the commit back on `host`. Its files stay changed there, and its message comes back.
    public func undoHostCommit(_ context: RemoteChangesContext, sync: HostSync, host: ExecutionHostProfile) async {
        await changeHostCommit(context, sync, host, "Undoing the commit…") {
            if let message = try await sync.undoSyncedCommit(root: context.root, on: host), GitCommit.isBlank(messages[host.id] ?? "") { messages[host.id] = message }
        }
    }

    private func changeHostCommit(_ context: RemoteChangesContext, _ sync: HostSync, _ host: ExecutionHostProfile, _ doing: String,
                                  _ body: () async throws -> Void) async {
        guard !isApplying else { return }
        prefetchTask?.cancel()
        prefetchTask = nil
        isApplying = true
        activity = doing
        isCommitting = true
        (problem, failure, commitFailure, commitOutput) = (nil, nil, nil, nil)
        // Loads still on their way would change what's being committed.
        generation += 1
        loading = []
        isRefreshing = false
        var failure: String?, output: String?
        do { try await body() } catch is CancellationError {} catch {
            // A commit that waits there says why itself.
            if !(error is HostSync.Paused) || sync.hostCommit(root: context.root, host: host.id) == nil { failure = error.localizedDescription }
            output = (error as? HostSync.CommitStopped)?.output
        }
        isCommitting = false
        await finish(context, sync, root: context.root, host: host, failure: failure, isCommit: true)
        if target?.root == context.root, target?.host.id == host.id { commitOutput = output }
    }

    /// The synced folder's ID, by which a commit there can be canceled.
    var folderID: String? { folder?.id }

    /// Ends what set `isApplying`: read the list again, then say what went wrong.
    private func finish(_ context: RemoteChangesContext, _ sync: HostSync, root: URL, host: ExecutionHostProfile, failure: String?, isCommit: Bool = false) async {
        isApplying = false
        activity = nil
        // Commits can come from another host than the one shown.
        let shown = next ?? (target.map { $0.root == root ? ($0.sync, root, $0.host, context.drafts) : nil } ?? nil) ?? (sync, root, host, context.drafts)
        next = nil
        await refresh(shown.sync, root: shown.root, host: shown.host, drafts: shown.drafts, force: true,
                      prefetchPolicy: context.prefetchPolicy, isHostBusy: context.isHostBusy,
                      onPrefetchReady: context.onPrefetchReady)
        guard shown.root == root, target.map({ $0.root == root }) ?? true else { return }
        let isShown = target?.host.id == host.id
        if isShown { self.failure = failure }
        if isCommit, isShown {
            commitFailure = failure
        } else if let failure {
            // Another host may have been picked meanwhile.
            context.onMoveError(isShown || failure.contains(host.name) ? failure : "\(host.name): \(failure)")
        }
    }

    /// Apply the host's version of `paths` to the local files, merged with local edits. One file that
    /// conflicts asks first (`confirming`), and `confirmed` is the answer. Among several, conflicting
    /// files stay on the host.
    func applyLocally(_ paths: Set<String>, _ context: RemoteChangesContext, confirmed: Confirmation? = nil, pane: String? = nil) async {
        guard !paths.isEmpty, !isApplying, let target, let list, let folder else { return }
        if let confirmed, confirmed.host != target.host.id { return }
        prefetchTask?.cancel()
        prefetchTask = nil
        isApplying = true
        activity = "Applying \(paths.count == 1 ? "1 file" : "\(paths.count) files") locally from \(target.host.name)…"
        (problem, failure, commitFailure, commitOutput) = (nil, nil, nil, nil)
        // Loads still on their way would change what's being applied.
        generation += 1
        loading = []
        isRefreshing = false
        var applied: [String: String] = [:]
        var failure: String?
        do {
            let latest = try await target.source.changeList().list
            let known = list.entries.filter { paths.contains($0.path) }
            guard latest.baseline == list.baseline, known.count == paths.count,
                  latest.entries.filter({ paths.contains($0.path) }) == known else {
                throw GitSnapshot.Failure.refused("Files changed on \(target.host.name). Check them and try again.")
            }
            var compared = WorktreeChanges(baseline: list.baseline, revision: list.revision.value)
            compared.files = files.filter { paths.contains($0.key) }
            let missing = paths.subtracting(compared.files.keys)
            if !missing.isEmpty {
                let result = try await target.source.contents(of: missing, in: list, folder: folder.id)
                compared.files.merge(result.files) { $1 }
                for file in result.omitted where file.reason != .overLimit { unreadable[file.path] = file.reason }
                if paths.count == 1, let reason = result.omitted.first?.reason {
                    throw GitSnapshot.Failure.refused("\(paths.first!) can’t be applied locally: \(reason.label).")
                }
            }
            let drafts = context.drafts(), root = target.root, position = folder.uses.count, wanted = compared
            let key = Self.key(target.project, folder), storage = target.sync.retrievalFolder
            // Reuse the reviewed local bytes and permissions so apply rejects a stale Replace.
            let review: ChangeRetrieval
            if let replacement = confirmed?.replacement {
                // Other files on the host may have changed since, which gives the list a new revision.
                guard replacement.result.baseline == wanted.baseline, replacement.result.files == wanted.files else {
                    throw GitSnapshot.Failure.refused("Files changed on \(target.host.name). Check them and try again.")
                }
                review = replacement
            } else {
                review = try await Task.detached(priority: .userInitiated) {
                    try ChangeRetrieval(result: wanted, root: root, drafts: drafts, key: key, position: position,
                                        offersTheirs: true, isPartial: true, storage: storage)
                }.value
            }
            var chosen = Set<String>()
            for item in review.items {
                if let warning = item.warning {
                    if paths.count == 1 { throw GitSnapshot.Failure.refused("\(item.id): \(warning)") }
                } else if item.caution != nil, confirmed == nil {
                    if paths.count == 1 { confirming = .init(path: item.id, host: target.host.id, replacement: review, pane: pane) }
                } else {
                    chosen.insert(item.id)
                }
            }
            try review.apply(chosen, latest: review.result, drafts: context.drafts()) { applied[$0] = $1 }
            let left = paths.count - applied.count
            if paths.count > 1, left > 0 {
                failure = "\(left == 1 ? "1 file" : "\(left) files") stayed on \(target.host.name). Apply \(left == 1 ? "it" : "them") one at a time to see why."
            }
        } catch {
            failure = error.localizedDescription
        }
        // A failure partway can leave some files written.
        if !applied.isEmpty {
            // Moving the last edit clears this host's badge. Keep Move to pointed at the
            // source until the person chooses another host.
            pickedHost = target.host.id
            entries.removeAll { applied[$0.path] != nil }
            omitted.removeAll { applied[$0.path] != nil }
            context.onApply()
            await target.sync.noteRetrieved(applied, for: target.root, from: target.host)
        }
        await finish(context, target.sync, root: target.root, host: target.host, failure: failure)
    }

    /// Leave unstaged and untracked edits only on `host`, and put the files here back to the last commit.
    func moveToHost(_ changes: [GitChange], _ context: RemoteChangesContext, sync: HostSync, host: ExecutionHostProfile) async {
        guard !changes.isEmpty, !isApplying, let service = context.service else { return }
        prefetchTask?.cancel()
        prefetchTask = nil
        isApplying = true
        activity = "Moving \(changes.count == 1 ? "1 file" : "\(changes.count) files") to \(host.name)…"
        (problem, failure, commitFailure, commitOutput) = (nil, nil, nil, nil)
        generation += 1
        loading = []
        isRefreshing = false
        let root = context.root
        var failure: String?
        do {
            guard try await service.operation() == nil else {
                throw GitServiceError.refused("Finish the merge, rebase or cherry-pick first.")
            }
            let asked = Set(changes.map(\.path)), drafts = context.drafts()
            // One that can't move says why. Among several, the rest still go.
            var versions: [String: String] = [:], untracked = Set<String>(), refused: [String] = []
            for change in try await service.status().changes where asked.contains(change.path) {
                do {
                    guard Self.isMovable(change) else {
                        throw GitServiceError.refused("\(change.path) has staged changes or a conflict. Unstage or resolve it first.")
                    }
                    guard drafts[change.path] == nil else {
                        throw GitServiceError.refused("\(change.path) has unsaved edits. Save it first.")
                    }
                    versions[change.path] = try Self.movableVersion(change.path, root: root)
                    if change.worktree == "?" { untracked.insert(change.path) }
                } catch { refused.append(error.localizedDescription) }
            }
            if let first = refused.first {
                failure = refused.count == 1 ? first : "\(refused.count) files stayed here. \(first)"
            }
            if !versions.isEmpty {
                let moving = versions
                var edited: [String] = []
                try await sync.keepOnHost(moving, untracked: untracked, root: root, host: host) {
                    let drafts = context.drafts()
                    // Someone may have saved or staged one meanwhile. It stays, and counts as changed on both sides.
                    let now = try await service.status().changes.filter {
                        moving[$0.path] != nil && Self.isMovable($0) && drafts[$0.path] == nil
                            && (try? Self.movableVersion($0.path, root: root)) == moving[$0.path]
                    }
                    edited = Set(moving.keys).subtracting(now.map(\.path)).sorted()
                    try await service.discard(now.filter { $0.worktree != "?" })
                    for change in now where change.worktree == "?" {
                        try FileManager.default.removeItem(at: root.appending(path: change.path))
                    }
                }
                if let first = edited.first { failure = "\(first) changed during the move, so it’s in both places." }
                context.onApply()
                // Updates the badge. If it can't happen yet, the next sync does it.
                try? await sync.ready(for: root, on: host, purpose: .background).connection.close()
            }
        } catch {
            failure = error.localizedDescription
            // Some files may have been put back.
            context.onApply()
        }
        await finish(context, sync, root: root, host: host, failure: failure)
    }

    /// Hosts whose synced copies follow a discard here.
    public struct DiscardReach {
        public var hosts: [ExecutionHostProfile] = []
        /// The host shown under Remote, which Move to uses, when it's one of them.
        public var shown: ExecutionHostProfile?

        public init() {}

        public func prompt(for changes: [GitChange]) -> GitDiscard.Prompt? {
            GitDiscard.prompt(for: changes, syncedTo: hosts.map(\.name), movable: shown?.name)
        }

        public func hunkPrompt(file: String) -> GitDiscard.Prompt { GitDiscard.hunkPrompt(file: file, syncedTo: hosts.map(\.name)) }

        @MainActor public func sync(_ sync: HostSync, root: URL) {
            for host in hosts { sync.noteSaved(in: root, savedPaths: [], on: host) }
        }
    }

    /// Every host whose synced copy follows a discard of `paths` here, whichever one is shown. Not one
    /// that has its own version of every path, which stays, or never got them.
    public func discardReach(of paths: [String], untracked: [String] = [], root: URL, chosenHost: UUID?, sync: HostSync) -> DiscardReach {
        var reach = DiscardReach()
        let synced = sync.hostsWithSyncedFolder(root: root)
        guard !synced.isEmpty else { return reach }
        reach.hosts = synced.filter { host in
            let record = sync.record(root: root, host: host.id)
            // A terminal can change a file after the last sync. Prefer the refreshed
            // Remote list, including omitted files, without counting retrieved versions.
            let own = ownFiles(of: host.id, sync: sync, root: root)
            return paths.contains { path in
                !own.contains(path) && (!untracked.contains(path) || record.choice(for: path) == .allowed)
            }
        }
        let shown = Self.activeHost(in: synced, chosenHost: chosenHost, pickedHost: pickedHost, sync: sync, root: root)
        reach.shown = reach.hosts.first { $0.id == shown.id }
        return reach
    }

    private static func isMovable(_ change: GitChange) -> Bool {
        !change.conflicted && (change.index == "." || change.index == "?") && ["M", "D", "?"].contains(change.worktree)
    }

    private static func movableVersion(_ path: String, root: URL) throws -> String {
        do { return try ChangeRetrieval.movableVersion(path, root: root) } catch {
            throw GitServiceError.refused("\(path) can’t be moved. Only text files up to 1 MB can come back from a host.")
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
    let refreshKey: RemoteChangesState.RefreshKey
    @Binding var pickedHost: UUID?
    let openRetrieve: () -> Void

    public var body: some View {
        let record = sync.record(root: context.root, host: host.id)
        let waitingCommit = sync.hostCommit(root: context.root, host: host.id)
        Section {
            if state.changedCount > 0, waitingCommit == nil, let commit = context.commit {
                SyncedCommitBox(state: state, context: context, commitContext: commit, host: host)
                    .listRowBackground(Color.clear)
            }
            if let activity = state.activity {
                HostCommitProgress(text: activity, cancel: state.folderID.flatMap { folder in
                    sync.committing.contains(folder) ? { Task { await sync.cancelCommit(folder, root: context.root, on: host) } } : nil
                })
                .listRowBackground(Color.clear)
            }
            if let failure = state.commitFailure {
                CommitFailureNote(failure: failure, output: state.commitOutput) { state.dismissCommitFailure() }.listRowBackground(Color.clear)
            }
            if let problem = state.problem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
                    .listRowBackground(Color.clear)
            }
            if let head = record.changes?.head {
                Label("Syncing is paused. \(record.changes?.commits?.summary ?? head)", systemImage: "pause.circle")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .listRowBackground(Color.clear)
                if record.changes?.commits != nil {
                    Button("Bring Commits Here") { Task { await state.bringCommits(context, sync: sync, host: host) } }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(state.isApplying || sync.activity[host.id] != nil)
                        .help("Add the commits made on \(host.name) to your branch here, then go on syncing")
                        .accessibilityIdentifier("PreBringHostCommits")
                        .listRowBackground(Color.clear)
                }
            }
            if let waitingCommit, let made = waitingCommit.made { waiting(waitingCommit, made) }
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
                        Text("Showing the first \(list.entries.count) of \(list.count) changed files. Commit includes all of them.")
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
                        yourEdits(file.path)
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

    /// A commit made there that this device doesn't have yet.
    @ViewBuilder private func waiting(_ commit: HostSyncRecord.HostCommit, _ made: SyncedCommit) -> some View {
        Group {
            if let additions = made.additions {
                HookAdditionsNote(additions: additions, detail: "It stays on \(host.name). Undo Commit keeps every edit there, so you can check them and commit again.")
            } else {
                Label("Commit \(made.commit.value.prefix(7)) is on \(host.name), not on this device yet." + (commit.problem.map { " " + $0 } ?? ""),
                      systemImage: commit.problem == nil ? "arrow.down.circle" : "exclamationmark.triangle")
                    .foregroundStyle(commit.problem == nil ? AnyShapeStyle(.primary) : AnyShapeStyle(.orange))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("PreHostCommitWaiting")
            }
            HStack(spacing: 8) {
                if made.additions == nil {
                    Button("Try Again") { Task { await state.bringHostCommit(context, sync: sync, host: host) } }
                }
                Button("Undo Commit") { Task { await state.undoHostCommit(context, sync: sync, host: host) } }
                    .help("Take the commit back on \(host.name) and keep its edits there")
                    .accessibilityIdentifier("PreHostCommitUndo")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(state.isApplying)
        }
        .listRowBackground(Color.clear)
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
                    Task {
                        await state.refresh(
                            sync, root: context.root, host: host, drafts: context.drafts,
                            refreshKey: refreshKey, force: true,
                            prefetchPolicy: context.prefetchPolicy, isHostBusy: context.isHostBusy,
                            onPrefetchReady: context.onPrefetchReady
                        )
                    }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .help("Check \(host.name) for changes")
                .accessibilityLabel("Refresh remote changes")
            }
            if !state.entries.isEmpty {
                Button("Apply All Locally") {
                    Task { await state.applyLocally(Set(state.entries.map(\.path)), context) }
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .disabled(state.isApplying)
                .help("Apply these changes from \(host.name) to your local files")
            }
            Menu {
                Button("Retrieve Changes…") { openRetrieve() }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            #if os(macOS)
            .menuStyle(.borderlessButton)
            #endif
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(state.isApplying)
            .help("Choose a saved result, or replace the host’s versions")
            .accessibilityLabel("More remote actions")
        }
    }

    private func applyLocallyButton(_ path: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: "plus.circle") }
            .buttonStyle(.borderless)
            .disabled(state.isApplying)
            .help("Apply Locally")
            .accessibilityLabel("Apply \(path) Locally")
    }

    @ViewBuilder private func yourEdits(_ path: String) -> some View {
        if state.includesYourEdits(path) {
            Text("Includes your edits")
                .font(.caption)
                .foregroundStyle(.paneSecondary)
                .help("The version on \(host.name) builds on edits you made here. Committing it there commits them too.")
        }
    }

    private func row(_ entry: HostChangeList.Entry) -> some View {
        let path = entry.path, item = state.items[path]
        let diff = SmartEntry.RemoteDiff(host: host.id, path: path).entry
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button { context.openDiff(diff, .forClick) } label: {
                    HStack(spacing: 6) {
                        GitStatusLabel(code: entry.code, compact: true)
                        Text(path).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 8)
                        if state.loading.contains(path) { ProgressView().controlSize(.small) }
                        let stat = GitLineStat(added: entry.added, removed: entry.removed)
                        if stat.isNonZero { GitLineStatLabel(stat: stat) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                applyLocallyButton(path) { Task { await state.applyLocally([path], context) } }
            }
            .contextMenu { ChangeOpenMenu { context.openDiff(diff, $0) } }
            yourEdits(path)
            if let warning = item?.warning { Text(warning).font(.caption).foregroundStyle(.orange) }
            if let caution = item?.caution {
                Text(caution + " Applying it locally asks before replacing your version.").font(.caption).foregroundStyle(.orange)
            }
        }
    }
}

public struct ChangeOpenMenu: View {
    let open: (LinkPlacement) -> Void
    public init(open: @escaping (LinkPlacement) -> Void) { self.open = open }

    public var body: some View {
        Button("Open as Popup") { open(.popup) }
        Button("Open in Pane") { open(.pane) }
        Button("Open to the Right") { open(.split(.right)) }
    }
}

public extension SmartEntry {
    struct RemoteDiff {
        public let host: UUID
        /// In `worktree` or the synced folder, or `/…` or `~/…` for a file elsewhere on the host.
        public let path: String
        /// The worktree it's in, by ID; nil for the synced folder.
        public let worktree: String?

        /// Outside the synced folder, so there is no version here and nothing to compare.
        public var isOutside: Bool { path.hasPrefix("/") || path.hasPrefix("~/") }
        /// Not a version of the file here: relative links in it mean nothing here.
        public var isApart: Bool { isOutside || worktree != nil }
        public var defaultMode: FileViewMode { isOutside ? .hostFile : .hostChanges }

        /// The file here that this one goes with; for a file outside, only its name and type mean anything.
        public func url(in root: URL) -> URL {
            isOutside ? URL(filePath: path.hasPrefix("~") ? "/" + path : path, directoryHint: .notDirectory)
                : root.appending(path: path, directoryHint: .notDirectory)
        }

        public init(host: UUID, path: String, worktree: String? = nil) {
            self.host = host
            self.path = path
            self.worktree = path.hasPrefix("/") || path.hasPrefix("~/") ? nil : worktree
        }

        public init?(_ id: String) {
            if id.hasPrefix("worktree-diff/") {
                let parts = id.split(separator: "/", maxSplits: 3, omittingEmptySubsequences: false)
                guard parts.count == 4, let host = UUID(uuidString: String(parts[1])) else { return nil }
                self.init(host: host, path: String(parts[3]), worktree: String(parts[2]))
                return
            }
            guard id.hasPrefix("remote-diff/") else { return nil }
            let parts = id.split(separator: "/", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3, let host = UUID(uuidString: String(parts[1])) else { return nil }
            self.init(host: host, path: String(parts[2]))
        }

        public var entry: SmartEntry {
            if let worktree { return SmartEntry(id: "worktree-diff/\(host)/\(worktree)/\(path)", kind: .diff, title: path, detail: "Worktree Changes") }
            return SmartEntry(id: "remote-diff/\(host)/\(path)", kind: .diff, title: path, detail: isOutside ? "Remote File" : "Remote Changes")
        }
    }
}

public struct ChangeDiffDocument<Content: View>: View {
    let change: RunFileChange
    let content: (SplitDiffDocument) -> Content
    @State private var document: SplitDiffDocument?

    public init(change: RunFileChange, @ViewBuilder content: @escaping (SplitDiffDocument) -> Content) {
        self.change = change
        self.content = content
    }

    public var body: some View {
        VStack(spacing: 0) {
            if change.hunks.isEmpty {
                ContentUnavailableView("No Changes to Show", systemImage: "plusminus",
                                       description: Text("No textual differences."))
            } else if let document {
                content(document)
            } else {
                ProgressView()
            }
        }
        .task(id: change.hunks) {
            document = nil
            let hunks = change.hunks
            let parsed = await Task.detached {
                SplitDiffDocument.parse(hunks.map(\.text).joined(separator: "\n"), insideFile: true)
            }.value
            if !Task.isCancelled { document = parsed }
        }
    }
}
