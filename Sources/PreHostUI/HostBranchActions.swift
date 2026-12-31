import EditorCore
import Foundation
import PreCore
import PreHostClient

/// What can be done with a branch's worktree on a host, besides running and committing there.
extension HostBranchSync {
    /// Bring the host's commits to the branch here. Files in the way are named, and then nothing changes.
    public func pull(_ branch: String, _ context: HostBranchContext, on host: ExecutionHostProfile) async {
        await act("Couldn’t Bring Commits Here", on: host) { [self] in
            try await connected(context.root, host, "Bringing commits here…") { connection in
                try await list(context.root, host, over: connection)
                guard let standing = try await compare(branch, bringing: true, context, host, over: connection) else {
                    throw refused("“\(branch)” has nothing to bring here from \(host.name) now.")
                }
                guard standing.blocking.isEmpty else { throw refused(Self.inTheWay(standing.blocking, host: host.name)) }
                guard standing.relation != .diverged else { throw refused("“\(branch)” has new commits on both sides. Choose how to combine them first.") }
            }
        }
    }

    /// After a merge fails, one in progress then has to be that merge.
    private func requireNoOperation(_ context: HostBranchContext) async throws {
        guard let operation = try await context.service.operation() else { return }
        let name = switch operation {
        case .merge: "merge"
        case .rebase: "rebase"
        case .cherryPick: "cherry-pick"
        }
        throw refused("A \(name) is in progress on this device. Finish or cancel it first.")
    }

    // MARK: Divergence

    public func resolve(_ resolution: Resolution, _ branch: String, _ context: HostBranchContext, on host: ExecutionHostProfile) async {
        let failure = switch resolution {
        case .mergeHostIntoLocal, .mergeLocalIntoHost: "Couldn’t Merge “\(branch)”"
        case .resetHost: "Couldn’t Reset “\(branch)”"
        }
        await act(failure, on: host) { try await self.resolveNow(resolution, branch, context, host) }
    }

    /// Throws `CancellationError` once the person declined, or has conflicts to resolve.
    func resolveNow(_ resolution: Resolution, _ branch: String, _ context: HostBranchContext, _ host: ExecutionHostProfile) async throws {
        let root = context.root
        switch resolution {
        case .mergeHostIntoLocal:
            try await requireNoOperation(context)
            guard try await context.branch() == branch else { throw refused("Switch to “\(branch)” on this device to merge into it.") }
            let head = try await connected(root, host, "Merging \(host.name)’s commits…") { connection in
                try await list(root, host, over: connection)
                guard let head = status(of: branch, root: root, host: host.id)?.head else { throw refused("“\(branch)” has no worktree on \(host.name) any more.") }
                try await receive(head, of: branch, root, host.id, over: connection)
                return head
            }
            let message = "Merge device and host commits on \(branch)"
            do { try await context.changeCheckout { try await $0.mergeCommit(head.value, message: message) } } catch {
                guard try await context.service.operation() != nil else { throw error }
                await tell("Resolve the Conflicts to Continue", "The merge is in progress on this device. Resolve the conflicts in Changes and commit, then run on \(host.name) again.")
                throw CancellationError()
            }
            try await connected(root, host) { _ = try await compare(branch, context, host, over: $0) }

        case .mergeLocalIntoHost:
            let local = try await tip(branch, root)
            try await mergeOnHost(local, of: branch, into: branch, context, host)

        case .resetHost:
            let (local, seen, standing) = try await connected(root, host, "Checking \(host.name)…") { connection in
                try await list(root, host, over: connection)
                let standing = try await compare(branch, context, host, over: connection)
                guard let seen = status(of: branch, root: root, host: host.id) else { throw refused("“\(branch)” has no worktree on \(host.name) any more.") }
                if let problem = seen.problem { throw refused(problem) }
                return (try await tip(branch, root), seen, standing)
            }
            var lost: [String] = []
            if let commits = standing?.hostCommits, !commits.isEmpty {
                lost.append((commits.count == 1 ? "1 commit that’s only there" : "\(commits.count) commits that are only there") + ":\n" + Self.names(commits))
            } else if seen.hookAdditions != nil { lost.append("Its last commit, which this device doesn’t have.") }
            let files = (seen.changedFiles ?? 0) + seen.stagedOnly
            if files > 0 { lost.append(files == 1 ? "1 uncommitted file" : "\(files) uncommitted files") }
            if let operation = seen.operation { lost.append("The \(operation) in progress") }
            activity[host.id] = nil
            guard await ask("Reset “\(branch)” on \(host.name)?",
                            "The worktree there becomes exactly your latest commit here. " + (lost.isEmpty ? "Nothing there is lost." : "This is lost:\n\n" + lost.joined(separator: "\n\n"))
                                + "\n\nIgnored files stay.",
                            button: "Reset Host to Local", isDestructive: true) == .accepted else { throw CancellationError() }
            try await connected(root, host, "Resetting “\(branch)”…") { connection in
                try await send(local, root, over: connection)
                // Refused if anything there changed since it was looked at.
                _ = try await connection.resetBranchWorktree(seen, to: local)
                try await list(root, host, over: connection)
                try await compare(branch, context, host, over: connection)
            }
        }
    }

