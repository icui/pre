import EditorCore
import PreCore
import PreHostClient
import PreWorkspaceUI
import SwiftUI

/// Uncommitted files of branches' worktrees on hosts: the list once it's shown, and a file's contents once it's opened. Kept by the
/// window, in memory only.
@MainActor
public final class HostBranchChanges: ObservableObject {
    @Published public private(set) var lists: [HostBranchPlace: HostChangeList] = [:]
    @Published private(set) var problems: [HostBranchPlace: String] = [:]
    @Published private(set) var refreshing: Set<HostBranchPlace> = []
    /// Why the last commit wasn't made, and what hooks or Git printed then.
    @Published public private(set) var failures: [HostBranchPlace: String] = [:]
    @Published public private(set) var outputs: [HostBranchPlace: String] = [:]
    @Published public var messages: [HostBranchPlace: String] = [:]
    @Published public var skipsHooks: Set<HostBranchPlace> = []
    @Published public var signsOff: Set<HostBranchPlace> = []
    /// Commits made here are signed.
    @Published private(set) var signsHere = false
    /// Contents by path, for the revision in `lists`.
    @Published private var contents: [HostBranchPlace: [String: RunFileChange]] = [:]
    @Published private var omitted: [HostBranchPlace: [String: WorktreeChanges.Omission.Reason]] = [:]
    private var undoMessages: [CommitID: String] = [:]

    public init() {}

    func change(_ path: String, in place: HostBranchPlace) -> RunFileChange? { contents[place]?[path] }
    func omission(_ path: String, in place: HostBranchPlace) -> WorktreeChanges.Omission.Reason? {
        omitted[place]?[path] ?? lists[place]?.entries.first { $0.path == path }?.omission
    }

    /// When another project opens in the window.
    public func reset() {
        (lists, problems, failures, outputs, messages) = ([:], [:], [:], [:], [:])
        (contents, omitted, skipsHooks, signsOff, undoMessages) = ([:], [:], [], [], [:])
    }

    /// Read the list of a branch's files, without their contents.
    public func refresh(_ branch: String, sync: HostBranchSync, root: URL, host: ExecutionHostProfile) async {
        let place = HostBranchPlace(host: host.id, branch: branch)
        refreshing.insert(place)
        defer { refreshing.remove(place) }
        do {
            let list = try await sync.connected(root, host) { try await $0.changes(inBranch: branch) }
            let signs = await sync.git.transfers.signs(root)
            guard !Task.isCancelled else { return }
            if signsHere != signs { signsHere = signs }
            if lists[place]?.revision != list.revision || lists[place]?.baseline != list.baseline { (contents[place], omitted[place]) = (nil, nil) }
            lists[place] = list
            problems[place] = nil
        } catch {
            if !Task.isCancelled { problems[place] = error.localizedDescription }
        }
    }

    /// Read one file's two versions, as the list has it.
    public func load(_ path: String, in branch: String, sync: HostBranchSync, root: URL, host: ExecutionHostProfile) async {
        let place = HostBranchPlace(host: host.id, branch: branch)
        guard let list = lists[place], change(path, in: place) == nil, omission(path, in: place) == nil, list.entries.contains(where: { $0.path == path }) else { return }
        do {
            let result = try await sync.connected(root, host) { connection in
                try await WorktreeChanges.collect { try await connection.review(branch: branch, after: $0 ?? .init(startOf: list.revision), paths: [path]) }
            }
            guard let result, result.baseline == list.baseline else { throw GitSnapshot.Failure.refused("The files changed. Refresh to see them.") }
            let review = await Task.detached(priority: .userInitiated) { RunReview(host: result, afterMessageID: nil, reported: [], elsewhere: []) }.value
            guard !Task.isCancelled, lists[place]?.revision == list.revision else { return }
            if let reason = result.omitted.first(where: { $0.path == path })?.reason { omitted[place, default: [:]][path] = reason }
            if let change = review.changes.first(where: { $0.path == path }) { contents[place, default: [:]][path] = change }
            problems[place] = nil
        } catch {
            if !Task.isCancelled { problems[place] = error.localizedDescription }
        }
    }

