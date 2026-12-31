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
/// repository, made the first time it sends a commit. It has no files of its own: branches' worktrees are its
/// linked worktrees, in the folder the person chose. Private refs keep captures and results out of branch lists and pushes.
///
///     ~/.pre/projects/<workspace>/repository/                objects and refs
///     ~/.pre/projects/<workspace>/project.json               `Metadata`
///     ~/.pre/projects/<workspace>/branches/<id>.json         each worktree's record (`BranchWorktreeManager`)
///     ~/.pre/worktrees.json                                  where new projects' folders go
///     <project folder>/<branch>/                             the worktrees, on `refs/heads/<branch>`
///     ~/.pre/server/transfers/<workspace>/<transfer>.bundle  an upload in progress
///     refs/pre/snapshots/<commit>, refs/pre/results/<run>, refs/pre/commits/<commit>
///
/// Clients name commits, branches and transfers, and two kinds of path: the folder new projects go in, and a project's own.
@MainActor
final class ProjectStore {
    let home: String
    let uid: uid_t
    private let git: GitRunner
    /// Largest accepted bundle, so a client can't fill the disk through one transfer.
    static let maxTransfer = 2 * 1024 * 1024 * 1024
    /// How long an unused commit and a stalled upload are kept.
    static let snapshotLifetime: TimeInterval = 7 * 24 * 3600
    static let uploadLifetime: TimeInterval = 24 * 3600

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
        var created: Date
        /// When each commit was last imported or captured, by commit.
        var snapshots: [String: Date] = [:]
        /// Where its worktrees go, and what other devices know the project by. Unset until a device chose the folder.
        var folder: String?
        var initialCommit: CommitID?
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

