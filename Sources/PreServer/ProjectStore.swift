#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation
import PreExecution

/// Per-user, per-project Git storage on the host. Each client workspace gets one private
/// repository, made the first time it sends a baseline. It has no files of its own: the synced
/// folder and worktrees are its linked worktrees, where the person asked for it. Private refs
/// keep baselines and results out of branch lists and pushes.
///
///     ~/.pre/projects/<workspace>/repository/                objects and refs
///     ~/.pre/projects/<workspace>/project.json               `Metadata`
///     ~/.pre/projects/<workspace>/worktrees/<id>.json        each worktree's record (`ManagedWorktrees`)
///     <folder>/                                              the synced folder, detached and locked
///     ~/.pre/server/transfers/<workspace>/<transfer>.bundle  an upload in progress
///
///     <folder>-worktrees/<name>-<n>/                         worktrees on branches of their own, and idle ones
///     ~/.pre/projects/<workspace>/branches/<id>.json         the record of each worktree for a client's branch (`BranchWorktreeManager`)
///     <root>/<project>-worktrees/<branch>/                   those worktrees, on `refs/heads/<branch>`
///     refs/pre/snapshots/<commit>, refs/pre/results/<run>, refs/pre/commits/<commit>
///
/// Clients name commits and transfers, and two paths: the synced folder the person chose, refused
/// where anything already is, and the folder that holds projects' worktrees.
@MainActor
final class ProjectStore {
    let home: String
    let uid: uid_t
    private let git: GitRunner
    /// Largest accepted bundle, so a client can't fill the disk through one transfer.
    static let maxTransfer = 2 * 1024 * 1024 * 1024
    /// How long an unused baseline, a never-used worktree and a stalled upload are kept.
    static let snapshotLifetime: TimeInterval = 7 * 24 * 3600
    static let idleWorktreeLifetime: TimeInterval = 24 * 3600

    init(home: String, uid: uid_t) {
        // Registered paths are compared canonically, so a home reached through a link resolves first.
        if let resolved = realpath(home, nil) {
            self.home = String(cString: resolved)
            free(resolved)
        } else {
            self.home = home
        }
        self.uid = uid
        git = GitProcess.runner(home: home, identity: [
            "GIT_AUTHOR_NAME": "Pre Server", "GIT_AUTHOR_EMAIL": "pre-server@localhost",
            "GIT_COMMITTER_NAME": "Pre Server", "GIT_COMMITTER_EMAIL": "pre-server@localhost"
        ])
    }

    /// `project.json`.
    struct Metadata: Codable, Equatable {
        var workspace: UUID
        /// The synced folder's canonical path. Worktrees with generated names go beside it. nil until a client names one.
        var folder: String?
        var created: Date
        /// When each baseline or commit was last imported, by commit.
        var snapshots: [String: Date] = [:]
    }

    // MARK: Repositories

    /// Parts of the project's folder in the account's home.
    private static func components(_ workspace: Identity<Workspace>) -> [String] {
        [".pre", "projects", workspace.value.uuidString.lowercased()]
    }

    private func projectFolder(_ workspace: Identity<Workspace>) -> String {
        ([home] + Self.components(workspace)).joined(separator: "/")
    }

    /// This workspace's repository, or nil before its first transfer or once it's deleted.
    func checkout(_ workspace: Identity<Workspace>) throws -> String? {
        let path = projectFolder(workspace) + "/repository"
        guard HostPaths.exists(path + "/.git"), metadata(workspace) != nil else { return nil }
        try HostPaths.check(path)
        try HostPaths.check(path + "/.git")
        return path
    }

    private func requireCheckout(_ workspace: Identity<Workspace>) throws -> String {
        guard let path = try checkout(workspace) else {
            throw ServerFailure.git(message: "This project hasn’t been sent to the host yet.")
        }
        return path
    }

    private func provision(_ workspace: Identity<Workspace>, folder: String?) async throws -> String {
        let project = projectFolder(workspace), path = project + "/repository"
        try RuntimeDirectory.ensurePrivate(base: home, components: Self.components(workspace) + ["repository"], uid: uid, verifyBase: true)
        // Its own HEAD never takes a branch name someone may want in a worktree.
        _ = try await git.data(["init", "--quiet", "--initial-branch=pre/storage"], in: path)
        try save(Metadata(workspace: workspace.value, folder: folder, created: Self.now()), workspace)
        return path
    }

    // MARK: Placing the synced folder

    /// Whether this workspace's synced folder can be `requested`, or be moved there. Never takes over
    /// a folder with anything in it, or one inside someone's repository.
    func check(folder requested: String, moving: Bool = false, for workspace: Identity<Workspace>) async throws -> HostFolderCheck {
        func refuse(_ problem: String, _ suggestion: String? = nil) -> HostFolderCheck { .init(problem: problem, suggestion: suggestion) }
        guard let path = resolve(requested) else { return refuse("Enter a full path, such as ~/synced/app.") }
        let current = try checkout(workspace) == nil ? nil : manager(workspace).syncedFolder
        if let current {
            if current.path == path { return .init() }
            if !moving { return refuse("This workspace already syncs to \(current.path) on this host.", current.path) }
        }
        guard path != "/", path != home, !(home + "/").hasPrefix(path + "/") else { return refuse("Choose a folder inside your home folder or another disk, not one that holds it.") }
        guard path != home + "/.pre", !path.hasPrefix(home + "/.pre/") else { return refuse("Pre keeps its own files in ~/.pre. Choose another folder.") }
        // The closest folder that exists decides whose place this is.
        var parent = path
        while !HostPaths.exists(parent) { parent = (parent as NSString).deletingLastPathComponent }
        guard WorktreeFiles.isDirectory(parent) else {
            return parent == path ? refuse("There’s already a file at \(requested).", freeFolder(like: requested)) : refuse("\(parent) isn’t a folder.")
        }
        guard access(parent, W_OK | X_OK) == 0 else { return refuse("Your account can’t write in \(parent).") }
        if moving, let current, !Self.shareDisk(parent, current.path) {
            return refuse("\(requested) is on another disk. A synced copy can only move within its own disk. To put it there, remove it and sync again.")
        }
        if parent == path, (try? FileManager.default.contentsOfDirectory(atPath: path))?.isEmpty != true {
            return refuse("\(requested) already has files in it. Choose a new folder that’s only for syncing.", freeFolder(like: requested))
        }
        if let top = try? await git.text(["rev-parse", "--show-toplevel"], in: parent), let root = WorktreeFiles.canonical(top), root != home {
            return refuse("\(requested) is inside the Git repository \(root). Choose a folder that’s only for syncing.")
        }
        return .init()
    }