    /// Merge a commit of `source` here into the host's `branch`. Without conflicts the result comes here too. With them the merge
    /// stays in progress there to resolve, and this throws `CancellationError`.
    private func mergeOnHost(_ commit: CommitID, of source: String, into branch: String, _ context: HostBranchContext, _ host: ExecutionHostProfile) async throws {
        let author = try await git.identity(context.root)
        try await combineOnHost(commit, "merge", of: source, into: branch, context, host) {
            try await $0.merge(commit, of: source, intoBranch: branch, author: author)
        }
    }

    /// Runs `body`, a merge or cherry-pick of a commit here, on the host. `source` is the branch merged.
    private func combineOnHost(_ commit: CommitID, _ verb: String, of source: String? = nil, into branch: String, _ context: HostBranchContext, _ host: ExecutionHostProfile,
                               _ body: (HostConnection) async throws -> BranchMergeResult) async throws {
        let root = context.root
        let result = try await connected(root, host, verb == "merge" ? "Merging on \(host.name)…" : "Cherry-picking on \(host.name)…") { connection in
            try await send(commit, root, over: connection)
            let result = try await body(connection)
            try await list(root, host, over: connection)
            guard result.conflicts.isEmpty else { return result }
            if let standing = try await compare(branch, bringing: true, context, host, over: connection), !standing.blocking.isEmpty {
                throw refused("The \(verb) was made on \(host.name). " + Self.inTheWay(standing.blocking, host: host.name).replacingOccurrences(of: " Nothing was changed.", with: ""))
            }
            return result
        }
        guard !result.conflicts.isEmpty else { return }
        activity[host.id] = nil
        switch await ask("“\(branch)” Has Conflicts on \(host.name)",
                         "\(Self.names(result.conflicts))\n\nThe \(verb) is in progress there. Resolve with Chat opens a new chat in that worktree, with a prompt for you to review and send.",
                         button: "Resolve with Chat", alternative: Self.cancelTitle(verb), isAlternativeDestructive: true, cancel: "Later") {
        case .accepted: openResolvingChat(branch, result.conflicts, verb, merging: source, on: host)
        case .alternative: try await cancelMergeNow(branch, context, host)
        case .declined: break
        }
        throw CancellationError()
    }

    static func cancelTitle(_ verb: String) -> String { verb == "merge" ? "Cancel Merge" : "Cancel Cherry-Pick" }

    /// A new chat in the worktree with a prompt about its conflicts, not sent.
    func openResolvingChat(_ branch: String, _ conflicts: [String], _ verb: String = "merge", merging source: String? = nil, on host: ExecutionHostProfile) {
        let merge = switch source {
        case _ where verb != "merge": "A \(verb) onto \(branch) is in progress"
        case nil: "A merge into \(branch) is in progress"
        case branch: "I’m merging commits from my device into \(branch). The merge is in progress"
        case let source?: "I’m merging \(source) into \(branch). The merge is in progress"
        }
        openChat?(HostBranchPlace(host: host.id, branch: branch), """
            \(merge) and these files have conflicts:

            \(conflicts.map { "- " + $0 }.joined(separator: "\n"))

            Resolve them, keeping what both sides meant to do, and stage each file once it’s resolved. Then tell me what you decided for each file. Don’t commit or abort the \(verb). I’ll review and commit it.
            """)
    }

    public func cancelMerge(_ branch: String, _ context: HostBranchContext, on host: ExecutionHostProfile) async {
        let isPick = status(of: branch, root: context.root, host: host.id)?.operation == "cherry-pick", name = isPick ? "Cherry-Pick" : "Merge"
        await act("Couldn’t Cancel the \(name)", on: host) { [self] in
            guard await ask("Cancel the \(name) in “\(branch)” on \(host.name)?", "The worktree goes back to its last commit. Everything done to resolve conflicts is lost.",
                            button: "Cancel \(name)", isDestructive: true, cancel: "Not Now") == .accepted else { return }
            try await cancelMergeNow(branch, context, host)
        }
    }

    private func cancelMergeNow(_ branch: String, _ context: HostBranchContext, _ host: ExecutionHostProfile) async throws {
        try await connected(context.root, host, "Canceling…") {
            try await $0.cancelMerge(inBranch: branch)
            try await list(context.root, host, over: $0)
        }
    }

    // MARK: Merging another branch here

    /// Merge `source` into the branch checked out here. With a host chosen for this workspace, that happens in the branch's worktree there
    /// and the result comes here. Without one, only this device is involved.
    @discardableResult
    public func merge(_ source: String, on host: ExecutionHostProfile?, _ context: HostBranchContext) async -> BranchMerge.Phase? {
        lastAnswer = .now
        defer { if let host { activity[host.id] = nil } }
        do {
            return try await inTurn { [self] in
                try await requireNoOperation(context)
                return if let host { try await mergeThere(source, host, context) } else { try await mergeHere(source, context) }
            }
        } catch {
            if !Self.isDeclined(error) { await tell("Couldn’t Merge “\(source)”", error.localizedDescription) }
            return nil
        }
    }

