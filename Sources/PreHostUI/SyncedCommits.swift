import EditorCore
import Foundation
import PreCore
import PreHostClient

/// Committing in the synced folder with the host's hooks, then taking that commit onto the branch checked out here.
extension HostSync {
    /// Why nothing was committed, with what Git or a hook printed.
    struct CommitStopped: Error, LocalizedError {
        let reason: String
        var output: String?
        var errorDescription: String? { reason }
    }

    /// The commit on `host` this device doesn't have yet.
    public func hostCommit(root: URL, host: UUID) -> HostSyncRecord.HostCommit? {
        record(root: root, host: host).hostCommit.flatMap { $0.made == nil || $0.returned != nil ? nil : $0 }
    }

    /// Commit the files in `list` there, which were shown as `shown`, and bring the commit here. Edits only this device has
    /// stay uncommitted. `drafts` are the files with unsaved edits. Throws `CancellationError`
    /// when a question was declined, and `Paused` when the commit was made but can't come here yet.
    func commitSyncedFolder(_ list: HostChangeList, shown: [HostChangeList.Entry], message: String, options: CommitOptions,
                            drafts: Set<String>, root: URL, on host: ExecutionHostProfile) async throws {
        lastAnswer = .now
        try await inTurn { [self] in
            defer { activity[host.id] = nil }
            let ready = try await sync(root, host, .commit, [:], moving: [])
            let connection = ready.connection, project = ready.worktree.workspace, folder = Self.id(ready.worktree)
            defer { connection.close() }
            let head = ready.baseline?.head
            guard let head else { throw GitSnapshot.Failure.refused("This project has no commits yet. Make the first one on this device.") }
            try await checkCheckout(at: head, branch: ready.baseline?.branch, root)

            activity[host.id] = "Checking the files on \(host.name)…"
            let source = source(for: project, at: root, on: host)
            let (status, latest) = try await source.changeList()
            let key = RemoteChangesState.key(project, status.id), storage = retrievalFolder
            let remaining = await Task.detached { ChangeRetrieval.remaining(latest, root: root, key: key, storage: storage) }.value
            // Only the first files are listed, so the rest are compared as a whole.
            guard remaining == shown, latest.count == latest.entries.count || (latest.revision == list.revision && latest.baseline == list.baseline) else {
                throw GitSnapshot.Failure.refused("Files changed on \(host.name). Check them and commit again.")
            }
            // Not shown, because their versions were already accepted here.
            var leavingOut = Set(latest.entries.map(\.path)).subtracting(remaining.map(\.path))
            let author = try await git.identity(root)
            do {
                // The commit has every file, also those past the end of the list.
                let changed = try await git.syncedCommits.state(root).changed, listed = Set(latest.entries.map(\.path))
                let isCutOff = latest.count > latest.entries.count
                let check = try await connection.checkSyncedCommit(latest.revision, paths: isCutOff ? changed.union(drafts).subtracting(listed) : nil)
                let secrets = check.secrets.filter { !leavingOut.contains($0) }
                if !secrets.isEmpty, try await leavesOut(secrets, isAll: latest.count == leavingOut.count + secrets.count, on: host) { leavingOut.formUnion(secrets) }
                if !options.skipHooks, !check.hasHooks, !hooksMissingShown.contains(folder), try await git.syncedCommits.hasHooks(root) {
                    guard await ask(.commitWithoutHooks, host: host, title: "Hooks Aren’t Set Up on \(host.name)",
                                    message: "This project has Git hooks on this device, but none on \(host.name), so none run for this commit. To run them, set them up in a terminal there first.",
                                    button: "Commit Without Hooks") else { throw CancellationError() }
                    hooksMissingShown.insert(folder)
                }
                let chosen = (latest.entries + check.overlaps.filter { !listed.contains($0.path) }).filter { !leavingOut.contains($0.path) }
                if let unsaved = chosen.map(\.path).first(where: drafts.contains) {
                    throw GitSnapshot.Failure.refused("\(unsaved) has unsaved edits here. Save it first.")
                }
                try await checkMerges(chosen, of: latest, in: status.id, from: source, at: head, root, host)
                activity[host.id] = "Committing on \(host.name)…"
                // Saved first, so that a commit whose answer is lost still comes here.
                try update(project, host.id) { $0.hostCommit = .init(message: message) }
                committing.insert(folder)
                defer { committing.remove(folder) }
                let result = try await connection.commitSyncedFolder(latest.revision, leavingOut: leavingOut, message: message, author: author,
                                                                     signingOff: options.signOff, skippingHooks: options.skipHooks)
                guard result.commit != nil else {
                    throw CommitStopped(reason: result.isCanceled ? "Commit canceled. Nothing was committed."
                                            : "A hook or Git on \(host.name) stopped the commit. Check the files, then commit again.",
                                        output: result.output.isEmpty ? nil : TerminalText.plain(result.output))
                }
            } catch let error as HostConnectionError {
                switch error {
                case .failure(let failure):
                    try? update(project, host.id) { $0.hostCommit = nil }
                    if case .folderHeld = failure { throw GitSnapshot.Failure.refused("An agent is editing files in the synced copy. Try again when it’s done.") }
                    throw error
                case .closed, .uncertain, .unexpected:
                    guard record(project, host.id).hostCommit != nil else { throw error }
                    noteSaved(in: root, savedPaths: [], on: host)
                    throw GitSnapshot.Failure.refused("The connection to \(host.name) dropped. If the commit was made, it comes here once \(host.name) is connected again.")
                }
            } catch {
                try? update(project, host.id) { $0.hostCommit = nil }
                throw error
            }
            do { try await sync(root, host, .background, [:], moving: []).connection.close() } catch {
                if error is Paused || error is CancellationError { throw error }
                noteSaved(in: root, savedPaths: [], on: host)
                // It may have come here before the connection dropped.
                guard record(project, host.id).hostCommit?.returned == nil else { return }
                throw GitSnapshot.Failure.refused("The commit was made on \(host.name) and comes here with the next sync. \(error.localizedDescription)")
            }
        }
    }