    /// Whether one can be renamed into the other.
    private static func shareDisk(_ a: String, _ b: String) -> Bool {
        var first = stat(), second = stat()
        return lstat(a, &first) == 0 && lstat(b, &second) == 0 && first.st_dev == second.st_dev
    }

    /// The canonical path for `/…` or `~/…`, following links in the part that exists.
    private func resolve(_ requested: String) -> String? {
        let expanded = requested == "~" ? home : requested.hasPrefix("~/") ? home + requested.dropFirst(1) : requested
        let parts = expanded.split(separator: "/").map(String.init)
        guard expanded.hasPrefix("/"), !parts.contains(".."), !parts.contains("."),
              !expanded.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else { return nil }
        var existing = "/" + parts.joined(separator: "/"), rest: [String] = []
        while !HostPaths.exists(existing) {
            rest.insert((existing as NSString).lastPathComponent, at: 0)
            existing = (existing as NSString).deletingLastPathComponent
        }
        guard let canonical = WorktreeFiles.canonical(existing) else { return nil }
        guard !rest.isEmpty else { return canonical }
        return (canonical == "/" ? "" : canonical) + "/" + rest.joined(separator: "/")
    }

    /// `<requested>-2`, or the first number after it that's free.
    private func freeFolder(like requested: String) -> String? {
        let base = requested.hasSuffix("/") ? String(requested.dropLast()) : requested
        return (2...99).lazy.map { "\(base)-\($0)" }.first { self.resolve($0).map { !HostPaths.exists($0) } ?? false }
    }

    /// `requested` as a canonical path, once it's known to be free.
    private func place(_ requested: String, for workspace: Identity<Workspace>) async throws -> String {
        if let problem = try await check(folder: requested, for: workspace).problem { throw ServerFailure.folderUnavailable(message: problem) }
        guard let path = resolve(requested) else { throw ServerFailure.folderUnavailable(message: "Choose another folder.") }
        return path
    }

    // MARK: Transfer

    /// Commits the checkout already holds, so the client sends only what's missing.
    func haves(_ workspace: Identity<Workspace>) async throws -> [CommitID] {
        try await mapped {
            guard let checkout = try checkout(workspace) else { return [] }
            let output = try await git.text(["for-each-ref", "--format=%(objectname)", "refs/heads/", "refs/pre/"], in: checkout)
            return Array(Set(try output.split(separator: "\n").map { try CommitID(String($0)) }))
        }
    }

    private func incoming(_ workspace: Identity<Workspace>, _ transfer: UUID) throws -> String {
        try transfers(workspace) + "/" + transfer.uuidString + ".bundle"
    }

    private func transfers(_ workspace: Identity<Workspace>) throws -> String {
        let components = [".pre", "server", "transfers", workspace.value.uuidString]
        try RuntimeDirectory.ensurePrivate(base: home, components: components, uid: uid, verifyBase: true)
        return ([home] + components).joined(separator: "/")
    }

    func append(_ chunk: Data, to transfer: UUID, in workspace: Identity<Workspace>) throws {
        guard chunk.count <= ServerProtocol.maxChunk else { throw ServerFailure.invalidRequest(message: "chunk too large") }
        let path = try incoming(workspace, transfer)
        let fd = open(path, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw RuntimeDirectoryError.system("open \(path)", errno: errno) }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == uid,
              Int(info.st_size) + chunk.count <= Self.maxTransfer else {
            unlink(path)
            throw ServerFailure.invalidRequest(message: "transfer refused")
        }
        guard UnixSocket.writeAll(fd, chunk) else { throw RuntimeDirectoryError.system("write \(path)", errno: errno) }
    }

    /// A finished upload that isn't a Git bundle (an image for a chat), removed once read.
    func takeUpload(_ transfer: UUID, size: Int, in workspace: Identity<Workspace>) throws -> Data {
        let file = try incoming(workspace, transfer)
        defer { unlink(file) }
        guard let data = FileManager.default.contents(atPath: file), data.count == size else {
            throw ServerFailure.invalidRequest(message: "The attached image arrived incomplete. Send it again.")
        }
        return data
    }

    /// Import a finished upload (or nothing, when the checkout already holds the baseline),
    /// check the baseline's shape and keep it under `refs/pre/snapshots/<snapshot>`. Makes the
    /// repository on the first transfer. The upload is removed either way.
    func importSnapshot(_ transfer: UUID, baseline: GitBaseline, size: Int, folder: String,
                        in workspace: Identity<Workspace>) async throws -> HostProject {
        try await importing(transfer, size: size, tip: baseline.snapshot, folder: folder, in: workspace) { checkout in
            let (index, head) = try await GitBaselines.read(baseline.snapshot, in: checkout, git: self.git)
            guard index == baseline.index, head == baseline.head else {
                throw ServerFailure.git(message: "The transfer doesn’t match the approved baseline.")
            }
            return GitBaseline.snapshotRef(baseline.snapshot)
        }
    }

    /// Import one commit with its history, for worktrees to start from. Nothing is written to the synced folder.
    func importCommit(_ transfer: UUID, commit: CommitID, size: Int, folder: String?, in workspace: Identity<Workspace>) async throws -> HostProject {
        try await importing(transfer, size: size, tip: commit, folder: folder, in: workspace) { _ in Self.commitRef(commit) }
    }

    private static func commitRef(_ commit: CommitID) -> String { "refs/pre/commits/\(commit)" }