    private func mergeHere(_ source: String, _ context: HostBranchContext) async throws -> BranchMerge.Phase {
        let before = try await context.service.status()
        do { try await context.changeCheckout { try await $0.merge(source) } } catch {
            guard (try? await context.service.operation()) == .merge else { throw error }
            // A hook can stop the commit even with no conflicts. Keep its explanation.
            if (try? await context.service.status().changes.contains(where: \.conflicted)) != true {
                await tell("Couldn’t Finish Merging “\(source)”", error.localizedDescription)
            }
            return .needsCommit
        }
        let head = try await context.service.status().oid
        return .finished(head: head, alreadyUpToDate: head == before.oid)
    }

    private func mergeThere(_ source: String, _ host: ExecutionHostProfile, _ context: HostBranchContext) async throws -> BranchMerge.Phase {
        let root = context.root
        guard let target = try await context.branch() else { throw refused("Check out a branch first, then merge.") }
        if try !approvedHosts(root: root).contains(where: { $0.id == host.id }) { try await approve(target, host, .merge(source), root) { true } }
        let there = try await connected(root, host, "Checking “\(source)”…") { connection in
            let ours = try await tip(target, root)
            try await send(ours, root, over: connection)
            let ensured = try await ensureWorkspace(target, at: ours, root: root, host: host, over: connection)
            let there = try await list(root, host, over: connection).first { $0.branch == source }
            try requireSettled(ensured.status, host)
            guard ensured.status.isClean else { throw refused("“\(target)” has uncommitted changes on \(host.name). Commit them in Changes first, then merge again.") }
            if ensured.relation == .localAhead { throw refused("Your latest commits on “\(target)” can’t go to \(host.name) now. " + (ensured.hold.map { Self.explanation($0) } ?? "")) }
            try await match(target, context, host, over: connection)
            if let there {
                try requireSettled(there, host)
                try await match(source, context, host, over: connection)
            }
            return there
        }
        let ours = try await tip(target, root), theirs = try await tip(source, root)
        let relation = try await git.transfers.relation(theirs, ours, root), isMerged = relation == .equal || relation == .remoteAhead
        // A merge takes commits only, so these would be left behind without a word.
        if let there, !there.isClean {
            let files = (there.changedFiles ?? 0) + there.stagedOnly
            activity[host.id] = nil
            switch await ask("“\(source)” Has Uncommitted Files on \(host.name)",
                             "\(files == 1 ? "1 file there isn’t" : "\(files) files there aren’t") committed, so merging leaves \(files == 1 ? "it" : "them") out. "
                                 + "Show in Changes lists \(files == 1 ? "it" : "them") to commit. Then merge again."
                                 + (isMerged ? " “\(target)” already has every commit of “\(source)”." : ""),
                             button: "Show in Changes", alternative: isMerged ? nil : "Merge Without Them") {
            case .accepted:
                shown = HostBranchPlace(host: host.id, branch: source)
                throw CancellationError()
            case .declined: throw CancellationError()
            case .alternative: break
            }
        }
        if !isMerged { try await mergeOnHost(theirs, of: source, into: target, context, host) }
        return .finished(head: try await context.service.status().oid, alreadyUpToDate: isMerged)
    }

    // MARK: Merging the branch here into another

    /// Switch to `target` and merge the branch checked out here into it, on `host` if one is chosen. What could stop this is checked
    /// before anything changes. `switched` runs once `target` is checked out.
    public func mergeCurrent(into target: String, on host: ExecutionHostProfile?, _ context: HostBranchContext, switched: @escaping () -> Void) async -> BranchMerge? {
        lastAnswer = .now
        defer { if let host { activity[host.id] = nil } }
        var hasSwitched = false
        do {
            return try await inTurn { [self] in
                let source = try await checkMerge(into: target, host, context)
                try await context.changeCheckout { try await $0.switchBranch(target) }
                hasSwitched = true
                switched()
                var merge = BranchMerge(source: source, target: target)
                merge.phase = if let host { try await mergeThere(source, host, context) } else { try await mergeHere(source, context) }
                return merge
            }
        } catch {
            if !Self.isDeclined(error) {
                await tell("Couldn’t Merge into “\(target)”", error.localizedDescription + (hasSwitched ? "\n\n“\(target)” is checked out now." : ""))
            }
            return nil
        }
    }

    /// The branch to merge, once nothing known would stop it or be left behind.
    private func checkMerge(into target: String, _ host: ExecutionHostProfile?, _ context: HostBranchContext) async throws -> String {
        let root = context.root, source = try await checkSource(for: target, context)
        guard let host else { return source }
        if try !approvedHosts(root: root).contains(where: { $0.id == host.id }) { try await approve(target, host, .merge(source), root) { true } }
        let list = try await connected(root, host, "Checking \(host.name)…") { connection in
            let list = try await self.list(root, host, over: connection).filter { [source, target].contains($0.branch) }
            for status in list where status.problem == nil {
                guard try await compare(status.branch, context, host, over: connection)?.relation != .diverged else {
                    throw refused("“\(status.branch)” has new commits here and on \(host.name). \(status.branch == source ? "Combine" : "Switch to it and combine") them in Changes first. Nothing was changed.")
                }
            }
            return list
        }
        for status in list {
            try requireSettled(status, host)
            guard status.isClean else { throw refused("“\(status.branch)” has uncommitted files on \(host.name). Commit them in Changes first. Nothing was changed.") }
        }
        return source
    }