    /// Commit everything listed, there. `HostBranchSync.commit` then brings it here or leaves both tips to combine.
    public func commit(_ branch: String, message: String, sync: HostBranchSync, context: HostBranchContext, host: ExecutionHostProfile) async {
        let place = HostBranchPlace(host: host.id, branch: branch)
        guard let list = lists[place], !sync.isCommitting(branch, on: host.id) else { return }
        dismissFailure(place)
        let typed = messages[place]
        do {
            let result = try await sync.commit(branch, revision: list.revision, message: message, signingOff: signsOff.contains(place),
                                               skippingHooks: skipsHooks.contains(place), context, on: host)
            if result.commit != nil {
                // Undoing it brings the message back.
                if let additions = result.additions { undoMessages[additions.commit] = message }
                // The next one may have been typed while hooks ran.
                if messages[place] == typed { messages[place] = nil }
            } else {
                failures[place] = HostBranchSync.stopped(result, on: host.name)
                outputs[place] = result.output.isEmpty ? nil : TerminalText.plain(result.output)
            }
        } catch { failures[place] = error.localizedDescription }
        await refresh(branch, sync: sync, root: context.root, host: host)
    }

    func dismissFailure(_ place: HostBranchPlace) { (failures[place], outputs[place]) = (nil, nil) }

    func settle(_ additions: HookAdditions, in branch: String, undoing: Bool, sync: HostBranchSync, context: HostBranchContext, host: ExecutionHostProfile) async {
        guard await sync.settle(additions, in: branch, undoing: undoing, context, on: host) else { return }
        let place = HostBranchPlace(host: host.id, branch: branch), message = undoMessages.removeValue(forKey: additions.commit)
        if undoing, messages[place] == nil { messages[place] = message }
        await refresh(branch, sync: sync, root: context.root, host: host)
    }
}

/// Under the files here: what the branch checked out here has on each host. Only the branch's own files are read. Other branches
/// with uncommitted edits are named.
public struct HostBranchChangesView: View {
    @ObservedObject var sync: HostBranchSync
    @ObservedObject var state: HostBranchChanges
    let context: HostBranchContext
    /// The branch checked out here.
    let branch: String?
    let shortcutEnabled: Bool
    let openDiff: (SmartEntry, LinkPlacement) -> Void
    let switchBranch: (String) -> Void

    public init(sync: HostBranchSync, state: HostBranchChanges, context: HostBranchContext, branch: String?, shortcutEnabled: Bool = true,
                openDiff: @escaping (SmartEntry, LinkPlacement) -> Void, switchBranch: @escaping (String) -> Void) {
        self.sync = sync
        self.state = state
        self.context = context
        self.branch = branch
        self.shortcutEnabled = shortcutEnabled
        self.openDiff = openDiff
        self.switchBranch = switchBranch
    }

    public var body: some View {
        ForEach(sync.hosts.list.hosts) { host in
            if let branch, let status = sync.status(of: branch, root: context.root, host: host.id), hasNews(status, host.id) {
                HostBranchSection(sync: sync, state: state, context: context, host: host, status: status, shortcutEnabled: shortcutEnabled, openDiff: openDiff)
            }
            let others = sync.otherEditedBranches(besides: branch ?? "", root: context.root, host: host.id)
            if !others.isEmpty {
                Section {
                    ForEach(others) { other in
                        HStack(spacing: 6) {
                            Text(other.branch).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 8)
                            Button("Switch") { switchBranch(other.branch) }
                                .buttonStyle(.borderless)
                                .help("Check out \(other.branch) here to see its changes")
                        }
                    }
                    .listRowBackground(Color.clear)
                } header: { Text("Also Uncommitted on \(host.name)") }
            }
        }
    }

    /// Something to commit or combine, or that needs a look.
    private func hasNews(_ status: BranchWorktreeStatus, _ host: UUID) -> Bool {
        let relation = sync.standing(of: status.branch, root: context.root, host: host)?.relation
        return !status.isClean || status.hookAdditions != nil || status.isCommitting || sync.isCommitting(status.branch, on: host)
            || relation == .remoteAhead || relation == .diverged || state.failures[HostBranchPlace(host: host, branch: status.branch)] != nil
    }
}

private struct HostBranchSection: View {
    private struct Key: Hashable {
        let place: HostBranchPlace
        let changed: Int?
        let staged: Int
        let head: CommitID?
        let conflicts: [String]?
        let isCommitting: Bool
        let ended: Int
    }

    @ObservedObject var sync: HostBranchSync
    @ObservedObject var state: HostBranchChanges
    let context: HostBranchContext
    let host: ExecutionHostProfile
    let status: BranchWorktreeStatus
    let shortcutEnabled: Bool
    let openDiff: (SmartEntry, LinkPlacement) -> Void

