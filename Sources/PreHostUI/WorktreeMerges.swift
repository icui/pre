import EditorCore
import Foundation
import PreCore
import PreHostClient

/// Merging a host's worktree into the local branch it started from. Its host checks for conflicts, and they're
/// resolved there. The merge itself is made here, only of the exact commit that was checked.
extension HostSync {
    /// How a worktree's local branch stands before the worktree is deleted.
    struct LocalBranch {
        let tip: CommitID
        /// The base branch's latest commit, when that has everything on the local branch and in the worktree.
        let mergedInto: CommitID?
        let isMerged: Bool

        func explanation(_ name: String, base: String) -> String {
            isMerged ? "The local branch \(name) is merged into \(base)." : "The local branch \(name) has commits that aren’t merged into \(base). It stays unless you delete it too."
        }
    }

    /// nil when there's none, or Pre didn't make it.
    func localBranch(of status: ManagedWorktreeStatus, root: URL, host: UUID) async -> LocalBranch? {
        guard let branch = status.branch, returned(status.id, root: root, host: host)?.left != nil,
              let tip = try? await git.branches.tip(branch.name, root) else { return nil }
        guard let target = try? await git.branches.tip(branch.baseBranch, root),
              (try? await git.branches.contains(tip, target, root)) == true else { return LocalBranch(tip: tip, mergedInto: nil, isMerged: false) }
        var hasAll = false
        if let commit = status.tip { hasAll = (try? await git.branches.contains(commit, target, root)) == true }
        return LocalBranch(tip: tip, mergedInto: hasAll ? target : nil, isMerged: true)
    }

    private func refused(_ message: String) -> GitSnapshot.Failure { .refused(message) }

    private func connected<T>(_ root: URL, _ host: ExecutionHostProfile, _ doing: String,
                              _ body: @MainActor (HostConnection, Identity<Workspace>) async throws -> T) async throws -> T {
        activity[host.id] = doing
        defer { activity[host.id] = nil }
        let project = try HostProjectIDs.identity(for: root, in: projectsURL)
        let connection = try await hosts.backend.open(host, workspace: project) { _ in }
        defer { connection.close() }
        do { return try await body(connection, project) } catch HostConnectionError.failure(.folderHeld) {
            throw refused("An agent is editing files in this worktree. Try again when it’s done.")
        }
    }

    /// Send the base branch's commit, without files as they are here, and check the worktree against it.
    func sendTarget(_ target: CommitID, to worktree: String, root: URL, on host: ExecutionHostProfile, over connection: HostConnection) async throws -> HostMergeCheck {
        try await sendCommit(target, root, host, connection)
        return try await connection.checkMerge(worktree, target: target)
    }

    private func sendCommit(_ target: CommitID, _ root: URL, _ host: ExecutionHostProfile, _ connection: HostConnection) async throws {
        let agreed = record(try HostProjectIDs.identity(for: root, in: projectsURL), host.id)
        _ = try await connection.send(commit: target, folder: agreed.folder ?? agreed.commitsFolder ?? "") { [git] haves in
            try await git.commitBundle(target, haves, root)
        }
    }

    private func check(_ status: ManagedWorktreeStatus, _ target: CommitID, _ root: URL, _ host: ExecutionHostProfile) async throws -> HostMergeCheck {
        try await connected(root, host, "Checking “\(status.label)” for conflicts…") { connection, _ in
            try await sendTarget(target, to: status.id, root: root, on: host, over: connection)
        }
    }

    /// The worktree as it is now, on its own branch with no merge in progress.
    private func current(_ id: String, _ root: URL, _ host: ExecutionHostProfile) async throws -> (ManagedWorktreeStatus, WorktreeBranch) {
        try await connected(root, host, "Checking the worktree…") { _ = try await list($1, host, over: $0) }
        guard let status = status(of: id, root: root, host: host.id), let branch = status.branch else { throw refused("This worktree was deleted.") }
        if let problem = status.problem { throw refused(problem) }
        guard !status.isOnOtherBranch else { throw refused("This worktree isn’t on \(branch.name) any more. Switch back to it in a terminal there first.") }
        guard !status.isCommitting else { throw refused("A commit is being made in this worktree. Try again when it’s done.") }
        guard branch.hookAdditions == nil else { throw refused("A hook added files to its last commit. Choose Undo Commit or Keep Commit in Changes first.") }
        guard status.conflicts == nil else { throw refused("A merge is in progress in this worktree. Commit or cancel it first.") }
        return (status, branch)
    }