    /// `ref` checks what arrived and names where `tip` is kept.
    private func importing(_ transfer: UUID, size: Int, tip: CommitID, folder: String?, in workspace: Identity<Workspace>,
                           ref: (String) async throws -> String) async throws -> HostProject {
        let file = try incoming(workspace, transfer)
        defer { unlink(file) }
        return try await mapped {
            var info = stat()
            let uploaded = lstat(file, &info) == 0
            let existing = try self.checkout(workspace)
            guard uploaded || existing != nil else { throw ServerFailure.invalidRequest(message: "unknown transfer") }
            let checkout: String
            if let existing {
                checkout = existing
                // Chosen again after the synced folder was removed.
                if let folder, try manager(workspace).syncedFolder == nil, var metadata = metadata(workspace), resolve(folder) != metadata.folder {
                    metadata.folder = try await place(folder, for: workspace)
                    try save(metadata, workspace)
                }
            } else {
                let place: String? = if let folder { try await place(folder, for: workspace) } else { nil }
                checkout = try await provision(workspace, folder: place)
            }
            do {
                try await receive(file, uploaded: uploaded, info: info, tip: tip, size: size, checkout: checkout)
                _ = try await git.data(["update-ref", try await ref(checkout), tip.value], in: checkout)
                try noteUse(of: tip, workspace)
                await expire(checkout: checkout, workspace: workspace)
                return HostProject(path: checkout, folder: metadata(workspace)?.folder ?? "", created: existing == nil)
            } catch {
                // A first transfer that fails leaves nothing behind.
                if existing == nil { try? FileManager.default.removeItem(atPath: projectFolder(workspace)) }
                throw error
            }
        }
    }

    private func receive(_ file: String, uploaded: Bool, info: stat, tip: CommitID, size: Int, checkout: String) async throws {
        if uploaded {
            guard info.st_mode & S_IFMT == S_IFREG, Int(info.st_size) == size else {
                throw ServerFailure.git(message: "The transfer arrived incomplete. Send it again.")
            }
            _ = try await git.data(["bundle", "verify", "--quiet", file], in: checkout)
            let listed = try await git.text(["bundle", "unbundle", file], in: checkout)
            guard listed.split(separator: "\n").contains(where: { $0.hasPrefix(tip.value + " ") }) else {
                throw ServerFailure.git(message: "The transfer doesn’t contain \(tip.value.prefix(9)).")
            }
        } else {
            guard await git.succeeds(["cat-file", "-e", tip.value + "^{commit}"], in: checkout) else {
                throw ServerFailure.invalidRequest(message: "unknown transfer")
            }
        }
    }

    // MARK: Worktrees and results

    private func records(_ workspace: Identity<Workspace>) -> String { projectFolder(workspace) + "/worktrees" }

    /// The managed worktrees of `workspace`: the shared manager over its records.
    func manager(_ workspace: Identity<Workspace>) throws -> ManagedWorktrees {
        ManagedWorktrees(project: workspace.value, checkout: try requireCheckout(workspace), container: records(workspace), git: git)
    }

    /// Hold a worktree for something that runs in it.
    func lease(_ worktree: Worktree) -> WorktreeLease? {
        let id = Self.worktreeID(worktree)
        if let branches = branches(having: id, in: worktree.workspace) { return branches.lease(on: id) }
        return (try? manager(worktree.workspace))?.record(id).flatMap { WorktreeLease.take(on: $0.state) }
    }

    /// Projects clients sent here, with where each one's synced folder goes.
    func projects() -> [(folder: String, workspace: Identity<Workspace>)] {
        ((try? FileManager.default.contentsOfDirectory(atPath: home + "/.pre/projects")) ?? []).compactMap { name in
            guard let workspace = UUID(uuidString: name).map({ Identity<Workspace>($0) }), let folder = metadata(workspace)?.folder else { return nil }
            return (folder, workspace)
        }.sorted { $0.folder < $1.folder }
    }

    static func worktreeID(_ worktree: Worktree) -> String { worktree.id.value.uuidString.lowercased() }

    /// The imported baseline a client names, or a request to send it again.
    private func baseline(_ snapshot: CommitID, branch: String?, in checkout: String) async throws -> GitBaseline {
        guard await git.succeeds(["rev-parse", "--verify", "--quiet", GitBaseline.snapshotRef(snapshot) + "^{commit}"], in: checkout) else {
            throw ServerFailure.git(message: "The host doesn’t have baseline \(snapshot.value.prefix(9)). Send it again.")
        }
        let (index, head) = try await GitBaselines.read(snapshot, in: checkout, git: git)
        return GitBaseline(snapshot: snapshot, index: index, head: head, branch: branch)
    }

    private func make(_ worktree: Worktree, snapshot: CommitID, branch: String?) async throws -> RunWorktree {
        let workspace = worktree.workspace
        let checkout = try requireCheckout(workspace)
        guard let folder = metadata(workspace)?.folder else { throw HostPaths.refused }
        let baseline = try await baseline(snapshot, branch: branch, in: checkout)
        let id = Self.worktreeID(worktree), manager = try manager(workspace)
        try RuntimeDirectory.ensurePrivate(base: home, components: Self.components(workspace) + ["worktrees"], uid: uid, verifyBase: true)
        let state = records(workspace) + "/" + id
        guard !HostPaths.exists(state + ".json") else { throw ServerFailure.worktreeInUse }
        let path = try await place(folder, for: workspace)
        await manager.forgetMissing(at: path)
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try await GitBaselines.checkOut(snapshot, from: checkout, at: path, unbornBranch: ManagedWorktrees.standInBranch(id),
                                        lockReason: "Pre execution worktree \(id)", git: git)
        let record = RunWorktree(id: id, project: workspace.value, path: path, state: state, baseline: baseline,
                                 created: ManagedWorktrees.now(), label: (folder as NSString).lastPathComponent, sync: .init())
        try manager.add(record)
        try noteUse(of: snapshot, workspace)
        return record
    }

    // MARK: Worktrees on their own branch

