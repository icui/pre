import Combine
import EditorCore
import Foundation
import PreCore
import PreHostClient

/// A question a sync can't go on without, answered in `HostSyncReviewSheet`.
@MainActor
public final class HostSyncReview: ObservableObject, Identifiable {
    public enum Kind {
        /// The workspace isn't a Git repository yet.
        case initialize(URL)
        /// First sync of this workspace to this host.
        case approve(GitTransfer.Preview, GitTransfer.Summary)
        /// First worktree on a host this workspace was never sent to: its commits, and no file as it is here.
        case approveCommits(GitTransfer.CommitPreview)
        /// Untracked files nobody decided about, or (from the host menu) all that aren't sent.
        case files([String])
        /// `isPaused`: nothing is synced until these are replaced.
        case hostChanges(HostChanges, path: String, isPaused: Bool)
        /// Where to move the synced folder that's at `path` now, chosen as `typed`.
        case move(path: String, typed: String?)
    }

    public let kind: Kind
    public let host: String
    /// The task or chat waiting for the answer, if one is.
    public let task: String?
    /// The task is a chat's message.
    public internal(set) var isChat = false
    @Published public var selected: Set<String> = []
    /// For `approve`: where synced folders go on this host while `asksForLocation`, else this
    /// project's own folder. For `move`: its new place.
    @Published public var folder = ""
    public internal(set) var asksForLocation = false
    /// This project's folder inside the location, while `asksForLocation`.
    @Published public var folderName = ""
    /// This project's synced folder as chosen, when it's a usable path.
    var chosenFolder: String? {
        guard let folder = ExecutionHostList.folder(folder) else { return nil }
        guard asksForLocation else { return folder }
        let name = folderName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty || name == "." || name == ".." || name.contains("/") ? nil : folder + "/" + name
    }
    /// Why the folder given before can't be used.
    public internal(set) var folderProblem: String?
    /// Leaves everything as it is and opens Retrieve Changes.
    let retrieve: (() -> Void)?
    private var answer: ((Bool) -> Void)?

    init(_ kind: Kind, host: String, task: String?, retrieve: (() -> Void)?, answer: @escaping (Bool) -> Void) {
        self.kind = kind
        self.host = host
        self.task = task
        self.retrieve = retrieve
        self.answer = answer
    }

    /// The host versions chosen to be replaced, or nil when all of them stay.
    var replacement: HostReplacement? {
        guard case .hostChanges(let changes, _, _) = kind else { return nil }
        if replacesEverything { return HostReplacement(revision: changes.revision) }
        let files = changes.files.filter { selected.contains($0.path) }
        return files.isEmpty ? nil : HostReplacement(files: Dictionary(uniqueKeysWithValues: files.map { ($0.path, $0.version) }))
    }

    /// Everything listed is chosen, or the changes only go together.
    var replacesEverything: Bool {
        guard case .hostChanges(let changes, _, _) = kind else { return false }
        return changes.needsWholeReplacement || (!changes.files.isEmpty && selected.isSuperset(of: changes.files.map(\.path)))
    }

    /// Once: leaving the sheet any other way declines.
    public func finish(_ accepted: Bool) {
        answer?(accepted)
        answer = nil
    }
}

/// Retrieve Changes for a workspace's synced folder, over the window that has it open.
@MainActor
public final class HostSyncRetrieval: Identifiable {
    public let source: HostWorktreeSource
    public let folder: ManagedWorktreeStatus
    let root: URL
    let host: ExecutionHostProfile
    /// The last sync found host changes. The preview can leave some of them out.
    let hasKnownChanges: Bool
    let showChanges: (() -> Void)?

    init(source: HostWorktreeSource, folder: ManagedWorktreeStatus, root: URL, host: ExecutionHostProfile,
         hasKnownChanges: Bool, showChanges: (() -> Void)?) {
        self.source = source
        self.folder = folder
        self.root = root
        self.host = host
        self.hasKnownChanges = hasKnownChanges
        self.showChanges = showChanges
    }
}

/// A synced folder the person may remove from a host, as it was when they were asked.
@MainActor
public final class HostSyncRemoval {
    let project: Identity<Workspace>
    let folder: ManagedWorktreeStatus
    let host: ExecutionHostProfile

    init(project: Identity<Workspace>, folder: ManagedWorktreeStatus, host: ExecutionHostProfile) {
        self.project = project
        self.folder = folder
        self.host = host
    }

    var message: String {
        (folder.isDisposable ? "It has no changes of its own." : "\(folder.summary). Everything in it is deleted.")
            + " Your files here stay as they are. The next \(HostSync.workKinds) asks where to put it and makes it again, without build caches.\n\n\(folder.path)"
    }
}

/// Keeps one workspace's synced folders in step with its files (Mac and iPad). A sync asks for
/// what it needs the first time, then sends only what was agreed to. Files changed on the host stay
/// as they are there unless the person retrieves them or replaces exactly what they were shown.
@MainActor
public final class HostSync: ObservableObject {
    public enum Purpose: Equatable {
        case task(String)
        /// A chat's turn, by the chat's title.
        case chat(String)
        case terminal
        /// Update Synced Copy.
        case manual
        /// Show what changed on the host, also when nothing needs an answer.
        case changes
        /// Before committing on the host. Files changed on both sides are settled with the commit.
        case commit
        /// Bring Commits Here: take commits made there without Pre first. Never asks.
        case bringCommits
        /// Never asks.
        case background

        /// What waits for the sync and can't start with a question open: a task or a chat's turn.
        var waiting: String? {
            switch self {
            case .task(let name), .chat(let name): name
            default: nil
            }
        }
        var isChat: Bool { if case .chat = self { true } else { false } }
        var mayAsk: Bool { self != .terminal && self != .bringCommits && self != .background }
    }

    /// A folder on the host ready to use, over a connection the caller now owns.
    public struct Ready: Sendable {
        public let connection: HostConnection
        public let worktree: Worktree
        public let path: String
        /// What it holds, or nil when it was left as it was.
        public let baseline: GitBaseline?
        public let root: URL
        /// Files the host has its own version of.
        public let hostFiles: [String]
        /// Why the folder isn't up to date.
        public let notice: String?
    }

    /// The host's copy or the history holds something the person was asked about and didn't agree
    /// to. Nothing was written, and there's nothing more to tell them.
    public struct Paused: Error, LocalizedError {
        public let reason: String
        public var errorDescription: String? { reason }
    }

    /// What runs in synced folders.
    static let workKinds = "task, terminal or chat"

    /// Shown wherever a synced folder's place is chosen.
    public static let folderWarning = "Pre keeps this folder matching your files. Use a folder that’s only for syncing, not one that holds an existing workspace."

