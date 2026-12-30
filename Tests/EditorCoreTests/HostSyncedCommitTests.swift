import EditorCore
import Foundation
import PreCore
import PreExecution
import PreHostClient
@testable import PreHostUI
@testable import PreServer
import Testing

/// Committing in the synced folder and taking the commit here, with real Git on both sides.
extension HostSyncTests {
    @MainActor private final class Syncing {
        let s: Setup, state = RemoteChangesState(), path: String
        var asked: [(kind: HostWorktreeQuestion.Kind, message: String)] = []
        var answer: (HostWorktreeQuestion.Kind) -> HostWorktreeQuestion.Answer = { _ in .accepted }
        var taken: [MadeCommit] = []
        var restored: String?
        /// Files with unsaved edits here.
        var drafts: [String: Data] = [:]
        private var watching: Task<Void, Never>?

        init(files: [String: String] = ["a.txt": "a\n", "b.txt": "b\n"]) async throws {
            s = try await Setup(files: files)
            s.answer { _ in [] }
            try await s.identify()
            path = try await s.run().path
            // Only this test's hooks, whatever this account has.
            try await s.git("config", "core.hooksPath", s.home + "/hooks", at: path)
            s.sync.hostCommitTaken = { [weak self] in self?.taken.append($1) }
            watching = Task { [weak self] in
                while !Task.isCancelled {
                    if let self, let question = s.sync.worktreeQuestion {
                        asked.append((question.kind, question.message))
                        question.finish(answer(question.kind))
                    }
                    try? await Task.sleep(for: .milliseconds(5))
                }
            }
        }

        func end() { watching?.cancel(); s.end() }

        func hook(_ name: String, _ script: String) throws {
            try s.write("#!/bin/sh\n" + script + "\n", "hooks/" + name, at: s.home)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: s.home + "/hooks/" + name)
        }
        func removeHooks() throws { try FileManager.default.removeItem(atPath: s.home + "/hooks") }

        func context(_ options: CommitOptions = CommitOptions()) -> RemoteChangesContext {
            s.context(state, options: options, drafts: drafts) { [weak self] in self?.restored = $0 }
        }
        func refresh() async { await state.refresh(s.sync, root: s.repo, host: s.host) { [:] } }
        func commit(_ message: String = "From host", _ options: CommitOptions = CommitOptions()) async {
            await refresh()
            await state.commitOnHost(context(options), message: message)
        }
        func undo() async { await state.undoHostCommit(context(), sync: s.sync, host: s.host) }
        func bring() async { await state.bringHostCommit(context(), sync: s.sync, host: s.host) }

        func bringCommits() async { s.sync.bringProblem = nil; await state.bringCommits(context(), sync: s.sync, host: s.host) }

        var here: String { get async throws { try await s.git("rev-parse", "main") } }
        var there: String { get async throws { try await s.git("rev-parse", "HEAD", at: path) } }
        func isClean() async throws -> Bool { try await s.git("status", "--porcelain").isEmpty }
        func isCleanThere() async throws -> Bool { try await s.git("status", "--porcelain", at: path).isEmpty }
        /// Both sides are at the same commit, nothing waits, and another sync finds nothing to do.
        func isSettled() async throws -> Bool {
            _ = try await s.run(.background)
            let record = s.record
            let same = try await here == there
            let clean = try await isClean(), cleanThere = try await isCleanThere()
            return same && clean && cleanThere && record.hostCommit == nil && record.isPaused == nil && record.changes == nil
        }