    private func target(_ branch: WorktreeBranch, _ root: URL) async throws -> CommitID {
        guard let tip = try await git.branches.tip(branch.baseBranch, root) else {
            throw refused("There’s no branch \(branch.baseBranch) on this device any more.")
        }
        return tip
    }

    // MARK: Merging

    /// Merge or Merge and Delete. Asks for what it needs, and shows the result of the check before merging.
    public func mergeWorktree(_ id: String, deleting: Bool, on host: ExecutionHostProfile, context: RemoteChangesContext) async {
        guard activity[host.id] == nil, let name = status(of: id, root: context.root, host: host.id)?.branch?.name else { return }
        lastAnswer = .now
        do { try await merge(id, deleting: deleting, host, context) } catch {
            if !Self.isDeclined(error) { await tell("Couldn’t Merge “\(name)”", error.localizedDescription) }
        }
        await refreshWorktrees(root: context.root, on: host)
    }

    private func merge(_ id: String, deleting: Bool, _ host: ExecutionHostProfile, _ context: RemoteChangesContext) async throws {
        let root = context.root, branches = git.branches
        // Starts over whenever either side moved since the check.
        while true {
            var (status, branch) = try await current(id, root, host)
            if status.changedFiles != 0 {
                try await commitFirst(status, branch, host, context)
                (status, branch) = try await current(id, root, host)
                guard status.changedFiles == 0 else { throw refused("Files in this worktree changed again. Commit them first.") }
            }
            try await checkOut(branch, host, context)
            let target = try await target(branch, root), check = try await check(status, target, root, host)
            guard check.conflicts.isEmpty else { return try await offerToResolve(status, check.conflicts, target, root, host) }

            let isMerged = try await branches.contains(check.commit, target, root)
            if isMerged {
                guard deleting else { throw refused("\(branch.baseBranch) already has everything on \(branch.name).") }
                guard !check.isInUse else { throw refused(Self.stillRunning) }
            } else {
                guard try await bring(check.commit, status, branch, root, host) else { continue }
                try await refuseIfBlocked(check.commit, target, branch, context)
            }
            // Its own commits must be in what's merged before it can go.
            if let local = try await branches.tip(branch.name, root), local != check.commit, try await !branches.contains(local, target, root) {
                throw refused(ReturnedBranch.Hold.changedHere.explanation(branch: branch.name, host: host.name))
            }
            guard await confirm(check, isMerged: isMerged, deleting: deleting, target, branch, host, context) else { throw CancellationError() }

            // Nothing may have moved while the question was open.
            let again = try await self.check(status, target, root, host)
            guard again.commit == check.commit, try await branches.tip(branch.baseBranch, root) == target,
                  try await context.service?.status().branch == branch.baseBranch else { continue }
            if !isMerged {
                guard try await branches.tip(branch.name, root) == check.commit else { continue }
                // Someone may have opened a terminal since.
                if deleting, again.isInUse, !check.isInUse { continue }
                try await context.changeCheckout { [name = branch.name] in try await $0.merge(name) }
            }
            // Merge Without Deleting was agreed to if something ran there then, also when it has ended since.
            guard deleting, !check.isInUse, !again.isInUse else { return }
            do { try await deleteMerged(status, check.commit, branch, root, host) } catch {
                throw refused("\(branch.name) is merged into \(branch.baseBranch), but the worktree is still on \(host.name): \(error.localizedDescription) You can delete it later from Worktrees in the location menu.")
            }
            return
        }
    }

    private static let stillRunning = "Something is still running in this worktree, such as an open terminal, so it can’t be deleted. Close it first."