    /// The person said no, so there's nothing to report.
    public static func isDeclined(_ error: any Error) -> Bool { error is CancellationError || error is Paused }

    @Published public var review: HostSyncReview?
    @Published public var retrieval: HostSyncRetrieval?
    /// Why Retrieve Changes couldn't open.
    @Published public var retrievalProblem: String?
    @Published public var removal: HostSyncRemoval?
    /// Why commits made on a host couldn't come here.
    @Published public var bringProblem: String?
    /// Why the synced folder couldn't be removed.
    @Published public var removalProblem: String?
    /// Worktrees this window is committing in. Hooks can take minutes, so the rest of the host isn't held up.
    @Published var committing: Set<String> = []
    /// A worktree the person was asked about deleting or cleaning.
    @Published public var worktreeQuestion: HostWorktreeQuestion?
    /// New Worktree with Name, and what's typed there.
    @Published var worktreeNaming: HostWorktreeQuestion?
    @Published var worktreeName = ""
    /// Something to know after a worktree was made or deleted.
    @Published public var worktreeNotice: (title: String, message: String)?
    /// Worktrees no longer on a host, whoever deleted them. The window drops one it chose.
    public var worktreesGone: ((ExecutionHostProfile, [ManagedWorktreeStatus]) -> Void)?
    /// Worktrees' commits came to the repository at this root, or local branches moved to them.
    public var commitsReturned: ((URL) -> Void)?
    /// A host's commit was put on the branch checked out in the repository at this root, with its files.
    public var checkoutMoved: ((URL) -> Void)?
    /// The same, once the host was synced to it too.
    public var hostCommitTaken: ((URL, MadeCommit) -> Void)?
    /// Synced folders whose missing hooks the person was told about.
    var hooksMissingShown: Set<String> = []
    /// Opens a new chat in a place with this written in it, and sends nothing.
    public var openChat: ((ChatPlace, String) -> Void)?
    /// Worktrees whose commits are being copied here now.
    @Published var returning: Set<String> = []
    /// What went wrong with a worktree.
    @Published public var worktreeProblem: String?
    /// Why the synced folder couldn't be moved.
    @Published public var moveProblem: String?
    /// What's happening now, by host.
    @Published public internal(set) var activity: [UUID: String] = [:]
    @Published var store: HostSyncStore
    /// Tasks finished on each host while this window watched.
    @Published private(set) var workEnded: [UUID: Int] = [:]
    /// Every window has its own `HostSync`, and two can show the same repository.
    private static let saves = PassthroughSubject<(url: URL, store: HostSyncStore), Never>()
    private var otherSaves: AnyCancellable?
    private let storeURL: URL
    let projectsURL: URL
    let hosts: HostsModel
    let git: HostGit
    /// Syncs run one at a time, as each may ask something.
    private var last: Task<Void, Never>?
    /// The sync that's running is for a chat's message.
    private var asksForChat = false
    var lastAnswer = ContinuousClock.now - .seconds(1)
    /// Whether whoever asked for the sync that's running still wants it.
    var isWanted: () -> Bool = { true }
    /// The pending save that sync took over. It's scheduled again if the sync is abandoned, unless
    /// it was cancelled meanwhile.
    private var replacedSave: TargetKey?

    private struct TargetKey: Hashable {
        let project: Identity<Workspace>
        let host: UUID
    }

    private struct PendingSave {
        let workspace: URL
        let root: URL
        let host: ExecutionHostProfile
    }

    private let saveDebounce: Duration
    private var saveTimers: [TargetKey: Task<Void, Never>] = [:]
    private var runningBackground: Set<TargetKey> = []
    private var needsFollowUp: [TargetKey: PendingSave] = [:]
    /// How often each target's saves were cancelled, so a background sync already waiting its turn
    /// or running stops too.
    private var cancellations: [TargetKey: Int] = [:]
    private var waitingForReconnect: [TargetKey: PendingSave] = [:]
    private var sessionObservations: [UUID: AnyCancellable] = [:]

    /// `projects` holds the repositories' identities.
    public init(hosts: HostsModel, git: HostGit, folder: URL, projects: URL = HostProjectIDs.defaultURL(),
                saveDebounce: Duration = .milliseconds(400)) {
        self.hosts = hosts
        self.git = git
        projectsURL = projects
        self.saveDebounce = saveDebounce
        storeURL = HostSyncStore.url(in: folder)
        store = HostSyncStore.load(from: storeURL)
        otherSaves = Self.saves.sink { [weak self] saved in
            guard let self, saved.url == storeURL, saved.store != store else { return }
            store = saved.store
        }
    }

    private func save(_ fresh: HostSyncStore) throws {
        try fresh.save(to: storeURL)
        store = fresh
        Self.saves.send((storeURL, fresh))
    }

    /// How the repository at `root` stands with a host.
    public func record(root: URL, host: UUID) -> HostSyncRecord {
        HostProjectIDs.known(for: root, in: projectsURL).map { store[$0, host] } ?? HostSyncRecord()
    }

    /// How the project a host knows as `project` stands there.
    func record(_ project: Identity<Workspace>, _ host: UUID) -> HostSyncRecord { store[project, host] }

    /// Whether `path` may still have unretrieved edits on `host` from a turn that ended at `editedAt`.
    public func isPendingOnHost(_ host: UUID, path: String, editedAt: Date?, in root: URL) -> Bool {
        record(root: root, host: host).hasUnretrievedChange(path, editedAt: editedAt)
    }

    // A list read after a command can be newer than the last sync. Keep its count
    // separate from the persisted versions used to authorize file replacement.
    private struct ListedCount: Equatable {
        let synced: Date?
        let revision: String?
        let count: Int

        func matches(_ record: HostSyncRecord) -> Bool {
            synced == record.synced && revision == record.changes?.revision
        }
    }
    @Published private var listedCounts: [TargetKey: ListedCount] = [:]

    func noteListedCount(_ count: Int, project: Identity<Workspace>, key: RemoteChangesState.RefreshKey) {
        let target = TargetKey(project: project, host: key.host)
        let value = ListedCount(synced: key.synced, revision: key.changes, count: count)
        guard value.matches(store[project, key.host]), listedCounts[target] != value else { return }
        listedCounts[target] = value
    }

