import Foundation

/// Where a run's isolated worktree goes: a detached checkout at
/// `<parent>/<project>-worktrees/.pre/<worktree-id>/`, locked against pruning, never on a branch
/// and never with the project's `.pre/` folder (chats, proposals and settings stay in the
/// main checkout).
public struct IsolatedWorktreeRequest: Sendable {
    public let worktreeID: String
    public let manager: ManagedWorktrees
    /// The checkout whose HEAD, staged state and files are copied.
    public let source: URL
    public let destination: URL
    public let lockReason: String
    /// Always false: `.pre/` is private to the main checkout.
    public let copiesDotPre = false

    /// `source` defaults to the manager's checkout.
    public init(worktreeID: String = RunWorktrees.newID(), manager: ManagedWorktrees, source: URL? = nil) {
        self.worktreeID = worktreeID
        self.manager = manager
        self.source = FileNode.canonical(source ?? URL(filePath: manager.checkout, directoryHint: .isDirectory))
        destination = URL(filePath: manager.containers[0], directoryHint: .isDirectory)
            .appending(path: worktreeID, directoryHint: .isDirectory)
        lockReason = "Pre run worktree \(worktreeID)"
    }
}

/// The Mac's side of managed worktrees: preparing one from the workspace, and asking whether a
/// run may join. Records, ownership, removal and promotion are `ManagedWorktrees`, shared with
/// Pre Server. Every step leaves the main checkout's index, HEAD, branches and files alone.
public enum RunWorktrees {
    public static func newID() -> String {
        String(UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(8))
    }

    /// The managed worktrees of `project`, whose main checkout is `mainCheckout`. `parents` are
    /// folders chosen for managed copies, current first; without one they go beside the checkout.
    public static func manager(project: UUID, mainCheckout: URL, parents: [URL] = []) -> ManagedWorktrees {
        let main = FileNode.canonical(mainCheckout)
        let sibling = main.deletingLastPathComponent()
        var containers: [String] = []
        for parent in parents + [sibling] {
            let path = ManagedWorktrees.container(in: FileNode.canonical(parent).path, projectName: main.lastPathComponent)
            if !containers.contains(path) { containers.append(path) }
        }
        return ManagedWorktrees(project: project, checkout: main.path, containers: containers, git: GitSnapshot.runner)
    }

    /// Capture the approved inputs as a baseline (kept by a private ref), then rebuild it in a
    /// detached, locked worktree at the request's destination: the same HEAD, staged state and
    /// files. `drafts` maps repository-relative paths to unsaved bytes the person approved.
    /// Nothing in the source checkout changes.
    public static func prepare(_ request: IsolatedWorktreeRequest, label: String, drafts allDrafts: [String: Data] = [:]) async throws -> RunWorktree {
        let root = request.source
        let git = GitSnapshot.runner
        // Unsaved edits to ignored files stay out, as the files themselves do.
        let sendable = Set(await GitSnapshot.sendableDrafts(Array(allDrafts.keys), root: root))
        let drafts = allDrafts.filter { sendable.contains($0.key) }
        let head = try await GitSnapshot.head(root)
        let inputs = try await GitSnapshot.inputs(root: root, drafts: drafts.keys.sorted())
        let index = try await GitBaselines.indexTree(at: root.path, head: head, git: git)
        let working = try await GitBaselines.workingTree(at: root.path, head: head, untracked: .all, drafts: drafts, git: git)
        let baseline = try await GitBaselines.commit(index: index, working: working, head: head,
                                                     branch: await GitSnapshot.branch(root), in: root.path, git: git)
        let ref = ManagedWorktrees.baselineRef(request.worktreeID)
        _ = try await GitSnapshot.git(["update-ref", ref, baseline.snapshot.value], in: root)
        do {
            try FileManager.default.createDirectory(at: request.destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try await GitBaselines.checkOut(baseline.snapshot, from: root.path, at: request.destination.path,
                                            unbornBranch: ManagedWorktrees.standInBranch(request.worktreeID), lockReason: request.lockReason, git: git)
            let record = RunWorktree(id: request.worktreeID, project: request.manager.project, path: request.destination.path,
                                     baseline: baseline, inputs: inputs, created: ManagedWorktrees.now(), label: label)
            try request.manager.add(record)
            return record
        } catch {
            _ = try? await GitSnapshot.git(["update-ref", "-d", ref], in: root)
            throw error
        }
    }

    /// Workspace files (including `drafts`) that changed since the worktree's baseline. A joined
    /// run doesn't see them: joining never refreshes the worktree.
    public static func changedInputs(since record: RunWorktree, mainCheckout: URL, drafts: [String: Data] = [:]) async throws -> [String] {
        let git = GitSnapshot.runner
        let sendable = Set(await GitSnapshot.sendableDrafts(Array(drafts.keys), root: mainCheckout))
        let tree = try await GitBaselines.workingTree(at: mainCheckout.path, head: try await GitSnapshot.head(mainCheckout),
                                                      untracked: .all, drafts: drafts.filter { sendable.contains($0.key) }, git: git)
        return try await GitBaselines.changedPaths(from: record.baseline.snapshot.value, to: tree, in: mainCheckout.path, git: git)
    }

    /// Why `label` can't run in `record` now, or nil when it may join.
    @MainActor
    public static func joinProblem(_ record: RunWorktree, label: String, leases: RunWorktreeLeases = .shared) -> String? {
        guard record.exists else { return "Worktree \(record.id) no longer exists." }
        if leases.users(of: record.folder).contains(where: { $0.label == label }) {
            return "“\(label)” is already running in worktree \(record.id). Two copies would write the same files."
        }
        return nil
    }
}

/// Runs of this app using each worktree. A lease is taken before a run starts and released when
/// it ends; Pre never removes, moves or refreshes a leased worktree.
@MainActor
public final class RunWorktreeLeases: ObservableObject {
    public struct User: Equatable, Sendable {
        public let runID: ProcessRunID
        public let label: String
    }

