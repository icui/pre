import Foundation

/// Where a run's isolated worktree goes: a detached checkout at
/// `<parent>/<project>-worktrees/.pre/<worktree-id>/`, locked against pruning, never on a branch
/// and never with the project's `.pre/` folder (chats, proposals and settings stay in the
/// main checkout).
public struct IsolatedWorktreeRequest: Equatable, Sendable {
    public let worktreeID: String
    public let mainCheckout: URL
    public let destination: URL
    public let lockReason: String
    /// Always false: `.pre/` is private to the main checkout.
    public let copiesDotPre = false

    public init(worktreeID: String = RunWorktrees.newID(), mainCheckout: URL) {
        let main = FileNode.canonical(mainCheckout)
        self.worktreeID = worktreeID
        self.mainCheckout = main
        destination = RunWorktrees.container(for: main).appending(path: worktreeID, directoryHint: .isDirectory)
        lockReason = "Pre run worktree \(worktreeID)"
    }
}

/// A prepared run worktree and the approved baseline it was built from. Kept as
/// `<project>-worktrees/.pre/<id>.json` beside the checkout, so it survives relaunch.
public struct RunWorktree: Codable, Equatable, Hashable, Sendable, Identifiable {
    public let id: String
    public let path: String
    /// HEAD, the staged state and the working files (with the approved untracked and unsaved
    /// inputs) when the worktree was made.
    public let baseline: GitBaseline
    public let inputs: GitSnapshot.Inputs
    public let created: Date
    /// The task that first ran in it.
    public let label: String
    /// A run left edits here that nobody has reviewed yet. Pre never removes or refreshes it.
    public var awaitingReview: Bool

    public var folder: URL { URL(filePath: path, directoryHint: .isDirectory) }
    public var exists: Bool { FileManager.default.fileExists(atPath: path) }
}

/// Preparing, listing, checking and discarding run worktrees. Every step leaves the main
/// checkout's index, HEAD, branches and files alone.
public enum RunWorktrees {
    public static func newID() -> String {
        String(UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(8))
    }

    /// `<parent>/<project>-worktrees/.pre`.
    public static func container(for mainCheckout: URL) -> URL {
        GitWorktree.defaultWorktreesDirectory(for: mainCheckout).appending(path: PreFolder.name, directoryHint: .isDirectory)
    }

    public static func baselineRef(_ id: String) -> String { "refs/pre/worktrees/\(id)" }

    /// `<container>/<id>.json` beside the worktree folder `<container>/<id>/`.
    private static func manifestURL(for folder: URL) -> URL {
        let folder = FileNode.canonical(folder)
        return folder.deletingLastPathComponent().appending(path: folder.lastPathComponent + ".json", directoryHint: .notDirectory)
    }

    private static func decode(_ file: URL) -> RunWorktree? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? Data(contentsOf: file)).flatMap { try? decoder.decode(RunWorktree.self, from: $0) }
    }

    /// Run worktrees of this checkout whose folder still exists, newest first.
    public static func list(mainCheckout: URL) -> [RunWorktree] {
        let folder = container(for: FileNode.canonical(mainCheckout))
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.compactMap(decode)
            .filter(\.exists)
            .sorted { $0.created > $1.created }
    }

    /// Capture the approved inputs as a baseline (kept by a private ref), then rebuild it in a
    /// detached, locked worktree at the request's destination: the same HEAD, staged state and
    /// files. `drafts` maps repository-relative paths to unsaved bytes the person approved.
    /// Nothing in the main checkout changes.
    public static func prepare(_ request: IsolatedWorktreeRequest, label: String, drafts allDrafts: [String: Data] = [:]) async throws -> RunWorktree {
        let root = request.mainCheckout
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
        let ref = baselineRef(request.worktreeID)
        _ = try await GitSnapshot.git(["update-ref", ref, baseline.snapshot.value], in: root)
        do {
            try FileManager.default.createDirectory(at: request.destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try await GitBaselines.checkOut(baseline.snapshot, from: root.path, at: request.destination.path,
                                            unbornBranch: "pre/\(request.worktreeID)", lockReason: request.lockReason, git: git)
            let record = RunWorktree(id: request.worktreeID, path: request.destination.path, baseline: baseline,
                                     inputs: inputs, created: Date(timeIntervalSince1970: Date.now.timeIntervalSince1970.rounded(.down)), label: label, awaitingReview: false)
            try save(record)
            return record
        } catch {
            _ = try? await GitSnapshot.git(["update-ref", "-d", ref], in: root)
            throw error
        }
    }

    public static func save(_ record: RunWorktree) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(record).write(to: manifestURL(for: record.folder), options: .atomic)
    }

    /// Files the worktree's runs changed relative to the baseline (tracked and untracked, not ignored).
    public static func edits(in record: RunWorktree) async throws -> [String] {
        let git = GitSnapshot.runner
        let tree = try await GitBaselines.workingTree(at: record.path, head: try await GitSnapshot.head(record.folder), untracked: .all, git: git)
        return try await GitBaselines.changedPaths(from: record.baseline.snapshot.value, to: tree, in: record.path, git: git)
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

    /// Unlock and remove the worktree with its files, its baseline ref and its record. Refused
    /// while a run uses it. `mainCheckout` is any checkout of the repository.
    @MainActor
    public static func discard(_ record: RunWorktree, mainCheckout: URL, leases: RunWorktreeLeases = .shared) async throws {
        let users = leases.users(of: record.folder)
        guard users.isEmpty else {
            throw GitSnapshot.Failure.refused("Worktree \(record.id) is in use by \(users.map { "“\($0.label)”" }.joined(separator: ", ")).")
        }
        let root = FileNode.canonical(mainCheckout)
        if record.exists {
            _ = try? await GitSnapshot.git(["worktree", "unlock", record.path], in: root)
            _ = try await GitSnapshot.git(["worktree", "remove", "--force", record.path], in: root)
        }
        _ = try? await GitSnapshot.git(["update-ref", "-d", baselineRef(record.id)], in: root)
        try? FileManager.default.removeItem(at: manifestURL(for: record.folder))
        // Remove `.pre` and then `<project>-worktrees` once nothing else is in them. `rmdir`
        // refuses a folder that isn't empty.
        var folder = record.folder.deletingLastPathComponent()
        for _ in 0..<2 {
            try? FileManager.default.removeItem(at: folder.appending(path: ".DS_Store"))
            guard rmdir(folder.path) == 0 else { break }
            folder = folder.deletingLastPathComponent()
        }
    }

    /// The run worktree at `folder`, read fresh from its record, or nil when `folder` isn't one.
    public static func record(at folder: URL) -> RunWorktree? {
        guard let record = decode(manifestURL(for: folder)),
              FileNode.canonical(record.folder).path == FileNode.canonical(folder).path, record.exists else { return nil }
        return record
    }
}

