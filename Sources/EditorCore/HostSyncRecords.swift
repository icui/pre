import Foundation
import PreExecution

/// What someone agreed to send from one workspace to one host, and how its synced folder stood.
public struct HostSyncRecord: Codable, Equatable, Sendable {
    /// Where the person agreed to keep the synced folder on the host, as typed. Until then nothing is sent.
    public var folder: String?
    public var approved: Bool { folder != nil }
    /// Where the person agreed to put this project when they only agreed to send its commits, for
    /// worktrees. It doesn't allow sending any file as it is here.
    public var commitsFolder: String?
    public var sendsCommits: Bool { approved || commitsFolder != nil }
    /// The worktrees and idle folders on the host, as last listed.
    public var worktrees: [ManagedWorktreeStatus]?
    /// How each worktree's commits stand here, by its ID.
    public var branches: [String: ReturnedBranch]?
    /// Files chosen while untracked, which may be sent as they change.
    public var allowed: Set<String> = []
    /// Untracked files someone chose not to send. They aren't asked about again.
    public var skipped: Set<String> = []
    /// Untracked files not sent, as of the last look.
    public var held: [String] = []
    /// The version the synced folder last got from here.
    public var baseline: GitBaseline?
    /// Unsaved files to preserve from the baseline on background refreshes.
    public var uploadedDrafts: Set<String>?
    public var synced: Date?
    /// Saves stay here until the person turns Pause Syncing off.
    public var pausesSaves: Bool?
    /// Sync paused at the last attempt until host changes are settled.
    public var isPaused: Bool?
    /// Why the folder isn't up to date, after a sync that stopped.
    public var pending: String?
    /// What the host had of its own at the last sync.
    public var changes: HostChanges?
    /// Host versions already brought back here, by path (`HostFile.version`). The next sync may
    /// write over exactly those.
    public var settled: [String: String] = [:]
    /// A commit asked for in the synced folder, until this device has it or it's undone. While the host has
    /// it, it writes nothing there.
    public var hostCommit: HostCommit?

    public struct HostCommit: Codable, Equatable, Sendable {
        /// Undoing the commit brings it back.
        public let message: String
        /// nil until the host said so. It may not have been made.
        public var made: SyncedCommit?
        /// Where the branch here moved to: `made`, or that commit signed here.
        public var returned: CommitID?
        /// Why this device doesn't have it yet.
        public var problem: String?

        public init(message: String, made: SyncedCommit? = nil) {
            self.message = message
            self.made = made
        }
    }

    public init() {}

    /// Whether the host's `path` may not be the same as here. An agent's edit counts until a later
    /// sync has compared the file, which finds it the same once it was retrieved.
    public func mayDiffer(_ path: String, editedAt: Date?) -> Bool {
        if let changes, changes.files.contains(where: { $0.path == path }) { return true }
        guard let editedAt else { return false }
        guard let synced, synced > editedAt else { return true }
        // Only the first files are listed.
        return changes.map { $0.count > $0.files.count } ?? false
    }

    /// Whether `path` may still have unretrieved edits on the host from a turn that ended at `editedAt`.
    public func hasUnretrievedChange(_ path: String, editedAt: Date?) -> Bool {
        // Retrieving the current version removes it from the list. One still listed is newer than what
        // was retrieved: that was an earlier saved result, or a blocked sync has found more since.
        if let changes, changes.files.contains(where: { $0.path == path }) { return true }
        if settled[path] != nil { return false }
        guard let synced else { return true }
        if let editedAt, synced <= editedAt { return true }
        // Only the first files are listed.
        return changes.map { $0.count > $0.files.count } ?? false
    }

    /// What stays true once the synced folder is gone: its worktrees don't go with it.
    public var withoutSyncedFolder: HostSyncRecord {
        var record = HostSyncRecord()
        guard worktrees?.isEmpty == false else { return record }
        record.worktrees = worktrees?.filter { !$0.isSyncedFolder }
        record.commitsFolder = commitsFolder ?? folder
        record.branches = branches
        return record
    }

    public enum Choice: Sendable { case allowed, skipped, undecided }

    public func choice(for path: String) -> Choice {
        allowed.contains(path) ? .allowed : skipped.contains(path) ? .skipped : .undecided
    }

