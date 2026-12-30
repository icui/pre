import EditorCore
import Foundation
import PreCore
import PreHostClient

/// Something to agree to before a host changes files or makes a commit.
@MainActor
public final class HostWorktreeQuestion: Identifiable {
    public enum Kind: Equatable {
        case name
        case delete, discard, clean, removeIdle
        case chooseWorktree, commitFirst, switchBranch, reconnectBranch, updateBranch, conflicts, merge, cancelMerge
        case commitWithoutHooks

        /// Whether agreeing loses something.
        var isDestructive: Bool {
            switch self {
            case .delete, .discard, .clean, .removeIdle, .updateBranch, .cancelMerge: true
            case .name, .chooseWorktree, .commitFirst, .switchBranch, .reconnectBranch, .conflicts, .merge, .commitWithoutHooks: false
            }
        }
    }

    public enum Answer: Equatable, Sendable { case declined, accepted, alternative }

    public let kind: Kind
    public let host: ExecutionHostProfile
    public let title: String
    public let message: String
    public let button: String
    /// Another way to agree.
    public let alternative: String?
    private var answer: ((Answer) -> Void)?

    init(_ kind: Kind, host: ExecutionHostProfile, title: String, message: String, button: String, alternative: String? = nil,
         answer: @escaping (Answer) -> Void) {
        self.kind = kind
        self.host = host
        self.title = title
        self.message = message
        self.button = button
        self.alternative = alternative
        self.answer = answer
    }

    /// Once: closing the question any other way declines.
    public func finish(_ answer: Answer) {
        self.answer?(answer)
        self.answer = nil
    }

    public func finish(_ accepted: Bool) { finish(accepted ? .accepted : .declined) }
}

/// Worktrees on a host's own branches. Each starts at this device's latest commit and never gets
/// files as they are here.
extension HostSync {
    /// What New Worktree made.
    public struct NewWorktree: Sendable {
        public let worktree: ChosenWorktree
        /// Uncommitted edits here that aren't in it, in words.
        public let notice: String?
    }

    /// Why the name typed for a worktree can't be used. Nothing was sent.
    private struct NameProblem: Error { let message: String }

    // MARK: What there is

    /// The worktrees on `host` for the repository at `root`, newest first, as last listed.
    public func worktrees(root: URL, host: UUID) -> [ManagedWorktreeStatus] {
        (record(root: root, host: host).worktrees ?? []).filter { $0.branch != nil }
    }

    /// Selecting the name of a host worktree should not silently check out its local copy.
    public func shouldCheckOut(_ name: String, root: URL,
                               choose: (ExecutionHostProfile, ChosenWorktree) -> Void) async -> Bool {
        for host in hostsWithWorktrees(root: root) {
            guard let status = worktrees(root: root, host: host.id).first(where: { $0.branch?.name == name }) else { continue }
            guard worktreeQuestion == nil else { return false }
            let answer = await ask(.chooseWorktree, host: host, title: "Use “\(name)” on \(host.name)?",
                                   message: "Use the host worktree for new chats, tasks and terminals. The branch on this device stays where it is. Checking out the local copy instead lets commits here and on the host go in different directions.",
                                   button: "Use Host Worktree", alternative: "Check Out on This Device")
            if answer == .accepted { choose(host, ChosenWorktree(id: status.id, branch: name)) }
            return answer == .alternative
        }
        return true
    }

    /// Whether there are idle folders on `host`.
    public func hasIdleFolders(root: URL, host: UUID) -> Bool {
        record(root: root, host: host).worktrees?.contains(where: \.isIdle) ?? false
    }

    public func status(of worktree: String, root: URL, host: UUID) -> ManagedWorktreeStatus? {
        worktrees(root: root, host: host).first { $0.id == worktree }
    }

    /// Hosts to look for worktrees on.
    public func hostsWithWorktrees(root: URL) -> [ExecutionHostProfile] {
        hosts.list.hosts.filter { !worktrees(root: root, host: $0.id).isEmpty }
    }