    private func provision(_ workspace: Identity<Workspace>) async throws -> String {
        let project = projectFolder(workspace), path = project + "/repository"
        try RuntimeDirectory.ensurePrivate(base: home, components: Self.components(workspace) + ["repository"], uid: uid, verifyBase: true)
        // Its own HEAD never takes a branch name someone may want in a worktree.
        _ = try await git.data(["init", "--quiet", "--initial-branch=pre/storage"], in: path)
        try save(Metadata(workspace: workspace.value, created: Self.now()), workspace)
        return path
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

    /// Import a finished upload (or nothing, when the repository already holds the commit), and keep the commit with its history
    /// for worktrees to be at. Makes the repository on the first transfer. The upload is removed either way.
    func importCommit(_ transfer: UUID, commit: CommitID, size: Int, in workspace: Identity<Workspace>) async throws -> HostProject {
        let file = try incoming(workspace, transfer)
        defer { unlink(file) }
        return try await mapped {
            var info = stat()
            let uploaded = lstat(file, &info) == 0
            let existing = try self.checkout(workspace)
            guard uploaded || existing != nil else { throw ServerFailure.invalidRequest(message: "unknown transfer") }
            let checkout = if let existing { existing } else { try await provision(workspace) }
            do {
                try await receive(file, uploaded: uploaded, info: info, tip: commit, size: size, checkout: checkout)
                _ = try await git.data(["update-ref", Self.commitRef(commit), commit.value], in: checkout)
                try noteUse(of: commit, workspace)
                await expire(checkout: checkout, workspace: workspace)
                return HostProject(path: checkout, created: existing == nil)
            } catch {
                // A first transfer that fails leaves nothing behind.
                if existing == nil { try? FileManager.default.removeItem(atPath: projectFolder(workspace)) }
                throw error
            }
        }
    }

    private static func commitRef(_ commit: CommitID) -> String { "refs/pre/commits/\(commit)" }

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

    /// Hold a worktree for something that runs in it.
    func lease(_ worktree: Worktree) -> WorktreeLease? { (try? branches(worktree.workspace))?.lease(on: Self.worktreeID(worktree)) }

    static func worktreeID(_ worktree: Worktree) -> String { worktree.id.value.uuidString.lowercased() }

    /// With as many of the files hooks added as a client shows.
    private static func listing(_ result: HostCommitResult) -> HostCommitResult {
        guard var additions = result.additions else { return result }
        additions.files = Array(additions.files.prefix(HookAdditions.listed))
        return HostCommitResult(commit: result.commit, additions: additions)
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

    /// Run `body` with the workspace's manager, and its failures as replies.
    func inBranches<T>(of workspace: Identity<Workspace>, _ body: (BranchWorktreeManager) async throws -> T) async throws -> T {
        try await mapped { try await body(try branches(workspace)) }
    }

    func ensureBranch(_ branch: String, at commit: CommitID, checkout: WorkspaceCheckout? = nil, isBusy: @Sendable (String) async -> Bool,
                      in workspace: Identity<Workspace>) async throws -> EnsuredBranchWorktree {
        try RuntimeDirectory.ensurePrivate(base: home, components: Self.components(workspace) + ["branches"], uid: uid, verifyBase: true)
        return try await inBranches(of: workspace) {
            try await $0.ensure(branch, at: commit, workspace: checkout, isBusy: isBusy) { try await self.branchFolder(workspace) }
        }
    }

    /// `requested` as a full path, once worktrees can go there.
    private func usableFolder(_ requested: String) async throws -> String {
        func refuse(_ problem: String) -> ServerFailure { .folderUnavailable(message: problem) }
        guard let folder = resolve(requested) else { throw refuse("Enter a full path, such as ~/worktrees.") }
        guard folder != "/" else { throw refuse("Choose a folder inside your home folder or another disk.") }
        guard folder != home + "/.pre", !folder.hasPrefix(home + "/.pre/") else { throw refuse("Pre keeps its own files in ~/.pre. Choose another folder.") }
        var parent = folder
        while !HostPaths.exists(parent) { parent = (parent as NSString).deletingLastPathComponent }
        guard WorktreeFiles.isDirectory(parent) else { throw refuse("\(parent) isn’t a folder.") }
        guard access(parent, W_OK | X_OK) == 0 else { throw refuse("Your account can’t write in \(parent).") }
        if let top = try? await git.text(["rev-parse", "--show-toplevel"], in: parent), let repository = WorktreeFiles.canonical(top), repository != home {
            throw refuse("\(requested) is inside the Git repository \(repository). Choose a folder outside it.")
        }
        return folder
    }

    /// Where this project's next worktree goes. Checked each time, as its disk may be gone.
    private func branchFolder(_ workspace: Identity<Workspace>) async throws -> String {
        guard let folder = metadata(workspace)?.folder else { throw ServerFailure.folderUnavailable(message: "Choose where this project’s worktrees go.") }
        return try await usableFolder(folder)
    }

    // MARK: Where worktrees go

    /// `~/.pre/worktrees.json`: this account's choice for every device.
    private struct Location: Codable { var location: String }
    private var locationPath: String { home + "/.pre/worktrees.json" }

    private func shown(_ path: String) -> String { path == home ? "~" : path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path }

    func places() throws -> HostWorktreePlaces {
        var location = "~/worktrees"
        if HostPaths.exists(locationPath) {
            do {
                try HostPaths.check(locationPath, directory: false)
                location = try Self.decoder.decode(Location.self, from: Data(contentsOf: URL(fileURLWithPath: locationPath))).location
            } catch { throw ServerFailure.git(message: "Pre can’t read \(locationPath) on the host. Repair or move it away, then try again.") }
        }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: home + "/.pre/projects")) ?? []
        let projects = names.compactMap { name -> HostProjectPlace? in
            guard let id = UUID(uuidString: name), let data = metadata(Identity(id)), let folder = data.folder, let initial = data.initialCommit else { return nil }
            return HostProjectPlace(id: Identity(id), folder: folder, initialCommit: initial)
        }
        return HostWorktreePlaces(location: location, projects: projects.sorted { $0.folder < $1.folder })
    }

