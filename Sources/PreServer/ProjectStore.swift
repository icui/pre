#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation
import PreExecution

/// Per-user, per-project Git storage on the host. Each client workspace gets one ordinary
/// checkout, made the first time it sends a baseline and registered in `~/.pre/workspaces.json`.
/// Its objects hold everything clients sent; private refs keep baselines and results out of
/// branch lists and pushes. Runs get managed worktrees beside it.
///
///     ~/Pre Workspaces/<project>/                            ordinary checkout; its branch and files are the person's
///     ~/Pre Workspaces/<project>/.pre/execution.json         host-only metadata (ignored through .git/info/exclude)
///     ~/Pre Workspaces/<project>-worktrees/.pre/<id>/        one run worktree, detached and locked
///     ~/Pre Workspaces/<project>-worktrees/.pre/<id>.json    its record (`ManagedWorktrees`)
///     ~/.pre/server/transfers/<workspace>/<transfer>.bundle  an upload in progress
///
///     refs/pre/snapshots/<commit>, refs/pre/results/<run>
///
/// Clients name commits, transfers and a display name for a new checkout, never a path.
@MainActor
final class ProjectStore {
    let home: String
    let uid: uid_t
    private let git: GitRunner
    /// Largest accepted bundle, so a client can't fill the disk through one transfer.
    static let maxTransfer = 2 * 1024 * 1024 * 1024
    static let workspacesFolder = "Pre Workspaces"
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

    /// `<checkout>/.pre/execution.json`.
    struct Metadata: Codable, Equatable {
        var workspace: UUID
        var created: Date
        /// When each baseline was last imported or prepared, by snapshot commit.
        var snapshots: [String: Date] = [:]
    }

    // MARK: Checkouts

    /// This workspace's registered checkout, or nil before its first transfer or once it's gone
    /// (deleted or moved; the next transfer makes a new one). Refuses one replaced by another
    /// repository rather than making a second.
    func checkout(_ workspace: Identity<Workspace>) throws -> String? {
        guard let entry = try HostRegistry.load(home: home).entry(for: workspace) else { return nil }
        guard HostPaths.exists(entry.path) else { return nil }
        guard (try? HostPaths.check(entry.path)) != nil, (try? HostPaths.check(entry.path + "/.git")) == entry.git else {
            throw ServerFailure.git(message: "The host checkout at \(entry.path) was moved or replaced. Put it back, or remove its entry from ~/.pre/workspaces.json to make a new one.")
        }
        return entry.path
    }

    private func requireCheckout(_ workspace: Identity<Workspace>) throws -> String {
        guard let path = try checkout(workspace) else {
            throw ServerFailure.git(message: "This project hasn’t been sent to the host yet.")
        }
        return path
    }

    /// Make `~/Pre Workspaces/<name>` (or `<name> 2`…) as a new repository on `branch`, keep
    /// `.pre/` out of Git, write its metadata and register it.
    private func provision(_ workspace: Identity<Workspace>, name: String, branch: String?) async throws -> String {
        let parent = home + "/" + Self.workspacesFolder
        if !HostPaths.exists(parent) { mkdir(parent, 0o755) }
        try HostPaths.check(parent)
        let base = Self.folderName(name)
        var path: String?
        for number in 1...99 {
            let candidate = parent + "/" + (number == 1 ? base : "\(base) \(number)")
            guard !HostPaths.exists(candidate), !HostPaths.exists(candidate + "-worktrees") else { continue }
            if mkdir(candidate, 0o755) == 0 { path = candidate; break }
        }
        guard let path else { throw ServerFailure.git(message: "Couldn’t find a free folder for \(base) in ~/\(Self.workspacesFolder).") }
        var initial = "main"
        if let branch, await git.succeeds(["check-ref-format", "--branch", branch], in: parent) { initial = branch }
        _ = try await git.data(["init", "--quiet", "--initial-branch=" + initial], in: path)
        let exclude = path + "/.git/info/exclude"
        let existing = (try? String(contentsOfFile: exclude, encoding: .utf8)) ?? ""
        try Data((existing + (existing.isEmpty || existing.hasSuffix("\n") ? "" : "\n") + "/.pre/\n").utf8)
            .write(to: URL(fileURLWithPath: exclude))
        try RuntimeDirectory.ensurePrivate(base: path, components: [".pre"], uid: uid, verifyBase: true)
        try save(Metadata(workspace: workspace.value, created: Self.now()), checkout: path)
        var registry = try HostRegistry.load(home: home)
        // A checkout made after the old one went away still knows where the old one's worktrees are.
        let previous = registry.entry(for: workspace)
        registry.register(.init(path: path, git: try HostPaths.check(path + "/.git"), workspace: workspace.value,
                                worktreeParent: previous?.worktreeParent, worktrees: previous?.worktrees))
        try registry.save(home: home, uid: uid)
        return path
    }