    /// Count each host separately. A path edited on two hosts has two diffs to review.
    public func remoteChangeCount(for git: Published<GitWorkspace?>.Publisher) -> AnyPublisher<Int, Never> {
        git.map { $0?.root }.removeDuplicates()
            .combineLatest($store, hosts.$list, $listedCounts)
            .map { [projectsURL] root, store, list, counts in
                guard let root, !list.hosts.isEmpty,
                      let project = HostProjectIDs.known(for: root, in: projectsURL) else { return 0 }
                return list.hosts.reduce(0) { total, host in
                    let record = store[project, host.id]
                    let total = total + (record.worktrees ?? []).reduce(0) { $0 + ($1.branch == nil ? 0 : $1.changedFiles ?? 0) }
                    if let listed = counts[TargetKey(project: project, host: host.id)], listed.matches(record) {
                        return total + listed.count
                    }
                    return total + (record.changes?.retrievableCount ?? 0)
                }
            }
            .removeDuplicates()
            .eraseToAnyPublisher()
    }

    /// Emits the repository root whenever sync state or finished remote work updates on any host.
    public func remoteActivity(for git: Published<GitWorkspace?>.Publisher) -> AnyPublisher<URL, Never> {
        git.map { $0?.root }.removeDuplicates()
            .combineLatest($store, $workEnded, hosts.$list)
            // @Published emits in willSet. Let the new values land before prefetch reads them.
            .receive(on: DispatchQueue.main)
            .compactMap { [weak self] root, _, _, _ in
                guard let self, let root, !self.hostsWithSyncedFolder(root: root).isEmpty else { return nil }
                return root
            }
            .eraseToAnyPublisher()
    }

