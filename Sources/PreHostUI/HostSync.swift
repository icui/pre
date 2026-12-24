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
        case approve(GitTransfer.Preview)
        /// Untracked files nobody decided about, or (from the host menu) all that aren't sent.
        case files([String])
        case secrets([SecretFinding])
        /// `isPaused`: nothing is synced until these are replaced.
        case hostChanges(HostChanges, path: String, isPaused: Bool)
    }

    public let kind: Kind
    public let host: String
    /// The task waiting for the answer, if one is.
    public let task: String?
    @Published public var selected: Set<String> = []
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

    init(source: HostWorktreeSource, folder: ManagedWorktreeStatus, root: URL, host: ExecutionHostProfile) {
        self.source = source
        self.folder = folder
        self.root = root
        self.host = host
    }
}

/// Keeps one workspace's synced folders in step with its files (Mac and iPad). A sync asks for
/// what it needs the first time, then sends only what was agreed to. Files changed on the host stay
/// as they are there unless the person retrieves them or replaces exactly what they were shown.
@MainActor
public final class HostSync: ObservableObject {
    /// Where a run or shell goes.
    public enum Target: Sendable {
        case syncedFolder
        /// A separate copy of the files as they are now.
        case newWorktree
    }

    public enum Purpose: Equatable {
        case task(String)
        case terminal
        /// Sync Now.
        case manual
        /// Show what changed on the host, also when nothing needs an answer.
        case changes
        /// Never asks.
        case background

        var task: String? { if case .task(let label) = self { label } else { nil } }
        var mayAsk: Bool { self != .terminal && self != .background }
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
        /// Why a terminal's folder isn't up to date.
        public let notice: String?
    }

    /// The host's copy or the history holds something the person was asked about and didn't agree
    /// to. Nothing was written, and there's nothing more to tell them.
    public struct Paused: Error, LocalizedError {
        public let reason: String
        public var errorDescription: String? { reason }
    }

    /// The person said no, so there's nothing to report.
    public static func isDeclined(_ error: any Error) -> Bool { error is CancellationError || error is Paused }