    func createWorktree(at commit: CommitID, names: [String], baseBranch: String, host: Identity<ExecutionHost>,
                        in workspace: Identity<Workspace>) async throws -> HostWorktree {
        try await mapped {
            let checkout = try requireCheckout(workspace)
            guard let folder = metadata(workspace)?.folder else { throw HostPaths.refused }
            guard await git.succeeds(["cat-file", "-e", commit.value + "^{commit}"], in: checkout) else {
                throw ServerFailure.git(message: "The host doesn’t have commit \(commit.value.prefix(9)). Send it again.")
            }
            try RuntimeDirectory.ensurePrivate(base: home, components: Self.components(workspace) + ["worktrees"], uid: uid, verifyBase: true)
            let id = Self.worktreeID(Worktree(workspace: workspace, host: host))
            let record = try await manager(workspace).create(id: id, at: commit, names: names, baseBranch: baseBranch, beside: folder)
            try noteUse(of: record.baseline.snapshot, workspace)
            guard let branch = record.branch else { throw ManagedWorktreeError.unknown(id) }
            return HostWorktree(worktree: try worktree(record, host: host), path: record.path, branch: branch)
        }
    }

    func commit(_ id: String, revision: CommitID, message: String, author: GitIdentity, skippingHooks: Bool, environment: [String: String],
                run: AccountCommit, in workspace: Identity<Workspace>) async throws -> HostCommitResult {
        try await mapped {
            Self.listing(try await manager(workspace).commit(id, revision: revision, message: message, author: author, skippingHooks: skippingHooks,
                                                             environment: environment, run: run))
        }
    }

    func settleHookAdditions(_ id: String, commit: CommitID, undoing: Bool, in workspace: Identity<Workspace>) async throws {
        try await mapped { try await manager(workspace).settleHookAdditions(id, commit: commit, undoing: undoing) }
    }

    func checkSyncedCommit(_ revision: CommitID, paths: Set<String>?, environment: [String: String], in workspace: Identity<Workspace>) async throws -> SyncedCommitCheck {
        try await mapped { try await manager(workspace).checkSyncedCommit(revision, paths: paths, environment: environment) }
    }

    func commitSyncedFolder(_ revision: CommitID, leavingOut: Set<String>, message: String, author: GitIdentity, signingOff: Bool, skippingHooks: Bool,
                            environment: [String: String], run: AccountCommit, in workspace: Identity<Workspace>) async throws -> HostCommitResult {
        try await mapped {
            let result = try await manager(workspace).commitSyncedFolder(revision, leavingOut: leavingOut, message: message, author: author, signingOff: signingOff,
                                                                         skippingHooks: skippingHooks, environment: environment, run: run)
            if let commit = result.commit {
                _ = try await git.data(["update-ref", Self.commitRef(commit), commit.value], in: try requireCheckout(workspace))
                try noteUse(of: commit, workspace)
            }
            return Self.listing(result)
        }
    }

    func undoSyncedCommit(_ commit: CommitID, in workspace: Identity<Workspace>) async throws {
        try await mapped { try await manager(workspace).undoSyncedCommit(commit) }
    }

    /// With as many of the files hooks added as a client shows.
    private static func listing(_ result: HostCommitResult) -> HostCommitResult {
        guard var additions = result.additions else { return result }
        additions.files = Array(additions.files.prefix(HookAdditions.listed))
        return HostCommitResult(commit: result.commit, additions: additions)
    }

    func checkMerge(_ id: String, target: CommitID, in workspace: Identity<Workspace>) async throws -> HostMergeCheck {
        try await mapped { try await manager(workspace).checkMerge(id, target: target) }
    }

    func mergeBase(_ id: String, target: CommitID, author: GitIdentity, reconnecting: CommitID?, in workspace: Identity<Workspace>) async throws -> HostMergeCheck {
        try await mapped { try await manager(workspace).mergeBase(id, target: target, author: author, reconnecting: reconnecting) }
    }

    func cancelMerge(_ id: String, in workspace: Identity<Workspace>) async throws {
        try await mapped { try await manager(workspace).cancelMerge(id) }
    }

    /// A bundle of `commit` and its history without what's reachable from those of `haves` the host has too, open to
    /// read and gone once closed. Only while the worktree is on its own branch, which must hold the commit, or for the
    /// commit Pre made last in the synced folder when it has nothing but what the person chose, or commits made there without Pre.
    func exportCommits(of id: String, commit: CommitID, excluding haves: [CommitID], in workspace: Identity<Workspace>) async throws -> FileHandle {
        try await mapped {
            let manager = try manager(workspace), checkout = try requireCheckout(workspace)
            guard let record = manager.record(id) else { throw ManagedWorktreeError.unknown(id) }
            try await manager.verify(record)
            if let branch = record.branch {
                guard await manager.currentBranch(of: record) == branch.name else {
                    throw ServerFailure.git(message: "This worktree isn’t on \(branch.name) any more.")
                }
                guard await git.succeeds(["merge-base", "--is-ancestor", commit.value, "refs/heads/" + branch.name], in: checkout) else {
                    throw ServerFailure.git(message: "\(branch.name) no longer has commit \(commit.value.prefix(9)).")
                }
            } else {
                let isMade = record.sync?.commit.map { $0.commit == commit && $0.additions == nil }
                let canSend = if let isMade { isMade } else { try await manager.ownCommits(to: commit, in: record) != nil }
                guard canSend else {
                    throw ServerFailure.git(message: "The synced copy has no commit \(commit.value.prefix(9)) to send.")
                }
            }
            return try await bundle(commit, excluding: haves, checkout: checkout, workspace)
        }
    }

    /// Those of `commits` the host has too.
    private func present(_ commits: [CommitID], in checkout: String) async throws -> [String] {
        guard !commits.isEmpty else { return [] }
        let query = Data(commits.map { $0.value + "^{commit}" }.joined(separator: "\n").utf8 + [0x0A])
        return try await git.text(["cat-file", "--batch-check=%(objectname) %(objecttype)"], in: checkout, stdin: query)
            .split(separator: "\n").filter { $0.hasSuffix(" commit") }.map { String($0.prefix { $0 != " " }) }
    }

    private func bundle(_ commit: CommitID, excluding haves: [CommitID], checkout: String, _ workspace: Identity<Workspace>) async throws -> FileHandle {
        let known = try await present(haves, in: checkout).map { "^" + $0 }
        // A bundle names refs, not bare commits. This one goes once it's unused for a while.
        let ref = Self.commitRef(commit)
        _ = try await git.data(["update-ref", ref, commit.value], in: checkout)
        try noteUse(of: commit, workspace)
        let file = try incoming(workspace, UUID())
        defer { unlink(file) }
        _ = try await git.data(["--no-replace-objects", "bundle", "create", "--quiet", "--version=2", file, "--stdin"], in: checkout,
                               stdin: Data(([ref] + known).joined(separator: "\n").utf8 + [0x0A]))
        return try FileHandle(forReadingFrom: URL(fileURLWithPath: file))
    }

