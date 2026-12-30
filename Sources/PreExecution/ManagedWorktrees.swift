#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation
import PreCore

/// A managed worktree's record: who it belongs to, the approved baseline it was built from and
/// which runs used it. Stored as `<container>/<id>.json`, apart from the checkout, so it
/// survives restarts.
public struct RunWorktree: Codable, Equatable, Hashable, Sendable, Identifiable {
    public let id: String
    /// The registered project it was made for. A copy of another project is never touched.
    public let project: UUID
    public internal(set) var path: String
    /// Where the record and lock are, without their extensions: `<this>.json` and `<this>.lock`.
    public let state: String
    /// HEAD, the staged state and the working files (with the approved unsaved text) when the worktree was made or last refreshed.
    public var baseline: GitBaseline
    public let created: Date
    /// What it was made for: the task that first ran in it, or the project sent to a host.
    public let label: String
    /// Set for the workspace's synced folder, which follows the client's files.
    public var sync: Sync?
    /// Set for a worktree on a branch of its own, made from one of the client's commits.
    public var branch: WorktreeBranch?
    /// An emptied folder waiting for the next worktree. Nothing runs in it.
    public var isIdle = false
    /// Runs that worked here, oldest first.
    public var uses: [WorktreeUse] = []

    public init(id: String, project: UUID, path: String, state: String, baseline: GitBaseline,
                created: Date, label: String, sync: Sync? = nil, branch: WorktreeBranch? = nil, isIdle: Bool = false) {
        self.id = id
        self.project = project
        self.path = path
        self.state = state
        self.baseline = baseline
        self.created = created
        self.label = label
        self.sync = sync
        self.branch = branch
        self.isIdle = isIdle
    }

    public struct Sync: Codable, Equatable, Hashable, Sendable {
        /// The version being written. If that stopped partway, files holding it are Pre's own work.
        public var pending: GitBaseline?
        /// The commit Pre made here last, until the client has it.
        public var commit: SyncedCommit?

        public init(pending: GitBaseline? = nil) { self.pending = pending }
    }

    public var exists: Bool { WorktreeFiles.isDirectory(path) }
}

public enum ManagedWorktreeError: Error, LocalizedError, Equatable {
    /// Nothing recorded under this ID (it was removed or never existed).
    case unknown(String)
    case inUse(String)
    /// It holds work that only an explicit confirmation may delete.
    case needsConfirmation(String)
    case refused(String)

    public var errorDescription: String? {
        switch self {
        case .unknown: "That worktree no longer exists."
        case .inUse: "Something is still running in this folder. Stop its tasks and replies and close its terminals first."
        case .needsConfirmation(let message), .refused(let message): message
        }
    }
}

/// A lock on one worktree, held as an open file so the system drops it when its holder exits.
/// Runs and shells share it. Removing needs it alone. A shell passes the open file
/// to everything it starts, so the lease lasts until the last of them exits.
public final class WorktreeLease: @unchecked Sendable {
    private let descriptor: Int32

    private init(_ descriptor: Int32) { self.descriptor = descriptor }
    deinit { close(descriptor) }

    /// For handing the hold to a child process.
    public var fileDescriptor: Int32 { descriptor }

    /// Nil when the lock is taken in a conflicting way or the worktree is going away.
    public static func take(on worktree: String, exclusive: Bool = false, inherited: Bool = false) -> WorktreeLease? {
        let path = worktree + ".lock"
        let fd = open(path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return nil }
        var held = stat(), current = stat()
        // The file may have been deleted with its worktree between opening and locking it.
        guard flock(fd, (exclusive ? LOCK_EX : LOCK_SH) | LOCK_NB) == 0,
              fstat(fd, &held) == 0, lstat(path, &current) == 0, held.st_ino == current.st_ino, held.st_dev == current.st_dev else {
            close(fd)
            return nil
        }
        if inherited { _ = fcntl(fd, F_SETFD, 0) }
        return WorktreeLease(fd)
    }

    public static func isHeld(on worktree: String) -> Bool {
        guard WorktreeFiles.isRegular(worktree + ".lock") else { return false }
        return take(on: worktree, exclusive: true) == nil
    }
}

