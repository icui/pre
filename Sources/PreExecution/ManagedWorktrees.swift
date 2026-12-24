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
/// why it's being kept. Stored as `<container>/<id>.json`, beside the checkout `<container>/<id>/`
/// on a Mac and apart from it on a host, so it survives restarts.
public struct RunWorktree: Codable, Equatable, Hashable, Sendable, Identifiable {
    public let id: String
    /// The registered project it was made for. A copy of another project is never touched.
    public let project: UUID
    public let path: String
    /// Where the record and lock are, without their extensions, when not beside the checkout.
    public let state: String?
    /// HEAD, the staged state and the working files (with the approved untracked and unsaved
    /// inputs) when the worktree was made or last refreshed.
    public var baseline: GitBaseline
    public let inputs: SnapshotInputs
    public let created: Date
    /// What it was made for: the task that first ran in it, or the project sent to a host.
    public let label: String
    /// A run left edits here that nobody has reviewed yet. Pre never removes or refreshes it.
    public var awaitingReview = false
    /// The person chose Keep.
    public var kept = false
    /// Opened in another app, which can't say when it's done. Held until released.
    public var openedOutside = false
    /// Set for the workspace's synced folder, which follows the client's files.
    public var sync: Sync?
    /// Runs that worked here, oldest first.
    public var uses: [WorktreeUse] = []

    public init(id: String, project: UUID, path: String, state: String? = nil, baseline: GitBaseline, inputs: SnapshotInputs = .init(),
                created: Date, label: String, sync: Sync? = nil) {
        self.id = id
        self.project = project
        self.path = path
        self.state = state
        self.baseline = baseline
        self.inputs = inputs
        self.created = created
        self.label = label
        self.sync = sync
    }

    public struct Sync: Codable, Equatable, Hashable, Sendable {
        /// The version being written. If that stopped partway, files holding it are Pre's own work.
        public var pending: GitBaseline?

        public init(pending: GitBaseline? = nil) { self.pending = pending }
    }

    /// `<this>.json` is the record and `<this>.lock` the lease.
    public var stateBase: String { state ?? path }
    public var folder: URL { URL(fileURLWithPath: path, isDirectory: true) }
    public var exists: Bool { WorktreeFiles.isDirectory(path) }
}

public enum ManagedWorktreeError: Error, LocalizedError, Equatable {
    /// Nothing recorded under this ID (it was removed, promoted or never existed).
    case unknown(String)
    case inUse(String)
    /// Open in another app; release it first.
    case held(String)
    /// It holds work that only an explicit confirmation may delete.
    case needsConfirmation(String)
    case refused(String)

    public var errorDescription: String? {
        switch self {
        case .unknown(let id): "Worktree \(id) no longer exists."
        case .inUse(let id): "Worktree \(id) is in use. Stop its runs and close its shells first."
        case .held(let id): "Worktree \(id) is open in another app. Close it there, then release it first."
        case .needsConfirmation(let message), .refused(let message): message
        }
    }
}

/// A lock on one worktree, held as an open file so the system drops it when its holder exits.
/// Runs and shells share it. Removing or promoting needs it alone. A shell passes the open file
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

/// The managed execution worktrees of one registered project on this machine, shared by the Mac
/// app and Pre Server. Ownership comes from a record naming this project and the worktree's ID,
/// confirmed by Git's own list for the repository. A path or folder name alone never makes
/// something Pre's to delete, and anything missing or unreadable means it's left alone.
public struct ManagedWorktrees: Sendable {
    public let project: UUID
    /// A checkout of the repository, for Git commands.
    public let checkout: String
    /// `<parent>/<project>-worktrees/.pre` folders: where new copies go first, then earlier locations.
    public let containers: [String]
    private let git: GitRunner

    public init(project: UUID, checkout: String, containers: [String], git: GitRunner) {
        self.project = project
        self.checkout = checkout
        self.containers = containers
        self.git = git
    }

    /// The dedicated folder for a project's managed copies inside `parent`.
    public static func container(in parent: String, projectName: String) -> String {
        (parent == "/" ? "" : parent) + "/" + projectName + "-worktrees/.pre"
    }

    /// Keeps a local copy's baseline from being pruned. A host keeps it by snapshot instead.
    public static func baselineRef(_ id: String) -> String { "refs/pre/worktrees/\(id)" }

    /// The branch a copy of a project without commits starts on, until it's promoted.
    public static func standInBranch(_ id: String) -> String { "pre/\(id)" }

    // MARK: Records