/// Runs currently using each worktree, app-wide. A lease is taken before a run starts and
/// released when it ends; Pre never removes or refreshes a leased worktree.
@MainActor
public final class RunWorktreeLeases: ObservableObject {
    public struct User: Equatable, Sendable {
        public let runID: ProcessRunID
        public let label: String
    }

    public static let shared = RunWorktreeLeases()
    @Published public private(set) var users: [String: [User]] = [:]

    public init() {}

    public func acquire(_ folder: URL, runID: ProcessRunID, label: String) {
        users[key(folder), default: []].append(User(runID: runID, label: label))
    }

    public func release(_ runID: ProcessRunID) {
        for (path, list) in users where list.contains(where: { $0.runID == runID }) {
            let rest = list.filter { $0.runID != runID }
            users[path] = rest.isEmpty ? nil : rest
        }
    }

    public func users(of folder: URL) -> [User] { users[key(folder)] ?? [] }

    private func key(_ folder: URL) -> String { FileNode.canonical(folder).path }
}

/// How a run is isolated from the person's files.
public enum RunIsolation: String, Codable, Sendable, CaseIterable {
    /// Directly in the workspace folder. Works without Git.
    case currentWorkspace
    /// In a fresh detached worktree from the approved working version. Needs Git.
    case worktree

    public var title: String {
        switch self {
        case .currentWorkspace: "Current Workspace"
        case .worktree: "Worktree"
        }
    }
}

/// This device's choice for one workspace: where its runs go unless a run overrides it.
public struct RunDestinationPreference: Codable, Equatable, Sendable {
    public var host: TaskHost
    public var isolation: RunIsolation

    public init(host: TaskHost = .thisMac, isolation: RunIsolation = .currentWorkspace) {
        self.host = host
        self.isolation = isolation
    }

    public var destination: RunDestination {
        RunDestination(host: host, folder: isolation == .worktree ? .newWorktree : .current)
    }
}

/// Where one run goes.
public struct RunDestination: Equatable, Sendable {
    public enum Folder: Equatable, Sendable {
        case current
        case newWorktree
        /// Explicitly share an existing worktree, as it is.
        case join(RunWorktree)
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
        if case .remote = host {
            if folder == .current { return .unavailable("Runs on \(host.displayName) always use a worktree.") }
            if let hostProblem { return .unavailable(hostProblem) }
        }
        switch folder {
        case .current:
            return .ready("\(host.displayName) · \(workspaceName)")
        case .newWorktree:
            guard isGitRepository else {
                return .unavailable("\(workspaceName) isn’t a Git repository, so it can’t run in a worktree. Choose Current Workspace.")
            }
            return .ready("\(host.displayName) · New worktree from \(workspaceName)")
        case .join(let record):
            guard isGitRepository, record.exists else { return .unavailable("Worktree \(record.id) no longer exists.") }
            return .ready("\(host.displayName) · Worktree \(record.id)")
        }
    }
}

/// Each workspace's run destination on this device, in Application Support (never in `.pre/`,
/// which other devices may share).
public struct RunDestinationStore: Codable, Equatable, Sendable {
    public private(set) var workspaces: [String: RunDestinationPreference] = [:]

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
}