    func setLocation(_ requested: String) async throws {
        let location = try await usableFolder(requested)
        try await mapped {
            try RuntimeDirectory.ensurePrivate(base: home, components: [".pre"], uid: uid, verifyBase: true)
            try HostPaths.writePrivate(Self.encoder.encode(Location(location: shown(location))), to: locationPath)
        }
    }

    /// Two projects never share a folder, or their branches' folders would mix.
    func setFolder(_ requested: String, initialCommit: CommitID?, of workspace: Identity<Workspace>) async throws {
        let path = try await usableFolder(requested), folder = shown(path)
        guard path != home else { throw ServerFailure.folderUnavailable(message: "Choose a folder inside your home folder.") }
        func checkUnused() throws {
            if try places().projects.contains(where: { $0.id != workspace && $0.folder == folder }) {
                throw ServerFailure.folderUnavailable(message: "Another project’s worktrees go in \(folder). Choose another folder.")
            }
        }
        try checkUnused()
        try await mapped {
            if try checkout(workspace) == nil { _ = try await provision(workspace) }
            // Another device may have taken it meanwhile. Nothing waits from here on.
            try checkUnused()
            guard var data = metadata(workspace) else { throw ServerFailure.git(message: "Pre can’t read this project’s record on the host.") }
            data.folder = folder
            data.initialCommit = data.initialCommit ?? initialCommit
            try save(data, workspace)
        }
    }

    func branchStatuses(_ workspace: Identity<Workspace>) async throws -> [BranchWorktreeStatus] {
        guard try checkout(workspace) != nil else { return [] }
        return try await inBranches(of: workspace) { try await $0.statuses() }
    }

    func commitBranch(_ branch: String, revision: CommitID, leavingOut: Set<String>, amending: CommitID?, message: String, author: GitIdentity, signingOff: Bool, skippingHooks: Bool,
                      environment: [String: String], run: AccountCommit, in workspace: Identity<Workspace>) async throws -> HostCommitResult {
        try await inBranches(of: workspace) {
            Self.listing(try await $0.commit(branch, revision: revision, leavingOut: leavingOut, amending: amending, message: message, author: author, signingOff: signingOff, skippingHooks: skippingHooks,
                                             environment: environment, run: run))
        }
    }

    /// A bundle of `commit` and its history without what's reachable from those of `haves` the host has too, open to
    /// read and gone once closed. It needs only Git's own branch, so commits can be saved even when a record is lost.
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

    /// Where a branch's worktree is.
    func folder(of branch: String, in workspace: Identity<Workspace>) async throws -> String {
        try await inBranches(of: workspace) { manager in
            guard let id = try await manager.id(of: branch) else { throw ServerFailure.notPrepared }
            return try await manager.verifiedPath(id)
        }
    }

    /// Capture a live worktree's files as a private snapshot commit without touching its HEAD, index or working files. The
    /// staged state isn't needed to compare files, and can't be read while a merge has conflicts, which can be what a run is for.
    func captureFiles(at path: String, in workspace: Identity<Workspace>) async throws -> CommitID {
        try await mapped {
            let checkout = try requireCheckout(workspace)
            let head = try? CommitID(try await git.text(["rev-parse", "--verify", "--quiet", "HEAD^{commit}"], in: path))
            let tree = try await GitBaselines.workingTree(at: path, head: head, git: git)
            let snapshot = try await GitBaselines.commit(index: tree, working: tree, head: head, branch: nil, in: path, git: git).snapshot
            _ = try await git.data(["update-ref", GitBaseline.snapshotRef(snapshot), snapshot.value], in: checkout)
            try noteUse(of: snapshot, workspace)
            return snapshot
        }
    }