    private var branch: String { status.branch }
    private var place: HostBranchPlace { HostBranchPlace(host: host.id, branch: branch) }
    private var list: HostChangeList? { state.lists[place] }
    private var entries: [HostChangeList.Entry] { list?.entries ?? [] }
    private var isCommitting: Bool { sync.isCommitting(branch, on: host.id) || status.isCommitting }
    private var isBusy: Bool { isCommitting || sync.activity[host.id] != nil }
    private var isMerging: Bool { status.operation == "merge" }

    var body: some View {
        Section {
            Group {
                if !entries.isEmpty || isMerging, status.problem == nil, status.hookAdditions == nil { commitBox }
                if isCommitting {
                    HostCommitProgress(text: "Committing on \(host.name)…") { Task { await sync.cancelCommit(branch, root: context.root, on: host) } }
                }
                if let failure = state.failures[place] { CommitFailureNote(failure: failure, output: state.outputs[place]) { state.dismissFailure(place) } }
                if let problem = status.problem ?? state.problems[place] ?? sync.problem(root: context.root, host: host.id) {
                    Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                }
                if let additions = status.hookAdditions {
                    HookAdditionsNote(additions: additions, detail: "Undo Commit keeps every edit, so you can check them and commit again. The commit doesn’t come to this device until you choose.")
                    buttons {
                        Button("Undo Commit") { settle(additions, undoing: true) }
                        Button("Keep Commit") { settle(additions, undoing: false) }
                    }
                }
                operation
                if status.operation == nil, let standing = sync.standing(of: branch, root: context.root, host: host.id) { commits(standing) }
                ForEach(entries) { row($0) }
                if let list, list.count > list.entries.count {
                    Text("Showing the first \(list.entries.count) of \(list.count) changed files. Commit includes all of them.")
                        .font(.caption).foregroundStyle(.paneSecondary)
                }
                if let path = list?.stagedOnly.first {
                    Text("\(path) has a staged version that differs from the file. Commit or unstage it in a terminal there first.")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
            .listRowBackground(Color.clear)
        } header: { header }
        .task(id: Key(place: place, changed: status.changedFiles, staged: status.stagedOnly, head: status.head, conflicts: status.conflicts,
                      isCommitting: status.isCommitting, ended: sync.workEnded[host.id] ?? 0)) { await refresh() }
        .task(id: status.isCommitting) {
            // Nothing says when a commit another device started is done.
            while status.isCommitting, !sync.isCommitting(branch, on: host.id), (try? await Task.sleep(for: .seconds(5))) != nil {
                await sync.refresh(context, on: host)
            }
        }
    }

    private func refresh() async { await state.refresh(branch, sync: sync, root: context.root, host: host) }

    private var header: some View {
        HStack(spacing: 6) {
            Label("\(branch) · \(host.name)", systemImage: "server.rack").lineLimit(1).truncationMode(.middle)
            if !entries.isEmpty {
                Text("\(list?.count ?? entries.count)").font(.caption.monospacedDigit()).foregroundStyle(.paneSecondary)
                let total = GitLineStat(added: entries.reduce(0) { $0 + $1.added }, removed: entries.reduce(0) { $0 + $1.removed })
                if total.isNonZero { GitLineStatLabel(stat: total) }
            }
            Spacer(minLength: 8)
            if state.refreshing.contains(place) {
                ProgressView().controlSize(.small)
            } else {
                Button("Refresh", systemImage: "arrow.clockwise") {
                    Task {
                        await sync.refresh(context, on: host)
                        await refresh()
                    }
                }
                .labelStyle(.iconOnly).buttonStyle(.borderless).font(.caption)
                .help("Check \(host.name) for changes")
            }
            Menu {
                HostBranchActions(sync: sync, context: context, host: host, status: status)
            } label: { Image(systemName: "ellipsis.circle") }
                #if os(macOS)
                .menuStyle(.borderlessButton)
                #endif
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("Worktree actions")
        }
        .accessibilityIdentifier("PreHostBranchSection")
    }

    /// A merge in progress there, or something only a terminal there can finish.
    @ViewBuilder private var operation: some View {
        if isMerging {
            let conflicts = status.conflicts ?? []
            Label(conflicts.isEmpty ? "Merging · No conflicts left. Commit to finish." : "Merging · \(conflicts.count == 1 ? "1 file" : "\(conflicts.count) files") to resolve",
                  systemImage: conflicts.isEmpty ? "checkmark.circle" : "exclamationmark.triangle")
                .foregroundStyle(conflicts.isEmpty ? AnyShapeStyle(.primary) : AnyShapeStyle(.orange))
                .help(conflicts.joined(separator: "\n"))
            buttons {
                if !conflicts.isEmpty, sync.openChat != nil {
                    Button("Resolve with Chat") { sync.openResolvingChat(branch, conflicts, on: host) }
                        .help("Open a new chat in this worktree with a prompt to send")
                }
                Button("Cancel Merge…") { Task { await sync.cancelMerge(branch, context, on: host) } }
            }
        } else if let operation = status.operation {
            Label("A \(operation) is in progress. Finish or cancel it in a terminal there.", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
        }
    }

    /// Commits only one side has.
    @ViewBuilder private func commits(_ standing: HostBranchStanding) -> some View {
        switch standing.relation {
        case .equal, .localAhead: EmptyView()
        case .remoteAhead:
            Label("\(Self.count(standing.hostCommits)) not on this device", systemImage: "arrow.down.circle").help(standing.hostCommits.joined(separator: "\n"))
            if !standing.blocking.isEmpty {
                Label("In the way on this device: \(standing.blocking.prefix(5).joined(separator: ", "))\(standing.blocking.count > 5 ? " and \(standing.blocking.count - 5) more" : ""). Commit, move or discard them first.",
                      systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            buttons { Button("Bring Commits Here") { Task { await sync.pull(branch, context, on: host) } } }
        case .diverged:
            Label("New commits on both sides: \(standing.localCommits.count) here, \(standing.hostCommits.count) on \(host.name)", systemImage: "arrow.triangle.branch")
                .foregroundStyle(.orange)
                .help("Here:\n\(standing.localCommits.joined(separator: "\n"))\n\n\(host.name):\n\(standing.hostCommits.joined(separator: "\n"))")
                .accessibilityIdentifier("PreHostBranchDiverged")
            buttons {
                Button("Merge Host into Local") { resolve(.mergeHostIntoLocal) }
                Button("Merge Local into Host") { resolve(.mergeLocalIntoHost) }
                    .disabled(!status.isClean)
                    .help(status.isClean ? "Merge there and bring the result here" : "Commit the files on \(host.name) first")
                Button("Reset Host to Local…", role: .destructive) { resolve(.resetHost) }
            }
        }
    }

    private static func count(_ commits: [String]) -> String { commits.count == 1 ? "1 commit" : "\(commits.count) commits" }

    private func resolve(_ resolution: HostBranchSync.Resolution) { Task { await sync.resolve(resolution, branch, context, on: host) } }

    private func settle(_ additions: HookAdditions, undoing: Bool) {
        Task { await state.settle(additions, in: branch, undoing: undoing, sync: sync, context: context, host: host) }
    }

    /// Side by side where they fit.
    private func buttons(@ViewBuilder _ content: () -> some View) -> some View {
        let content = content().lineLimit(1).buttonStyle(.bordered).controlSize(.small).disabled(isBusy)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { content }
            VStack(alignment: .leading, spacing: 6) { content }
        }
    }

    private func row(_ entry: HostChangeList.Entry) -> some View {
        let diff = SmartEntry.HostBranchFile(place, path: entry.path).entry
        return Button { openDiff(diff, .forClick) } label: {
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
        .contextMenu { ChangeOpenMenu { openDiff(diff, $0) } }
    }

    private var commitBox: some View {
        let written = isMerging ? "Merge into \(branch)" : ""
        let message = state.messages[place] ?? written, hasConflicts = status.conflicts?.isEmpty == false
        let count = list?.count ?? entries.count
        let notes = [state.signsHere ? "Unsigned, as it’s made on the host" : nil, state.signsOff.contains(place) ? "Signed off" : nil,
                     state.skipsHooks.contains(place) ? "Hooks skipped" : nil].compactMap { $0 }
        return CommitMessageBox(
            message: Binding(get: { state.messages[place] ?? written }, set: { state.messages[place] = $0 }),
            isDisabled: isBusy || hasConflicts || list == nil || state.refreshing.contains(place) || GitCommit.isBlank(message), optionsDisabled: isBusy,
            hostBox: "branch \(host.id) \(branch)", shortcutEnabled: shortcutEnabled, identifier: "PreHostBranchCommit"
        ) {
            Task { await state.commit(branch, message: message, sync: sync, context: context, host: host) }
        } leading: {
            NoCommitScope()
        } options: {
            Toggle("Sign Off", isOn: contains(\.signsOff))
            Toggle("Skip Hooks", isOn: contains(\.skipsHooks))
        } caption: {
            Text(hasConflicts ? "Resolve the conflicts to commit."
                 : (["Commits \(count == 1 ? "1 file" : "\(count) files") to \(branch) on \(host.name)"] + notes).joined(separator: " · "))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func contains(_ places: ReferenceWritableKeyPath<HostBranchChanges, Set<HostBranchPlace>>) -> Binding<Bool> {
        Binding(get: { state[keyPath: places].contains(place) }, set: {
            if $0 { state[keyPath: places].insert(place) } else { state[keyPath: places].remove(place) }
        })
    }
}

public extension SmartEntry {
    /// An uncommitted file in a branch's worktree on a host.
    struct HostBranchFile: Equatable {
        public let place: HostBranchPlace
        public let path: String

        public init(_ place: HostBranchPlace, path: String) {
            self.place = place
            self.path = path
        }

        /// Branch names have slashes, so the name is escaped.
        public init?(_ id: String) {
            let parts = id.split(separator: "/", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 4, parts[0] == "branch-diff", let host = UUID(uuidString: parts[1]), let branch = parts[2].removingPercentEncoding else { return nil }
            self.init(HostBranchPlace(host: host, branch: branch), path: parts[3])
        }

        public var entry: SmartEntry {
            let branch = place.branch.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? place.branch
            return SmartEntry(id: "branch-diff/\(place.host)/\(branch)/\(path)", kind: .diff, title: path, detail: "Changes on \(place.branch)")
        }
    }
}

/// One file's uncommitted changes in a branch's worktree on a host, read when it's opened and after each run there.
public struct HostBranchFilePane<Diff: View>: View {
    let file: SmartEntry.HostBranchFile
    @ObservedObject var state: HostBranchChanges
    @ObservedObject var sync: HostBranchSync
    let root: URL
    let diff: (SplitDiffDocument) -> Diff
    @State private var requests = 0

    private struct LoadKey: Hashable {
        let place: HostBranchPlace
        let requests: Int
        let ended: Int
    }

    /// A refresh anywhere can drop the contents shown, so they're read again after each one.
    private struct ContentsKey: Hashable {
        let path: String
        let isRefreshing: Bool
        let revision: CommitID?
    }

    public init(file: SmartEntry.HostBranchFile, state: HostBranchChanges, sync: HostBranchSync, root: URL, @ViewBuilder diff: @escaping (SplitDiffDocument) -> Diff) {
        self.file = file
        self.state = state
        self.sync = sync
        self.root = root
        self.diff = diff
    }

    private var isRefreshing: Bool { state.refreshing.contains(file.place) }

    public var body: some View {
        if let host = sync.hosts.list.hosts.first(where: { $0.id == file.place.host }) {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Label("\(host.name) · \(file.place.branch) · Read Only", systemImage: "server.rack").lineLimit(1)
                    Spacer(minLength: 8)
                    if isRefreshing { ProgressView().controlSize(.small) }
                    Button("Refresh", systemImage: "arrow.clockwise") { requests += 1 }
                        .labelStyle(.iconOnly).disabled(isRefreshing).help("Check \(host.name) again")
                }
                .buttonStyle(.borderless)
                .font(.callout)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                Divider()
                content(host).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .task(id: LoadKey(place: file.place, requests: requests, ended: sync.workEnded[host.id] ?? 0)) {
                await state.refresh(file.place.branch, sync: sync, root: root, host: host)
            }
            .task(id: ContentsKey(path: file.path, isRefreshing: isRefreshing, revision: state.lists[file.place]?.revision)) {
                guard !isRefreshing else { return }
                await state.load(file.path, in: file.place.branch, sync: sync, root: root, host: host)
            }
        } else {
            ContentUnavailableView("Host Unavailable", systemImage: "server.rack", description: Text("This host is no longer in Settings › Hosts."))
        }
    }

    @ViewBuilder private func content(_ host: ExecutionHostProfile) -> some View {
        if let change = state.change(file.path, in: file.place) {
            ChangeDiffDocument(change: change, content: diff)
        } else if let omission = state.omission(file.path, in: file.place) {
            ContentUnavailableView("Can’t Show These Changes", systemImage: "eye.slash", description: Text(omission.label))
        } else if let problem = state.problems[file.place] {
            ContentUnavailableView {
                Label("Can’t Show the File on \(host.name)", systemImage: "exclamationmark.triangle")
            } description: { Text(problem) } actions: { Button("Try Again") { requests += 1 } }
        } else if let list = state.lists[file.place], !isRefreshing, !list.entries.contains(where: { $0.path == file.path }) {
            ContentUnavailableView("No Uncommitted Changes", systemImage: "checkmark.circle", description: Text("The file on \(host.name) matches its last commit."))
        } else { ProgressView() }
    }
}
