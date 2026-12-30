import Foundation
import PreCore

/// Committing in the synced folder. Its HEAD is the client's commit, detached, and the new commit goes on
/// top. The client then takes that commit, so until it has, the folder waits as it is.
extension ManagedWorktrees {
    /// The synced folder when it can be committed in: the client had nothing staged at the last sync, and the folder is
    /// still on the client's commit and has exactly the files of `revision`.
    private func committable(_ revision: CommitID) async throws -> (record: RunWorktree, head: CommitID, index: String, lease: WorktreeLease) {
        guard let record = syncedFolder else { throw ManagedWorktreeError.refused("The synced copy is no longer there.") }
        guard let lease = WorktreeLease.take(on: record.state) else { throw ManagedWorktreeError.inUse(record.id) }
        try await verify(record)
        guard record.sync?.commit == nil else {
            throw ManagedWorktreeError.refused("The last commit made here hasn’t come to your device yet.")
        }
        guard record.sync?.pending == nil else { throw ManagedWorktreeError.refused("The last sync didn’t finish. Sync, then try again.") }
        if let operation = try await GitBaselines.operation(at: record.path, git: git) {
            throw ManagedWorktreeError.refused("A \(operation) is in progress in the synced copy. Finish or abort it in a terminal first.")
        }
        guard let head = record.baseline.head else {
            throw ManagedWorktreeError.refused("This project has no commits yet. Make the first one on your device.")
        }
        let state = try await GitBaselines.folderState(at: record.path, git: git)
        guard state.head == head, state.ref == nil else {
            throw ManagedWorktreeError.refused("The commit checked out in the synced copy changed.")
        }
        // The commit replaces what the client has staged.
        guard try await GitBaselines.changedPaths(from: head.value, to: record.baseline.index.value, in: record.path, git: git).isEmpty else {
            throw ManagedWorktreeError.refused("There are staged changes on your device. Commit or unstage them first.")
        }
        guard state.working == revision.value else {
            throw ManagedWorktreeError.refused("Files in the synced copy changed since you looked. Check them, then commit again.")
        }
        return (record, head, state.index, lease)
    }

    /// What the host changed itself since the last sync, compared with the client's commit. The other files that differ
    /// from that commit only have the client's edits.
    private func ownChanges(in record: RunWorktree, on head: CommitID, _ revision: CommitID) async throws -> (own: [GitBaselines.FilePair], clientOnly: [GitBaselines.FilePair]) {
        let paths = Set(try await GitBaselines.changedPaths(from: record.baseline.snapshot.value, to: revision.value, in: record.path, git: git))
        let all = try await GitBaselines.filePairs(from: head.value, to: revision.value, in: record.path, git: git)
        return (all.filter { paths.contains($0.path) }, all.filter { !paths.contains($0.path) })
    }

    /// `paths` are the client's uncommitted and unsaved files, when the list it has is cut off.
    public func checkSyncedCommit(_ revision: CommitID, paths: Set<String>?, environment: [String: String]) async throws -> SyncedCommitCheck {
        let (record, head, _, lease) = try await committable(revision)
        defer { withExtendedLifetime(lease) {} }
        let pairs = try await ownChanges(in: record, on: head, revision).own.filter { $0.modes[1] != "000000" }
        let folders: Set<String> = [".ssh", ".aws", ".gnupg"]
        var secrets = Set(pairs.map(\.path).filter { path in
            WorktreeChanges.looksSecret(path) || path.lowercased().split(separator: "/").contains { folders.contains(String($0)) }
        })
        secrets.formUnion(try await GitBaselines.privateKeys(in: pairs.filter(\.regular), at: record.path, git: git))
        var overlaps: [HostChangeList.Entry] = []
        if let paths {
            let base = record.baseline.snapshot.value
            let edited = Set(try await GitBaselines.changedPaths(from: head.value, to: base, in: record.path, git: git))
            for pair in try await GitBaselines.filePairs(from: base, to: revision.value, in: record.path, git: git) where paths.contains(pair.path) || edited.contains(pair.path) {
                var entry = HostChangeList.Entry(path: pair.path, before: "\(pair.modes[0]) \(pair.hashes[0])", after: "\(pair.modes[1]) \(pair.hashes[1])")
                entry.includesClientEdits = edited.contains(pair.path)
                overlaps.append(entry)
            }
        }
        return SyncedCommitCheck(secrets: secrets.sorted(), hasHooks: await AccountCommit.hasHooks(at: record.path, environment: environment), overlaps: overlaps)
    }