    // MARK: One worktree per branch

    func branches(_ workspace: Identity<Workspace>) throws -> BranchWorktreeManager {
        BranchWorktreeManager(project: workspace.value, checkout: try requireCheckout(workspace), container: projectFolder(workspace) + "/branches", git: git)
    }

    /// The manager that has a record of worktree `id` made for a branch, or nil for any other worktree.
    private func branches(having id: String, in workspace: Identity<Workspace>) -> BranchWorktreeManager? {
        (try? branches(workspace)).flatMap { $0.contains(id) ? $0 : nil }
    }

    /// Run `body` with the workspace's manager, and its failures as replies.
    func inBranches<T>(of workspace: Identity<Workspace>, _ body: (BranchWorktreeManager) async throws -> T) async throws -> T {
        try await mapped { try await body(try branches(workspace)) }
    }

    func ensureBranch(_ branch: String, at commit: CommitID, root: String, project: String, isBusy: @Sendable (String) async -> Bool,
                      in workspace: Identity<Workspace>) async throws -> EnsuredBranchWorktree {
        try RuntimeDirectory.ensurePrivate(base: home, components: Self.components(workspace) + ["branches"], uid: uid, verifyBase: true)
        return try await inBranches(of: workspace) {
            try await $0.ensure(branch, at: commit, isBusy: isBusy) { try await self.branchFolder(root: root, project: project) }
        }
    }

    /// `<root>/<project>-worktrees`, once worktrees can go there.
    private func branchFolder(root requested: String, project: String) async throws -> String {
        func refuse(_ problem: String) -> ServerFailure { .folderUnavailable(message: problem) }
        guard let root = resolve(requested) else { throw refuse("Enter a full path, such as ~/synced.") }
        guard root != "/" else { throw refuse("Choose a folder inside your home folder or another disk.") }
        guard root != home + "/.pre", !root.hasPrefix(home + "/.pre/") else { throw refuse("Pre keeps its own files in ~/.pre. Choose another folder.") }
        let folder = root + "/" + BranchWorktreeManager.folderName(project) + "-worktrees"
        var parent = folder
        while !HostPaths.exists(parent) { parent = (parent as NSString).deletingLastPathComponent }
        guard WorktreeFiles.isDirectory(parent) else { throw refuse("\(parent) isn’t a folder.") }
        guard access(parent, W_OK | X_OK) == 0 else { throw refuse("Your account can’t write in \(parent).") }
        if let top = try? await git.text(["rev-parse", "--show-toplevel"], in: parent), let repository = WorktreeFiles.canonical(top), repository != home {
            throw refuse("\(requested) is inside the Git repository \(repository). Choose a folder outside it.")
        }
        return folder
    }

    func branchStatuses(_ workspace: Identity<Workspace>) async throws -> [BranchWorktreeStatus] {
        guard try checkout(workspace) != nil else { return [] }
        return try await inBranches(of: workspace) { try await $0.statuses() }
    }

    func commitBranch(_ branch: String, revision: CommitID, message: String, author: GitIdentity, signingOff: Bool, skippingHooks: Bool,
                      environment: [String: String], run: AccountCommit, in workspace: Identity<Workspace>) async throws -> HostCommitResult {
        try await inBranches(of: workspace) {
            Self.listing(try await $0.commit(branch, revision: revision, message: message, author: author, signingOff: signingOff, skippingHooks: skippingHooks,
                                             environment: environment, run: run))
        }
    }

    /// `exportCommits` for a branch. It needs only Git's own branch, so commits can be saved even when a record is lost.
    func exportBranch(_ branch: String, commit: CommitID, excluding haves: [CommitID], in workspace: Identity<Workspace>) async throws -> FileHandle {
        try await mapped {
            let checkout = try requireCheckout(workspace)
            guard await git.succeeds(["merge-base", "--is-ancestor", commit.value, "refs/heads/" + branch], in: checkout) else {
                throw ServerFailure.git(message: "The host’s “\(branch)” doesn’t have commit \(commit.value.prefix(9)) any more.")
            }
            return try await bundle(commit, excluding: haves, checkout: checkout, workspace)
        }
    }

    func removeBranch(_ branch: String, haves: [CommitID], discardingWork: Bool, in workspace: Identity<Workspace>,
                      endingWork: @Sendable (String) async -> Void) async throws {
        try await inBranches(of: workspace) {
            try await $0.remove(branch, known: try await present(haves, in: $0.checkout), discardingWork: discardingWork, endingWork: endingWork)
        }
    }

    func clean(_ id: String, in workspace: Identity<Workspace>) async throws {
        try await mapped { try await manager(workspace).clean(id) }
    }

    func removeIdleFolders(in workspace: Identity<Workspace>) async throws {
        try await mapped { try await manager(workspace).removeIdleFolders() }
    }

    // MARK: Synced folder

    /// The synced folder's worktree, or nil before its first sync.
    func syncedWorktree(_ workspace: Identity<Workspace>) -> Identity<Worktree>? {
        (try? manager(workspace).syncedFolder).flatMap { UUID(uuidString: $0.id) }.map { Identity($0) }
    }

    func hasWorktree(_ id: String, in workspace: Identity<Workspace>) -> Bool {
        (try? manager(workspace).record(id)) != nil || branches(having: id, in: workspace) != nil
    }

    /// Where a worktree is, or the synced folder without one.
    func folder(of worktree: String?, in workspace: Identity<Workspace>) async throws -> String? {
        guard let worktree else { return try await syncedFolder(host: Identity<ExecutionHost>(), in: workspace)?.path }
        return try await mapped {
            if let branches = branches(having: worktree, in: workspace) { return try await branches.verifiedPath(worktree) }
            let manager = try manager(workspace)
            guard let record = manager.record(worktree), !record.isIdle else { throw ManagedWorktreeError.unknown(worktree) }
            try await manager.verify(record)
            return record.path
        }
    }