    /// The branch checked out here, with every file committed, so it can be merged into `target`.
    private func checkSource(for target: String, _ context: HostBranchContext) async throws -> String {
        try await requireNoOperation(context)
        guard let source = try await context.branch(), source != target else { throw refused("Check out the branch to merge first.") }
        _ = try await tip(target, context.root)
        guard try await context.service.status().changes.isEmpty, context.drafts().isEmpty else {
            throw refused("“\(source)” has uncommitted or unsaved files on this device. Commit or discard them first. Nothing was changed.")
        }
        return source
    }

    /// Merge `base` into the branch checked out here, on `host` if one is chosen, then move `base` on this device forward to the result,
    /// with the files of the checkout that has it. The branch here stays checked out. Conflicts stop it after the first half.
    public func syncAndMerge(_ base: String, on host: ExecutionHostProfile?, _ context: HostBranchContext) async -> BranchMerge? {
        lastAnswer = .now
        defer { if let host { activity[host.id] = nil } }
        var isUpdated = false
        do {
            return try await inTurn { [self] in
                let root = context.root, source = try await checkSource(for: base, context)
                if let holder = context.holder(base) { try await checkHolder(holder, of: base, merging: source) }
                let before = try await tip(base, root)
                let update = if let host { try await mergeThere(base, host, context) } else { try await mergeHere(base, context) }
                guard case .finished = update else {
                    var merge = BranchMerge(source: base, target: source)
                    merge.phase = update
                    merge.note = "“\(base)” hasn’t changed yet. After the merge commit, choose Sync “\(base)” and Merge again."
                    return merge
                }
                isUpdated = true
                let result = try await tip(source, root), blocking = try await move(base, to: result, context)
                guard blocking.isEmpty else {
                    throw refused("These files are in the way where “\(base)” is checked out:\n\n\(Self.names(blocking))\n\nCommit, move or discard them, then try again.")
                }
                var merge = BranchMerge(source: source, target: base, staysOnSource: true)
                merge.phase = .finished(head: result.value, alreadyUpToDate: before == result)
                return merge
            }
        } catch {
            if !Self.isDeclined(error) {
                await tell("Couldn’t Merge into “\(base)”", error.localizedDescription + (isUpdated ? "\n\nYour branch has the latest of “\(base)” now, but “\(base)” doesn’t have your commits yet." : ""))
            }
            return nil
        }
    }

    /// Refuses when the checkout that has `base` is in use, or has files in the way of what `source` changed.
    private func checkHolder(_ holder: HostBranchContext, of base: String, merging source: String) async throws {
        guard !holder.isBusy() else { throw refused("Something is still running where “\(base)” is checked out. Stop it first. Nothing was changed.") }
        guard try await holder.service.operation() == nil else {
            throw refused("A merge, rebase or cherry-pick is in progress where “\(base)” is checked out. Finish or cancel it first. Nothing was changed.")
        }
        let ours = "refs/heads/" + source, theirs = "refs/heads/" + base
        let files = try await holder.service.compareBranch(base: theirs, branch: ours).files
        // Files both branches changed or added are committed there, so they're for the merge to settle.
        let committed = try await holder.service.compareBranch(base: ours, branch: theirs).files.filter { $0.status != "D" }.map(\.path)
        var changes: [(path: String, status: Character)] = []
        for file in files {
            if file.status == "R", let original = file.original { changes.append((original, "D")) }
            changes.append((file.path, "RC".contains(file.status) ? "A" : file.status))
        }
        let edited = Set(try await holder.service.status().changes.flatMap { [$0.path] + ($0.original.map { [$0] } ?? []) }).union(holder.drafts())
        let blocking = WorktreeFiles.inTheWay(of: changes, edited: edited, at: holder.root.path).filter { file in
            edited.contains(file) || !committed.contains { $0 == file || $0.hasPrefix(file + "/") }
        }
        guard blocking.isEmpty else {
            throw refused("These files are in the way where “\(base)” is checked out:\n\n\(Self.names(blocking))\n\nCommit, move or discard them, then try again. Nothing was changed.")
        }
    }

    /// Nothing there that someone has to finish or decide first.
    private func requireSettled(_ status: BranchWorktreeStatus, _ host: ExecutionHostProfile) throws {
        if let problem = status.problem { throw refused(problem) }
        if let operation = status.operation { throw refused("A \(operation) is in progress in “\(status.branch)” on \(host.name). Finish or cancel it first.") }
        guard status.hookAdditions == nil else {
            throw refused("A hook on \(host.name) added files to the last commit on “\(status.branch)”. Switch to it and choose Undo Commit or Keep Commit in Changes first.")
        }
    }