    /// Commit the files the host changed as `revision` has them, except `leavingOut`, with the hooks active there and without signing.
    public func commitSyncedFolder(_ revision: CommitID, leavingOut: Set<String>, message: String, author: GitIdentity, signingOff: Bool,
                                   skippingHooks: Bool, environment: [String: String], run: AccountCommit) async throws -> HostCommitResult {
        let (record, head, index, lease) = try await committable(revision)
        defer { withExtendedLifetime(lease) {} }
        guard !author.name.isEmpty, !author.email.isEmpty, !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ManagedWorktreeError.refused("A commit needs a message, a name and an email address.")
        }
        let (own, clientOnly) = try await ownChanges(in: record, on: head, revision)
        let chosen = own.filter { !leavingOut.contains($0.path) }, excluded = own.filter { leavingOut.contains($0.path) } + clientOnly
        guard !chosen.isEmpty else { throw ManagedWorktreeError.refused("There’s nothing to commit.") }
        if let nested = chosen.first(where: { $0.modes[1] == "160000" })?.path {
            throw ManagedWorktreeError.refused("\(nested) is a Git repository of its own, which can’t be synced. Move it out of the synced copy or ignore it, then commit again.")
        }
        if let (path, filter) = try await filtered(chosen.map(\.path), in: record) {
            throw ManagedWorktreeError.refused("\(path) uses a Git filter (\(filter)) that Pre doesn’t run on hosts, so it can’t be committed there.")
        }
        let left = excluded.map { "\($0.modes[0]) \($0.hashes[0])\t\($0.path)" }
        let tree = left.isEmpty ? revision.value : try await GitBaselines.overlay(left, on: revision, in: record.path, git: git)
        // Synced edits the host changed. Where it went back to `head`'s version, such as a new file it renamed, the commit can't show that.
        let committed = Set(chosen.map(\.path)), restored = try await restored(in: record, on: head, revision).subtracting(leavingOut)
        let edits = try await GitBaselines.filePairs(from: head.value, to: record.baseline.snapshot.value, in: record.path, git: git)
            .filter { committed.contains($0.path) || restored.contains($0.path) }
        let result = try await GitBaselines.commit(tree: tree, on: head, in: record.path, message: message, author: author, signingOff: signingOff,
                                                   skippingHooks: skippingHooks, environment: environment, run: run, git: git)
        if let commit = result.commit {
            // A file that a hook took out of the commit is still only changed there.
            let taken = (try? await GitBaselines.changedPaths(from: head.value, to: commit.value, in: record.path, git: git)).map(Set.init) ?? committed
            let bases = edits.filter { taken.contains($0.path) || restored.contains($0.path) }.map { ($0.path, "\($0.modes[1]) \($0.hashes[1])") }
            try update(record.id) { $0.sync?.commit = SyncedCommit(commit: commit, parent: head, additions: result.additions, bases: Dictionary(uniqueKeysWithValues: bases)) }
            // What was staged of the files left out stays staged, unless a hook committed them. The commit is made, so this can't fail it.
            let kept = Set(excluded.map(\.path)).subtracting(result.additions?.files ?? [])
            if !kept.isEmpty, let staged = try? await GitBaselines.filePairs(from: head.value, to: index, in: record.path, git: git) {
                let versions = staged.filter { kept.contains($0.path) }.map { ($0.path, $0.modes[1], $0.hashes[1]) }
                try? await GitBaselines.retryingLock { [git] in try await GitBaselines.stage(versions, in: record.path, git: git) }
            }
        }
        return result
    }

    /// Files the host changed since the last sync that are now as `head` has them, so the client's edits to them are gone there.
    private func restored(in record: RunWorktree, on head: CommitID, _ revision: CommitID) async throws -> Set<String> {
        let changed = Set(try await GitBaselines.changedPaths(from: record.baseline.snapshot.value, to: revision.value, in: record.path, git: git))
        return changed.subtracting(try await GitBaselines.changedPaths(from: head.value, to: revision.value, in: record.path, git: git))
    }

    /// The first of `paths` that attributes give a filter, such as LFS. Without it, Git would commit other contents.
    private func filtered(_ paths: [String], in record: RunWorktree) async throws -> (String, String)? {
        let fields = try await git.data(["check-attr", "-z", "--stdin", "filter"], in: record.path, stdin: Data(paths.map { $0 + "\0" }.joined().utf8))
            .split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
        for index in stride(from: 0, to: fields.count - 2, by: 3) where !["unspecified", "unset", "set"].contains(fields[index + 2]) {
            return (fields[index], fields[index + 2])
        }
        return nil
    }

    /// Take back the commit Pre made last, if nothing came after it. No file changes.
    public func undoSyncedCommit(_ commit: CommitID) async throws {
        guard let record = syncedFolder else { throw ManagedWorktreeError.refused("The synced copy is no longer there.") }
        guard let lease = WorktreeLease.take(on: record.state) else { throw ManagedWorktreeError.inUse(record.id) }
        defer { withExtendedLifetime(lease) {} }
        try await verify(record)
        guard let made = record.sync?.commit, made.commit == commit, await isLatest(made, in: record) else {
            throw ManagedWorktreeError.refused("This commit was already undone or taken, or it isn’t the latest one in the synced copy any more.")
        }
        if let operation = try await GitBaselines.operation(at: record.path, git: git) {
            throw ManagedWorktreeError.refused("A \(operation) is in progress in the synced copy. Finish or abort it in a terminal first.")
        }
        try await undo(commit, to: made.parent, added: Set(made.additions?.files ?? []), moving: ["--no-deref", "HEAD"], in: record)
        try update(record.id) { $0.sync?.commit = nil }
    }

    public func isLatest(_ made: SyncedCommit, in record: RunWorktree) async -> Bool {
        guard await head(of: record) == made.commit else { return false }
        return await currentBranch(of: record) == nil
    }

    /// Whether the history of the client's `head` has `made`, or the same commit signed there.
    public func hasReturned(_ made: SyncedCommit, by head: CommitID?) async throws -> Bool {
        guard let head else { return false }
        let own = try await git.text(["log", "-1", "--format=%T %P", made.commit.value], in: checkout)
        return try await git.text(["log", "--format=%T %P", "\(made.parent)..\(head)"], in: checkout).split(separator: "\n").contains { $0 == own }
    }

    /// The commits made in the synced folder without Pre, from the client's last one up to `commit`. nil unless
    /// they directly follow it and HEAD, still detached and with no operation in progress, has them. `working` is the
    /// folder's files now, needed only for the client to merge its own.
    public func ownCommits(to commit: CommitID?, in record: RunWorktree, working: String? = nil) async throws -> SyncedCommit? {
        guard let commit, let base = record.baseline.head, commit != base, record.sync?.commit == nil, record.sync?.pending == nil,
              await currentBranch(of: record) == nil, let head = await head(of: record) else { return nil }
        for (older, newer) in [(base, commit), (commit, head)] {
            guard await git.succeeds(["merge-base", "--is-ancestor", older.value, newer.value], in: checkout) else { return nil }
        }
        guard try await GitBaselines.operation(at: record.path, git: git) == nil else { return nil }
        guard let working else { return SyncedCommit(commit: commit, parent: base) }
        let paths = Set(try await GitBaselines.changedPaths(from: base.value, to: commit.value, in: checkout, git: git))
        let edits = try await GitBaselines.filePairs(from: base.value, to: record.baseline.snapshot.value, in: checkout, git: git).filter { paths.contains($0.path) }
        let sinceSync = Set(try await GitBaselines.changedPaths(from: record.baseline.snapshot.value, to: working, in: checkout, git: git))
        let uncommitted = Dictionary(uniqueKeysWithValues: try await GitBaselines.filePairs(from: commit.value, to: working, in: checkout, git: git).map { ($0.path, $0) })
        var bases: [String: String] = [:]
        for edit in edits {
            if let left = uncommitted[edit.path] {
                // Only part of the file was committed. When the rest is just the client's edit, its file stays. Otherwise the
                // last commit's version is the base, so a merge can't drop an edit the commit lacks.
                if !sinceSync.contains(edit.path) { bases[edit.path] = "\(left.modes[0]) \(left.hashes[0])" }
            } else {
                bases[edit.path] = "\(edit.modes[1]) \(edit.hashes[1])"
            }
        }
        return SyncedCommit(commit: commit, parent: base, bases: bases)
    }

    /// What both sides have once the client took `made`: its version of the files in it and in `bases`, and the last agreed one of the others.
    public func synced(_ made: SyncedCommit, in record: RunWorktree) async throws -> GitBaseline {
        let tree = try await git.text(["rev-parse", made.commit.value + "^{tree}"], in: checkout)
        let committed = try await GitBaselines.filePairs(from: made.parent.value, to: made.commit.value, in: checkout, git: git)
        let paths = Set(committed.map(\.path))
        let restored = try await GitBaselines.filePairs(from: made.commit.value, to: record.baseline.snapshot.value, in: checkout, git: git)
            .filter { made.bases[$0.path] != nil && !paths.contains($0.path) }
        let versions = committed.map { "\($0.modes[1]) \($0.hashes[1])\t\($0.path)" } + restored.map { "\($0.modes[0]) \($0.hashes[0])\t\($0.path)" }
        let working = try await GitBaselines.overlay(versions, on: record.baseline.snapshot, in: checkout, git: git)
        return try await GitBaselines.commit(index: tree, working: working, head: made.commit, branch: record.baseline.branch, in: checkout, git: git)
    }
}