    /// A single folder name from a client's project name.
    static func folderName(_ name: String) -> String {
        var cleaned = String(name.unicodeScalars.map { $0 == "/" || $0 == ":" || $0.properties.generalCategory == .control ? "-" : Character($0) })
        cleaned = cleaned.trimmingCharacters(in: .whitespaces)
        while cleaned.hasPrefix(".") || cleaned.hasPrefix("-") { cleaned.removeFirst() }
        cleaned = String(cleaned.prefix(80)).trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "Project" : cleaned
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

    /// Import a finished upload (or nothing, when the checkout already holds the baseline),
    /// check the baseline's shape and keep it under `refs/pre/snapshots/<snapshot>`. Makes the
    /// checkout on the first transfer and, while it's still empty, checks out the client's
    /// branch there. The upload is removed either way.
    func importSnapshot(_ transfer: UUID, baseline: GitBaseline, size: Int, name: String,
                        in workspace: Identity<Workspace>, keeping active: Set<UUID>) async throws -> HostProject {
        let file = try incoming(workspace, transfer)
        defer { unlink(file) }
        return try await mapped {
            var info = stat()
            let uploaded = lstat(file, &info) == 0
            let existing = try self.checkout(workspace)
            guard uploaded || existing != nil else { throw ServerFailure.invalidRequest(message: "unknown transfer") }
            let checkout: String
            if let existing { checkout = existing } else { checkout = try await provision(workspace, name: name, branch: baseline.branch) }
            do {
                return try await importBaseline(file, uploaded: uploaded, info: info, baseline: baseline, size: size,
                                                checkout: checkout, workspace: workspace, keeping: active,
                                                created: existing == nil)
            } catch {
                // A first transfer that fails leaves no empty checkout behind.
                if existing == nil { try? unprovision(checkout) }
                throw error
            }
        }
    }

    private func importBaseline(_ file: String, uploaded: Bool, info: stat, baseline: GitBaseline, size: Int, checkout: String,
                                workspace: Identity<Workspace>, keeping active: Set<UUID>, created: Bool) async throws -> HostProject {
        if uploaded {
            guard info.st_mode & S_IFMT == S_IFREG, Int(info.st_size) == size else {
                throw ServerFailure.git(message: "The transfer arrived incomplete. Send it again.")
            }
            _ = try await git.data(["bundle", "verify", "--quiet", file], in: checkout)
            let listed = try await git.text(["bundle", "unbundle", file], in: checkout)
            guard listed.split(separator: "\n").contains(where: { $0.hasPrefix(baseline.snapshot.value + " ") }) else {
                throw ServerFailure.git(message: "The transfer doesn’t contain \(baseline.snapshot.value.prefix(9)).")
            }
        } else {
            guard await git.succeeds(["cat-file", "-e", baseline.snapshot.value + "^{commit}"], in: checkout) else {
                throw ServerFailure.invalidRequest(message: "unknown transfer")
            }
        }
        let (index, head) = try await GitBaselines.read(baseline.snapshot, in: checkout, git: git)
        guard index == baseline.index, head == baseline.head else {
            throw ServerFailure.git(message: "The transfer doesn’t match the approved baseline.")
        }
        _ = try await git.data(["update-ref", GitBaseline.snapshotRef(baseline.snapshot), baseline.snapshot.value], in: checkout)
        try await startBranch(checkout, baseline: baseline)
        try noteUse(of: baseline.snapshot, checkout: checkout)
        await expire(checkout: checkout, workspace: workspace, keeping: active)
        return HostProject(path: checkout, created: created)
    }

    /// Remove a checkout this transfer just made, and its registration.
    private func unprovision(_ checkout: String) throws {
        var registry = try HostRegistry.load(home: home)
        registry.projects.removeAll { $0.path == checkout }
        try registry.save(home: home, uid: uid)
        try FileManager.default.removeItem(atPath: checkout)
    }

    /// Check out the client's branch in a checkout that has no branch, commit or files yet.
    /// After that the checkout belongs to whoever uses it on the host; transfers never touch it.
    private func startBranch(_ checkout: String, baseline: GitBaseline) async throws {
        guard let head = baseline.head, let branch = baseline.branch,
              !(await git.succeeds(["rev-parse", "--verify", "--quiet", "HEAD"], in: checkout)),
              try await git.text(["for-each-ref", "refs/heads/"], in: checkout).isEmpty,
              try FileManager.default.contentsOfDirectory(atPath: checkout).allSatisfy({ $0 == ".git" || $0 == ".pre" }),
              await git.succeeds(["check-ref-format", "--branch", branch], in: checkout) else { return }
        _ = try await git.data(["update-ref", "refs/heads/" + branch, head.value], in: checkout)
        _ = try await git.data(["symbolic-ref", "HEAD", "refs/heads/" + branch], in: checkout)
        _ = try await git.data(["read-tree", "--reset", "-u", "HEAD"], in: checkout)
    }

    // MARK: Worktrees and results

    /// The managed worktrees of `workspace`: the shared manager over its registered folders.
    func manager(_ workspace: Identity<Workspace>) throws -> ManagedWorktrees {
        let checkout = try requireCheckout(workspace)
        let entry = try HostRegistry.load(home: home).entry(for: workspace)
        return ManagedWorktrees(project: workspace.value, checkout: checkout, containers: entry?.worktrees ?? [], git: git)
    }

    /// Where a new worktree goes: the project's own folder inside its chosen parent (or beside
    /// the checkout), created privately and remembered in the registry before anything is in it.
    private func container(_ workspace: Identity<Workspace>) throws -> String {
        let checkout = try requireCheckout(workspace)
        var registry = try HostRegistry.load(home: home)
        guard var entry = registry.entry(for: workspace) else { throw HostPaths.refused }
        let parent = entry.worktreeParent ?? (checkout as NSString).deletingLastPathComponent
        let name = (checkout as NSString).lastPathComponent
        try HostPaths.check(parent)
        try RuntimeDirectory.ensurePrivate(base: parent, components: [name + "-worktrees", ".pre"], uid: uid, verifyBase: true)
        let container = ManagedWorktrees.container(in: parent, projectName: name)
        if entry.worktrees?.first != container {
            entry.worktrees = [container] + (entry.worktrees ?? []).filter { $0 != container }
            registry.register(entry)
            try registry.save(home: home, uid: uid)
        }
        return container
    }

    /// Put this project's new managed worktrees in `parent`, or beside its checkout when nil.
    func setWorktreeParent(_ parent: String?, for workspace: Identity<Workspace>) throws {
        if let parent { try HostPaths.check(parent) }
        var registry = try HostRegistry.load(home: home)
        guard var entry = registry.entry(for: workspace) else { throw HostPaths.refused }
        entry.worktreeParent = parent
        registry.register(entry)
        try registry.save(home: home, uid: uid)
    }

    /// Projects clients sent here, by checkout path.
    func projects() throws -> [(path: String, workspace: Identity<Workspace>)] {
        try HostRegistry.load(home: home).projects.compactMap { entry in entry.workspace.map { (entry.path, Identity($0)) } }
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

    /// Rebuild an imported baseline in a new detached worktree and verify it.
    func prepare(_ worktree: Worktree, snapshot: CommitID) async throws -> PreparedWorktree {
        try await mapped {
            PreparedWorktree(worktree: worktree, path: try await make(worktree, snapshot: snapshot, branch: nil, sync: nil).path)
        }
    }

    private func make(_ worktree: Worktree, snapshot: CommitID, branch: String?, sync: RunWorktree.Sync?) async throws -> RunWorktree {
        let checkout = try requireCheckout(worktree.workspace)
        let baseline = try await baseline(snapshot, branch: branch, in: checkout)
        let id = Self.worktreeID(worktree)
        let path = try container(worktree.workspace) + "/" + id
        guard !HostPaths.exists(path), !HostPaths.exists(path + ".json") else { throw ServerFailure.worktreeInUse }
        try await GitBaselines.checkOut(snapshot, from: checkout, at: path, unbornBranch: ManagedWorktrees.standInBranch(id),
                                        lockReason: "Pre execution worktree \(id)", git: git)
        let record = RunWorktree(id: id, project: worktree.workspace.value, path: path, baseline: baseline,
                                 created: ManagedWorktrees.now(), label: (checkout as NSString).lastPathComponent, sync: sync)
        try manager(worktree.workspace).add(record)
        try noteUse(of: snapshot, checkout: checkout)
        return record
    }

    // MARK: Synced folder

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
            guard let record = manager.syncedFolder else {
                let made = try await make(Worktree(workspace: workspace, host: host), snapshot: snapshot, branch: branch, sync: .init())
                return SyncedFolder(worktree: try worktree(made, host: host), path: made.path, baseline: snapshot)
            }
            // Held so nothing removes the folder meanwhile. Shells and tasks share it.
            guard let lease = WorktreeLease.take(on: record.path) else { throw ManagedWorktreeError.inUse(record.id) }
            defer { withExtendedLifetime(lease) {} }
            try await manager.verify(record)
            let target = try await baseline(snapshot, branch: branch, in: checkout)
            let standIn = ManagedWorktrees.standInBranch(record.id)
            let place = try worktree(record, host: host)
            func paused(_ changes: HostChanges) -> SyncedFolder {
                SyncedFolder(worktree: place, path: record.path, baseline: record.baseline.snapshot, changes: changes, isPaused: true)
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
                if kept.changes.needsWholeReplacement || (!kept.conflicts.isEmpty && moved) { return paused(kept.changes) }
            }

            let agreed = try await GitBaselines.agreed(target, keeping: kept?.conflicts ?? [], from: record.baseline, in: record.path, git: git)
            if agreed != target {
                _ = try await git.data(["update-ref", GitBaseline.snapshotRef(agreed.snapshot), agreed.snapshot.value], in: checkout)
                try noteUse(of: agreed.snapshot, checkout: checkout)
            }
            try manager.update(record.id) { $0.sync?.pending = target }
            let updated = try await GitBaselines.update(record.path, from: state, to: target, keeping: kept?.paths ?? [],
                                                          wrote: [record.baseline] + [record.sync?.pending].compactMap { $0 }, unbornBranch: standIn, git: git)
            try manager.update(record.id) {
                $0.baseline = agreed
                $0.sync = .init()
            }
            try noteUse(of: snapshot, checkout: checkout)
            return SyncedFolder(worktree: place, path: record.path, baseline: snapshot, updated: updated, changes: kept?.changes,
                                hostPaths: kept?.paths.sorted() ?? [])
        }
    }

