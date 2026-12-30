import EditorCore
import Foundation
import PreCore
import PreExecution
import PreHostClient
@testable import PreHostUI
@testable import PreServer
import Testing

/// Merging a host's worktree here, with real Git on both sides.
extension HostSyncTests {
    /// One worktree, and the person at the questions about merging it.
    @MainActor private final class Merging {
        let s: Setup, state = RemoteChangesState(), id: String, branch: String, path: String
        var asked: [(kind: HostWorktreeQuestion.Kind, message: String)] = []
        var answer: (HostWorktreeQuestion.Kind) -> HostWorktreeQuestion.Answer = { _ in .accepted }
        /// Runs once while a question of this kind is open.
        var meanwhile: (kind: HostWorktreeQuestion.Kind, action: () async throws -> Void)?
        /// Replaces the write to the checkout here.
        var checkout: RemoteChangesContext.CheckoutChange?
        var prompts: [(place: ChatPlace, text: String)] = []
        private var watching: Task<Void, Never>?

        init(_ s: Setup) async throws {
            self.s = s
            s.answer { _ in [] }
            try await s.git("config", "user.name", "T")
            try await s.git("config", "user.email", "t@example.com")
            let made = try await s.sync.createWorktree(for: s.repo, on: s.host, hasUnsavedEdits: false).worktree
            (id, branch) = (made.id, made.branch)
            path = try #require(s.sync.status(of: made.id, root: s.repo, host: s.host.id)).path
            s.sync.openChat = { [weak self] in self?.prompts.append(($0, $1)) }
            watching = Task { [weak self] in
                while !Task.isCancelled {
                    if let self, let question = s.sync.worktreeQuestion {
                        asked.append((question.kind, question.message))
                        if let next = meanwhile, next.kind == question.kind {
                            meanwhile = nil
                            do { try await next.action() } catch { Issue.record(error) }
                        }
                        question.finish(answer(question.kind))
                    }
                    try? await Task.sleep(for: .milliseconds(5))
                }
            }
        }

        func end() { watching?.cancel(); s.end() }

        var status: ManagedWorktreeStatus? { s.sync.status(of: id, root: s.repo, host: s.host.id) }
        var kinds: [HostWorktreeQuestion.Kind] { asked.map(\.kind) }

        /// What was said at the end, or nil.
        func merge(deleting: Bool = false) async -> String? {
            asked = []
            s.sync.worktreeNotice = nil
            let base = s.context(state)
            let context = RemoteChangesContext(root: s.repo, chosenHost: nil, localRevision: 0, state: state, service: base.service, drafts: { [:] }, onApply: {},
                                               changeCheckout: checkout)
            await s.sync.mergeWorktree(id, deleting: deleting, on: s.host, context: context)
            return s.sync.worktreeNotice?.message
        }

        func update() async -> String? {
            asked = []
            s.sync.worktreeNotice = nil
            await s.sync.updateWorktree(id, root: s.repo, on: s.host)
            return s.sync.worktreeNotice?.message
        }

        func commit(_ text: String, _ file: String, here: Bool = false) async throws {
            let folder = here ? s.repo.path : path
            try s.write(text, file, at: folder)
            try await s.git("add", "--", file, at: folder)
            try await s.git("commit", "--quiet", "-m", file, at: folder)
        }

        func tip(_ ref: String = "HEAD", host: Bool = false) async throws -> String { try await s.git("rev-parse", ref, at: host ? path : nil) }
        func isMerged(_ commit: String) async -> Bool { (try? await s.git("merge-base", "--is-ancestor", commit, "main")) != nil }
        func hasLocalBranch() async -> Bool { (try? await tip("refs/heads/" + branch)) != nil }

        /// HEAD, branch, index and files on the host.
        func folder() async throws -> [String] {
            [try await tip(host: true), try await s.git("symbolic-ref", "HEAD", at: path), try await s.git("ls-files", "--stage", at: path),
             try await s.git("status", "--porcelain", at: path), read("a.txt") ?? ""]
        }
        func read(_ file: String) -> String? { try? String(contentsOfFile: path + "/" + file, encoding: .utf8) }
    }

