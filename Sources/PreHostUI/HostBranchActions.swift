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
        let root = context.root, author = try await git.identity(root)
        let result = try await connected(root, host, "Merging on \(host.name)…") { connection in
            try await send(commit, root, over: connection)
            let result = try await connection.merge(commit, of: source, intoBranch: branch, author: author)
            try await list(root, host, over: connection)
            guard result.conflicts.isEmpty else { return result }
            if let standing = try await compare(branch, bringing: true, context, host, over: connection), !standing.blocking.isEmpty {
                throw refused("The merge was made on \(host.name). " + Self.inTheWay(standing.blocking, host: host.name).replacingOccurrences(of: " Nothing was changed.", with: ""))
            }
            return result
        }
        guard !result.conflicts.isEmpty else { return }
        activity[host.id] = nil
        // For the merge of another branch the person already chose this.
        guard source == branch else {
            openResolvingChat(branch, result.conflicts, merging: source, on: host)
            throw CancellationError()
        }
        switch await ask("“\(branch)” Has Conflicts on \(host.name)",
                         "\(Self.names(result.conflicts))\n\nThe merge is in progress there. Resolve with Chat opens a new chat in that worktree, with a prompt for you to review and send.",
                         button: "Resolve with Chat", alternative: "Cancel Merge", isAlternativeDestructive: true, cancel: "Later") {
        case .accepted: openResolvingChat(branch, result.conflicts, merging: source, on: host)
        case .alternative: try await cancelMergeNow(branch, context, host)
        case .declined: break
        }
        throw CancellationError()
    }

    /// A new chat in the worktree with a prompt about its conflicts, not sent.
    func openResolvingChat(_ branch: String, _ conflicts: [String], merging source: String? = nil, on host: ExecutionHostProfile) {
        let merge = switch source {
        case nil: "A merge into \(branch) is in progress"
        case branch: "I’m merging commits from my device into \(branch). The merge is in progress"
        case let source?: "I’m merging \(source) into \(branch). The merge is in progress"
        }
        openChat?(HostBranchPlace(host: host.id, branch: branch), """
            \(merge) and these files have conflicts:

            \(conflicts.map { "- " + $0 }.joined(separator: "\n"))

            Resolve them, keeping what both sides meant to do, and stage each file once it’s resolved. Then tell me what you decided for each file. Don’t commit or abort the merge. I’ll review and commit it.
            """)
    }

    public func cancelMerge(_ branch: String, _ context: HostBranchContext, on host: ExecutionHostProfile) async {
        await act("Couldn’t Cancel the Merge", on: host) { [self] in
            guard await ask("Cancel the Merge in “\(branch)” on \(host.name)?", "The worktree goes back to its last commit. Everything done to resolve conflicts is lost.",
                            button: "Cancel Merge", isDestructive: true, cancel: "Keep Merging") == .accepted else { return }
            try await cancelMergeNow(branch, context, host)
        }
    }

    private func cancelMergeNow(_ branch: String, _ context: HostBranchContext, _ host: ExecutionHostProfile) async throws {
        try await connected(context.root, host, "Canceling the merge…") {
            try await $0.cancelMerge(inBranch: branch)
            try await list(context.root, host, over: $0)
        }
    }

    // MARK: Merging another branch here

    /// Merge `source` into the branch checked out here. When that would conflict and a host has a worktree for `source`, it can be
    /// resolved there with a chat first. Once that's committed and here, merging again has no conflicts left.
    /// `preferred` is the host to look on first.
    @discardableResult
    public func merge(_ source: String, preferring preferred: UUID? = nil, _ context: HostBranchContext) async -> BranchMerge.Phase? {
        lastAnswer = .now
        defer { for host in hosts.list.hosts { activity[host.id] = nil } }
        do { return try await inTurn { [self] in try await mergeNow(source, preferred, context) } } catch {
            if !Self.isDeclined(error) { await tell("Couldn’t Merge “\(source)”", error.localizedDescription) }
            return nil
        }
    }

    private func mergeNow(_ source: String, _ preferred: UUID?, _ context: HostBranchContext) async throws -> BranchMerge.Phase {
        let root = context.root
        func mergeHere() async throws -> BranchMerge.Phase {
            try await requireNoOperation(context)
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
        try await requireNoOperation(context)
        // Starts over when the host had more of `source` than this device.
        while true {
            guard let target = try await context.branch() else { return try await mergeHere() }
            let ours = try await tip(target, root), theirs = try await tip(source, root)
            // Git before 2.38 can't say. Merging then shows them here, as it would without a host.
            let conflicts = (try? await git.transfers.conflicts(ours, theirs, root)) ?? []
            guard !conflicts.isEmpty, let (host, status) = await holder(of: source, preferred, root) else { return try await mergeHere() }
            switch await ask("“\(source)” Conflicts with \(target)",
                             "\(Self.names(conflicts))\n\nNothing was changed. Resolve with Chat merges \(target) into “\(source)” on \(host.name) and opens a new chat there, with a prompt for you to review and send. Commit the result, then merge again.",
                             button: "Resolve with Chat", alternative: "Merge Here Anyway") {
            case .declined: throw CancellationError()
            case .alternative: return try await mergeHere()
            case .accepted: break
            }
            if status.operation == "merge" {
                openResolvingChat(source, status.conflicts ?? [], on: host)
                throw CancellationError()
            }
            let moved = try await connected(root, host, "Checking “\(source)”…") { connection in
                try await send(theirs, root, over: connection)
                let ensured = try await connection.ensureBranchWorktree(source, at: theirs)
                // Someone still has to choose whether that commit stays.
                guard ensured.status.hookAdditions == nil else {
                    throw refused("A hook on \(host.name) added files to the last commit on “\(source)”. Switch to it and choose Undo Commit or Keep Commit in Changes first.")
                }
                guard ensured.status.isClean else { throw refused("“\(source)” has uncommitted changes on \(host.name). Switch to it and commit them in Changes first.") }
                switch ensured.relation {
                case .equal: return false
                case .remoteAhead:
                    guard let head = ensured.status.head else { return false }
                    let blocking = try await bring(head, to: source, context, host.id, over: connection)
                    guard blocking.isEmpty else { throw refused(Self.inTheWay(blocking, host: host.name)) }
                    return true
                case .diverged: throw refused("“\(source)” has new commits here and on \(host.name). Switch to it and combine them in Changes first.")
                case .localAhead: throw refused("Your latest commits on “\(source)” can’t go to \(host.name) now. " + (ensured.hold.map { Self.explanation($0) } ?? ""))
                }
            }
            if moved { continue }
            // Without conflicts there after all, its result is on `source` here, and merging that is an ordinary merge.
            try await mergeOnHost(ours, of: target, into: source, context, host)
        }
    }

    /// The host with a usable worktree of `branch`. One that can't be reached is passed over.
    private func holder(of branch: String, _ preferred: UUID?, _ root: URL) async -> (ExecutionHostProfile, BranchWorktreeStatus)? {
        let hosts = ((try? approvedHosts(root: root)) ?? []).sorted { $0.id == preferred && $1.id != preferred }
        for host in hosts {
            guard let list = try? await connected(root, host, "Checking \(host.name)…", { try await self.list(root, host, over: $0) }) else { continue }
            activity[host.id] = nil
            if let status = list.first(where: { $0.branch == branch && $0.problem == nil }) { return (host, status) }
        }
        return nil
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

    /// `branch` was deleted here. Offers to delete its worktree from each host that has one, and then says what stayed and why.
    public func offerDeletion(ofDeleted branch: String, _ context: HostBranchContext) async {
        await offerDeletion(of: branch, in: context.root, git: context.root)
    }

    /// The checkout at `removed`, a linked worktree of `repository`, was deleted here. It was a project of its own on hosts, so nothing
    /// else would offer to delete what it has there.
    public func offerDeletion(ofCheckout removed: URL, in repository: URL) async {
        await offerDeletion(of: nil, in: removed, git: repository)
    }

    /// `branch` is nil for all of them.
    private func offerDeletion(of branch: String?, in root: URL, git repository: URL) async {
        lastAnswer = .now
        guard let approved = try? approvedHosts(root: root), !approved.isEmpty else { return }
        let name = branch ?? root.lastPathComponent
        var stayed: [String] = []
        for host in approved {
            func isListed(_ list: [BranchWorktreeStatus]) -> [BranchWorktreeStatus] { list.filter { branch == nil || $0.branch == branch } }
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