extension GitBaselines {
    /// The paths of `pairs` whose new version is text with a private key in it. The folder has exactly those versions,
    /// so files too large to read at once are read there in pieces.
    static func privateKeys(in pairs: [FilePair], at checkout: String, git: GitRunner) async throws -> Set<String> {
        let sizes = try await blobSizes(Set(pairs.map { $0.hashes[1] }), in: checkout, git: git)
        var found: Set<String> = [], batch: Set<String> = [], bytes = 0
        func read() async throws {
            for (hash, data) in try await blobs(batch, in: checkout, git: git) where !data.contains(0) && holdsPrivateKey(String(decoding: data, as: UTF8.self)) {
                found.insert(hash)
            }
            (batch, bytes) = ([], 0)
        }
        for (hash, size) in sizes where size <= WorktreeChanges.maxFileBytes {
            batch.insert(hash)
            bytes += size
            if bytes >= WorktreeChanges.maxBatchBytes || batch.count >= 1000 { try await read() }
        }
        try await read()
        for pair in pairs where sizes[pair.hashes[1]] ?? 0 > WorktreeChanges.maxFileBytes {
            if try fileHoldsPrivateKey(checkout + "/" + pair.path) { found.insert(pair.hashes[1]) }
        }
        return Set(pairs.filter { found.contains($0.hashes[1]) }.map(\.path))
    }

    private static func fileHoldsPrivateKey(_ path: String) throws -> Bool {
        let file = try FileHandle(forReadingFrom: URL(fileURLWithPath: path)), marker = Data("PRIVATE KEY-----".utf8)
        defer { try? file.close() }
        var end = Data()
        while let piece = try file.read(upToCount: WorktreeChanges.maxFileBytes), !piece.isEmpty {
            if piece.contains(0) { return false }
            // A key can start in one piece and go on in the next.
            let text = end + piece
            if text.range(of: marker) != nil, holdsPrivateKey(String(decoding: text, as: UTF8.self)) { return true }
            end = Data(text.suffix(4096))
        }
        return false
    }
}
