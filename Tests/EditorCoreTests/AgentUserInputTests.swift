import Foundation
import Testing
@testable import EditorCore
@testable import PreAgents

@Suite("Agent user input prompts")
struct AgentUserInputTests {

    // MARK: - Run state & ChatSession

    @Test("pendingUserInputs drives needsYou badge and clears on resolve or turn end")
    func runStateBadgeLifecycle() {
        var state = AgentRunState(isRunning: true)
        let req = AgentUserInputRequest(
            id: "q-1",
            title: "Clarify",
            questions: [AgentUserInputQuestion(id: "storage", question: "Which backend?")]
        )
        state.apply(.userInputRequested(req))
        #expect(state.pendingUserInputs == [req])
        #expect(state.badge == .needsYou)

        state.apply(.userInputResolved(id: "q-1"))
        #expect(state.pendingUserInputs.isEmpty)
        #expect(state.badge == .running)

        state.apply(.userInputRequested(req))
        #expect(state.badge == .needsYou)
        state.apply(.cancelled(message: nil))
        #expect(state.pendingUserInputs.isEmpty)
        #expect(state.badge == .done)
    }

    @Test("ChatSession records a notice when user input is requested")
    func chatSessionNotice() {
        var session = ChatSession(id: "chat:1", title: "Test", provider: .claude)
        let req = AgentUserInputRequest(
            id: "ask-1",
            title: "Pick a database",
            questions: [AgentUserInputQuestion(id: "q1", question: "Which database?")]
        )
        session.apply(.userInputRequested(req))
        #expect(session.run.badge == .needsYou)
        #expect(session.messages.last?.role == .notice)
        #expect(session.messages.last?.text == "Waiting for your answer: Pick a database")
    }

    // MARK: - Claude Code AskUserQuestion

    @Test("ClaudeStreamEventParser parses AskUserQuestion as userInputRequested")
    func claudeParseAskUserQuestion() {
        var parser = ClaudeStreamEventParser()
        let line = """
        {"type":"control_request","request_id":"req-42","request":{"subtype":"can_use_tool","tool_name":"AskUserQuestion","input":{"title":"Setup","questions":[{"header":"DB","question":"Which database?","multiSelect":false,"options":[{"label":"SQLite","description":"Local file"},{"label":"Postgres","description":"Server"}]},{"header":"Extras","question":"Which extras?","multiSelect":true,"options":[{"label":"Search"},{"label":"Export"}]},{"header":"Note","question":"Any note?","kind":"text"}]}}}
        """
        let events = parser.parseStdoutLine(line)
        guard events.count == 1, case let .userInputRequested(req) = events[0] else {
            Issue.record("Expected single userInputRequested event, got \(events)")
            return
        }
        #expect(req.id == "req-42")
        #expect(req.title == "Setup")
        #expect(req.questions.count == 3)
        #expect(req.questions[0].id == "Which database?")
        #expect(req.questions[0].header == "DB")
        #expect(req.questions[0].allowsMultiple == false)
        #expect(req.questions[0].allowsOther == true)
        #expect(req.questions[0].options.map(\.label) == ["SQLite", "Postgres"])
        #expect(req.questions[0].options[0].description == "Local file")
        #expect(req.questions[1].allowsMultiple == true)
        #expect(req.questions[2].options.isEmpty)
    }