    private func worktree(_ record: RunWorktree, host: Identity<ExecutionHost>) throws -> Worktree {
        guard let id = UUID(uuidString: record.id) else { throw ManagedWorktreeError.unknown(record.id) }
        return Worktree(id: Identity(id), workspace: Identity(record.project), host: host)
    }

    func syncedFolder(host: Identity<ExecutionHost>, in workspace: Identity<Workspace>) async throws -> SyncedFolder? {
        try await mapped {
            guard try checkout(workspace) != nil else { return nil }
            let manager = try manager(workspace)
            guard let record = manager.syncedFolder else { return nil }
            try await manager.verify(record)
            return SyncedFolder(worktree: try worktree(record, host: host), path: record.path, baseline: record.baseline.snapshot)
        }
    }

    /// Bring the synced folder to `snapshot`, leaving files the host changed as they are. The caller
    /// runs one at a time per workspace.
    func sync(_ snapshot: CommitID, branch: String?, host: Identity<ExecutionHost>, replacing: HostReplacement,
              in workspace: Identity<Workspace>) async throws -> SyncedFolder {
        try await mapped {
            let checkout = try requireCheckout(workspace)
            let manager = try manager(workspace)
            guard var record = manager.syncedFolder else {
                let made = try await make(Worktree(workspace: workspace, host: host), snapshot: snapshot, branch: branch)
                return SyncedFolder(worktree: try worktree(made, host: host), path: made.path, baseline: snapshot)
            }
            // Held so nothing removes the folder meanwhile. Shells and tasks share it.
            guard let lease = WorktreeLease.take(on: record.state) else { throw ManagedWorktreeError.inUse(record.id) }
            defer { withExtendedLifetime(lease) {} }
            try await manager.verify(record)
            let target = try await baseline(snapshot, branch: branch, in: checkout)
            let standIn = ManagedWorktrees.standInBranch(record.id)
            let place = try worktree(record, host: host)
            if var made = record.sync?.commit {
                if try await manager.hasReturned(made, by: target.head) {
                    record = try await agree(on: made, in: record, of: manager, checkout: checkout, workspace)
                } else if await manager.isLatest(made, in: record) {
                    if var additions = made.additions {
                        additions.files = Array(additions.files.prefix(HookAdditions.listed))
                        made.additions = additions
                    }
                    return SyncedFolder(worktree: place, path: record.path, baseline: record.baseline.snapshot, commit: made)
                } else {
                    // Someone went on from it or took it back there, so it's theirs like any other commit.
                    record = try manager.update(record.id) { $0.sync?.commit = nil }
                }
            }
            // The client has commits that were made there, brought by Pre or pulled.
            if let taken = try await manager.ownCommits(to: target.head, in: record) { record = try await agree(on: taken, in: record, of: manager, checkout: checkout, workspace) }
            let last = record
            func paused(_ changes: HostChanges) -> SyncedFolder {
                SyncedFolder(worktree: place, path: last.path, baseline: last.baseline.snapshot, changes: changes, isPaused: true)
            }

            // Unresolved conflicts, most likely. There's no state to name beyond that.
            let unreadable = "unreadable"
            var state: GitBaselines.FolderState
            var kept: GitBaselines.HostEdits?
            do {
                state = try await GitBaselines.folderState(at: record.path, git: git)
                do {
                    kept = try await GitBaselines.hostChanges(at: record.path, state: state, agreed: record.baseline, pending: record.sync?.pending,
                                                              target: target, accepted: replacing.files, unbornBranch: standIn, git: git)
                } catch {
                    let changes = HostChanges(files: [], problem: "What changed since the last sync can’t be checked: \(error.localizedDescription)",
                                              revision: GitBaselines.revision(state))
                    kept = GitBaselines.HostEdits(changes: changes)
                }
                if let changes = kept?.changes, replacing.revision == changes.revision {
                    try await GitBaselines.abandonOperation(at: record.path, git: git)
                    kept = nil
                }
            } catch {
                guard replacing.revision == unreadable else {
                    return paused(HostChanges(files: [], problem: "Its files can’t be compared: \(error.localizedDescription)", revision: unreadable))
                }
                try await GitBaselines.abandonOperation(at: record.path, git: git)
                state = try await GitBaselines.folderState(at: record.path, git: git)
            }
            if let kept {
                let moved = target.head != record.baseline.head || target.branch != record.baseline.branch
                if kept.changes.needsWholeReplacement || (!kept.conflicts.isEmpty && moved) {
                    var changes = kept.changes
                    if changes.head != nil, target.head == record.baseline.head, let range = try await manager.ownCommits(to: state.head, in: record, working: state.working) {
                        let count = try await git.text(["rev-list", "--count", "\(range.parent)..\(range.commit)"], in: checkout)
                        changes.commits = HostChanges.Commits(range: range, count: Int(count) ?? 1)
                    }
                    return paused(changes)
                }
            }

            let agreed = try await GitBaselines.agreed(target, keeping: kept?.conflicts ?? [], from: record.baseline, in: record.path, git: git)
            if agreed != target {
                _ = try await git.data(["update-ref", GitBaseline.snapshotRef(agreed.snapshot), agreed.snapshot.value], in: checkout)
                try noteUse(of: agreed.snapshot, workspace)
            }
            try manager.update(record.id) { $0.sync?.pending = target }
            let updated = try await GitBaselines.update(record.path, from: state, to: target, keeping: kept?.paths ?? [],
                                                          wrote: [record.baseline] + [record.sync?.pending].compactMap { $0 }, unbornBranch: standIn, git: git)
            try manager.update(record.id) {
                $0.baseline = agreed
                $0.sync = .init()
            }
            try noteUse(of: snapshot, workspace)
            return SyncedFolder(worktree: place, path: record.path, baseline: snapshot, updated: updated, changes: kept?.changes,
                                hostPaths: kept?.paths.sorted() ?? [])
        }
    }

    /// The client has `made` too, so it's what both sides last agreed on.
    private func agree(on made: SyncedCommit, in record: RunWorktree, of manager: ManagedWorktrees, checkout: String,
                       _ workspace: Identity<Workspace>) async throws -> RunWorktree {
        let synced = try await manager.synced(made, in: record)
        _ = try await git.data(["update-ref", GitBaseline.snapshotRef(synced.snapshot), synced.snapshot.value], in: checkout)
        try noteUse(of: synced.snapshot, workspace)
        return try manager.update(record.id) {
            $0.baseline = synced
            $0.sync = .init()
        }
    }