    /// Send `chosen` from now on and not the rest of `offered`.
    public mutating func choose(_ chosen: Set<String>, of offered: [String]) {
        allowed.formUnion(chosen)
        allowed.subtract(Set(offered).subtracting(chosen))
        skipped.subtract(chosen)
        skipped.formUnion(Set(offered).subtracting(chosen))
    }

    /// `files` were retrieved from the synced folder, so they're this workspace's now and go back
    /// with the next sync. Keep likely secrets in the untracked picker until allowed or staged.
    /// Pass `isCurrent: false` when retrieving an earlier saved run result so newer cached host
    /// versions aren't retired.
    public mutating func noteRetrieved(_ files: [String: String], copiedAnyway: Set<String>, isCurrent: Bool = true) {
        settled.merge(files) { $1 }
        // The next sync may be paused. Retire cached entries whose live version was just retrieved,
        // or only exact version matches for saved run results.
        if var remaining = changes {
            let matches: (HostFile) -> Bool = {
                isCurrent ? files[$0.path] != nil : files[$0.path] == $0.version
            }
            let retrieved = remaining.files.filter(matches)
            remaining.files.removeAll(where: matches)
            remaining.count -= retrieved.count
            remaining.conflicts -= retrieved.count(where: \.isConflict)
            // Copy Anyway files were omitted from the host's text preview count.
            let counted = retrieved.count { !copiedAnyway.contains($0.path) }
            remaining.retrievableCount = max(0, remaining.retrievableCount - counted)
            changes = remaining.count == 0 && !remaining.needsWholeReplacement ? nil : remaining
        }
        let ordinary = files.keys.filter { !GitTransfer.looksSecret($0) }
        allowed.formUnion(ordinary)
        skipped.subtract(ordinary)
    }

    /// Host versions the next sync may write over. A file not sent from here would be deleted there.
    public var replaceable: [String: String] { settled.filter { !held.contains($0.key) } }
}

/// This device's `HostSyncRecord`s by project identity and host, in Application Support: consent
/// belongs to the person here, not to a repository others share.
public struct HostSyncStore: Codable, Equatable, Sendable {
    private var records: [String: HostSyncRecord] = [:]

    public init() {}

    public static func url(in folder: URL) -> URL { folder.appending(path: "HostSync.json", directoryHint: .notDirectory) }

    /// An unreadable file means nothing was approved.
    public static func load(from url: URL) -> HostSyncStore {
        (try? JSONDecoder().decode(HostSyncStore.self, from: Data(contentsOf: url))) ?? HostSyncStore()
    }

    public func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: url, options: .atomic)
    }

    /// Hosts that have a synced folder for this project.
    public func syncedHosts(of project: Identity<Workspace>) -> [UUID] {
        records.compactMap { key, record in
            guard record.synced != nil, key.hasPrefix("\(project.value)/") else { return nil }
            return UUID(uuidString: String(key.dropFirst("\(project.value)/".count)))
        }
    }

    public subscript(project: Identity<Workspace>, host: UUID) -> HostSyncRecord {
        get { records["\(project.value)/\(host)"] ?? HostSyncRecord() }
        set { records["\(project.value)/\(host)"] = newValue == HostSyncRecord() ? nil : newValue }
    }
}

/// The Git each app brings to a host transfer: the Mac's `git`, or the iPad's embedded one.
public struct HostGit: Sendable {
    public let repositoryRoot: @Sendable (_ folder: URL) async throws -> URL
    public let initialize: @Sendable (_ folder: URL) async throws -> Void
    public let preview: @Sendable (_ workspace: URL, _ drafts: [String]) async throws -> GitTransfer.Preview
    public let summary: @Sendable (_ preview: GitTransfer.Preview) async throws -> GitTransfer.Summary
    public let capture: @Sendable (_ preview: GitTransfer.Preview, _ untracked: [String], _ drafts: [String: Data]) async throws -> GitBaseline
    public let blob: @Sendable (String, CommitID, URL) async throws -> Data
    /// The contents of blobs this repository has, by hash.
    public let blobs: @Sendable (_ hashes: Set<String>, _ root: URL) async throws -> [String: Data]
    /// The files among `paths` that aren't tracked because an ignore rule covers them. They're never sent.
    public let ignored: @Sendable (_ paths: Set<String>, _ root: URL) async throws -> Set<String>
    public let bundle: @Sendable (_ baseline: GitBaseline, _ haves: [CommitID], _ root: URL) async throws -> Data?
    public let release: @Sendable (_ baseline: GitBaseline, _ root: URL) async -> Void
    /// The commit a worktree would start from. Throws why there can't be one.
    public let commitPreview: @Sendable (_ workspace: URL) async throws -> GitTransfer.CommitPreview
    /// A bundle of one commit with its history and nothing else.
    public let commitBundle: @Sendable (_ commit: CommitID, _ haves: [CommitID], _ root: URL) async throws -> Data?
    public let identity: @Sendable (_ root: URL) async throws -> GitIdentity
    public let branches: WorktreeBranchGit
    public let syncedCommits: SyncedCommitGit