    /// Whether to leave out files that may hold secrets. When there's nothing else, they can only be included.
    private func leavesOut(_ secrets: [String], isAll: Bool, on host: ExecutionHostProfile) async throws -> Bool {
        let names = secrets.prefix(10).joined(separator: "\n") + (secrets.count > 10 ? "\n…and \(secrets.count - 10) more" : "")
        let answer = await ask(.commitSecrets, host: host, title: "Commit Files That May Hold Secrets?",
                               message: "\(secrets.count == 1 ? "This file’s" : "These files’") name or contents look like a password, key or other secret:\n\n\(names)",
                               button: isAll ? "Include and Commit" : "Leave Out and Commit", alternative: isAll ? nil : "Include and Commit")
        guard answer != .declined else { throw CancellationError() }
        return answer == .accepted && !isAll
    }

    /// The branch here may take a commit made on top of `head`.
    private func checkCheckout(at head: CommitID, branch: String?, isOwn: Bool = false, _ root: URL) async throws {
        let state = try await git.syncedCommits.state(root)
        guard !state.hasOperation else { throw GitSnapshot.Failure.refused("Finish the merge, rebase or cherry-pick on this device first.") }
        guard state.branch == branch else {
            throw GitSnapshot.Failure.refused("Another branch is checked out on this device. Switch back to \(branch ?? "the commit it was made on") first.")
        }
        guard state.head == head.value else {
            guard !isOwn else { throw GitSnapshot.Failure.refused("\(branch ?? "This device") has another commit since, so the host’s commits no longer follow it.") }
            throw GitSnapshot.Failure.refused("\(branch ?? "This device") has another commit since. Undo the commit on the host, which keeps its files, then commit again.")
        }
        // Committing them here would leave the host's own commits behind.
        guard !state.hasStaged else { throw GitSnapshot.Failure.refused("There are staged changes on this device. \(isOwn ? "Unstage" : "Commit or unstage") them first.") }
    }

    /// The versions of `paths` here, untracked files included, as Git would store them.
    private func versionsHere(_ paths: Set<String>, _ root: URL) async throws -> [String: String] {
        let preview = try await git.preview(root, [])
        let files = try await git.capture(preview, preview.untracked.filter(paths.contains), [:])
        let versions = try await git.syncedCommits.versions(paths, files.snapshot, root)
        // The same files give the same snapshot, which a host's record may be keeping.
        if let project = HostProjectIDs.known(for: root, in: projectsURL), !hosts.list.hosts.contains(where: { record(project, $0.id).baseline?.snapshot == files.snapshot }) {
            await git.release(files, root)
        }
        return versions
    }