    /// What's checked out in a folder on this host, or nil when it isn't a repository.
    func branch(of directory: String) async -> String? {
        if let name = try? await git.text(["symbolic-ref", "--quiet", "--short", "HEAD"], in: directory) { return name }
        return try? await git.text(["rev-parse", "--short", "HEAD"], in: directory)
    }

    /// Capture a live worktree's current state as a private snapshot commit without touching its
    /// HEAD, index, or working files (for explicit builds in an existing agent/terminal worktree).
    func captureStartingState(at path: String, in workspace: Identity<Workspace>) async throws -> CommitID {
        try await mapped {
            let checkout = try requireCheckout(workspace)
            let head = try? CommitID(try await git.text(["rev-parse", "--verify", "--quiet", "HEAD^{commit}"], in: path))
            let trees = try await GitBaselines.trees(at: path, head: head, untracked: .all, git: git)
            let baseline = try await GitBaselines.commit(index: trees.index, working: trees.working, head: head,
                                                         branch: nil, in: path, git: git)
            _ = try await git.data(["update-ref", GitBaseline.snapshotRef(baseline.snapshot), baseline.snapshot.value], in: checkout)
            try noteUse(of: baseline.snapshot, checkout: checkout)
            return baseline.snapshot
        }
    }

    /// Lease the worktree for `run` and note the run in its record, before the run starts.
    /// Refused once the worktree was removed or promoted, on this connection or from a shell.
    func begin(_ run: ProcessRunID, label: String, in worktree: Worktree) throws -> WorktreeLease {
        do {
            return try manager(worktree.workspace).begin(run, label: label, in: Self.worktreeID(worktree))
        } catch is ManagedWorktreeError { throw ServerFailure.notPrepared }
    }