    @Test func mergingCommitsFirstThenDeletes() async throws {
        let m = try await Merging(try await Setup(files: ["a.txt": "a\n"]))
        defer { m.end() }
        try m.s.write("work\n", "one.txt", at: m.path)
        try await m.commit("here\n", "here.txt", here: true)
        // It isn't the branch checked out here.
        try await m.s.git("switch", "--quiet", "-c", "elsewhere")
        #expect(await m.merge(deleting: true) == nil)
        #expect(m.kinds == [.commitFirst, .switchBranch, .merge], "\(m.asked)")
        #expect(try await m.s.git("branch", "--show-current") == "main")
        #expect(try await m.s.git("show", "main:one.txt") == "work")
        #expect(try await m.s.git("show", "main:here.txt") == "here")
        #expect(m.status == nil && m.s.sync.hasIdleFolders(root: m.s.repo, host: m.s.host.id))
        #expect(await !m.hasLocalBranch())
        #expect(try await m.s.git("for-each-ref", "refs/pre/worktrees/") == "")
    }

    @Test func conflictsAreResolvedInTheWorktree() async throws {
        let m = try await Merging(try await Setup(files: ["a.txt": "a\n", "b.txt": "b\n"]))
        defer { m.end() }
        try await m.commit("host\n", "a.txt")
        try await m.commit("local\n", "a.txt", here: true)
        let before = try await m.folder(), main = try await m.tip()

        // Checking changes nothing.
        m.answer = { _ in .declined }
        #expect(await m.merge(deleting: true) == nil)
        #expect(m.kinds == [.conflicts] && m.asked[0].message.contains("a.txt") && m.prompts.isEmpty)
        #expect(try await m.folder() == before)
        #expect(try await m.tip() == main)

        // Resolving starts the merge there and a chat with an unsent prompt.
        m.answer = { _ in .accepted }
        #expect(await m.merge(deleting: true) == nil)
        #expect(m.status?.conflicts == ["a.txt"])
        #expect(m.prompts.count == 1 && m.prompts[0].text.contains("- a.txt") && m.prompts[0].place.worktree?.id == m.id)
        #expect(try await m.tip() == main)
        #expect(await m.merge()?.contains("merge is in progress") == true)
        #expect(await m.update()?.contains("merge is in progress") == true)

        // It can't be committed with markers, and cancelling puts everything back.
        func commit() async throws {
            let list = try await m.s.sync.changesSource(root: m.s.repo, host: m.s.host).source.changeList(of: m.id)
            try await m.s.sync.commit(m.id, revision: list.revision, message: "Resolve", root: m.s.repo, on: m.s.host)
        }
        await #expect(throws: (any Error).self) { try await commit() }
        try m.s.write("half\n", "a.txt", at: m.path)
        await m.s.sync.cancelMerge(try #require(m.status), root: m.s.repo, on: m.s.host)
        #expect(try await m.folder() == before)
        #expect(m.status?.conflicts == nil && m.status != nil)

        // Again, resolved this time.
        #expect(await m.update() == nil)
        #expect(m.kinds == [.conflicts] && m.status?.conflicts == ["a.txt"])
        try m.s.write("both\n", "a.txt", at: m.path)
        await m.s.sync.refreshWorktrees(root: m.s.repo, on: m.s.host)
        #expect(m.status?.conflicts == [])
        try await commit()
        #expect(try await m.s.git("rev-parse", "HEAD^2", at: m.path) == main)
        #expect(await m.merge(deleting: true) == nil)
        #expect(m.kinds == [.merge] && m.status == nil)
        #expect(try await m.s.git("show", "main:a.txt") == "both")
    }

    @Test func updatingTakesTheBaseBranch() async throws {
        let m = try await Merging(try await Setup(files: ["a.txt": "a\n"]))
        defer { m.end() }
        try await m.commit("host\n", "host.txt")
        try await m.commit("local\n", "local.txt", here: true)
        let main = try await m.tip()
        #expect(await m.update() == nil && m.asked.isEmpty)
        #expect(m.read("local.txt") == "local\n" && m.read("host.txt") == "host\n")
        #expect(try await m.tip() == main)
        #expect(await m.update()?.contains("already has") == true)
    }

    /// Whatever moves while the question is open is checked and shown again.
    @Test func movingAfterTheCheckChecksAgain() async throws {
        let m = try await Merging(try await Setup(files: ["a.txt": "a\n"]))
        defer { m.end() }
        try await m.commit("one\n", "one.txt")
        m.meanwhile = (.merge, { try await m.commit("late\n", "late.txt", here: true) })
        #expect(await m.merge() == nil)
        #expect(m.kinds == [.merge, .merge])
        #expect(await m.isMerged(try m.tip(host: true)))

        try await m.commit("two\n", "two.txt")
        m.meanwhile = (.merge, { try await m.commit("three\n", "three.txt") })
        #expect(await m.merge() == nil)
        #expect(m.kinds == [.merge, .merge])
        #expect(try await m.s.git("show", "main:three.txt") == "three")
        #expect(m.status != nil)

        // A commit here that now conflicts merges nothing.
        try await m.commit("host\n", "a.txt")
        m.answer = { $0 == .merge ? .accepted : .declined }
        m.meanwhile = (.merge, { try await m.commit("local\n", "a.txt", here: true) })
        #expect(await m.merge(deleting: true) == nil)
        #expect(m.kinds == [.merge, .conflicts])
        #expect(try await m.s.git("show", "main:a.txt") == "local")
        #expect(m.status != nil)
    }

    @Test func reconnectPreviouslyMergedWorktree() async throws {
        let m = try await Merging(try await Setup(files: ["a.txt": "a\n"]))
        defer { m.end() }
        try await m.commit("one\n", "one.txt")
        #expect(await m.merge() == nil)
        let s = m.s, first = try await m.tip(m.branch)
        let project = try s.sync.changesSource(root: s.repo, host: s.host).project
        try s.sync.update(project, s.host.id) { $0.branches = nil }
        try await m.commit("two\n", "two.txt")
        let second = try await m.tip(host: true)
        await s.sync.refreshWorktrees(root: s.repo, on: s.host)
        func tracking() -> ReturnedBranch? { s.sync.returned(m.id, root: s.repo, host: s.host.id) }
        #expect(tracking()?.hold == .nameTaken)
        m.answer = { _ in .declined }
        #expect(await m.merge() == nil)
        #expect(m.kinds == [.reconnectBranch])
        #expect(try await m.tip(m.branch) == first)
        #expect(tracking()?.left == nil)

        m.answer = { _ in .accepted }
        #expect(await m.merge() == nil)
        #expect(m.kinds == [.reconnectBranch, .merge])
        #expect(await m.isMerged(second))
        #expect(tracking()?.left?.value == second)
        try await m.commit("three\n", "three.txt")
        await s.sync.refreshWorktrees(root: s.repo, on: s.host)
        #expect(try await m.tip(m.branch) == m.tip(host: true))
    }

    @Test func reconnectBeforeFirstMerge() async throws {
        let m = try await Merging(try await Setup(files: ["a.txt": "a\n"]))
        defer { m.end() }
        let s = m.s
        try await m.commit("one\n", "one.txt")
        await s.sync.refreshWorktrees(root: s.repo, on: s.host)
        let first = try await m.tip(m.branch)
        #expect(await !m.isMerged(first))
        let project = try s.sync.changesSource(root: s.repo, host: s.host).project
        try s.sync.update(project, s.host.id) { $0.branches = nil }
        try await m.commit("two\n", "two.txt")
        let second = try await m.tip(host: true)
        #expect(await m.merge() == nil)
        #expect(m.kinds == [.reconnectBranch, .merge])
        #expect(await m.isMerged(second))
        #expect(s.sync.returned(m.id, root: s.repo, host: s.host.id)?.left?.value == second)
    }

    @Test func choosingHostWorktreeLeavesCheckoutAlone() async throws {
        let m = try await Merging(try await Setup(files: ["a.txt": "a\n"]))
        defer { m.end() }
        try await m.commit("one\n", "one.txt")
        await m.s.sync.refreshWorktrees(root: m.s.repo, on: m.s.host)
        var selected: String?
        let local = await m.s.sync.shouldCheckOut(m.branch, root: m.s.repo) { _, worktree in selected = worktree.id }
        #expect(!local && selected == m.id)
        #expect(try await m.s.git("branch", "--show-current") == "main")
        m.answer = { _ in .alternative }
        let explicit = await m.s.sync.shouldCheckOut(m.branch, root: m.s.repo) { _, _ in Issue.record("Wrong destination") }
        #expect(explicit)
        #expect(m.kinds == [.chooseWorktree, .chooseWorktree])
    }

    @Test func reconnectCombinesSplitHistoryOnSameBranch() async throws {
        let m = try await Merging(try await Setup(files: ["a.txt": "a\n"]))
        defer { m.end() }
        try await m.commit("one\n", "one.txt")
        #expect(await m.merge() == nil)
        let main = try await m.tip()
        try await m.s.git("switch", m.branch)
        try await m.commit("mine\n", "mine.txt", here: true)
        let mine = try await m.tip()
        try await m.s.git("switch", "main")
        let project = try m.s.sync.changesSource(root: m.s.repo, host: m.s.host).project
        try m.s.sync.update(project, m.s.host.id) { $0.branches = nil }
        try await m.commit("theirs\n", "theirs.txt")
        let theirs = try await m.tip(host: true)
        let names = try await m.s.git("branch", "--list")
        m.answer = { _ in .declined }
        #expect(await m.merge() == nil)
        #expect(m.kinds == [.reconnectBranch])
        #expect(m.asked.first?.message.contains(mine.prefix(9)) == true)
        #expect(try await m.tip(m.branch) == mine)
        #expect(try await m.tip(host: true) == theirs)
        #expect(try await m.tip() == main)

        m.answer = { _ in .accepted }
        #expect(await m.merge() == nil)
        #expect(m.kinds == [.reconnectBranch, .merge])
        #expect(try await m.s.git("branch", "--list") == names)
        #expect(try await m.tip(m.branch) == m.tip(host: true))
        #expect(await m.isMerged(theirs))
        #expect(await m.isMerged(mine))
        #expect(m.read("mine.txt") == "mine\n")
        #expect(try await m.s.git("show", "main:theirs.txt") == "theirs")
        try await m.commit("next\n", "next.txt")
        await m.s.sync.refreshWorktrees(root: m.s.repo, on: m.s.host)
        #expect(try await m.tip(m.branch) == m.tip(host: true))
    }

    @Test func localBranchesAreNeverLost() async throws {
        let m = try await Merging(try await Setup(files: ["a.txt": "a\n"]))
        defer { m.end() }
        try await m.commit("one\n", "one.txt")
        await m.s.sync.refreshWorktrees(root: m.s.repo, on: m.s.host)
        let main = try await m.tip(), ref = "refs/heads/" + m.branch, first = try await m.tip(ref)

        // Rewritten there: only once agreed to.
        try await m.s.git("commit", "--quiet", "--amend", "-m", "Amended", at: m.path)
        m.answer = { _ in .declined }
        #expect(await m.merge() == nil)
        #expect(m.kinds == [.updateBranch])
        #expect(try await m.tip(ref) == first)
        #expect(try await m.tip() == main)
        m.answer = { $0 == .updateBranch ? .accepted : .declined }
        #expect(await m.merge() == nil)
        #expect(m.kinds == [.updateBranch, .merge])
        #expect(try await m.tip(ref) == m.tip(host: true))
        #expect(try await m.tip() == main)

        // Commits on both sides, then only here.
        m.answer = { _ in .declined }
        let mine = try await m.s.git("commit-tree", "-p", ref, "-m", "Mine", ref + "^{tree}")
        try await m.s.git("update-ref", ref, mine)
        #expect(await m.merge(deleting: true) != nil)
        try await m.commit("two\n", "two.txt")
        #expect(await m.merge(deleting: true) == nil)
        #expect(m.kinds == [.reconnectBranch] && m.status != nil)
        #expect(try await m.tip(ref) == mine)
        #expect(try await m.tip() == main)

        // Rewritten there with commits here is no reason to replace them either.
        try await m.s.git("commit", "--quiet", "--amend", "-m", "Amended", at: m.path)
        #expect(await m.merge(deleting: true) == nil)
        #expect(m.kinds == [.reconnectBranch])
        #expect(try await m.tip(ref) == mine)
    }

    @Test func otherBranchesAreRefused() async throws {
        let m = try await Merging(try await Setup(files: ["a.txt": "a\n"]))
        defer { m.end() }
        try await m.commit("one\n", "one.txt")
        let main = try await m.tip()
        for arguments in [["checkout", "--quiet", "--detach"], ["checkout", "--quiet", "-b", "elsewhere"]] {
            _ = try await GitSnapshot.runner.data(arguments, in: m.path)
            #expect(await m.merge(deleting: true)?.contains("isn’t on") == true)
            #expect(await m.update()?.contains("isn’t on") == true)
        }
        #expect(m.asked.isEmpty && m.status != nil)
        #expect(try await m.tip() == main)
    }

    @Test func editsInTheWayAreNamed() async throws {
        let m = try await Merging(try await Setup(files: ["a.txt": "a\n", "b.txt": "b\n"]))
        defer { m.end() }
        try await m.commit("host\n", "a.txt")
        try m.s.write("edited\n", "a.txt")
        try m.s.write("edited\n", "b.txt")
        let main = try await m.tip()
        let message = try #require(await m.merge(deleting: true))
        #expect(message.contains("a.txt") && !message.contains("b.txt"), "\(message)")
        #expect(try await m.tip() == main)
        #expect(try await m.s.git("status", "--porcelain") == "M a.txt\n M b.txt")
        #expect(m.status != nil)
        // An edit elsewhere isn't.
        try await m.s.git("restore", "a.txt")
        #expect(await m.merge() == nil)
        #expect(try await m.s.git("show", "main:a.txt") == "host")
        #expect(try await m.s.git("status", "--porcelain") == "M b.txt")
    }

    @Test func anOpenTerminalOffersOnlyMerging() async throws {
        let m = try await Merging(try await Setup(files: ["a.txt": "a\n"]))
        defer { m.end() }
        try await m.commit("one\n", "one.txt")
        let chosen = ChosenWorktree(id: m.id, branch: m.branch)
        let ready = try await m.s.sync.ready(for: m.s.repo, on: m.s.host, worktree: chosen, purpose: .terminal)
        defer { ready.connection.close() }
        let shell = try await RemoteTerminal.start(in: ready.worktree, path: ready.path, place: .syncedFolder, chosen: chosen, host: m.s.host, over: ready.connection)
        // It ends while the question is open: what was agreed to still holds.
        m.meanwhile = (.merge, {
            await ready.connection.abandon(shell.run.id)
            let state = m.s.projects[0] + "/worktrees/" + m.id
            for _ in 0..<300 where WorktreeLease.isHeld(on: state) { try await Task.sleep(for: .milliseconds(20)) }
            #expect(!WorktreeLease.isHeld(on: state))
        })
        #expect(await m.merge(deleting: true) == nil)
        #expect(m.kinds == [.merge] && m.asked[0].message.contains("without deleting"))
        #expect(await m.isMerged(try m.tip(host: true)))
        #expect(m.status != nil && FileManager.default.fileExists(atPath: m.path + "/one.txt"))
        #expect(await m.hasLocalBranch())

        let again = try await m.s.sync.ready(for: m.s.repo, on: m.s.host, worktree: chosen, purpose: .terminal)
        defer { again.connection.close() }
        let other = try await RemoteTerminal.start(in: again.worktree, path: again.path, place: .syncedFolder, chosen: chosen, host: m.s.host, over: again.connection)
        #expect(await m.merge(deleting: true)?.contains("still running") == true)
        #expect(m.status != nil)
        await again.connection.abandon(other.run.id)
    }

    /// Git writes longer or shorter markers where `.gitattributes` says so.
    @Test func conflictMarkersOfAnySizeAreUnresolved() async throws {
        let m = try await Merging(try await Setup(files: [".gitattributes": "a.txt conflict-marker-size=10\nb.txt conflict-marker-size=4\n", "a.txt": "a\n", "b.txt": "b\n", "c.txt": "c\n"]))
        defer { m.end() }
        for file in ["a.txt", "b.txt", "c.txt"] {
            try await m.commit("host\n", file)
            try await m.commit("local\n", file, here: true)
        }
        #expect(await m.merge() == nil)
        #expect(m.read("a.txt")?.hasPrefix("<<<<<<<<<< ") == true && m.read("b.txt")?.hasPrefix("<<<< ") == true)
        #expect(m.status?.conflicts == ["a.txt", "b.txt", "c.txt"])
        try m.s.write("both\n", "b.txt", at: m.path)
        try m.s.write("both\n", "c.txt", at: m.path)
        await m.s.sync.refreshWorktrees(root: m.s.repo, on: m.s.host)
        #expect(m.status?.conflicts == ["a.txt"])
        let list = try await m.s.sync.changesSource(root: m.s.repo, host: m.s.host).source.changeList(of: m.id)
        await #expect(throws: (any Error).self) {
            try await m.s.sync.commit(m.id, revision: list.revision, message: "Resolve", root: m.s.repo, on: m.s.host)
        }
    }