    /// Refuse a commit that already can't be merged with the files here. Hooks and later edits can still change that,
    /// so the commit is checked again when it comes.
    private func checkMerges(_ entries: [HostChangeList.Entry], of list: HostChangeList, in folder: String, from source: HostWorktreeSource,
                             at head: CommitID, _ root: URL, _ host: ExecutionHostProfile) async throws {
        let changed = try await git.syncedCommits.state(root).changed
        let entries = entries.filter { $0.includesClientEdits || changed.contains($0.path) }
        guard !entries.isEmpty else { return }
        let here = try await versionsHere(Set(entries.map(\.path)), root)
        let files = entries.map { SyncedFile(path: $0.path, base: $0.before, here: here[$0.path], there: $0.after) }.filter { $0.simpleOutcome == nil }
        let mergeable = files.filter { !$0.blobs.isEmpty }
        var contents: [String: Data] = [:], unknown: Set<String> = []
        if !mergeable.isEmpty {
            contents = try await git.blobs(Set(mergeable.flatMap(\.blobs)), root)
            let sent = try await source.contents(of: Set(mergeable.map(\.path)), in: list, folder: folder, approved: [])
            for file in mergeable {
                guard let version = sent.files[file.path], let base = version.before, let there = version.after else { continue }
                contents[String(file.base.split(separator: " ")[1])] = base
                contents[String(file.there.split(separator: " ")[1])] = there
            }
            // Not sent before the commit, as they may hold secrets or there are too many.
            unknown = Set(sent.omitted.filter { $0.reason.canCopyAnyway || $0.reason == .overLimit }.map(\.path))
        }
        let conflicts = files.filter { !unknown.contains($0.path) && $0.outcome(contents) == nil }.map(\.path)
        guard conflicts.isEmpty else {
            throw GitSnapshot.Failure.refused("\(Self.names(conflicts)) changed here and on \(host.name) in ways that can’t be merged. Nothing was committed. Settle that with Apply Locally or Retrieve Changes…, then commit again.")
        }
    }

    private static func names(_ paths: [String]) -> String {
        paths.sorted().prefix(3).joined(separator: ", ") + (paths.count > 3 ? " and \(paths.count - 3) more" : "")
    }

    /// What happens to each file here that `made` has too and that isn't simply as the last commit has it. `commit` is `made` or that commit signed.
    private func settle(_ made: SyncedCommit, as commit: CommitID, isOwn: Bool, _ root: URL) async throws -> [SettledFile] {
        let paths = try await git.syncedCommits.state(root).changed.union(made.bases.keys)
        guard !paths.isEmpty else { return [] }
        let before = try await git.syncedCommits.versions(paths, made.parent, root), there = try await git.syncedCommits.versions(paths, commit, root)
        let committed = paths.filter { before[$0] != there[$0] || made.bases[$0] != nil }
        guard !committed.isEmpty else { return [] }
        let here = try await versionsHere(committed, root)
        let files = committed.sorted().map { SyncedFile(path: $0, base: made.bases[$0] ?? before[$0], here: here[$0], there: there[$0]) }
        let contents = try await git.blobs(Set(files.filter { $0.simpleOutcome == nil }.flatMap(\.blobs)), root)
        var settled: [SettledFile] = [], conflicts: [String] = []
        for file in files {
            if let outcome = file.outcome(contents) {
                settled.append(SettledFile(path: file.path, head: before[file.path], there: there[file.path], outcome: outcome))
            } else {
                conflicts.append(file.path)
            }
        }
        guard conflicts.isEmpty else {
            guard !isOwn else {
                throw GitSnapshot.Failure.refused("\(Self.names(conflicts)) changed here in ways that can’t be merged with the host’s commits. Undo or move those edits, then try again.")
            }
            throw GitSnapshot.Failure.refused("\(Self.names(conflicts)) changed here in ways that can’t be merged with it. Change that here and try again, or undo the commit, which keeps the host’s files.")
        }
        return settled
    }