    public init(repositoryRoot: @escaping @Sendable (URL) async throws -> URL,
                initialize: @escaping @Sendable (URL) async throws -> Void,
                preview: @escaping @Sendable (URL, [String]) async throws -> GitTransfer.Preview,
                summary: @escaping @Sendable (GitTransfer.Preview) async throws -> GitTransfer.Summary,
                capture: @escaping @Sendable (GitTransfer.Preview, [String], [String: Data]) async throws -> GitBaseline,
                blob: @escaping @Sendable (String, CommitID, URL) async throws -> Data,
                blobs: @escaping @Sendable (Set<String>, URL) async throws -> [String: Data],
                ignored: @escaping @Sendable (Set<String>, URL) async throws -> Set<String>,
                bundle: @escaping @Sendable (GitBaseline, [CommitID], URL) async throws -> Data?,
                release: @escaping @Sendable (GitBaseline, URL) async -> Void,
                commitPreview: @escaping @Sendable (URL) async throws -> GitTransfer.CommitPreview,
                commitBundle: @escaping @Sendable (CommitID, [CommitID], URL) async throws -> Data?,
                identity: @escaping @Sendable (URL) async throws -> GitIdentity,
                branches: WorktreeBranchGit,
                syncedCommits: SyncedCommitGit) {
        self.repositoryRoot = repositoryRoot
        self.initialize = initialize
        self.preview = preview
        self.summary = summary
        self.capture = capture
        self.blob = blob
        self.blobs = blobs
        self.ignored = ignored
        self.bundle = bundle
        self.release = release
        self.commitPreview = commitPreview
        self.commitBundle = commitBundle
        self.identity = identity
        self.branches = branches
        self.syncedCommits = syncedCommits
    }

    #if os(macOS)
    public static let system = system { nil }

    /// `environment` is what commits made on this Mac run in, or nil for the app's own.
    public static func system(environment: @escaping @Sendable () async -> [String: String]?) -> HostGit {
        HostGit(
            repositoryRoot: { try await GitTransfer.repositoryRoot($0) },
            initialize: { try await GitTransfer.initialize($0) },
            preview: { try await GitTransfer.preview(workspace: $0, drafts: $1) },
            summary: { try await GitTransfer.summary(of: $0) },
            capture: { try await GitTransfer.capture($0, untracked: $1, drafts: $2) },
            blob: { path, snapshot, root in
                try await GitSnapshot.runner.data(["cat-file", "blob", "\(snapshot.value):\(path)"], in: root.path)
            },
            blobs: { try await GitBaselines.blobs($0, in: $1.path, git: GitSnapshot.runner) },
            ignored: { paths, root in
                guard !paths.isEmpty else { return [] }
                let output = try await GitSnapshot.runner.data(["ls-files", "-z", "--others", "--ignored", "--exclude-standard", "--"] + paths.sorted(), in: root.path)
                return Set(output.split(separator: 0).map { String(decoding: $0, as: UTF8.self) })
            },
            bundle: { try await GitTransfer.bundle($0, excluding: $1, root: $2) },
            release: { await GitTransfer.release($0, root: $1) },
            commitPreview: { try await GitTransfer.commitPreview(workspace: $0) },
            commitBundle: { try await GitTransfer.bundle(commit: $0, excluding: $1, root: $2) },
            identity: { try await GitTransfer.identity(root: $0) },
            branches: .system,
            syncedCommits: .system(environment: environment))
    }
    #endif
}