    /// Read them again and bring their new commits here. A host that can't be reached keeps the last list.
    public func refreshWorktrees(root: URL, on host: ExecutionHostProfile) async {
        guard let project = HostProjectIDs.known(for: root, in: projectsURL), record(project, host.id).sendsCommits else { return }
        await returnInTurn(project, host.id) { [self] in
            guard let connection = try? await hosts.backend.open(host, workspace: project, progress: { _ in }) else { return }
            defer { connection.close() }
            guard let all = try? await list(project, host, over: connection) else { return }
            await returnCommits(of: all, project, root, over: connection, host.id)
        }
    }

    @discardableResult
    func list(_ project: Identity<Workspace>, _ host: ExecutionHostProfile, over connection: HostConnection) async throws -> [ManagedWorktreeStatus] {
        let all = try await connection.worktrees()
        note(all, project, host)
        return all
    }

    func note(_ all: [ManagedWorktreeStatus], _ project: Identity<Workspace>, _ host: ExecutionHostProfile) {
        let kept = all.filter { $0.branch != nil || $0.isIdle }
        let last = record(project, host.id).worktrees ?? []
        guard kept != last else { return }
        try? update(project, host.id) { $0.worktrees = kept.isEmpty ? nil : kept }
        let gone = last.filter { old in old.branch != nil && !kept.contains { $0.id == old.id } }
        if !gone.isEmpty { worktreesGone?(host, gone) }
    }

    // MARK: Creating and opening

    /// Make a worktree on `host` at the commit checked out here, on a new branch. Asks first when nothing
    /// of this workspace may be sent there yet. That answer covers commits only: until the synced copy is
    /// approved too, saves and syncs send nothing. `hasUnsavedEdits` is about open files. Without a `name`
    /// Pre picks one.
    public func createWorktree(for workspace: URL, on host: ExecutionHostProfile, name: String? = nil, hasUnsavedEdits: Bool) async throws -> NewWorktree {
        lastAnswer = .now
        return try await inTurn { [self] in
            defer { activity[host.id] = nil }
            activity[host.id] = "Reading commits…"
            let preview = try await git.commitPreview(workspace)
            let project = try HostProjectIDs.identity(for: preview.root, in: projectsURL)
            if let name {
                // A worktree without commits has no branch here yet.
                let taken = preview.branches.union((record(project, host.id).worktrees ?? []).compactMap { $0.branch?.name })
                if let problem = HostWorktreeNames.problem(with: name, taken: taken) { throw NameProblem(message: problem) }
            }
            if !record(project, host.id).sendsCommits {
                let (folder, _) = try await place(.approveCommits(preview), root: preview.root, project, host, task: nil)
                try update(project, host.id) { $0.commitsFolder = folder }
            }
            let agreed = record(project, host.id)
            activity[host.id] = "Creating a worktree on \(host.name)…"
            let connection = try await hosts.backend.open(host, workspace: project) { _ in }
            defer { connection.close() }
            do {
                _ = try await connection.send(commit: preview.head, folder: agreed.folder ?? agreed.commitsFolder ?? "") { [git] haves in
                    try await git.commitBundle(preview.head, haves, preview.root)
                }
            } catch HostConnectionError.failure(.folderUnavailable(let message)) {
                // Something else took the place since. Creating again asks for another.
                if !agreed.approved { try? update(project, host.id) { $0.commitsFolder = nil } }
                throw HostConnectionError.failure(.folderUnavailable(message: message))
            }
            let made = try await connection.createWorktree(host: host.id, at: preview.head,
                                                           names: name.map { [$0] } ?? HostWorktreeNames.candidates(avoiding: preview.branches), baseBranch: preview.branch)
            try await list(project, host, over: connection)
            let edits = preview.hasUncommittedEdits || hasUnsavedEdits
            return NewWorktree(worktree: ChosenWorktree(id: Self.id(made.worktree), branch: made.branch.name),
                               notice: edits ? "“\(made.branch.name)” starts from the latest commit on \(preview.branch). Your uncommitted edits stay on this device." : nil)
        }
    }

