import Foundation
import Testing
@testable import EditorCore

@Suite struct GitIndexCommandTests {
    private func git(_ args: [String], in dir: URL) async -> ProcessOutput {
        let request = ProcessRequest(executable: "/usr/bin/git", arguments: ["--literal-pathspecs"] + args,
                                     workingDirectory: dir,
                                     environmentAdditions: ["GIT_TERMINAL_PROMPT": "0", "LC_ALL": "C",
                                                            "GIT_CONFIG_GLOBAL": "/dev/null",
                                                            "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@t",
                                                            "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@t"])
        return await ProcessRunner.shared.startBuffered(request).wait()
    }

    private func status(_ dir: URL) async -> [String: String] {
        let output = await git(["status", "--porcelain=v2", "-z", "-uall"], in: dir)
        let status = GitStatus(porcelain: output.stdout)
        return Dictionary(uniqueKeysWithValues: status.changes.map { ($0.path, String([$0.index, $0.worktree])) })
    }

    private func change(_ path: String, in dir: URL) async -> GitChange {
        let output = await git(["status", "--porcelain=v2", "-z", "-uall"], in: dir)
        return GitStatus(porcelain: output.stdout).changes.first { $0.path == path }!
    }

    private func makeRepo() async throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "pre git index \(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        _ = await git(["init", "-q"], in: dir)
        return dir
    }

    private func write(_ text: String, _ name: String, in dir: URL) throws {
        try text.write(to: dir.appending(path: name), atomically: true, encoding: .utf8)
    }

    @Test func stagesAndUnstagesBothSidesOfAPartiallyStagedFile() async throws {
        let dir = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: dir) }
        try write("a\n", "-dual *.txt", in: dir)
        try write("x\n", "old.txt", in: dir)
        _ = await git(["add", "-A"], in: dir)
        _ = await git(["commit", "-qm", "init"], in: dir)

        try write("a\nb\n", "-dual *.txt", in: dir)
        _ = await git(["add", "--", "-dual *.txt"], in: dir)
        try write("a\nb\nc\n", "-dual *.txt", in: dir)
        _ = await git(["mv", "old.txt", "new.txt"], in: dir)
        try write("u\n", "-untracked", in: dir)
        #expect(await status(dir) == ["-dual *.txt": "MM", "new.txt": "R.", "-untracked": ".?"])

        // Unstaging the staged half keeps the worktree edit.
        var output = await git(GitIndexCommand.unstage(await change("-dual *.txt", in: dir), hasHead: true), in: dir)
        #expect(output.outcome.isSuccess, "\(output.stderrText)")
        #expect(await status(dir)["-dual *.txt"] == ".M")
        #expect(try String(contentsOf: dir.appending(path: "-dual *.txt"), encoding: .utf8) == "a\nb\nc\n")

        output = await git(GitIndexCommand.stage(await change("-dual *.txt", in: dir)), in: dir)
        #expect(output.outcome.isSuccess, "\(output.stderrText)")
        #expect(await status(dir)["-dual *.txt"] == "M.")

        // Unstaging a rename restores both paths in the index.
        output = await git(GitIndexCommand.unstage(await change("new.txt", in: dir), hasHead: true), in: dir)
        #expect(output.outcome.isSuccess, "\(output.stderrText)")
        #expect(await status(dir)["old.txt"] == ".D")
        #expect(await status(dir)["new.txt"] == ".?")

        // Staging a deletion and an untracked file in one command.
        let changes = [await change("old.txt", in: dir), await change("new.txt", in: dir), await change("-untracked", in: dir)]
        output = await git(GitIndexCommand.stage(changes), in: dir)
        #expect(output.outcome.isSuccess, "\(output.stderrText)")
        let staged = await status(dir)
        #expect(staged["new.txt"] == "R." && staged["-untracked"] == "A.")
    }

    @Test func unstagesBeforeTheFirstCommit() async throws {
        let dir = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: dir) }
        try write("a\n", "first.txt", in: dir)
        _ = await git(["add", "--", "first.txt"], in: dir)
        #expect(await status(dir) == ["first.txt": "A."])
        let output = await git(GitIndexCommand.unstage(await change("first.txt", in: dir), hasHead: false), in: dir)
        #expect(output.outcome.isSuccess, "\(output.stderrText)")
        #expect(await status(dir) == ["first.txt": ".?"])
    }
}