    /// Send commits from here to the branch's worktree, made if there's none, and bring the host's here. Afterwards both sides are at the
    /// same commit, and nothing there is unfinished.
    @discardableResult
    private func level(_ branch: String, _ context: HostBranchContext, _ host: ExecutionHostProfile, over connection: HostConnection) async throws -> BranchWorktreeStatus {
        let root = context.root, ours = try await tip(branch, root)
        try await send(ours, root, over: connection)
        let ensured = try await ensureWorkspace(branch, at: ours, root: context.root, host: host, over: connection)
        try await list(root, host, over: connection)
        try requireSettled(ensured.status, host)
        if ensured.relation == .localAhead { throw refused("Your latest commits on “\(branch)” can’t go to \(host.name) now. " + (ensured.hold.map { Self.explanation($0) } ?? "")) }
        try await match(branch, context, host, over: connection)
        guard let status = status(of: branch, root: root, host: host.id) else { throw refused("“\(branch)” has no worktree on \(host.name) any more.") }
        return status
    }

    /// Bring the host's commits on `branch` here. Afterwards the branch here has everything the host's has.
    private func match(_ branch: String, _ context: HostBranchContext, _ host: ExecutionHostProfile, over connection: HostConnection) async throws {
        guard let standing = try await compare(branch, bringing: true, context, host, over: connection) else { return }
        guard standing.blocking.isEmpty else { throw refused(Self.inTheWay(standing.blocking, host: host.name)) }
        guard standing.relation != .diverged else { throw refused("“\(branch)” has new commits here and on \(host.name). Switch to it and combine them in Changes first.") }
    }

    /// Why commits from here can't go to a worktree now.
    static func explanation(_ hold: EnsuredBranchWorktree.Hold) -> String {
        switch hold {
        case .uncommittedEdits: "The worktree has uncommitted edits."
        case .operation(let name): "A \(name) is in progress there."
        case .running: "A task or an agent is working there."
        case .ignoredFiles(let files): "Ignored files there would be overwritten: \(files.prefix(5).joined(separator: ", "))\(files.count > 5 ? " and \(files.count - 5) more" : "")."
        }
    }

    // MARK: Moving uncommitted files there

    /// Move uncommitted files here to the branch's worktree on `host`, where they stay uncommitted. They go from here only once the
    /// host has all of them.
    public func moveEdits(_ changes: [GitChange], to host: ExecutionHostProfile, _ context: HostBranchContext) async {
        await act("Couldn’t Move Files to \(host.name)", on: host) { [self] in
            guard let branch = try await context.branch() else { throw refused("Check out a branch first.") }
            if try !approvedHosts(root: context.root).contains(where: { $0.id == host.id }) { try await approve(branch, host, .move, context.root) { true } }
            try await moveNow(changes, of: branch, context, host)
        }
    }

    func moveNow(_ changes: [GitChange], of branch: String, _ context: HostBranchContext, _ host: ExecutionHostProfile) async throws {
        let root = context.root
        try await requireNoOperation(context)
        guard try await context.branch() == branch else { throw refused("Another branch was checked out here. Nothing was moved.") }
        let paths = Set(changes.flatMap { [$0.path, $0.original].compactMap { $0 } }).sorted()
        if let path = paths.first(where: GitSnapshot.isPrivate) { throw refused("\(path) is Pre’s own and never goes to a host. Move the other files one by one.") }
        if let path = paths.first(where: { $0.hasSuffix("/") }) { throw refused("\(path) is a repository of its own and can’t be moved.") }
        let unsaved = context.drafts().intersection(paths).sorted()
        guard unsaved.isEmpty else { throw refused("These files have unsaved edits:\n\n\(Self.names(unsaved))\n\nSave them, then try again.") }
        try await connected(root, host, "Moving files to \(host.name)…") { connection in
            try await level(branch, context, host, over: connection)
            let snapshot = try await git.transfers.snapshot(paths, root)
            try await send(snapshot, root, over: connection)
            try await connection.moveEdits(snapshot, intoBranch: branch)
            let transfers = git.transfers
            try await context.changeCheckout { _ in try await transfers.discard(snapshot, paths, root) }
            try await list(root, host, over: connection)
            try await compare(branch, context, host, over: connection)
            // The same number of files may have other contents now.
            workEnded[host.id, default: 0] += 1
        }
    }

    // MARK: Changing the branch there

    /// Runs `body` with the branch checked out here, once this project may use `host`.
    private func change(_ failure: String, _ context: HostBranchContext, on host: ExecutionHostProfile, _ body: @escaping (String) async throws -> Void) async -> Bool {
        await act(failure, on: host) { [self] in
            guard let branch = try await context.branch() else { throw refused("Check out a branch first.") }
            try await requireNoOperation(context)
            if try !approvedHosts(root: context.root).contains(where: { $0.id == host.id }) { try await approve(branch, host, .change, context.root) { true } }
            try await body(branch)
        }
    }

    /// Get both sides to the same commit. Returns its branch and the commit, or nil when that didn't work and the person was told why.
    func prepareToAmend(_ context: HostBranchContext, on host: ExecutionHostProfile) async -> (branch: String, commit: CommitID)? {
        var found: (String, CommitID)?
        _ = await change("Couldn’t Amend", context, on: host) { [self] branch in
            let status = try await connected(context.root, host, "Checking “\(branch)”…") { try await level(branch, context, host, over: $0) }
            found = status.head.map { (branch, $0) }
        }
        return found
    }