    /// Count `files`, which the client has too, as the host's own changes from the last commit on.
    /// The caller runs it in turn with syncs.
    func keepOnHost(_ files: [String: String], host: Identity<ExecutionHost>, in workspace: Identity<Workspace>) async throws -> SyncedFolder {
        try await mapped {
            let checkout = try requireCheckout(workspace)
            let manager = try manager(workspace)
            guard let record = manager.syncedFolder else { throw ServerFailure.git(message: "The synced copy is no longer there.") }
            guard let lease = WorktreeLease.take(on: record.state) else { throw ManagedWorktreeError.inUse(record.id) }
            defer { withExtendedLifetime(lease) {} }
            try await manager.verify(record)
            guard record.sync?.pending == nil else { throw ServerFailure.git(message: "The last sync didn’t finish. Sync, then try again.") }
            let agreed = try await GitBaselines.keepingOnHost(files, agreed: record.baseline, at: record.path, git: git)
            _ = try await git.data(["update-ref", GitBaseline.snapshotRef(agreed.snapshot), agreed.snapshot.value], in: checkout)
            try noteUse(of: agreed.snapshot, workspace)
            try manager.update(record.id) { $0.baseline = agreed }
            return SyncedFolder(worktree: try worktree(record, host: host), path: record.path, baseline: agreed.snapshot)
        }
    }

    /// Move the synced folder to `requested` as it is. The caller runs it in turn with syncs.
    func moveSyncedFolder(to requested: String, host: Identity<ExecutionHost>, in workspace: Identity<Workspace>) async throws -> SyncedFolder {
        try await mapped {
            let manager = try manager(workspace)
            guard let record = manager.syncedFolder else { throw ServerFailure.git(message: "The synced copy is no longer there.") }
            if let problem = try await check(folder: requested, moving: true, for: workspace).problem {
                throw ServerFailure.folderUnavailable(message: problem)
            }
            guard let path = resolve(requested) else { throw ServerFailure.folderUnavailable(message: "Choose another folder.") }
            if path != record.path {
                try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                do { try await manager.move(record.id, to: path) } catch ManagedWorktreeError.inUse {
                    throw ServerFailure.folderUnavailable(message: "The synced copy is in use. Stop its tasks and close its terminals first.")
                }
                if var metadata = metadata(workspace) {
                    metadata.folder = path
                    try save(metadata, workspace)
                }
            }
            return SyncedFolder(worktree: try worktree(record, host: host), path: path, baseline: record.baseline.snapshot)
        }
    }

    /// Capture a live worktree's current state as a private snapshot commit without touching its
    /// HEAD, index, or working files.
    func captureStartingState(at path: String, in workspace: Identity<Workspace>) async throws -> CommitID {
        try await captureSnapshot(at: path, in: workspace) { [git] head in
            try await GitBaselines.trees(at: path, head: head, untracked: .all, git: git)
        }
    }

    /// Capture a live worktree's files before a chat turn. The staged state isn't needed to compare
    /// files, and can't be read while a merge has conflicts, which the agent may be asked to resolve.
    func captureFiles(at path: String, in workspace: Identity<Workspace>) async throws -> CommitID {
        try await captureSnapshot(at: path, in: workspace) { [git] head in
            let tree = try await GitBaselines.workingTree(at: path, head: head, untracked: .all, git: git)
            return (index: tree, working: tree)
        }
    }

    private func captureSnapshot(at path: String, in workspace: Identity<Workspace>,
                                 trees: (CommitID?) async throws -> (index: String, working: String)) async throws -> CommitID {
        try await mapped {
            let checkout = try requireCheckout(workspace)
            let head = try? CommitID(try await git.text(["rev-parse", "--verify", "--quiet", "HEAD^{commit}"], in: path))
            let (index, working) = try await trees(head)
            let snapshot = try await GitBaselines.commit(index: index, working: working, head: head, branch: nil, in: path, git: git).snapshot
            _ = try await git.data(["update-ref", GitBaseline.snapshotRef(snapshot), snapshot.value], in: checkout)
            try noteUse(of: snapshot, workspace)
            return snapshot
        }
    }

    /// Lease the worktree for `run` and note the run in its record, before the run starts.
    /// Refused once the worktree was removed.
    func begin(_ run: ProcessRunID, label: String, in worktree: Worktree) throws -> WorktreeLease {
        let id = Self.worktreeID(worktree)
        do {
            if let branches = branches(having: id, in: worktree.workspace) { return try branches.begin(run, label: label, in: id) }
            return try manager(worktree.workspace).begin(run, label: label, in: id)
        } catch is ManagedWorktreeError { throw ServerFailure.notPrepared }
    }

    /// The worktree's folder, once Git confirms it's this workspace's own managed copy.
    func verifiedPath(_ worktree: Worktree) async throws -> String {
        try await mapped {
            let id = Self.worktreeID(worktree)
            if let branches = branches(having: id, in: worktree.workspace) { return try await branches.verifiedPath(id) }
            let manager = try manager(worktree.workspace)
            guard let record = manager.record(id) else { throw ManagedWorktreeError.unknown(id) }
            try await manager.verify(record)
            return record.path
        }
    }

    /// The run is over: note it.
    func end(_ run: ProcessRunID, in worktree: Worktree) async {
        let id = Self.worktreeID(worktree)
        if let branches = branches(having: id, in: worktree.workspace) { return await branches.end(run, in: id) }
        guard let manager = try? manager(worktree.workspace) else { return }
        manager.end(run, in: id)
        await manager.trimRuns(in: id)
    }

    func worktrees(_ workspace: Identity<Workspace>) async throws -> [ManagedWorktreeStatus] {
        guard try checkout(workspace) != nil else { return [] }
        return try await manager(workspace).statuses()
    }