        /// Runs `action` as the `count`th connection from now is opened.
        func onOpen(_ count: Int, _ action: @escaping () async throws -> Void) {
            s.backend.onNextOpen = { [weak self] in
                if count == 1 { try await action() } else { self?.onOpen(count - 1, action) }
            }
        }
    }

    /// The connection that would bring the commit here, after the ones that sync and read the list.
    private static let returning = 3

    @Test func aHostCommitWithItsHooksComesToTheBranchHere() async throws {
        let c = try await Syncing(files: ["a.txt": "a\n", "gone.txt": "g\n"])
        defer { c.end() }
        try c.hook("pre-commit", "echo formatted > a.txt; git add a.txt; echo ran >> '\(c.s.home)/log'")
        let parent = try await c.here
        try c.s.write("edit\n", "a.txt", at: c.path)
        try FileManager.default.removeItem(atPath: c.path + "/gone.txt")
        // More than can be retrieved at once.
        for index in 0..<(WorktreeChanges.maxFiles + 5) { try c.s.write("\(index)\n", "many/\(index).txt", at: c.path) }
        let binary = Data((0..<4096).map { UInt8($0 % 256) })
        try binary.write(to: URL(fileURLWithPath: c.path + "/image.bin"))
        await c.commit("From host", CommitOptions(signOff: true))
        #expect(c.state.failure == nil && c.state.problem == nil && c.asked.isEmpty, "\(c.state.failure ?? "")")
        #expect(read(c.s.home + "/log") == "ran\n")
        #expect(try await c.s.git("log", "-1", "--format=%P %an <%ae>%n%B") == "\(parent) Local Person <local@example.com>\nFrom host\n\nSigned-off-by: Local Person <local@example.com>")
        #expect(read(c.s.repo.path + "/a.txt") == "formatted\n" && read(c.s.repo.path + "/gone.txt") == nil)
        #expect(try Data(contentsOf: c.s.repo.appending(path: "image.bin")) == binary)
        #expect(try await c.s.git("show", "--format=", "--name-only").split(separator: "\n").count == WorktreeChanges.maxFiles + 8)
        let made = try await c.here
        #expect(c.taken == [MadeCommit(hash: made, previous: parent, message: "From host", amended: false)])
        #expect(try await c.s.git("symbolic-ref", "--short", "HEAD") == "main")
        #expect(try await c.s.git("for-each-ref", "refs/pre/worktrees/").isEmpty)
        #expect(!c.state.isApplying && !c.state.isCommitting && c.state.entries.isEmpty)
        #expect(try await c.isSettled())

        // Edits on either side still go across.
        try c.s.write("next\n", "a.txt")
        _ = try await c.s.run()
        #expect(read(c.path + "/a.txt") == "next\n")
    }

    @Test func aHookThatRejectsTheCommitKeepsTheEdits() async throws {
        let c = try await Syncing()
        defer { c.end() }
        let head = try await c.here
        try c.hook("pre-commit", "echo no good; exit 1")
        try c.s.write("edit\n", "a.txt", at: c.path)
        await c.commit()
        #expect(c.state.failure?.contains("stopped the commit") == true && c.state.commitOutput == "no good")
        #expect(try await c.here == head)
        #expect(try await c.there == head)
        #expect(c.s.record.hostCommit == nil)
        #expect(read(c.path + "/a.txt") == "edit\n" && c.state.entries.map(\.path) == ["a.txt"])
        await c.commit("Skipped", CommitOptions(skipHooks: true))
        #expect(c.state.failure == nil && c.state.commitOutput == nil)
        #expect(try await c.s.git("log", "-1", "--format=%s") == "Skipped")
        #expect(try await c.isSettled())
    }

    @Test func aHangingHookOnAHostCanBeCanceled() async throws {
        let c = try await Syncing()
        defer { c.end() }
        try c.hook("pre-commit", "echo started > '\(c.s.home)/started'; while :; do sleep 1; done")
        try c.s.write("edit\n", "a.txt", at: c.path)
        await c.refresh()
        let work = Task { await c.state.commitOnHost(c.context(), message: "From host") }
        try await c.s.waitUntil { read(c.s.home + "/started") != nil }
        let folder = try #require(c.state.folderID)
        #expect(c.s.sync.committing == [folder])
        await c.s.sync.cancelCommit(folder, root: c.s.repo, on: c.s.host)
        await work.value
        #expect(c.state.failure?.contains("canceled") == true && c.s.sync.committing.isEmpty)
        #expect(read(c.path + "/a.txt") == "edit\n")
        #expect(try await c.here == c.there)
    }

    @Test func secretsAreNamedAndLeftOutUnlessApproved() async throws {
        let c = try await Syncing()
        defer { c.end() }
        let head = try await c.here
        try c.s.write("edit\n", "a.txt", at: c.path)
        try c.s.write("KEY=1\n", ".env", at: c.path)
        try c.s.write("-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXktdjEAAAAA\n-----END OPENSSH PRIVATE KEY-----\n", "notes.txt", at: c.path)
        c.answer = { _ in .declined }
        await c.commit()
        #expect(c.asked.map(\.kind) == [.commitSecrets] && c.asked[0].message.contains(".env\nnotes.txt"))
        #expect(try await c.here == head)
        #expect(try await c.there == head)
        #expect(c.state.failure == nil)

        c.answer = { _ in .accepted }
        await c.commit("Without")
        #expect(c.state.failure == nil)
        #expect(try await c.s.git("show", "--format=%s", "--name-only") == "Without\n\na.txt")
        #expect(read(c.s.repo.path + "/.env") == nil && read(c.path + "/.env") == "KEY=1\n")
        #expect(Set(c.state.omitted.map(\.path) + c.state.entries.map(\.path)) == [".env", "notes.txt"])

        // Nothing else is left, so agreeing includes them.
        await c.commit("With")
        #expect(c.state.failure == nil)
        #expect(try await c.s.git("show", "--format=%s", "--name-only") == "With\n\n.env\nnotes.txt")
        #expect(try await c.isSettled())
    }

    @Test func whatWasStagedOfAFileLeftOutStaysStaged() async throws {
        let c = try await Syncing(files: ["a.txt": "a\n", ".env": "V=0\n"])
        defer { c.end() }
        try c.s.write("V=staged\n", ".env", at: c.path)
        try c.s.write("KEY=1\n", "new.pem", at: c.path)
        try await c.s.git("add", ".env", "new.pem", at: c.path)
        try c.s.write("V=working\n", ".env", at: c.path)
        try c.s.write("edit\n", "a.txt", at: c.path)
        await c.commit()
        #expect(c.state.failure == nil)
        #expect(try await c.s.git("show", "--format=", "--name-only") == "a.txt")
        // Also after the sync that moved the host to the commit here.
        _ = try await c.s.run(.background)
        #expect(try await c.here == c.there)
        #expect(try await c.s.git("show", ":.env", at: c.path) == "V=staged")
        #expect(try await c.s.git("diff", "--cached", "--name-status", at: c.path) == "M\t.env\nA\tnew.pem")
        #expect(read(c.path + "/.env") == "V=working\n")
    }

    @Test func aPrivateKeyInALargeFileIsNamed() async throws {
        let c = try await Syncing()
        defer { c.end() }
        let key = "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXktdjEAAAAA\n-----END OPENSSH PRIVATE KEY-----\n"
        // The key starts in the first piece read and goes on in the second.
        try c.s.write(String(repeating: "x", count: (1 << 20) - 20) + "\n" + key, "large.log", at: c.path)
        try c.s.write(String(repeating: "plain line\n", count: 200_000), "plain.log", at: c.path)
        c.answer = { _ in .declined }
        await c.commit()
        #expect(c.asked.map(\.kind) == [.commitSecrets])
        #expect(c.asked.first?.message.contains("large.log") == true && c.asked.first?.message.contains("plain.log") == false)
    }

    @Test func hooksOnlyHereAreMentionedOnce() async throws {
        let c = try await Syncing()
        defer { c.end() }
        try c.s.write("#!/bin/sh\nexit 1\n", ".git/hooks/pre-commit")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: c.s.repo.path + "/.git/hooks/pre-commit")
        try c.s.write("edit\n", "a.txt", at: c.path)
        c.answer = { _ in .declined }
        await c.commit()
        #expect(c.asked.map(\.kind) == [.commitWithoutHooks] && c.state.failure == nil)
        #expect(try await c.s.git("log", "-1", "--format=%s") == "initial")
        c.answer = { _ in .accepted }
        await c.commit("One")
        try c.s.write("more\n", "a.txt", at: c.path)
        await c.commit("Two")
        #expect(c.asked.count == 2 && c.state.failure == nil)
        #expect(try await c.s.git("log", "-2", "--format=%s") == "Two\nOne")
    }

    @Test func aHookThatAddsAnExcludedFileStopsTheReturn() async throws {
        let c = try await Syncing()
        defer { c.end() }
        let head = try await c.here
        try c.hook("pre-commit", "git add -A")
        try c.s.write("edit\n", "a.txt", at: c.path)
        try c.s.write("KEY=1\n", ".env", at: c.path)
        await c.commit("Too much")
        let made = try #require(c.s.sync.hostCommit(root: c.s.repo, host: c.s.host.id)?.made)
        #expect(made.additions?.files == [".env"])
        // Nothing of it was sent, and syncing or trying again doesn't change that.
        await c.bring()
        _ = try? await c.s.run(.background)
        await #expect(throws: (any Error).self) { try await c.s.git("cat-file", "-e", made.commit.value) }
        #expect(try await c.here == head)
        #expect(try await c.isClean())
        #expect(try await c.there == made.commit.value)

        await c.undo()
        #expect(c.state.failure == nil && c.restored == "Too much")
        #expect(try await c.there == head)
        #expect(try await c.here == head)
        #expect(c.s.record.hostCommit == nil && c.s.record.isPaused == nil)
        #expect(read(c.path + "/a.txt") == "edit\n" && read(c.path + "/.env") == "KEY=1\n")
        try c.removeHooks()
        await c.commit("Just right")
        #expect(try await c.s.git("show", "--format=%s", "--name-only") == "Just right\n\na.txt")
    }

    @Test func aCommitComesHereAfterTheConnectionReturns() async throws {
        let c = try await Syncing()
        defer { c.end() }
        let head = try await c.here
        try c.s.write("edit\n", "a.txt", at: c.path)
        await c.refresh()
        c.s.backend.failOpen = nil
        c.onOpen(Self.returning) {
            c.s.backend.failOpen = HostConnectionError.closed("dropped")
        }
        await c.state.commitOnHost(c.context(), message: "From host")
        #expect(c.state.failure?.contains("comes here with the next sync") == true, "\(c.state.failure ?? "")")
        #expect(try await c.here == head)
        #expect(try await c.there != head)
        // Even with Pause Syncing on.
        c.s.sync.setPaused(true, for: c.s.repo, on: c.s.host)
        c.s.hosts.session(c.s.host).disconnect()
        c.s.backend.failOpen = nil
        final class Window { @Published var git: GitWorkspace? = nil }
        let window = Window()
        window.git = GitWorkspace(root: c.s.repo, status: GitStatus(porcelain: Data()), canTrashUntracked: true, commits: [])
        let following = c.s.sync.followWorktrees(for: window.$git)
        defer { following.cancel() }
        try await c.s.connectSession()
        try await c.s.waitUntil { !c.taken.isEmpty }
        #expect(try await c.here == c.there)
        #expect(try await c.isClean())
        #expect(try await c.s.git("log", "-1", "--format=%s") == "From host")
        #expect(c.s.record.hostCommit == nil && c.s.record.pausesSaves == true)
    }

    @Test func aCommitMadeHereMeanwhileIsNeverOverwritten() async throws {
        let c = try await Syncing()
        defer { c.end() }
        try c.s.write("edit\n", "a.txt", at: c.path)
        await c.refresh()
        c.onOpen(Self.returning) {
            try c.s.write("local\n", "b.txt")
            try await c.s.git("commit", "--quiet", "-am", "Local")
        }
        await c.state.commitOnHost(c.context(), message: "From host")
        let local = try await c.here
        #expect(try await c.s.git("log", "-1", "--format=%s") == "Local")
        #expect(c.s.sync.hostCommit(root: c.s.repo, host: c.s.host.id)?.problem?.contains("another commit since") == true && c.state.failure == nil)

        // Nor is anything lost while it waits.
        try c.s.write("later\n", "b.txt", at: c.path)
        await c.bring()
        #expect(try await c.here == local)
        #expect(read(c.path + "/b.txt") == "later\n" && read(c.path + "/a.txt") == "edit\n")
        try c.s.write("b\n", "b.txt", at: c.path)

        await c.undo()
        #expect(c.state.failure == nil && c.restored == "From host")
        #expect(try await c.there == local)
        #expect(read(c.path + "/a.txt") == "edit\n" && read(c.path + "/b.txt") == "local\n")
        await c.commit("Again")
        #expect(c.state.failure == nil)
        #expect(try await c.s.git("log", "-2", "--format=%s") == "Again\nLocal")
        #expect(try await c.isSettled())
    }

    @Test func aCommitWaitsForItsBranchAndForFilesInTheWay() async throws {
        let c = try await Syncing(files: ["a.txt": "a\n", ".gitignore": "local.txt\n"])
        defer { c.end() }
        let head = try await c.here
        try c.s.write("", ".gitignore", at: c.path)
        try c.s.write("theirs\n", "local.txt", at: c.path)
        try c.s.write("mine\n", "local.txt")
        await c.refresh()
        c.onOpen(Self.returning) { try await c.s.git("switch", "--quiet", "--create", "feature") }
        await c.state.commitOnHost(c.context(), message: "From host")
        func problem() -> String? { c.s.sync.hostCommit(root: c.s.repo, host: c.s.host.id)?.problem }
        #expect(problem()?.contains("Switch back to main") == true, "\(problem() ?? "")")
        #expect(try await c.s.git("rev-parse", "feature") == head)
        #expect(c.s.sync.toolbarNotice(root: c.s.repo)?.contains("paused") == true)

        try await c.s.git("switch", "--quiet", "main")
        await c.bring()
        #expect(problem()?.contains("local.txt") == true, "\(problem() ?? "")")
        #expect(try await c.here == head)
        #expect(try await c.isClean())
        #expect(read(c.s.repo.path + "/local.txt") == "mine\n")

        try FileManager.default.moveItem(atPath: c.s.repo.path + "/local.txt", toPath: c.s.home + "/kept.txt")
        await c.bring()
        #expect(read(c.s.repo.path + "/local.txt") == "theirs\n" && c.state.failure == nil)
        #expect(try await c.isSettled())
        #expect(c.s.sync.toolbarNotice(root: c.s.repo) == nil)
    }

    @Test func aCommitIsSignedHereAndTheHostMovesToIt() async throws {
        let c = try await Syncing()
        defer { c.end() }
        let key = c.s.home + "/key"
        let made = await ProcessRunner.shared.run(ProcessRequest(executable: "/usr/bin/ssh-keygen", arguments: ["-q", "-t", "ed25519", "-N", "", "-f", key]))
        try #require(made.outcome.isSuccess)
        try Data("local@example.com \(try String(contentsOfFile: key + ".pub", encoding: .utf8))".utf8).write(to: URL(fileURLWithPath: c.s.home + "/signers"))
        for (name, value) in [("commit.gpgsign", "true"), ("gpg.format", "ssh"), ("gpg.ssh.allowedSignersFile", c.s.home + "/signers"), ("user.signingkey", key + "-missing")] {
            try await c.s.git("config", name, value)
        }
        let head = try await c.here
        try c.hook("commit-msg", "echo Checked >> \"$1\"")
        try c.s.write("edit\n", "a.txt", at: c.path)
        await c.commit("From host")
        let waiting = try #require(c.s.sync.hostCommit(root: c.s.repo, host: c.s.host.id))
        #expect(waiting.problem?.contains("couldn’t be signed") == true)
        #expect(try await c.here == head)
        #expect(try await c.isClean())

        try await c.s.git("config", "user.signingkey", key)
        await c.bring()
        let unsigned = try #require(waiting.made?.commit.value)
        try await c.s.git("verify-commit", "HEAD")
        #expect(try await c.here != unsigned)
        let format = "--format=%T %P %an %ae %at %B"
        #expect(try await c.s.git("log", "-1", format) == c.s.git("log", "-1", format, unsigned))
        #expect(try await c.s.git("log", "-1", "--format=%B") == "From host\nChecked")
        #expect(try await c.isSettled())
    }

    @Test func signingUsesTheEnvironmentOfCommitsMadeHere() async throws {
        let c = try await Syncing()
        defer { c.end() }
        // Found only through this PATH, as with a Homebrew GPG.
        try c.s.write("#!/bin/sh\ncat >/dev/null\necho '[GNUPG:] SIG_CREATED ' >&2\necho \"-----BEGIN PGP SIGNATURE-----\n$SIGNER\n-----END PGP SIGNATURE-----\"\n", "tools/pre-fake-gpg", at: c.s.home)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: c.s.home + "/tools/pre-fake-gpg")
        try await c.s.git("config", "commit.gpgsign", "true")
        try await c.s.git("config", "gpg.format", "openpgp")
        try await c.s.git("config", "gpg.program", "pre-fake-gpg")
        let head = try CommitID(try await c.here), root = c.s.repo
        await #expect(throws: (any Error).self) { _ = try await HostGit.system.syncedCommits.signed(head, root) }
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = c.s.home + "/tools:/usr/bin:/bin"
        environment["SIGNER"] = "from-the-shell"
        let signed = try await HostGit.system { [environment] in environment }.syncedCommits.signed(head, root)
        #expect(try await c.s.git("cat-file", "commit", signed.value).contains("from-the-shell"))
    }

    @Test func aCommitSomeoneAddsToThereIsntTaken() async throws {
        let c = try await Syncing()
        defer { c.end() }
        let head = try await c.here
        try c.s.write("edit\n", "a.txt", at: c.path)
        await c.refresh()
        c.onOpen(Self.returning) {
            try c.s.write("more\n", "b.txt", at: c.path)
            try await c.s.git("commit", "--quiet", "-am", "Theirs", at: c.path)
        }
        await c.state.commitOnHost(c.context(), message: "From host")
        #expect(try await c.here == head)
        #expect(try await c.isClean())
        #expect(try await c.s.git("log", "-1", "--format=%s", at: c.path) == "Theirs")
        #expect(c.s.record.isPaused == true && c.s.record.hostCommit == nil && c.s.record.changes?.head != nil)
    }

    // MARK: With uncommitted edits here

    private static let lines = "one\ntwo\nthree\nfour\nfive\n"

    @Test func editsOnlyHereStayUncommitted() async throws {
        let c = try await Syncing(files: ["a.txt": "a\n", "b.txt": "b\n", "gone.txt": "g\n"])
        defer { c.end() }
        try c.s.write("mine\n", "b.txt")
        try FileManager.default.removeItem(at: c.s.repo.appending(path: "gone.txt"))
        _ = try await c.s.run()
        try c.s.write("theirs\n", "a.txt", at: c.path)
        await c.refresh()
        #expect(c.state.listedPaths == ["a.txt"] && !c.state.includesYourEdits("a.txt"))
        await c.commit()
        #expect(c.state.failure == nil && c.s.asked.count { $0.hasPrefix("host") } == 0, "\(c.state.failure ?? "")")
        #expect(try await c.s.git("show", "--format=", "--name-only") == "a.txt")
        #expect(try await c.here == c.there)
        for folder in [c.s.repo.path, c.path] {
            #expect(try await c.s.git("status", "--porcelain", at: folder) == "M b.txt\n D gone.txt")
            #expect(read(folder + "/b.txt") == "mine\n" && read(folder + "/a.txt") == "theirs\n")
        }
        // Later edits still go there, and nothing counts as the host's.
        try c.s.write("mine again\n", "b.txt")
        _ = try await c.s.run()
        #expect(read(c.path + "/b.txt") == "mine again\n" && c.s.record.changes == nil)
        await c.refresh()
        #expect(c.state.listedPaths.isEmpty)
    }

    @Test func aHostEditOnASyncedOneIncludesIt() async throws {
        let c = try await Syncing(files: ["a.txt": Self.lines, "b.txt": "b\n"])
        defer { c.end() }
        try c.s.write("ONE\ntwo\nthree\nfour\nfive\n", "a.txt")
        try c.s.write("new\n", "new.txt")
        try await c.s.git("add", "-N", "new.txt")
        try c.s.write("mine\n", "b.txt")
        _ = try await c.s.run()
        try c.s.write("ONE\ntwo\nthree\nfour\nFIVE\n", "a.txt", at: c.path)
        await c.refresh()
        #expect(c.state.listedPaths == ["a.txt"] && c.state.includesYourEdits("a.txt"))
        await c.commit()
        #expect(c.state.failure == nil, "\(c.state.failure ?? "")")
        #expect(try await c.s.git("show", "HEAD:a.txt") == "ONE\ntwo\nthree\nfour\nFIVE")
        #expect(read(c.s.repo.path + "/a.txt") == "ONE\ntwo\nthree\nfour\nFIVE\n")
        #expect(try await c.s.git("diff", "--name-only", "HEAD") == "b.txt\nnew.txt")
    }

    @Test func anEditMadeHereSinceTheSyncIsMerged() async throws {
        let c = try await Syncing(files: ["a.txt": Self.lines, "run.sh": "x\n"])
        defer { c.end() }
        try c.s.write("one\ntwo\nthree\nfour\nFIVE\n", "a.txt", at: c.path)
        try c.s.write("y\n", "run.sh", at: c.path)
        // Already there when committing, on both sides of the last sync.
        try c.s.write("ONE\ntwo\nthree\nfour\nfive\n", "a.txt")
        await c.refresh()
        c.onOpen(Self.returning + 1) {
            // And once more after the commit, here to another file it has.
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: c.s.repo.path + "/run.sh")
        }
        await c.state.commitOnHost(c.context(), message: "From host")
        #expect(c.state.failure == nil, "\(c.state.failure ?? "")")
        #expect(c.s.asked.count { $0.hasPrefix("host") } == 0)
        #expect(try await c.s.git("show", "HEAD:a.txt") == "one\ntwo\nthree\nfour\nFIVE")
        #expect(read(c.s.repo.path + "/a.txt") == "ONE\ntwo\nthree\nfour\nFIVE\n")
        #expect(read(c.s.repo.path + "/run.sh") == "y\n" && FileManager.default.isExecutableFile(atPath: c.s.repo.path + "/run.sh"))
        #expect(try await c.s.git("status", "--porcelain") == "M a.txt\n M run.sh")
        _ = try await c.s.run()
        #expect(read(c.path + "/a.txt") == "ONE\ntwo\nthree\nfour\nFIVE\n" && c.s.record.changes == nil)
        #expect(try await c.here == c.there)
    }

    @Test func aConflictStopsTheCommitBeforeItsMade() async throws {
        let c = try await Syncing(files: ["a.txt": Self.lines, "image.bin": "0"])
        defer { c.end() }
        let head = try await c.here
        try c.s.write("theirs\n", "a.txt", at: c.path)
        await c.refresh()
        try c.s.write("mine\n", "a.txt")
        await c.state.commitOnHost(c.context(), message: "From host")
        #expect(c.state.failure?.contains("a.txt changed here and on Scratch") == true, "\(c.state.failure ?? "")")
        #expect(try await c.there == head)
        #expect(try await c.here == head)
        #expect(read(c.s.repo.path + "/a.txt") == "mine\n" && read(c.path + "/a.txt") == "theirs\n")
        #expect(c.s.record.hostCommit == nil)
        // Nor can binary files be merged.
        try c.s.write(Self.lines, "a.txt")
        try Data([0, 1]).write(to: URL(fileURLWithPath: c.path + "/image.bin"))
        try Data([0, 2]).write(to: c.s.repo.appending(path: "image.bin"))
        await c.commit()
        #expect(c.state.failure?.contains("image.bin") == true, "\(c.state.failure ?? "")")
        #expect(try await c.there == head)
    }

    @Test func aConflictAfterTheCommitLeavesEverythingHere() async throws {
        let c = try await Syncing(files: ["a.txt": Self.lines, "b.txt": "b\n"])
        defer { c.end() }
        let head = try await c.here
        try c.s.write("theirs\n", "a.txt", at: c.path)
        try c.s.write("host\n", "b.txt", at: c.path)
        await c.refresh()
        c.onOpen(Self.returning) { try c.s.write("mine\n", "a.txt") }
        await c.state.commitOnHost(c.context(), message: "From host")
        let waiting = try #require(c.s.sync.hostCommit(root: c.s.repo, host: c.s.host.id))
        #expect(waiting.problem?.contains("a.txt changed here") == true, "\(waiting.problem ?? "")")
        #expect(try await c.here == head)
        #expect(try await c.s.git("status", "--porcelain") == "M a.txt")
        #expect(read(c.s.repo.path + "/a.txt") == "mine\n" && read(c.s.repo.path + "/b.txt") == "b\n")
        // While it waits, only what isn't in it counts as changed there.
        await c.refresh()
        #expect(c.state.listedPaths.isEmpty)

        try c.s.write("theirs\n", "a.txt")
        await c.bring()
        #expect(c.state.failure == nil)
        #expect(try await c.isSettled())
    }

    @Test func filesGoBackWhenTheBranchCantMove() async throws {
        let c = try await Syncing(files: ["a.txt": Self.lines, ".gitignore": "local.txt\n"])
        defer { c.end() }
        let head = try await c.here
        try c.s.write("", ".gitignore", at: c.path)
        try c.s.write("theirs\n", "local.txt", at: c.path)
        try c.s.write("one\ntwo\nthree\nfour\nFIVE\n", "a.txt", at: c.path)
        try c.s.write("ONE\ntwo\nthree\nfour\nfive\n", "a.txt")
        try c.s.write("mine\n", "local.txt")
        await c.commit()
        #expect(c.s.sync.hostCommit(root: c.s.repo, host: c.s.host.id)?.problem?.contains("local.txt") == true)
        #expect(try await c.here == head)
        #expect(try await c.s.git("status", "--porcelain") == "M a.txt")
        #expect(read(c.s.repo.path + "/a.txt") == "ONE\ntwo\nthree\nfour\nfive\n" && read(c.s.repo.path + "/local.txt") == "mine\n")
        try FileManager.default.removeItem(at: c.s.repo.appending(path: "local.txt"))
        await c.bring()
        #expect(read(c.s.repo.path + "/a.txt") == "ONE\ntwo\nthree\nfour\nFIVE\n" && read(c.s.repo.path + "/local.txt") == "theirs\n")
    }

    @Test func stagedChangesHereStopOnlyTheHostCommit() async throws {
        let c = try await Syncing()
        defer { c.end() }
        let head = try await c.here
        try c.s.write("staged\n", "b.txt")
        try await c.s.git("add", "b.txt")
        try c.s.write("theirs\n", "a.txt", at: c.path)
        await c.commit()
        #expect(c.state.failure?.contains("staged changes") == true, "\(c.state.failure ?? "")")
        #expect(try await c.there == head)
        #expect(try await c.s.git("diff", "--cached", "--name-only") == "b.txt")
        try await c.s.git("commit", "--quiet", "-m", "Local")
        await c.commit()
        #expect(c.state.failure == nil, "\(c.state.failure ?? "")")
        #expect(try await c.s.git("log", "-2", "--format=%s") == "From host\nLocal")
        #expect(try await c.isSettled())
    }

    @Test func aSyncedNewFileRenamedThereIsRenamedHere() async throws {
        let c = try await Syncing(files: ["a.txt": Self.lines, "b.txt": "b\n"])
        defer { c.end() }
        try c.s.write("new\n", "old.txt")
        try await c.s.git("add", "-N", "old.txt")
        try c.s.write("mine\n", "b.txt")
        _ = try await c.s.run()
        try FileManager.default.moveItem(atPath: c.path + "/old.txt", toPath: c.path + "/new.txt")
        // An edit made here goes too when the host put the last commit's version back.
        try c.s.write("b\n", "b.txt", at: c.path)
        await c.commit()
        #expect(c.state.failure == nil, "\(c.state.failure ?? "")")
        #expect(try await c.s.git("show", "--format=", "--name-only") == "new.txt")
        #expect(read(c.s.repo.path + "/old.txt") == nil && read(c.s.repo.path + "/new.txt") == "new\n" && read(c.s.repo.path + "/b.txt") == "b\n")
        #expect(try await c.isSettled())
        await c.refresh()
        #expect(c.state.listedPaths.isEmpty)
    }

    @Test func aFileRemovedThereAndEditedAgainHereStays() async throws {
        let c = try await Syncing()
        defer { c.end() }
        let head = try await c.here
        try c.s.write("new\n", "old.txt")
        try await c.s.git("add", "-N", "old.txt")
        _ = try await c.s.run()
        try FileManager.default.moveItem(atPath: c.path + "/old.txt", toPath: c.path + "/new.txt")
        await c.refresh()
        c.onOpen(Self.returning) { try c.s.write("newer\n", "old.txt") }
        await c.state.commitOnHost(c.context(), message: "From host")
        #expect(c.s.sync.hostCommit(root: c.s.repo, host: c.s.host.id)?.problem?.contains("old.txt changed here") == true)
        #expect(try await c.here == head)
        #expect(read(c.s.repo.path + "/old.txt") == "newer\n" && read(c.s.repo.path + "/new.txt") == nil)
    }

    @Test func aFileAHookLeavesOutKeepsItsSyncedEdit() async throws {
        let c = try await Syncing()
        defer { c.end() }
        try c.hook("pre-commit", "git reset -q -- b.txt")
        try c.s.write("mine\n", "b.txt")
        _ = try await c.s.run()
        try c.s.write("theirs\n", "a.txt", at: c.path)
        try c.s.write("mine\ntheirs\n", "b.txt", at: c.path)
        await c.commit()
        #expect(c.state.failure == nil, "\(c.state.failure ?? "")")
        #expect(try await c.s.git("show", "--format=", "--name-only") == "a.txt")
        #expect(read(c.s.repo.path + "/b.txt") == "mine\n" && read(c.path + "/b.txt") == "mine\ntheirs\n")
        await c.refresh()
        #expect(c.state.listedPaths == ["b.txt"])
    }

    @Test func filesPastTheListAreCheckedToo() async throws {
        let c = try await Syncing(files: ["a.txt": "a\n", "z.txt": "z\n"])
        defer { c.end() }
        let head = try await c.here
        for index in 0..<HostChangeList.listed { try c.s.write("\(index)\n", "many/\(index).txt", at: c.path) }
        try c.s.write("theirs\n", "z.txt", at: c.path)
        await c.refresh()
        #expect(c.state.listedPaths.count == HostChangeList.listed && !c.state.listedPaths.contains("z.txt"))
        c.drafts = ["z.txt": Data("typing\n".utf8)]
        await c.state.commitOnHost(c.context(), message: "From host")
        #expect(c.state.failure?.contains("z.txt has unsaved edits") == true, "\(c.state.failure ?? "")")
        #expect(try await c.there == head)
        c.drafts = [:]
        try c.s.write("mine\n", "z.txt")
        await c.commit()
        #expect(c.state.failure?.contains("z.txt changed here and on Scratch") == true, "\(c.state.failure ?? "")")
        #expect(try await c.there == head)
        try c.s.write("z\n", "z.txt")
        await c.commit()
        #expect(c.state.failure == nil, "\(c.state.failure ?? "")")
        #expect(try await c.isSettled())
    }

    @Test func aHookThatAddsAnEditMadeHereStopsTheReturn() async throws {
        let c = try await Syncing()
        defer { c.end() }
        let head = try await c.here
        try c.hook("pre-commit", "git add -A")
        try c.s.write("mine\n", "b.txt")
        _ = try await c.s.run()
        try c.s.write("theirs\n", "a.txt", at: c.path)
        await c.commit("Too much")
        #expect(c.s.sync.hostCommit(root: c.s.repo, host: c.s.host.id)?.made?.additions?.files == ["b.txt"])
        #expect(try await c.here == head)
        #expect(try await c.s.git("status", "--porcelain") == "M b.txt")
        await c.undo()
        #expect(c.state.failure == nil && c.state.listedPaths == ["a.txt"])
        #expect(read(c.path + "/b.txt") == "mine\n" && read(c.path + "/a.txt") == "theirs\n")
    }

    // MARK: Commits made there without Pre

    @Test func commitsMadeInATerminalThereComeHereWhenAsked() async throws {
        let c = try await Syncing(files: ["a.txt": Self.lines, "b.txt": "b\n", "gone.txt": "g\n"])
        defer { c.end() }
        // Signing here would fail, and these commits stay as they were made.
        for (name, value) in [("commit.gpgsign", "true"), ("gpg.format", "ssh"), ("user.signingkey", c.s.home + "/missing")] { try await c.s.git("config", name, value) }
        try c.s.write("mine\n", "b.txt")
        try c.s.write("ONE\ntwo\nthree\nfour\nfive\n", "a.txt")
        _ = try await c.s.run()
        let head = try await c.here
        try c.s.write("ONE\ntwo\nthree\nfour\nFIVE\n", "a.txt", at: c.path)
        try await c.s.git("commit", "--quiet", "-m", "One", "a.txt", at: c.path)
        try c.s.write("new\n", "new.txt", at: c.path)
        try await c.s.git("rm", "--quiet", "gone.txt", at: c.path)
        try await c.s.git("add", "new.txt", at: c.path)
        try await c.s.git("commit", "--quiet", "-m", "Two", "new.txt", "gone.txt", at: c.path)
        // Not committed there, so it stays the host's own change.
        try c.s.write("newer\n", "new.txt", at: c.path)
        // Edited here again since the sync.
        try c.s.write("ONE\nTWO\nthree\nfour\nfive\n", "a.txt")
        for _ in 0..<2 { await #expect(throws: HostSync.Paused.self) { _ = try await c.s.run(.background) } }
        #expect(c.s.record.changes?.commits?.count == 2)
        await c.refresh()
        #expect(c.state.includesYourEdits("a.txt") && !c.state.includesYourEdits("new.txt"))
        #expect(try await c.here == head)

        let there = try await c.there
        await c.bringCommits()
        #expect(c.s.sync.bringProblem == nil && c.state.failure == nil, "\(c.s.sync.bringProblem ?? "")")
        #expect(try await c.here == there)
        #expect(try await c.there == there)
        #expect(try await c.s.git("symbolic-ref", "--short", "HEAD") == "main")
        #expect(try await c.s.git("status", "--porcelain") == "M a.txt\n M b.txt")
        #expect(try await c.s.git("for-each-ref", "refs/pre/worktrees/").isEmpty)
        #expect(c.s.record.isPaused == nil && c.s.record.pending == nil && c.s.record.changes?.commits == nil)
        // The sync went on without replacing anything there.
        for folder in [c.s.repo.path, c.path] {
            #expect(read(folder + "/a.txt") == "ONE\nTWO\nthree\nfour\nFIVE\n" && read(folder + "/b.txt") == "mine\n" && read(folder + "/gone.txt") == nil)
        }
        #expect(read(c.path + "/new.txt") == "newer\n" && read(c.s.repo.path + "/new.txt") == "new\n")
        await c.refresh()
        #expect(c.state.listedPaths == ["new.txt"])
    }

    @Test func editsAPartialCommitThereLeavesOutStayHere() async throws {
        let c = try await Syncing(files: ["a.txt": Self.lines, "b.txt": Self.lines])
        defer { c.end() }
        let edited = "ONE\ntwo\nthree\nfour\nFIVE\n"
        // Staged here, then edited further.
        try c.s.write("ONE\ntwo\nthree\nfour\nfive\n", "a.txt")
        try await c.s.git("add", "a.txt")
        try c.s.write(edited, "a.txt")
        try c.s.write("ONE\ntwo\nthree\nfour\nfive\n", "b.txt")
        _ = try await c.s.run()
        // The host commits what's staged, and of b.txt only its own edit.
        try c.s.write("one\ntwo\nthree\nfour\nFIVE\n", "b.txt", at: c.path)
        try await c.s.git("add", "b.txt", at: c.path)
        try c.s.write(edited, "b.txt", at: c.path)
        try await c.s.git("commit", "--quiet", "-m", "Part", at: c.path)
        try await c.s.git("reset", "--quiet")
        await #expect(throws: HostSync.Paused.self) { _ = try await c.s.run(.background) }
        await c.bringCommits()
        #expect(c.s.sync.bringProblem == nil, "\(c.s.sync.bringProblem ?? "")")
        #expect(try await c.here == c.there)
        #expect(try await c.s.git("show", "HEAD:a.txt") == "ONE\ntwo\nthree\nfour\nfive")
        #expect(try await c.s.git("status", "--porcelain") == "M a.txt\n M b.txt")
        for folder in [c.s.repo.path, c.path] { #expect(read(folder + "/a.txt") == edited && read(folder + "/b.txt") == edited) }
        #expect(c.s.record.isPaused == nil && c.s.record.changes == nil)
    }

    @Test func aPauseAfterTheCommitsCameIsntAFailure() async throws {
        let c = try await Syncing()
        defer { c.end() }
        try c.s.write("theirs\n", "a.txt", at: c.path)
        try await c.s.git("commit", "--quiet", "-am", "Theirs", at: c.path)
        // Staged there, and in no file.
        try c.s.write("staged\n", "b.txt", at: c.path)
        try await c.s.git("add", "b.txt", at: c.path)
        try c.s.write("b\n", "b.txt", at: c.path)
        await #expect(throws: HostSync.Paused.self) { _ = try await c.s.run(.background) }
        #expect(c.s.record.changes?.commits?.count == 1)
        // Another host is shown under Remote, and stays shown.
        let other = ExecutionHostProfile(name: "Other", address: .manual(user: "u", host: "o", port: 22, identityFile: "/k"))
        c.s.hosts.add(other)
        await c.state.refresh(c.s.sync, root: c.s.repo, host: other) { [:] }
        await c.bringCommits()
        #expect(c.state.target?.host.id == other.id)
        #expect(c.s.sync.bringProblem == nil && c.state.failure == nil, "\(c.s.sync.bringProblem ?? "")")
        #expect(try await c.here == c.there)
        #expect(c.s.record.isPaused == true && c.s.record.changes?.problem?.contains("b.txt") == true && c.s.record.changes?.commits == nil)
        #expect(try await c.s.git("show", ":b.txt", at: c.path) == "staged")
    }

    @Test func commitsThatConflictOrDontFollowStayThere() async throws {
        let c = try await Syncing()
        defer { c.end() }
        let head = try await c.here
        try c.s.write("theirs\n", "a.txt", at: c.path)
        try await c.s.git("commit", "--quiet", "-am", "Theirs", at: c.path)
        let there = try await c.there
        try c.s.write("mine\n", "a.txt")
        await #expect(throws: HostSync.Paused.self) { _ = try await c.s.run(.background) }
        await c.bringCommits()
        #expect(c.s.sync.bringProblem?.contains("a.txt changed here") == true, "\(c.s.sync.bringProblem ?? "")")
        #expect(try await c.here == head)
        #expect(try await c.s.git("status", "--porcelain") == "M a.txt")
        #expect(read(c.s.repo.path + "/a.txt") == "mine\n" && read(c.path + "/a.txt") == "theirs\n")
        #expect(try await c.s.git("for-each-ref", "refs/pre/worktrees/").isEmpty)
        #expect(c.s.record.changes?.commits?.count == 1)

        // Staged changes here wait too.
        try await c.s.git("add", "a.txt")
        await c.bringCommits()
        #expect(c.s.sync.bringProblem?.contains("Unstage them first") == true, "\(c.s.sync.bringProblem ?? "")")

        // A commit here makes the histories diverge.
        try await c.s.git("commit", "--quiet", "-m", "Mine")
        let mine = try await c.here
        await c.bringCommits()
        #expect(c.s.sync.bringProblem?.contains("directly follow") == true, "\(c.s.sync.bringProblem ?? "")")
        #expect(try await c.here == mine)
        #expect(try await c.there == there)
        #expect(try await c.isClean())
        #expect(c.s.record.isPaused == true && c.s.record.changes?.commits == nil && c.s.record.changes?.head != nil)
    }

    @Test func aBranchSwitchOrMergeThereIsntOffered() async throws {
        let c = try await Syncing()
        defer { c.end() }
        let first = try await c.here
        try c.s.write("theirs\n", "a.txt", at: c.path)
        try await c.s.git("commit", "--quiet", "-am", "Theirs", at: c.path)
        let theirs = try await c.there
        try await c.s.git("switch", "--quiet", "--create", "fix", at: c.path)
        await #expect(throws: HostSync.Paused.self) { _ = try await c.s.run(.background) }
        #expect(c.s.record.changes?.head?.contains("fix") == true && c.s.record.changes?.commits == nil)

        try await c.s.git("switch", "--quiet", "--detach", first, at: c.path)
        try c.s.write("other\n", "b.txt", at: c.path)
        try await c.s.git("commit", "--quiet", "-am", "Other", at: c.path)
        try await c.s.git("merge", "--quiet", "--no-commit", "--no-ff", theirs, at: c.path)
        await #expect(throws: HostSync.Paused.self) { _ = try await c.s.run(.background) }
        #expect(c.s.record.changes?.problem?.contains("merge") == true && c.s.record.changes?.commits == nil)

        // Once it's finished, both parents come.
        try await c.s.git("commit", "--quiet", "-m", "Merged", at: c.path)
        await #expect(throws: HostSync.Paused.self) { _ = try await c.s.run(.background) }
        await c.bringCommits()
        #expect(c.s.sync.bringProblem == nil, "\(c.s.sync.bringProblem ?? "")")
        #expect(read(c.s.repo.path + "/a.txt") == "theirs\n" && read(c.s.repo.path + "/b.txt") == "other\n")
        #expect(try await c.isSettled())
    }

    @Test func eachFileIsDecidedFromTheLastSyncedVersion() {
        func version(_ name: String, _ mode: String = "100644") -> String { mode + " " + name }
        let contents = ["base": "a\nb\nc\n", "mine": "A\nb\nc\n", "theirs": "a\nb\nC\n", "other": "x\nb\nc\n"].mapValues { Data($0.utf8) }
        func outcome(_ base: String?, _ here: String?, _ there: String?) -> SyncedFile.Outcome? {
            SyncedFile(path: "a", base: base, here: here, there: there).outcome(contents)
        }
        let base = version("base"), mine = version("mine"), theirs = version("theirs")
        #expect(outcome(base, base, theirs) == .committed)
        #expect(outcome(base, theirs, theirs) == .asIs)
        #expect(outcome(base, mine, base) == .asIs)
        #expect(outcome(base, base, nil) == .committed)
        #expect(outcome(base, nil, nil) == .asIs)
        #expect(outcome(base, mine, theirs) == .merged(Data("A\nb\nC\n".utf8), mode: "100644"))
        #expect(outcome(base, version("mine", "100755"), theirs) == .merged(Data("A\nb\nC\n".utf8), mode: "100755"))
        #expect(outcome(base, version("base", "100755"), theirs) == .merged(contents["theirs"]!, mode: "100755"))
        #expect(outcome(base, mine, version("other")) == nil)
        #expect(outcome(nil, mine, theirs) == nil)
        #expect(outcome(base, nil, theirs) == nil)
        #expect(outcome(base, mine, nil) == nil)
        #expect(outcome(base, mine, version("unread")) == nil)
        #expect(outcome(base, mine, version("theirs", "120000")) == nil)
    }
}