    private struct Held {
        let lease: WorktreeLease
        let manager: ManagedWorktrees
        let worktree: String
        let path: String
    }

    public static let shared = RunWorktreeLeases()
    @Published public private(set) var users: [String: [User]] = [:]
    private var held: [ProcessRunID: Held] = [:]

    public init() {}

    /// Throws when the worktree is gone or being removed; the run must not start then.
    public func acquire(_ record: RunWorktree, manager: ManagedWorktrees, runID: ProcessRunID, label: String) throws {
        held[runID] = Held(lease: try manager.begin(runID, label: label, in: record.id), manager: manager, worktree: record.id, path: key(record.folder))
        users[key(record.folder), default: []].append(User(runID: runID, label: label))
    }

    private var captures: [ProcessRunID: (path: String, task: Task<Void, Never>)] = [:]

    public var hasPendingCaptures: Bool { !captures.isEmpty }

    public func waitForCaptures() async {
        while let pending = captures.values.first { await pending.task.value }
    }

    public func pendingCaptures(in folder: URL) -> [Task<Void, Never>] {
        let path = key(folder)
        return captures.values.filter { $0.path == path }.map(\.task)
    }

    public func release(_ runID: ProcessRunID, capture: Bool = false, after shutdown: Task<Void, Never>? = nil) {
        if let ended = held.removeValue(forKey: runID) {
            if capture {
                let task = Task {
                    await shutdown?.value
                    try? await ended.manager.saveResult(runID, in: ended.worktree)
                    ended.manager.end(runID, in: ended.worktree)
                    withExtendedLifetime(ended.lease) {}
                    captures[runID] = nil
                }
                captures[runID] = (ended.path, task)
            } else {
                ended.manager.end(runID, in: ended.worktree)
            }
        }
        for (path, list) in users where list.contains(where: { $0.runID == runID }) {
            let rest = list.filter { $0.runID != runID }
            users[path] = rest.isEmpty ? nil : rest
        }
    }

    public func users(of folder: URL) -> [User] { users[key(folder)] ?? [] }

    private func key(_ folder: URL) -> String { FileNode.canonical(folder).path }
}

/// This device's choice for one workspace: where its runs go unless a run overrides it.
public struct RunDestinationPreference: Codable, Equatable, Sendable {
    public var host: TaskHost

    public init(host: TaskHost = .thisMac) { self.host = host }

    /// Where `task` (or a terminal, without one) goes. `hostFolder` is the host's own folder, when chosen.
    public func destination(for task: TaskDefinition? = nil, hostFolder: RemoteWorkspaceFolder?) -> RunDestination {
        if task?.runsInNewWorktree == true { return RunDestination(host: host, folder: .newWorktree) }
        return RunDestination(host: host, folder: hostFolder.map { .hostFolder(path: $0.path) } ?? .current)
    }
}

/// Where one run goes.
public struct RunDestination: Equatable, Sendable {
    public enum Folder: Equatable, Sendable {
        /// The workspace's own folder, or its synced folder on a host.
        case current
        case newWorktree
        /// Explicitly share an existing local worktree, as it is.
        case join(RunWorktree)
        /// Explicitly build inside an existing remote worktree on the host, as it is (never cleaned or reset).
        case joinRemote(id: String, path: String, label: String)
        /// The host's own folder this workspace was cloned from, as it is. Nothing is synced to it.
        case hostFolder(path: String)
    }

    public var host: TaskHost
    public var folder: Folder

    public init(host: TaskHost, folder: Folder) {
        self.host = host
        self.folder = folder
    }

    public enum Check: Equatable, Sendable {
        case ready(String)
        case unavailable(String)

        public var problem: String? {
            if case .unavailable(let reason) = self { reason } else { nil }
        }
    }