    @Published public var review: HostSyncReview?
    @Published public var retrieval: HostSyncRetrieval?
    /// Why Retrieve Changes couldn't open.
    @Published public var retrievalProblem: String?
    /// What's checked out in the hosts' own folders, as last seen, by host and path.
    @Published private var branches: [String: String] = [:]
    /// What's happening now, by host.
    @Published public private(set) var activity: [UUID: String] = [:]
    @Published private var store: HostSyncStore
    private let storeURL: URL
    private let projectsURL: URL
    private let hosts: HostsModel
    private let git: HostGit
    /// Syncs run one at a time, as each may ask something.
    private var last: Task<Void, Never>?
    private var lastAnswer = ContinuousClock.now - .seconds(1)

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
    }

    /// How the repository at `root` stands with a host.
    public func record(root: URL, host: UUID) -> HostSyncRecord {
        HostProjectIDs.known(for: root, in: projectsURL).map { store[$0, host] } ?? HostSyncRecord()
    }

    private func update(_ project: Identity<Workspace>, _ host: UUID, _ change: (inout HostSyncRecord) -> Void) throws {
        // Read again: another window keeps its own workspace's records in the same file.
        var fresh = HostSyncStore.load(from: storeURL)
        change(&fresh[project, host])
        try fresh.save(to: storeURL)
        store = fresh
    }

    private func ask(_ kind: HostSyncReview.Kind, host: String, task: String?, retrieve: (() -> Void)? = nil) async throws -> HostSyncReview {
        // A sheet shown while the one before is still closing would be dropped.
        let wait = .milliseconds(600) - (ContinuousClock.now - lastAnswer)
        if wait > .zero { try await Task.sleep(for: wait) }
        var review: HostSyncReview!
        let accepted = await withCheckedContinuation { continuation in
            review = HostSyncReview(kind, host: host, task: task, retrieve: retrieve) { continuation.resume(returning: $0) }
            self.review = review
        }
        lastAnswer = .now
        self.review = nil
        guard accepted else { throw CancellationError() }
        return review
    }

    /// Runs `body` after every sync before it.
    private func inTurn<T: Sendable>(_ body: @escaping () async throws -> T) async throws -> T {
        let previous = last
        let work = Task { () async throws -> T in
            await previous?.value
            return try await body()
        }
        last = Task { _ = await work.result }
        return try await work.value
    }

    // MARK: Syncing

    /// Bring the target up to date with `workspace` and return it ready to use. `drafts` are
    /// unsaved edits the person chose to include, by repository-relative path. Throws
    /// `CancellationError` when a question was declined; whatever waited for this must not start.
    /// A terminal still gets an existing synced folder as it is, with the reason in `notice`.
    public func ready(_ target: Target, for workspace: URL, on host: ExecutionHostProfile, purpose: Purpose,
                      drafts: [String: Data] = [:]) async throws -> Ready {
        // The sheet or alert this came from may still be closing.
        if purpose != .background { lastAnswer = .now }
        return try await inTurn { [self] in
            defer { activity[host.id] = nil }
            do {
                return try await sync(target, workspace, host, purpose, drafts)
            } catch {
                guard purpose == .terminal, target == .syncedFolder, !(error is ServerConnectError), !(error is CancellationError),
                      let ready = try? await asItIs(workspace, host, notice: error.localizedDescription) else { throw error }
                return ready
            }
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

    private func sync(_ target: Target, _ workspace: URL, _ host: ExecutionHostProfile, _ purpose: Purpose,
                      _ drafts: [String: Data]) async throws -> Ready {
        let task = purpose.task
        activity[host.id] = "Reading files…"
        let root: URL
        do { root = try await git.repositoryRoot(workspace) } catch {
            guard purpose != .background else { throw error }
            _ = try await ask(.initialize(workspace), host: host.name, task: task)
            try await git.initialize(workspace)
            root = try await git.repositoryRoot(workspace)
        }
        let project = try HostProjectIDs.identity(for: root, in: projectsURL)
        let key = TargetKey(project: project, host: host.id)
        if target == .syncedFolder, purpose != .background {
            clearPendingSave(for: key)
        }

        do {
            var effectiveDrafts = drafts
            let record = store[project, host.id]
            if purpose == .background, let paths = record.uploadedDrafts, let baseline = record.baseline {
                for path in paths {
                    effectiveDrafts[path] = try await git.blob(path, baseline.snapshot, root)
                }
            }
            let (baseline, sentDrafts) = try await capture(workspace, project, host, purpose, effectiveDrafts)
            activity[host.id] = "Connecting to \(host.name)…"
            let connection = try await hosts.backend.open(host, workspace: project) { [weak self] stage in
                switch stage {
                case .connecting: self?.activity[host.id] = "Connecting to \(host.name)…"
                case .installing(let artifact): self?.activity[host.id] = "Installing Pre Server for \(artifact.platform)…"
                case .starting: self?.activity[host.id] = "Starting Pre Server…"
                }
            }
            do {
                try await send(baseline, root, project, host, target, purpose, over: connection)
                let ready: Ready
                switch target {
                case .newWorktree:
                    activity[host.id] = "Making a worktree…"
                    let made = try await connection.prepare(Worktree(workspace: project, host: Identity(host.id)), baseline: baseline)
                    ready = Ready(connection: connection, worktree: made.worktree, path: made.path, baseline: baseline, root: root, hostFiles: [], notice: nil)
                case .syncedFolder:
                    let folder = try await update(baseline, workspace, root, project, host, purpose, drafts: Set(sentDrafts.keys), over: connection)
                    let conflicts = folder.changes?.conflicts ?? 0
                    ready = Ready(connection: connection, worktree: folder.worktree, path: folder.path, baseline: baseline, root: root,
                                  hostFiles: folder.hostPaths,
                                  notice: conflicts == 0 ? nil : "\(conflicts == 1 ? "1 file" : "\(conflicts) files") changed both here and on the host. This folder has the host’s version. Review it from the host menu.")
                }
                return ready
            } catch {
                connection.close()
                throw error
            }
        } catch {
            // What's waiting stays visible in the host menu. A dropped connection is just retried.
            if let paused = error as? Paused { try? update(project, host.id) { $0.pending = paused.reason } }
            throw error
        }
    }

    /// Record the files as they may be sent, asking about whatever isn't settled yet.
    private func capture(_ workspace: URL, _ project: Identity<Workspace>, _ host: ExecutionHostProfile, _ purpose: Purpose,
                         _ drafts: [String: Data]) async throws -> (GitBaseline, [String: Data]) {
        let task = purpose.task
        var attempts = 0
        while true {
            let preview = try await git.preview(workspace, drafts.keys.sorted())
            if let problem = preview.problems.first { throw GitSnapshot.Failure.refused(problem) }
            let record = store[project, host.id]
            guard record.approved else {
                guard purpose != .background else { throw CancellationError() }
                let review = try await ask(.approve(preview), host: host.name, task: task)
                try update(project, host.id) {
                    $0.approved = true
                    $0.choose(review.selected, of: preview.untracked)
                }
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
                return (try await git.capture(preview, preview.untracked.filter { !held.contains($0) }, sent), sent)
            } catch {
                // A file was saved between reading and recording.
                attempts += 1
                guard attempts < 4 else { throw error }
            }
        }
    }

    private struct Unapproved: Error { let findings: [SecretFinding] }

    /// Send the baseline once every likely secret in it was agreed to.
    private func send(_ baseline: GitBaseline, _ root: URL, _ project: Identity<Workspace>, _ host: ExecutionHostProfile,
                      _ target: Target, _ purpose: Purpose, over connection: HostConnection) async throws {
        while true {
            activity[host.id] = "Sending changes…"
            var sent: [SecretFinding] = []
            do {
                _ = try await connection.send(baseline, project: root.lastPathComponent) { [self] haves in
                    if haves.contains(baseline.snapshot) { return nil }
                    // Before anything is uploaded. If this can't finish, nothing is.
                    sent = try await git.outgoingSecrets(baseline, haves, root)
                    let unapproved = store[project, host.id].unapproved(sent)
                    guard unapproved.isEmpty else { throw Unapproved(findings: unapproved) }
                    return try await git.bundle(baseline, haves, root)
                }
                // The host has them now, so committing one later isn't news.
                if !sent.isEmpty { try update(project, host.id) { $0.versions.formUnion(sent.map(\.version)) } }
                return
            } catch let error as Unapproved {
                let count = Set(error.findings.map(\.version.path)).count
                let reason = "\(count == 1 ? "A file that may hold a secret needs" : "\(count) files that may hold secrets need") your approval before anything is sent."
                if purpose == .background { throw Paused(reason: reason) }
                // A terminal opens in the synced folder as it is, once there is one.
                if purpose == .terminal, target == .syncedFolder, store[project, host.id].synced != nil { throw Paused(reason: reason) }
                try update(project, host.id) { $0.pending = reason }
                do { _ = try await ask(.secrets(error.findings), host: host.name, task: purpose.task) } catch { throw Paused(reason: reason) }
                try update(project, host.id) {
                    $0.approve(error.findings)
                    $0.pending = nil
                }
            }
        }
    }

    /// Bring the synced folder to a sent baseline. Files changed on the host stay as they are there
    /// unless the person agrees to replace them.
    private func update(_ baseline: GitBaseline, _ workspace: URL, _ root: URL, _ project: Identity<Workspace>, _ host: ExecutionHostProfile,
                        _ purpose: Purpose, drafts: Set<String>, over connection: HostConnection) async throws -> SyncedFolder {
        func sync(_ replacing: HostReplacement) async throws -> SyncedFolder {
            let folder = try await connection.syncFolder(host: host.id, to: baseline, replacing: replacing)
            let previous = store[project, host.id].baseline
            try update(project, host.id) {
                $0.changes = folder.changes
                $0.pending = folder.isPaused ? Self.pausedReason(folder) : nil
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
            return folder
        }

        activity[host.id] = "Updating the synced folder…"
        let settled = store[project, host.id].replaceable
        var folder = try await sync(HostReplacement(files: settled))
        var shown: String?
        while purpose.mayAsk, let changes = folder.changes, changes.revision != shown || folder.isPaused,
              folder.isPaused || changes.conflicts > 0 || (purpose == .changes && shown == nil) {
            let review: HostSyncReview
            do {
                review = try await ask(.hostChanges(changes, path: folder.path, isPaused: folder.isPaused), host: host.name, task: purpose.task) { [weak self] in
                    Task { await self?.retrieve(workspace, from: host) }
                }
            } catch {
                if folder.isPaused { throw Paused(reason: Self.pausedReason(folder)) }
                // Everything else was synced. Only a task can't go on without an answer.
                if purpose.task != nil { throw error }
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

    /// Open Retrieve Changes for the workspace's synced folder.
    public func retrieve(_ workspace: URL, from host: ExecutionHostProfile) async {
        do {
            let root = try await git.repositoryRoot(workspace)
            let project = try HostProjectIDs.identity(for: root, in: projectsURL)
            let source = HostWorktreeSource(host: host, backend: hosts.backend) { project }
            guard let folder = try await source.list().first(where: \.isSyncedFolder) else {
                throw GitSnapshot.Failure.refused("There’s no synced folder on \(host.name).")
            }
            // The sheet this came from may still be closing.
            let wait = .milliseconds(600) - (ContinuousClock.now - lastAnswer)
            if wait > .zero { try await Task.sleep(for: wait) }
            retrieval = HostSyncRetrieval(source: source, folder: folder, root: root, host: host)
        } catch { retrievalProblem = error.localizedDescription }
    }

    /// Files were retrieved from the synced folder on `host`. They count as synced from here on, so
    /// send them back as they are now. If that can't happen yet, the next sync does it.
    public func noteRetrieved(_ files: [String: String], for workspace: URL, from host: ExecutionHostProfile) async {
        guard !files.isEmpty, let root = try? await git.repositoryRoot(workspace),
              let project = HostProjectIDs.known(for: root, in: projectsURL) else { return }
        try? update(project, host.id) { $0.noteRetrieved(files) }
        try? await ready(.syncedFolder, for: workspace, on: host, purpose: .background).connection.close()
    }

    // MARK: Host folders

    /// A connection for running in one of the host's own folders. Nothing is sent.
    public func connect(_ workspace: URL, to host: ExecutionHostProfile) async throws -> HostConnection {
        let root = (try? await git.repositoryRoot(workspace)) ?? workspace
        return try await hosts.backend.open(host, workspace: HostProjectIDs.identity(for: root, in: projectsURL)) { _ in }
    }

    /// The branch last seen in a host's own folder.
    public func branch(of folder: RemoteWorkspaceFolder) -> String? { branches[Self.key(folder)] }

    private static func key(_ folder: RemoteWorkspaceFolder) -> String { "\(folder.hostID)/\(folder.path)" }

    /// Look again, over `connection` or a new one.
    public func refreshBranch(of folder: RemoteWorkspaceFolder, for workspace: URL, over connection: HostConnection? = nil) async {
        guard let host = hosts.list.hosts.first(where: { $0.id == folder.hostID }) else { return }
        var own: HostConnection?
        if connection == nil { own = try? await connect(workspace, to: host) }
        defer { own?.close() }
        guard let open = connection ?? own, let branch = try? await open.branch(of: folder.path) else { return }
        if branches[Self.key(folder)] != branch { branches[Self.key(folder)] = branch }
    }

    // MARK: Removing

    /// This workspace's hosts with a synced folder. Ask before the workspace's folder is deleted.
    public func syncedHosts(root: URL) -> (project: Identity<Workspace>, hosts: [ExecutionHostProfile])? {
        guard let project = HostProjectIDs.known(for: root, in: projectsURL) else { return nil }
        let ids = HostSyncStore.load(from: storeURL).syncedHosts(of: project)
        let found = hosts.list.hosts.filter { ids.contains($0.id) }
        return found.isEmpty ? nil : (project, found)
    }

    /// Remove a project's synced folder. The host keeps one that's in use or has changes of its own,
    /// which is thrown as the reason.
    public func removeSyncedFolder(of project: Identity<Workspace>, on host: ExecutionHostProfile) async throws {
        let source = HostWorktreeSource(host: host, backend: hosts.backend) { project }
        if let folder = try await source.list().first(where: \.isSyncedFolder) {
            do { try await source.remove(folder.id, discardingChanges: false) } catch HostConnectionError.failure(.worktreeHasWork) {
                throw GitSnapshot.Failure.refused("Files were changed there. They’re in \(folder.path).")
            }
        }
        let key = TargetKey(project: project, host: host.id)
        clearPendingSave(for: key)
        var fresh = HostSyncStore.load(from: storeURL)
        fresh.forget(project, host.id)
        try fresh.save(to: storeURL)
        store = fresh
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
    /// current state once on reconnect. On the Mac, connects a host that isn't yet. Never prompts or pops up errors.
    public func noteSaved(in workspace: URL, root: URL? = nil, savedPaths: [String], on host: ExecutionHostProfile) {
        let repoRoot = root ?? workspace
        clearUploadedDrafts(in: repoRoot, savedPaths: savedPaths)
        guard let project = HostProjectIDs.known(for: repoRoot, in: projectsURL),
              store[project, host.id].approved else { return }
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
            // A workspace's Run on host needn't be the one Settings › Hosts connects.
            if hosts.session(host).state == .idle { hosts.session(host).connect() }
            #endif
        }
    }

    /// Cancel any debounced or reconnect-deferred background sync for `root` on `hostID`
    /// (for example when switching the workspace to Host Folder).
    public func cancelPendingSave(for root: URL, on hostID: UUID) {
        guard let project = HostProjectIDs.known(for: root, in: projectsURL) else { return }
        clearPendingSave(for: TargetKey(project: project, host: hostID))
    }

    private func clearPendingSave(for key: TargetKey) {
        saveTimers[key]?.cancel()
        saveTimers[key] = nil
        needsFollowUp[key] = nil
        waitingForReconnect[key] = nil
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
            do {
                let ready = try await ready(.syncedFolder, for: current.workspace, on: current.host, purpose: .background)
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

    /// Sync Now: bring the synced folder up to date for shells already open in it. Returns what
    /// went wrong, if anything did. `showingChanges` also lists what changed only on the host.
    public func syncNow(_ workspace: URL, on host: ExecutionHostProfile, showingChanges: Bool = false) async -> String? {
        do {
            try await ready(.syncedFolder, for: workspace, on: host, purpose: showingChanges ? .changes : .manual).connection.close()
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
