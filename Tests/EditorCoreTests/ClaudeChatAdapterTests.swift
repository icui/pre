import Foundation
import Testing
@testable import EditorCore
@testable import PreAgents

/// Replays recorded Claude Code streams through the real adapter and process runner, using
/// `fake-claude.sh` in place of the CLI (tests never start a real agent CLI).
@Suite("Claude chat adapter")
struct ClaudeChatAdapterTests {
    private static let fixtures = URL(filePath: #filePath).deletingLastPathComponent()
        .appending(path: "Fixtures/AgentSpike", directoryHint: .isDirectory)
    private static let fakeClaude = fixtures.appending(path: "fake-claude.sh").path

    private func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "claude-adapter-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func adapter(fixture: String, folder: URL, log: URL? = nil, executable: String = fakeClaude,
                         references: [URL] = [], interactive: Bool = false, stdinLog: URL? = nil) -> ClaudeChatAdapter {
        var environment = ProcessInfo.processInfo.environment
        environment["FAKE_CLAUDE_FIXTURE"] = Self.fixtures.appending(path: fixture).path
        environment["FAKE_CLAUDE_DELAY"] = "0"
        if let log { environment["FAKE_CLAUDE_ARGS_LOG"] = log.path }
        if let stdinLog { environment["FAKE_CLAUDE_STDIN_LOG"] = stdinLog.path }
        let resolved = environment
        return ClaudeChatAdapter(executable: executable, workingDirectory: folder, additionalDirectories: references,
                                 interactiveApprovals: interactive, environment: { resolved })
    }

    /// Sends one message the way the window does and returns the chat afterwards.
    private func send(_ text: String, in session: inout ChatSession, with adapter: ClaudeChatAdapter) async {
        let history = session.messages
        let draft = ChatDraft(text: text, permission: session.permission, skills: session.pinnedSkills)
        session.send(draft)
        let request = ChatTurnRequest(history: history, message: draft, permission: session.permission,
                                      resumeSessionID: session.agentSessionID)
        for await event in adapter.stream(request) { session.apply(event) }
    }

    private func loggedRuns(_ log: URL) throws -> [[String]] {
        let lines = try String(contentsOf: log, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false)
        var runs: [[String]] = [[]]
        for line in lines {
            if line == "--end--" { runs.append([]) } else if !line.isEmpty { runs[runs.count - 1].append(String(line)) }
        }
        return runs.filter { !$0.isEmpty }
    }

    @Test func recordedEditStreamBecomesATranscriptAndFollowUpResumes() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = folder.appending(path: "args.log")
        let reference = try scratch()
        defer { try? FileManager.default.removeItem(at: reference) }
        // The recorded paths are under /workspace/repo, outside this run's folder, so they stay absolute.
        let runner = adapter(fixture: "claude-edit-and-resume.jsonl", folder: folder, log: log, references: [reference])
        var session = ChatSession(id: "chat:1", title: "New Chat", provider: .claude, permission: .ask)

        await send("Add spike to hello.txt", in: &session, with: runner)
        #expect(session.agentSessionID == "28b77b21-ea4a-48ae-9561-b3406a74bb4e")
        #expect(session.messages.map(\.role) == [.user, .assistant, .notice, .notice, .assistant])
        #expect(session.messages[1].text == "I will add spike to hello.txt.")
        #expect(session.messages[3].text == "Edited /workspace/repo/hello.txt")
        #expect(session.messages[4].text == "Added spike as the third line of hello.txt.")
        #expect(session.run.badge == .review)
        #expect(!session.isRunning)

