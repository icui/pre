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
    /// Files left out of the next commit.
    @Published public private(set) var leftOut: [HostBranchPlace: Set<String>] = [:]
    /// The commit the next one replaces. It counts only while it's the last one.
    @Published private var amends: [HostBranchPlace: CommitID] = [:]
    /// The message Amend filled in, taken out again if it wasn't edited.
    private var amendPrefills: [HostBranchPlace: String] = [:]
    /// Commits made here are signed.
    @Published private(set) var signsHere = false
    /// Contents by path, for the revision in `lists`.
    @Published private var contents: [HostBranchPlace: [String: RunFileChange]] = [:]
    @Published private var omitted: [HostBranchPlace: [String: WorktreeChanges.Omission.Reason]] = [:]
    private var undoMessages: [CommitID: String] = [:]
    /// Drafted messages, each for the files and chats it was written from.
    @Published private var suggestions: [HostBranchPlace: (key: HostCommitDrafting.Key, message: String)] = [:]
    @Published private var draftTasks: [HostBranchPlace: (key: HostCommitDrafting.Key, task: Task<Void, Never>)] = [:]

    public init() {}

    func change(_ path: String, in place: HostBranchPlace) -> RunFileChange? { contents[place]?[path] }
    func omission(_ path: String, in place: HostBranchPlace) -> WorktreeChanges.Omission.Reason? {
        omitted[place]?[path] ?? lists[place]?.entries.first { $0.path == path }?.omission
    }

    /// When another project opens in the window.
    public func reset() {
        (lists, problems, failures, outputs, messages) = ([:], [:], [:], [:], [:])
        (contents, omitted, skipsHooks, signsOff, undoMessages) = ([:], [:], [], [], [:])
        (shownFiles, reads, readOrder) = ([:], [:], [])
        (leftOut, amends, amendPrefills) = ([:], [:], [:])
        for draft in draftTasks.values { draft.task.cancel() }
        (suggestions, draftTasks) = ([:], [:])
    }

    // MARK: Files opened by themselves

    /// Where a link asked to go in a file.
    public struct ShownFile: Equatable, Sendable {
        public let line: Int?
        /// Another click on the same link jumps again.
        public let request = UUID()
    }

    @Published public private(set) var shownFiles: [SmartEntry.HostFile: ShownFile] = [:]

    /// Go to a line of a file, reading it again: a running chat may have edited it since.
    public func show(_ file: SmartEntry.HostFile, line: Int? = nil) {
        reads[file] = nil
        shownFiles[file] = ShownFile(line: line)
    }

    /// A file's contents as they are on the host, uncommitted edits included.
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
    }

    /// The files read last.
    @Published private var reads: [SmartEntry.HostFile: FileRead] = [:]
    private var readOrder: [SmartEntry.HostFile] = []
    private static let readsKept = 10

    func read(_ file: SmartEntry.HostFile) -> FileRead? { reads[file] }
    /// The text of an open file, for a chat's context.
    public func readText(of file: SmartEntry.HostFile) -> String? { reads[file]?.text }
    /// Where an open binary file was downloaded, if it's still kept.
    public func readCopy(of file: SmartEntry.HostFile) -> URL? { reads[file]?.copy?.url }

    /// Read `file` from the host again, keeping what was shown meanwhile.
    func readFile(_ file: SmartEntry.HostFile, sync: HostBranchSync, root: URL, host: ExecutionHostProfile) async {
        readOrder.removeAll { $0 == file }
        readOrder.append(file)
        while readOrder.count > Self.readsKept { reads[readOrder.removeFirst()] = nil }
        reads[file, default: FileRead()].isLoading = true
        var result = FileRead()
        do {
            if file.isBinaryPreview {
                let copy = try HostFileCopy(name: (file.path as NSString).lastPathComponent)
                try await sync.connected(root, host) { try await $0.downloadFile(file.path, inBranch: file.branch, to: copy.url) { reads[file]?.progress = $0 } }
                result.copy = copy
            } else {
                let answer = try await sync.connected(root, host) { try await $0.readFile(file.path, inBranch: file.branch) }
                result.isTruncated = answer.isTruncated
                if answer.data.contains(0) { result.problem = "It isn’t a text file." } else { result.text = String(decoding: answer.data, as: UTF8.self) }
            }
        } catch { result.problem = error.localizedDescription }
        // Closed or asked again meanwhile, or the project was left.
        guard reads[file] != nil else { return }
        if Task.isCancelled {
            reads[file]?.isLoading = false
            reads[file]?.progress = nil
        } else { reads[file] = result }
    }

    // MARK: Uncommitted changes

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

    /// What an open pane last loaded of a file's changes, for a chat's context.
    public func shownChange(for file: SmartEntry.HostFile) -> RunFileChange? { file.place.flatMap { change(file.path, in: $0) } }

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

    // MARK: Drafted messages

    private func draftKey(_ place: HostBranchPlace, _ drafting: HostCommitDrafting) -> HostCommitDrafting.Key? {
        lists[place].map { .init(baseline: $0.baseline, revision: $0.revision, leftOut: leavingOut(place), reviews: drafting.reviews) }
    }

    /// The message drafted for what the next commit has, unless it replaces one or a draft isn't wanted.
    func suggestion(_ place: HostBranchPlace, at head: CommitID?, _ drafting: HostCommitDrafting?) -> String? {
        guard let drafting, drafting.isAutomatic, amending(place, at: head) == nil, let draft = suggestions[place], draft.key == draftKey(place, drafting) else { return nil }
        return draft.message
    }

    func isDrafting(_ place: HostBranchPlace) -> Bool { draftTasks[place] != nil }

    /// Draft a message while the box is empty, from chats on this device only.
    func draftIfNeeded(_ place: HostBranchPlace, at head: CommitID?, _ drafting: HostCommitDrafting) {
        guard drafting.isAutomatic, !drafting.isWorking(in: place), GitCommit.isBlank(messages[place] ?? ""), amending(place, at: head) == nil,
              let key = draftKey(place, drafting), suggestions[place]?.key != key, draftTasks[place]?.key != key else { return }
        startDraft(place, key, drafting, fill: false) { nil }
    }

    /// Put a drafted message in the box. Without a chat behind the changes, it reads the largest ones from the host.
    func draft(_ branch: String, at head: CommitID?, _ drafting: HostCommitDrafting, sync: HostBranchSync, root: URL, host: ExecutionHostProfile) {
        let place = HostBranchPlace(host: host.id, branch: branch)
        if let suggestion = suggestion(place, at: head, drafting) { return messages[place] = suggestion }
        guard let key = draftKey(place, drafting), let list = lists[place] else { return }
        dismissFailure(place)
        let paths = Set(list.entries.filter { $0.omission == nil && !key.leftOut.contains($0.path) && $0.added + $0.removed <= 5000 }
            .sorted { $0.added + $0.removed > $1.added + $1.removed }.prefix(6).map(\.path))
        startDraft(place, key, drafting, fill: true) {
            guard !paths.isEmpty else { return "" }
            let result = try await sync.connected(root, host) { connection in
                try await WorktreeChanges.collect { try await connection.review(branch: branch, after: $0 ?? .init(startOf: list.revision), paths: paths) }
            }
            guard let result else { return "" }
            return await Task.detached(priority: .userInitiated) {
                RunReview(host: result, afterMessageID: nil, reported: [], elsewhere: []).changes.map { change in
                    (["diff --git a/\(change.path) b/\(change.path)"] + change.hunks.map(\.text)).joined(separator: "\n")
                }.joined(separator: "\n")
            }.value
        }
    }

    /// `readDiff` is asked only when no chat explains the files. Nil there means no draft.
    private func startDraft(_ place: HostBranchPlace, _ key: HostCommitDrafting.Key, _ drafting: HostCommitDrafting, fill: Bool,
                            readDiff: @escaping @MainActor () async throws -> String?) {
        guard let list = lists[place] else { return }
        let entries = list.entries.filter { !key.leftOut.contains($0.path) }, typed = messages[place]
        draftTasks[place]?.task.cancel()
        draftTasks[place] = (key, Task {
            defer { if !Task.isCancelled { draftTasks[place] = nil } }
            let notes = await drafting.notes(for: entries)
            do {
                let diff = notes.isEmpty ? try await readDiff() : ""
                guard let diff, !Task.isCancelled else { return }
                let message = await drafting.provider.generateCommitMessage(CommitMessageRequest(
                    branch: place.branch,
                    files: entries.map { CommitMessageFileSummary(path: $0.path, status: $0.code, addedLines: $0.added, removedLines: $0.removed) },
                    diffExcerpt: diff, notes: notes))
                guard !Task.isCancelled else { return }
                if let message {
                    suggestions[place] = (key, message)
                    // The files or the selection may have changed meanwhile.
                    if fill, messages[place] == typed, draftKey(place, drafting) == key { messages[place] = message }
                } else if fill { failures[place] = "Couldn’t generate a commit message." }
            } catch { if fill, !Task.isCancelled { failures[place] = "Couldn’t generate a commit message. " + error.localizedDescription } }
        })
    }

    // MARK: What the next commit has

    /// Listed files that stay uncommitted.
    func leavingOut(_ place: HostBranchPlace) -> Set<String> {
        guard let left = leftOut[place], !left.isEmpty, let list = lists[place] else { return [] }
        return left.intersection(list.entries.map(\.path))
    }

    func include(_ paths: [String], _ isIncluded: Bool, in place: HostBranchPlace) {
        if isIncluded { leftOut[place]?.subtract(paths) } else { leftOut[place, default: []].formUnion(paths) }
    }

    func includeOnly(_ path: String, in place: HostBranchPlace) {
        leftOut[place] = Set(lists[place]?.entries.map(\.path) ?? []).subtracting([path])
    }

    func amending(_ place: HostBranchPlace, at head: CommitID?) -> CommitID? { amends[place].flatMap { $0 == head ? $0 : nil } }

    /// Replace the last commit of the branch checked out here with the next one, once both sides are at it. Its message goes in an empty box.
    public func amend(sync: HostBranchSync, context: HostBranchContext, host: ExecutionHostProfile) async {
        guard let (branch, commit) = await sync.prepareToAmend(context, on: host) else { return }
        let place = HostBranchPlace(host: host.id, branch: branch)
        amends[place] = commit
        guard GitCommit.isBlank(messages[place] ?? ""), let message = try? await context.service.commitDetail(commit.value).message, amends[place] == commit else { return }
        (messages[place], amendPrefills[place]) = (message, message)
    }

    func stopAmending(_ place: HostBranchPlace) {
        if let prefill = amendPrefills.removeValue(forKey: place), messages[place] == prefill { messages[place] = nil }
        amends[place] = nil
    }

    /// Undo the last commit of the branch checked out here on both sides. Its message goes back in an empty box.
    public func undoCommit(_ commit: String, sync: HostBranchSync, context: HostBranchContext, host: ExecutionHostProfile) async {
        guard let (branch, message) = await sync.undoCommit(commit, context, on: host) else { return }
        prefill(message, in: branch, on: host)
        await refresh(branch, sync: sync, root: context.root, host: host)
    }

    /// Give the host's files the versions they have in a commit, with a message saying so in an empty box.
    public func revert(to commit: String, subject: String, sync: HostBranchSync, context: HostBranchContext, host: ExecutionHostProfile) async {
        guard let branch = await sync.restore(commit, context, on: host) else { return }
        prefill(GitCommit.revertToMessage(hash: commit, subject: subject), in: branch, on: host)
        await refresh(branch, sync: sync, root: context.root, host: host)
    }

    private func prefill(_ message: String, in branch: String, on host: ExecutionHostProfile) {
        let place = HostBranchPlace(host: host.id, branch: branch)
        stopAmending(place)
        if GitCommit.isBlank(messages[place] ?? "") { messages[place] = message }
    }

    /// Commit the files listed there that aren't left out. `HostBranchSync.commit` then brings it here or leaves both tips to combine.
    public func commit(_ branch: String, message: String, sync: HostBranchSync, context: HostBranchContext, host: ExecutionHostProfile) async {
        let place = HostBranchPlace(host: host.id, branch: branch)
        guard let list = lists[place], !sync.isCommitting(branch, on: host.id) else { return }
        dismissFailure(place)
        let typed = messages[place], status = sync.status(of: branch, root: context.root, host: host.id)
        // A merge or cherry-pick takes every file.
        let left = status?.operation == nil ? leavingOut(place) : [], amending = status?.operation == nil ? amending(place, at: status?.head) : nil
        do {
            let result = try await sync.commit(branch, revision: list.revision, files: Set(list.entries.map(\.path)).subtracting(left), leavingOut: left, amending: amending, message: message, signingOff: signsOff.contains(place),
                                               skippingHooks: skipsHooks.contains(place), context, on: host)
            if result.commit != nil {
                // Undoing it brings the message back.
                if let additions = result.additions { undoMessages[additions.commit] = message }
                // The next one may have been typed while hooks ran.
                if messages[place] == typed { messages[place] = nil }
                (leftOut[place], amends[place], amendPrefills[place]) = (nil, nil, nil)
                draftTasks.removeValue(forKey: place)?.task.cancel()
                suggestions[place] = nil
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

/// Adds what hosts have to the list of files here, and checks every host while it's shown.
public struct HostWorkingChanges<Content: View>: View {
    private struct Key: Hashable {
        let root: URL
        let branch: String?
        let commit: String
        let shown: HostBranchPlace?
    }

    @ObservedObject private var sync: HostBranchSync
    private let context: HostBranchContext
    private let commit: String
    private let section: HostBranchChangesView
    private let content: (Bool, HostBranchChangesView) -> Content

    /// `branch` is the one checked out here, at `commit`. `content` gets whether there's anything from hosts to show.
    public init(sync: HostBranchSync, state: HostBranchChanges, context: HostBranchContext, branch: String?, commit: String, shortcutEnabled: Bool = true,
                openDiff: @escaping (SmartEntry, LinkPlacement) -> Void, switchBranch: @escaping (String) -> Void, chooseHost: @escaping (UUID) -> Void,
                @ViewBuilder content: @escaping (Bool, HostBranchChangesView) -> Content) {
        self.sync = sync
        self.context = context
        self.commit = commit
        self.content = content
        section = HostBranchChangesView(sync: sync, state: state, context: context, branch: branch, shortcutEnabled: shortcutEnabled, openDiff: openDiff, switchBranch: switchBranch, chooseHost: chooseHost)
    }

    public var body: some View {
        content(section.isShown, section)
            .task(id: Key(root: context.root, branch: section.branch, commit: commit, shown: sync.shown)) { await sync.refreshAll(context) }
    }
}

/// Under the files here: what the branch checked out here has on each host, and the branch of the chat this was opened from. Only
/// their files are read. Other branches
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
    let chooseHost: (UUID) -> Void

    public init(sync: HostBranchSync, state: HostBranchChanges, context: HostBranchContext, branch: String?, shortcutEnabled: Bool = true,
                openDiff: @escaping (SmartEntry, LinkPlacement) -> Void, switchBranch: @escaping (String) -> Void, chooseHost: @escaping (UUID) -> Void) {
        self.sync = sync
        self.state = state
        self.context = context
        self.branch = branch
        self.shortcutEnabled = shortcutEnabled
        self.openDiff = openDiff
        self.switchBranch = switchBranch
        self.chooseHost = chooseHost
    }

    @Environment(\.hostChangesPlacement) private var placement

    @ViewBuilder public var body: some View {
        if placement == .footer {
            if let branch, let host = sync.hosts.list.hosts.first(where: { $0.id == context.gitHost }),
               let status = sync.status(of: branch, root: context.root, host: host.id) {
                HostBranchSection(sync: sync, state: state, context: context, host: host, status: status, isChosen: true, shortcutEnabled: shortcutEnabled, openDiff: openDiff)
            }
        } else {
            sections
        }
    }

    private var sections: some View {
        ForEach(sync.hosts.list.hosts) { host in
            if let status = shownStatus(host.id) {
                HostBranchSection(sync: sync, state: state, context: context, host: host, status: status, shortcutEnabled: shortcutEnabled, openDiff: openDiff)
            }
            if let branch {
                let status = sync.status(of: branch, root: context.root, host: host.id)
                if host.id == context.gitHost {
                    if let status {
                        HostBranchSection(sync: sync, state: state, context: context, host: host, status: status, isChosen: true, shortcutEnabled: shortcutEnabled, openDiff: openDiff)
                    } else { missing(branch, on: host) }
                } else if let status, hasNews(status, host.id) { elsewhere(status, on: host) }
            }
            let shown = shownStatus(host.id)?.branch
            let others = sync.otherEditedBranches(besides: branch ?? "", root: context.root, host: host.id).filter { $0.branch != shown }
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

    /// The chosen host before it has a worktree of the branch, or before it was reached.
    private func missing(_ branch: String, on host: ExecutionHostProfile) -> some View {
        Section {
            Group {
                if let problem = sync.problem(root: context.root, host: host.id) {
                    Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                    Button("Try Again") { Task { await sync.refresh(context, on: host) } }.buttonStyle(.borderless)
                } else {
                    Text("No changes. The branch gets its folder there with the first task, chat, merge or moved file.").foregroundStyle(.paneSecondary)
                }
            }
            .listRowBackground(Color.clear)
        } header: { Label("\(branch) · \(host.name)", systemImage: "server.rack").lineLimit(1).truncationMode(.middle) }
    }

    /// Work on a host that isn't the chosen one. Only there can it be committed.
    private func elsewhere(_ status: BranchWorktreeStatus, on host: ExecutionHostProfile) -> some View {
        let files = (status.changedFiles ?? 0) + status.stagedOnly
        return HStack(spacing: 6) {
            Label(files > 0 ? "\(files == 1 ? "1 uncommitted file" : "\(files) uncommitted files") on \(host.name)" : "“\(status.branch)” has work on \(host.name)", systemImage: "server.rack")
                .lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 8)
            Button("Run On \(host.name)") { chooseHost(host.id) }
                .buttonStyle(.borderless)
                .help("Choose \(host.name) for this workspace to see and commit it")
        }
        .listRowBackground(Color.clear)
        .accessibilityIdentifier("PreHostBranchElsewhere")
    }

    /// Whether any host has something here.
    var isShown: Bool {
        context.gitHost != nil || sync.hosts.list.hosts.contains { host in
            branch.flatMap { sync.status(of: $0, root: context.root, host: host.id) }.map { hasNews($0, host.id) } == true
                || shownStatus(host.id) != nil || !sync.otherEditedBranches(besides: branch ?? "", root: context.root, host: host.id).isEmpty
        }
    }

    /// The chat's branch on its host, unless it's checked out here.
    private func shownStatus(_ host: UUID) -> BranchWorktreeStatus? {
        guard let shown = sync.shown, shown.host == host, shown.branch != branch else { return nil }
        return sync.status(of: shown.branch, root: context.root, host: host)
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
    /// The branch checked out here on the chosen host. Its commits can be amended, undone and sent.
    var isChosen = false
    let shortcutEnabled: Bool
    let openDiff: (SmartEntry, LinkPlacement) -> Void

    private var branch: String { status.branch }
    private var place: HostBranchPlace { HostBranchPlace(host: host.id, branch: branch) }
    private var list: HostChangeList? { state.lists[place] }
    private var entries: [HostChangeList.Entry] { list?.entries ?? [] }
    private var isCommitting: Bool { sync.isCommitting(branch, on: host.id) || status.isCommitting }
    private var isBusy: Bool { isCommitting || sync.activity[host.id] != nil }
    /// A merge or cherry-pick that a commit finishes.
    private var isMerging: Bool { status.operation == "merge" || isPicking }
    private var isPicking: Bool { status.operation == "cherry-pick" }
    private var amending: CommitID? { isMerging ? nil : state.amending(place, at: status.head) }
    private var leftOut: Set<String> { isMerging ? [] : state.leavingOut(place) }

    @Environment(\.hostChangesPlacement) private var placement
    @Environment(\.openGitEntries) private var openEntries

    private var offersCommit: Bool {
        (!entries.isEmpty || isMerging || amending != nil) && status.problem == nil && status.hookAdditions == nil
    }

    var body: some View {
        if placement == .footer {
            if offersCommit { commitBox.commitFooter() }
        } else {
            section
        }
    }

    private var section: some View {
        Section {
            Group {
                if offersCommit && (!isChosen || placement == .inline) { commitBox }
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
                if status.isClean, status.hookAdditions == nil, list != nil, entries.isEmpty { Text("No changes").foregroundStyle(.paneSecondary) }
                if let list, list.count > list.entries.count {
                    Text("Showing the first \(list.entries.count) of \(list.count) changed files. Commit includes the ones that aren’t shown.")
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
            if status.problem == nil {
                Menu {
                    if canChangeLast, let head = status.head {
                        Button("Undo Last Commit", systemImage: "arrow.uturn.backward") {
                            Task { await state.undoCommit(head.value, sync: sync, context: context, host: host) }
                        }
                        .disabled(isBusy)
                        if amending == nil { Button("Amend Last Commit", systemImage: "pencil") { setAmending(true) }.disabled(isBusy) }
                    }
                    Button("Reset Host to Local…", systemImage: "arrow.uturn.backward.circle", role: .destructive) { resolve(.resetHost) }.disabled(isBusy)
                } label: { Image(systemName: "ellipsis.circle") }
                    #if os(macOS)
                    .menuStyle(.borderlessButton)
                    #endif
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .accessibilityLabel("Worktree actions")
            }
        }
        .accessibilityIdentifier("PreHostBranchSection")
    }

    private var canChangeLast: Bool { isChosen && status.operation == nil && status.hookAdditions == nil && status.head != nil }

    private func setAmending(_ on: Bool) {
        if on { Task { await state.amend(sync: sync, context: context, host: host) } } else { state.stopAmending(place) }
    }

    /// A merge or cherry-pick in progress there, or something only a terminal there can finish.
    @ViewBuilder private var operation: some View {
        if isMerging {
            let conflicts = status.conflicts ?? []
            let doing = isPicking ? "Cherry-picking" : "Merging"
            Label(conflicts.isEmpty ? "\(doing) · No conflicts left. Commit to finish." : "\(doing) · \(conflicts.count == 1 ? "1 file" : "\(conflicts.count) files") to resolve",
                  systemImage: conflicts.isEmpty ? "checkmark.circle" : "exclamationmark.triangle")
                .foregroundStyle(conflicts.isEmpty ? AnyShapeStyle(.primary) : AnyShapeStyle(.orange))
                .help(conflicts.joined(separator: "\n"))
            buttons {
                if !conflicts.isEmpty, sync.openChat != nil {
                    Button("Resolve with Chat") { sync.openResolvingChat(branch, conflicts, status.operation ?? "merge", on: host) }
                        .help("Open a new chat in this worktree with a prompt to send")
                }
                Button(HostBranchSync.cancelTitle(status.operation ?? "merge") + "…") { Task { await sync.cancelMerge(branch, context, on: host) } }
            }
        } else if let operation = status.operation {
            Label("A \(operation) is in progress. Finish or cancel it in a terminal there.", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
        }
    }

    /// Commits only one side has.
    @ViewBuilder private func commits(_ standing: HostBranchStanding) -> some View {
        switch standing.relation {
        case .equal: EmptyView()
        case .localAhead:
            if isChosen {
                Label("\(Self.count(standing.localCommits)) not on \(host.name) yet", systemImage: "arrow.up.circle").help(standing.localCommits.joined(separator: "\n"))
                buttons { Button("Send Commits") { Task { await sync.sendCommits(context, on: host) } } }
            }
        case .remoteAhead:
            Label("\(Self.count(standing.hostCommits)) not on this device", systemImage: "arrow.down.circle").help(standing.hostCommits.joined(separator: "\n"))
            if !standing.blocking.isEmpty {
                Label("In the way on this device: \(standing.blocking.prefix(5).joined(separator: ", "))\(standing.blocking.count > 5 ? " and \(standing.blocking.count - 5) more" : ""). Move them elsewhere or discard them first.",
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
                if context.gitHost != host.id { Button("Merge Host into Local") { resolve(.mergeHostIntoLocal) } }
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
        let diff = SmartEntry.HostFile(place, path: entry.path).entry, isIncluded = !leftOut.contains(entry.path)
        return HStack(spacing: 6) {
            Button { openDiff(diff, .forClick) } label: {
                HStack(spacing: 6) {
                    GitStatusLabel(code: entry.statusCode)
                    GitFileName(entry.path)
                    Spacer(minLength: 8)
                    let stat = GitLineStat(added: entry.added, removed: entry.removed)
                    if let omission = entry.omission {
                        Text(omission.label).font(.caption).foregroundStyle(.paneSecondary)
                    } else if stat.isNonZero { GitLineStatLabel(stat: stat, aligned: true) }
                }
                .opacity(isIncluded ? 1 : 0.5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if !isMerging {
                Button(isIncluded ? "Leave Out of Commit" : "Include in Commit", systemImage: isIncluded ? "checkmark.circle.fill" : "circle") {
                    state.include([entry.path], !isIncluded, in: place)
                }
                .labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(isIncluded ? AnyShapeStyle(.tint) : AnyShapeStyle(.paneSecondary))
                .disabled(isCommitting)
                .help(isIncluded ? "In the next commit. Click to leave it out." : "Left out of the next commit. Click to include it.")
            }
        }
        .listRowBackground(openEntries.contains(diff.id) ? Color.accentColor.opacity(0.12) : Color.clear)
        .contextMenu {
            ChangeOpenMenu { openDiff(diff, $0) }
            if !isMerging {
                Divider()
                Button(isIncluded ? "Leave Out of Commit" : "Include in Commit") { state.include([entry.path], !isIncluded, in: place) }
                // Files past the ones listed can't be left out.
                if let list, list.count == list.entries.count, list.count > 1 { Button("Include Only This File") { state.includeOnly(entry.path, in: place) } }
                if !leftOut.isEmpty { Button("Include All Files") { state.include(Array(leftOut), true, in: place) } }
            }
        }
    }

    private var commitBox: some View {
        let written = isPicking ? (status.pickedMessage ?? "") : isMerging ? "Merge into \(branch)" : ""
        let typed = state.messages[place] ?? written, suggested = isMerging ? nil : state.suggestion(place, at: status.head, context.drafting)
        let message = GitCommit.isBlank(typed) ? suggested ?? typed : typed, hasConflicts = status.conflicts?.isEmpty == false
        let total = list?.count ?? entries.count, count = total - leftOut.count, isAmending = amending != nil
        let files = leftOut.isEmpty ? (count == 1 ? "1 file" : "\(count) files") : "\(count) of \(total) files"
        let target = "\(branch) on \(host.name)"
        let action = !isAmending ? "Commits \(files) to \(target)" : count == 0 ? "Changes the message of the last commit of \(target)" : "Adds \(files) to the last commit of \(target)"
        let notes = [state.signsHere ? "Unsigned, as it’s made on the host" : nil, state.signsOff.contains(place) ? "Signed off" : nil,
                     state.skipsHooks.contains(place) ? "Hooks skipped" : nil].compactMap { $0 }
        return CommitMessageBox(
            message: Binding(get: { state.messages[place] ?? written }, set: { state.messages[place] = $0 }),
            draft: isMerging || isAmending ? nil : draft(suggested),
            buttonTitle: isAmending ? "Amend" : "Commit",
            isDisabled: isBusy || (count == 0 && !isMerging && !isAmending) || hasConflicts || list == nil || state.refreshing.contains(place) || GitCommit.isBlank(message), optionsDisabled: isBusy,
            hostBox: "branch \(host.id) \(branch)", shortcutEnabled: shortcutEnabled, identifier: "PreHostBranchCommit"
        ) {
            // ⌘Return can keep the action from when the button was enabled, so read the message now.
            let typed = state.messages[place] ?? written
            let message = GitCommit.isBlank(typed) && !isMerging ? state.suggestion(place, at: status.head, context.drafting) ?? typed : typed
            Task { await state.commit(branch, message: message, sync: sync, context: context, host: host) }
        } leading: {
            EmptyView()
        } options: {
            if canChangeLast { Toggle("Amend Last Commit", isOn: Binding(get: { isAmending }, set: { setAmending($0) })) }
            Toggle("Sign Off", isOn: contains(\.signsOff))
            Toggle("Skip Hooks", isOn: contains(\.skipsHooks))
        } caption: {
            Text(hasConflicts ? "Resolve the conflicts to commit."
                 : ([action] + notes).joined(separator: " · "))
                .fixedSize(horizontal: false, vertical: true)
        }
        .task(id: DraftTrigger(revision: list?.revision, leftOut: leftOut, reviews: context.drafting?.reviews ?? [], isAutomatic: context.drafting?.isAutomatic == true,
                               isWaiting: isMerging || isAmending || isCommitting || context.drafting?.isWorking(in: place) == true, isBlank: GitCommit.isBlank(typed))) {
            if !isMerging, !isCommitting, let drafting = context.drafting, drafting.isAvailable { state.draftIfNeeded(place, at: status.head, drafting) }
        }
    }

    private struct DraftTrigger: Equatable {
        let revision: CommitID?
        let leftOut: Set<String>
        let reviews: [UUID]
        let isAutomatic: Bool
        let isWaiting: Bool
        let isBlank: Bool
    }

    private func draft(_ suggested: String?) -> CommitMessageDraft? {
        guard let drafting = context.drafting, drafting.isAvailable else { return nil }
        let isDrafting = state.isDrafting(place)
        return CommitMessageDraft(suggested: suggested, isBusy: isDrafting, unavailable: entries.count > leftOut.count ? nil : "No changes to summarize",
                                  isDisabled: isBusy || state.refreshing.contains(place)) {
            state.draft(branch, at: status.head, drafting, sync: sync, root: context.root, host: host)
        }
    }

    private func contains(_ places: ReferenceWritableKeyPath<HostBranchChanges, Set<HostBranchPlace>>) -> Binding<Bool> {
        Binding(get: { state[keyPath: places].contains(place) }, set: {
            if $0 { state[keyPath: places].insert(place) } else { state[keyPath: places].remove(place) }
        })
    }
}