    /// New Worktree in the location menu. `choose` gets what was made; then this says what stayed behind.
    /// With `asksForName`, asks for the branch's name first, and again while it can't be used.
    public func newWorktree(for workspace: URL, on host: ExecutionHostProfile, asksForName: Bool, hasUnsavedEdits: Bool,
                            choose: (ChosenWorktree) -> Void) async {
        lastAnswer = .now
        worktreeName = ""
        var message = "This is also the name of its branch."
        while true {
            var name: String?
            if asksForName {
                guard let typed = await askName(message, on: host) else { return }
                name = typed
            }
            do {
                let made = try await createWorktree(for: workspace, on: host, name: name, hasUnsavedEdits: hasUnsavedEdits)
                choose(made.worktree)
                if let notice = made.notice { await tell("Uncommitted Edits Left Out", notice) }
            } catch let problem as NameProblem {
                message = problem.message
                continue
            } catch {
                if !Self.isDeclined(error) { await tell("Couldn’t Create a Worktree on \(host.name)", error.localizedDescription) }
            }
            return
        }
    }

    /// The name typed for a new worktree, or nil when cancelled.
    private func askName(_ message: String, on host: ExecutionHostProfile) async -> String? {
        await afterAnswer()
        let answer = await withCheckedContinuation { continuation in
            worktreeNaming = HostWorktreeQuestion(.name, host: host, title: "New Worktree on \(host.name)", message: message, button: "Create") {
                continuation.resume(returning: $0)
            }
        }
        lastAnswer = .now
        worktreeNaming = nil
        return answer == .declined ? nil : worktreeName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The worktree this workspace's runs used is gone, so they go to the synced copy now.
    public func tellSwitched(from worktree: ChosenWorktree, on host: String) {
        Task {
            await tell("Now Running on \(host)", "The worktree “\(worktree.branch)” was deleted. New tasks, terminals and chats use the synced copy on \(host).")
        }
    }

    func tell(_ title: String, _ message: String) async {
        await afterAnswer()
        worktreeNotice = (title, message)
    }

    /// The sheet, alert or menu this came from may still be closing, and an alert shown then is lost.
    private func afterAnswer() async {
        let wait = .milliseconds(600) - (ContinuousClock.now - lastAnswer)
        if wait > .zero { try? await Task.sleep(for: wait) }
    }

    static func id(_ worktree: Worktree) -> String { worktree.id.value.uuidString.lowercased() }

    /// The worktree as it is, ready for a run.
    func open(_ worktree: ChosenWorktree, for workspace: URL, on host: ExecutionHostProfile, isWanted: () -> Bool) async throws -> Ready {
        let root = try await git.repositoryRoot(workspace)
        let project = try HostProjectIDs.identity(for: root, in: projectsURL)
        let connection = try await hosts.backend.open(host, workspace: project) { _ in }
        do {
            let all = try await connection.worktrees()
            note(all, project, host)
            guard isWanted() else { throw CancellationError() }
            guard let status = all.first(where: { $0.id == worktree.id }), status.branch != nil, let id = UUID(uuidString: status.id) else {
                throw GitSnapshot.Failure.refused(Self.isGone(worktree, on: host.name))
            }
            if let problem = status.problem { throw GitSnapshot.Failure.refused(problem) }
            return Ready(connection: connection, worktree: Worktree(id: Identity(id), workspace: project, host: Identity(host.id)), path: status.path,
                         baseline: nil, root: root, hostFiles: [], notice: nil)
        } catch {
            connection.close()
            throw error
        }
    }

    /// Why nothing can start in `place`, as far as its host said last: its worktree was deleted.
    public func worktreeProblem(_ place: RunDestinationPreference, root: URL) -> String? {
        guard let worktree = place.worktree, let host = place.host.hostID, HostProjectIDs.known(for: root, in: projectsURL) != nil,
              status(of: worktree.id, root: root, host: host) == nil else { return nil }
        return Self.isGone(worktree, on: place.host.displayName)
    }

    /// Why a chat or run can't go on in a worktree that was deleted.
    public static func isGone(_ worktree: ChosenWorktree, on host: String) -> String {
        "The worktree “\(worktree.branch)” was deleted from \(host), so this can’t continue there. Start a new one in another place."
    }

    // MARK: Changing

    /// Without `doing`, other work on the host can go on meanwhile.
    private func change(_ worktree: String?, root: URL, on host: ExecutionHostProfile, _ doing: String?,
                        _ body: @MainActor (HostConnection) async throws -> Void) async throws {
        if let doing { activity[host.id] = doing }
        defer { if doing != nil { activity[host.id] = nil } }
        let project = try HostProjectIDs.identity(for: root, in: projectsURL)
        let connection = try await hosts.backend.open(host, workspace: project) { _ in }
        defer { connection.close() }
        do { try await body(connection) } catch {
            _ = try? await list(project, host, over: connection)
            if case HostConnectionError.failure(.folderHeld) = error {
                throw GitSnapshot.Failure.refused("An agent is editing files in this worktree. Try again when it’s done.")
            }
            throw error
        }
        guard (try? await list(project, host, over: connection)) != nil else { return }
        await returnInTurn(project, host.id) { [self] in await forgetBranches(project, root, host.id) }
    }

    /// Commit what was shown at `revision`, on the host with this device's name and email and the hooks active there.
    /// `holdsHost` keeps anything else from starting on the host, for a commit that's part of a merge.
    @discardableResult
    public func commit(_ worktree: String, revision: CommitID, message: String, skippingHooks: Bool = false, holdsHost: Bool = false, root: URL,
                       on host: ExecutionHostProfile) async throws -> HostCommitResult {
        committing.insert(worktree)
        defer { committing.remove(worktree) }
        let author = try await git.identity(root)
        var result: HostCommitResult?
        try await change(worktree, root: root, on: host, holdsHost ? "Committing on \(host.name)…" : nil) {
            result = try await $0.commitWorktree(worktree, revision: revision, message: message, author: author, skippingHooks: skippingHooks)
        }
        await refreshWorktrees(root: root, on: host)
        guard let result else { throw HostConnectionError.unexpected("commitWorktree") }
        return result
    }

    /// End a commit whose hooks take too long, whichever device started it.
    public func cancelCommit(_ worktree: String, root: URL, on host: ExecutionHostProfile) async {
        do {
            let project = try HostProjectIDs.identity(for: root, in: projectsURL)
            let connection = try await hosts.backend.open(host, workspace: project) { _ in }
            defer { connection.close() }
            try await connection.cancelCommit(in: worktree)
        } catch { await tell("Couldn’t Cancel the Commit", error.localizedDescription) }
    }

    /// Keep the last commit with the files hooks added, or undo it there and keep every edit.
    public func settle(_ additions: HookAdditions, in worktree: String, undoing: Bool, root: URL, on host: ExecutionHostProfile) async {
        do {
            try await change(worktree, root: root, on: host, undoing ? "Undoing the commit…" : "Keeping the commit…") {
                try await $0.settleHookAdditions(in: worktree, commit: additions.commit, undoing: undoing)
            }
        } catch { await tell(undoing ? "Couldn’t Undo the Commit" : "Couldn’t Keep the Commit", error.localizedDescription) }
        await refreshWorktrees(root: root, on: host)
    }

    func ask(_ kind: HostWorktreeQuestion.Kind, host: ExecutionHostProfile, title: String, message: String, button: String) async -> Bool {
        await ask(kind, host: host, title: title, message: message, button: button, alternative: nil) != .declined
    }

    func ask(_ kind: HostWorktreeQuestion.Kind, host: ExecutionHostProfile, title: String, message: String, button: String,
             alternative: String?) async -> HostWorktreeQuestion.Answer {
        await afterAnswer()
        let answer = await withCheckedContinuation { continuation in
            worktreeQuestion = HostWorktreeQuestion(kind, host: host, title: title, message: message, button: button, alternative: alternative) {
                continuation.resume(returning: $0)
            }
        }
        lastAnswer = .now
        worktreeQuestion = nil
        return answer
    }

    /// Delete Worktree. The host refuses while anything runs there, and says what would be lost, which is then
    /// asked about. True once it's gone.
    public func deleteWorktree(_ worktree: ManagedWorktreeStatus, root: URL, on host: ExecutionHostProfile) async -> Bool {
        lastAnswer = .now
        let branch = worktree.branch?.name ?? worktree.label
        let local = await localBranch(of: worktree, root: root, host: host.id)
        let answer = await ask(.delete, host: host, title: "Delete “\(branch)” from \(host.name)?",
                               message: "The worktree and its branch are deleted there. Chats that ran in it stay readable but can’t continue."
                                   + (local.map { " " + $0.explanation(branch, base: worktree.branch?.baseBranch ?? "") } ?? ""),
                               button: "Delete Worktree", alternative: local == nil ? nil : "Delete with Local Branch")
        guard answer != .declined else { return false }
        func delete(discarding: Bool) async throws {
            try await change(worktree.id, root: root, on: host, "Deleting “\(branch)”…") {
                // The host then knows its commits aren't only there.
                if let target = local?.mergedInto { _ = try? await sendTarget(target, to: worktree.id, root: root, on: host, over: $0) }
                try await $0.removeWorktree(worktree.id, discardingChanges: discarding)
            }
        }
        do {
            do { try await delete(discarding: false) } catch HostConnectionError.failure(.worktreeHasWork(let work)) {
                let kept = hasHeldCommits(worktree.id, root: root, host: host.id) ? " Commits already on this device are kept in a local branch." : ""
                guard await ask(.discard, host: host, title: "Discard Work in “\(branch)”?", message: work + kept, button: "Delete and Discard") else { return false }
                try await delete(discarding: true)
            }
            if answer == .alternative, let local {
                do {
                    try await git.branches.replace(branch, local.tip, nil, root)
                    commitsReturned?(root)
                } catch { await tell("The Local Branch Was Kept", error.localizedDescription) }
            }
            return true
        } catch {
            await afterAnswer()
            worktreeProblem = error.localizedDescription
            // Someone else may have deleted it.
            return self.status(of: worktree.id, root: root, host: host.id) == nil
        }
    }

    public func cleanWorktree(_ worktree: ManagedWorktreeStatus, root: URL, on host: ExecutionHostProfile) async {
        lastAnswer = .now
        let branch = worktree.branch?.name ?? worktree.label
        guard await ask(.clean, host: host, title: "Clean “\(branch)”?",
                        message: "Files Git ignores there, such as build output, dependencies and .env files, are deleted. Changes, commits and Pre’s own files stay.",
                        button: "Clean Folder") else { return }
        do { try await change(worktree.id, root: root, on: host, "Cleaning “\(branch)”…") { try await $0.cleanWorktree(worktree.id) } }
        catch {
            await afterAnswer()
            worktreeProblem = error.localizedDescription
        }
    }

    public func removeIdleFolders(root: URL, on host: ExecutionHostProfile) async {
        lastAnswer = .now
        guard await ask(.removeIdle, host: host, title: "Remove Idle Folders on \(host.name)?",
                        message: "Folders of deleted worktrees, kept with their build caches for new ones, are deleted.",
                        button: "Remove Idle Folders") else { return }
        do { try await change(nil, root: root, on: host, "Removing idle folders…") { try await $0.removeIdleFolders() } }
        catch {
            await afterAnswer()
            worktreeProblem = error.localizedDescription
        }
    }
}