/// The managed worktrees of one project on a host: its synced folder, and worktrees on branches of
/// their own with the idle folders they left. Ownership comes from a record naming this project and the worktree's ID,
/// confirmed by Git's own list for the repository. A path or folder name alone never makes
/// something Pre's to delete, and anything missing or unreadable means it's left alone.
public struct ManagedWorktrees: Sendable {
    public let project: UUID
    /// A checkout of the repository, for Git commands.
    public let checkout: String
    /// The folder that holds the records.
    public let container: String
    let git: GitRunner

    public init(project: UUID, checkout: String, container: String, git: GitRunner) {
        self.project = project
        self.checkout = checkout
        self.container = container
        self.git = git
    }

    /// The branch a copy of a project without commits starts on.
    public static func standInBranch(_ id: String) -> String { "pre/\(id)" }

    // MARK: Records

    private func recordNames() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: container)) ?? []).filter { $0.hasSuffix(".json") }.map { String($0.dropLast(5)) }
    }

    /// This project's records whose folder is still there, newest first.
    public func records() -> [RunWorktree] {
        recordNames().compactMap { Self.read($0, in: container) }
            .filter { $0.project == project && $0.exists }
            .sorted { ($0.created, $0.id) > ($1.created, $1.id) }
    }

    /// The baselines every record in this folder needs, or nil when any record can't be read.
    public func neededSnapshots() -> Set<String>? {
        guard WorktreeFiles.exists(container) else { return [] }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: container) else { return nil }
        var needed: Set<String> = []
        for name in names where name.hasSuffix(".json") {
            guard let record = Self.read(String(name.dropLast(5)), in: container) else { return nil }
            needed.insert(record.baseline.snapshot.value)
            if let target = record.branch?.target { needed.insert(target.value) }
            if let pending = record.sync?.pending { needed.insert(pending.snapshot.value) }
            if let made = record.sync?.commit { needed.insert(made.commit.value) }
            needed.formUnion(record.uses.compactMap { $0.approvedBaseline?.value })
        }
        return needed
    }

    public func record(_ id: String) -> RunWorktree? {
        Self.read(id, in: container).flatMap { $0.project == project && $0.exists ? $0 : nil }
    }

    private static func read(_ id: String, in container: String) -> RunWorktree? {
        let file = container + "/" + id + ".json"
        guard isID(id), WorktreeFiles.isRegular(file),
              let data = try? Data(contentsOf: URL(fileURLWithPath: file)),
              let record = try? decoder.decode(RunWorktree.self, from: data),
              record.id == id, (record.state as NSString).lastPathComponent == id,
              let recorded = WorktreeFiles.canonical((record.state as NSString).deletingLastPathComponent),
              recorded == WorktreeFiles.canonical(container) else { return nil }
        return record
    }

    static func isID(_ id: String) -> Bool {
        (8...36).contains(id.utf8.count) && id.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) || $0 == 0x2D }
    }

    public static func now() -> Date { Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down)) }

    public func add(_ record: RunWorktree) throws {
        try Self.write(record)
    }

    private static func write(_ record: RunWorktree) throws {
        let file = record.state + ".json"
        try encoder.encode(record).write(to: URL(fileURLWithPath: file), options: .atomic)
        chmod(file, 0o600)
    }

    /// Change a record, one writer at a time across processes.
    @discardableResult
    public func update(_ id: String, _ change: (inout RunWorktree) -> Void) throws -> RunWorktree {
        guard let found = record(id) else { throw ManagedWorktreeError.unknown(id) }
        let lock = open((found.state as NSString).deletingLastPathComponent + "/records.lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw ManagedWorktreeError.refused("Couldn’t lock the record of worktree \(id).") }
        defer { close(lock) }
        while flock(lock, LOCK_EX) != 0 { guard errno == EINTR else { throw ManagedWorktreeError.refused("Couldn’t lock the record of worktree \(id).") } }
        guard var record = record(id) else { throw ManagedWorktreeError.unknown(id) }
        change(&record)
        try Self.write(record)
        return record
    }

    /// Forget a checkout at `path` that someone deleted, so another can go there.
    public func forgetMissing(at path: String) async {
        for name in recordNames() {
            guard let record = Self.read(name, in: container), record.project == project, record.path == path else { continue }
            unlink(record.state + ".json")
            unlink(record.state + ".lock")
        }
        _ = try? await git.data(["worktree", "remove", "--force", "--force", "--", path], in: checkout)
    }

    /// Take a lease for a run and note the run in the record, before it starts.
    public func begin(_ run: ProcessRunID, label: String, in id: String) throws -> WorktreeLease {
        guard let record = record(id), !record.isIdle else { throw ManagedWorktreeError.unknown(id) }
        guard let lease = WorktreeLease.take(on: record.state) else { throw ManagedWorktreeError.inUse(id) }
        try update(id) { record in
            var use = WorktreeUse(run: run, label: label, started: Self.now())
            use.approvedBaseline = record.baseline.snapshot
            record.uses.append(use)
        }
        return lease
    }

    public func end(_ run: ProcessRunID, in id: String) {
        _ = try? update(id) { record in
            if let index = record.uses.firstIndex(where: { $0.run == run }) { record.uses[index].ended = Self.now() }
        }
    }

    // MARK: State

    /// Files that differ from the approved baseline, on disk or only as staged (tracked and
    /// untracked, not ignored).
    public func changedFiles(in record: RunWorktree) async throws -> [String] {
        let trees = try await GitBaselines.trees(at: record.path, head: await head(of: record), untracked: .all, git: git)
        let files = try await GitBaselines.changedPaths(from: record.baseline.snapshot.value, to: trees.working, in: record.path, git: git)
        let staged = try await GitBaselines.changedPaths(from: record.baseline.index.value, to: trees.index, in: record.path, git: git)
        return Set(files).union(staged).sorted()
    }

    /// What Pre rewrites by itself whenever a window is open on the folder.
    private static let windowState: Set<String> = [".gitignore", "main-area.json", "terminal-history.json", ".DS_Store"]

    /// Whether a `.pre` folder in the copy holds something a person made there, such as a chat,
    /// tasks or settings. Copies start without any, and `changedFiles` leaves `.pre/` out.
    public func hasSavedState(in record: RunWorktree) async throws -> Bool {
        func paths(_ arguments: [String]) async throws -> [String] {
            try await git.data(arguments, in: record.path).split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
        }
        func isSaved(_ path: String) -> Bool {
            let parts = path.split(separator: "/").map(String.init)
            guard let folder = parts.lastIndex(of: ".pre") else { return false }
            return !(folder == parts.count - 2 && Self.windowState.contains(parts[folder + 1]))
        }
        // Committed `.pre/` files, against the baseline: on disk, then as staged.
        let diff = ["diff", "--name-only", "-z", "--no-renames", "--no-ext-diff"], base = [record.baseline.index.value, "--", ".pre"]
        if try await paths(diff + base).contains(where: isSaved) { return true }
        if try await paths(diff + ["--cached"] + base).contains(where: isSaved) { return true }
        // Without an exclude option this lists ignored files too; whole folders come as one entry ending in "/".
        for path in try await paths(["ls-files", "-z", "--others", "--directory"]) where GitBaselines.isPrivate(path) {
            guard path.hasSuffix("/") else {
                if isSaved(path) { return true }
                continue
            }
            let folder = record.path + "/" + path
            for name in try FileManager.default.subpathsOfDirectory(atPath: folder)
            where !WorktreeFiles.isDirectory(folder + name) && isSaved(path + name) { return true }
        }
        return false
    }

    func head(of record: RunWorktree) async -> CommitID? {
        try? CommitID(try await git.text(["rev-parse", "--verify", "--quiet", "HEAD^{commit}"], in: record.path))
    }

    public func status(of record: RunWorktree) async -> ManagedWorktreeStatus {
        var status = ManagedWorktreeStatus(id: record.id, path: record.path, label: record.label, created: record.created,
                                           uses: record.uses, inUse: WorktreeLease.isHeld(on: record.state))
        status.isSyncedFolder = record.sync != nil
        status.branch = record.branch
        status.isIdle = record.isIdle
        do {
            try await verify(record)
            if status.uses.contains(where: { $0.ended != nil }) {
                let refs = try await git.text(["for-each-ref", "--format=%(refname)", "refs/pre/results/"], in: checkout)
                let available = Set(refs.split(separator: "\n").map(String.init))
                status.savedResults = status.uses.map(\.run).filter { available.contains("refs/pre/results/\($0)") }
            }
            let head = await head(of: record)
            status.headMoved = head != record.baseline.head
            // A later commit there settled it.
            if let additions = record.branch?.hookAdditions {
                status.branch?.hookAdditions?.files = Array(additions.files.prefix(HookAdditions.listed))
                if additions.commit != head { status.branch?.hookAdditions = nil }
            }
            if let branch = record.branch {
                status.head = head
                status.currentBranch = await currentBranch(of: record)
                status.tip = try? CommitID(try await git.text(["rev-parse", "--verify", "--quiet", "refs/heads/\(branch.name)^{commit}"], in: checkout))
                status.newCommits = try await newCommits(in: record, on: branch)
                if try await !mergeHeads(in: record).isEmpty { status.conflicts = try await unresolvedFiles(in: record) }
            }
            // Both or neither: a copy that can't be fully read is never called unchanged.
            if let saved = try? await hasSavedState(in: record), let changed = try? await uncommittedFiles(in: record) {
                status.hasSavedState = saved
                status.changedFiles = changed.count
            }
        } catch {
            status.problem = error.localizedDescription
        }
        return status
    }

    public func statuses() async -> [ManagedWorktreeStatus] {
        var list: [ManagedWorktreeStatus] = []
        for record in records() { list.append(await status(of: record)) }
        return list
    }

    /// Confirm this is the project's own copy: a real folder at the recorded place that is a
    /// linked worktree of this repository, by Git's list and by its own Git directory.
    public func verify(_ record: RunWorktree) async throws {
        let refused = ManagedWorktreeError.refused("Pre can’t confirm it made this copy, so it’s left as it is.")
        let container = (record.path as NSString).deletingLastPathComponent
        guard record.project == project, WorktreeFiles.isDirectory(record.path), WorktreeFiles.isDirectory(container),
              WorktreeFiles.isDirectory((container as NSString).deletingLastPathComponent),
              let path = WorktreeFiles.canonical(record.path) else { throw refused }
        let fields = ((try? await git.data(["worktree", "list", "--porcelain", "-z"], in: checkout)) ?? Data())
            .split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
        // The first entry is the main checkout, which is never a managed copy.
        guard fields.filter({ $0.hasPrefix("worktree ") }).dropFirst()
            .contains(where: { WorktreeFiles.canonical(String($0.dropFirst(9))) == path }) else { throw refused }
        let common = ["rev-parse", "--path-format=absolute", "--git-common-dir"]
        guard let top = try? await git.text(["rev-parse", "--show-toplevel"], in: record.path), WorktreeFiles.canonical(top) == path,
              let own = try? await git.text(common, in: record.path), let shared = try? await git.text(common, in: checkout),
              let ownPath = WorktreeFiles.canonical(own), ownPath == WorktreeFiles.canonical(shared) else { throw refused }
    }

    // MARK: Ending management

    /// Remove the worktree with its files and record. Refused while anything uses
    /// it. Unless `discardingChanges`, also refused when it's awaiting review, changed in any
    /// way or can't be read, so cleanup can call this on anything.
    public func remove(_ id: String, discardingChanges: Bool) async throws {
        let (record, lease) = try takeAlone(id)
        defer { withExtendedLifetime(lease) {} }
        try await verify(record)
        if !discardingChanges {
            let state = await head(of: record)
            let changed = try await changedFiles(in: record)
            if !changed.isEmpty || state != record.baseline.head {
                throw ManagedWorktreeError.needsConfirmation("Worktree \(id) has changes that would be deleted.")
            }
            if try await hasSavedState(in: record) {
                throw ManagedWorktreeError.needsConfirmation("Worktree \(id) has saved chats or settings that would be deleted.")
            }
        }
        // Forced twice: it's locked and may hold changes. Git deletes links, never what they point to.
        _ = try await git.data(["worktree", "remove", "--force", "--force", "--", record.path], in: checkout)
        guard !WorktreeFiles.exists(record.path) else { throw ManagedWorktreeError.refused("Git left files in \(record.path).") }
        await forget(record)
    }

    /// Move the worktree with all its files to `path`, on the same disk, where nothing or an empty
    /// folder is. Refused while anything uses it.
    public func move(_ id: String, to path: String) async throws {
        let (record, lease) = try takeAlone(id)
        defer { withExtendedLifetime(lease) {} }
        try await verify(record)
        // Git would move it into a folder that exists. `rmdir` refuses one that isn't empty.
        rmdir(path)
        guard !WorktreeFiles.exists(path) else { throw ManagedWorktreeError.refused("There’s already something at \(path).") }
        // Forced twice: it's locked.
        _ = try await git.data(["worktree", "move", "--force", "--force", "--", record.path, path], in: checkout)
        // `update` finds a record only while its folder is where it says.
        guard var moved = Self.read(id, in: container) else { throw ManagedWorktreeError.unknown(id) }
        moved.path = path
        try Self.write(moved)
    }

    /// The record, read again once nothing else can use the worktree.
    func takeAlone(_ id: String) throws -> (RunWorktree, WorktreeLease) {
        guard let found = record(id) else { throw ManagedWorktreeError.unknown(id) }
        guard let lease = WorktreeLease.take(on: found.state, exclusive: true) else { throw ManagedWorktreeError.inUse(id) }
        guard let record = record(id) else { throw ManagedWorktreeError.unknown(id) }
        return (record, lease)
    }

    func dropResults(of runs: [ProcessRunID]) async {
        for run in runs { _ = try? await git.data(["update-ref", "-d", "refs/pre/results/\(run)"], in: checkout) }
    }

    /// Drop the record and what only it needed.
    func forget(_ record: RunWorktree) async {
        await dropResults(of: record.uses.map(\.run))
        unlink(record.state + ".json")
        unlink(record.state + ".lock")
        // Pre made `<synced folder>-worktrees`; `rmdir` refuses one that isn't empty.
        if record.sync == nil { rmdir((record.path as NSString).deletingLastPathComponent) }
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}

/// Checks that never follow a link at the final component.
public enum WorktreeFiles {
    public static func exists(_ path: String) -> Bool { mode(path) != nil }
    public static func isDirectory(_ path: String) -> Bool { mode(path) == S_IFDIR }
    public static func isRegular(_ path: String) -> Bool { mode(path) == S_IFREG }

    private static func mode(_ path: String) -> mode_t? {
        var info = stat()
        return lstat(path, &info) == 0 ? info.st_mode & S_IFMT : nil
    }

    public static func canonical(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}

extension ManagedWorktrees {
    public func saveResult(_ run: ProcessRunID, in id: String) async throws {
        guard let record = record(id) else { throw ManagedWorktreeError.unknown(id) }
        try await verify(record)
        let tree = try await GitBaselines.workingTree(at: record.path, head: await head(of: record), untracked: .all, git: git)
        let commit = try await git.text(["commit-tree", tree, "-p", record.baseline.snapshot.value, "-m", "Pre result \(run)"],
                                        in: checkout, environment: GitBaselines.identity)
        _ = try await git.data(["update-ref", "refs/pre/results/\(run)", commit], in: checkout)
    }

    /// What one chat turn changed: its saved result against the state captured before it, its parent.
    public func runChanges(_ run: ProcessRunID, in id: String, after cursor: WorktreeChanges.Cursor? = nil) async throws -> WorktreeChanges {
        guard let record = record(id), record.uses.contains(where: { $0.run == run }) else { throw ManagedWorktreeError.unknown(id) }
        let result = "refs/pre/results/\(run)"
        let base = try await git.text(["rev-parse", "--verify", result + "^"], in: checkout)
        let tree = try await git.text(["rev-parse", "--verify", result + "^{tree}"], in: checkout)
        return try await GitBaselines.changesBatch(from: base, to: tree, after: cursor, in: checkout, git: git)
    }

    public func changes(_ id: String, run: ProcessRunID?, approved: Set<String> = []) async throws -> WorktreeChanges {
        guard let all = try await WorktreeChanges.collect({ try await changesBatch(id, run: run, after: $0, approved: approved) }) else {
            throw GitBaselineError.refused("The synced copy changed. Try again.")
        }
        return all
    }

    /// What changed since the baseline, without contents.
    public func changeList(_ id: String) async throws -> HostChangeList {
        guard let record = record(id), let lease = WorktreeLease.take(on: record.state) else {
            throw ManagedWorktreeError.unknown(id)
        }
        defer { withExtendedLifetime(lease) {} }
        try await verify(record)
        let head = await head(of: record), base = await comparedWith(record)
        // Git can't say what's staged until every conflict is.
        guard record.branch != nil, try await !hasUnmerged(record) else {
            let tree = try await GitBaselines.workingTree(at: record.path, head: head, untracked: .all, git: git)
            var list = try await GitBaselines.changeList(from: base, to: tree, in: checkout, git: git)
            // From the client's commit: HEAD may have commits of the host's own.
            if record.branch == nil, let last = record.sync?.commit?.commit ?? record.baseline.head {
                let edited = Set(try await GitBaselines.changedPaths(from: last.value, to: base, in: checkout, git: git))
                for index in list.entries.indices { list.entries[index].includesClientEdits = edited.contains(list.entries[index].path) }
            }
            return list
        }
        let trees = try await GitBaselines.trees(at: record.path, head: head, untracked: .all, git: git)
        var list = try await GitBaselines.changeList(from: base, to: trees.working, in: checkout, git: git)
        let staged = Set(try await GitBaselines.changedPaths(from: base, to: trees.index, in: checkout, git: git))
        guard !staged.isEmpty else { return list }
        let differs = Set(try await GitBaselines.changedPaths(from: trees.index, to: trees.working, in: checkout, git: git))
        let changed = Set(try await GitBaselines.changedPaths(from: base, to: trees.working, in: checkout, git: git))
        list.entries = list.entries.map { entry in
            var entry = entry
            if staged.contains(entry.path) { entry.staging = differs.contains(entry.path) ? .partial : .staged }
            return entry
        }
        list.stagedOnly = staged.subtracting(changed).sorted()
        return list
    }

    /// Later batches read the tree the first one captured, whatever was edited since.
    public func changesBatch(_ id: String, run: ProcessRunID?, after cursor: WorktreeChanges.Cursor?, approved: Set<String> = [],
                             limitingTo paths: Set<String>? = nil, omitsBefore: Bool = false) async throws -> WorktreeChanges {
        guard let record = record(id), let lease = WorktreeLease.take(on: record.state) else {
            throw ManagedWorktreeError.unknown(id)
        }
        defer { withExtendedLifetime(lease) {} }
        try await verify(record)
        var base = await comparedWith(record)
        let tree: String
        if let run {
            guard let approved = record.uses.first(where: { $0.run == run })?.approvedBaseline else {
                throw ManagedWorktreeError.unknown(id)
            }
            base = approved.value
            tree = try await git.text(["rev-parse", "--verify", "refs/pre/results/\(run)^{tree}"], in: checkout)
        } else if let cursor {
            tree = cursor.revision.value
        } else {
            tree = try await GitBaselines.workingTree(at: record.path, head: await head(of: record), untracked: .all, git: git)
        }
        return try await GitBaselines.changesBatch(from: base, to: tree, after: cursor, in: checkout, git: git, limitingTo: paths,
                                                   approved: approved, omitsBefore: omitsBefore)
    }
}

extension GitBaselines {
    /// The blob contains a Git LFS reference, not the bytes of the working file.
    public static func isLFSPointer(_ data: Data) -> Bool {
        data.starts(with: "version https://git-lfs.github.com/spec/v1".utf8)
            || data.starts(with: "version https://hawser.github.com/spec/v1".utf8)
    }

    /// Whether a PEM private key is in the text, also inside JSON or a string literal. Code that only
    /// names the header, such as this, has no key data after it.
    public static func holdsPrivateKey(_ text: String) -> Bool {
        text.contains("PRIVATE KEY-----") && text.range(
            of: #"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----(?:\\[rn]|[^A-Za-z0-9])*(?:Proc-Type|[A-Za-z0-9+/]{16})"#,
            options: .regularExpression) != nil
    }

    public struct FilePair: Sendable {
        public let path: String
        public let modes: [String]
        public let hashes: [String]

        public var regular: Bool { modes.allSatisfy { ["100644", "000000", "100755"].contains($0) } }
    }

    /// List paths before deciding which versions can be displayed locally or sent over the wire.
    public static func filePairs(from base: String, to tree: String, in checkout: String, git: GitRunner) async throws -> [FilePair] {
        let raw = try await git.data(["diff-tree", "--raw", "--no-abbrev", "--no-renames", "-r", "-z", base, tree], in: checkout)
        var fields = raw.split(separator: 0).makeIterator()
        var pairs: [FilePair] = []
        while let header = fields.next(), let bytes = fields.next() {
            let parts = String(decoding: header, as: UTF8.self).dropFirst().split(separator: " ")
            guard parts.count == 5, let path = String(data: bytes, encoding: .utf8), !isPrivate(path) else { continue }
            pairs.append(FilePair(path: path, modes: parts.prefix(2).map(String.init), hashes: parts[2...3].map(String.init)))
        }
        return pairs
    }

    public static func changes(from base: String, to tree: String, in checkout: String, git: GitRunner, limitingTo paths: Set<String>? = nil) async throws -> WorktreeChanges {
        guard let all = try await WorktreeChanges.collect({
            try await changesBatch(from: base, to: tree, after: $0, in: checkout, git: git, limitingTo: paths)
        }) else { throw GitBaselineError.refused("The synced copy changed. Try again.") }
        return all
    }

    /// The changed files with line counts, for choosing which contents to read.
    public static func changeList(from base: String, to tree: String, in checkout: String, git: GitRunner) async throws -> HostChangeList {
        let pairs = try await filePairs(from: base, to: tree, in: checkout, git: git)
        let listed = pairs.prefix(HostChangeList.listed)
        let raw = try await git.data(["diff-tree", "--numstat", "--no-renames", "-r", "-z", base, tree], in: checkout)
        // "added TAB removed TAB path", with "-" for both counts of a binary file.
        var lines: [String: (added: Int?, removed: Int?)] = [:]
        for record in raw.split(separator: 0) {
            let fields = String(decoding: record, as: UTF8.self).split(separator: "\t", maxSplits: 2)
            if fields.count == 3 { lines[String(fields[2])] = (Int(fields[0]), Int(fields[1])) }
        }
        let regular = listed.filter(\.regular)
        let sizes = try await blobSizes(Set(regular.flatMap(\.hashes).filter { !$0.allSatisfy { $0 == "0" } }), in: checkout, git: git)
        return HostChangeList(baseline: base, revision: try CommitID(tree), entries: listed.map { pair in
            let counts = lines[pair.path]
            let omission: WorktreeChanges.Omission.Reason? =
                !WorktreeChanges.isSafe(pair.path) ? .path
                : WorktreeChanges.looksSecret(pair.path) ? .secretName
                : !pair.regular ? .link
                : pair.hashes.contains { sizes[$0] ?? 0 > WorktreeChanges.maxFileBytes } ? .tooLarge
                : counts != nil && counts?.added == nil ? .binary : nil
            return .init(path: pair.path, before: "\(pair.modes[0]) \(pair.hashes[0])", after: "\(pair.modes[1]) \(pair.hashes[1])",
                         added: counts?.added ?? 0, removed: counts?.removed ?? 0, omission: omission)
        }, count: pairs.count)
    }

    /// The contents of `hashes` this repository has. Others are left out.
    public static func blobs(_ hashes: Set<String>, in checkout: String, git: GitRunner) async throws -> [String: Data] {
        guard !hashes.isEmpty else { return [:] }
        let query = Data((hashes.joined(separator: "\n") + "\n").utf8)
        let output = try await git.data(["cat-file", "--batch"], in: checkout, stdin: query)
        var blobs: [String: Data] = [:]
        var rest = output[...]
        while let end = rest.firstIndex(of: 10) {
            let header = String(decoding: rest[..<end], as: UTF8.self).split(separator: " ")
            rest = rest[(end + 1)...]
            if header.last == "missing" { continue }
            guard header.count == 3, let size = Int(header[2]), size >= 0, size < rest.count else {
                throw GitBaselineError.refused("Incomplete Git batch response.")
            }
            if header[1] == "blob" { blobs[String(header[0])] = Data(rest.prefix(size)) }
            rest = rest.dropFirst(size + 1)
        }
        return blobs
    }

    /// The changed files from `cursor` on, up to one reply's worth of contents. With `omitsBefore`, earlier
    /// versions are named by hash only; they still count toward the limits.
    public static func changesBatch(from base: String, to tree: String, after cursor: WorktreeChanges.Cursor?, in checkout: String,
                                    git: GitRunner, limitingTo paths: Set<String>? = nil,
                                    approved: Set<String> = [], omitsBefore: Bool = false) async throws -> WorktreeChanges {
        var result = WorktreeChanges(baseline: base, revision: tree)
        let pairs = try await filePairs(from: base, to: tree, in: checkout, git: git)
            .filter { paths?.contains($0.path) ?? true }
        let start = cursor?.index ?? 0
        guard (0...pairs.count).contains(start) else { throw GitBaselineError.refused("The synced copy changed. Try again.") }
        let candidates = pairs[start...].filter { $0.regular && WorktreeChanges.isSafe($0.path) }
        let hashes = Set(candidates.flatMap(\.hashes).filter { !$0.allSatisfy { $0 == "0" } })
        let sizes = try await blobSizes(hashes, in: checkout, git: git)
        var fileCount = cursor?.files ?? 0
        var total = cursor?.bytes ?? 0
        var batch = 0
        var blobs: [String: Data] = [:]
        for index in start..<pairs.count {
            let pair = pairs[index]
            func omit(_ reason: WorktreeChanges.Omission.Reason) { result.omitted.append(.init(path: pair.path, reason: reason)) }
            guard WorktreeChanges.isSafe(pair.path) else { omit(.path); continue }
            let isApproved = approved.contains(pair.path)
            guard isApproved || !WorktreeChanges.looksSecret(pair.path) else { omit(.secretName); continue }
            guard pair.regular else { omit(.link); continue }
            let counts = pair.hashes.map { sizes[$0] ?? 0 }
            let bytes = counts.reduce(0, +)
            guard counts.allSatisfy({ $0 <= WorktreeChanges.maxFileBytes }) else { omit(.tooLarge); continue }
            guard fileCount < WorktreeChanges.maxFiles, total + bytes <= WorktreeChanges.maxTotalBytes else { omit(.overLimit); continue }
            let sent = omitsBefore ? counts[1] : bytes
            if batch > 0, batch + sent > WorktreeChanges.maxBatchBytes {
                result.next = .init(revision: try CommitID(tree), index: index, files: fileCount, bytes: total)
                break
            }
            var versions: [Data?] = []
            var problem: WorktreeChanges.Omission.Reason?
            for hash in pair.hashes {
                if hash.allSatisfy({ $0 == "0" }) { versions.append(nil); continue }
                if blobs[hash] == nil {
                    blobs = try await readBlobs(pairs[index...], sizes: sizes, in: checkout, git: git)
                }
                guard let data = blobs[hash] else { throw GitBaselineError.refused("Incomplete Git batch response.") }
                if isLFSPointer(data) { problem = .lfs; break }
                guard !data.contains(0), let text = String(data: data, encoding: .utf8) else { problem = .binary; break }
                if !isApproved, holdsPrivateKey(text) { problem = .privateKey; break }
                versions.append(data)
            }
            if let problem { omit(problem); continue }
            fileCount += 1
            total += bytes
            batch += sent
            result.files[pair.path] = .init(before: omitsBefore ? nil : versions[0], after: versions[1],
                                            beforeExecutable: pair.modes[0] == "100755", afterExecutable: pair.modes[1] == "100755",
                                            beforeHash: omitsBefore && versions[0] != nil ? pair.hashes[0] : nil)
        }
        return result
    }

    /// Check sizes before asking Git for contents so oversized blobs never enter the batch.
    static func blobSizes(_ hashes: Set<String>, in checkout: String, git: GitRunner) async throws -> [String: Int] {
        guard !hashes.isEmpty else { return [:] }
        let query = Data((hashes.joined(separator: "\n") + "\n").utf8)
        let info = try await git.text(["cat-file", "--batch-check"], in: checkout, stdin: query)
        var sizes: [String: Int] = [:]
        for line in info.split(separator: "\n") {
            let fields = line.split(separator: " ")
            guard fields.count == 3, fields[1] == "blob", let size = Int(fields[2]), size >= 0 else {
                throw GitBaselineError.refused("Couldn’t check Git blob sizes.")
            }
            sizes[String(fields[0])] = size
        }
        return sizes
    }

    /// Bound each read even when many binary files are rejected after inspection.
    private static func readBlobs(_ pairs: ArraySlice<FilePair>, sizes: [String: Int],
                                  in checkout: String, git: GitRunner) async throws -> [String: Data] {
        var hashes = Set<String>()
        var bytes = 0
        for pair in pairs {
            for hash in pair.hashes {
                if let size = sizes[hash], size <= WorktreeChanges.maxFileBytes, hashes.insert(hash).inserted { bytes += size }
            }
            if bytes >= WorktreeChanges.maxBatchBytes || hashes.count >= 1000 { break }
        }
        let query = Data((hashes.joined(separator: "\n") + "\n").utf8)
        let output = try await git.data(["cat-file", "--batch"], in: checkout, stdin: query)
        var offset = output.startIndex
        var blobs: [String: Data] = [:]
        let invalid = GitBaselineError.refused("Incomplete Git batch response.")
        for hash in hashes {
            guard let count = sizes[hash] else { throw invalid }
            let header = "\(hash) blob \(count)\n".utf8
            guard output[offset...].starts(with: header) else { throw invalid }
            offset += header.count
            guard count < output.endIndex - offset, output[offset + count] == 10 else { throw invalid }
            blobs[hash] = output.subdata(in: offset..<(offset + count))
            offset += count + 1
        }
        return blobs
    }
}
