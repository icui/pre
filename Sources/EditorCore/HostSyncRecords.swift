import Foundation

/// One version of a file that looks like a secret, by path and content.
public struct SecretVersion: Codable, Hashable, Sendable {
    public let path: String
    public let blob: String

    public init(path: String, blob: String) {
        self.path = path
        self.blob = blob
    }
}

/// A likely secret a transfer would send, and where it is.
public struct SecretFinding: Equatable, Identifiable, Sendable {
    public let version: SecretVersion
    /// It's in the files as they are now, staged or on disk.
    public internal(set) var isCurrent: Bool
    /// Commits that hold it, newest first.
    public internal(set) var commits: [String]

    public var id: SecretVersion { version }
}

/// Collects findings by version while walking history.
public struct SecretFindings {
    private let baseline: GitBaseline
    public private(set) var list: [SecretFinding] = []
    private var places: [SecretVersion: Int] = [:]

    public init(_ baseline: GitBaseline) { self.baseline = baseline }

    public mutating func add(_ path: String, blob: String, commit: String) {
        let version = SecretVersion(path: path, blob: blob)
        let isCurrent = commit == baseline.snapshot.value || commit == baseline.index.value
        if places[version] == nil {
            places[version] = list.count
            list.append(SecretFinding(version: version, isCurrent: false, commits: []))
        }
        let place = places[version]!
        if isCurrent { list[place].isCurrent = true } else { list[place].commits.append(commit) }
    }
}

/// What someone agreed to send from one workspace to one host, and how its synced folder stood.
public struct HostSyncRecord: Codable, Equatable, Sendable {
    /// Syncing was approved. Until then nothing is sent.
    public var approved = false
    /// Files chosen while untracked, which may be sent as they change.
    public var allowed: Set<String> = []
    /// Untracked files someone chose not to send. They aren't asked about again.
    public var skipped: Set<String> = []
    /// Versions of likely secrets that may be sent, or were.
    public var versions: Set<SecretVersion> = []

    /// Untracked files not sent, as of the last look.
    public var held: [String] = []
    /// The version the synced folder last got from here.
    public var baseline: GitBaseline?
    /// Unsaved files to preserve from the baseline on background refreshes.
    public var uploadedDrafts: Set<String>?
    public var synced: Date?
    /// Why the folder isn't up to date, after a sync that stopped.
    public var pending: String?
    /// What the host had of its own at the last sync.
    public var changes: HostChanges?
    /// Host versions already brought back here, by path (`HostFile.version`). The next sync may
    /// write over exactly those.
    public var settled: [String: String] = [:]

    public init() {}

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

    /// The findings nobody agreed to. Allowing a file covers what it holds now, not old commits.
    public func unapproved(_ findings: [SecretFinding]) -> [SecretFinding] {
        findings.filter { !versions.contains($0.version) && !($0.commits.isEmpty && allowed.contains($0.version.path)) }
    }

    /// `files` were retrieved from the synced folder, so they're this workspace's now and go back
    /// with the next sync. A likely secret still needs its own approval.
    public mutating func noteRetrieved(_ files: [String: String]) {
        settled.merge(files) { $1 }
        let ordinary = files.keys.filter { !GitTransfer.looksSecret($0) }
        allowed.formUnion(ordinary)
        skipped.subtract(ordinary)
    }

    /// Host versions the next sync may write over. A file not sent from here would be deleted there.
    public var replaceable: [String: String] { settled.filter { !held.contains($0.key) } }

    /// Agree to send exactly these versions. A file that changes afterwards is asked about again.
    public mutating func approve(_ findings: [SecretFinding]) {
        versions.formUnion(findings.map(\.version))
    }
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

    public mutating func forget(_ project: Identity<Workspace>, _ host: UUID) { records["\(project.value)/\(host)"] = nil }

    public subscript(project: Identity<Workspace>, host: UUID) -> HostSyncRecord {
        get { records["\(project.value)/\(host)"] ?? HostSyncRecord() }
        set { records["\(project.value)/\(host)"] = newValue }
    }
}

/// The Git each app brings to a host transfer: the Mac's `git`, or the iPad's embedded one.
public struct HostGit: Sendable {
    public let repositoryRoot: @Sendable (_ folder: URL) async throws -> URL
    public let initialize: @Sendable (_ folder: URL) async throws -> Void
    public let preview: @Sendable (_ workspace: URL, _ drafts: [String]) async throws -> GitTransfer.Preview
    public let capture: @Sendable (_ preview: GitTransfer.Preview, _ untracked: [String], _ drafts: [String: Data]) async throws -> GitBaseline
    public let blob: @Sendable (String, CommitID, URL) async throws -> Data
    public let outgoingSecrets: @Sendable (_ baseline: GitBaseline, _ haves: [CommitID], _ root: URL) async throws -> [SecretFinding]
    public let bundle: @Sendable (_ baseline: GitBaseline, _ haves: [CommitID], _ root: URL) async throws -> Data?
    public let release: @Sendable (_ baseline: GitBaseline, _ root: URL) async -> Void

    public init(repositoryRoot: @escaping @Sendable (URL) async throws -> URL,
                initialize: @escaping @Sendable (URL) async throws -> Void,
                preview: @escaping @Sendable (URL, [String]) async throws -> GitTransfer.Preview,
                capture: @escaping @Sendable (GitTransfer.Preview, [String], [String: Data]) async throws -> GitBaseline,
                blob: @escaping @Sendable (String, CommitID, URL) async throws -> Data,
                outgoingSecrets: @escaping @Sendable (GitBaseline, [CommitID], URL) async throws -> [SecretFinding],
                bundle: @escaping @Sendable (GitBaseline, [CommitID], URL) async throws -> Data?,
                release: @escaping @Sendable (GitBaseline, URL) async -> Void) {
        self.repositoryRoot = repositoryRoot
        self.initialize = initialize
        self.preview = preview
        self.capture = capture
        self.blob = blob
        self.outgoingSecrets = outgoingSecrets
        self.bundle = bundle
        self.release = release
    }

    #if os(macOS)
    public static let system = HostGit(
        repositoryRoot: { try await GitTransfer.repositoryRoot($0) },
        initialize: { try await GitTransfer.initialize($0) },
        preview: { try await GitTransfer.preview(workspace: $0, drafts: $1) },
        capture: { try await GitTransfer.capture($0, untracked: $1, drafts: $2) },
        blob: { path, snapshot, root in
            try await GitSnapshot.runner.data(["cat-file", "blob", "\(snapshot.value):\(path)"], in: root.path)
        },
        outgoingSecrets: { try await GitTransfer.outgoingSecrets($0, excluding: $1, root: $2) },
        bundle: { try await GitTransfer.bundle($0, excluding: $1, root: $2) },
        release: { await GitTransfer.release($0, root: $1) })
    #endif
}