    /// The worktree's folder, once Git confirms it's this workspace's own managed copy.
    func verifiedPath(_ worktree: Worktree) async throws -> String {
        try await mapped {
            let manager = try manager(worktree.workspace), id = Self.worktreeID(worktree)
            guard let record = manager.record(id) else { throw ManagedWorktreeError.unknown(id) }
            try await manager.verify(record)
            return record.path
        }
    }

    /// The run is over: note it, and keep its worktree for review if anything changed there or
    /// that can't be told.
    func end(_ run: ProcessRunID, in worktree: Worktree) async {
        guard let manager = try? manager(worktree.workspace) else { return }
        let id = Self.worktreeID(worktree)
        manager.end(run, in: id)
        guard let record = manager.record(id) else { return }
        // Changes in the synced folder show up at the next sync.
        guard record.sync == nil else { return await manager.trimRuns(in: id) }
        let changed = try? await manager.changedFiles(in: record)
        if changed?.isEmpty != true { _ = try? manager.update(id) { $0.awaitingReview = true } }
    }

    func worktrees(_ workspace: Identity<Workspace>) async throws -> [ManagedWorktreeStatus] {
        guard try checkout(workspace) != nil else { return [] }
        return try await manager(workspace).statuses()
    }

    func keep(_ id: String, _ keep: Bool, in workspace: Identity<Workspace>) async throws {
        try await mapped {
            // It's never cleaned up by itself.
            if try manager(workspace).record(id)?.sync != nil { return }
            _ = try manager(workspace).update(id) { record in
                record.kept = keep
                if !keep { record.openedOutside = false }
            }
        }
    }

