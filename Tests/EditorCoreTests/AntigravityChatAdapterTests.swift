import Foundation
import Testing
@testable import EditorCore
@testable import PreAgents

@Suite struct AntigravityChatAdapterTests {
    let folder = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/AgentSpike")

    /// Replays the recorded start and resume turns, approving each permission request as it arrives.
    @Test func approvalsEditAndResume() async throws {
        let log = FileManager.default.temporaryDirectory.appending(path: "agy-stdin-\(UUID().uuidString).log")
        defer { try? FileManager.default.removeItem(at: log) }
        var session = ChatSession(id: "chat:1", title: "Antigravity", provider: .antigravity)
        var approvals: [AgentApprovalRequest] = []
        var edits: [AgentFileEdit] = []
        for prompt in ["Create hello.txt", "What file did you create?"] {
            // The recorded fake replays one turn and exits, so each turn gets its own process,
            // and the follow-up resumes by session ID.
            let adapter = AntigravityChatAdapter(executable: folder.appending(path: "fake-agy.sh").path, workingDirectory: folder,
                                                 environment: { ["FAKE_AGY_STDIN_LOG": log.path, "PATH": "/usr/bin:/bin"] })
            let draft = ChatDraft(text: prompt)
            let request = ChatTurnRequest(history: session.messages, message: draft, resumeSessionID: session.agentSessionID)
            session.send(draft)
            let control = ChatTurnControl()
            for await event in adapter.stream(request, control: control) {
                if case let .approvalRequested(approval) = event {
                    approvals.append(approval)
                    #expect(control.answer(approval.id, .approveOnce))
                }
                if case let .fileEdited(list) = event { edits += list }
                session.apply(event)
            }
            #expect(session.agentSessionID == "f6240bc9-002f-48bc-8207-95dfdea96eae")
            #expect(!session.isRunning)
        }
        #expect(approvals.map(\.kind) == [.fileEdit, .command])
        #expect(approvals.map(\.id) == ["1", "2"])
        #expect(approvals.last?.summary == "cat hello.txt" && approvals.last?.detail == nil)
        #expect(approvals.first?.detail == "hi\n")
        #expect(edits == [AgentFileEdit(path: "/tmp/agy-spike-work/hello.txt", kind: .create)])
        #expect(session.messages.last?.text == "I just created [hello.txt](file:///tmp/agy-spike-work/hello.txt).")
        let written = try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map(String.init)
        #expect(written.contains { $0.contains("\"session/resume\"") })
        #expect(written.filter { $0.contains("\"optionId\":\"allow\"") }.count == 2)
    }

    @Test func readOnlyAllowsSafeCommandsAndPromptsForOthers() throws {
        var client = AntigravityACPClient(workingDirectory: "/w", resumeSessionID: "s", prompt: "Hi", permission: .plan)
        let safeCommand = """
        {"jsonrpc":"2.0","method":"session/request_permission","params":{"sessionId":"s","toolCall":{"toolCallId":"c0","name":"run_command","kind":"execute","title":"git diff","rawInput":{"CommandLine":"git diff HEAD"}},"options":[{"optionId":"allow","kind":"allow_once"},{"optionId":"deny","kind":"reject_once"}]},"id":"6"}
        """
        let safeStep = client.receive(safeCommand)
        #expect(safeStep.events.isEmpty)
        let safeReply = try #require(safeStep.writes.first.flatMap { String(data: $0, encoding: .utf8) })
        #expect(safeReply.contains("\"id\":\"6\"") && safeReply.contains("\"optionId\":\"allow\""))

        let mutatingCommand = """
        {"jsonrpc":"2.0","method":"session/request_permission","params":{"sessionId":"s","toolCall":{"toolCallId":"c","name":"run_command","kind":"execute","title":"rm x","rawInput":{"CommandLine":"rm x"}},"options":[{"optionId":"allow","kind":"allow_once"},{"optionId":"deny","kind":"reject_once"}]},"id":"7"}
        """
        let unknown = client.receive(mutatingCommand.replacingOccurrences(of: "execute", with: "unknown"))
        #expect(unknown.writes.isEmpty)
        #expect(unknown.events.contains { if case .approvalRequested = $0 { true } else { false } })

        let step = client.receive(mutatingCommand)
        #expect(step.writes.isEmpty)
        #expect(step.events.contains { if case let .approvalRequested(req) = $0 { req.toolName == "run_command" && req.summary == "rm x" } else { false } })
        let reply = try #require(client.answer("7", .deny).flatMap { String(data: $0, encoding: .utf8) })
        #expect(reply.contains("\"id\":\"7\"") && reply.contains("\"optionId\":\"deny\""))
    }

