#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation
import PreCore

/// The worktrees a host has for one project: at most one for each of the client's branches, on `refs/heads/<branch>`.
///
/// `git worktree list` decides which folder holds a branch. Pre's record only adds what Git doesn't know: that Pre made
/// the folder, the ID runs use, and those runs. A folder without a readable record is named and left alone. Nothing is ever
/// made beside it, taken over or deleted.
public struct BranchWorktreeManager: Sendable {
    /// `<container>/<id>.json`, with the lease beside it in `<id>.lock`.
    struct Record: Codable, Equatable, Sendable {
        let id: String
        let project: UUID
        /// The last branch checked out by Pre.
        var branch: String
        let path: String
        let created: Date
        /// Runs that worked here, oldest first.
        var uses: [WorktreeUse] = []
        var hookAdditions: HookAdditions?
        /// The commit Pre is merging there. Nothing was uncommitted when it started.
        var merging: CommitID?
    }

    public let project: UUID
    /// The repository, for Git commands.
    public let checkout: String
    public let container: String
    let git: GitRunner

    public init(project: UUID, checkout: String, container: String, git: GitRunner) {
        self.project = project
        self.checkout = checkout
        self.container = container
        self.git = git
    }

    // MARK: Records

    private static func isID(_ id: String) -> Bool {
        (8...36).contains(id.utf8.count) && id.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) || $0 == 0x2D }
    }

    private static func now() -> Date { Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down)) }

    private func state(_ id: String) -> String { container + "/" + id }

    private func recordNames() throws -> [String] {
        guard WorktreeFiles.exists(container) else { return [] }
        return try FileManager.default.contentsOfDirectory(atPath: container).filter { $0.hasSuffix(".json") }.map { String($0.dropLast(5)) }
    }

    private func read(_ id: String) -> Record? {
        guard Self.isID(id), WorktreeFiles.isRegular(state(id) + ".json"),
              let data = try? Data(contentsOf: URL(fileURLWithPath: state(id) + ".json")),
              let record = try? Self.decoder.decode(Record.self, from: data), record.id == id, record.project == project else { return nil }
        return record
    }

    /// The readable records, and whether there are others.
    private func records() throws -> (readable: [Record], hasUnreadable: Bool) {
        let names = try recordNames(), readable = names.compactMap(read)
        return (readable, readable.count < names.count)
    }

    private func write(_ record: Record) throws {
        try Self.encoder.encode(record).write(to: URL(fileURLWithPath: state(record.id) + ".json"), options: .atomic)
        chmod(state(record.id) + ".json", 0o600)
    }

    @discardableResult
    private func update(_ id: String, _ change: (inout Record) -> Void) throws -> Record {
        let lock = open(container + "/records.lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw ManagedWorktreeError.refused("Couldn’t lock the record of worktree \(id).") }
        defer { close(lock) }
        while flock(lock, LOCK_EX) != 0 { guard errno == EINTR else { throw ManagedWorktreeError.refused("Couldn’t lock the record of worktree \(id).") } }
        guard var record = read(id) else { throw ManagedWorktreeError.unknown(id) }
        change(&record)
        try write(record)
        return record
    }

    private func forget(_ record: Record) async {
        await dropResults(of: record.uses.map(\.run))
        unlink(state(record.id) + ".json")
        unlink(state(record.id) + ".lock")
    }

    private func dropResults(of runs: [ProcessRunID]) async {
        for run in runs { _ = try? await git.data(["update-ref", "-d", "refs/pre/results/\(run)"], in: checkout) }
    }

    /// Commits only the records need, or nil when any can't be read.
    public func neededCommits() -> Set<String>? {
        guard let (records, hasUnreadable) = try? records(), !hasUnreadable else { return nil }
        return Set(records.compactMap { $0.merging?.value })
    }

    // MARK: Finding

    private struct Holder {
        let path: String
        /// nil with no branch checked out, also during a rebase.
        let branch: String?
    }

    /// The linked worktrees in Git's list. A list that can't be read is an error, never an empty one.
    private func holders() async throws -> [Holder] {
        var all: [Holder] = [], path: String?, branch: String?
        // Fields end with a NUL, and each worktree with an empty field.
        for field in try await git.data(["worktree", "list", "--porcelain", "-z"], in: checkout).split(separator: 0, omittingEmptySubsequences: false) {
            let field = String(decoding: field, as: UTF8.self)
            if field.isEmpty {
                if let path { all.append(Holder(path: path, branch: branch)) }
                (path, branch) = (nil, nil)
            } else if field.hasPrefix("worktree ") {
                path = String(field.dropFirst("worktree ".count))
            } else if field.hasPrefix("branch refs/heads/") {
                branch = String(field.dropFirst("branch refs/heads/".count))
            }
        }
        // The first one is the repository itself, which has no files.
        return Array(all.dropFirst())
    }

    private static func isSame(_ a: String, _ b: String) -> Bool { a == b || (WorktreeFiles.canonical(a).map { $0 == WorktreeFiles.canonical(b) } ?? false) }

    private func folder(_ path: String) -> WorktreeFolder { WorktreeFolder(path: path, git: git) }

    /// Why the folder that holds `branch` is left alone, or its record.
    private func record(of holder: Holder, holding branch: String, in records: (readable: [Record], hasUnreadable: Bool)) async -> Result<Record, ManagedWorktreeError> {
        func refused(_ why: String) -> Result<Record, ManagedWorktreeError> {
            .failure(.refused("“\(branch)” is already checked out on the host in \(holder.path), but \(why) Pre left that folder as it is. To let Pre make a new one, save what you need from it, then move or delete it on the host."))
        }
        guard let record = records.readable.first(where: { Self.isSame($0.path, holder.path) }) else {
            return refused(records.hasUnreadable ? "Pre can’t read its record of that folder." : "Pre has no record of that folder.")
        }
        guard await folder(holder.path).isWorktree(of: checkout) else { return refused("Pre can’t confirm it made that folder.") }
        return .success(record)
    }

    /// The worktree on `branch`, or nil when there's none and one can be made. Throws, naming the folder, when there is one Pre can't use.
    private func find(_ branch: String) async throws -> Record? {
        let holders = try await holders(), records = try records()
        if let holder = holders.first(where: { $0.branch == branch }) {
            if WorktreeFiles.exists(holder.path) { return try await record(of: holder, holding: branch, in: records).get() }
            // `<root>/<project>/<branch>`. With the root gone too, its disk may only be unmounted.
            let root = ((holder.path as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
            guard WorktreeFiles.isDirectory(root) else {
                throw ManagedWorktreeError.refused("The host’s folder for “\(branch)”, \(holder.path), can’t be reached. Its disk may not be mounted.")
            }
            return nil
        }
        // Someone switched its folder to another branch or commit, or it's in the middle of a rebase.
        for record in records.readable where record.branch == branch && WorktreeFiles.exists(record.path) {
            guard let holder = holders.first(where: { Self.isSame($0.path, record.path) }) else { continue }
            throw ManagedWorktreeError.refused(Self.moved(branch, holder))
        }
        return nil
    }

    private static func moved(_ branch: String, _ holder: Holder) -> String {
        let now = holder.branch.map { "on “\($0)” now" } ?? "not on a branch now"
        return "The host’s folder for “\(branch)”, \(holder.path), is \(now). Finish any rebase there, or switch it back in a terminal, then try again."
    }

    private func require(_ branch: String) async throws -> Record {
        guard let record = try await find(branch), WorktreeFiles.exists(record.path) else {
            throw ManagedWorktreeError.refused("The host has no worktree for “\(branch)”.")
        }
        return record
    }

    /// The ID runs use, or nil before there's a worktree.
    public func id(of branch: String) async throws -> String? { try await find(branch)?.id }

    // MARK: Runs

    public func contains(_ id: String) -> Bool { read(id).map { WorktreeFiles.isDirectory($0.path) } ?? false }

    public func lease(on id: String) -> WorktreeLease? { contains(id) ? WorktreeLease.take(on: state(id)) : nil }

    /// The folder, once Git confirms it's Pre's.
    public func verifiedPath(_ id: String) async throws -> String {
        guard let record = read(id) else { throw ManagedWorktreeError.unknown(id) }
        guard await folder(record.path).isWorktree(of: checkout) else {
            throw ManagedWorktreeError.refused("Pre can’t confirm it made \(record.path), so it’s left as it is.")
        }
        return record.path
    }

    /// Take a lease for a run and note the run, before it starts.
    public func begin(_ run: ProcessRunID, label: String, in id: String) throws -> WorktreeLease {
        guard let lease = lease(on: id) else { throw ManagedWorktreeError.unknown(id) }
        try update(id) { $0.uses.append(WorktreeUse(run: run, label: label, started: Self.now())) }
        return lease
    }

    /// Runs a record remembers.
    private static let runsKept = 20

    public func end(_ run: ProcessRunID, in id: String) async {
        guard let record = try? update(id, { record in
            if let index = record.uses.firstIndex(where: { $0.run == run }) { record.uses[index].ended = Self.now() }
        }) else { return }
        let old = record.uses.dropLast(Self.runsKept).filter { $0.ended != nil }.map(\.run)
        guard !old.isEmpty, (try? update(id) { $0.uses.removeAll { old.contains($0.run) } }) != nil else { return }
        await dropResults(of: old)
    }

    /// What one chat turn changed.
    public func runChanges(_ run: ProcessRunID, in id: String, after cursor: WorktreeChanges.Cursor?) async throws -> WorktreeChanges {
        guard let record = read(id), record.uses.contains(where: { $0.run == run }) else { throw ManagedWorktreeError.unknown(id) }
        return try await GitBaselines.runChanges(run, after: cursor, in: checkout, git: git)
    }

    // MARK: Status

    /// Every branch with a worktree here. Folders Pre can't use are listed with the reason.
    public func statuses() async throws -> [BranchWorktreeStatus] {
        let records = try records()
        var list: [BranchWorktreeStatus] = []
        for holder in try await holders() where WorktreeFiles.exists(holder.path) {
            if let branch = holder.branch {
                switch await record(of: holder, holding: branch, in: records) {
                case .success(let record): list.append(await status(of: record, on: branch))
                case .failure(let error):
                    var status = BranchWorktreeStatus(branch: branch, path: holder.path)
                    status.head = await tip(branch)
                    status.problem = error.localizedDescription
                    list.append(status)
                }
            } else if let record = records.readable.first(where: { Self.isSame($0.path, holder.path) }) {
                var status = BranchWorktreeStatus(branch: record.branch, path: record.path)
                status.head = await tip(record.branch)
                status.problem = Self.moved(record.branch, holder)
                list.append(status)
            }
        }
        return list.sorted { $0.branch < $1.branch }
    }

    private func status(of record: Record, on branch: String) async -> BranchWorktreeStatus {
        let folder = folder(record.path), head = await folder.head()
        var status = BranchWorktreeStatus(branch: branch, path: record.path)
        status.worktree = UUID(uuidString: record.id).map { Identity($0) }
        status.head = head
        status.inUse = WorktreeLease.isHeld(on: state(record.id))
        status.lastUsed = record.uses.map { $0.ended ?? $0.started }.reduce(record.created, max)
        if var additions = record.hookAdditions, additions.commit == head {
            additions.files = Array(additions.files.prefix(HookAdditions.listed))
            status.hookAdditions = additions
        }
        do {
            status.operation = try await GitBaselines.operation(at: record.path, git: git)
            if ["merge", "cherry-pick"].contains(status.operation) { status.conflicts = try await folder.unresolvedFiles() }
            if status.operation == "cherry-pick" { status.pickedMessage = try? await git.text(["log", "-1", "--format=%B", "CHERRY_PICK_HEAD"], in: record.path) }
            status.hasSavedState = try await folder.hasSavedState(comparedWith: "HEAD")
            let edits = try await folder.edits()
            status.changedFiles = edits.files.count
            status.stagedOnly = edits.stagedOnly.count
            status.state = edits.state
        } catch {
            status.problem = "The changes in \(record.path) can’t be read: \(error.localizedDescription)"
        }
        return status
    }

    /// `list` with the disk space each folder takes.
    public func measured(_ list: [BranchWorktreeStatus]) async -> [BranchWorktreeStatus] {
        var list = list
        for index in list.indices {
            list[index].size = WorktreeFiles.size(list[index].path)
            if list[index].problem == nil { list[index].ignoredSize = try? await folder(list[index].path).ignoredSize() }
        }
        return list
    }

    private func tip(_ branch: String) async -> CommitID? {
        try? CommitID(try await git.text(["rev-parse", "--verify", "--quiet", "refs/heads/\(branch)^{commit}"], in: checkout))
    }

    // MARK: Making

    private func requireCommit(_ commit: CommitID) async throws {
        guard await git.succeeds(["cat-file", "-e", commit.value + "^{commit}"], in: checkout) else {
            throw ManagedWorktreeError.refused("The host doesn’t have commit \(commit.value.prefix(9)). Send it again.")
        }
    }

    /// Refuses a name Git can't use for a branch here, before anything is made.
    private func check(_ branch: String) async throws {
        guard !branch.hasPrefix("-"), (try? await git.text(["check-ref-format", "--branch", branch], in: checkout)) == branch else {
            throw ManagedWorktreeError.refused("The host can’t have a branch named “\(branch)”.")
        }
        guard await tip(branch) == nil else { return }
        // Git can't have both `topic` and `topic/one`. The other one may be long gone on the client.
        let others = try await git.text(["for-each-ref", "--format=%(refname:lstrip=2)", "refs/heads/"], in: checkout).split(separator: "\n").map(String.init)
        if let other = others.first(where: { $0.hasPrefix(branch + "/") || branch.hasPrefix($0 + "/") }) {
            throw ManagedWorktreeError.refused("The host still has a worktree for “\(other)”, and Git can’t have “\(branch)” beside it. Delete that worktree first.")
        }
    }

    /// `text` as one folder name.
    public static func folderName(_ text: String) -> String {
        var name = String(text.map { $0.isLetter || $0.isNumber || "._-".contains($0) ? $0 : "-" })
        while let first = name.first, "-.".contains(first) { name.removeFirst() }
        // Leaves room for a number within the 255 bytes a name can have.
        while name.utf8.count > 200 { name.removeLast() }
        while let last = name.last, "-.".contains(last) { name.removeLast() }
        return name.isEmpty ? "branch" : name
    }

    /// The worktree of `branch`, made if there's none, and brought forward to `commit` when it's only behind and nothing there is in
    /// the way. `parent` names the folder for this project's worktrees. The caller makes or moves one at a time.
    ///
    /// The worktree already on `branch` is always the one, as Git allows no second. Otherwise the `workspace`'s own moves to `branch`
    /// while it's still where the client last saw it. One that was deleted, or that another workspace or device moved on, is replaced.
    public func ensure(_ branch: String, at commit: CommitID, workspace: WorkspaceCheckout? = nil, isBusy: @Sendable (String) async -> Bool, parent: @Sendable () async throws -> String) async throws -> EnsuredBranchWorktree {
        try await requireCommit(commit)
        let record: Record
        if let found = try await find(branch) { record = found } else {
            try await check(branch)
            if let workspace, let own = try await find(workspace.branch), own.id == workspace.id.value.uuidString.lowercased() {
                record = try await switchCheckout(own.id, from: workspace.branch, to: branch, at: commit, isBusy: isBusy)
            } else {
                record = try await make(branch, at: commit, in: try await parent())
            }
        }
        let (relation, hold) = try await bringForward(record, on: branch, to: commit, isBusy: isBusy)
        return EnsuredBranchWorktree(status: await status(of: record, on: branch), relation: relation, hold: hold)
    }

    private func switchCheckout(_ id: String, from old: String, to branch: String, at commit: CommitID,
                                isBusy: @Sendable (String) async -> Bool) async throws -> Record {
        let (record, lease) = try await takeAlone(old)
        defer { withExtendedLifetime(lease) {} }
        guard record.id == id, record.branch == old else {
            throw ManagedWorktreeError.refused("The workspace changed on another device. Check its branch on the host first.")
        }
        guard !(await isBusy(id)) else { throw ManagedWorktreeError.inUse(id) }
        try await requireNoOperation(record, old)
        guard let head = await folder(record.path).head(), try await folder(record.path).edits().isEmpty else {
            throw ManagedWorktreeError.refused("Commit or discard edits on “\(old)” before changing this workspace’s branch.")
        }
        try requireKept(record, head)
        let destination = await tip(branch) == nil ? ["--no-track", "-c", branch, commit.value] : ["--", branch]
        _ = try await git.data(["switch", "--no-guess", "--no-overwrite-ignore"] + destination, in: record.path)
        return try update(id) { $0.branch = branch }
    }

    /// Holds the worktree only until it returns, so the status read next doesn't count that as in use.
    private func bringForward(_ record: Record, on branch: String, to commit: CommitID,
                              isBusy: @Sendable (String) async -> Bool) async throws -> (BranchRelation, EnsuredBranchWorktree.Hold?) {
        // Moving it to this branch just let go of it, and a process starting then can keep that hold for a moment.
        var lease = WorktreeLease.take(on: state(record.id))
        for _ in 0..<4 where lease == nil {
            try await Task.sleep(for: .milliseconds(200))
            lease = WorktreeLease.take(on: state(record.id))
        }
        guard let lease else { throw ManagedWorktreeError.inUse(record.id) }
        defer { withExtendedLifetime(lease) {} }
        guard let head = await folder(record.path).head() else { throw ManagedWorktreeError.refused("“\(branch)” has no commits on the host.") }
        var relation = try await GitBaselines.relation(of: commit, to: head, in: checkout, git: git), hold: EnsuredBranchWorktree.Hold?
        if relation == .localAhead {
            hold = try await fastForward(record, from: head, to: commit, isBusy: isBusy)
            if hold == nil { relation = .equal }
        }
        return (relation, hold)
    }

    private func make(_ branch: String, at commit: CommitID, in parent: String) async throws -> Record {
        // A folder someone deleted. Its branch is still here, with every commit made there.
        for gone in try await holders() where gone.branch == branch && !WorktreeFiles.exists(gone.path) {
            _ = try await git.data(["worktree", "remove", "--force", "--force", "--", gone.path], in: checkout)
            for old in try records().readable where old.path == gone.path { await forget(old) }
        }
        let taken = try await holders().map(\.path)
        // Different branches, projects or devices can want the same name.
        let name = Self.folderName(branch)
        guard let path = (1...999).lazy.map({ parent + "/" + name + ($0 == 1 ? "" : "-\($0)") }).first(where: { !WorktreeFiles.exists($0) && !taken.contains($0) }) else {
            throw ManagedWorktreeError.refused("There are too many folders named \(name) in \(parent).")
        }
        let exists = await tip(branch) != nil, id = UUID().uuidString.lowercased()
        try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
        do {
            _ = try await git.data(["worktree", "add", "--quiet", "--lock", "--reason", "Pre worktree"]
                                   + (exists ? ["--", path, branch] : ["--no-track", "-b", branch, "--", path, commit.value]), in: checkout)
            let record = Record(id: id, project: project, branch: branch, path: WorktreeFiles.canonical(path) ?? path, created: Self.now())
            try write(record)
            return record
        } catch {
            _ = try? await git.data(["worktree", "remove", "--force", "--force", "--", path], in: checkout)
            if !exists { _ = try? await git.data(["branch", "-D", "--", branch], in: checkout) }
            rmdir(parent)
            throw error
        }
    }

    /// Ignored files the change from `head` to `commit` would write over. Git replaces those without a word.
    private func ignoredInTheWay(_ record: Record, from head: CommitID, to commit: CommitID, besides edited: [String]) async throws -> [String] {
        let changes = try await GitBaselines.changedFiles(from: head.value, to: commit.value, in: checkout, git: git)
        let edited = Set(edited)
        return WorktreeFiles.inTheWay(of: changes, edited: [], at: record.path).filter { !edited.contains($0) }
    }

    private func fastForward(_ record: Record, from head: CommitID, to commit: CommitID, isBusy: @Sendable (String) async -> Bool) async throws -> EnsuredBranchWorktree.Hold? {
        if let operation = try await GitBaselines.operation(at: record.path, git: git) { return .operation(operation) }
        guard try await folder(record.path).edits().isEmpty else { return .uncommittedEdits }
        let ignored = try await ignoredInTheWay(record, from: head, to: commit, besides: [])
        guard ignored.isEmpty else { return .ignoredFiles(ignored) }
        if await isBusy(record.id) { return .running }
        // Git itself refuses if a file it would write was edited since.
        try await GitBaselines.retryingLock { [git] in
            _ = try await git.data(["merge", "--ff-only", "--no-overwrite-ignore", "--quiet", commit.value], in: record.path)
        }
        return nil
    }

    // MARK: Resetting and merging

    /// Its record and latest commit, held for the caller.
    private func take(_ branch: String) async throws -> (record: Record, head: CommitID, lease: WorktreeLease) {
        let record = try await require(branch)
        guard let lease = WorktreeLease.take(on: state(record.id)) else { throw ManagedWorktreeError.inUse(record.id) }
        guard let head = await folder(record.path).head() else { throw ManagedWorktreeError.refused("“\(branch)” has no commits on the host.") }
        return (record, head, lease)
    }

    private static func inTheWay(_ files: [String]) -> ManagedWorktreeError {
        let names = files.prefix(3).joined(separator: ", ") + (files.count > 3 ? " and \(files.count - 3) more" : "")
        return .refused("Ignored files on the host would be overwritten: \(names). Move them away there first.")
    }

    /// Make the worktree exactly `commit`, if it's still in the `seen` state the person agreed to lose.
    public func reset(_ branch: String, to commit: CommitID, seen: String) async throws -> BranchWorktreeStatus {
        await status(of: try await replace(branch, with: commit, seen: seen), on: branch)
    }

    /// Holds the worktree only until it returns, as `bringForward` does.
    private func replace(_ branch: String, with commit: CommitID, seen: String) async throws -> Record {
        try await requireCommit(commit)
        let (record, head, lease) = try await take(branch)
        defer { withExtendedLifetime(lease) {} }
        let edits = try await folder(record.path).edits()
        guard edits.state == seen else { throw ManagedWorktreeError.refused("The host’s “\(branch)” changed since you looked. Check it, then try again.") }
        let ignored = try await ignoredInTheWay(record, from: head, to: commit, besides: edits.files)
        guard ignored.isEmpty else { throw Self.inTheWay(ignored) }
        // Ends a merge, cherry-pick or revert too.
        try await GitBaselines.retryingLock { [git] in _ = try await git.data(["reset", "--quiet", "--hard", commit.value], in: record.path) }
        _ = try await git.data(["clean", "--quiet", "-ffd", "-e", ".pre"], in: record.path)
        return try update(record.id) { ($0.hookAdditions, $0.merging) = (nil, nil) }
    }

    /// Its record and latest commit, with nothing unfinished there, so that `commit` can be combined with it.
    private func takeClean(_ branch: String, for commit: CommitID) async throws -> (record: Record, head: CommitID, lease: WorktreeLease) {
        try await requireCommit(commit)
        let (record, head, lease) = try await take(branch)
        try await requireNoOperation(record, branch)
        // Cancelling then brings back exactly what was here.
        guard try await folder(record.path).edits().isEmpty else {
            throw ManagedWorktreeError.refused("The host’s “\(branch)” has uncommitted changes. Commit them first.")
        }
        try requireKept(record, head)
        return (record, head, lease)
    }

    private func requireNoOperation(_ record: Record, _ branch: String) async throws {
        guard let operation = try await GitBaselines.operation(at: record.path, git: git) else { return }
        throw ManagedWorktreeError.refused("A \(operation) is in progress in the host’s “\(branch)”. Finish or cancel it first.")
    }

    private func requireKept(_ record: Record, _ head: CommitID) throws {
        guard record.hookAdditions?.commit != head else {
            throw ManagedWorktreeError.refused("A hook added files to the last commit. Choose Undo Commit or Keep Commit first.")
        }
    }

    /// Apply an imported commit's change on top of the worktree's last commit, keeping its author and message. Conflicts leave the
    /// cherry-pick in progress there, to resolve or cancel.
    public func cherryPick(_ commit: CommitID, onto branch: String, author: GitIdentity) async throws -> BranchMergeResult {
        let (record, head, lease) = try await takeClean(branch, for: commit)
        defer { withExtendedLifetime(lease) {} }
        let folder = folder(record.path)
        if let parent = try? CommitID(try await git.text(["rev-parse", "--verify", "--quiet", commit.value + "^"], in: checkout)) {
            var ignored = try await ignoredInTheWay(record, from: parent, to: commit, besides: [])
            // Tracked files here conflict as usual.
            if !ignored.isEmpty {
                let tracked = try await files(in: head)
                ignored.removeAll { tracked.contains($0) }
            }
            guard ignored.isEmpty else { throw Self.inTheWay(ignored) }
        }
        do {
            _ = try await git.data(["-c", "commit.gpgsign=false", "cherry-pick", commit.value], in: record.path, environment: author.environment)
        } catch {
            guard try await GitBaselines.operation(at: record.path, git: git) == "cherry-pick" else { throw error }
            let conflicts = try await folder.unresolvedFiles(), edits = try await folder.edits()
            guard conflicts.isEmpty, edits.isEmpty else { return BranchMergeResult(commit: head, conflicts: conflicts) }
            _ = try await git.data(["cherry-pick", "--abort"], in: record.path)
            throw ManagedWorktreeError.refused("“\(branch)” already has the changes from \(commit.value.prefix(7)).")
        }
        return BranchMergeResult(commit: await folder.head() ?? head, conflicts: [])
    }

    private func files(in commit: CommitID) async throws -> Set<String> {
        Set(try await git.data(["ls-tree", "-r", "-z", "--name-only", "--full-tree", commit.value], in: checkout)
            .split(separator: 0).map { String(decoding: $0, as: UTF8.self) })
    }

    /// Give every file the version an imported `commit` has, uncommitted, if the worktree is still in the `seen` state whose uncommitted
    /// changes the person agreed to lose. Files Git doesn't track stay, except where the commit has one.
    public func restore(_ branch: String, to commit: CommitID, seen: String) async throws {
        try await requireCommit(commit)
        let (record, head, lease) = try await take(branch)
        defer { withExtendedLifetime(lease) {} }
        try await requireNoOperation(record, branch)
        let edits = try await folder(record.path).edits()
        guard edits.state == seen else { throw ManagedWorktreeError.refused("The host’s “\(branch)” changed since you looked. Check it, then try again.") }
        let ignored = try await ignoredInTheWay(record, from: head, to: commit, besides: edits.files)
        guard ignored.isEmpty else { throw Self.inTheWay(ignored) }
        func paths(_ arguments: [String], stdin: Data? = nil) async throws -> Set<String> {
            Set(try await git.data(arguments, in: record.path, stdin: stdin).split(separator: 0).map { String(decoding: $0, as: UTF8.self) })
        }
        // Restoring would delete new files in the index, so they become untracked first. Those only marked as to be added can also be
        // from an earlier restore, and then they're in the history and go.
        var new = try await paths(["diff-index", "--cached", "--ita-invisible-in-index", "-z", "--no-renames", "--name-only", "--diff-filter=A", head.value, "--"])
        let marked = try await paths(["diff-files", "-z", "--no-renames", "--name-only", "--diff-filter=A"])
        if !marked.isEmpty {
            let list = Data((["HEAD", "--"] + marked.sorted()).map { $0 + "\n" }.joined().utf8)
            new.formUnion(marked.subtracting(try await paths(["log", "--stdin", "--full-history", "--no-show-signature", "--no-renames", "--format=", "--name-only", "-z"], stdin: list)))
        }
        new.subtract(try await files(in: commit))
        if !new.isEmpty {
            let list = Data(new.sorted().map { $0 + "\0" }.joined().utf8)
            try await GitBaselines.retryingLock { [git] in
                _ = try await git.data(["reset", "--quiet", "--pathspec-from-file=-", "--pathspec-file-nul", "HEAD"], in: record.path, stdin: list)
            }
        }
        try await GitBaselines.retryingLock { [git] in
            _ = try await git.data(["restore", "--quiet", "--source=" + commit.value, "--staged", "--worktree", "--", "."], in: record.path)
        }
        // Commits here take files as they are on disk, and refuse one that's only staged, as when it's edited back. Files HEAD doesn't
        // have stay marked as to be added, or an ignored one would be left out.
        try await GitBaselines.retryingLock { [git] in _ = try await git.data(["reset", "--quiet", "--mixed", "--intent-to-add"], in: record.path) }
    }

    /// Merge `commit`, the client's tip of `source`, into the worktree. Conflicts leave the merge in progress there, to resolve or cancel.
    public func merge(_ commit: CommitID, of source: String, into branch: String, author: GitIdentity) async throws -> BranchMergeResult {
        let (record, head, lease) = try await takeClean(branch, for: commit)
        defer { withExtendedLifetime(lease) {} }
        let ignored = try await ignoredInTheWay(record, from: head, to: commit, besides: [])
        guard ignored.isEmpty else { throw Self.inTheWay(ignored) }
        let message = source == branch ? "Merge device and host commits on \(branch)" : "Merge branch '\(source)' into \(branch)"
        try update(record.id) { $0.merging = commit }
        do {
            _ = try await git.data(["merge", "--quiet", "--no-edit", "-m", message, commit.value], in: record.path, environment: author.environment)
        } catch {
            if try await GitBaselines.operation(at: record.path, git: git) == "merge" {
                return BranchMergeResult(commit: head, conflicts: try await folder(record.path).unresolvedFiles())
            }
            try update(record.id) { $0.merging = nil }
            throw error
        }
        try update(record.id) { $0.merging = nil }
        return BranchMergeResult(commit: await folder(record.path).head() ?? head, conflicts: [])
    }

    /// Put the worktree back to its last commit, dropping a merge or cherry-pick in progress and what was done to resolve it. Edits to
    /// other files stay.
    public func cancelMerge(_ branch: String) async throws {
        let (record, _, lease) = try await take(branch)
        defer { withExtendedLifetime(lease) {} }
        if let picking = await folder(record.path).pickHead() { return try await folder(record.path).cancel("cherry-pick", of: picking) }
        let heads = try await folder(record.path).mergeHeads()
        guard !heads.isEmpty else { throw ManagedWorktreeError.refused("There’s no merge in progress in the host’s “\(branch)”.") }
        if let merging = record.merging, heads == [merging.value] {
            try await folder(record.path).cancel("merge", of: merging)
        } else {
            _ = try await git.data(["merge", "--abort"], in: record.path)
        }
        try update(record.id) { $0.merging = nil }
    }

    /// Put a client's uncommitted files, as `snapshot` has them on top of the last commit here, into the worktree and leave them uncommitted.
    /// Files already like that count as done.
    public func moveEdits(_ snapshot: CommitID, into branch: String) async throws {
        try await requireCommit(snapshot)
        let (record, head, lease) = try await take(branch)
        defer { withExtendedLifetime(lease) {} }
        if let operation = try await GitBaselines.operation(at: record.path, git: git) {
            throw ManagedWorktreeError.refused("A \(operation) is in progress in the host’s “\(branch)”. Finish or cancel it first.")
        }
        guard try await git.text(["rev-parse", "--verify", snapshot.value + "^"], in: checkout) == head.value else {
            throw ManagedWorktreeError.refused("The host’s “\(branch)” has another last commit now. Nothing was moved. Try again.")
        }
        let folder = folder(record.path), changes = try await GitBaselines.changedFiles(from: head.value, to: snapshot.value, in: checkout, git: git)
        func remaining() async throws -> Set<String> {
            let tree = try await GitBaselines.workingTree(at: record.path, head: head, git: git)
            return Set(try await GitBaselines.changedPaths(from: tree, to: snapshot.value, in: checkout, git: git)).intersection(changes.map(\.path))
        }
        let missing = try await remaining()
        guard !missing.isEmpty else { return }
        let edits = try await folder.edits()
        let blocking = WorktreeFiles.inTheWay(of: changes.filter { missing.contains($0.path) }, edited: Set(edits.files + edits.stagedOnly), at: record.path)
        guard blocking.isEmpty else {
            let names = blocking.prefix(5).joined(separator: ", ") + (blocking.count > 5 ? " and \(blocking.count - 5) more" : "")
            throw ManagedWorktreeError.refused("The host has its own version of: \(names). Nothing was moved.")
        }
        _ = try await git.data(["restore", "--quiet", "--source=" + snapshot.value, "--worktree", "--pathspec-from-file=-", "--pathspec-file-nul"], in: record.path,
                               stdin: Data(missing.sorted().map { $0 + "\0" }.joined().utf8))
        // The client deletes its copies after this.
        guard try await remaining().isEmpty else { throw ManagedWorktreeError.refused("Not every file could be written on the host. The ones on your device stay as they are.") }
    }

    // MARK: Changes and commits

    public func changeList(_ branch: String) async throws -> HostChangeList {
        let (record, _, lease) = try await take(branch)
        defer { withExtendedLifetime(lease) {} }
        return try await folder(record.path).changeList()
    }

    /// Later batches read the tree the first one captured, whatever was edited since.
    public func changesBatch(_ branch: String, after cursor: WorktreeChanges.Cursor?, limitingTo paths: Set<String>?, omitsBefore: Bool) async throws -> WorktreeChanges {
        let (record, head, lease) = try await take(branch)
        defer { withExtendedLifetime(lease) {} }
        let tree = if let cursor { cursor.revision.value } else {
            try await GitBaselines.workingTree(at: record.path, head: head, git: git)
        }
        return try await GitBaselines.changesBatch(from: head.value, to: tree, after: cursor, in: checkout, git: git, limitingTo: paths, omitsBefore: omitsBefore)
    }

    /// Commit the files as `revision` has them, except those in `leavingOut`, with the hooks active there and without signing. `amending`
    /// is the last commit when they go into that one.
    public func commit(_ branch: String, revision: CommitID, leavingOut: Set<String> = [], amending: CommitID? = nil, message: String, author: GitIdentity, signingOff: Bool, skippingHooks: Bool,
                       environment: [String: String], run: AccountCommit) async throws -> HostCommitResult {
        let (record, _, lease) = try await take(branch)
        defer { withExtendedLifetime(lease) {} }
        let result = try await folder(record.path).commit(on: branch, unsettled: record.hookAdditions, revision: revision, leavingOut: leavingOut, amending: amending,
                                                          message: message, author: author,
                                                          signingOff: signingOff, skippingHooks: skippingHooks, environment: environment, run: run)
        if result.commit != nil { try update(record.id) { ($0.hookAdditions, $0.merging) = (result.additions, nil) } }
        return result
    }

    /// Take the last commit off the branch and keep every edit. A merge is in progress again then.
    public func undo(_ commit: CommitID, on branch: String) async throws {
        let (record, head, lease) = try await take(branch)
        defer { withExtendedLifetime(lease) {} }
        guard head == commit else { throw ManagedWorktreeError.refused("The host’s “\(branch)” has another last commit now. Nothing was undone.") }
        try requireKept(record, head)
        try await requireNoOperation(record, branch)
        guard let parent = try? CommitID(try await git.text(["rev-parse", "--verify", "--quiet", commit.value + "^"], in: checkout)) else {
            throw ManagedWorktreeError.refused("The first commit of a branch can’t be undone on a host.")
        }
        try await folder(record.path).undo(commit, to: parent, added: [], moving: ["refs/heads/" + branch])
    }

    /// Keep a commit hooks added files to, or take it off the branch and keep every edit.
    public func settleHookAdditions(_ branch: String, commit: CommitID, undoing: Bool) async throws {
        let (record, head, lease) = try await take(branch)
        defer { withExtendedLifetime(lease) {} }
        guard let additions = record.hookAdditions, additions.commit == commit, head == commit else {
            throw ManagedWorktreeError.refused("This commit was already kept or undone, or there’s a newer one.")
        }
        if undoing {
            if let operation = try await GitBaselines.operation(at: record.path, git: git) {
                throw ManagedWorktreeError.refused("A \(operation) is in progress in this worktree. Finish or abort it in a terminal first.")
            }
            try await folder(record.path).undo(commit, to: additions.parent, added: Set(additions.files), moving: ["refs/heads/" + branch])
        }
        try update(record.id) { $0.hookAdditions = nil }
    }

    // MARK: Cleaning and deleting

    /// Its record, once nothing else uses the worktree. Reading its changes holds it for a moment too.
    private func takeAlone(_ branch: String) async throws -> (record: Record, lease: WorktreeLease) {
        let record = try await require(branch)
        for attempt in 0..<5 {
            if attempt > 0 { try await Task.sleep(for: .milliseconds(200)) }
            if let lease = WorktreeLease.take(on: state(record.id), exclusive: true) { return (try await require(branch), lease) }
        }
        throw ManagedWorktreeError.inUse(record.id)
    }

    /// Delete ignored files, such as build caches, except in `.pre`.
    public func clean(_ branch: String) async throws {
        let (record, lease) = try await takeAlone(branch)
        defer { withExtendedLifetime(lease) {} }
        try await folder(record.path).deleteIgnored()
    }

    /// What only this worktree has, in words, or nil when nothing would be missed.
    private func work(in record: Record, on branch: String, besides known: [String]) async throws -> String? {
        if let operation = try await GitBaselines.operation(at: record.path, git: git) { return "an unfinished \(operation)" }
        func count(_ number: Int, _ one: String, _ many: String) -> [String] { number == 0 ? [] : [number == 1 ? "1 \(one)" : "\(number) \(many)"] }
        guard let edits = try? await folder(record.path).edits() else { return "changes that can’t be read" }
        let commits = try await git.text(["rev-list", "--count", "refs/heads/" + branch, "--not"] + known + ["--"], in: checkout)
        var found = count(edits.files.count, "uncommitted file", "uncommitted files")
            + count(edits.stagedOnly.count, "file with changes only staged", "files with changes only staged")
            + count(Int(commits) ?? 1, "commit that isn’t on this device", "commits that aren’t on this device")
        if try await folder(record.path).hasSavedState(comparedWith: "HEAD") { found.append("saved chats, tasks or settings") }
        guard let last = found.popLast() else { return nil }
        return found.isEmpty ? last : found.joined(separator: ", ") + " and " + last
    }

    /// Delete the worktree and its branch. `known` are commits here that the client has too. `endingWork` runs once nothing
    /// else can use the folder and before anything goes.
    public func remove(_ branch: String, known: [String], discardingWork: Bool, endingWork: @Sendable (String) async -> Void) async throws {
        let (record, lease) = try await takeAlone(branch)
        defer { withExtendedLifetime(lease) {} }
        if !discardingWork, let work = try await work(in: record, on: branch, besides: known) {
            throw ManagedWorktreeError.needsConfirmation("The host’s “\(branch)” has \(work). Deleting it can’t be undone.")
        }
        await endingWork(record.id)
        // Forced twice: it's locked and may hold changes. Git deletes links, never what they point to.
        _ = try await git.data(["worktree", "remove", "--force", "--force", "--", record.path], in: checkout)
        guard !WorktreeFiles.exists(record.path) else { throw ManagedWorktreeError.refused("Git left files in \(record.path).") }
        _ = try? await git.data(["branch", "-D", "--", branch], in: checkout)
        await forget(record)
        // `rmdir` refuses one that isn't empty.
        rmdir((record.path as NSString).deletingLastPathComponent)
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