    /// Take the last commit, which has to be `commit`, off the branch on both sides. Its changes stay on the host, uncommitted. Returns the
    /// branch and the commit's message, or nil when nothing was undone.
    func undoCommit(_ commit: String, _ context: HostBranchContext, on host: ExecutionHostProfile) async -> (branch: String, message: String)? {
        var undone: (String, String)?
        _ = await change("Couldn’t Undo the Commit", context, on: host) { [self] branch in
            let root = context.root
            try await connected(root, host, "Undoing the commit…") { connection in
                let status = try await level(branch, context, host, over: connection), commit = try CommitID(commit)
                guard status.head == commit else { throw refused("“\(branch)” has a newer commit. Nothing was undone.") }
                let detail = try await context.service.commitDetail(commit.value)
                guard let first = detail.parents.first else { throw refused("The first commit of a branch can’t be undone on a host.") }
                // Here first: if the host then refuses or can't be reached, its commit just comes back.
                let blocking = try await move(branch, to: CommitID(first), replacing: commit, context)
                guard blocking.isEmpty else { throw refused(Self.inTheWay(blocking, host: host.name)) }
                do { try await connection.undoCommit(commit, inBranch: branch) } catch {
                    _ = try? await list(root, host, over: connection)
                    _ = try? await compare(branch, bringing: true, context, host, over: connection)
                    throw error
                }
                undone = (branch, detail.message)
                try await list(root, host, over: connection)
                try await compare(branch, context, host, over: connection)
            }
        }
        return undone
    }

    /// Apply the change of a commit here, or of a branch's last one, to the branch checked out here, on the host. The result comes here too.
    public func cherryPick(_ ref: String, _ context: HostBranchContext, on host: ExecutionHostProfile) async {
        _ = await change("Couldn’t Cherry-Pick", context, on: host) { [self] branch in
            let detail = try await context.service.commitDetail(ref), commit = try CommitID(detail.id), author = try await git.identity(context.root)
            guard detail.parents.count < 2 else { throw refused("\(detail.id.prefix(7)) is a merge, which can’t be cherry-picked. Pick the commits it merged instead.") }
            let status = try await connected(context.root, host, "Checking “\(branch)”…") { try await level(branch, context, host, over: $0) }
            guard status.isClean else { throw refused("“\(branch)” has uncommitted changes on \(host.name). Commit them in Changes first, then cherry-pick again.") }
            try await combineOnHost(commit, "cherry-pick", into: branch, context, host) { try await $0.cherryPick(commit, ontoBranch: branch, author: author) }
        }
    }

    /// Give every file on the host the version it has in `commit`, uncommitted, after asking. Returns the branch, or nil when nothing changed.
    func restore(_ commit: String, _ context: HostBranchContext, on host: ExecutionHostProfile) async -> String? {
        var restored: String?
        _ = await change("Couldn’t Revert", context, on: host) { [self] branch in
            let root = context.root, commit = try CommitID(commit)
            let seen = try await connected(root, host, "Checking “\(branch)”…") { connection in
                let status = try await level(branch, context, host, over: connection)
                try await send(commit, root, over: connection)
                return status
            }
            let files = (seen.changedFiles ?? 0) + seen.stagedOnly
            activity[host.id] = nil
            guard await ask("Revert “\(branch)” to \(commit.value.prefix(7)) on \(host.name)?",
                            "Every file there gets the version it has in this commit, for you to review and commit. Newer commits stay in the history."
                                + (files == 0 ? "" : "\n\nThis replaces changes in \(files == 1 ? "1 uncommitted file" : "\(files) uncommitted files") there. New files that aren’t in this commit stay."),
                            button: "Revert", isDestructive: files > 0) == .accepted else { throw CancellationError() }
            try await connected(root, host, "Reverting…") { connection in
                // Refused if anything there changed since it was looked at.
                try await connection.restore(seen, to: commit)
                try await list(root, host, over: connection)
            }
            // The same number of files may have other contents now.
            workEnded[host.id, default: 0] += 1
            restored = branch
        }
        return restored
    }

    /// Send new commits here, such as pulled ones, to the branch's worktree.
    public func sendCommits(_ context: HostBranchContext, on host: ExecutionHostProfile) async {
        _ = await change("Couldn’t Send Commits to \(host.name)", context, on: host) { [self] branch in
            try await connected(context.root, host, "Sending commits…") { try await level(branch, context, host, over: $0) }
        }
    }

    /// The same after a pull, if there's a worktree. It asks and says nothing: Changes shows commits that couldn't go.
    public func sendPulled(_ context: HostBranchContext, on host: ExecutionHostProfile) async {
        try? await inTurn { [self] in
            defer { activity[host.id] = nil }
            guard try approvedHosts(root: context.root).contains(where: { $0.id == host.id }), let branch = try await context.branch() else { return }
            try await connected(context.root, host, "Sending commits…") { connection in
                guard try await list(context.root, host, over: connection).contains(where: { $0.branch == branch }) else { return }
                let ours = try await tip(branch, context.root)
                try await send(ours, context.root, over: connection)
                _ = try await ensureWorkspace(branch, at: ours, root: context.root, host: host, over: connection)
                try await list(context.root, host, over: connection)
                try await compare(branch, context, host, over: connection)
            }
        }
    }