    @Test func unconfirmedPlanWithholdsPrompt() {
        for response in [#"{"id":6,"error":{"message":"unsupported"}}"#, #"{"id":6,"result":{}}"#,
                         #"{"id":6,"result":{"configOptions":[{"id":"mode","currentValue":"auto"}]}}"#] {
            var client = AntigravityACPClient(workingDirectory: "/w", resumeSessionID: "s", prompt: "Hi", permission: .plan)
            _ = client.continueOpenSession()
            let step = client.receive(response)
            #expect(step.writes.isEmpty && step.closesInput && client.finished)
            #expect(step.events.contains { if case .failed(kind: .permissionDenied, _) = $0 { true } else { false } })
        }
    }

    @Test func resumedSessionDoesNotRecordPlanAsDefault() throws {
        func text(_ step: AntigravityACPClient.Step) -> String { step.writes.compactMap { String(data: $0, encoding: .utf8) }.joined() }
        // Read-only, relaunch, then Ask: the resumed session is in Plan, and Ask must switch it back to default.
        var resumed = AntigravityACPClient(workingDirectory: "/w", resumeSessionID: "s1", prompt: "Edit", permission: .ask)
        let step = resumed.receive(#"{"jsonrpc":"2.0","id":2,"result":{"sessionId":"s1","configOptions":[{"id":"mode","currentValue":"plan"}]}}"#)
        let state = try #require(resumed.sessionState)
        #expect(state.defaultMode == nil && state.currentMode == "plan")
        #expect(text(step).contains("\"configId\":\"mode\"") && text(step).contains("\"value\":\"default\""))
    }

    @Test func signedOutAndMissingBinary() async {
        for (expected, name) in [(AgentFailureKind.missingLogin, "fake-agy.sh"), (.missingExecutable, "missing-agy")] {
            let adapter = AntigravityChatAdapter(executable: folder.appending(path: name).path, workingDirectory: folder,
                                                 environment: { ["FAKE_AGY_SIGNED_OUT": "1", "PATH": "/usr/bin:/bin"] })
            var failure: AgentFailureKind?
            for await event in adapter.stream(ChatTurnRequest(history: [], message: ChatDraft(text: "Hi"))) {
                if case let .failed(kind, _) = event { failure = kind }
            }
            #expect(failure == expected)
        }
    }

    /// The recorded session/new reply lists model families with their own thinking levels; the
    /// chosen model and level go out as `session/set_config_option` before the prompt.
    @Test func modelsAndConfigSetters() throws {
        let lines = try String(contentsOf: folder.appending(path: "antigravity-live-config.acp"), encoding: .utf8)
            .split(separator: "\n").filter { $0.hasPrefix(">> ") }
            // The probe sent the setters as ids 3 and 4; Pre uses 4 and 5 (3 is the prompt).
            .map { String($0.dropFirst(3)).replacingOccurrences(of: "\"id\":4}", with: "\"id\":5}")
                .replacingOccurrences(of: "\"id\":3}", with: "\"id\":4}") }
        var client = AntigravityACPClient(workingDirectory: "/tmp/agy-spike-work", resumeSessionID: nil, prompt: "Hi",
                                          model: "gemini-3.8-flash", effort: "low")
        func text(_ step: AntigravityACPClient.Step) -> String { step.writes.compactMap { String(data: $0, encoding: .utf8) }.joined() }
        #expect(text(client.receive(lines[0])).contains("\"session/new\""))
        let started = client.receive(lines[1])
        let models = try #require(started.events.compactMap { if case let .modelsReported(m) = $0 { m } else { nil } }.first)
        #expect(models.first?.value == AgentModelOption.defaultValue)
        #expect(models.first { $0.value == "gemini-4-neon" }?.effortLevels == ["low", "medium", "high", "xhigh"])
        #expect(models.first { $0.value == "gemini-3.8-flash" }?.effortLevels == ["low", "medium", "high"])
        #expect(models.first { $0.value == "gpt-oss-120b-medium" }?.effortLevels == [])
        #expect(text(started).contains("\"configId\":\"model\"") && text(started).contains("gemini-3.8-flash"))
        let afterModel = client.receive(lines[2])
        #expect(text(afterModel).contains("\"configId\":\"thought_level\"") && text(afterModel).contains("\"value\":\"low\""))
        // The thinking level update notification comes first, then its reply.
        let afterEffort = lines[3...].map { client.receive($0) }.first { !$0.writes.isEmpty }
        #expect(afterEffort.map(text)?.contains("\"session/prompt\"") == true)
        // A refused setting warns and carries on.
        var refused = AntigravityACPClient(workingDirectory: "/w", resumeSessionID: "s", prompt: "Hi", model: "nope")
        _ = refused.receive(#"{"jsonrpc":"2.0","id":2,"result":{"sessionId":"s"}}"#)
        let step = refused.receive(#"{"jsonrpc":"2.0","id":4,"error":{"code":-32602,"message":"unknown model"}}"#)
        #expect(step.events.contains { if case .warning = $0 { true } else { false } })
        #expect(text(step).contains("\"session/prompt\""))
    }

    @Test func permissionLevelsSetAntigravityModeAndRestoreDefaults() throws {
        func text(_ step: AntigravityACPClient.Step) -> String { step.writes.compactMap { String(data: $0, encoding: .utf8) }.joined() }
        let initialState = AntigravityACPClient.SessionState(
            defaultModel: "gemini-4-neon", defaultEffort: "high", defaultMode: "default",
            currentModel: "gemini-3.8-flash", currentEffort: "low", currentMode: "default"
        )
        // Read-only turn on an open session switches to mode = plan and restores default model & effort when nil.
        var readOnlyTurn = AntigravityACPClient(workingDirectory: "/w", resumeSessionID: "s", prompt: "Ask", permission: .plan)
        let step1 = readOnlyTurn.continueOpenSession(state: initialState)
        #expect(text(step1).contains("\"configId\":\"model\"") && text(step1).contains("\"value\":\"gemini-4-neon\""))
        let step2 = readOnlyTurn.receive(#"{"jsonrpc":"2.0","id":4,"result":{}}"#)
        #expect(text(step2).contains("\"configId\":\"thought_level\"") && text(step2).contains("\"value\":\"high\""))
        let step3 = readOnlyTurn.receive(#"{"jsonrpc":"2.0","id":5,"result":{}}"#)
        #expect(text(step3).contains("\"configId\":\"mode\"") && text(step3).contains("\"value\":\"plan\""))
        let step4 = readOnlyTurn.receive(#"{"jsonrpc":"2.0","id":6,"result":{"configOptions":[{"id":"mode","currentValue":"plan"}]}}"#)
        #expect(text(step4).contains("\"session/prompt\""))

        // Switching to Ask restores mode = default.
        let stateAfterPlan = try #require(readOnlyTurn.sessionState)
        #expect(stateAfterPlan.currentMode == "plan")
        var askTurn = AntigravityACPClient(workingDirectory: "/w", resumeSessionID: "s", prompt: "Edit", permission: .ask)
        let restoreMode = askTurn.continueOpenSession(state: stateAfterPlan)
        #expect(text(restoreMode).contains("\"configId\":\"mode\"") && text(restoreMode).contains("\"value\":\"default\""))
        let afterRestore = askTurn.receive(#"{"jsonrpc":"2.0","id":6,"result":{}}"#)
        #expect(text(afterRestore).contains("\"session/prompt\""))

        // Accept Edits and Auto map to accept-edits and auto.
        let stateAfterAsk = try #require(askTurn.sessionState)
        var acceptEditsTurn = AntigravityACPClient(workingDirectory: "/w", resumeSessionID: "s", prompt: "Edit", permission: .acceptEdits)
        #expect(text(acceptEditsTurn.continueOpenSession(state: stateAfterAsk)).contains("\"value\":\"accept-edits\""))
        var autoTurn = AntigravityACPClient(workingDirectory: "/w", resumeSessionID: "s", prompt: "Run", permission: .auto)
        #expect(text(autoTurn.continueOpenSession(state: stateAfterAsk)).contains("\"value\":\"auto\""))
    }

    @Test func errorClassificationDistinguishesAuthMissingSessionAndProtocolErrors() {
        #expect(AntigravityACPClient.failure(["code": -32000, "message": "Request timed out"])
                == .failed(kind: .protocolError, message: "Request timed out"))
        #expect(AntigravityACPClient.failure(["code": -32603, "message": "Invalid author field"])
                == .failed(kind: .protocolError, message: "Invalid author field"))
        #expect(AntigravityACPClient.failure(["code": -32002, "message": "Session not found"])
                == .failed(kind: .sessionNotFound, message: "Session not found"))
        if case let .failed(kind, _) = AntigravityACPClient.failure(["code": -32000, "message": "Authentication required"]) {
            #expect(kind == .missingLogin)
        } else {
            Issue.record("Expected missingLogin failure")
        }
    }

    @Test func adapterAppliesSettingsModelAndEffortDefaults() {
        let adapter = AntigravityChatAdapter(workingDirectory: folder, model: "gemini-4-neon", effort: "high")
        let draft = ChatDraft(text: "Hi")
        let fromSettings = adapter.client(for: ChatTurnRequest(history: [], message: draft))
        #expect(fromSettings.model == "gemini-4-neon" && fromSettings.effort == "high")
        let fromChat = adapter.client(for: ChatTurnRequest(history: [], message: draft, model: "gemini-3.8-flash", effort: "low"))
        #expect(fromChat.model == "gemini-3.8-flash" && fromChat.effort == "low")
        let cliDefault = adapter.client(for: ChatTurnRequest(history: [], message: draft,
                                                             model: AgentModelOption.defaultValue, effort: AgentModelOption.defaultValue))
        #expect(cliDefault.model == nil && cliDefault.effort == nil)
    }

    /// Live agy 1.5.18 through Pre (2026-11-27): a message sent while a command ran was sent as a
    /// second `session/prompt` (id 510). Agy answered the first prompt (503) at once and streamed
    /// the rest of the reply, steered text included, before answering the second.
    @Test func liveSteeringAnswersTheFirstPromptFirst() throws {
        let lines = try String(contentsOf: folder.appending(path: "antigravity-live-shared.jsonl"), encoding: .utf8)
            .split(separator: "\n").map(String.init)
        let first = try #require(lines.firstIndex { $0.contains("\"id\":503") && $0.contains("stopReason") })
        let steered = try #require(lines.firstIndex { $0.contains("\"id\":510") && $0.contains("stopReason") })
        let banana = try #require(lines.firstIndex { $0.contains("agent_message_chunk") && $0.contains("banana") })
        #expect(first < banana && banana < steered)
        // Stop on the story: `session/cancel`, answered `cancelled`, then the next prompt on the same process.
        let stdin = try String(contentsOf: folder.appending(path: "antigravity-live-shared.stdin"), encoding: .utf8)
        #expect(stdin.contains("\"session/cancel\"") && lines.contains { $0.contains("\"stopReason\":\"cancelled\"") })
    }
}
