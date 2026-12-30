import EditorCore
import Foundation
import PreCore
import PreHostClient
@testable import PreHostUI
@testable import PreServer
import Testing

/// Committing in a host's worktree with the hooks active there, as Changes does it.
extension HostSyncTests {
    @MainActor private final class Hooked {
        let s: Setup, state = HostWorktreeChanges(), id: String, branch: String, path: String

        init(files: [String: String] = ["a.txt": "a\n", "b.txt": "b\n"]) async throws {
            s = try await Setup(files: files)
            s.answer { _ in [] }
            try await s.git("config", "user.name", "Local Person")
            try await s.git("config", "user.email", "local@example.com")
            let made = try await s.sync.createWorktree(for: s.repo, on: s.host, hasUnsavedEdits: false).worktree
            (id, branch) = (made.id, made.branch)
            path = try #require(s.sync.status(of: made.id, root: s.repo, host: s.host.id)).path
            try await s.git("config", "core.hooksPath", s.home + "/hooks", at: path)
        }

        func hook(_ name: String, _ script: String) throws {
            try s.write("#!/bin/sh\n" + script + "\n", "hooks/" + name, at: s.home)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: s.home + "/hooks/" + name)
        }

        func removeHooks() throws { try FileManager.default.removeItem(atPath: s.home + "/hooks") }

        func commit(_ message: String = "Work") async {
            await s.sync.refreshWorktrees(root: s.repo, on: s.host)
            await state.refresh(id, sync: s.sync, root: s.repo, host: s.host)
            state.messages[id] = message
            await state.commit(id, sync: s.sync, root: s.repo, host: s.host)
        }

        func settle(undoing: Bool) async throws {
            await state.settle(try #require(status?.branch?.hookAdditions), in: id, undoing: undoing, sync: s.sync, root: s.repo, host: s.host)
        }

        var status: ManagedWorktreeStatus? { s.sync.status(of: id, root: s.repo, host: s.host.id) }
        func git(_ arguments: String...) async throws -> String {
            let output = await ProcessRunner.shared.run(ProcessRequest(executable: "/usr/bin/git", arguments: arguments, workingDirectory: URL(fileURLWithPath: path)))
            guard output.outcome.isSuccess else { throw ServerFailure.git(message: output.stderrText) }
            return output.stdoutText.trimmingCharacters(in: .newlines)
        }
        func local() async -> String? { try? await s.git("rev-parse", "--verify", "--quiet", "refs/heads/" + branch) }
        func staging() -> [String: String] {
            Dictionary(uniqueKeysWithValues: (state.lists[id]?.entries ?? []).map { ($0.path, $0.statusCode) })
        }
    }