    /// Whether this destination can run now, and a description of it. An unavailable
    /// destination is never replaced by another: the run doesn't start.
    /// `hostProblem` is why the host can't take the run (disconnected, unsupported), if so.
    public func check(workspaceName: String, isGitRepository: Bool, hostProblem: String?) -> Check {
        if case .remote = host, let hostProblem { return .unavailable(hostProblem) }
        switch folder {
        case .current:
            return .ready("\(host.displayName) · \(host == .thisMac ? workspaceName : "Synced folder")")
        case .newWorktree:
            guard isGitRepository else {
                return .unavailable("\(workspaceName) isn’t a Git repository, so it can’t run in a worktree.")
            }
            return .ready("\(host.displayName) · New worktree from \(workspaceName)")
        case .join(let record):
            guard isGitRepository, record.exists else { return .unavailable("Worktree \(record.id) no longer exists.") }
            return .ready("\(host.displayName) · Worktree \(record.id)")
        case .joinRemote(let id, _, _):
            guard case .remote = host else { return .unavailable("Remote worktree \(id.prefix(8)) requires a remote host.") }
            return .ready("\(host.displayName) · Worktree \(id.prefix(8))")
        case .hostFolder(let path):
            guard case .remote = host else { return .unavailable("A host folder requires a remote host.") }
            return .ready("\(host.displayName) · Host folder \(path)")
        }
    }
}

/// The host folder a local workspace was cloned from, stored per device.
public struct RemoteWorkspaceFolder: Codable, Hashable, Sendable {
    public let hostID: UUID
    public let path: String
    /// Tasks and terminals on that host use this folder instead of the synced one.
    public var isChosen: Bool

    public init(hostID: UUID, path: String, isChosen: Bool = false) {
        self.hostID = hostID
        self.path = path
        self.isChosen = isChosen
    }
}

/// Each workspace's run destination on this device, in Application Support (never in `.pre/`,
/// which other devices may share).
public struct RunDestinationStore: Codable, Equatable, Sendable {
    public private(set) var workspaces: [String: RunDestinationPreference] = [:]
    /// Parent folders chosen for a project's managed worktrees, by main checkout, current first.
    /// Earlier ones stay listed so copies already there are still found.
    public private(set) var worktreeParents: [String: [String]] = [:]
    /// Host checkout folder a project was cloned from, by project key: the canonical folder path on
    /// the Mac, the project's ID on the iPad (its container path can change when the app updates).
    public private(set) var remoteFolders: [String: RemoteWorkspaceFolder] = [:]

    public init() {}

    public static func defaultURL() -> URL {
        AppSupport.folder().appending(path: "RunDestinations.json", directoryHint: .notDirectory)
    }

    public static func load(from url: URL = defaultURL()) -> RunDestinationStore {
        guard let data = try? Data(contentsOf: url),
              let store = try? JSONDecoder().decode(RunDestinationStore.self, from: data) else { return RunDestinationStore() }
        return store
    }

    public func save(to url: URL = defaultURL()) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: url, options: .atomic)
    }

    public func preference(for workspace: URL) -> RunDestinationPreference {
        workspaces[FileNode.canonical(workspace).path] ?? RunDestinationPreference()
    }

    public mutating func set(_ preference: RunDestinationPreference, for workspace: URL) {
        workspaces[FileNode.canonical(workspace).path] = preference == RunDestinationPreference() ? nil : preference
    }

    public func worktreeParents(for mainCheckout: URL) -> [URL] {
        (worktreeParents[FileNode.canonical(mainCheckout).path] ?? []).map { URL(filePath: $0, directoryHint: .isDirectory) }
    }

    /// Put new managed worktrees in `parent`, or beside the main checkout again when nil.
    public mutating func setWorktreeParent(_ parent: URL?, for mainCheckout: URL) {
        let main = FileNode.canonical(mainCheckout)
        let chosen = FileNode.canonical(parent ?? main.deletingLastPathComponent()).path
        worktreeParents[main.path] = [chosen] + (worktreeParents[main.path] ?? []).filter { $0 != chosen }
    }

    public func remoteFolder(for project: String) -> RemoteWorkspaceFolder? {
        remoteFolders[project]
    }

    /// The host's own folder `project` works in while it runs on `host`, or nil for the synced folder.
    public func chosenHostFolder(for project: String, on host: UUID) -> RemoteWorkspaceFolder? {
        remoteFolders[project].flatMap { $0.isChosen && $0.hostID == host ? $0 : nil }
    }

    /// A new worktree at `folder` starts on its main checkout's host, in a synced folder of its own.
    /// The host's own folder belongs to the main checkout only.
    public mutating func startWorktree(at folder: URL, from mainCheckout: URL) {
        set(preference(for: mainCheckout), for: folder)
        remoteFolders[FileNode.canonical(folder).path] = nil
    }

    public mutating func setRemoteFolder(_ folder: RemoteWorkspaceFolder?, for project: String) {
        remoteFolders[project] = folder
    }
}
