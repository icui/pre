import Foundation
import Testing
@testable import EditorCore

/// Step 37: running in the current folder or an isolated worktree, offline with real Git.
@MainActor
@Suite("Run worktrees", .serialized)
struct RunWorktreeTests {
    private let scratch: URL
    private let repo: URL

    init() throws {
        scratch = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appending(path: "pre run worktrees \(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        repo = scratch.appending(path: "my project", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    }

    @discardableResult
    private func git(_ args: String..., in folder: URL? = nil) async throws -> String {
        let output = await ProcessRunner.shared.run(ProcessRequest(
            executable: "/usr/bin/git", arguments: args, workingDirectory: folder ?? repo,
            environmentAdditions: ["GIT_CONFIG_GLOBAL": "/dev/null", "GIT_AUTHOR_NAME": "T", "GIT_AUTHOR_EMAIL": "t@example.com",
                                   "GIT_COMMITTER_NAME": "T", "GIT_COMMITTER_EMAIL": "t@example.com"]), timeout: 60)
        guard output.outcome.isSuccess else { throw GitSnapshot.Failure.git(output.stderrText) }
        return output.stdoutText
    }

    private func write(_ text: String, _ path: String, in folder: URL? = nil) throws {
        let url = (folder ?? repo).appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func read(_ path: String, in folder: URL) -> String? {
        try? String(contentsOf: folder.appending(path: path), encoding: .utf8)
    }

    /// A repository with a staged, an unstaged and an untracked change, and a private `.pre/`.
    private func makeRepository() async throws {
        try await git("init", "-q", "-b", "main")
        for name in ["staged.txt", "unstaged.txt", "draft.txt"] { try write("base\n", name) }
        try await git("add", ".")
        try await git("commit", "-q", "-m", "initial")
        try write("staged\n", "staged.txt")
        try await git("add", "staged.txt")
        try write("unstaged\n", "unstaged.txt")
        try write("new\n", "untracked.txt")
        try write("{}\n", ".pre/settings.json")
        try write("*\n", ".pre/.gitignore")
    }

    @Test func destinationsNeverFallBack() throws {
        let local = RunDestination(host: .thisMac, folder: .current)
        #expect(local.check(workspaceName: "notes", isGitRepository: false, hostProblem: nil) == .ready("This Mac · notes"))
        let worktree = RunDestination(host: .thisMac, folder: .newWorktree)
        #expect(worktree.check(workspaceName: "notes", isGitRepository: false, hostProblem: nil).problem != nil)
        let host = TaskHost.remote(id: UUID(), name: "Builder")
        #expect(RunDestination(host: host, folder: .current).check(workspaceName: "p", isGitRepository: true, hostProblem: nil).problem
                == "Runs on Builder always use a worktree.")
        #expect(RunDestination(host: host, folder: .newWorktree).check(workspaceName: "p", isGitRepository: true, hostProblem: "Offline.")
                == .unavailable("Offline."))

        var store = RunDestinationStore()
        let folder = scratch.appending(path: "w")
        #expect(store.preference(for: folder) == RunDestinationPreference())
        store.set(RunDestinationPreference(isolation: .worktree), for: folder)
        let file = scratch.appending(path: "RunDestinations.json")
        try store.save(to: file)
        #expect(RunDestinationStore.load(from: file).preference(for: folder).isolation == .worktree)
    }

    @Test func worktreeHoldsApprovedInputsAndLeavesTheCheckoutAlone() async throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        try await makeRepository()
        let before = try await SnapshotTransfer.state(repo)
        let liveStatus = try await git("status", "--porcelain=v1", "-uall")

        let request = IsolatedWorktreeRequest(mainCheckout: repo)
        #expect(request.destination.path.hasSuffix("/my project-worktrees/.pre/\(request.worktreeID)"))
        #expect(!request.copiesDotPre)
        let record = try await RunWorktrees.prepare(request, label: "build", drafts: ["draft.txt": Data("unsaved draft\n".utf8)])

        // Staged, unstaged, untracked and the approved draft are all in the copy; `.pre/` isn't.
        #expect(read("staged.txt", in: record.folder) == "staged\n")
        #expect(read("unstaged.txt", in: record.folder) == "unstaged\n")
        #expect(read("untracked.txt", in: record.folder) == "new\n")
        #expect(read("draft.txt", in: record.folder) == "unsaved draft\n")
        #expect(!FileManager.default.fileExists(atPath: record.folder.appending(path: ".pre").path))
        #expect(record.inputs == GitSnapshot.Inputs(staged: ["staged.txt"], unstaged: ["unstaged.txt"],
                                                     untracked: ["untracked.txt"], drafts: ["draft.txt"]))

        // The live index, HEAD, branches and files are untouched, and the draft stays unsaved.
        #expect(try await SnapshotTransfer.state(repo) == before)
        #expect(try await git("status", "--porcelain=v1", "-uall") == liveStatus)
        #expect(read("draft.txt", in: repo) == "base\n")
        // The copy has the workspace's HEAD (detached), staged state and working files.
        #expect(try await git("rev-parse", "--abbrev-ref", "HEAD", in: record.folder) == "HEAD\n")
        #expect(try await git("rev-parse", "HEAD", in: record.folder) == git("rev-parse", "HEAD"))
        #expect(Set(try await git("status", "--porcelain=v1", "-uall", in: record.folder).split(separator: "\n"))
                == ["M  staged.txt", " M unstaged.txt", " M draft.txt", "?? untracked.txt"])
        #expect(try await git("worktree", "list", "--porcelain").contains("locked Pre run worktree \(record.id)"))
        #expect(RunWorktrees.list(mainCheckout: repo) == [record])

        // Edits in the worktree are found for review; the checkout still sees none of them.
        try write("built\n", "staged.txt", in: record.folder)
        try write("out\n", "result.txt", in: record.folder)
        #expect(try await RunWorktrees.edits(in: record) == ["result.txt", "staged.txt"])
        #expect(read("staged.txt", in: repo) == "staged\n")

        // Changed inputs since the baseline: a later workspace edit isn't in the worktree.
        try write("later\n", "unstaged.txt")
        #expect(try await RunWorktrees.changedInputs(since: record, mainCheckout: repo) == ["draft.txt", "unstaged.txt"])
        #expect(read("unstaged.txt", in: record.folder) == "unstaged\n")
    }

    @Test func independentRunsGetSeparateFilesAndIndexes() async throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        try await makeRepository()
        async let first = RunWorktrees.prepare(IsolatedWorktreeRequest(mainCheckout: repo), label: "build")
        async let second = RunWorktrees.prepare(IsolatedWorktreeRequest(mainCheckout: repo), label: "test")
        let (a, b) = try await (first, second)
        #expect(a.folder != b.folder)
        let indexA = try await git("rev-parse", "--path-format=absolute", "--git-path", "index", in: a.folder)
        let indexB = try await git("rev-parse", "--path-format=absolute", "--git-path", "index", in: b.folder)
        let live = try await git("rev-parse", "--path-format=absolute", "--git-path", "index")
        #expect(Set([indexA, indexB, live]).count == 3)

        // Each copy starts with the workspace's staged state; staging in one leaves the other's alone.
        let stagedB = try await git("diff", "--cached", in: b.folder)
        #expect(try await git("diff", "--cached", "--name-only", in: b.folder) == "staged.txt\n")
        try write("only a\n", "staged.txt", in: a.folder)
        try await git("add", "staged.txt", in: a.folder)
        #expect(read("staged.txt", in: b.folder) == "staged\n")
        #expect(try await git("diff", "--cached", in: b.folder) == stagedB)
    }

    @Test func joiningSharesWithoutRefreshAndInUseWorktreesStay() async throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        try await makeRepository()
        let leases = RunWorktreeLeases()
        let record = try await RunWorktrees.prepare(IsolatedWorktreeRequest(mainCheckout: repo), label: "agent")
        let agent = ProcessRunID()
        leases.acquire(record.folder, runID: agent, label: "agent")
        try write("agent edit\n", "staged.txt", in: record.folder)

        // A related run may join; the same task twice may not.
        #expect(RunWorktrees.joinProblem(record, label: "build", leases: leases) == nil)
        #expect(RunWorktrees.joinProblem(record, label: "agent", leases: leases) != nil)

        // Joining after a workspace edit keeps the worktree as it is.
        try write("workspace edit\n", "unstaged.txt")
        #expect(read("staged.txt", in: record.folder) == "agent edit\n")
        #expect(read("unstaged.txt", in: record.folder) == "unstaged\n")

        // No removal while in use, and Git's own remove and prune refuse the locked worktree.
        await #expect(throws: GitSnapshot.Failure.self) { try await RunWorktrees.discard(record, mainCheckout: repo, leases: leases) }
        await #expect(throws: GitSnapshot.Failure.self) { try await git("worktree", "remove", "--force", record.path) }
        try await git("worktree", "prune")
        #expect(record.exists)

        // Awaiting review: kept across relaunch (the record), removed only by an explicit discard.
        leases.release(agent)
        var reviewed = record
        reviewed.awaitingReview = true
        try RunWorktrees.save(reviewed)
        #expect(RunWorktrees.record(at: record.folder)?.awaitingReview == true)
        #expect(RunWorktrees.list(mainCheckout: repo).first?.awaitingReview == true)
        try await RunWorktrees.discard(reviewed, mainCheckout: repo, leases: leases)
        #expect(!record.exists)
        #expect(RunWorktrees.list(mainCheckout: repo).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: RunWorktrees.container(for: repo).path))
        #expect(RunDestination(host: .thisMac, folder: .join(record))
            .check(workspaceName: "p", isGitRepository: true, hostProblem: nil).problem != nil)
    }

    @Test func nonGitFolderHasNoWorktree() async throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        try write("plain\n", "notes.txt")
        await #expect(throws: GitSnapshot.Failure.self) {
            _ = try await RunWorktrees.prepare(IsolatedWorktreeRequest(mainCheckout: repo), label: "build")
        }
        #expect(!FileManager.default.fileExists(atPath: RunWorktrees.container(for: repo).path))
    }
}
