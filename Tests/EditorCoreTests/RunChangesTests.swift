import Foundation
import Testing
@testable import EditorCore
@testable import PreAgents

/// Reviewing what a run changed in the open folder, and reverting it, with real Git.
@MainActor
@Suite("Run changes", .serialized)
struct RunChangesTests {
    private let scratch: URL
    private let repo: URL

    init() throws {
        scratch = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appending(path: "pre run changes \(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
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

    @Test func runOnPreferenceIsKeptAndNewWorktreesStartWithIt() throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        let host = TaskHost.remote(id: UUID(), name: "Builder")
        let folder = scratch.appending(path: "main"), other = scratch.appending(path: "side")
        var store = RunDestinationStore()
        #expect(store.preference(for: folder) == RunDestinationPreference())
        store.set(RunDestinationPreference(host: host), for: folder)
        let file = scratch.appending(path: "RunDestinations.json")
        try store.save(to: file)
        #expect(RunDestinationStore.load(from: file).preference(for: folder).host == host)

        store.startWorktree(at: other, from: folder)
        #expect(store.preference(for: other).host == host)
        store.set(RunDestinationPreference(), for: other)
        #expect(store.preference(for: folder).host == host)
    }

    @Test func revertingKeepsLaterEdits() async throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        try await makeRepository()
        try write("1\n2\n3\n", "draft.txt")
        let start = await DirectComparison.begin(root: repo)
        try write("first\n2\n3\n", "draft.txt")
        try FileManager.default.moveItem(at: repo.appending(path: "staged.txt"), to: repo.appending(path: "renamed"))
        let direct = await start.review()
        #expect(Set(direct.changes.map(\.path)) == ["draft.txt", "renamed", "staged.txt"])
        let change = try #require(direct.changes.first { $0.path == "draft.txt" })
        try write("first\n2\nlast\n", "draft.txt")
        try RunRevertPlan.make(for: change, root: repo).apply(root: repo)
        #expect(read("draft.txt", in: repo) == "1\n2\nlast\n")
    }

    @Test func directReviewKeepsLocalPathsAndUnavailableVersions() async throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        for gitFolder in [false, true] {
            if gitFolder { try await makeRepository() }
            let start = await DirectComparison.begin(root: repo)
            let mark = gitFolder ? "git" : "plain"
            try write(mark, ".env.example")
            try write(mark, ".config/settings")
            try write(mark, "Credentials/sample")
            try write(String(repeating: mark, count: gitFolder ? 210_000 : 120_000), "app.lock")
            try write(mark + "\0", "image.png")
            try write(String(repeating: mark, count: 400_000), "large")
            let review = await start.review(reported: ["image.png"])
            #expect(!review.isTruncated)
            let files = Dictionary(uniqueKeysWithValues: review.changes.map { ($0.path, $0) })
            for path in [".env.example", ".config/settings", "Credentials/sample", "app.lock"] {
                #expect(files[path]?.hasDiff == true)
            }
            #expect(files["image.png"]?.isReported == true)
            #expect(files["image.png"]?.after == .unavailable)
            #expect(files["large"]?.after == .unavailable)
        }
    }

    @Test func directNestedRepositoryReview() async throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        try await makeRepository()
        let child = repo.appending(path: "nested")
        try await git("init", "-q", "nested")
        try write("before\n", "nested/file")
        try await git("add", "file", in: child)
        try await git("commit", "-qm", "nested", in: child)
        try await git("add", "nested")
        let start = await DirectComparison.begin(root: repo)
        try write("after\n", "nested/file")
        let review = await start.review(reported: ["nested/file"])
        let change = try #require(review.changes.first)
        #expect(change.path == "nested/file" && change.isReported)
        #expect(change.before == .text("before\n"))
        #expect(change.after == .text("after\n"))
        try RunRevertPlan.make(for: change, root: repo).apply(root: repo)
        #expect(read("nested/file", in: repo) == "before\n")
    }

    @Test func failedFinalComparisonLeavesReviewCard() async throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        try await makeRepository()
        let start = await DirectComparison.begin(root: repo)
        try await git("init", "-q", "new")
        try write("new", "new/file")
        let review = await start.review()
        #expect(review.changesUnavailable && !review.isTruncated)
        var chat = ChatSession(id: "chat:1", title: "test", provider: .claude)
        chat.send(ChatDraft(text: "edit"))
        chat.apply(.turnCompleted(summary: nil, usage: nil))
        chat.addReview(changes: review.changes, changesUnavailable: review.changesUnavailable)
        #expect(chat.reviews.first?.changesUnavailable == true)
        #expect(chat.run.badge == .review)
    }

    @Test func changesAreReadInBatches() async throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        try await git("init", "-q", "-b", "main")
        for i in 0..<100 { try write("before \(i)\n", "\(i).txt") }
        try await git("add", ".")
        let base = try await git("write-tree").trimmingCharacters(in: .whitespacesAndNewlines)
        for i in 0..<100 { try write("after \(i)\n", "\(i).txt") }
        try write(String(repeating: "x", count: 1_048_577), "large")
        try await git("add", ".")
        let tree = try await git("write-tree").trimmingCharacters(in: .whitespacesAndNewlines)
        actor Calls {
            var count = 0
            func record() { count += 1 }
        }
        let calls = Calls()
        let runner = GitRunner { directory, arguments, environment, stdin in
            if arguments.first == "cat-file" { await calls.record() }
            return try await GitSnapshot.runner.data(arguments, in: directory, environment: environment, stdin: stdin)
        }
        let result = try await GitBaselines.changes(from: base, to: tree, in: repo.path, git: runner)
        #expect(await calls.count == 2)
        #expect(result.files.count == 100)
        #expect(result.files["42.txt"]?.after == Data("after 42\n".utf8))
        #expect(result.omitted == [.init(path: "large", reason: .tooLarge)])
    }

    @Test func lfsPointersAreNeverRestored() async throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        try await makeRepository()
        let pointer = "version https://git-lfs.github.com/spec/v1\noid sha256:" + String(repeating: "a", count: 64) + "\nsize 5000\n"
        try write(pointer, "logo.png")
        let start = await DirectComparison.begin(root: repo)
        try FileManager.default.removeItem(at: repo.appending(path: "logo.png"))
        let review = await start.review()
        let change = try #require(review.changes.first)
        #expect(change.path == "logo.png" && change.before == .unavailable)
        #expect(RunRevertPlan.make(for: change, root: repo).action() == nil)
    }

    @Test func directBatchManyFiles() async throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        try await makeRepository()
        for i in 0..<2_000 { try write("old \(i)\n", "file-\(i)") }
        let start = await DirectComparison.begin(root: repo)
        for i in 0..<2_000 { try write("new \(i)\n", "file-\(i)") }
        try write("", "empty")
        try write("no newline", "no-newline")
        try write("a\0b\nc", "binary")
        let clock = ContinuousClock()
        let began = clock.now
        let review = await start.review()
        print("2,000 modified files and three additions reviewed in \(began.duration(to: clock.now))")
        #expect(review.changes.count == 2_003)
        let files = Dictionary(uniqueKeysWithValues: review.changes.map { ($0.path, $0) })
        #expect(files["empty"]?.after == .text(""))
        #expect(files["no-newline"]?.after == .text("no newline"))
        #expect(files["binary"]?.after == .unavailable)
        #expect((0..<2_000).allSatisfy { i in
            let file = files["file-\(i)"]
            return file?.before == .text("old \(i)\n") && file?.after == .text("new \(i)\n")
        })
    }
}