        await send("Now add another line", in: &session, with: runner)
        let runs = try loggedRuns(log)
        #expect(runs.count == 2)
        #expect(Array(runs[0].prefix(4)) == ["-p", "--output-format", "stream-json", "--verbose"])
        #expect(runs[0].contains("--permission-prompts") && runs[0][runs[0].firstIndex(of: "--permission-prompts")! + 1] == "none")
        #expect(runs[0].contains(reference.path))
        #expect(!runs[0].contains("--resume"))
        #expect(runs[0].last == "Add spike to hello.txt")
        let resume = try #require(runs[1].firstIndex(of: "--resume"))
        #expect(runs[1][resume + 1] == "28b77b21-ea4a-48ae-9561-b3406a74bb4e")
        // A resumed turn sends only the new message; the CLI keeps the conversation.
        #expect(runs[1].last == "Now add another line")
    }

    /// Replays a host-prompt fixture and answers each `can_use_tool`.
    private func approvalRun(_ decision: AgentApprovalDecision, fixture: String = "claude-permission-request.jsonl",
                             expectRequest: Bool = true) async throws -> (ChatSession, [String], [String]) {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let args = folder.appending(path: "args.log")
        let input = folder.appending(path: "stdin.log")
        let claude = adapter(fixture: fixture, folder: folder, log: args,
                             interactive: true, stdinLog: input)
        var session = ChatSession(id: "chat:1", title: "New Chat", provider: .claude, permission: .ask)
        let draft = ChatDraft(text: "Print a greeting")
        session.send(draft)
        let control = ChatTurnControl()
        var sawNeedsYou = false
        for await event in claude.stream(ChatTurnRequest(history: [], message: draft), control: control) {
            session.apply(event)
            if case let .approvalRequested(request) = event {
                sawNeedsYou = session.run.badge == .needsYou
                if expectRequest {
                    #expect(request.id == "perm_req_01" && request.kind == .command && request.summary == "echo hello-perm")
                }
                #expect(control.answer(request.id, decision))
            }
        }
        #expect(sawNeedsYou)
        #expect(!control.answer("perm_req_01", decision)) // the turn is over
        let stdin = try String(contentsOf: input, encoding: .utf8).split(separator: "\n").map(String.init)
        let arguments = try String(contentsOf: args, encoding: .utf8).split(separator: "\n").map(String.init)
        return (session, stdin, arguments)
    }

    @Test func hostPromptsAreAnsweredOverStdin() async throws {
        let (session, stdin, arguments) = try await approvalRun(.deny)
        #expect(arguments.contains("--input-format") && arguments.contains("host"))
        #expect(arguments.firstIndex(of: "--permission-prompt-tool").map { arguments[$0 + 1] } == "stdio")
        #expect(!arguments.contains("--"))
        #expect(stdin.count == 3)
        #expect(stdin[0].contains("\"subtype\":\"initialize\""))
        #expect(stdin[1].contains("\"type\":\"user\"") && stdin[1].contains("Print a greeting"))
        #expect(stdin[2].contains("\"request_id\":\"perm_req_01\"") && stdin[2].contains("\"behavior\":\"deny\""))
        #expect(session.run.pendingApprovals.isEmpty)
        #expect(!session.isRunning)
        #expect(session.messages.suffix(2).map(\.text) == ["The Bash command was not permitted.", "Denied Bash: echo hello-perm"])
    }

    /// Live 2.1.329 (`--permission-prompt-tool stdio`): Claude asked to edit hello.txt and Allow went through.
    @Test func liveApprovalOfAnEditReplays() async throws {
        let (session, stdin, _) = try await approvalRun(.approveOnce, fixture: "claude-live-approval-edit.jsonl", expectRequest: false)
        let recorded = try String(contentsOf: Self.fixtures.appending(path: "claude-live-approval-edit.stdin"), encoding: .utf8)
            .split(separator: "\n").map(String.init)
        #expect(stdin.count == recorded.count)
        #expect(stdin.last?.contains("\"behavior\":\"allow\"") == true && recorded.last?.contains("\"behavior\":\"allow\"") == true)
        #expect(session.agentSessionID == "1c1cd6fc-2f80-47ae-86b1-a38e14a19d00")
        #expect(session.run.touchedFiles == ["/workspace/repo/hello.txt"])
        #expect(session.messages.last?.text.contains("added `live`") == true)
        #expect(session.run.badge == .review)
    }

    @Test func allowForSessionSendsUpdatedPermissionsWhenSuggested() async throws {
        let (_, stdin, _) = try await approvalRun(.approveForSession, fixture: "claude-live-approval-edit.jsonl", expectRequest: false)
        let reply = try #require(stdin.last)
        #expect(reply.contains("\"behavior\":\"allow\""))
        #expect(reply.contains("\"updatedPermissions\"") && reply.contains("\"acceptEdits\""))
    }

    @Test func mixedPermissionDestinationsDisableSessionGrant() {
        let safe = ["type": "setMode", "mode": "acceptEdits", "destination": "session"]
        for unsafe in [["type": "setMode", "mode": "acceptEdits", "destination": "userSettings"],
                       ["type": "unknown", "destination": "session"]] {
            #expect(ClaudeControlCodec.sessionPermissions(in: ["permission_suggestions": [safe, unsafe]]) == nil)
        }
    }

    @Test func initializeResponseReportsTheInstalledModels() throws {
        let text = try String(contentsOf: Self.fixtures.appending(path: "claude-live-approval-edit.jsonl"), encoding: .utf8)
        var parser = ClaudeStreamEventParser()
        var models: [AgentModelOption] = []
        for line in text.split(separator: "\n") {
            for case let .modelsReported(reported) in parser.parseStdoutLine(String(line)) where models.isEmpty {
                models = reported
            }
        }
        #expect(models.first?.value == "default")
        let fable = try #require(models.first { $0.value == "fable" })
        #expect(fable.displayName == "Fable 5.2")
        #expect(fable.effortLevels == ["low", "medium", "high", "xhigh", "max"])
        #expect(models.first { $0.value == "claude-haiku-4-5-20251001" }?.effortLevels == [])
    }

    @Test func modelAndEffortFollowChatThenSetting() {
        let claude = ClaudeChatAdapter(workingDirectory: URL(filePath: "/tmp"), model: "sonnet", effort: "low")
        func args(_ request: ChatTurnRequest) -> [String] { claude.options(for: request).arguments(prompt: "x") }
        func value(_ flag: String, _ args: [String]) -> String? { args.firstIndex(of: flag).map { args[$0 + 1] } }
        let draft = ChatDraft(text: "x")
        let settingOnly = args(ChatTurnRequest(history: [], message: draft))
        #expect(value("--model", settingOnly) == "sonnet" && value("--effort", settingOnly) == "low")
        let fromChat = args(ChatTurnRequest(history: [], message: draft, model: "opus", effort: "max"))
        #expect(value("--model", fromChat) == "opus" && value("--effort", fromChat) == "max")
        // "default" in the chat means the CLI's own choice: no flag, even over a setting default.
        let cliDefault = args(ChatTurnRequest(history: [], message: draft, model: "default", effort: "default"))
        #expect(value("--model", cliDefault) == nil && value("--effort", cliDefault) == nil)
    }

    @Test func chatModelPermissionAndSkillsSurviveArchiveRoundTrip() throws {
        var session = ChatSession(id: "chat:2", title: "New Chat", provider: .claude, permission: .acceptEdits, pinnedSkills: ["plan"])
        session.model = "fable"
        session.effort = "high"
        session.send(ChatDraft(text: "Hi", permission: .acceptEdits, skills: ["plan"]))
        let loaded = try #require(ChatArchive.decode(try ChatArchive.encode(session)))
        #expect(loaded.model == "fable" && loaded.effort == "high")
        #expect(loaded.permission == .acceptEdits && loaded.pinnedSkills == ["plan"])
    }

    @Test func allowSendsAllowBehavior() async throws {
        let (_, stdin, _) = try await approvalRun(.approveOnce)
        #expect(stdin.last?.contains("\"behavior\":\"allow\"") == true)
    }

    /// Live 2.1.329 run with `--permission-prompts host` but no `--permission-prompt-tool`: the
    /// initialize + message input was accepted, and both prompts were denied without asking.
    @Test func liveRunWithoutPromptToolReportsDenials() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        var session = ChatSession(id: "chat:1", title: "New Chat", provider: .claude, permission: .ask)
        await send("Run echo hi", in: &session,
                   with: adapter(fixture: "claude-live-host-without-prompt-tool.jsonl", folder: folder))
        #expect(session.agentSessionID == "db5155e8-9c39-403f-8a8c-4359d80659df")
        #expect(session.run.permissionDenials.map(\.toolName) == ["Bash", "Edit"])
        #expect(session.messages.contains { $0.role == .assistant && $0.text.contains("couldn't add `live`") })
        #expect(session.run.lastFailure == nil && !session.isRunning)
    }

    @Test func editsToolsAndApprovalsInsideTheMainFolderAreRelative() {
        let prefixes: Set<String> = ["/w/repo/", "/private/w/repo/"]
        let edit = AgentEvent.fileEdited([AgentFileEdit(path: "/private/w/repo/a.txt", kind: .update)]).relativized(to: prefixes)
        #expect(edit == .fileEdited([AgentFileEdit(path: "a.txt", kind: .update)]))
        let updated = AgentEvent.toolUpdated(AgentToolActivity(id: "t1", name: "Edit", summary: "/w/repo/b.txt", status: .running))
            .relativized(to: prefixes)
        #expect(updated == .toolUpdated(AgentToolActivity(id: "t1", name: "Edit", summary: "b.txt", status: .running)))
        let approval = AgentEvent.approvalRequested(AgentApprovalRequest(
            id: "a1", kind: .fileEdit, toolName: "Edit", summary: "/w/repo/c.txt", detail: "/private/w/repo/c.txt"
        )).relativized(to: prefixes)
        #expect(approval == .approvalRequested(AgentApprovalRequest(
            id: "a1", kind: .fileEdit, toolName: "Edit", summary: "c.txt", detail: "c.txt"
        )))
    }

    @Test func signedOutRunFailsWithMissingLogin() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        var session = ChatSession(id: "chat:1", title: "New Chat", provider: .claude, permission: .ask)
        await send("Hello", in: &session, with: adapter(fixture: "claude-missing-login.jsonl", folder: folder))
        #expect(session.run.lastFailure?.kind == .missingLogin)
        #expect(session.run.badge == .failed)
        #expect(session.messages.filter { $0.role == .notice }.count == 1)
    }

    @Test func missingExecutableSaysHowToFixIt() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        var session = ChatSession(id: "chat:1", title: "New Chat", provider: .claude, permission: .ask)
        await send("Hello", in: &session, with: adapter(fixture: "claude-missing-login.jsonl", folder: folder,
                                                        executable: "pre-no-such-claude"))
        #expect(session.run.lastFailure?.kind == .missingExecutable)
        #expect(session.messages.last?.text == ClaudeChatAdapter.missingExecutableMessage("pre-no-such-claude"))
    }

    @Test func stoppingTheConsumerEndsTheRunAsStopped() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        var slow = adapter(fixture: "claude-edit-and-resume.jsonl", folder: folder)
        let base = await slow.environment()
        slow.environment = { base.merging(["FAKE_CLAUDE_DELAY": "1"]) { $1 } }
        let stream = slow.stream(ChatTurnRequest(history: [], message: ChatDraft(text: "Hi")))
        let consumer = Task { () -> [AgentEvent] in
            var events: [AgentEvent] = []
            for await event in stream { events.append(event) }
            return events
        }
        try await Task.sleep(for: .milliseconds(300))
        consumer.cancel()
        let events = await consumer.value
        #expect(!events.contains { if case .turnCompleted = $0 { true } else { false } })
    }

    @Test func promptCarriesInstructionsHistoryAndContextOnlyWithoutResume() {
        let reviewer = AgentSkill(name: "reviewer", body: "Point out bugs first.")
        let history = [ChatMessage(role: .user, text: "Earlier question", skills: ["reviewer"]), ChatMessage(role: .notice, text: "Read: x")]
        let draft = ChatDraft(text: "Review this", attachments: [.selection("let a = 1", path: "A.swift", firstLine: 3, lastLine: 3)],
                              skills: ["reviewer"])
        let fresh = AgentPromptBuilder.prompt(for: ChatTurnRequest(history: history, message: draft, pinnedSkills: [reviewer]))
        #expect(fresh.hasPrefix("Instructions for this chat:\nPoint out bugs first."))
        #expect(fresh.contains("User: Earlier question"))
        #expect(!fresh.contains("Read: x"))
        #expect(fresh.contains("```\nlet a = 1\n```"))
        let resumed = AgentPromptBuilder.prompt(for: ChatTurnRequest(history: history, message: draft, pinnedSkills: [reviewer],
                                                                     resumeSessionID: "abc"))
        #expect(resumed.hasPrefix("Review this"))
        #expect(!resumed.contains("Earlier question"))
    }

    @Test func fileAttachmentsNameTheirPathAndPointToItWhenTextIsMissing() {
        let long = String(repeating: "x", count: ChatAttachment.textLimit + 10)
        let draft = ChatDraft(text: "Look", attachments: [
            .file("let a = 1", path: "Sources/A.swift"),
            .file("", path: "docs/spec.pdf"),
            .file(long, path: "Sources/Big.swift"),
        ])
        let prompt = AgentPromptBuilder.prompt(for: ChatTurnRequest(history: [], message: draft))
        #expect(prompt.contains("[file: Sources/A.swift]\n```\nlet a = 1\n```"))
        #expect(prompt.contains("[file: docs/spec.pdf]\nNot included as text; open `docs/spec.pdf` to read it."))
        #expect(prompt.contains("… (truncated)\n```\nOpen `Sources/Big.swift` to read the rest."))
        #expect(!prompt.contains("Open `Sources/A.swift`"))
    }

    @Test func permissionLevelsMapToClaudeFlags() {
        let claude = ClaudeChatAdapter(workingDirectory: URL(filePath: "/tmp"))
        func args(_ permission: AgentPermissionLevel) -> [String] {
            claude.options(for: ChatTurnRequest(history: [], message: ChatDraft(text: "x"), permission: permission)).arguments(prompt: "x")
        }
        func value(_ flag: String, _ args: [String]) -> String? { args.firstIndex(of: flag).map { args[$0 + 1] } }
        #expect(value("--permission-mode", args(.plan)) == "plan")
        #expect(value("--disallowedTools", args(.plan)) == "Edit,Write,NotebookEdit,ExitPlanMode")
        #expect(value("--permission-mode", args(.ask)) == "manual")
        #expect(value("--disallowedTools", args(.ask)) == nil)
        #expect(value("--permission-mode", args(.acceptEdits)) == "acceptEdits")
        #expect(value("--disallowedTools", args(.acceptEdits)) == nil)
        #expect(value("--permission-mode", args(.auto)) == "auto")
        #expect(value("--disallowedTools", args(.auto)) == nil)
    }

    @Test func resumedPromptRestatesInstructionsAfterASkillChange() {
        let history = [ChatMessage(role: .user, text: "Fix it"), ChatMessage(role: .assistant, text: "Done")]
        let draft = ChatDraft(text: "Now plan the rest")
        let same = AgentPromptBuilder.prompt(for: ChatTurnRequest(history: history, message: draft, pinnedSkills: [],
                                                                  resumeSessionID: "abc"))
        #expect(same == "Now plan the rest")
        let planSkill = SkillCatalog.bundled.skill(named: "plan")!
        let switched = AgentPromptBuilder.prompt(for: ChatTurnRequest(history: history, message: ChatDraft(text: "Now plan the rest", skills: ["plan"]),
                                                                      pinnedSkills: [planSkill], resumeSessionID: "abc"))
        #expect(switched.hasPrefix("Instructions for this chat from now on"))
        #expect(switched.contains("plan_summary"))
        let cleared = AgentPromptBuilder.prompt(for: ChatTurnRequest(history: [ChatMessage(role: .user, text: "x", skills: ["plan"])],
                                                                     message: draft, pinnedSkills: [], resumeSessionID: "abc"))
        #expect(cleared.hasPrefix("From now on, earlier instructions"))
    }

    @Test func archiveKeepsTheCLISessionForResume() throws {
        var session = ChatSession(id: "chat:4", title: "Edit", provider: .claude, permission: .ask)
        session.send(ChatDraft(text: "Edit"))
        session.apply(.sessionStarted(sessionID: "sess-1", model: nil, permissionMode: nil))
        session.apply(.turnCompleted(summary: nil, usage: nil))
        let loaded = try #require(ChatArchive.decode(try ChatArchive.encode(session)))
        #expect(loaded.agentSessionID == "sess-1")
        #expect(loaded.provider == .claude)
    }
}