    private func commitFirst(_ status: ManagedWorktreeStatus, _ branch: WorktreeBranch, _ host: ExecutionHostProfile, _ context: RemoteChangesContext) async throws {
        let state = context.state.worktrees
        await state.refresh(status.id, sync: self, root: context.root, host: host)
        guard let list = state.lists[status.id], !list.entries.isEmpty else {
            throw refused(state.problems[status.id] ?? "This worktree has changes that can’t be read. Commit them in a terminal there first.")
        }
        let typed = (state.messages[status.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let message = typed.isEmpty ? "Changes from \(branch.name)" : typed
        guard await ask(.commitFirst, host: host, title: "Commit Changes in “\(branch.name)” First?",
                        message: "\(list.count == 1 ? "1 file isn’t" : "\(list.count) files aren’t") committed there, so the merge wouldn’t include \(list.count == 1 ? "it" : "them"). Pre commits with the message “\(message)”, then checks for conflicts.",
                        button: "Commit and Continue") else { throw CancellationError() }
        state.messages[status.id] = message
        // Commits exactly the list just counted.
        await state.commit(status.id, holdsHost: true, sync: self, root: context.root, host: host)
        if let failure = state.failures[status.id] { throw refused(state.outputs[status.id].map { failure + "\n\n" + String($0.suffix(600)) } ?? failure) }
    }

    /// The branch it merges into must be the one checked out here.
    private func checkOut(_ branch: WorktreeBranch, _ host: ExecutionHostProfile, _ context: RemoteChangesContext) async throws {
        guard let service = context.service else { throw refused("There’s no Git repository open.") }
        _ = try await target(branch, context.root)
        guard try await service.operation() == nil else { throw refused("Finish the merge, rebase or cherry-pick in progress on this device first.") }
        guard try await service.status().branch != branch.baseBranch else { return }
        guard await ask(.switchBranch, host: host, title: "Switch to \(branch.baseBranch)?",
                        message: "“\(branch.name)” merges into \(branch.baseBranch), which isn’t checked out on this device. Uncommitted edits come along when they don’t conflict.",
                        button: "Switch and Continue") else { throw CancellationError() }
        try await context.changeCheckout { [base = branch.baseBranch] in try await $0.switchBranch(base) }
    }

    /// Bring the local branch to exactly `commit`, or say why it can't be. False when the worktree moved on.
    private func bring(_ commit: CommitID, _ status: ManagedWorktreeStatus, _ branch: WorktreeBranch, _ root: URL, _ host: ExecutionHostProfile) async throws -> Bool {
        await refreshWorktrees(root: root, on: host)
        guard self.status(of: status.id, root: root, host: host.id)?.head == commit else { return false }
        guard let here = returned(status.id, root: root, host: host.id), here.commit == commit, here.problem == nil else {
            throw refused(returned(status.id, root: root, host: host.id)?.problem ?? "Its commits didn’t all reach this device. Try again.")
        }
        if here.hold == .rewritten, let local = here.left {
            guard await ask(.updateBranch, host: host, title: "Update “\(branch.name)” on This Device?",
                            message: "Its history was rewritten on \(host.name). The branch here still has the earlier commits. Updating replaces them with the new ones, and then the merge continues.",
                            button: "Update and Continue") else { throw CancellationError() }
            try await updateReturnedBranch(status.id, expected: here, from: local, root: root, host: host)
        } else if here.hold == .nameTaken || here.hold == .changedHere {
            guard let local = try await git.branches.tip(branch.name, root) else { return false }
            if try await git.branches.contains(local, commit, root) {
                guard await ask(.reconnectBranch, host: host, title: "Reconnect “\(branch.name)” on This Device?",
                                message: "The worktree on \(host.name) includes every commit on the local branch. Pre can add the newer commits and keep this branch in sync with the worktree.",
                                button: "Reconnect and Continue") else { throw CancellationError() }
                try await updateReturnedBranch(status.id, expected: here, from: local, root: root, host: host)
            } else {
                guard await ask(.reconnectBranch, host: host, title: "Combine Commits on “\(branch.name)”?",
                                message: "This device has commits through \(local.value.prefix(9)) that the worktree on \(host.name) doesn’t have. Send them to \(host.name) and combine both histories in “\(branch.name)”? You can review the result before merging into \(branch.baseBranch).",
                                button: "Combine and Continue") else { throw CancellationError() }
                guard try await git.branches.tip(branch.name, root) == local else { return false }
                let combined = try await mergeBase(local, into: status, root, host, reconnecting: commit)
                if !combined.conflicts.isEmpty {
                    openResolvingChat(status, combined.conflicts, on: host, source: "the device copy of \(branch.name)")
                    throw CancellationError()
                }
                await refreshWorktrees(root: root, on: host)
                if let updated = returned(status.id, root: root, host: host.id), updated.commit == combined.commit,
                   updated.hold == .nameTaken || updated.hold == .changedHere {
                    try await updateReturnedBranch(status.id, expected: updated, from: local, root: root, host: host)
                }
                // Check the combined commit against the latest base before offering the final merge.
                return false
            }
        } else if let hold = here.hold {
            throw refused(hold.explanation(branch: branch.name, host: host.name))
        }
        // Pre leaves a branch alone that gained commits here, also when the host has nothing new.
        guard let tip = try await git.branches.tip(branch.name, root) else {
            throw refused(ReturnedBranch.Hold.deletedHere.explanation(branch: branch.name, host: host.name))
        }
        guard tip == commit else { throw refused(ReturnedBranch.Hold.changedHere.explanation(branch: branch.name, host: host.name)) }
        return true
    }

    /// Edits here that the merge would write over stop it before anything changes.
    private func refuseIfBlocked(_ commit: CommitID, _ target: CommitID, _ branch: WorktreeBranch, _ context: RemoteChangesContext) async throws {
        guard let service = context.service else { return }
        let merged = Set(try await service.compareBranch(base: target.value, branch: commit.value).files.flatMap { [$0.path, $0.original].compactMap { $0 } })
        let changes = try await service.status().changes
        var blocking = Set(changes.flatMap { [$0.path, $0.original].compactMap { $0 } }).union(context.drafts().keys).intersection(merged)
        // A merge commit can't be made with anything staged. A fast-forward can.
        if try await !git.branches.contains(target, commit, context.root) {
            blocking.formUnion(changes.filter { $0.index != "." && $0.index != "?" }.map(\.path))
        }
        guard blocking.isEmpty else {
            throw refused("These files have uncommitted or staged edits on this device that are in the way:\n\n\(Self.names(blocking.sorted()))\n\nCommit or discard them, then merge again. Nothing was changed.")
        }
        guard try await git.branches.mergesCleanly(commit, context.root) else {
            throw refused("Git on this device can’t merge this by itself, although \(branch.name) has no conflicts on its host. Choose Update from \(branch.baseBranch) in the worktree’s menu, then merge again.")
        }
    }

    private func confirm(_ check: HostMergeCheck, isMerged: Bool, deleting: Bool, _ target: CommitID, _ branch: WorktreeBranch,
                         _ host: ExecutionHostProfile, _ context: RemoteChangesContext) async -> Bool {
        let deletes = "the worktree and its branch are deleted, on \(host.name) and on this device. Chats that ran in it stay readable."
        if isMerged {
            return await ask(.delete, host: host, title: "Delete “\(branch.name)”?",
                             message: "\(branch.baseBranch) already has everything on it. If you continue, \(deletes)", button: "Delete Worktree")
        }
        let count = (try? await context.service?.compareBranch(base: target.value, branch: check.commit.value).commitCount) ?? nil
        let commits = count.map { $0 == 1 ? "1 commit goes" : "\($0) commits go" } ?? "Its commits go"
        let after = !deleting ? "The worktree stays."
            : check.isInUse ? "Something is still running in the worktree, such as an open terminal, so it can’t be deleted now. You can merge without deleting it."
            : "Then " + deletes
        return await ask(.merge, host: host, title: "Merge “\(branch.name)” into \(branch.baseBranch)?",
                         message: "There are no conflicts. \(commits) into \(branch.baseBranch) on this device. \(after)",
                         button: !deleting ? "Merge" : check.isInUse ? "Merge Without Deleting" : "Merge and Delete")
    }

    /// Delete the worktree and its local branch once the base branch here has the commits of both.
    private func deleteMerged(_ status: ManagedWorktreeStatus, _ commit: CommitID, _ branch: WorktreeBranch, _ root: URL, _ host: ExecutionHostProfile) async throws {
        let merged = try await target(branch, root), local = try await git.branches.tip(branch.name, root)
        guard try await git.branches.contains(commit, merged, root) else { throw refused("\(branch.baseBranch) doesn’t have its latest commit.") }
        if let local, try await !git.branches.contains(local, merged, root) {
            throw refused("The local branch \(branch.name) has commits that \(branch.baseBranch) doesn’t.")
        }
        try await connected(root, host, "Deleting “\(branch.name)”…") { connection, project in
            guard try await sendTarget(merged, to: status.id, root: root, on: host, over: connection).commit == commit else {
                throw refused("It has new commits.")
            }
            // Refused if anything there is uncommitted, or committed since.
            try await connection.removeWorktree(status.id, discardingChanges: false)
            _ = try? await list(project, host, over: connection)
        }
        let project = try HostProjectIDs.identity(for: root, in: projectsURL)
        await returnInTurn(project, host.id) { [self] in await forgetBranches(project, root, host.id) }
        guard let local else { return }
        do { try await git.branches.replace(branch.name, local, nil, root) } catch { await tell("The Local Branch Was Kept", error.localizedDescription) }
        commitsReturned?(root)
    }

    private static func names(_ files: [String]) -> String {
        files.prefix(10).joined(separator: "\n") + (files.count > 10 ? "\n…and \(files.count - 10) more" : "")
    }

    // MARK: Updating and conflicts

    /// Update from the base branch: the same merge the other way, in the worktree.
    public func updateWorktree(_ id: String, root: URL, on host: ExecutionHostProfile) async {
        guard activity[host.id] == nil, let name = status(of: id, root: root, host: host.id)?.branch?.name else { return }
        lastAnswer = .now
        do {
            let (status, branch) = try await current(id, root, host)
            guard status.changedFiles == 0 else { throw refused("This worktree has uncommitted changes. Commit them in Changes first.") }
            let target = try await target(branch, root), check = try await check(status, target, root, host)
            if !check.conflicts.isEmpty {
                try await offerToResolve(status, check.conflicts, target, root, host)
            } else {
                let updated = try await mergeBase(target, into: status, root, host)
                if updated.commit == check.commit { await tell("“\(name)” Is Up to Date", "It already has the latest commit on \(branch.baseBranch).") }
            }
        } catch {
            if !Self.isDeclined(error) { await tell("Couldn’t Update “\(name)”", error.localizedDescription) }
        }
        await refreshWorktrees(root: root, on: host)
    }

    private func mergeBase(_ target: CommitID, into status: ManagedWorktreeStatus, _ root: URL, _ host: ExecutionHostProfile, reconnecting: CommitID? = nil) async throws -> HostMergeCheck {
        let author = try await git.identity(root)
        return try await connected(root, host, "Updating “\(status.label)”…") { connection, project in
            if reconnecting != nil { try await sendCommit(target, root, host, connection) }
            let result = try await connection.mergeBase(into: status.id, target: target, author: author, reconnecting: reconnecting)
            _ = try? await list(project, host, over: connection)
            return result
        }
    }

    private func offerToResolve(_ status: ManagedWorktreeStatus, _ conflicts: [String], _ target: CommitID, _ root: URL, _ host: ExecutionHostProfile) async throws {
        guard let branch = status.branch else { return }
        guard await ask(.conflicts, host: host, title: "“\(branch.name)” Conflicts with \(branch.baseBranch)",
                        message: "\(Self.names(conflicts))\n\nNothing was changed. Resolve with Chat merges \(branch.baseBranch) into the worktree on \(host.name) and opens a new chat there, with a prompt for you to send.",
                        button: "Resolve with Chat") else { throw CancellationError() }
        let started = try await mergeBase(target, into: status, root, host)
        if !started.conflicts.isEmpty { openResolvingChat(status, started.conflicts, on: host) }
    }

    /// A new chat in the worktree with a prompt about its conflicts, not sent.
    func openResolvingChat(_ status: ManagedWorktreeStatus, _ conflicts: [String], on host: ExecutionHostProfile, source: String? = nil) {
        guard let branch = status.branch else { return }
        openChat?(ChatPlace(host: .remote(id: host.id, name: host.name), worktree: ChosenWorktree(id: status.id, branch: branch.name)), """
            I’m merging \(source ?? branch.baseBranch) into \(branch.name). The merge is in progress and these files have conflicts:

            \(conflicts.map { "- " + $0 }.joined(separator: "\n"))

            Resolve them, keeping what both branches meant to do, and stage each file once it’s resolved. Then tell me what you decided for each file. Don’t commit or abort the merge. I’ll review and commit it.
            """)
    }

    public func cancelMerge(_ status: ManagedWorktreeStatus, root: URL, on host: ExecutionHostProfile) async {
        guard activity[host.id] == nil else { return }
        lastAnswer = .now
        let name = status.branch?.name ?? status.label
        guard await ask(.cancelMerge, host: host, title: "Cancel the Merge in “\(name)”?",
                        message: "The worktree goes back to its last commit. Everything done to resolve conflicts is lost.", button: "Cancel Merge") else { return }
        do {
            try await connected(root, host, "Cancelling the merge…") { connection, _ in try await connection.cancelMerge(in: status.id) }
        } catch { await tell("Couldn’t Cancel the Merge", error.localizedDescription) }
        await refreshWorktrees(root: root, on: host)
    }
}