    func remove(_ id: String, discardingChanges: Bool, in workspace: Identity<Workspace>) async throws {
        try await mapped { try await manager(workspace).remove(id, discardingChanges: discardingChanges) }
    }

    func promote(_ id: String, branch: String, base: CommitID?, in workspace: Identity<Workspace>) async throws -> String {
        try await mapped { try await manager(workspace).promote(id, branch: branch, base: base) }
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

    func bundle(result: CommitID, run: ProcessRunID, snapshot: CommitID, in workspace: Identity<Workspace>) async throws -> Data {
        try await mapped {
            let checkout = try requireCheckout(workspace)
            let path = try incoming(workspace, UUID())
            defer { unlink(path) }
            _ = try await git.data(["bundle", "create", "--quiet", path, "refs/pre/results/\(run)", "^" + snapshot.value], in: checkout)
            return try Data(contentsOf: URL(fileURLWithPath: path))
        }
    }

    // MARK: Expiry

    /// Drop stalled uploads, worktrees prepared but never used (unless this owner still holds
    /// them) and baselines nothing uses any more. Worktrees that ran, and the baselines and
    /// results they need, stay for review.
    func expire(checkout: String, workspace: Identity<Workspace>, keeping active: Set<UUID>, now: Date = Date()) async {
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
        guard var metadata = metadata(checkout), metadata.workspace == workspace.value,
              let manager = try? manager(workspace) else { return }
        for record in manager.records() where record.sync == nil && record.uses.isEmpty && !active.contains(where: { $0.uuidString.lowercased() == record.id })
            && record.created < now.addingTimeInterval(-Self.idleWorktreeLifetime) {
            // Refuses anything leased, kept, open elsewhere, awaiting review or changed.
            try? await manager.remove(record.id, discardingChanges: false)
        }
        // A record that can't be read may need any baseline.
        guard var used = manager.neededSnapshots() else { return }
        let results = (try? await git.text(["for-each-ref", "--format=%(objectname)^", "refs/pre/results/"], in: checkout)) ?? ""
        for line in results.split(separator: "\n") {
            if let parent = try? await git.text(["rev-parse", String(line)], in: checkout) { used.insert(parent) }
        }
        let refs = (try? await git.text(["for-each-ref", "--format=%(objectname)", "refs/pre/snapshots/"], in: checkout)) ?? ""
        for snapshot in refs.split(separator: "\n").map(String.init) where !used.contains(snapshot) {
            if let last = metadata.snapshots[snapshot], last > now.addingTimeInterval(-Self.snapshotLifetime) { continue }
            _ = try? await git.data(["update-ref", "-d", "refs/pre/snapshots/\(snapshot)"], in: checkout)
            metadata.snapshots[snapshot] = nil
        }
        try? save(metadata, checkout: checkout)
    }

    // MARK: Records

    private func metadata(_ checkout: String) -> Metadata? {
        try? Self.decoder.decode(Metadata.self, from: Data(contentsOf: URL(fileURLWithPath: checkout + "/.pre/execution.json")))
    }

    private func save(_ metadata: Metadata, checkout: String) throws {
        try HostPaths.writePrivate(Self.encoder.encode(metadata), to: checkout + "/.pre/execution.json")
    }

    private func noteUse(of snapshot: CommitID, checkout: String) throws {
        guard var metadata = metadata(checkout) else { return }
        metadata.snapshots[snapshot.value] = Self.now()
        try save(metadata, checkout: checkout)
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

    func changes(_ id: String, run: ProcessRunID?, in workspace: Identity<Workspace>) async throws -> WorktreeChanges {
        try await mapped { try await manager(workspace).changes(id, run: run) }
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