    func remove(_ id: String, discardingChanges: Bool, in workspace: Identity<Workspace>, endingWork: @Sendable () async -> Void) async throws {
        try await mapped {
            let manager = try manager(workspace)
            guard manager.record(id)?.branch != nil else { return try await manager.remove(id, discardingChanges: discardingChanges) }
            try await manager.delete(id, discardingWork: discardingChanges, endingWork: endingWork)
        }
    }

    /// Record the worktree's files, including new and deleted ones but not ignored ones or
    /// `.pre/`, as a commit on top of the snapshot. The worktree's own index isn't changed.
    func capture(checkout path: String, snapshot: CommitID, run: ProcessRunID, in workspace: Identity<Workspace>) async throws -> CommitID {
        try await mapped {
            let checkout = try requireCheckout(workspace)
            let head = try? CommitID(try await git.text(["rev-parse", "--verify", "--quiet", "HEAD^{commit}"], in: path))
            let tree = try await GitBaselines.workingTree(at: path, head: head, untracked: .all, git: git)
            let commit = try CommitID(try await git.text(["commit-tree", tree, "-p", snapshot.value, "-m", "Pre result \(run)"], in: path))
            _ = try await git.data(["update-ref", "refs/pre/results/\(run)", commit.value], in: checkout)
            return commit
        }
    }

    // MARK: Expiry

    /// Drop stalled uploads and baselines nothing uses any more. Worktrees that ran, and the
    /// baselines and results they need, stay for review.
    func expire(checkout: String, workspace: Identity<Workspace>, now: Date = Date()) async {
        if let folder = try? transfers(workspace), let names = try? FileManager.default.contentsOfDirectory(atPath: folder) {
            for name in names {
                let path = folder + "/" + name
                var info = stat()
                if lstat(path, &info) == 0, Double(info.st_mtimespec_seconds) < now.timeIntervalSince1970 - Self.idleWorktreeLifetime {
                    unlink(path)
                }
            }
        }
        // Without the project's own metadata nothing here can be told apart, so nothing goes.
        guard var metadata = metadata(workspace), metadata.workspace == workspace.value,
              let manager = try? manager(workspace) else { return }
        // A record that can't be read may need any baseline.
        guard var used = manager.neededSnapshots(), let merging = try? branches(workspace).neededCommits() else { return }
        used.formUnion(merging)
        let results = (try? await git.text(["for-each-ref", "--format=%(objectname)^", "refs/pre/results/"], in: checkout)) ?? ""
        for line in results.split(separator: "\n") {
            if let parent = try? await git.text(["rev-parse", String(line)], in: checkout) { used.insert(parent) }
        }
        let refs = (try? await git.text(["for-each-ref", "--format=%(refname)", "refs/pre/snapshots/", "refs/pre/commits/"], in: checkout)) ?? ""
        for ref in refs.split(separator: "\n").map(String.init) {
            let commit = (ref as NSString).lastPathComponent
            if used.contains(commit) { continue }
            if let last = metadata.snapshots[commit], last > now.addingTimeInterval(-Self.snapshotLifetime) { continue }
            _ = try? await git.data(["update-ref", "-d", ref], in: checkout)
            metadata.snapshots[commit] = nil
        }
        try? save(metadata, workspace)
    }

    // MARK: Records

    private func metadata(_ workspace: Identity<Workspace>) -> Metadata? {
        try? Self.decoder.decode(Metadata.self, from: Data(contentsOf: URL(fileURLWithPath: projectFolder(workspace) + "/project.json")))
    }

    private func save(_ metadata: Metadata, _ workspace: Identity<Workspace>) throws {
        try HostPaths.writePrivate(Self.encoder.encode(metadata), to: projectFolder(workspace) + "/project.json")
    }

    private func noteUse(of snapshot: CommitID, _ workspace: Identity<Workspace>) throws {
        guard var metadata = metadata(workspace) else { return }
        metadata.snapshots[snapshot.value] = Self.now()
        try save(metadata, workspace)
    }

    private static func now() -> Date { Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down)) }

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

    func changes(_ id: String, run: ProcessRunID?, after cursor: WorktreeChanges.Cursor?,
                 paths: Set<String>?, omitsBefore: Bool, in workspace: Identity<Workspace>) async throws -> WorktreeChanges {
        try await mapped {
            try await manager(workspace).changesBatch(id, run: run, after: cursor, limitingTo: paths, omitsBefore: omitsBefore)
        }
    }

    func changeList(_ id: String, in workspace: Identity<Workspace>) async throws -> HostChangeList {
        try await mapped { try await manager(workspace).changeList(id) }
    }

    func runChanges(_ run: ProcessRunID, in id: String, after cursor: WorktreeChanges.Cursor?, _ workspace: Identity<Workspace>) async throws -> WorktreeChanges {
        try await mapped {
            if let branches = branches(having: id, in: workspace) { return try await branches.runChanges(run, in: id, after: cursor) }
            return try await manager(workspace).runChanges(run, in: id, after: cursor)
        }
    }

    /// Whether attributes make Git write `path` with CRLF line endings and store it with LF.
    func checksOutWithCRLF(_ path: String, in folder: String) async throws -> Bool {
        try await mapped {
            let fields = try await git.data(["check-attr", "-z", "eol", "--", path], in: folder).split(separator: 0)
            return fields.last.map { String(decoding: $0, as: UTF8.self) } == "crlf"
        }
    }

    /// Git and baseline failures as replies the client can show.
    private func mapped<T>(_ body: () async throws -> T) async throws -> T {
        do { return try await body() }
        catch let failure as ServerFailure { throw failure }
        catch let failure as GitProcess.Failure { throw ServerFailure.git(message: failure.message) }
        catch ManagedWorktreeError.needsConfirmation(let message) { throw ServerFailure.worktreeHasWork(message: message) }
        catch let failure as ManagedWorktreeError { throw ServerFailure.git(message: failure.localizedDescription) }
        catch let failure as GitBaselineError { throw ServerFailure.git(message: failure.localizedDescription) }
        catch let failure as RuntimeDirectoryError { throw ServerFailure.git(message: String(describing: failure)) }
    }
}

private extension stat {
    /// Modification time in seconds on both Darwin and Linux.
    var st_mtimespec_seconds: Int {
        #if canImport(Darwin)
        Int(st_mtimespec.tv_sec)
        #else
        Int(st_mtim.tv_sec)
        #endif
    }
}
