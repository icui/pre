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
        let conflicts: [String]?
        /// Hooks can change and stage files without a commit.
        let isCommitting: Bool
        let ended: Int
    }

    /// Read again when a worktree's commits or anything in the repository here changes.
    struct BranchesKey: Hashable {
        let root: URL
        let localRevision: Int
        let commits: [String]

        @MainActor init(_ sync: HostSync, root: URL, localRevision: Int) {
            (self.root, self.localRevision) = (root, localRevision)
            commits = sync.hostsWithWorktrees(root: root).flatMap { host in
                sync.worktrees(root: root, host: host.id).map { "\($0.id) \(sync.returned($0.id, root: root, host: host.id)?.commit?.value ?? "")" }
            }
        }
    }

    /// What each worktree's branch has, as far as it's here, that the branch it started from doesn't.
    @Published private(set) var branches: [String: GitBranchComparison] = [:]
    /// The commits and bases compared in `branches`.
    private var compared: [String: String] = [:]
    @Published public private(set) var lists: [String: HostChangeList] = [:]
    @Published private(set) var problems: [String: String] = [:]
    @Published private(set) var refreshing: Set<String> = []
    /// Why the last commit in a worktree wasn't made.
    @Published public private(set) var failures: [String: String] = [:]
    /// What hooks or Git printed then.
    @Published public private(set) var outputs: [String: String] = [:]
    /// Worktrees whose commits skip the checking hooks, until it's turned off.
    @Published public var skipsHooks: Set<String> = []
    @Published public var messages: [String: String] = [:]
    /// Contents by worktree and path, for the revision in `lists`.
    @Published private var changes: [String: [String: RunFileChange]] = [:]
    @Published private var omitted: [String: [String: WorktreeChanges.Omission.Reason]] = [:]

    func change(_ path: String, in worktree: String) -> RunFileChange? { changes[worktree]?[path] }
    func omission(_ path: String, in worktree: String) -> WorktreeChanges.Omission.Reason? {
        omitted[worktree]?[path] ?? lists[worktree]?.entries.first { $0.path == path }?.omission
    }

    func reset() {
        (lists, problems, failures, outputs, messages, changes, omitted) = ([:], [:], [:], [:], [:], [:], [:])
        skipsHooks = []
        (branches, compared) = ([:], [:])
    }

    func compareBranches(_ sync: HostSync, root: URL, service: (any GitService)?) async {
        let hosts = sync.hostsWithWorktrees(root: root)
        for host in hosts { await sync.settleBranches(root: root, host: host.id) }
        let targets = hosts.flatMap { sync.worktrees(root: root, host: $0.id) }.compactMap { sync.branchTarget($0.id, root: root) }
        guard let service, !targets.isEmpty, let refs = try? await service.branchRefs() else { return }
        for target in targets {
            let base = target.base(in: refs.map(\.name))
            let key = "\(target.commit) \(refs.first { $0.name == base }?.commit ?? base)"
            guard compared[target.worktree] != key else { continue }
            let comparison = try? await service.compareBranch(base: base, branch: target.commit)
            guard !Task.isCancelled else { return }
            (branches[target.worktree], compared[target.worktree]) = (comparison, comparison == nil ? nil : key)
        }
    }

    /// Commits on the worktree's branch that the branch it started from doesn't have here, as far as is known.
    func unmergedCommits(_ status: ManagedWorktreeStatus, isHere: Bool) -> Int {
        isHere ? branches[status.id]?.commitCount ?? status.newCommits : status.newCommits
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

    public func commit(_ worktree: String, holdsHost: Bool = false, sync: HostSync, root: URL, host: ExecutionHostProfile) async {
        guard let list = lists[worktree], !sync.committing.contains(worktree) else { return }
        (failures[worktree], outputs[worktree]) = (nil, nil)
        let message = messages[worktree]
        do {
            let result = try await sync.commit(worktree, revision: list.revision, message: message ?? "",
                                               skippingHooks: skipsHooks.contains(worktree), holdsHost: holdsHost, root: root, on: host)
            if result.commit != nil {
                // Undoing it brings the message back.
                if let additions = result.additions { undoMessages[additions.commit] = message }
                // The next one may have been typed while hooks ran.
                if messages[worktree] == message { messages[worktree] = nil }
            } else {
                failures[worktree] = result.isCanceled ? "Commit canceled. Nothing was committed."
                    : "A hook or Git on \(host.name) stopped the commit. Check the files, then commit again."
                outputs[worktree] = result.output.isEmpty ? nil : TerminalText.plain(result.output)
            }
        } catch { failures[worktree] = error.localizedDescription }
        await refresh(worktree, sync: sync, root: root, host: host)
    }

    private var undoMessages: [CommitID: String] = [:]

    public func settle(_ additions: HookAdditions, in worktree: String, undoing: Bool, sync: HostSync, root: URL, host: ExecutionHostProfile) async {
        await sync.settle(additions, in: worktree, undoing: undoing, root: root, on: host)
        // Still there when that failed.
        guard sync.status(of: worktree, root: root, host: host.id)?.branch?.hookAdditions?.commit != additions.commit else { return }
        let message = undoMessages.removeValue(forKey: additions.commit)
        if undoing, messages[worktree] == nil { messages[worktree] = message }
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

    /// Those with something to commit or merge, or that need a look.
    private var rows: [Row] {
        sync.hostsWithWorktrees(root: context.root).flatMap { host in
            sync.worktrees(root: context.root, host: host.id)
                .filter {
                    $0.changedFiles != 0 || $0.isOnOtherBranch || $0.problem != nil || $0.conflicts != nil || $0.isCommitting
                        || $0.branch?.hookAdditions != nil || sync.committing.contains($0.id) || state.failures[$0.id] != nil
                        || state.unmergedCommits($0, isHere: sync.hasAllCommits(of: $0, root: context.root, host: host.id)) > 0
                }.map { Row(host: host, status: $0) }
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
    private var isCommitting: Bool { sync.committing.contains(status.id) || status.isCommitting }
    private var isBusy: Bool { isCommitting || sync.activity[host.id] != nil }

    var body: some View {
        Section {
            Group {
                if let problem = status.problem ?? state.problems[status.id] {
                    Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                }
                if status.isOnOtherBranch {
                    Label("\(status.currentBranch.map { "This worktree is now on \($0)" } ?? "This worktree is on no branch"), not \(branch). To commit here and get new commits on this device, switch back to \(branch) in a terminal there.",
                          systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
                commits
                if isCommitting { committing }
                if let additions = status.branch?.hookAdditions { added(additions) }
                merging
                ForEach(entries) { row($0) }
                if let list = state.lists[status.id], list.count > list.entries.count {
                    Text("Showing the first \(list.entries.count) of \(list.count) changed files. Commit includes all of them.")
                        .font(.caption).foregroundStyle(.paneSecondary)
                }
                if let path = state.lists[status.id]?.stagedOnly.first {
                    Text("\(path) has a staged version that differs from the file. Commit or unstage it in a terminal there first.")
                        .font(.caption).foregroundStyle(.orange)
                }
                if let failure = state.failures[status.id] { failed(failure) }
                if !entries.isEmpty || status.conflicts != nil, !status.isOnOtherBranch, status.problem == nil, status.branch?.hookAdditions == nil { commitBox }
            }
            .listRowBackground(Color.clear)
        } header: { header }
        .task(id: HostWorktreeChanges.Key(worktree: status.id, changed: status.changedFiles, head: status.head, conflicts: status.conflicts, isCommitting: status.isCommitting, ended: sync.workEnded[host.id] ?? 0)) {
            await refresh()
        }
        .task(id: status.isCommitting) {
            // Nothing says when a commit another device started, or one from before a restart, is done.
            while status.isCommitting, !sync.committing.contains(status.id), (try? await Task.sleep(for: .seconds(5))) != nil {
                await sync.refreshWorktrees(root: context.root, on: host)
            }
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

    /// What's committed there, whether it's here, and how the local branch stands.
    @ViewBuilder private var commits: some View {
        let here = sync.returned(status.id, root: context.root, host: host.id)
        let hasAll = sync.hasAllCommits(of: status, root: context.root, host: host.id)
        let count = state.unmergedCommits(status, isHere: hasAll)
        if count > 0 {
            HStack(spacing: 6) {
                Label((count == 1 ? "1 commit" : "\(count) commits") + (hasAll ? " · On this device" : " · Not all on this device yet"),
                      systemImage: hasAll ? "checkmark.circle" : "arrow.down.circle")
                    .accessibilityIdentifier("PreWorktreeCommits")
                Spacer(minLength: 8)
                if sync.returning.contains(status.id) { ProgressView().controlSize(.small) }
                if here?.commit != nil {
                    Button("Branch Changes") { context.showBranch(status.id) }
                        .buttonStyle(.borderless)
                        .help("Show everything committed on \(branch)")
                        .accessibilityIdentifier("PreWorktreeBranchChanges")
                }
            }
        }
        if count > 0, let hold = here?.hold {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Label(hold.explanation(branch: branch, host: host.name), systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                if hold == .deletedHere {
                    Spacer(minLength: 0)
                    Button("Bring Branch Back") { Task { await sync.settleBranches(root: context.root, host: host.id, restoring: status.id) } }
                        .buttonStyle(.borderless)
                }
            }
        }
        if let problem = here?.problem {
            Label("Couldn’t bring the commits to this device: \(problem)", systemImage: "exclamationmark.triangle").foregroundStyle(.red)
        }
    }

    private var committing: some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.small)
            Text("Committing on \(host.name)…")
            Spacer(minLength: 8)
            Button("Cancel Commit") { Task { await sync.cancelCommit(status.id, root: context.root, on: host) } }
                .buttonStyle(.borderless)
                .help("Stop the commit and the hook it’s running")
                .accessibilityIdentifier("PreWorktreeCancelCommit")
        }
    }

    /// Files in the last commit that nobody chose.
    @ViewBuilder private func added(_ additions: HookAdditions) -> some View {
        HookAdditionsNote(additions: additions, detail: "Undo Commit keeps every edit, so you can check them and commit again. The commit doesn’t come to this device until you choose.")
        buttons {
            Button("Undo Commit") { settle(additions, undoing: true) }.accessibilityIdentifier("PreWorktreeUndoCommit")
            Button("Keep Commit") { settle(additions, undoing: false) }.accessibilityIdentifier("PreWorktreeKeepCommit")
        }
    }

    private func settle(_ additions: HookAdditions, undoing: Bool) {
        Task { await state.settle(additions, in: status.id, undoing: undoing, sync: sync, root: context.root, host: host) }
    }

    private func failed(_ failure: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(failure).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            if let output = state.outputs[status.id] {
                CommitOutput(text: output)
            }
        }
        .font(.caption)
    }

    /// Merging it into the branch it started from, or the merge in progress there.
    @ViewBuilder private var merging: some View {
        if status.problem == nil, !status.isOnOtherBranch, let base = status.branch?.baseBranch {
            if let conflicts = status.conflicts {
                Label(conflicts.isEmpty ? "Merging \(base) · No conflicts left. Commit to finish." : "Merging \(base) · \(conflicts.count == 1 ? "1 file" : "\(conflicts.count) files") to resolve",
                      systemImage: conflicts.isEmpty ? "checkmark.circle" : "exclamationmark.triangle")
                    .foregroundStyle(conflicts.isEmpty ? AnyShapeStyle(.primary) : AnyShapeStyle(.orange))
                    .help(conflicts.joined(separator: "\n"))
                    .accessibilityIdentifier("PreWorktreeConflicts")
                buttons {
                    if !conflicts.isEmpty {
                        Button("Resolve with Chat") { sync.openResolvingChat(status, conflicts, on: host) }
                            .help("Open a new chat in this worktree with a prompt to send")
                    }
                    Button("Cancel Merge…") { Task { await sync.cancelMerge(status, root: context.root, on: host) } }
                }
            } else {
                buttons {
                    Button("Merge into \(base)…") { merge(deleting: false) }.accessibilityIdentifier("PreWorktreeMerge")
                    Button("Merge and Delete…") { merge(deleting: true) }.accessibilityIdentifier("PreWorktreeMergeAndDelete")
                }
            }
        }
    }

    /// Side by side where they fit.
    private func buttons(@ViewBuilder _ content: () -> some View) -> some View {
        let content = content().lineLimit(1).buttonStyle(.bordered).controlSize(.small).disabled(isBusy)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { content }
            VStack(alignment: .leading, spacing: 6) { content }
        }
    }

    private func merge(deleting: Bool) {
        Task { await sync.mergeWorktree(status.id, deleting: deleting, on: host, context: context) }
    }

    private func row(_ entry: HostChangeList.Entry) -> some View {
        let diff = SmartEntry.RemoteDiff(host: host.id, path: entry.path, worktree: status.id).entry
        return Button { context.openDiff(diff, .forClick) } label: {
            HStack(spacing: 6) {
                GitStatusLabel(code: entry.statusCode)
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
        // As Git would name the merge.
        let written = status.conflicts == nil ? "" : "Merge branch '\(status.branch?.baseBranch ?? "")' into \(branch)"
        let message = Binding(get: { state.messages[status.id] ?? written }, set: { state.messages[status.id] = $0 })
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
                Menu {
                    Toggle("Skip Hooks", isOn: Binding(get: { state.skipsHooks.contains(status.id) }, set: { skips in
                        if skips { state.skipsHooks.insert(status.id) } else { state.skipsHooks.remove(status.id) }
                    }))
                } label: { Image(systemName: "ellipsis.circle") }
                    #if os(macOS)
                    .menuStyle(.borderlessButton)
                    #endif
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Commit options")
                    .accessibilityLabel("Commit options")
                Button("Commit") { Task {
                    state.messages[status.id] = message.wrappedValue
                    await state.commit(status.id, sync: sync, root: context.root, host: host)
                } }
                    .disabled(isBusy || status.conflicts?.isEmpty == false || state.refreshing.contains(status.id) || message.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("PreWorktreeCommit")
            }
            Text(status.conflicts?.isEmpty == false ? "Resolve the conflicts to commit." : "Commits every file above to \(branch) on \(host.name), with your name and email, unsigned. " + (state.skipsHooks.contains(status.id) ? "Hooks skipped." : "Hooks active there run."))
                .font(.caption).foregroundStyle(.paneSecondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Files hooks added to a commit that nobody chose.
struct HookAdditionsNote: View {
    let additions: HookAdditions
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("A hook added \(additions.count == 1 ? "a file" : "\(additions.count) files") you didn’t choose to the last commit:", systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange)
            Text(additions.files.prefix(10).joined(separator: "\n") + (additions.count > 10 ? "\n…and \(additions.count - 10) more" : "")).textSelection(.enabled)
            Text(detail).font(.caption).foregroundStyle(.paneSecondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("PreWorktreeHookAdditions")
    }
}

/// What Git or a hook on a host printed when it stopped a commit.
struct CommitOutput: View {
    let text: String

    var body: some View {
        ScrollView {
            Text(text).font(.caption.monospaced()).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding(6)
        }
        .frame(maxHeight: 160)
        .fixedSize(horizontal: false, vertical: true)
        .paneInputSurface()
        .accessibilityIdentifier("PreWorktreeCommitOutput")
    }
}

extension ReturnedBranch.Hold {
    /// Why the local branch isn't updated.
    func explanation(branch: String, host: String) -> String {
        switch self {
        case .deletedHere: "The branch \(branch) was deleted or renamed on this device, so Pre doesn’t update it."
        case .nameTaken: "This device already has another branch named \(branch), so Pre left it alone. Rename it to get this worktree’s branch."
        case .changedHere: "The branch \(branch) on this device has commits of its own or was moved, so Pre doesn’t update it. To get the version on \(host), rename the local branch first."
        case .rewritten: "The history of \(branch) was rewritten on \(host), so the branch on this device keeps the earlier commits. To get the new version, rename the local branch first."
        case .checkedOut: "The branch \(branch) is checked out on this device, so Pre doesn’t update it. Switch to another branch here first."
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