    // MARK: Cleaning and deleting

    public func clean(_ branch: String, _ context: HostBranchContext, on host: ExecutionHostProfile) async {
        await act("Couldn’t Clean “\(branch)”", on: host) { [self] in
            guard await ask("Clean “\(branch)” on \(host.name)?",
                            "Files Git ignores there, such as build output, dependencies and .env files, are deleted. Changes, commits and Pre’s own files stay.",
                            button: "Clean Ignored Files", isDestructive: true) == .accepted else { return }
            try await connected(context.root, host, "Cleaning “\(branch)”…") { try await $0.cleanBranchWorktree(branch) }
        }
    }

    /// The host refuses while anything runs there, and says what would be lost, which is then asked about.
    public func delete(_ branch: String, _ context: HostBranchContext, on host: ExecutionHostProfile) async {
        await act("Couldn’t Delete “\(branch)” from \(host.name)", on: host) { [self] in
            let isHere = try await git.transfers.tip(branch, context.root) != nil
            guard await ask("Delete “\(branch)” from \(host.name)?",
                            "Its folder and its branch are deleted there. " + (isHere ? "The branch on this device stays, and running there again makes a new one. " : "")
                                + "Chats that ran in it stay readable.",
                            button: "Delete Worktree", isDestructive: true) == .accepted else { return }
            try await deleteAsking(branch, context.root, host, git: context.root)
        }
    }

    /// Delete a branch here and on the workspace's host, after asking once with everything that would be lost. Nothing goes here unless
    /// it's gone there. Other hosts that have it are asked about afterwards.
    public func deleteBranch(_ branch: String, on host: ExecutionHostProfile, _ context: HostBranchContext) async {
        let root = context.root
        let isDeleted = await act("Couldn’t Delete “\(branch)”", on: host) { [self] in
            let checkout = try await context.service.status()
            guard checkout.branch != branch else { throw refused("“\(branch)” is checked out here. Switch to another branch first.") }
            // Git would refuse here, after the host's copy is gone.
            @MainActor func requireUnused() throws {
                guard !GitWorktree.isBranchInUse(branch, root: root) else {
                    throw refused("“\(branch)” is open, or in an unfinished rebase or bisect, in a checkout on this device. Finish that or switch that checkout to another branch first. Nothing was deleted.")
                }
            }
            try requireUnused()
            let local = try await tip(branch, root), current = try CommitID(checkout.oid)
            @MainActor func look() async throws -> (BranchWorktreeStatus?, HostBranchStanding?) {
                guard try approvedHosts(root: root).contains(where: { $0.id == host.id }) else { return (nil, nil) }
                return try await connected(root, host, "Checking \(host.name)…") { connection in
                    guard let status = try await list(root, host, over: connection).first(where: { $0.branch == branch }) else { return (nil, nil) }
                    if let problem = status.problem { throw refused(problem) }
                    guard !status.inUse, !status.isCommitting else { throw refused("Something is still running in “\(branch)” on \(host.name). Stop it first.") }
                    return (status, try await compare(branch, context, host, over: connection))
                }
            }
            let (there, standing) = try await look()
            var onlyThere: [String] = []
            if let there {
                if let commits = standing?.hostCommits, !commits.isEmpty { onlyThere.append((commits.count == 1 ? "1 commit" : "\(commits.count) commits") + " only on \(host.name):\n" + Self.names(commits)) }
                if there.hookAdditions != nil { onlyThere.append("The last commit on \(host.name), which this device doesn’t have") }
                let files = (there.changedFiles ?? 0) + there.stagedOnly
                if files > 0 { onlyThere.append("\(files == 1 ? "1 uncommitted file" : "\(files) uncommitted files") on \(host.name)") }
                if let operation = there.operation { onlyThere.append("The \(operation) in progress on \(host.name)") }
                if there.hasSavedState { onlyThere.append("Saved chats, tasks or settings in its folder on \(host.name)") }
            }
            let unmerged = try await git.transfers.subjects(local, current, root)
            let lost = (unmerged.isEmpty ? [] : [(unmerged.count == 1 ? "1 commit" : "\(unmerged.count) commits") + " not merged into “\(checkout.branch)”:\n" + Self.names(unmerged)]) + onlyThere
            activity[host.id] = nil
            guard await ask("Delete “\(branch)”\(there == nil ? "" : " Here and on \(host.name)")?",
                            (lost.isEmpty ? "Its commits are all in “\(checkout.branch)”, and nothing uncommitted is lost." : "This can be lost:\n\n" + lost.joined(separator: "\n\n"))
                                + (there == nil ? "" : "\n\nIts folder on \(host.name) is deleted too. Chats that ran in it stay readable."),
                            button: lost.isEmpty ? "Delete Branch" : "Delete and Discard", isDestructive: true) == .accepted else { throw CancellationError() }
            guard try await tip(branch, root) == local else { throw refused("“\(branch)” changed since you looked. Nothing was deleted.") }
            if let there {
                if !onlyThere.isEmpty {
                    let now = try await look().0
                    guard now?.head == there.head, now?.state == there.state, now?.operation == there.operation else {
                        throw refused("“\(branch)” changed on \(host.name) since you looked. Nothing was deleted.")
                    }
                }
                try requireUnused()
                // With nothing to lose there, the host still refuses if that changed.
                try await deleteNow(branch, root, host, discardingWork: !onlyThere.isEmpty)
            }
            // Asked about above, so Git doesn't have to.
            try await context.changeCheckout { try await $0.deleteBranch(branch, force: true) }
        }
        if isDeleted { await offerDeletion(of: branch, in: root, git: root, besides: host.id) }
    }