    /// This project's records whose folder is still there, newest first.
    public func records() -> [RunWorktree] {
        containers.flatMap { container -> [RunWorktree] in
            ((try? FileManager.default.contentsOfDirectory(atPath: container)) ?? [])
                .filter { $0.hasSuffix(".json") }
                .compactMap { Self.read(String($0.dropLast(5)), in: container) }
        }
        .filter { $0.project == project && $0.exists }
        .sorted { ($0.created, $0.id) > ($1.created, $1.id) }
    }

    /// The baselines every record in these folders needs, or nil when any record can't be read.
    public func neededSnapshots() -> Set<String>? {
        var needed: Set<String> = []
        for container in containers where WorktreeFiles.exists(container) {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: container) else { return nil }
            for name in names where name.hasSuffix(".json") {
                guard let record = Self.read(String(name.dropLast(5)), in: container) else { return nil }
                needed.insert(record.baseline.snapshot.value)
                if let pending = record.sync?.pending { needed.insert(pending.snapshot.value) }
                needed.formUnion(record.uses.compactMap { $0.approvedBaseline?.value })
            }
        }
        return needed
    }

    public func record(_ id: String) -> RunWorktree? {
        containers.lazy.compactMap { Self.read(id, in: $0) }.first { $0.project == project && $0.exists }
    }

    /// The worktree a run worked in.
    public func record(run: ProcessRunID) -> RunWorktree? {
        records().first { $0.uses.contains { $0.run == run } }
    }

    /// The record beside `folder`, whichever project it belongs to.
    public static func record(at folder: String) -> RunWorktree? {
        guard let path = WorktreeFiles.canonical(folder) else { return nil }
        return read((path as NSString).lastPathComponent, in: (path as NSString).deletingLastPathComponent)
    }

    private static func read(_ id: String, in container: String) -> RunWorktree? {
        let file = container + "/" + id + ".json"
        guard isID(id), WorktreeFiles.isRegular(file),
              let data = try? Data(contentsOf: URL(fileURLWithPath: file)),
              let record = try? decoder.decode(RunWorktree.self, from: data),
              record.id == id, (record.stateBase as NSString).lastPathComponent == id,
              let recorded = WorktreeFiles.canonical((record.stateBase as NSString).deletingLastPathComponent),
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
        let file = record.stateBase + ".json"
        try encoder.encode(record).write(to: URL(fileURLWithPath: file), options: .atomic)
        chmod(file, 0o600)
    }

    /// Change a record, one writer at a time across processes.
    @discardableResult
    public func update(_ id: String, _ change: (inout RunWorktree) -> Void) throws -> RunWorktree {
        guard let found = record(id) else { throw ManagedWorktreeError.unknown(id) }
        let lock = open((found.stateBase as NSString).deletingLastPathComponent + "/records.lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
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
        for container in containers {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: container)) ?? [] where name.hasSuffix(".json") {
                guard let record = Self.read(String(name.dropLast(5)), in: container), record.project == project, record.path == path else { continue }
                unlink(record.stateBase + ".json")
                unlink(record.stateBase + ".lock")
            }
        }
        _ = try? await git.data(["worktree", "remove", "--force", "--force", "--", path], in: checkout)
    }

    /// Take a lease for a run and note the run in the record, before it starts.
    public func begin(_ run: ProcessRunID, label: String, in id: String) throws -> WorktreeLease {
        guard let record = record(id) else { throw ManagedWorktreeError.unknown(id) }
        guard let lease = WorktreeLease.take(on: record.stateBase) else { throw ManagedWorktreeError.inUse(id) }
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

    private func head(of record: RunWorktree) async -> CommitID? {
        try? CommitID(try await git.text(["rev-parse", "--verify", "--quiet", "HEAD^{commit}"], in: record.path))
    }

    public func status(of record: RunWorktree) async -> ManagedWorktreeStatus {
        var status = ManagedWorktreeStatus(id: record.id, path: record.path, label: record.label, created: record.created,
                                           uses: record.uses, inUse: WorktreeLease.isHeld(on: record.stateBase), kept: record.kept,
                                           openedOutside: record.openedOutside, awaitingReview: record.awaitingReview)
        status.isSyncedFolder = record.sync != nil
        do {
            try await verify(record)
            if status.uses.contains(where: { $0.ended != nil }) {
                let refs = try await git.text(["for-each-ref", "--format=%(refname)", "refs/pre/results/"], in: checkout)
                let available = Set(refs.split(separator: "\n").map(String.init))
                status.savedResults = status.uses.map(\.run).filter { available.contains("refs/pre/results/\($0)") }
            }
            status.head = await head(of: record)
            status.headMoved = status.head != record.baseline.head
            if let head = status.head { status.headSubject = try? await git.text(["log", "-1", "--format=%s", head.value], in: record.path) }
            // Both or neither: a copy that can't be fully read is never called unchanged.
            if let saved = try? await hasSavedState(in: record), let changed = try? await changedFiles(in: record) {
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

    /// Remove the worktree with its files, baseline ref and record. Refused while anything uses
    /// it or holds it open. Unless `discardingChanges`, also refused when it's kept, awaiting
    /// review, changed in any way or can't be read, so cleanup can call this on anything.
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
            if record.awaitingReview { throw ManagedWorktreeError.needsConfirmation("Worktree \(id) is awaiting review.") }
            if record.kept { throw ManagedWorktreeError.needsConfirmation("Worktree \(id) is marked Keep.") }
        }
        // Forced twice: it's locked and may hold changes. Git deletes links, never what they point to.
        _ = try await git.data(["worktree", "remove", "--force", "--force", "--", record.path], in: checkout)
        guard !WorktreeFiles.exists(record.path) else { throw ManagedWorktreeError.refused("Git left files in \(record.path).") }
        await forget(record)
    }

    /// Turn the worktree into an ordinary one: moved out of the managed folder to
    /// `<project>-worktrees/<branch>`, on a new branch at `base` (its current HEAD, as the person
    /// approved it), with its staged state and files untouched. Pre's private commits never
    /// become part of the branch. Returns its new path.
    public func promote(_ id: String, branch: String, base: CommitID?) async throws -> String {
        let (record, lease) = try takeAlone(id)
        defer { withExtendedLifetime(lease) {} }
        guard record.sync == nil else { throw ManagedWorktreeError.refused("The synced folder can’t become a worktree.") }
        try await verify(record)
        let head = await head(of: record)
        guard head == base else {
            throw ManagedWorktreeError.refused("The worktree’s HEAD changed since you checked it. Look at it again, then retry.")
        }
        guard !branch.hasPrefix("-"), await git.succeeds(["check-ref-format", "--branch", branch], in: checkout) else {
            throw ManagedWorktreeError.refused("“\(branch)” isn’t a valid branch name.")
        }
        if let head {
            // The baseline's commits hold the approved snapshot, not history anyone made.
            guard await !git.succeeds(["merge-base", "--is-ancestor", record.baseline.index.value, head.value], in: checkout) else {
                throw ManagedWorktreeError.refused("The worktree’s HEAD includes Pre’s private baseline. Switch it to a commit of your own first.")
            }
        }
        let current = try? await git.text(["symbolic-ref", "--quiet", "HEAD"], in: record.path)
        let ref = "refs/heads/" + branch
        let isNew = current != ref
        if isNew, await git.succeeds(["show-ref", "--verify", "--quiet", ref], in: checkout) {
            throw ManagedWorktreeError.refused("A branch named “\(branch)” already exists.")
        }

        let container = (record.path as NSString).deletingLastPathComponent
        let parent = record.state != nil ? container : (container as NSString).deletingLastPathComponent
        let name = Self.folderName(branch)
        let destination = (1...).lazy.map { parent + "/" + ($0 == 1 ? name : "\(name)-\($0)") }.first { !WorktreeFiles.exists($0) }!
        let relock = ["worktree", "lock", "--reason", "Pre worktree \(id)", "--", record.path]
        _ = try? await git.data(["worktree", "unlock", "--", record.path], in: checkout)
        do {
            _ = try await git.data(["worktree", "move", "--", record.path, destination], in: checkout)
        } catch {
            _ = try? await git.data(relock, in: checkout)
            throw error
        }
        do {
            // Without a start point this only names the branch: index and files stay as they are.
            if isNew { _ = try await git.data(["switch", "--quiet", "--create", branch], in: destination) }
        } catch {
            _ = try? await git.data(["worktree", "move", "--", destination, record.path], in: checkout)
            _ = try? await git.data(relock, in: checkout)
            throw error
        }
        // Only the stand-in branch Pre made for a copy without commits, never one a person made.
        if isNew, let current, record.baseline.head == nil, current == "refs/heads/" + Self.standInBranch(record.id), head != nil {
            _ = try? await git.data(["update-ref", "-d", current], in: checkout)
        }
        await forget(record)
        return destination
    }

    /// The record, read again once nothing else can use the worktree.
    private func takeAlone(_ id: String) throws -> (RunWorktree, WorktreeLease) {
        guard let found = record(id) else { throw ManagedWorktreeError.unknown(id) }
        guard let lease = WorktreeLease.take(on: found.stateBase, exclusive: true) else { throw ManagedWorktreeError.inUse(id) }
        guard let record = record(id) else { throw ManagedWorktreeError.unknown(id) }
        guard !record.openedOutside else { throw ManagedWorktreeError.held(id) }
        return (record, lease)
    }

    func dropResults(of runs: [ProcessRunID]) async {
        for run in runs { _ = try? await git.data(["update-ref", "-d", "refs/pre/results/\(run)"], in: checkout) }
    }

    /// Drop the record and what only it needed, then the managed folders once they're empty.
    private func forget(_ record: RunWorktree) async {
        await dropResults(of: record.uses.map(\.run))
        _ = try? await git.data(["update-ref", "-d", Self.baselineRef(record.id)], in: checkout)
        unlink(record.stateBase + ".json")
        unlink(record.stateBase + ".lock")
        if record.state != nil {
            // Pre made `<synced folder>-worktrees`; `rmdir` refuses one that isn't empty.
            if record.sync == nil { rmdir((record.path as NSString).deletingLastPathComponent) }
            return
        }
        let container = (record.path as NSString).deletingLastPathComponent
        let rest = (try? FileManager.default.contentsOfDirectory(atPath: container)) ?? []
        guard rest.allSatisfy({ $0 == "records.lock" || $0 == ".DS_Store" }) else { return }
        for name in rest { unlink(container + "/" + name) }
        // `rmdir` refuses a folder that isn't empty.
        guard rmdir(container) == 0 else { return }
        let parent = (container as NSString).deletingLastPathComponent
        if (try? FileManager.default.contentsOfDirectory(atPath: parent)) == [".DS_Store"] { unlink(parent + "/.DS_Store") }
        rmdir(parent)
    }

    /// Turns a branch name (`feature/worktree-ui`) into one safe folder name.
    public static func folderName(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_."))
        let parts = raw.unicodeScalars.split { !allowed.contains($0) }.map { String(String.UnicodeScalarView($0)) }
        let cleaned = parts.joined(separator: "-").trimmingCharacters(in: CharacterSet(charactersIn: "-."))
        return cleaned.isEmpty ? "worktree" : cleaned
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

    public func changes(_ id: String, run: ProcessRunID?) async throws -> WorktreeChanges {
        guard let record = record(id), let lease = WorktreeLease.take(on: record.stateBase) else {
            throw ManagedWorktreeError.unknown(id)
        }
        defer { withExtendedLifetime(lease) {} }
        try await verify(record)
        var base = record.baseline.snapshot.value
        let tree: String
        if let run {
            guard let approved = record.uses.first(where: { $0.run == run })?.approvedBaseline else {
                throw ManagedWorktreeError.unknown(id)
            }
            base = approved.value
            tree = try await git.text(["rev-parse", "--verify", "refs/pre/results/\(run)^{tree}"], in: checkout)
        } else {
            tree = try await GitBaselines.workingTree(at: record.path, head: await head(of: record), untracked: .all, git: git)
        }
        return try await GitBaselines.changes(from: base, to: tree, in: checkout, git: git)
    }
}

extension GitBaselines {
    /// The blob contains a Git LFS reference, not the bytes of the working file.
    public static func isLFSPointer(_ data: Data) -> Bool {
        data.starts(with: "version https://git-lfs.github.com/spec/v1".utf8)
            || data.starts(with: "version https://hawser.github.com/spec/v1".utf8)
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

    public static func changes(from base: String, to tree: String, in checkout: String, git: GitRunner) async throws -> WorktreeChanges {
        var result = WorktreeChanges(baseline: base, revision: tree)
        var remaining = 1_500_000
        for pair in try await filePairs(from: base, to: tree, in: checkout, git: git) {
            guard pair.regular, WorktreeChanges.allowed(pair.path),
                  result.files.count < 500 else { result.skipped += 1; continue }
            var versions = [Data?]()
            for hash in pair.hashes {
                if hash.allSatisfy({ $0 == "0" }) { versions.append(nil); continue }
                let size = try await git.text(["cat-file", "-s", String(hash)], in: checkout)
                guard let count = Int(size), count <= min(remaining, 512 * 1024) else { break }
                let data = try await git.data(["cat-file", "blob", String(hash)], in: checkout)
                guard !isLFSPointer(data), !data.contains(0), let text = String(data: data, encoding: .utf8),
                      !text.contains("PRIVATE KEY-----") else { break }
                remaining -= data.count
                versions.append(data)
            }
            guard versions.count == 2 else { result.skipped += 1; continue }
            result.files[pair.path] = .init(before: versions[0], after: versions[1],
                                            beforeExecutable: pair.modes[0] == "100755", afterExecutable: pair.modes[1] == "100755")
        }
        return result
    }
}
