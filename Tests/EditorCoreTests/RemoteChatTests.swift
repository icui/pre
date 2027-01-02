import Darwin
@testable import EditorCore
@testable import PreAgents
import Foundation
import PreExecution
import PreHostClient
@testable import PreHostUI
@testable import PreServer
import Testing

/// Chats on a host end to end: a real owner in a scratch home running `fake-claude-server.sh`, and
/// the client's session over a transport that can drop.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct RemoteChatTests {
    /// What the client has of one turn, as the chat's transcript would.
    @MainActor private final class Turn {
        let chat: RemoteChat, control: ChatTurnControl
        var text = "", session: String?, notices: [String] = [], events: [AgentEvent] = []
        var approvals: [AgentApprovalRequest] = [], questions: [AgentUserInputRequest] = [], isOver = false, cursor = 0

        init(_ chat: RemoteChat, permission: AgentPermissionLevel) {
            self.chat = chat
            control = ChatTurnControl(permission: permission, skills: [], account: chat.account)
            chat.attach(to: control)
            chat.onNotice = { [weak self] in self?.notices.append($0) }
            Task { [weak self] in
                for await event in chat.events {
                    guard let self else { return }
                    cursor = chat.takeCursor()
                    events.append(event)
                    switch event {
                    case .assistantTextDelta(_, let more): text += more
                    case .sessionStarted(let id, _, _): session = id
                    case .approvalRequested(let request): approvals.append(request)
                    case .approvalResolved(let id): approvals.removeAll { $0.id == id }
                    case .userInputRequested(let request): questions.append(request)
                    case .userInputResolved(let id): questions.removeAll { $0.id == id }
                    default: break
                    }
                }
                self?.isOver = true
            }
            chat.run.attach()
        }
    }

    @MainActor private final class Setup {
        let home: String, repo: URL, owner: ServerOwner, line: SocketTransport, connection: HostConnection, folder: TestWorktree
        let workspace = Identity<Workspace>()
        let host = ExecutionHostProfile(name: "Scratch", address: .manual(user: "u", host: "h", port: 22, identityFile: "/k"))
        var account: AgentAccountBinding { .host(host.id, profile: "Work", configFolder: "~/.claude-work") }
        var launches: String { (try? String(contentsOfFile: home + "/launches", encoding: .utf8)) ?? "" }
        var messages: Int {
            ((try? String(contentsOfFile: home + "/stdin", encoding: .utf8)) ?? "").components(separatedBy: #""type":"user""#).count - 1
        }

        init() async throws {
            home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path + "/rc-" + UUID().uuidString.prefix(8)
            repo = URL(fileURLWithPath: home + "/src")
            try await TestRepository.make(at: repo, ["notes.txt": "one\ntwo\nthree\n"])
            let runtime = try RuntimeDirectory.prepare(home: home)
            line = SocketTransport(path: runtime.socketPath)
            owner = try #require(try ServerOwner.start(runtime: runtime, home: home, release: line.artifact.release))
            connection = try await line.open(workspace)
            folder = try await connection.worktree(for: repo, in: workspace, host: host.id)
            let scripts = try #require(Bundle.module.resourceURL).appending(path: "Fixtures/AgentSpike").path
            _ = try await connection.saveAgentProfiles([HostAgentProfile(
                name: "Work", claudeConfigDir: "~/.claude-work",
                environment: ["PATH": scripts + ":/usr/bin:/bin", "FAKE_CLAUDE_LAUNCH_LOG": home + "/launches",
                              "FAKE_CLAUDE_STDIN_LOG": home + "/stdin", "FAKE_CODEX_STDIN_LOG": home + "/codex-stdin"])], replacing: [])
        }

        /// The worktree again, after committing `files` here.
        func update(_ files: [String: String]) async throws -> TestWorktree {
            try await TestRepository.commit(files, in: repo)
            return try await connection.worktree(for: repo, in: workspace, host: host.id)
        }

        func end() {
            connection.close()
            owner.shutdown()
            try? FileManager.default.removeItem(atPath: home)
        }

        func start(_ text: String, _ permission: AgentPermissionLevel = .ask, resume: String? = nil,
                   account: AgentAccountBinding? = nil) async throws -> HostTaskRecord {
            let request = ChatTurnRequest(history: [], message: ChatDraft(text: text, permission: permission), resumeSessionID: resume)
            return try await RemoteChat.start(HostChatTurn(provider: .claude, executable: "fake-claude-server.sh", request: request),
                                              in: folder.worktree, path: folder.path, account: account ?? self.account, host: host, over: connection)
        }

        func follow(_ record: HostTaskRecord, after cursor: Int = 0, session: String? = nil,
                    approvals: [AgentApprovalRequest] = [], permission: AgentPermissionLevel = .ask) -> Turn {
            let task = RemoteTask(record, initial: nil, after: cursor) { [line, workspace] in try await line.open(workspace) }
            return Turn(RemoteChat(task, account: account, session: session, approvals: approvals), permission: permission)
        }
    }

    private func until(_ what: String, _ done: () -> Bool) async throws {
        for _ in 0..<500 {
            if done() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("timed out: \(what)")
        throw CancellationError()
    }

    @Test func aReplyGoesOnWithoutTheClientAndRecoversOneApproval() async throws {
        let s = try await Setup()
        defer { s.end() }
        let record = try await s.start("ask me")
        let first = s.follow(record)
        try await until("asked") { !first.approvals.isEmpty }
        let asked = first.approvals[0]
        #expect(asked.account == s.account && asked.sessionID == first.session)

        // Pre quits while the approval waits; what it saved is the transcript up to `cursor`.
        s.line.dropAll()
        let again = s.follow(record, after: first.cursor, session: first.session, approvals: first.approvals)
        try await until("reconnected") { again.chat.run.connection != nil }
        try await Task.sleep(for: .milliseconds(200))
        #expect(again.events.isEmpty, "nothing is shown twice: \(again.events)")

        // Answers for another session or account are refused; the valid one goes through once.
        let direct = try await s.line.open(s.workspace)
        for (session, account) in [("other", s.account), (first.session, AgentAccountBinding.host(s.host.id))] {
            let stale = try JSONEncoder().encode(HostChatInput.approval(id: asked.id, decision: .approveOnce, session: session, account: account))
            await #expect(throws: HostConnectionError.failure(.staleAnswer)) { _ = try await direct.call(.chatInput(run: record.run.id, input: stale)) }
        }
        // A client that saved nothing gets everything, and sees the approval settled elsewhere.
        let fresh = s.follow(record)
        try await until("asked too") { fresh.approvals == [asked] }
        #expect(again.control.answer(asked.id, .approveOnce))
        try await until("over") { again.isOver }
        #expect(again.text == "Answered allow." && s.messages == 1)
        direct.close()

        try await until("replayed") { fresh.isOver }
        #expect(fresh.approvals.isEmpty && fresh.text == "Answered allow.")
    }

    /// A question about Pre sent into a running reply takes its Help passage to the host's agent.
    @Test func aSteeredMessageTakesItsHelpToTheHost() async throws {
        let s = try await Setup()
        defer { s.end() }
        let account = AgentAccountBinding.host(s.host.id, profile: "Work")
        let request = ChatTurnRequest(history: [], message: ChatDraft(text: "wait for more"))
        let turn = s.follow(try await RemoteChat.start(HostChatTurn(provider: .codex, executable: "fake-codex-server.sh", request: request),
                                                       in: s.folder.worktree, path: s.folder.path, account: account, host: s.host, over: s.connection))
        try await until("replying") { !turn.text.isEmpty }
        let help = HelpPassage(topicID: "04-tasks", topicTitle: "Tasks", heading: "Define a task", text: "Open tasks.json.")
        let outcome = await turn.chat.steer(ChatDraft(text: "How do I define a task?"), help: help, folder: s.repo, workspace: s.repo)
        #expect(outcome == .taken)
        try await until("over") { turn.isOver }
        let steered = try String(contentsOfFile: s.home + "/codex-stdin", encoding: .utf8)
            .split(separator: "\n").filter { $0.contains("\"turn/steer\"") }
        #expect(steered.count == 1 && steered[0].contains("How do I define a task?") && steered[0].contains("Open tasks.json."))
    }

    /// The person answered, but Pre quit before the host got it: the saved chat no longer has the
    /// question, and the host still waits.
    @Test func aQuestionWhoseAnswerNeverArrivedIsAskedAgain() async throws {
        let s = try await Setup()
        defer { s.end() }
        let record = try await s.start("question")
        let first = s.follow(record)
        try await until("asked") { !first.questions.isEmpty }
        let asked = first.questions[0]
        s.line.dropAll()

        let again = s.follow(record, after: first.cursor, session: first.session)
        try await until("asked again") { again.questions == [asked] }
        #expect(again.events == [.userInputRequested(asked)])
        #expect(again.control.answerUserInput(asked.id, .submitted([asked.questions[0].id: ["JSON files"]])))
        try await until("over") { again.isOver }
        #expect(again.questions.isEmpty && s.messages == 1)

        // Once it's settled, a client that hasn't heard sees no question.
        let late = s.follow(record)
        try await until("replayed") { late.isOver }
        #expect(late.questions.isEmpty)
    }

    @Test func listsTheSkillsInstalledOnTheHost() async throws {
        let s = try await Setup()
        defer { s.end() }
        func write(_ name: String, in folder: String) throws {
            let url = URL(fileURLWithPath: folder + "/skills/" + name)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try Data("---\nname: \(name)\ndescription: About \(name)\n---\n\nBody.\n".utf8).write(to: url.appending(path: "SKILL.md"))
        }
        try write("work", in: s.home + "/.claude-work")
        try write("default", in: s.home + "/.claude")
        try write("project", in: s.folder.path + "/.claude")

        // The profile's own folder and the branch’s worktree, not the default account's.
        let claude = try #require(try await s.connection.agentSkills(for: .claude, executable: "fake-claude-server.sh", profile: "Work", inBranch: "main"))
        #expect(claude.map(\.name) == ["work", "project"] && claude[0].description == "About work")
        #expect(s.launches.isEmpty, "Claude isn't started to list them")
        let skill = claude[0].agentSkill(for: .claude)
        #expect(skill.provider == .claude && skill.body.isEmpty && skill.fileURL == nil)

        let codex = try #require(try await s.connection.agentSkills(for: .codex, executable: "fake-codex-server.sh", profile: "Work"))
        #expect(codex.map(\.name) == ["fake-codex-skill"])
        #expect(try await s.connection.agentSkills(for: .antigravity, profile: "Work") == [])
        await #expect(throws: HostConnectionError.self) {
            _ = try await s.connection.agentSkills(for: .codex, executable: "/usr/bin/codex", profile: "Work")
        }
    }

    @Test func rechecksPinnedHostSkillsAndResendsRestoredInstructions() async throws {
        let s = try await Setup()
        defer { s.end() }
        let folder = URL(fileURLWithPath: s.folder.path + "/.claude/skills/work")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "SKILL.md")
        let body = Data("---\nname: work\ndescription: About work\n---\n\nBody.\n".utf8)
        try body.write(to: file)
        let store = HostSkillStore()
        let key = HostSkillStore.Key(folder: s.repo, hostID: s.host.id, profile: "Work", provider: .claude, branch: "main")
        let draft = ChatDraft(text: "Continue", skills: ["work"])
        var chat = ChatSession(id: "chat", title: "Test", provider: .claude, pinnedSkills: draft.skills)
        func resolve() async -> [AgentSkill] {
            await store.resolve(draft.skills, in: SkillCatalog(), key: key, executable: "fake-claude-server.sh", over: s.connection)
        }
        let first = await resolve()
        #expect(first.map(\.name) == draft.skills)
        try FileManager.default.removeItem(at: file)
        chat.send(draft)
        let removed = await resolve()
        #expect(removed.isEmpty)
        chat.recordHostSkills(removed, on: s.host.name)
        #expect(chat.messages.first?.skills == [] && chat.pinnedSkills == draft.skills)
        #expect(chat.messages.last?.role == .notice && chat.messages.last?.text.contains("work") == true)
        try body.write(to: file)
        let restored = await resolve()
        let request = ChatTurnRequest(history: chat.messages, message: draft, pinnedSkills: restored, resumeSessionID: "running")
        #expect(AgentPromptBuilder.prompt(for: request).contains("Use the `work` skill"))
    }

    @Test func followsUpInOneSessionAndStops() async throws {
        let s = try await Setup()
        defer { s.end() }
        let hello = s.follow(try await s.start("hello"))
        try await until("replied") { hello.isOver }
        let session = try #require(hello.session)
        #expect(hello.text.hasPrefix("Reply 1 from") && hello.text.contains(": ") && hello.text.contains("hello"))

        let waiting = s.follow(try await s.start("wait", resume: session))
        try await until("waiting") { waiting.text.contains("Waiting") }
        #expect(await waiting.chat.run.stop() == nil)
        try await until("stopped") { waiting.isOver }
        #expect(waiting.session == session && !waiting.text.contains("Late"))

        let after = s.follow(try await s.start("still there", resume: session))
        try await until("replied again") { after.isOver }
        // One process did all of it.
        #expect(after.text.hasPrefix("Reply 3 from") && s.launches.components(separatedBy: "launch ").count == 2)
    }

    /// Each branch's worktree is held by itself.
    @Test func aWorktreeHoldsOnlyItself() async throws {
        let s = try await Setup()
        defer { s.end() }
        func make(_ name: String) async throws -> TestWorktree {
            try await TestRepository.git("switch", "--quiet", "-c", name, "main", in: s.repo)
            return try await s.connection.worktree(for: s.repo, in: s.workspace, host: s.host.id)
        }
        let one = try await make("one"), two = try await make("two")
        func edit(_ made: TestWorktree, _ text: String) async throws -> Turn {
            let request = ChatTurnRequest(history: [], message: ChatDraft(text: text, permission: .acceptEdits), resumeSessionID: nil)
            return s.follow(try await RemoteChat.start(HostChatTurn(provider: .claude, executable: "fake-claude-server.sh", request: request),
                                                       in: made.worktree, path: made.path, account: s.account, host: s.host, over: s.connection), permission: .acceptEdits)
        }

        let first = try await edit(one, "wait"), second = try await edit(two, "edit files")
        try await until("both ran") { first.text.contains("Waiting") && second.isOver }
        await #expect(throws: HostConnectionError.failure(.folderHeld)) { try await s.connection.cleanBranchWorktree("one") }
        try await s.connection.cleanBranchWorktree("two")
        // A revert follows the same holds, and reaches only the worktree it names.
        await #expect(throws: HostConnectionError.failure(.folderHeld)) {
            try await s.connection.revertFile("notes.txt", inBranch: "one", from: Data("one\ntwo\nthree\n".utf8), to: Data())
        }
        try await s.connection.revertFile("made/here.txt", inBranch: "two", from: nil, to: Data("back\n".utf8))
        #expect(try String(contentsOfFile: two.path + "/made/here.txt", encoding: .utf8) == "back\n")
        #expect(!FileManager.default.fileExists(atPath: s.folder.path + "/made"))
        #expect(try String(contentsOfFile: two.path + "/notes.txt", encoding: .utf8) != "one\ntwo\nthree\n")
        #expect(try String(contentsOfFile: one.path + "/notes.txt", encoding: .utf8) == "one\ntwo\nthree\n")
        #expect(await first.chat.run.stop() == nil)
        try await until("stopped") { first.isOver }
        try await s.connection.cleanBranchWorktree("one")
    }

    @Test func anEditingTurnHoldsUpdatesAndAskingOnesDoNot() async throws {
        let s = try await Setup()
        defer { s.end() }
        let reading = s.follow(try await s.start("wait", .plan))
        try await until("reading") { reading.text.contains("Waiting") }
        #expect(try await s.update(["notes.txt": "one\ntwo\nthree\nfour\n"]).ensured.relation == .equal)

        let editing = s.follow(try await s.start("wait", .acceptEdits), permission: .acceptEdits)
        try await until("editing") { editing.text.contains("Waiting") }
        let held = try await s.update(["new.txt": "new\n"]).ensured
        #expect(held.relation == .localAhead && held.hold == .running)
        #expect(!FileManager.default.fileExists(atPath: s.folder.path + "/new.txt"))
        _ = await editing.chat.run.stop()
        try await until("stopped") { editing.isOver }
        #expect(try await s.connection.worktree(for: s.repo, in: s.workspace).ensured.relation == .equal)

        // What the agent changed is kept, and holds the next update.
        let edits = s.follow(try await s.start("edit files", .acceptEdits), permission: .acceptEdits)
        try await until("edited") { edits.isOver }
        let kept = try await s.update(["later.txt": "later\n"]).ensured
        #expect(kept.hold == .uncommittedEdits && kept.status.changedFiles == 3)
        _ = await reading.chat.run.stop()
    }

    @Test func eachTurnReportsOnlyItsOwnChanges() async throws {
        let s = try await Setup()
        defer { s.end() }
        func changes(_ record: HostTaskRecord) async throws -> WorktreeChanges {
            let id = record.run.worktree.id.value.uuidString.lowercased()
            guard case .worktreeChanges(let result) = try await s.connection.call(.chatChanges(worktree: id, run: record.run.id)) else {
                throw HostConnectionError.unexpected("chatChanges")
            }
            return result
        }
        let first = try await s.start("edit files", .acceptEdits), firstTurn = s.follow(first, permission: .acceptEdits)
        try await until("edited") { firstTurn.isOver }
        // Asked right away: the reply waits until the result is saved.
        #expect(try await Set(changes(first).files.keys) == ["notes.txt", "docs/summary.md", "config.txt"])

        // The same edits again only append to one file.
        let second = try await s.start("edit files", .acceptEdits, resume: firstTurn.session), secondTurn = s.follow(second, permission: .acceptEdits)
        try await until("edited again") { secondTurn.isOver }
        let file = try #require(try await changes(second).files["config.txt"])
        #expect(try await changes(second).files.count == 1)
        #expect(file.before == Data("retries=3\n".utf8) && file.after == Data("retries=3\nretries=3\n".utf8))

        let review = RunReview(host: try await changes(first), afterMessageID: nil, reported: ["notes.txt"], elsewhere: ["notes.txt", "config.txt"])
        #expect(review.changes.map(\.path) == ["docs/summary.md", "notes.txt"])
        #expect(review.changes[1].isReported && review.changes[1].hasDiff && !review.changes[1].hunks.isEmpty)
    }

    @Test func aTurnsChangesRevertOnTheHost() async throws {
        let s = try await Setup()
        defer { s.end() }
        let record = try await s.start("edit files", .acceptEdits), turn = s.follow(record, permission: .acceptEdits)
        try await until("edited") { turn.isOver }
        let source = HostWorktreeSource(host: s.host, backend: ScratchBackend(s.line)) { s.workspace }
        let changes = RunReview(host: try await source.chatChanges(record.run), afterMessageID: nil, reported: [], elsewhere: []).changes
        #expect(changes.map(\.path) == ["config.txt", "docs/summary.md", "notes.txt"])
        let copy = URL(fileURLWithPath: s.folder.path)
        func text(_ path: String) -> String? { try? String(contentsOf: copy.appending(path: path), encoding: .utf8) }

        // A file that changes after the plan is left alone; the others go back, created ones by going away.
        let stale = try await source.revertPlans(for: changes, inBranch: "main")
        #expect(stale.allSatisfy { $0.status == .clean })
        try Data((text("config.txt")! + "mine\n").utf8).write(to: copy.appending(path: "config.txt"))
        let first = try await source.revert(stale, choices: [:], inBranch: "main")
        #expect(first.reverted == ["docs/summary.md", "notes.txt"] && first.failures.count == 1)
        #expect(text("notes.txt") == "one\ntwo\nthree\n" && text("docs/summary.md") == nil && text("config.txt")?.hasSuffix("mine\n") == true)

        // Nothing is written through a link, or while an agent edits there.
        let outside = URL(fileURLWithPath: s.home + "/outside.txt")
        try Data("outside\n".utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(at: copy.appending(path: "link.txt"), withDestinationURL: outside)
        await #expect(throws: HostConnectionError.self) { try await s.connection.revertFile("link.txt", inBranch: "main", from: Data("outside\n".utf8), to: nil) }
        await #expect(throws: HostConnectionError.self) { try await s.connection.revertFile("../src/notes.txt", inBranch: "main", from: nil, to: Data()) }
        let editing = s.follow(try await s.start("wait", .acceptEdits), permission: .acceptEdits)
        try await until("editing") { editing.text.contains("Waiting") }
        await #expect(throws: HostConnectionError.failure(.folderHeld)) {
            try await s.connection.revertFile("notes.txt", inBranch: "main", from: Data("one\ntwo\nthree\n".utf8), to: Data())
        }
        _ = await editing.chat.run.stop()
        #expect(text("notes.txt") == "one\ntwo\nthree\n" && (try? String(contentsOf: outside, encoding: .utf8)) == "outside\n")
    }

    /// Git keeps these with LF, so what the run's changes hold isn't what was on disk.
    @Test func aFileGitConvertsToCRLFIsNotReverted() async throws {
        let s = try await Setup()
        defer { s.end() }
        let copy = URL(fileURLWithPath: s.folder.path)
        try Data("*.bat text eol=crlf\n".utf8).write(to: copy.appending(path: ".gitattributes"))
        // One the run deleted, one it rewrote with LF, and one Git leaves alone.
        try Data("new\n".utf8).write(to: copy.appending(path: "rewritten.bat"))
        let changes = [
            RunFileChange(path: "deleted.bat", kind: .deleted, before: .text("old\n"), after: nil, isReported: true),
            RunFileChange(path: "rewritten.bat", kind: .modified, before: .text("old\n"), after: .text("new\n"), isReported: true),
            RunFileChange(path: "deleted.txt", kind: .deleted, before: .text("old\n"), after: nil, isReported: true)
        ]
        let source = HostWorktreeSource(host: s.host, backend: ScratchBackend(s.line)) { s.workspace }
        let plans = try await source.revertPlans(for: changes, inBranch: "main")
        let refused = RunRevertPlan.Status.unavailable("Git converts its line endings on the host.")
        #expect(plans.map(\.status) == [refused, refused, .clean])
        #expect(try await source.revert(plans, choices: [:], inBranch: "main").reverted == ["deleted.txt"])
        #expect(!FileManager.default.fileExists(atPath: copy.appending(path: "deleted.bat").path))
        #expect(try String(contentsOf: copy.appending(path: "rewritten.bat"), encoding: .utf8) == "new\n")
    }

    @Test func aTurnInAConflictedFolderReportsOnlyItsOwnChanges() async throws {
        let s = try await Setup()
        defer { s.end() }
        let copy = URL(fileURLWithPath: s.folder.path)
        // An earlier edit, and a file left unmerged.
        try Data("earlier\n".utf8).write(to: copy.appending(path: "earlier.txt"))
        let blob = try await GitSnapshot.git(["hash-object", "-w", "notes.txt"], in: copy).trimmingCharacters(in: .whitespacesAndNewlines)
        let stages = "0 \(String(repeating: "0", count: 40))\tnotes.txt\n" + (1...3).map { "100644 \(blob) \($0)\tnotes.txt\n" }.joined()
        _ = try await GitSnapshot.git(["update-index", "--index-info"], in: copy, stdin: Data(stages.utf8))
        #expect(try await !GitSnapshot.git(["ls-files", "--unmerged"], in: copy).isEmpty)

        let record = try await s.start("edit files", .acceptEdits), turn = s.follow(record, permission: .acceptEdits)
        try await until("edited") { turn.isOver }
        let id = record.run.worktree.id.value.uuidString.lowercased()
        guard case .worktreeChanges(let result) = try await s.connection.call(.chatChanges(worktree: id, run: record.run.id)) else {
            throw HostConnectionError.unexpected("chatChanges")
        }
        #expect(Set(result.files.keys) == ["notes.txt", "docs/summary.md", "config.txt"])
    }

    @Test func aCLIInstalledInANewPathFolderStartsInTheSameWorktree() async throws {
        let s = try await Setup()
        defer { s.end() }
        let account = AgentAccountBinding.host(s.host.id, profile: nil), name = "fake-claude-server.sh"
        func reply() async throws -> [AgentEvent] {
            let record = try await s.start("hello", account: account)
            let task = RemoteTask(record, initial: nil, after: 0) { try await s.line.open(s.workspace) }
            let turn = Turn(RemoteChat(task, account: account, session: nil, approvals: []), permission: .ask)
            try await until("ended") { turn.isOver }
            return turn.events
        }
        func isMissing(_ event: AgentEvent) -> Bool {
            if case .failed(.missingExecutable, _) = event { true } else { false }
        }
        #expect(try await reply().contains(where: isMissing))

        // Installed, with its folder added to PATH: the connection from the failed start must see it.
        let scripts = try #require(Bundle.module.resourceURL).appending(path: "Fixtures/AgentSpike").path
        let bin = s.home + "/newbin", decoy = bin + "/git"
        try FileManager.default.createDirectory(atPath: bin, withIntermediateDirectories: true)
        for (path, script) in [(bin + "/" + name, "#!/bin/sh\nexec '\(scripts)/\(name)' \"$@\"\n"), (decoy, "#!/bin/sh\necho decoy\n")] {
            try Data(script.utf8).write(to: URL(fileURLWithPath: path))
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        }
        for file in [".zprofile", ".profile", ".bash_profile"] {
            try Data("export PATH=\"\(bin):$PATH\"\n".utf8).write(to: URL(fileURLWithPath: s.home + "/" + file))
        }
        let report = try await s.connection.tools([name, "git"], rereadingShell: true)
        #expect(report.tools[0].executablePath == bin + "/" + name)
        // Git is the one project work runs, not the first on PATH.
        #expect(report.tools[1].executablePath == GitProcess.executable)
        let events = try await reply()
        #expect(!events.contains { if case .failed = $0 { true } else { false } })
        #expect(events.contains { if case .turnCompleted = $0 { true } else { false } })
    }

    @Test func aMissingOrChangedHostProfileIsRefused() async throws {
        let s = try await Setup()
        defer { s.end() }
        for account in [AgentAccountBinding.host(s.host.id, profile: "Gone"), .host(s.host.id, profile: "Work", configFolder: "~/.claude-old")] {
            await #expect(throws: HostConnectionError.self) { _ = try await s.start("hello", account: account) }
        }
        #expect(s.launches.isEmpty)
    }

    @Test func agentModelsRPCReadsCodexCacheAndProbesClaudeWithoutLaunchingTwice() async throws {
        let s = try await Setup()
        defer { s.end() }
        let scripts = try #require(Bundle.module.resourceURL).appending(path: "Fixtures/AgentSpike").path
        _ = try await s.connection.saveAgentProfiles([HostAgentProfile(
            name: "Work",
            claudeConfigDir: "~/.claude-work",
            codexHome: "~/.codex-work",
            environment: ["PATH": scripts + ":/usr/bin:/bin", "FAKE_CLAUDE_LAUNCH_LOG": s.home + "/launches",
                          "FAKE_CLAUDE_STDIN_LOG": s.home + "/stdin"]
        )], replacing: try await s.connection.agentProfiles())

        // Missing Codex models_cache.json returns an explicit empty array.
        let emptyCodex = try await s.connection.agentModels(for: .codex, profile: "Work")
        #expect(emptyCodex == [])

        // Present Codex models_cache.json returns built-in default + parsed catalog models.
        let codexDir = URL(fileURLWithPath: s.home + "/.codex-work", isDirectory: true)
        try FileManager.default.createDirectory(at: codexDir, withIntermediateDirectories: true)
        let cacheJSON = """
        {"models":[{"slug":"gpt-6.2-sol","display_name":"GPT-6.2-Sol","description":"Fast reasoning","visibility":"list","supported_reasoning_levels":[{"effort":"low"},{"effort":"high"}]}]}
        """
        try Data(cacheJSON.utf8).write(to: codexDir.appending(path: "models_cache.json"))
        let codexModels = try #require(try await s.connection.agentModels(for: .codex, profile: "Work"))
        #expect(codexModels.map(\.value) == [AgentModelOption.defaultValue, "gpt-6.2-sol"])
        #expect(codexModels[1].effortLevels == ["low", "high"])

        // Claude zero-turn probe runs `initialize`, parses reported models, and caches by binary mtime.
        let claudeModels = try #require(try await s.connection.agentModels(for: .claude, executable: "fake-claude-server.sh", profile: "Work"))
        #expect(!claudeModels.isEmpty)
        let launchesAfterFirst = s.launches.split(separator: "\n").filter { $0.hasPrefix("launch ") }.count
        #expect(launchesAfterFirst == 1)

        let claudeModelsAgain = try #require(try await s.connection.agentModels(for: .claude, executable: "fake-claude-server.sh", profile: "Work"))
        #expect(claudeModelsAgain == claudeModels)
        let launchesAfterSecond = s.launches.split(separator: "\n").filter { $0.hasPrefix("launch ") }.count
        #expect(launchesAfterSecond == 1)

        // Changing a profile's config folder while keeping its name invalidates the server cache.
        _ = try await s.connection.saveAgentProfiles([HostAgentProfile(
            name: "Work",
            claudeConfigDir: "~/.claude-other",
            codexHome: "~/.codex-work",
            environment: ["PATH": scripts + ":/usr/bin:/bin", "FAKE_CLAUDE_LAUNCH_LOG": s.home + "/launches",
                          "FAKE_CLAUDE_STDIN_LOG": s.home + "/stdin"]
        )], replacing: try await s.connection.agentProfiles())
        _ = try #require(try await s.connection.agentModels(for: .claude, executable: "fake-claude-server.sh", profile: "Work"))
        let launchesAfterFolderChange = s.launches.split(separator: "\n").filter { $0.hasPrefix("launch ") }.count
        #expect(launchesAfterFolderChange == 2)

        // Executable paths with `/` and unknown profiles are refused.
        await #expect(throws: HostConnectionError.self) {
            _ = try await s.connection.agentModels(for: .claude, executable: "/usr/bin/claude", profile: "Work")
        }
        await #expect(throws: HostConnectionError.self) {
            _ = try await s.connection.agentModels(for: .codex, profile: "Missing")
        }
    }

    @Test func agentUsageRPCFetchesAntigravityClaudeAndCodex() async throws {
        let s = try await Setup()
        defer { s.end() }
        let scripts = try #require(Bundle.module.resourceURL).appending(path: "Fixtures/AgentSpike").path
        let agyLog = s.home + "/agy-launches"
        _ = try await s.connection.saveAgentProfiles([HostAgentProfile(
            name: "Work",
            claudeConfigDir: "~/.claude-work",
            codexHome: "~/.codex-work",
            antigravityDir: "~/.gemini-work",
            environment: ["PATH": scripts + ":/usr/bin:/bin", "FAKE_AGY_LAUNCH_LOG": agyLog]
        )], replacing: try await s.connection.agentProfiles())

        // Another device moved Work while this client still has the old folder.
        let stale = AgentAccountBinding.host(s.host.id, profile: "Work", configFolder: "~/.gemini-old")
        var refreshed: [HostAgentProfile] = []
        let result = try await s.connection.agentUsage(for: .antigravity, executable: "fake-agy-server.sh", account: stale) {
            refreshed = $0
        }
        #expect(result.account == .host(s.host.id, profile: "Work", configFolder: "~/.gemini-work"))
        #expect(refreshed.first?.antigravityDir == "~/.gemini-work")
        let agyUsage = try #require(result.snapshot)
        #expect(agyUsage.provider == .antigravity)
        #expect(agyUsage.groups.count == 2)
        #expect(agyUsage.groups[0].name == "Gemini Models")
        #expect(agyUsage.groups[0].fiveHour != nil)
        #expect(agyUsage.groups[0].weekly != nil)
        let homeName = URL(fileURLWithPath: s.home).lastPathComponent
        let logged = (try? String(contentsOfFile: agyLog, encoding: .utf8)) ?? ""
        #expect(logged.contains("--gemini-dir ") && logged.contains("/\(homeName)/.gemini-work -p /usage --output-format json"))

        let claudeUsage = try #require(try await s.connection.agentUsage(
            for: .claude, executable: "fake-claude-server.sh", account: s.account
        ).snapshot)
        #expect(claudeUsage.provider == .claude)
        #expect(claudeUsage.fiveHour != nil || claudeUsage.weekly != nil)

        let codexUsage = try #require(try await s.connection.agentUsage(
            for: .codex, executable: "fake-codex-server.sh", account: .host(s.host.id, profile: "Work", configFolder: "~/.codex-work")
        ).snapshot)
        #expect(codexUsage.provider == .codex)
        #expect(codexUsage.fiveHour?.usedPercent == 35)
        #expect(codexUsage.weekly?.usedPercent == 58)

        await #expect(throws: HostConnectionError.self) {
            _ = try await s.connection.agentUsage(for: .antigravity, executable: "/usr/bin/agy", account: stale)
        }
        await #expect(throws: HostConnectionError.self) {
            _ = try await s.connection.agentUsage(for: .antigravity, account: .host(s.host.id, profile: "Missing"))
        }
    }
}