    /// Lease the worktree for `run` and note the run in its record, before the run starts.
    /// Refused once the worktree was removed.
    func begin(_ run: ProcessRunID, label: String, in worktree: Worktree) throws -> WorktreeLease {
        do { return try branches(worktree.workspace).begin(run, label: label, in: Self.worktreeID(worktree)) } catch is ManagedWorktreeError { throw ServerFailure.notPrepared }
    }

    /// The worktree's folder, once Git confirms it's this workspace's own managed copy.
    func verifiedPath(_ worktree: Worktree) async throws -> String {
        try await inBranches(of: worktree.workspace) { try await $0.verifiedPath(Self.worktreeID(worktree)) }
    }

    /// The run is over: note it.
    func end(_ run: ProcessRunID, in worktree: Worktree) async {
        try? await branches(worktree.workspace).end(run, in: Self.worktreeID(worktree))
    }

    /// Record the worktree's files, including new and deleted ones but not ignored ones or
    /// `.pre/`, as a commit on top of the snapshot. The worktree's own index isn't changed.
    func capture(checkout path: String, snapshot: CommitID, run: ProcessRunID, in workspace: Identity<Workspace>) async throws -> CommitID {
        try await mapped {
            let checkout = try requireCheckout(workspace)
            let head = try? CommitID(try await git.text(["rev-parse", "--verify", "--quiet", "HEAD^{commit}"], in: path))
            let tree = try await GitBaselines.workingTree(at: path, head: head, git: git)
            let commit = try CommitID(try await git.text(["commit-tree", tree, "-p", snapshot.value, "-m", "Pre result \(run)"], in: path))
            _ = try await git.data(["update-ref", "refs/pre/results/\(run)", commit.value], in: checkout)
            return commit
        }
    }

    // MARK: Expiry

    /// Drop stalled uploads and commits nothing uses any more. Results and the captures they started from stay with their worktree's record.
    func expire(checkout: String, workspace: Identity<Workspace>, now: Date = Date()) async {
        if let folder = try? transfers(workspace), let names = try? FileManager.default.contentsOfDirectory(atPath: folder) {
            for name in names {
                let path = folder + "/" + name
                var info = stat()
                if lstat(path, &info) == 0, Double(info.st_mtimespec_seconds) < now.timeIntervalSince1970 - Self.uploadLifetime {
                    unlink(path)
                }
            }
        }
        // Without the project's own metadata nothing here can be told apart, so nothing goes.
        // A record that can't be read may need any commit.
        guard let metadata = metadata(workspace), metadata.workspace == workspace.value,
              var used = try? branches(workspace).neededCommits() else { return }
        let results = (try? await git.text(["for-each-ref", "--format=%(objectname)^", "refs/pre/results/"], in: checkout)) ?? ""
        for line in results.split(separator: "\n") {
            if let parent = try? await git.text(["rev-parse", String(line)], in: checkout) { used.insert(parent) }
        }
        let refs = (try? await git.text(["for-each-ref", "--format=%(refname)", "refs/pre/snapshots/", "refs/pre/commits/"], in: checkout)) ?? ""
        var gone: [String] = []
        for ref in refs.split(separator: "\n").map(String.init) {
            let commit = (ref as NSString).lastPathComponent
            if used.contains(commit) { continue }
            if let last = metadata.snapshots[commit], last > now.addingTimeInterval(-Self.snapshotLifetime) { continue }
            _ = try? await git.data(["update-ref", "-d", ref], in: checkout)
            gone.append(commit)
        }
        // Read again, as the record may have changed while Git ran.
        guard !gone.isEmpty, var latest = self.metadata(workspace) else { return }
        for commit in gone { latest.snapshots[commit] = nil }
        try? save(latest, workspace)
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

    func runChanges(_ run: ProcessRunID, in id: String, after cursor: WorktreeChanges.Cursor?, _ workspace: Identity<Workspace>) async throws -> WorktreeChanges {
        try await inBranches(of: workspace) { try await $0.runChanges(run, in: id, after: cursor) }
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