    /// Bring `made` here, or say why it can't come yet. The next sync tries again.
    func take(_ made: SyncedCommit, _ root: URL, _ project: Identity<Workspace>, _ host: ExecutionHostProfile, _ purpose: Purpose,
              in folder: String, over connection: HostConnection) async throws {
        do { try await bring(made, onto: record(project, host.id).baseline?.branch, root, project, host, in: folder, over: connection) } catch {
            if error is CancellationError { throw error }
            if case HostConnectionError.closed = error { throw error }
            let reason = "The commit made on \(host.name) isn’t on this device yet. \(error.localizedDescription)"
            try? update(project, host.id) {
                $0.hostCommit?.problem = error.localizedDescription
                $0.isPaused = true
                $0.pending = reason
            }
            throw purpose == .background || purpose.isChat ? Paused(reason: reason) : GitSnapshot.Failure.refused(reason)
        }
    }

    /// Bring commits made on `host` without Pre here as they are, or change nothing and say why not.
    func bring(_ commits: HostChanges.Commits, onto branch: String?, _ root: URL, _ project: Identity<Workspace>, _ host: ExecutionHostProfile,
               in folder: String, over connection: HostConnection) async throws {
        do { try await bring(commits.range, onto: branch, isOwn: true, root, project, host, in: folder, over: connection) } catch {
            await git.branches.forget(folder, root)
            throw error
        }
    }

    /// `isOwn`: made there without Pre, so nothing is signed again.
    private func bring(_ made: SyncedCommit, onto branch: String?, isOwn: Bool = false, _ root: URL, _ project: Identity<Workspace>, _ host: ExecutionHostProfile,
                       in folder: String, over connection: HostConnection) async throws {
        // Checked before anything is copied: the host names files in the commit that nobody chose.
        guard made.additions == nil else { throw GitSnapshot.Failure.refused("A hook added files you didn’t choose. Undo the commit, check the files, then commit again.") }
        try await checkCheckout(at: made.parent, branch: branch, isOwn: isOwn, root)
        activity[host.id] = isOwn ? "Bringing commits here…" : "Bringing the commit here…"
        try await receive(made.commit, of: folder, root, over: connection)
        let commit: CommitID
        do { commit = isOwn ? made.commit : try await git.syncedCommits.signed(made.commit, root) } catch {
            throw GitSnapshot.Failure.refused("It couldn’t be signed. \(error.localizedDescription)")
        }
        // Copying and signing can take a while.
        try await checkCheckout(at: made.parent, branch: branch, isOwn: isOwn, root)
        try checkWanted()
        try await git.syncedCommits.fastForward(commit, try await settle(made, as: commit, isOwn: isOwn, root), root)
        try? update(project, host.id) {
            $0.hostCommit?.returned = commit
            $0.hostCommit?.problem = nil
        }
        await git.branches.forget(folder, root)
        checkoutMoved?(root)
    }

    /// Bring commits an agent or a terminal made in the synced folder to the branch here, then sync again.
    func bringCommits(root: URL, on host: ExecutionHostProfile) async throws {
        try await ready(for: root, on: host, purpose: .bringCommits).connection.close()
    }

    /// Take back the commit on `host` that isn't here yet and keep every edit there. Returns its message.
    func undoSyncedCommit(root: URL, on host: ExecutionHostProfile) async throws -> String? {
        let message: String? = try await inTurn { [self] in
            let project = try HostProjectIDs.identity(for: root, in: projectsURL)
            guard let asked = hostCommit(root: root, host: host.id), let made = asked.made else { return nil }
            activity[host.id] = "Undoing the commit…"
            defer { activity[host.id] = nil }
            let connection = try await hosts.backend.open(host, workspace: project) { _ in }
            defer { connection.close() }
            let folder = try await connection.syncedFolder(host: host.id)
            do { try await connection.undoSyncedCommit(made.commit) } catch HostConnectionError.failure(.folderHeld) {
                throw GitSnapshot.Failure.refused("An agent is editing files in the synced copy. Try again when it’s done.")
            }
            try update(project, host.id) {
                $0.hostCommit = nil
                $0.isPaused = nil
                $0.pending = nil
            }
            if let folder { await git.branches.forget(Self.id(folder.worktree), root) }
            return asked.message
        }
        // Commits made here meanwhile go there now. If that can't happen yet, the next sync does it.
        try? await ready(for: root, on: host, purpose: .background).connection.close()
        return message
    }
}