    /// Deleting comes only after a merge that worked, and trying again finishes what's left.
    @Test func aRetryFinishesAnInterruptedCleanup() async throws {
        struct Lost: Error {}
        let m = try await Merging(try await Setup(files: ["a.txt": "a\n"]))
        defer { m.end() }
        try await m.commit("one\n", "one.txt")
        let commit = try await m.tip(host: true)

        m.checkout = { _ in throw Lost() }
        #expect(await m.merge(deleting: true) != nil)
        #expect(await !m.isMerged(commit))
        #expect(m.status != nil && FileManager.default.fileExists(atPath: m.path + "/one.txt"))

        let service = try #require(m.s.context(m.state).service)
        m.checkout = { write in
            #expect(m.status != nil)
            try await write(service)
            m.s.backend.failOpen = Lost()
        }
        #expect(await m.merge(deleting: true)?.contains("is merged into main") == true)
        #expect(await m.isMerged(commit))
        #expect(m.status != nil)
        #expect(await m.hasLocalBranch())

        m.s.backend.failOpen = nil
        m.checkout = { _ in Issue.record("Merged twice") }
        #expect(await m.merge(deleting: true) == nil)
        #expect(m.kinds == [.delete] && m.status == nil)
        #expect(await !m.hasLocalBranch())
    }

    @Test func deletingAloneKeepsUnmergedCommitsUnlessToldOtherwise() async throws {
        let m = try await Merging(try await Setup(files: ["a.txt": "a\n"]))
        defer { m.end() }
        try await m.commit("one\n", "one.txt")
        await m.s.sync.refreshWorktrees(root: m.s.repo, on: m.s.host)
        #expect(await m.s.sync.deleteWorktree(try #require(m.status), root: m.s.repo, on: m.s.host))
        #expect(m.kinds == [.delete, .discard] && m.asked[0].message.contains("aren’t merged into main"))
        #expect(await m.hasLocalBranch())

        let other = try await Merging(m.s)
        try await other.commit("two\n", "two.txt")
        await m.s.sync.refreshWorktrees(root: m.s.repo, on: m.s.host)
        #expect(await other.hasLocalBranch())
        // Only one person may answer.
        m.answer = { $0 == .delete ? .alternative : .accepted }
        other.answer = m.answer
        #expect(await m.s.sync.deleteWorktree(try #require(other.status), root: m.s.repo, on: m.s.host))
        #expect(await !other.hasLocalBranch())
        #expect(await m.hasLocalBranch())
    }
}