    @Test func hooksRunAsWithGitCommit() async throws {
        let h = try await Hooked()
        defer { h.s.end() }
        let log = h.s.home + "/log"
        try h.hook("pre-commit", #"echo "pre $GIT_AUTHOR_NAME $HOME" >> "\#(log)"; if read -r x; then exit 1; fi; echo formatted > a.txt; git add a.txt"#)
        try h.hook("prepare-commit-msg", #"echo "prepare" >> "\#(log)"; echo "Prepared" >> "$1""#)
        try h.hook("commit-msg", #"echo "msg" >> "\#(log)"; echo "Checked" >> "$1""#)
        try h.hook("post-commit", #"echo "post" >> "\#(log)"; (sleep 30) & exit 1"#)
        try h.s.write("edit\n", "a.txt", at: h.path)
        let start = ContinuousClock.now
        await h.commit("#1 Work")
        #expect(h.state.failures[h.id] == nil && h.state.messages[h.id] == nil, "\(h.state.failures) \(h.state.outputs)")
        // What a hook leaves running isn't waited for.
        #expect(ContinuousClock.now - start < .seconds(20))
        #expect(read(log) == "pre Local Person \(h.s.home)\nprepare\nmsg\npost\n")
        #expect(try await h.git("log", "-1", "--format=%B%an <%ae> %cn") == "#1 Work\nPrepared\nChecked\nLocal Person <local@example.com> Local Person")
        #expect(try await h.git("show", "HEAD:a.txt") == "formatted")
        #expect(try await h.git("status", "--porcelain") == "" && h.status?.branch?.hookAdditions == nil)
        #expect(try await h.local() == h.git("rev-parse", "HEAD"))

        // Pre's other commands there run none.
        try h.hook("post-checkout", "echo checkout >> '\(log)'")
        try h.hook("reference-transaction", "echo ref >> '\(log)'")
        await h.s.sync.refreshWorktrees(root: h.s.repo, on: h.s.host)
        await h.state.refresh(h.id, sync: h.s.sync, root: h.s.repo, host: h.s.host)
        #expect(read(log)?.contains("ref") == false && read(log)?.contains("checkout") == false)

        // Only the checking hooks are skipped.
        try h.removeHooks()
        try h.hook("pre-commit", "exit 1")
        try h.hook("commit-msg", "exit 1")
        try h.hook("post-commit", "echo ran > '\(h.s.home)/post'")
        try h.s.write("again\n", "a.txt", at: h.path)
        h.state.skipsHooks = [h.id]
        await h.commit("Skipped")
        #expect(try await h.git("log", "-1", "--format=%s") == "Skipped")
        #expect(read(h.s.home + "/post") == "ran\n")
    }

    @Test func aRejectedCommitKeepsEditsStagingAndMessage() async throws {
        let h = try await Hooked()
        defer { h.s.end() }
        let head = try await h.git("rev-parse", "HEAD")
        try h.hook("pre-commit", #"echo hook >> a.txt; git add a.txt; echo loose >> b.txt; printf '\033[31mno good\033[0m\n'; echo why >&2; exit 1"#)
        try h.s.write("edit\n", "a.txt", at: h.path)
        try h.s.write("new\n", "new.txt", at: h.path)
        await h.commit("Keep me")
        #expect(h.state.outputs[h.id] == "no good\nwhy" && h.state.messages[h.id] == "Keep me")
        #expect(h.state.failures[h.id]?.contains("stopped the commit") == true)
        #expect(try await h.git("rev-parse", "HEAD") == head)
        // Only what the hook staged is staged.
        #expect(try await h.git("status", "--porcelain") == "M  a.txt\n M b.txt\n?? new.txt")
        #expect(h.staging() == ["a.txt": "M.", "b.txt": ".M", "new.txt": ".A"])
        #expect(read(h.path + "/a.txt") == "edit\nhook\n")

        // A file taken away before the retry isn't in the way.
        try FileManager.default.removeItem(atPath: h.path + "/new.txt")
        try h.removeHooks()
        await h.commit("Keep me")
        #expect(h.state.failures[h.id] == nil)
        #expect(try await h.git("show", "--format=%s", "--name-only", "HEAD") == "Keep me\n\na.txt\nb.txt")
    }

    @Test func partlyStagedFilesArentShownAsConflicts() {
        for (before, after, letter) in [("000000 0", "100644 1", "A"), ("100644 1", "000000 0", "D"), ("100644 1", "100644 2", "M")] {
            var entry = HostChangeList.Entry(path: "a.txt", before: before, after: after)
            entry.staging = .partial
            let badge = GitStatusColors.badge(for: entry.statusCode)
            #expect(String(badge.letter) == letter && badge.staging == .partial)
        }
    }

    @Test func filesAHookAddsAreNamedAndTheCommitCanBeUndone() async throws {
        let h = try await Hooked()
        defer { h.s.end() }
        let head = try await h.git("rev-parse", "HEAD")
        try h.hook("pre-commit", "echo made > made.txt; echo changed > b.txt; git add -A; echo later > b.txt")
        try h.s.write("edit\n", "a.txt", at: h.path)
        await h.commit()
        let additions = try #require(h.status?.branch?.hookAdditions)
        #expect(additions.files == ["b.txt", "made.txt"] && additions.count == 2 && additions.parent.value == head)
        // Until it's settled the commit stays there, nothing is committed on top and it can't be merged.
        #expect(await h.local() == nil)
        await h.commit("More")
        #expect(h.state.failures[h.id]?.contains("Undo Commit") == true)
        #expect(try await h.git("rev-parse", "HEAD") == additions.commit.value)

        h.state.messages[h.id] = nil
        try await h.settle(undoing: true)
        #expect(h.status?.branch?.hookAdditions == nil && h.s.sync.worktreeNotice == nil && h.state.messages[h.id] == "Work")
        #expect(try await h.git("rev-parse", "HEAD") == head)
        #expect(read(h.path + "/a.txt") == "edit\n" && read(h.path + "/made.txt") == "made\n" && read(h.path + "/b.txt") == "later\n")
        // A version that's only in the commit stays staged.
        #expect(try await h.git("show", ":b.txt") == "changed")
        #expect(h.staging() == ["a.txt": ".M", "b.txt": "MM", "made.txt": ".A"])
        #expect(await h.local() == nil)

        // Now it's all been seen.
        await h.commit()
        #expect(h.state.failures[h.id] == nil && h.status?.branch?.hookAdditions == nil)
        #expect(try await h.local() == h.git("rev-parse", "HEAD"))

        // Keeping it brings it here.
        try h.hook("pre-commit", "echo two > two.txt; git add -A")
        try h.s.write("edit 2\n", "a.txt", at: h.path)
        await h.commit()
        #expect(try await h.local() != h.git("rev-parse", "HEAD"))
        try await h.settle(undoing: false)
        #expect(try await h.local() == h.git("rev-parse", "HEAD"))
    }

    @Test func aCommitWhoseLastHookStillRunsWaitsThere() async throws {
        let h = try await Hooked()
        defer { h.s.end() }
        let started = h.s.home + "/started", go = h.s.home + "/go"
        try h.hook("pre-commit", "echo made > made.txt; git add -A")
        try h.hook("post-commit", "touch '\(started)'; while [ ! -e '\(go)' ]; do sleep 0.1; done")
        try h.s.write("edit\n", "a.txt", at: h.path)
        let commit = Task { await h.commit("First") }
        try await h.s.waitUntil { FileManager.default.fileExists(atPath: started) }
        #expect(FileManager.default.fileExists(atPath: started))
        await h.s.sync.refreshWorktrees(root: h.s.repo, on: h.s.host)
        #expect(h.status?.isCommitting == true && h.status?.newCommits == 1)
        #expect(await h.local() == nil)
        // The next message is typed meanwhile.
        h.state.messages[h.id] = "Second"
        try h.s.write("", "go", at: h.s.home)
        await commit.value
        #expect(h.status?.branch?.hookAdditions?.files == ["made.txt"] && h.state.messages[h.id] == "Second")
        #expect(await h.local() == nil)
        // Undoing brings back the one that was committed, unless another was typed.
        h.state.messages[h.id] = nil
        try await h.settle(undoing: true)
        #expect(h.state.messages[h.id] == "First")
        #expect(await h.local() == nil)
    }

    @Test func undoingAMergeCommitKeepsTheMerge() async throws {
        let h = try await Hooked()
        defer { h.s.end() }
        try h.s.write("theirs\n", "b.txt", at: h.path)
        _ = try await h.git("checkout", "--quiet", "-b", "side")
        _ = try await h.git("-c", "user.name=T", "-c", "user.email=t@t", "commit", "--quiet", "-am", "side")
        let side = try await h.git("rev-parse", "HEAD")
        _ = try await h.git("checkout", "--quiet", h.branch)
        _ = try await h.git("-c", "user.name=T", "-c", "user.email=t@t", "merge", "--quiet", "--no-ff", "--no-commit", "side")
        try h.hook("pre-commit", "echo made > made.txt; git add -A")
        await h.commit("Merge")
        #expect(h.status?.branch?.hookAdditions?.files == ["made.txt"])
        try await h.settle(undoing: true)
        #expect(h.status?.conflicts == [])
        try h.removeHooks()
        try FileManager.default.removeItem(atPath: h.path + "/made.txt")
        await h.commit("Merge")
        #expect(h.state.failures[h.id] == nil)
        #expect(try await h.git("rev-parse", "HEAD^2") == side)
    }

    @Test func aHangingHookCanBeCanceled() async throws {
        let h = try await Hooked()
        defer { h.s.end() }
        let head = try await h.git("rev-parse", "HEAD"), started = h.s.home + "/started"
        try h.hook("pre-commit", "trap '' TERM; echo waiting; touch '\(started)'; while :; do sleep 1; done")
        try h.s.write("edit\n", "a.txt", at: h.path)
        let commit = Task { await h.commit("Slow") }
        try await h.s.waitUntil { FileManager.default.fileExists(atPath: started) }
        // Any device sees it, and another worktree can be made meanwhile.
        await h.s.sync.refreshWorktrees(root: h.s.repo, on: h.s.host)
        #expect(h.status?.isCommitting == true)
        #expect(h.s.sync.activity.isEmpty && h.s.sync.committing == [h.id])
        let other = try await h.s.sync.createWorktree(for: h.s.repo, on: h.s.host, hasUnsavedEdits: false).worktree
        let place = try #require(h.s.sync.status(of: other.id, root: h.s.repo, host: h.s.host.id)).path
        try h.s.write("other\n", "a.txt", at: place)
        let list = try await h.s.sync.changesSource(root: h.s.repo, host: h.s.host).source.changeList(of: other.id)
        let made = try await h.s.sync.commit(other.id, revision: list.revision, message: "Other", skippingHooks: true, root: h.s.repo, on: h.s.host)
        #expect(made.commit != nil && h.s.sync.committing == [h.id])
        await h.s.sync.cancelCommit(h.id, root: h.s.repo, on: h.s.host)
        await commit.value
        #expect(h.state.failures[h.id]?.contains("canceled") == true && h.state.outputs[h.id] == "waiting" && h.state.messages[h.id] == "Slow")
        #expect(try await h.git("rev-parse", "HEAD") == head && h.status?.isCommitting == false)
        #expect(try await h.git("status", "--porcelain") == " M a.txt")

        // Too late to cancel: the commit is there.
        try h.removeHooks()
        try FileManager.default.removeItem(atPath: started)
        try h.hook("post-commit", "touch '\(started)'; sleep 60")
        let late = Task { await h.commit("Made") }
        try await h.s.waitUntil { FileManager.default.fileExists(atPath: started) }
        await h.s.sync.cancelCommit(h.id, root: h.s.repo, on: h.s.host)
        await late.value
        #expect(h.state.failures[h.id] == nil)
        #expect(try await h.git("log", "-1", "--format=%s") == "Made")
    }
}