    @Test("ClaudeControlCodec encodes AskUserQuestion updatedInput with answers and cancel")
    func claudeEncodeUserInputResponse() throws {
        let original: [String: Any] = [
            "questions": [["question": "Which DB?", "options": [["label": "SQLite"]]]]
        ]
        let submitted = try #require(ClaudeControlCodec.userInputResponse(
            requestID: "req-42",
            originalInput: original,
            response: .submitted([
                "Which DB?": ["SQLite"],
                "Which extras?": ["Search", "Export"]
            ])
        ))
        let json = try #require(AgentJSON.parseObject(String(decoding: submitted, as: UTF8.self)))
        let resp = try #require(AgentJSON.dict(json, "response"))
        #expect(AgentJSON.string(resp, "request_id") == "req-42")
        let inner = try #require(AgentJSON.dict(resp, "response"))
        #expect(AgentJSON.string(inner, "behavior") == "allow")
        let updated = try #require(AgentJSON.dict(inner, "updatedInput"))
        #expect(AgentJSON.array(updated, "questions")?.count == 1)
        let answers = try #require(AgentJSON.dict(updated, "answers"))
        #expect(AgentJSON.string(answers, "Which DB?") == "SQLite")
        #expect(AgentJSON.string(answers, "Which extras?") == "Search, Export")

        let cancelled = try #require(ClaudeControlCodec.userInputResponse(
            requestID: "req-42",
            originalInput: original,
            response: .cancelled
        ))
        let cancelJSON = try #require(AgentJSON.parseObject(String(decoding: cancelled, as: UTF8.self)))
        let cancelResp = try #require(AgentJSON.dict(cancelJSON, "response"))
        let cancelInner = try #require(AgentJSON.dict(cancelResp, "response"))
        #expect(AgentJSON.string(cancelInner, "behavior") == "deny")
    }

    @Test("ClaudeChatAdapter round-trips AskUserQuestion with fake-claude-server")
    func claudeAdapterUserInputRoundTrip() async throws {
        let fixtureDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appending(path: "Fixtures/AgentSpike")
        let fakeServer = fixtureDir.appending(path: "fake-claude-server.sh").path
        let tempDir = FileManager.default.temporaryDirectory.appending(path: "pre-userinput-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let pool = ClaudeSessionPool(
            spec: .claude(executable: fakeServer),
            workingDirectory: tempDir
        )
        defer { pool.shutdown() }
        let adapter = ClaudeChatAdapter(executable: fakeServer, workingDirectory: tempDir, sessions: pool)
        let control = ChatTurnControl()
        let request = ChatTurnRequest(
            history: [],
            message: ChatDraft(text: "Please ask a question first")
        )

        var sawRequest: AgentUserInputRequest?
        var resolvedID: String?
        var replyText = ""
        for await event in adapter.stream(request, control: control) {
            switch event {
            case let .userInputRequested(req):
                sawRequest = req
                let sent = control.answerUserInput(req.id, .submitted([
                    "Which storage backend should we use?": ["SQLite (Recommended)"],
                    "Which features should be included?": ["Search", "Export"]
                ]))
                #expect(sent)
            case let .userInputResolved(id):
                resolvedID = id
            case let .assistantTextDelta(_, text):
                replyText += text
            default:
                break
            }
        }
        let req = try #require(sawRequest)
        #expect(req.title == "Clarify before editing")
        #expect(req.questions.count == 2)
        #expect(resolvedID == req.id)
        #expect(replyText.contains("Got answers (allow)"))
        #expect(replyText.contains("SQLite (Recommended)"))
        #expect(replyText.contains("Search, Export"))
    }

    // MARK: - Codex app-server item/tool/requestUserInput

    @Test("CodexAppServerClient handles item/tool/requestUserInput even in readOnly mode")
    func codexRequestUserInput() throws {
        let initJSON = try #require(AgentJSON.parseObject(String(decoding: CodexAppServerClient.initializeRequest(), as: UTF8.self)))
        let initParams = try #require(AgentJSON.dict(initJSON, "params"))
        let initCaps = try #require(AgentJSON.dict(initParams, "capabilities"))
        #expect(AgentJSON.bool(initCaps, "experimentalApi") == true)

        var client = CodexAppServerClient(
            workingDirectory: "/tmp",
            resumeSessionID: nil,
            prompt: "hi",
            readOnly: true
        )
        let openJSON = try #require(AgentJSON.parseObject(String(decoding: client.openRequest(), as: UTF8.self)))
        let openParams = try #require(AgentJSON.dict(openJSON, "params"))
        let openConfig = try #require(AgentJSON.dict(openParams, "config"))
        #expect(AgentJSON.bool(openConfig, "features.default_mode_request_user_input") == true)
        let line = """
        {"jsonrpc":"2.0","id":7,"method":"item/tool/requestUserInput","params":{"threadId":"t1","turnId":"turn1","itemId":"item1","isBlocking":true,"questions":[{"id":"q1","header":"Mode","question":"Pick one","isOther":true,"isSecret":false,"options":[{"label":"Fast","description":"Quick path"},{"label":"Thorough","description":"Full check"}]},{"id":"q2","header":"Token","question":"API key?","isOther":false,"isSecret":true,"options":null}]}}
        """
        let step = client.receive(line)
        #expect(step.writes.isEmpty)
        guard step.events.count == 1, case let .userInputRequested(req) = step.events[0] else {
            Issue.record("Expected userInputRequested, got \(step.events)")
            return
        }
        #expect(req.id == "7")
        #expect(req.questions.count == 2)
        #expect(req.questions[0].id == "q1")
        #expect(req.questions[0].allowsOther == true)
        #expect(req.questions[0].options.map(\.label) == ["Fast", "Thorough"])
        #expect(req.questions[1].id == "q2")
        #expect(req.questions[1].isSecret == true)
        #expect(req.questions[1].allowsOther == true) // no options -> free-text allowed

        let rawReply = client.answerUserInput(req.id, .submitted([
            "q1": ["Fast"],
            "q2": ["secret-123"]
        ]))
        let replyData = try #require(rawReply)
        let replyJSON = try #require(AgentJSON.parseObject(String(decoding: replyData, as: UTF8.self)))
        #expect(AgentJSON.int(replyJSON, "id") == 7)
        let replyResult = try #require(AgentJSON.dict(replyJSON, "result"))
        let answers = try #require(AgentJSON.dict(replyResult, "answers"))
        #expect((AgentJSON.dict(answers, "q1")?["answers"] as? [String]) == ["Fast"])
        #expect((AgentJSON.dict(answers, "q2")?["answers"] as? [String]) == ["secret-123"])

        // Unrouted requestUserInput cancels cleanly with empty answers.
        let unrouted = try #require(CodexAppServerClient.unroutedReply(method: "item/tool/requestUserInput", id: 9))
        let unroutedJSON = try #require(AgentJSON.parseObject(String(decoding: unrouted, as: UTF8.self)))
        let unroutedResult = try #require(AgentJSON.dict(unroutedJSON, "result"))
        let emptyAnswers = try #require(AgentJSON.dict(unroutedResult, "answers"))
        #expect(emptyAnswers.isEmpty)
    }

    // MARK: - Antigravity ACP elicitation/create

    @Test("AntigravityACPClient advertises form elicitation and handles elicitation/create")
    func antigravityElicitation() throws {
        let initData = AntigravityACPClient.initializeRequest()
        let initJSON = try #require(AgentJSON.parseObject(String(decoding: initData, as: UTF8.self)))
        let initParams = try #require(AgentJSON.dict(initJSON, "params"))
        let caps = try #require(AgentJSON.dict(initParams, "clientCapabilities"))
        let elicitationCaps = try #require(AgentJSON.dict(caps, "elicitation"))
        #expect(elicitationCaps["form"] != nil)

        var client = AntigravityACPClient(
            workingDirectory: "/tmp",
            resumeSessionID: nil,
            prompt: "hi",
            permission: .plan
        )
        let line = """
        {"jsonrpc":"2.0","id":"e-1","method":"elicitation/create","params":{"sessionId":"s1","mode":"form","message":"Choose options","requestedSchema":{"type":"object","properties":{"q1":{"type":"string","title":"Framework","oneOf":[{"const":"swiftui","title":"SwiftUI"},{"const":"appkit","title":"AppKit"}]},"q2":{"type":"array","title":"Targets","items":{"anyOf":[{"const":"mac","title":"macOS"},{"const":"ios","title":"iOS"}]}},"q3":{"type":"boolean","title":"Include tests?"}},"required":["q1"]}}}
        """
        let step = client.receive(line)
        #expect(step.writes.isEmpty)
        guard step.events.count == 1, case let .userInputRequested(req) = step.events[0] else {
            Issue.record("Expected userInputRequested, got \(step.events)")
            return
        }
        #expect(req.id == "e-1")
        #expect(req.title == "Choose options")
        #expect(req.questions.map(\.id) == ["q1", "q2", "q3"])
        #expect(req.questions[0].isRequired == true)
        #expect(req.questions[0].options.map(\.value) == ["swiftui", "appkit"])
        #expect(req.questions[0].options.map(\.label) == ["SwiftUI", "AppKit"])
        #expect(req.questions[1].allowsMultiple == true)
        #expect(req.questions[2].options.map(\.label) == ["Yes", "No"])

        let rawReply = client.answerUserInput(req.id, .submitted([
            "q1": ["swiftui"],
            "q2": ["mac", "ios"],
            "q3": ["true"]
        ]))
        let replyData = try #require(rawReply)
        let replyJSON = try #require(AgentJSON.parseObject(String(decoding: replyData, as: UTF8.self)))
        #expect(AgentJSON.string(replyJSON, "id") == "e-1")
        let result = try #require(AgentJSON.dict(replyJSON, "result"))
        #expect(AgentJSON.string(result, "action") == "accept")
        let content = try #require(AgentJSON.dict(result, "content"))
        #expect(AgentJSON.string(content, "q1") == "swiftui")
        #expect((content["q2"] as? [String]) == ["mac", "ios"])
        #expect(AgentJSON.bool(content, "q3") == true)

        // Cancel response for unrouted elicitation
        let unrouted = try #require(AntigravityACPClient.unroutedReply(method: "elicitation/create", id: "e-2"))
        let unroutedJSON = try #require(AgentJSON.parseObject(String(decoding: unrouted, as: UTF8.self)))
        let unroutedResult = try #require(AgentJSON.dict(unroutedJSON, "result"))
        #expect(AgentJSON.string(unroutedResult, "action") == "cancel")
    }
}
