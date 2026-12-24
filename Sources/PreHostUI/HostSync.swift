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
        case hostChanges(HostChanges, path: String)
    }

    public let kind: Kind
    public let host: String
    /// The task waiting for the answer, if one is.
    public let task: String?
    @Published public var selected: Set<String> = []
    private var answer: ((Bool) -> Void)?

    init(_ kind: Kind, host: String, task: String?, answer: @escaping (Bool) -> Void) {
        self.kind = kind
        self.host = host
        self.task = task
        self.answer = answer
    }

    /// Once: leaving the sheet any other way declines.
    public func finish(_ accepted: Bool) {
        answer?(accepted)
        answer = nil
    }
}

/// Keeps one workspace's synced folders in step with its files (Mac and iPad). A sync asks for
/// what it needs the first time, then sends only what was agreed to. It never writes over changes
/// made on the host unless the person replaces exactly the changes they were shown.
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
    }

    /// A folder on the host ready to use, over a connection the caller now owns.
    public struct Ready: Sendable {
        public let connection: HostConnection
        public let worktree: Worktree
        public let path: String
        /// What it holds, or nil when it was left as it was.
        public let baseline: GitBaseline?
        public let root: URL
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

    /// `projects` holds the repositories' identities.
    public init(hosts: HostsModel, git: HostGit, folder: URL, projects: URL = HostProjectIDs.defaultURL()) {
        self.hosts = hosts
        self.git = git
        projectsURL = projects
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

    private func ask(_ kind: HostSyncReview.Kind, host: String, task: String?) async throws -> HostSyncReview {
        // A sheet shown while the one before is still closing would be dropped.
        let wait = .milliseconds(600) - (ContinuousClock.now - lastAnswer)
        if wait > .zero { try await Task.sleep(for: wait) }
        var review: HostSyncReview!
        let accepted = await withCheckedContinuation { continuation in
            review = HostSyncReview(kind, host: host, task: task) { continuation.resume(returning: $0) }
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
        lastAnswer = .now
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
        return Ready(connection: connection, worktree: folder.worktree, path: folder.path, baseline: nil, root: root,
                     notice: "This folder isn’t up to date. " + notice)
    }

    private func sync(_ target: Target, _ workspace: URL, _ host: ExecutionHostProfile, _ purpose: Purpose,
                      _ drafts: [String: Data]) async throws -> Ready {
        let task: String? = if case .task(let label) = purpose { label } else { nil }
        activity[host.id] = "Reading files…"
        let root: URL
        do { root = try await git.repositoryRoot(workspace) } catch {
            _ = try await ask(.initialize(workspace), host: host.name, task: task)
            try await git.initialize(workspace)
            root = try await git.repositoryRoot(workspace)
        }
        let project = try HostProjectIDs.identity(for: root, in: projectsURL)

        do {
            let baseline = try await capture(workspace, project, host, task, drafts)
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
                    ready = Ready(connection: connection, worktree: made.worktree, path: made.path, baseline: baseline, root: root, notice: nil)
                case .syncedFolder:
                    let folder = try await update(baseline, root, project, host, purpose, over: connection)
                    ready = Ready(connection: connection, worktree: folder.worktree, path: folder.path, baseline: baseline, root: root, notice: nil)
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
    private func capture(_ workspace: URL, _ project: Identity<Workspace>, _ host: ExecutionHostProfile, _ task: String?,
                         _ drafts: [String: Data]) async throws -> GitBaseline {
        var attempts = 0
        while true {
            let preview = try await git.preview(workspace, drafts.keys.sorted())
            if let problem = preview.problems.first { throw GitSnapshot.Failure.refused(problem) }
            let record = store[project, host.id]
            guard record.approved else {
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
            do {
                return try await git.capture(preview, preview.untracked.filter { !held.contains($0) },
                                             drafts.filter { sendable.contains($0.key) })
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
        let task: String? = if case .task(let label) = purpose { label } else { nil }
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
                // A terminal opens in the synced folder as it is, once there is one.
                if purpose == .terminal, target == .syncedFolder, store[project, host.id].synced != nil { throw Paused(reason: reason) }
                try update(project, host.id) { $0.pending = reason }
                do { _ = try await ask(.secrets(error.findings), host: host.name, task: task) } catch { throw Paused(reason: reason) }
                try update(project, host.id) {
                    $0.approve(error.findings)
                    $0.pending = nil
                }
            }
        }
    }

    /// Bring the synced folder to a sent baseline, asking before any host change is discarded.
    private func update(_ baseline: GitBaseline, _ root: URL, _ project: Identity<Workspace>, _ host: ExecutionHostProfile, _ purpose: Purpose,
                        over connection: HostConnection) async throws -> SyncedFolder {
        activity[host.id] = "Updating the synced folder…"
        var folder = try await connection.syncFolder(host: host.id, to: baseline)
        while let changes = folder.blocked {
            let reason = "Sync is paused. \(changes.summary)"
            // A shell there may be how they mean to look at those changes.
            if purpose == .terminal { throw Paused(reason: reason) }
            try update(project, host.id) { $0.pending = reason }
            let task: String? = if case .task(let label) = purpose { label } else { nil }
            do { _ = try await ask(.hostChanges(changes, path: folder.path), host: host.name, task: task) } catch { throw Paused(reason: reason) }
            activity[host.id] = "Replacing the host’s copy…"
            folder = try await connection.syncFolder(host: host.id, to: baseline, replacing: changes.revision)
        }
        let previous = store[project, host.id].baseline
        try update(project, host.id) {
            $0.baseline = baseline
            $0.synced = Date()
            $0.pending = nil
        }
        if let previous, previous.snapshot != baseline.snapshot { await git.release(previous, root) }
        return folder
    }

    // MARK: Host menu

    /// Sync Now: bring the synced folder up to date for shells already open in it. Returns what
    /// went wrong, if anything did.
    public func syncNow(_ workspace: URL, on host: ExecutionHostProfile) async -> String? {
        do {
            try await ready(.syncedFolder, for: workspace, on: host, purpose: .manual).connection.close()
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