    /// `branch` was deleted here. Offers to delete its worktree from each host that has one, and then says what stayed and why.
    public func offerDeletion(ofDeleted branch: String, _ context: HostBranchContext) async {
        await offerDeletion(of: branch, in: context.root, git: context.root)
    }

    /// The checkout at `removed`, a linked worktree of `repository`, was deleted here. It was a project of its own on hosts, so nothing
    /// else would offer to delete what it has there.
    public func offerDeletion(ofCheckout removed: URL, in repository: URL) async {
        await offerDeletion(of: nil, in: removed, git: repository)
    }

    /// A managed workspace can share a host project with siblings. Only offer its own checkout.
    public func offerWorkspaceDeletion(_ id: UUID, name: String, removed: URL, repository: URL) async {
        await offerDeletion(of: nil, in: removed, git: repository, workspace: id, name: name)
    }

    private func offerDeletion(of branch: String?, in root: URL, git repository: URL, besides done: UUID? = nil,
                               workspace: UUID? = nil, name: String? = nil) async {
        lastAnswer = .now
        guard let approved = try? approvedHosts(root: root).filter({ $0.id != done }), !approved.isEmpty else { return }
        let name = name ?? branch ?? root.lastPathComponent
        var stayed: [String] = []
        for host in approved {
            let binding = workspace.flatMap { try? boundCheckout($0, root: root, host: host) }
            if workspace != nil && binding == nil { continue }
            func isListed(_ list: [BranchWorktreeStatus]) -> [BranchWorktreeStatus] {
                list.filter { status in
                    if let binding { return status.worktree == binding.id && status.branch == binding.branch }
                    return branch == nil || status.branch == branch
                }
            }
            let isUnknown = worktrees[Key(root: root, host: host.id)] == nil || !isListed(worktrees(root: root, host: host.id)).isEmpty
            do {
                try await inTurn { [self] in
                    defer { activity[host.id] = nil }
                    let list = isListed(try await connected(root, host, "Checking \(host.name)…") { try await self.list(root, host, over: $0) })
                    for status in list {
                        activity[host.id] = nil
                        guard !status.inUse, !status.isCommitting else {
                            stayed.append("“\(status.branch)” on \(host.name): Something is still running there.")
                            continue
                        }
                        guard await ask("Also Delete “\(status.branch)” from \(host.name)?",
                                        "You deleted \(branch == nil ? "the checkout “\(name)”" : "this branch") on this device. This deletes the branch’s folder and branch there too. Chats that ran in it stay readable.",
                                        button: "Delete Worktree", isDestructive: true, cancel: "Keep") == .accepted else { continue }
                        do { try await deleteAsking(status.branch, root, host, git: repository) } catch { stayed.append("“\(status.branch)” on \(host.name): \(error.localizedDescription)") }
                    }
                }
            } catch { if isUnknown { stayed.append("\(host.name): \(error.localizedDescription)") } }
        }
        guard !stayed.isEmpty else { return }
        await tell("“\(name)” May Still Be on a Host", stayed.joined(separator: "\n\n") + (branch == nil ? "" : "\n\nYou can delete it later in Manage Host Worktrees."))
    }

    /// Deletes it, asking first when that would lose work.
    private func deleteAsking(_ branch: String, _ root: URL, _ host: ExecutionHostProfile, git repository: URL) async throws {
        do { try await deleteNow(branch, root, host, git: repository, discardingWork: false) } catch HostConnectionError.failure(.worktreeHasWork(let work)) {
            activity[host.id] = nil
            guard await ask("Discard Work in “\(branch)”?", work, button: "Delete and Discard", isDestructive: true) == .accepted else { return }
            try await deleteNow(branch, root, host, git: repository, discardingWork: true)
        }
    }

    /// `repository` is where Git runs here, when that isn't the project's own checkout.
    func deleteNow(_ branch: String, _ root: URL, _ host: ExecutionHostProfile, git repository: URL? = nil, discardingWork: Bool) async throws {
        let repository = repository ?? root
        try await connected(root, host, "Deleting “\(branch)”…") { connection in
            // The local branches, so commits on none of them count as work.
            let haves = if let head = status(of: branch, root: root, host: host.id)?.head { try await git.transfers.known(head, repository).tips } else { [CommitID]() }
            try await connection.removeBranchWorktree(branch, haves: haves, discardingWork: discardingWork)
            await git.transfers.forget(host.id, branch, repository)
            forget(branch, root, host.id)
        }
    }
}