    /// Bring commits here from the synced folder and worktrees whenever their host connects, now included. Work can have ended there meanwhile.
    public func followWorktrees(for git: Published<GitWorkspace?>.Publisher) -> AnyCancellable {
        git.map { $0?.root }.removeDuplicates()
            .combineLatest(hosts.$list)
            .map { [weak self] root, list -> AnyPublisher<(URL, ExecutionHostProfile), Never> in
                guard let self, let root else { return Empty().eraseToAnyPublisher() }
                return Publishers.MergeMany(list.hosts.map { host in
                    self.hosts.session(host).$state.map { $0 == .connected }.removeDuplicates().filter { $0 }.map { _ in (root, host) }
                }).eraseToAnyPublisher()
            }
            .switchToLatest()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] root, host in
                guard let self else { return }
                if record(root: root, host: host.id).hostCommit != nil { noteSaved(in: root, savedPaths: [], on: host) }
                guard !worktrees(root: root, host: host.id).isEmpty else { return }
                Task { await self.refreshWorktrees(root: root, on: host) }
            }
    }

    /// True when this device currently holds a live session to `host`.
    public func isConnected(_ host: ExecutionHostProfile) -> Bool {
        hosts.session(host).state == .connected || hosts.hasAttachedTerminal(on: host.id)
    }

    /// True when the active network path is constrained (Low Data Mode).
    public var isNetworkConstrained: Bool {
        hosts.isNetworkConstrained
    }

    /// Hosts whose synced folder had changes of its own at the last sync.
    public func hostsWithChanges(root: URL) -> [ExecutionHostProfile] {
        guard !hosts.list.hosts.isEmpty, let project = HostProjectIDs.known(for: root, in: projectsURL) else { return [] }
        return hosts.list.hosts.filter { store[project, $0.id].changes != nil }
    }

    public func toolbarNotice(root: URL) -> String? {
        guard !hosts.list.hosts.isEmpty, let project = HostProjectIDs.known(for: root, in: projectsURL) else { return nil }
        let notices = hosts.list.hosts.compactMap { host in
            store[project, host.id].isPaused == true ? "Sync paused on \(host.name)." : nil
        }
        return notices.isEmpty ? nil : notices.joined(separator: " ")
    }

    func update(_ project: Identity<Workspace>, _ host: UUID, _ change: (inout HostSyncRecord) -> Void) throws {
        // Read again: another window keeps its own workspace's records in the same file.
        var fresh = HostSyncStore.load(from: storeURL)
        change(&fresh[project, host])
        try save(fresh)
    }

    func ask(_ kind: HostSyncReview.Kind, host: String, task: String?, retrieve: (() -> Void)? = nil,
                     prepare: (HostSyncReview) -> Void = { _ in }) async throws -> HostSyncReview {
        // A sheet shown while the one before is still closing would be dropped.
        let wait = .milliseconds(600) - (ContinuousClock.now - lastAnswer)
        if wait > .zero { try await Task.sleep(for: wait) }
        try checkWanted()
        var review: HostSyncReview!
        let accepted = await withCheckedContinuation { continuation in
            review = HostSyncReview(kind, host: host, task: task, retrieve: retrieve) { continuation.resume(returning: $0) }
            review.isChat = asksForChat
            prepare(review)
            self.review = review
        }
        lastAnswer = .now
        self.review = nil
        guard accepted else { throw CancellationError() }
        return review
    }

    /// Between steps, never during one: what the host was already asked to do finishes.
    func checkWanted() throws {
        guard isWanted() else { throw CancellationError() }
    }

    /// Runs `body` after every sync before it.
    func inTurn<T: Sendable>(_ body: @escaping () async throws -> T) async throws -> T {
        let previous = last
        let work = Task { () async throws -> T in
            await previous?.value
            return try await body()
        }
        last = Task { _ = await work.result }
        return try await work.value
    }

    // MARK: Syncing

    /// Bring the synced folder up to date with `workspace` and return it ready to use. `drafts` are
    /// unsaved edits the person chose to include, by repository-relative path. Throws
    /// `CancellationError` when a question was declined; whatever waited for this must not start.
    /// When it can't be updated, a terminal still gets an existing synced folder as it is, with the
    /// reason in `notice`. So does a task or chat while an agent edits there, and a chat while syncing is paused.
    /// Once `isWanted` is false nothing more is asked or sent, and it throws `CancellationError` too.
    /// In `worktree` nothing is synced or asked: it's used as it is.
    public func ready(for workspace: URL, on host: ExecutionHostProfile, worktree: ChosenWorktree? = nil, purpose: Purpose,
                      drafts: [String: Data] = [:], isWanted: @escaping () -> Bool = { true }) async throws -> Ready {
        if let worktree { return try await open(worktree, for: workspace, on: host, isWanted: isWanted) }
        return try await ready(for: workspace, on: host, purpose: purpose, drafts: drafts, moving: [], isWanted: isWanted)
    }

    private func ready(for workspace: URL, on host: ExecutionHostProfile, purpose: Purpose,
                       drafts: [String: Data], moving: Set<String>, isWanted: @escaping () -> Bool) async throws -> Ready {
        // The sheet or alert this came from may still be closing.
        if purpose != .background { lastAnswer = .now }
        return try await inTurn { [self] in
            self.isWanted = isWanted
            asksForChat = purpose.isChat
            defer {
                asksForChat = false
                activity[host.id] = nil
                self.isWanted = { true }
                replacedSave = nil
            }
            do {
                try checkWanted()
                return try await sync(workspace, host, purpose, drafts, moving: moving)
            } catch {
                guard let notice = Self.staleNotice(error, for: purpose), let ready = try? await asItIs(workspace, host, notice: notice) else { throw error }
                return ready
            }
        }
    }

    /// Why work can go on in the folder as it is after a sync failed with `error`, or nil when it
    /// can't. An agent's turn there holds updates; commits made there pause them.
    private static func staleNotice(_ error: any Error, for purpose: Purpose) -> String? {
        switch purpose {
        case .task, .chat:
            if case HostConnectionError.failure(.folderHeld) = error { return error.localizedDescription }
            guard purpose.isChat, let paused = error as? Paused else { return nil }
            return paused.reason + " Newer local edits aren’t included."
        case .terminal: return error is ServerConnectError || error is CancellationError ? nil : error.localizedDescription
        case .manual, .changes, .commit, .bringCommits, .background: return nil
        }
    }

    private func asItIs(_ workspace: URL, _ host: ExecutionHostProfile, notice: String) async throws -> Ready? {
        let root = try await git.repositoryRoot(workspace)
        let connection = try await hosts.backend.open(host, workspace: HostProjectIDs.identity(for: root, in: projectsURL)) { _ in }
        guard let folder = try? await connection.syncedFolder(host: host.id) else {
            connection.close()
            return nil
        }
        return Ready(connection: connection, worktree: folder.worktree, path: folder.path, baseline: nil, root: root, hostFiles: [],
                     notice: "This folder isn’t up to date. " + notice)
    }

    func sync(_ workspace: URL, _ host: ExecutionHostProfile, _ purpose: Purpose,
              _ drafts: [String: Data], moving: Set<String>) async throws -> Ready {
        let task = purpose.waiting
        activity[host.id] = "Reading files…"
        let root: URL
        do { root = try await git.repositoryRoot(workspace) } catch {
            guard purpose != .background else { throw error }
            _ = try await ask(.initialize(workspace), host: host.name, task: task)
            try await git.initialize(workspace)
            root = try await git.repositoryRoot(workspace)
        }
        let project = try HostProjectIDs.identity(for: root, in: projectsURL)
        // A commit made there still comes here.
        if purpose == .background, store[project, host.id].pausesSaves == true, store[project, host.id].hostCommit == nil { throw CancellationError() }
        let key = TargetKey(project: project, host: host.id)
        let hadPendingSave = saveTimers[key] != nil || needsFollowUp[key] != nil || waitingForReconnect[key] != nil
        if purpose != .background {
            clearPendingSave(for: key)
            if hadPendingSave { replacedSave = key }
        }

        do {
            var effectiveDrafts = drafts
            let record = store[project, host.id]
            if purpose == .background, let paths = record.uploadedDrafts, let baseline = record.baseline {
                for path in paths {
                    effectiveDrafts[path] = try await git.blob(path, baseline.snapshot, root)
                }
            }
            let (baseline, sentDrafts) = try await capture(workspace, project, host, purpose, effectiveDrafts, moving: moving)
            try checkWanted()
            activity[host.id] = "Connecting to \(host.name)…"
            let connection = try await hosts.backend.open(host, workspace: project) { [weak self] stage in
                switch stage {
                case .connecting: self?.activity[host.id] = "Connecting to \(host.name)…"
                case .installing(let artifact): self?.activity[host.id] = "Installing Pre Server for \(artifact.platform)…"
                case .starting: self?.activity[host.id] = "Starting Pre Server…"
                }
            }
            do {
                try checkWanted()
                activity[host.id] = "Sending changes…"
                _ = try await connection.send(baseline, folder: store[project, host.id].folder ?? "", check: checkWanted) { [git] haves in
                    try await git.bundle(baseline, haves, root)
                }
                try checkWanted()
                let folder = try await update(baseline, workspace, root, project, host, purpose, drafts: Set(sentDrafts.keys), over: connection)
                if let made = folder.commit {
                    try await take(made, root, project, host, purpose, in: Self.id(folder.worktree), over: connection)
                    connection.close()
                    return try await sync(workspace, host, purpose, drafts, moving: moving)
                }
                if folder.isPaused, let commits = folder.changes?.commits {
                    try await bring(commits, onto: baseline.branch, root, project, host, in: Self.id(folder.worktree), over: connection)
                    connection.close()
                    try? update(project, host.id) {
                        $0.changes?.commits = nil
                        $0.changes?.head = nil
                        $0.isPaused = nil
                        $0.pending = nil
                    }
                    do { return try await sync(workspace, host, purpose, drafts, moving: moving) } catch {
                        // The commits are here, so this isn't a failure to bring them. If syncing is paused by something
                        // else, that sync noted it. Otherwise it goes on once it can.
                        noteSaved(in: workspace, root: root, savedPaths: [], on: host)
                        throw CancellationError()
                    }
                }
                let conflicts = folder.changes?.conflicts ?? 0
                return Ready(connection: connection, worktree: folder.worktree, path: folder.path, baseline: baseline, root: root,
                             hostFiles: folder.hostPaths,
                             notice: conflicts == 0 ? nil : "\(conflicts == 1 ? "1 file" : "\(conflicts) files") changed both here and on the host. The synced copy has the host’s version. To review it, choose Retrieve Changed Files from \(host.name) in the location button’s menu.")
            } catch {
                connection.close()
                throw error
            }
        } catch {
            // Files saved before it still go, as they would have without it.
            if replacedSave == key, !isWanted() { noteSaved(in: workspace, root: root, savedPaths: [], on: host) }
            // What's waiting stays visible in the host menu. A dropped connection is just retried.
            if let paused = error as? Paused {
                try? update(project, host.id) {
                    $0.isPaused = true
                    $0.pending = paused.reason
                }
            }
            // Something else took the place since. The next sync asks for another.
            if case HostConnectionError.failure(.folderUnavailable) = error { try? update(project, host.id) { $0.folder = nil } }
            throw error
        }
    }

    /// Record the files as they may be sent, asking about whatever isn't settled yet.
    private func capture(_ workspace: URL, _ project: Identity<Workspace>, _ host: ExecutionHostProfile, _ purpose: Purpose,
                         _ drafts: [String: Data], moving: Set<String>) async throws -> (GitBaseline, [String: Data]) {
        let task = purpose.waiting
        var attempts = 0
        while true {
            let preview = try await git.preview(workspace, drafts.keys.sorted())
            if let problem = preview.problems.first { throw GitSnapshot.Failure.refused(problem) }
            let record = store[project, host.id]
            guard record.approved else {
                guard purpose != .background else { throw CancellationError() }
                try await approve(preview, project, host, task: task)
                continue
            }
            // A build shouldn't quietly miss a new source file. Otherwise the host menu shows it.
            let undecided = preview.untracked.filter { record.choice(for: $0) == .undecided }
            if task != nil, !undecided.isEmpty {
                let review = try await ask(.files(undecided), host: host.name, task: task)
                try update(project, host.id) { $0.choose(review.selected, of: undecided) }
                continue
            }
            let held = preview.untracked.filter { record.choice(for: $0) != .allowed }
            if held != record.held { try update(project, host.id) { $0.held = held } }
            let sendable = Set(preview.drafts).subtracting(held)
            let sent = drafts.filter { sendable.contains($0.key) }
            do {
                return (try await git.capture(preview, preview.untracked.filter { moving.contains($0) || !held.contains($0) }, sent), sent)
            } catch {
                // A file was saved between reading and recording.
                attempts += 1
                guard attempts < 4 else { throw error }
            }
        }
    }

    /// The default name for a repository's synced folder: its own, after its project's for a linked
    /// worktree (`app-topic`) unless it already starts that way.
    static func folderName(for root: URL) -> String {
        let name = root.lastPathComponent
        // A linked worktree's `.git` is a file naming its private folder, which names the shared one.
        guard let link = try? String(contentsOf: root.appending(path: ".git"), encoding: .utf8), link.hasPrefix("gitdir: ") else { return name }
        let own = URL(fileURLWithPath: link.dropFirst(8).trimmingCharacters(in: .whitespacesAndNewlines), relativeTo: URL(fileURLWithPath: root.path, isDirectory: true))
        guard let common = try? String(contentsOf: own.appending(path: "commondir"), encoding: .utf8) else { return name }
        let shared = URL(fileURLWithPath: common.trimmingCharacters(in: .whitespacesAndNewlines), relativeTo: URL(fileURLWithPath: own.path, isDirectory: true)).standardizedFileURL
        let project = shared.deletingLastPathComponent().lastPathComponent
        guard shared.lastPathComponent == ".git", name != project, !name.hasPrefix(project + "-") else { return name }
        return project + "-" + name
    }

    /// Ask to sync this workspace to `host`, and where. The host checks the folder before anything is
    /// agreed or sent; one it refuses is asked about again.
    private func approve(_ preview: GitTransfer.Preview, _ project: Identity<Workspace>, _ host: ExecutionHostProfile, task: String?) async throws {
        let summary = try await git.summary(preview)
        let (folder, selected) = try await place(.approve(preview, summary), root: preview.root, project, host, task: task)
        try update(project, host.id) {
            $0.folder = folder
            $0.choose(selected, of: preview.untracked)
        }
    }

    /// Ask `kind`, and where this project goes on `host`, until the host accepts the folder.
    func place(_ kind: HostSyncReview.Kind, root: URL, _ project: Identity<Workspace>, _ host: ExecutionHostProfile,
               task: String?) async throws -> (folder: String, selected: Set<String>) {
        var name = Self.folderName(for: root)
        let location = hosts.syncedFolders(on: host.id), agreed = store[project, host.id].commitsFolder
        var asksForLocation = location == nil && agreed == nil
        var shown = agreed ?? location.map { $0 + "/" + name } ?? hosts.suggestedSyncedFolders ?? ""
        var problem: String?, selected: Set<String> = []
        while true {
            let review = try await ask(kind, host: host.name, task: task, prepare: {
                $0.folder = shown
                $0.folderName = name
                $0.asksForLocation = asksForLocation
                $0.folderProblem = problem
                $0.selected = selected
            })
            (shown, name, selected) = (review.folder, review.folderName, review.selected)
            guard let folder = review.chosenFolder else {
                problem = ExecutionHostList.folder(shown) == nil ? "Start with ~/ or /, such as ~/synced." : "Enter a folder name without a slash."
                continue
            }
            activity[host.id] = "Checking the folder on \(host.name)…"
            let connection = try await hosts.backend.open(host, workspace: project) { _ in }
            defer { connection.close() }
            let check = try await connection.checkFolder(folder)
            if asksForLocation, check.problem == nil || check.suggestion != nil {
                hosts.setSyncedFolders(ExecutionHostList.folder(shown), on: host.id)
                asksForLocation = false
            }
            guard check.problem == nil else {
                problem = check.problem
                if let suggestion = check.suggestion { shown = suggestion }
                continue
            }
            return (folder, selected)
        }
    }

    /// Bring the synced folder to a sent baseline. Files changed on the host stay as they are there
    /// unless the person agrees to replace them.
    private func update(_ baseline: GitBaseline, _ workspace: URL, _ root: URL, _ project: Identity<Workspace>, _ host: ExecutionHostProfile,
                        _ purpose: Purpose, drafts: Set<String>, over connection: HostConnection) async throws -> SyncedFolder {
        func sync(_ replacing: HostReplacement) async throws -> SyncedFolder {
            let folder = try await connection.syncFolder(host: host.id, to: baseline, replacing: replacing)
            if let made = folder.commit {
                try update(project, host.id) {
                    $0.hostCommit = $0.hostCommit ?? .init(message: "")
                    $0.hostCommit?.made = made
                }
                return folder
            }
            let previous = store[project, host.id].baseline, taken = store[project, host.id].hostCommit
            try update(project, host.id) {
                $0.changes = folder.changes
                $0.isPaused = folder.isPaused ? true : nil
                $0.pending = folder.isPaused ? Self.pausedReason(folder) : nil
                $0.hostCommit = nil
                guard !folder.isPaused else { return }
                $0.baseline = baseline
                if purpose == .background {
                    // A save during the transfer may already have cleared a draft.
                    $0.uploadedDrafts?.formIntersection(drafts)
                } else {
                    $0.uploadedDrafts = drafts.isEmpty ? nil : drafts
                }
                $0.synced = Date()
                $0.settled = [:]
            }
            if !folder.isPaused, let previous, previous.snapshot != baseline.snapshot { await git.release(previous, root) }
            if let taken, let made = taken.made, let commit = taken.returned {
                hostCommitTaken?(root, MadeCommit(hash: commit.value, previous: made.parent.value, message: taken.message, amended: false))
            }
            return folder
        }

        activity[host.id] = "Updating the synced copy…"
        let settled = store[project, host.id].replaceable
        var folder = try await sync(HostReplacement(files: settled))
        if purpose == .bringCommits, folder.isPaused {
            // The caller takes them.
            if folder.changes?.commits != nil { return folder }
            throw GitSnapshot.Failure.refused(Self.pausedReason(folder) + " Commits can come here only while they directly follow this device’s latest commit.")
        }
        var shown: String?
        // A chat goes on in a paused folder, and says so.
        while folder.commit == nil, purpose.mayAsk, !(purpose.isChat && folder.isPaused), let changes = folder.changes, changes.revision != shown || folder.isPaused,
              folder.isPaused || (changes.conflicts > 0 && purpose != .commit) || (purpose == .changes && shown == nil) {
            let review: HostSyncReview
            do {
                review = try await ask(.hostChanges(changes, path: folder.path, isPaused: folder.isPaused), host: host.name, task: purpose.waiting) { [weak self] in
                    Task { await self?.retrieve(workspace, from: host) }
                }
            } catch {
                if folder.isPaused { throw Paused(reason: Self.pausedReason(folder)) }
                // Everything else was synced. Only a task or a chat's turn can't go on without an answer.
                if purpose.waiting != nil { throw error }
                break
            }
            shown = changes.revision
            guard var replacing = review.replacement else { break }
            activity[host.id] = "Replacing files on the host…"
            replacing.files.merge(settled) { chosen, _ in chosen }
            folder = try await sync(replacing)
        }
        // A shell there may be how they mean to look at those changes.
        if folder.isPaused { throw Paused(reason: Self.pausedReason(folder)) }
        return folder
    }

    private static func pausedReason(_ folder: SyncedFolder) -> String {
        "Sync is paused. \(folder.changes?.summary ?? "")"
    }

    // MARK: Retrieving

    /// Open Retrieve Changes for the workspace's synced folder. `showChanges` opens the list of host
    /// changes from there, to discard some.
    public func retrieve(_ workspace: URL, from host: ExecutionHostProfile, showChanges: (() -> Void)? = nil) async {
        do {
            let root = try await git.repositoryRoot(workspace)
            let project = try HostProjectIDs.identity(for: root, in: projectsURL)
            let source = source(for: project, at: root, on: host)
            guard let folder = try await source.list().first(where: \.isSyncedFolder) else {
                throw GitSnapshot.Failure.refused("There’s no synced copy on \(host.name).")
            }
            // The sheet this came from may still be closing.
            let wait = .milliseconds(600) - (ContinuousClock.now - lastAnswer)
            if wait > .zero { try await Task.sleep(for: wait) }
            retrieval = HostSyncRetrieval(source: source, folder: folder, root: root, host: host,
                                           hasKnownChanges: (store[project, host.id].changes?.count ?? 0) > 0, showChanges: showChanges)
        } catch { retrievalProblem = error.localizedDescription }
    }

    func source(for project: Identity<Workspace>, at root: URL, on host: ExecutionHostProfile) -> HostWorktreeSource {
        let git = git
        return HostWorktreeSource(host: host, backend: hosts.backend, localBlobs: { try await git.blobs($0, root) }) { project }
    }

    /// Reads what the synced folder of the repository at `root` changed, for Remote Changes.
    func changesSource(root: URL, host: ExecutionHostProfile) throws -> (source: HostWorktreeSource, project: Identity<Workspace>) {
        let project = try HostProjectIDs.identity(for: root, in: projectsURL)
        return (source(for: project, at: root, on: host), project)
    }

    /// Whether Git here ignores `path`, so syncing never compares it with the host's.
    public func isIgnored(_ path: String, root: URL) async -> Bool {
        await ((try? git.ignored([path], root)) ?? []).contains(path)
    }

    /// Where accepted host versions are remembered.
    var retrievalFolder: URL { projectsURL.deletingLastPathComponent().appendingPathComponent("Retrieval") }

    public func host(_ id: UUID) -> ExecutionHostProfile? { hosts.list.hosts.first { $0.id == id } }

    /// Hosts that have a synced folder of the repository at `root`, for Remote Changes.
    public func hostsWithSyncedFolder(root: URL) -> [ExecutionHostProfile] {
        guard !hosts.list.hosts.isEmpty, let project = HostProjectIDs.known(for: root, in: projectsURL) else { return [] }
        return hosts.list.hosts.filter { store[project, $0.id].synced != nil }
    }

    /// A task or terminal command on `host` finished, so its files may have changed.
    public func noteWorkEnded(on host: UUID) { workEnded[host, default: 0] += 1 }

    /// The same for work in a worktree on its own branch, which is read again. The synced folder had no part in it.
    public func noteWorktreeWorkEnded(root: URL?, on host: UUID) {
        guard let root, let profile = self.host(host) else { return noteWorkEnded(on: host) }
        Task {
            await refreshWorktrees(root: root, on: profile)
            noteWorkEnded(on: host)
        }
    }

    /// Files were retrieved from the synced folder on `host`. They count as synced from here on, so
    /// send them back as they are now. If that can't happen yet, the next sync does it.
    public func noteRetrieved(_ files: [String: String], copiedAnyway: Set<String> = [], isCurrent: Bool = true,
                              for workspace: URL, from host: ExecutionHostProfile) async {
        guard !files.isEmpty, let root = try? await git.repositoryRoot(workspace),
              let project = HostProjectIDs.known(for: root, in: projectsURL) else { return }
        // A file ignored here is never sent, so counting it as synced would delete it there.
        guard let ignored = try? await git.ignored(Set(files.keys), root) else { return }
        try? update(project, host.id) {
            $0.noteRetrieved(files.filter { !ignored.contains($0.key) }, copiedAnyway: copiedAnyway, isCurrent: isCurrent)
        }
        // While syncing is paused, nothing else makes the listed count out of date.
        let target = TargetKey(project: project, host: host.id)
        if isCurrent, let listed = listedCounts[target] {
            let left = max(0, listed.count - files.keys.count { !copiedAnyway.contains($0) })
            listedCounts[target] = ListedCount(synced: listed.synced, revision: listed.revision, count: left)
        }
        try? await ready(for: workspace, on: host, purpose: .background).connection.close()
    }

    /// Leave local edits only on `host`. `files` names each one's version here; `untracked` are those
    /// Git doesn't track. `restore` takes them out of the files here. Until it runs both sides have
    /// the edits, so stopping at any point loses nothing.
    func keepOnHost(_ files: [String: String], untracked: Set<String>, root: URL, host: ExecutionHostProfile,
                    restore: @escaping () async throws -> Void) async throws {
        let project = try HostProjectIDs.identity(for: root, in: projectsURL)
        guard store[project, host.id].pausesSaves != true else {
            throw GitSnapshot.Failure.refused("Syncing to \(host.name) is paused. Turn off Pause Syncing first.")
        }
        // Send these paths once without changing the person's choices for later syncs.
        let ready = try await ready(for: root, on: host, purpose: .background, drafts: [:], moving: untracked, isWanted: { true })
        defer { ready.connection.close() }
        let conflicts = Set(ready.hostFiles).intersection(files.keys).sorted()
        guard conflicts.isEmpty else {
            throw GitSnapshot.Failure.refused("\(conflicts.prefix(3).joined(separator: ", ")) also changed on \(host.name). Move that version here first.")
        }
        // No sync may run in between: it would agree on the edits again, and the one after
        // `restore` would then undo them on the host.
        try await inTurn {
            try await ready.connection.keepOnHost(files, host: host.id)
            try ChangeRetrieval.forget(Set(files.keys), key: RemoteChangesState.key(project, ready.worktree.id.value.uuidString.lowercased()),
                                       storage: self.retrievalFolder)
            try await restore()
        }
    }

    // MARK: Removing

    /// Remove Synced Copy: look at it, then ask with what would be lost.
    public func askToRemove(_ workspace: URL, from host: ExecutionHostProfile) async {
        do {
            let root = try await git.repositoryRoot(workspace)
            guard let project = HostProjectIDs.known(for: root, in: projectsURL) else { return }
            guard let folder = try await idleFolder(of: project, on: host) else {
                // Already gone there. Forget it here too.
                return try await removeSyncedFolder(of: project, on: host)
            }
            removal = HostSyncRemoval(project: project, folder: folder, host: host)
        } catch { removalProblem = error.localizedDescription }
    }

    /// The synced folder as it is now, or nil when it's gone. Throws the reason when it has to stay as it is.
    private func idleFolder(of project: Identity<Workspace>, on host: ExecutionHostProfile) async throws -> ManagedWorktreeStatus? {
        let list = try await HostWorktreeSource(host: host, backend: hosts.backend) { project }.list()
        guard let folder = list.first(where: \.isSyncedFolder) else { return nil }
        if let problem = folder.problem { throw GitSnapshot.Failure.refused("\(problem) \(folder.path)") }
        guard !folder.inUse else {
            throw GitSnapshot.Failure.refused("It’s in use. Stop its tasks and close its terminals first. \(folder.path)")
        }
        return folder
    }

    /// Move Synced Copy: ask where, starting from the host's location for synced folders, and move
    /// it there with everything in it. What goes wrong is shown with the question, asked again.
    public func move(_ workspace: URL, on host: ExecutionHostProfile) async {
        do {
            try await inTurn { [self] in
                defer { activity[host.id] = nil }
                let root = try await git.repositoryRoot(workspace)
                guard let project = HostProjectIDs.known(for: root, in: projectsURL) else { return }
                activity[host.id] = "Checking the folder on \(host.name)…"
                guard let current = try await idleFolder(of: project, on: host) else {
                    throw GitSnapshot.Failure.refused("It’s no longer on \(host.name). The next sync makes it again.")
                }
                let typed = store[project, host.id].folder
                var shown = hosts.syncedFolders(on: host.id).map { $0 + "/" + (current.path as NSString).lastPathComponent }
                    ?? typed ?? current.path
                var problem: String?
                while true {
                    let review = try await ask(.move(path: current.path, typed: typed), host: host.name, task: nil, prepare: {
                        $0.folder = shown
                        $0.folderProblem = problem
                    })
                    shown = review.folder
                    guard let folder = review.chosenFolder else {
                        problem = "Start with ~/ or /, such as ~/synced/app."
                        continue
                    }
                    do {
                        activity[host.id] = "Moving the synced copy…"
                        let connection = try await hosts.backend.open(host, workspace: project) { _ in }
                        defer { connection.close() }
                        let check = try await connection.checkFolder(folder, moving: true)
                        if let refused = check.problem {
                            problem = refused
                            if let suggestion = check.suggestion { shown = suggestion }
                            continue
                        }
                        _ = try await connection.moveSyncedFolder(host: host.id, to: folder)
                    } catch {
                        problem = error.localizedDescription
                        continue
                    }
                    try update(project, host.id) { $0.folder = folder }
                    return
                }
            }
        } catch { if !Self.isDeclined(error) { moveProblem = error.localizedDescription } }
    }

    /// Only what the question described may be deleted: a folder that was clean then and has
    /// changes now is refused.
    func confirm(_ removal: HostSyncRemoval) async {
        do { try await removeSyncedFolder(of: removal.project, on: removal.host, discardingChanges: !removal.folder.isDisposable) }
        catch { removalProblem = error.localizedDescription }
    }

    /// This workspace's hosts with a synced folder. Ask before the workspace's folder is deleted.
    public func syncedHosts(root: URL) -> (project: Identity<Workspace>, hosts: [ExecutionHostProfile])? {
        guard let project = HostProjectIDs.known(for: root, in: projectsURL) else { return nil }
        let ids = HostSyncStore.load(from: storeURL).syncedHosts(of: project)
        let found = hosts.list.hosts.filter { ids.contains($0.id) }
        return found.isEmpty ? nil : (project, found)
    }

    /// Remove a project's synced folder. The host keeps one that's in use or has changes of its own,
    /// which is thrown as the reason, unless `discardingChanges`.
    public func removeSyncedFolder(of project: Identity<Workspace>, on host: ExecutionHostProfile, discardingChanges: Bool = false) async throws {
        let source = HostWorktreeSource(host: host, backend: hosts.backend) { project }
        if let folder = try await source.list().first(where: \.isSyncedFolder) {
            do { try await source.remove(folder.id, discardingChanges: discardingChanges) } catch HostConnectionError.failure(.worktreeHasWork) {
                throw GitSnapshot.Failure.refused("Files were changed there. They’re in \(folder.path).")
            }
        }
        let key = TargetKey(project: project, host: host.id)
        clearPendingSave(for: key)
        var fresh = HostSyncStore.load(from: storeURL)
        // Worktrees beside it stay, with what was agreed for them.
        fresh[project, host.id] = fresh[project, host.id].withoutSyncedFolder
        try save(fresh)
    }

    // MARK: Sync on save

    /// Drop any remembered uploaded drafts for `savedPaths` across every host for `root`.
    /// Call this on every save inside the repository, even when another destination is active,
    /// so switching back later doesn't restore a stale draft.
    public func clearUploadedDrafts(in root: URL, savedPaths: [String]) {
        guard !savedPaths.isEmpty, let project = HostProjectIDs.known(for: root, in: projectsURL) else { return }
        for host in store.syncedHosts(of: project) {
            guard let drafts = store[project, host].uploadedDrafts, !drafts.isDisjoint(with: savedPaths) else { continue }
            try? update(project, host) { $0.uploadedDrafts?.subtract(savedPaths) }
        }
    }

    /// Files were saved in `workspace`. Syncs in the background while connected to `host`
    /// (combining rapid saves without blocking editing); while offline, waits and sends the
    /// current state once on reconnect. Pass no paths when the workspace switches back to `host`,
    /// which may have missed saves. On the Mac, connects a host that isn't yet. Never prompts or pops up errors.
    public func noteSaved(in workspace: URL, root: URL? = nil, savedPaths: [String], on host: ExecutionHostProfile) {
        let repoRoot = root ?? workspace
        clearUploadedDrafts(in: repoRoot, savedPaths: savedPaths)
        guard let project = HostProjectIDs.known(for: repoRoot, in: projectsURL),
              store[project, host.id].approved, store[project, host.id].pausesSaves != true || store[project, host.id].hostCommit != nil else { return }
        let key = TargetKey(project: project, host: host.id)
        let pending = PendingSave(workspace: workspace, root: repoRoot, host: host)
        if hosts.session(host).state == .connected {
            waitingForReconnect[key] = nil
            scheduleBackgroundSync(key: key, pending: pending)
        } else {
            saveTimers[key]?.cancel()
            saveTimers[key] = nil
            needsFollowUp[key] = nil
            waitingForReconnect[key] = pending
            observeSession(for: host)
            #if os(macOS)
            if hosts.session(host).state == .idle { hosts.session(host).connect() }
            #endif
        }
    }

    /// Pause Syncing: saves stay here until it's turned off, which sends the files as they are then.
    /// Tasks, new terminals and Update Synced Copy still bring the synced folder up to date.
    public func setPaused(_ paused: Bool, for workspace: URL, on host: ExecutionHostProfile) {
        guard let project = HostProjectIDs.known(for: workspace, in: projectsURL) else { return }
        try? update(project, host.id) { $0.pausesSaves = paused ? true : nil }
        if paused { cancelPendingSave(for: workspace, on: host.id) } else { noteSaved(in: workspace, savedPaths: [], on: host) }
    }

    /// Cancel any debounced, queued or reconnect-deferred background sync for `root` on `hostID`
    /// (for example when the workspace switches to another host).
    public func cancelPendingSave(for root: URL, on hostID: UUID) {
        guard let project = HostProjectIDs.known(for: root, in: projectsURL) else { return }
        let key = TargetKey(project: project, host: hostID)
        cancellations[key, default: 0] += 1
        clearPendingSave(for: key)
    }

    private func clearPendingSave(for key: TargetKey) {
        saveTimers[key]?.cancel()
        saveTimers[key] = nil
        needsFollowUp[key] = nil
        waitingForReconnect[key] = nil
        if replacedSave == key { replacedSave = nil }
    }

    private func scheduleBackgroundSync(key: TargetKey, pending: PendingSave) {
        saveTimers[key]?.cancel()
        saveTimers[key] = Task { [weak self] in
            guard let self else { return }
            if saveDebounce > .zero { try? await Task.sleep(for: saveDebounce) }
            guard !Task.isCancelled else { return }
            saveTimers[key] = nil
            guard hosts.session(pending.host).state == .connected else {
                waitingForReconnect[key] = pending
                observeSession(for: pending.host)
                return
            }
            if runningBackground.contains(key) {
                needsFollowUp[key] = pending
                return
            }
            await performBackgroundSync(key: key, pending: pending)
        }
    }

    private func performBackgroundSync(key: TargetKey, pending initial: PendingSave) async {
        runningBackground.insert(key)
        defer { runningBackground.remove(key) }
        var current = initial
        while true {
            guard store[key.project, key.host].approved else { break }
            guard hosts.session(current.host).state == .connected else {
                waitingForReconnect[key] = current
                observeSession(for: current.host)
                break
            }
            let cancelled = cancellations[key]
            do {
                let ready = try await ready(for: current.workspace, on: current.host, purpose: .background,
                                            isWanted: { [weak self] in self?.cancellations[key] == cancelled })
                ready.connection.close()
            } catch {
                if Self.isTransientDisconnect(error) {
                    waitingForReconnect[key] = current
                    observeSession(for: current.host)
                    if hosts.session(current.host).state == .connected {
                        try? update(key.project, key.host) { $0.pending = error.localizedDescription }
                    }
                    break
                }
                if !(error is CancellationError), !(error is Paused) {
                    try? update(key.project, key.host) { $0.pending = error.localizedDescription }
                }
            }
            if let next = needsFollowUp.removeValue(forKey: key) {
                current = next
                continue
            }
            break
        }
    }

    private func observeSession(for host: ExecutionHostProfile) {
        guard sessionObservations[host.id] == nil else { return }
        let hostID = host.id
        sessionObservations[hostID] = hosts.session(host).$state
            .dropFirst()
            .sink { [weak self] state in
                guard state == .connected else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.hosts.session(host).state == .connected else { return }
                    let ready = self.waitingForReconnect.filter { $0.key.host == hostID }
                    for (key, pending) in ready {
                        self.waitingForReconnect[key] = nil
                        self.scheduleBackgroundSync(key: key, pending: pending)
                    }
                    if !self.waitingForReconnect.keys.contains(where: { $0.host == hostID }) {
                        self.sessionObservations[hostID] = nil
                    }
                }
            }
    }

    private static func isTransientDisconnect(_ error: any Error) -> Bool {
        if let connect = error as? ServerConnectError { return connect.recovery == .retryAutomatically }
        if case HostConnectionError.closed = error { return true }
        return false
    }

    // MARK: Host menu

    /// Update Synced Copy: bring the synced folder up to date for shells already open in it. Returns what
    /// went wrong, if anything did. `showingChanges` also lists what changed only on the host.
    public func syncNow(_ workspace: URL, on host: ExecutionHostProfile, showingChanges: Bool = false) async -> String? {
        do {
            try await ready(for: workspace, on: host, purpose: showingChanges ? .changes : .manual).connection.close()
            return nil
        } catch { return Self.isDeclined(error) ? nil : error.localizedDescription }
    }

    /// Choose again which untracked files are sent. True when something is now allowed.
    public func reviewHeldFiles(_ workspace: URL, on host: ExecutionHostProfile) async throws -> Bool {
        try await inTurn { [self] in
            let root = try await git.repositoryRoot(workspace)
            let project = try HostProjectIDs.identity(for: root, in: projectsURL)
            let record = store[project, host.id]
            let held = try await git.preview(workspace, []).untracked.filter { record.choice(for: $0) != .allowed }
            if held != record.held { try update(project, host.id) { $0.held = held } }
            guard !held.isEmpty, let review = try? await ask(.files(held), host: host.name, task: nil) else { return false }
            try update(project, host.id) {
                $0.choose(review.selected, of: held)
                $0.held = held.filter { !review.selected.contains($0) }
            }
            return !review.selected.isEmpty
        }
    }
}
