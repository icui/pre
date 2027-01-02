import Foundation
import Testing
@testable import EditorCore
@testable import PreAgents

/// Codex chat over `codex app-server` (PLAN step 19d) against `fake-codex-server.sh`, which holds
/// several threads in one process, and the live `codex-appserver-approval.jsonl` recording.
@Suite struct CodexChatAdapterTests {
    let folder = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/AgentSpike")

    struct Logs {
        let launches = FileManager.default.temporaryDirectory.appending(path: "codex-launch-\(UUID().uuidString).log")
        let stdin = FileManager.default.temporaryDirectory.appending(path: "codex-stdin-\(UUID().uuidString).log")
        var launchLines: [String] { ((try? String(contentsOf: launches, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
        var written: [String] { ((try? String(contentsOf: stdin, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
        func remove() { for url in [launches, stdin] { try? FileManager.default.removeItem(at: url) } }
    }

    func adapter(_ logs: Logs, executable: String = "fake-codex-server.sh", configProfile: String? = nil) -> CodexChatAdapter {
        CodexChatAdapter(executable: folder.appending(path: executable).path, workingDirectory: folder, configProfile: configProfile,
                         environment: { ["FAKE_CODEX_LAUNCH_LOG": logs.launches.path, "FAKE_CODEX_STDIN_LOG": logs.stdin.path,
                                         "PATH": "/usr/bin:/bin"] })
    }

    func send(_ text: String, in session: inout ChatSession, with adapter: CodexChatAdapter,
              permission: AgentPermissionLevel = .ask, decision: AgentApprovalDecision = .approveOnce) async {
        let draft = ChatDraft(text: text, permission: permission)
        let request = ChatTurnRequest(history: [], message: draft, permission: permission, resumeSessionID: session.agentSessionID)
        session.send(draft)
        let control = ChatTurnControl()
        for await event in adapter.stream(request, control: control) {
            if case let .approvalRequested(approval) = event { #expect(control.answer(approval.id, decision)) }
            session.apply(event)
        }
    }

    @Test func catalogChoicesReachTurnStart() throws {
        let cache = Data("""
        {"models":[
          {"slug":"internal","visibility":"hide"},
          {"slug":"visible","display_name":"Visible","visibility":"list","supported_reasoning_levels":[{"effort":"high","description":"Deep"}]},
          {"slug":"visible","visibility":"list"}
        ]}
        """.utf8)
        let choices = AgentModelOption.codexModels(from: cache)
        #expect(choices == [AgentModelOption(value: "visible", displayName: "Visible", effortLevels: ["high"],
                                             effortDescriptions: ["high": "Deep"])])
        let choice = try #require(choices.first)
        let adapter = CodexChatAdapter(workingDirectory: folder, sandbox: .dangerFullAccess, effort: "medium")
        var client = adapter.client(for: ChatTurnRequest(history: [], message: ChatDraft(text: "Hello"), permission: .acceptEdits,
                                                         resumeSessionID: "existing",
                                                         model: choice.value, effort: choice.effortLevels.first))
        let open = String(decoding: client.openRequest(), as: UTF8.self)
        #expect(open.contains("\"thread/resume\"") && open.contains("\"threadId\":\"existing\"") && open.contains("danger-full-access"))
        let turn = String(decoding: try #require(client.continueOpenSession().writes.first), as: UTF8.self)
        #expect(turn.contains("\"turn/start\"") && turn.contains("\"model\":\"visible\"") && turn.contains("\"effort\":\"high\""))
        #expect(turn.contains("\"approvalPolicy\":\"on-request\"") && turn.contains("\"sandboxPolicy\":{\"type\":\"dangerFullAccess\"}"))
        // Effort setting falls through when the request doesn't override it; `.ask` maps to `untrusted`, `.auto` maps to `never`.
        var fromSetting = adapter.client(for: ChatTurnRequest(history: [], message: ChatDraft(text: "Hello"), permission: .ask,
                                                              resumeSessionID: "existing"))
        let settingTurn = String(decoding: try #require(fromSetting.continueOpenSession().writes.first), as: UTF8.self)
        #expect(settingTurn.contains("\"effort\":\"medium\"") && settingTurn.contains("\"approvalPolicy\":\"untrusted\""))
        var autoClient = adapter.client(for: ChatTurnRequest(history: [], message: ChatDraft(text: "Hello"), permission: .auto,
                                                             resumeSessionID: "existing"))
        let autoTurn = String(decoding: try #require(autoClient.continueOpenSession().writes.first), as: UTF8.self)
        #expect(autoTurn.contains("\"approvalPolicy\":\"never\""))
        // Read-only runs the read-only sandbox whatever the configured sandbox says, on both thread open and turn/start.
        var readOnly = adapter.client(for: ChatTurnRequest(history: [], message: ChatDraft(text: "Hi"), permission: .plan,
                                                           resumeSessionID: "existing"))
        #expect(String(decoding: readOnly.openRequest(), as: UTF8.self).contains("\"sandbox\":\"read-only\""))
        let readOnlyTurn = String(decoding: try #require(readOnly.continueOpenSession().writes.first), as: UTF8.self)
        #expect(readOnlyTurn.contains("\"sandboxPolicy\":{\"type\":\"readOnly\"}"))
        #expect(AgentLaunchSpec.codex(executable: "codex", configProfile: "work").arguments == ["app-server", "-c", "profile=\"work\""])
        #expect(AgentModelOption.codexModels(from: Data()).isEmpty)
    }

    @Test func revertingToDefaultModelRestoresKnownDefaultOrReopensThread() throws {
        // Known defaultModel is passed explicitly on turn/start so the thread reverts without reopening.
        let known = CodexAppServerClient.SessionState(defaultModel: "gpt-5-codex", defaultEffort: "medium",
                                                      usedCustomModel: true, usedCustomEffort: true)
        var revertKnown = CodexAppServerClient(workingDirectory: "/w", resumeSessionID: "th-1", prompt: "Hi")
        #expect(!revertKnown.shouldReopenSession(state: known))
        let turn = String(decoding: try #require(revertKnown.continueOpenSession(state: known).writes.first), as: UTF8.self)
        #expect(turn.contains("\"model\":\"gpt-5-codex\"") && turn.contains("\"effort\":\"medium\""))

        // If a custom model was used from Turn 1 so defaultModel is unknown, shouldReopenSession requests thread/resume.
        let unknown = CodexAppServerClient.SessionState(defaultModel: nil, defaultEffort: nil, usedCustomModel: true)
        let revertUnknown = CodexAppServerClient(workingDirectory: "/w", resumeSessionID: "th-1", prompt: "Hi")
        #expect(revertUnknown.shouldReopenSession(state: unknown))
    }

    @Test func referenceFoldersWireThroughCodexAndAntigravity() {
        let refA = URL(fileURLWithPath: "/tmp/ref-a")
        let refB = URL(fileURLWithPath: "/tmp/ref-b")

        // Codex passes reference folders via developerInstructions on thread/start and reopens when they change.
        let codexStart = CodexChatAdapter(workingDirectory: folder, additionalDirectories: [refA])
            .client(for: ChatTurnRequest(history: [], message: ChatDraft(text: "Hi"), permission: .ask))
        let startLine = String(decoding: codexStart.openRequest(), as: UTF8.self)
        #expect(startLine.contains("\"developerInstructions\"") && startLine.contains("/tmp/ref-a"))

        let stateWithA = CodexAppServerClient.SessionState(additionalDirectories: ["/tmp/ref-a"])
        let sameRefs = CodexAppServerClient(workingDirectory: "/w", additionalDirectories: ["/tmp/ref-a"],
                                            resumeSessionID: "th-1", prompt: "Hi")
        #expect(!sameRefs.shouldReopenSession(state: stateWithA))

        let changedRefs = CodexAppServerClient(workingDirectory: "/w", additionalDirectories: ["/tmp/ref-a", "/tmp/ref-b"],
                                               resumeSessionID: "th-1", prompt: "Hi")
        #expect(changedRefs.shouldReopenSession(state: stateWithA))

        let clearedRefs = CodexAppServerClient(workingDirectory: "/w", additionalDirectories: [],
                                               resumeSessionID: "th-1", prompt: "Hi")
        #expect(clearedRefs.shouldReopenSession(state: stateWithA))
        let clearedLine = String(decoding: clearedRefs.openRequest(), as: UTF8.self)
        #expect(clearedLine.contains("\"thread/resume\"") && clearedLine.contains("\"developerInstructions\":\"\""))

        // Antigravity passes reference folders via repeatable --add-dir flags and strips them in ignoringDynamicFolders.
        let agySpec = AgentLaunchSpec.antigravity(executable: "agy", additionalDirectories: [refA, refB])
        #expect(agySpec.arguments == ["acp", "--add-dir", "/tmp/ref-a", "--add-dir", "/tmp/ref-b"])
        let agyPlain = AgentLaunchSpec.antigravity(executable: "agy")
        #expect(agySpec.ignoringDynamicFolders == agyPlain.ignoringDynamicFolders)
    }

    /// The live recording: approval request with numeric id 0, deltas, then `turn/completed`.
    @Test func liveApprovalRecordingReplays() throws {
        let lines = try String(contentsOf: folder.appending(path: "codex-appserver-approval.jsonl"), encoding: .utf8)
            .split(separator: "\n").map(String.init)
        var client = CodexAppServerClient(workingDirectory: "/workspace/repo", resumeSessionID: nil, prompt: "Run echo")
        var events: [AgentEvent] = []
        var answered: Data?
        for line in lines {
            let step = client.receive(line)
            events += step.events
            for case let .approvalRequested(request) in step.events { answered = client.answer(request.id, .approveOnce) }
        }
        #expect(events.contains { if case .sessionStarted("01a20978-48a7-7303-ad1b-1d47382ab26b", _, _) = $0 { true } else { false } })
        #expect(answered.map { String(decoding: $0, as: UTF8.self) } == "{\"id\":0,\"jsonrpc\":\"2.0\",\"result\":{\"decision\":\"accept\"}}\n")
        #expect(events.contains { if case .assistantMessage(_, "approved-ok") = $0 { true } else { false } })
        #expect(events.last.map { if case .turnCompleted = $0 { true } else { false } } == true)
        #expect(client.finished)
    }

    @Test func twoChatsShareOneProcessAndFollowUpsReuseIt() async {
        let logs = Logs()
        defer { logs.remove() }
        let adapter = adapter(logs, configProfile: "work")
        defer { adapter.connection.shutdown() }
        var first = ChatSession(id: "chat:1", title: "One", provider: .codex)
        var second = ChatSession(id: "chat:2", title: "Two", provider: .codex)
        await send("Hello", in: &first, with: adapter)
        await send("Hi there", in: &second, with: adapter)
        await send("Again", in: &first, with: adapter)
        #expect(logs.launchLines.count == 1)
        #expect(logs.launchLines.first?.hasSuffix("app-server -c profile=\"work\"") == true)
        #expect(first.agentSessionID != nil && first.agentSessionID != second.agentSessionID)
        let pid = adapter.connection.processIdentifier.map(String.init) ?? "?"
        #expect(first.messages.last?.text == "Reply 3 from \(pid) in \(first.agentSessionID ?? ""): Again")
        #expect(second.messages.last?.text == "Reply 2 from \(pid) in \(second.agentSessionID ?? ""): Hi there")
        let written = logs.written
        #expect(written.filter { $0.contains("\"initialize\"") }.count == 1)
        #expect(written.filter { $0.contains("\"initialized\"") }.count == 1)
        #expect(written.filter { $0.contains("\"thread/start\"") }.count == 2)
        #expect(!written.contains { $0.contains("\"thread/resume\"") })
        #expect(written.filter { $0.contains("\"turn/start\"") }.map { $0.prefix(10) } == ["{\"id\":3,\"j", "{\"id\":103,", "{\"id\":203,"])
    }

    @Test func commandApprovalShowsACardAndAnswers() async {
        let logs = Logs()
        defer { logs.remove() }
        let adapter = adapter(logs)
        defer { adapter.connection.shutdown() }
        var session = ChatSession(id: "chat:1", title: "One", provider: .codex)
        let draft = ChatDraft(text: "Please run it")
        session.send(draft)
        let control = ChatTurnControl()
        var request: AgentApprovalRequest?
        for await event in adapter.stream(ChatTurnRequest(history: [], message: draft), control: control) {
            if case let .approvalRequested(approval) = event {
                request = approval
                session.apply(event)
                #expect(control.answer(approval.id, .deny))
                continue
            }
            session.apply(event)
        }
        #expect(request?.kind == .command && request?.summary == "/bin/zsh -lc 'echo hi'" && request?.allowsSessionGrant == true)
        #expect(logs.written.contains("{\"id\":0,\"jsonrpc\":\"2.0\",\"result\":{\"decision\":\"decline\"}}"))
        #expect(session.messages.last?.text == "Answered decline.")
        #expect(!session.isRunning)
    }

    @Test func readOnlyPermissionPromptsForApprovalsInReadOnlySandbox() async {
        let logs = Logs()
        defer { logs.remove() }
        let adapter = adapter(logs)
        defer { adapter.connection.shutdown() }
        var session = ChatSession(id: "chat:1", title: "One", provider: .codex)
        let draft = ChatDraft(text: "run something", permission: .plan)
        session.send(draft)
        let control = ChatTurnControl()
        var prompted = false
        for await event in adapter.stream(ChatTurnRequest(history: [], message: draft, permission: .plan), control: control) {
            session.apply(event)
            if case let .approvalRequested(request) = event {
                prompted = true
                #expect(control.answer(request.id, .deny))
            }
        }
        #expect(prompted)
        #expect(logs.written.contains("{\"id\":0,\"jsonrpc\":\"2.0\",\"result\":{\"decision\":\"decline\"}}"))
        #expect(logs.written.contains { $0.contains("\"thread/start\"") && $0.contains("\"sandbox\":\"read-only\"") && $0.contains("\"approvalPolicy\":\"on-request\"") })
        #expect(session.messages.last?.text == "Answered decline.")
    }

    /// Stop interrupts one thread's turn; another chat keeps the same process.
    @Test func stopInterruptsOnlyThatThread() async throws {
        let logs = Logs()
        defer { logs.remove() }
        let adapter = adapter(logs)
        defer { adapter.connection.shutdown() }
        var other = ChatSession(id: "chat:2", title: "Two", provider: .codex)
        await send("First", in: &other, with: adapter)
        let waiting = Task {
            for await event in adapter.stream(ChatTurnRequest(history: [], message: ChatDraft(text: "wait for me"))) { _ = event }
        }
        for _ in 0..<40 where !logs.written.contains(where: { $0.contains("wait for me") }) { try await Task.sleep(for: .milliseconds(50)) }
        try await Task.sleep(for: .milliseconds(150))
        waiting.cancel()
        for _ in 0..<40 where !logs.written.contains(where: { $0.contains("\"turn/interrupt\"") }) { try await Task.sleep(for: .milliseconds(50)) }
        let interrupt = try #require(logs.written.first { $0.contains("\"turn/interrupt\"") })
        #expect(interrupt.contains("\"turnId\":\"t2\"") && !interrupt.contains(other.agentSessionID ?? "?"))
        await send("Still here?", in: &other, with: adapter)
        #expect(other.messages.last?.text.hasSuffix("Still here?") == true)
        #expect(logs.launchLines.count == 1)
    }

    @Test func messageDuringReplySteersTheTurn() async {
        let logs = Logs()
        defer { logs.remove() }
        let adapter = adapter(logs)
        defer { adapter.connection.shutdown() }
        var session = ChatSession(id: "chat:1", title: "One", provider: .codex)
        let first = ChatDraft(text: "wait for more")
        session.send(first)
        let control = ChatTurnControl()
        var steered = false
        for await event in adapter.stream(ChatTurnRequest(history: [], message: first), control: control) {
            session.apply(event)
            if !steered, case .assistantTextDelta = event {
                let draft = ChatDraft(text: "Also say hi")
                #expect(control.steer(draft, help: HelpPassage(topicID: "04-tasks", topicTitle: "Tasks", heading: "Define a task", text: "Open tasks.json.")))
                session.steer(draft)
                steered = true
            }
        }
        #expect(steered)
        #expect(logs.written.contains { $0.contains("\"turn/steer\"") && $0.contains("\"expectedTurnId\":\"t1\"") && $0.contains("Also say hi") && $0.contains("Define a task") && $0.contains("Open tasks.json.") })
        #expect(session.messages.last?.text.hasPrefix("Steered in ") == true)
        #expect(!session.isRunning && session.run.lastFailure == nil)
    }

    @Test func crashRestartsAndResumesThenShutdownStops() async throws {
        let logs = Logs()
        defer { logs.remove() }
        let adapter = adapter(logs)
        var session = ChatSession(id: "chat:1", title: "One", provider: .codex)
        await send("Hello", in: &session, with: adapter)
        let saved = try #require(session.agentSessionID)
        await send("crash now", in: &session, with: adapter)
        #expect(session.messages.last?.text.contains("stopped before finishing") == true)
        await send("Back?", in: &session, with: adapter)
        #expect(logs.launchLines.count == 2)
        #expect(session.agentSessionID == saved)
        #expect(logs.written.contains { $0.contains("\"thread/resume\"") && $0.contains(saved) })
        adapter.connection.shutdown()
        for _ in 0..<50 where adapter.connection.isRunning { try await Task.sleep(for: .milliseconds(50)) }
        #expect(!adapter.connection.isRunning)
    }

    /// Stop before the thread opens: the thread reply starts no turn.
    @Test func stopBeforeTheThreadOpensStartsNoTurn() {
        var client = CodexAppServerClient(workingDirectory: "/tmp", resumeSessionID: nil, prompt: "Hello")
        #expect(client.cancel().isEmpty && !client.finished)
        let step = client.receive(#"{"id":2,"result":{"thread":{"id":"th"}}}"#)
        #expect(step.writes.isEmpty && step.closesInput && client.finished && client.sessionID == "th")
    }

    /// A permissions request gets the granted profile, not a decision string.
    @Test func permissionsApprovalGrantsTheRequestedProfile() throws {
        let request = #"{"method":"item/permissions/requestApproval","id":7,"params":{"threadId":"th","turnId":"t1","itemId":"p1","cwd":"/tmp","startedAtMs":1,"reason":"Needs network","permissions":{"network":{"enabled":true}}}}"#
        func reply(_ decision: AgentApprovalDecision, readOnly: Bool = false) throws -> [String: Any] {
            var client = CodexAppServerClient(workingDirectory: "/tmp", resumeSessionID: nil, prompt: "Hi", readOnly: readOnly)
            _ = client.receive(#"{"id":2,"result":{"thread":{"id":"th"}}}"#)
            let step = client.receive(request)
            #expect(step.writes.isEmpty)
            let rawLine = client.answer("7", decision)
            let line = try #require(rawLine)
            let object = try #require(try JSONSerialization.jsonObject(with: line) as? [String: Any])
            #expect(object["id"] as? Int == 7)
            return try #require(object["result"] as? [String: Any])
        }
        let allowed = try reply(.approveOnce)
        #expect((allowed["permissions"] as? [String: Any])?["network"] as? [String: Bool] == ["enabled": true])
        #expect(allowed["scope"] as? String == "turn" && allowed["decision"] == nil)
        #expect(try reply(.approveForSession)["scope"] as? String == "session")
        for result in [try reply(.deny), try reply(.deny, readOnly: true)] {
            #expect((result["permissions"] as? [String: Any])?.isEmpty == true && result["decision"] == nil)
        }
    }

    /// Live under `untrusted` (2026-11-27), a command approval offered `accept`, an execpolicy
    /// amendment and `cancel`, but no `decline` or `acceptForSession`, so Deny answers `cancel`
    /// and `allowsSessionGrant` is false.
    @Test func denyFallsBackToAnOfferedDecision() throws {
        let lines = try String(contentsOf: folder.appending(path: "codex-appserver-live-session.jsonl"), encoding: .utf8)
            .split(separator: "\n").map(String.init)
        let approval = try #require(lines.first { $0.contains("\"item/commandExecution/requestApproval\"") })
        var parsedRequest: AgentApprovalRequest?
        func answer(_ decision: AgentApprovalDecision, readOnly: Bool = false) throws -> String {
            var client = CodexAppServerClient(workingDirectory: "/workspace/repo", resumeSessionID: nil, prompt: "Hi", readOnly: readOnly)
            _ = client.receive(#"{"id":2,"result":{"thread":{"id":"01a21b8a-432e-7ed3-a0f5-7ad5c17cd064"}}}"#)
            let step = client.receive(approval)
            parsedRequest = step.events.compactMap { if case let .approvalRequested(req) = $0 { req } else { nil } }.first
            let rawLine = client.answer("0", decision)
            let line = try #require(rawLine)
            return String(decoding: line, as: UTF8.self)
        }
        #expect(try answer(.deny).contains("\"decision\":\"cancel\""))
        #expect(parsedRequest?.allowsSessionGrant == false)
        #expect(try answer(.deny, readOnly: true).contains("\"decision\":\"cancel\""))
        #expect(try answer(.approveForSession).contains("\"decision\":\"accept\""))
        #expect(try answer(.approveOnce).contains("\"decision\":\"accept\""))
    }

    /// Live (2026-11-27): Stop, an immediate follow-up on the same thread, then Deny on a command
    /// approval that offered no `decline`: Pre answered `cancel` and Codex ended the turn interrupted.
    @Test func liveStopThenDenyRecording() throws {
        let stdin = try String(contentsOf: folder.appending(path: "codex-appserver-live-stop-deny.stdin"), encoding: .utf8)
        let out = try String(contentsOf: folder.appending(path: "codex-appserver-live-stop-deny.jsonl"), encoding: .utf8)
        #expect(stdin.contains("\"turn/interrupt\"") && stdin.contains("{\"decision\":\"cancel\"}"))
        #expect(stdin.components(separatedBy: "\"turn/start\"").count == 4)
        #expect(out.components(separatedBy: "\"status\":\"interrupted\"").count >= 3)
        #expect(!out.contains("\"decline\""))
    }

    /// A stopped turn's `turn/completed` that arrives after the follow-up started doesn't end it.
    @Test func lateCompletionOfAStoppedTurnLeavesTheNextReplyAlone() async throws {
        let logs = Logs()
        defer { logs.remove() }
        let adapter = adapter(logs)
        defer { adapter.connection.shutdown() }
        let thread = LockedValue<String?>(nil)
        let waiting = Task {
            for await event in adapter.stream(ChatTurnRequest(history: [], message: ChatDraft(text: "wait late"))) {
                if case let .sessionStarted(id, _, _) = event { thread.set(id) }
            }
        }
        for _ in 0..<40 where !logs.written.contains(where: { $0.contains("wait late") }) { try await Task.sleep(for: .milliseconds(50)) }
        try await Task.sleep(for: .milliseconds(150))
        waiting.cancel()
        for _ in 0..<40 where !logs.written.contains(where: { $0.contains("\"turn/interrupt\"") }) { try await Task.sleep(for: .milliseconds(50)) }
        var session = ChatSession(id: "chat:1", title: "One", provider: .codex)
        session.agentSessionID = try #require(thread.get())
        await send("After stop", in: &session, with: adapter)
        #expect(session.messages.last?.text.hasSuffix("After stop") == true)
        #expect(session.run.lastFailure == nil && !session.messages.contains { $0.text == "Stopped." })
    }

    /// A failed `initialize` stops that process; the next message relaunches.
    @Test func failedInitializeRelaunches() async throws {
        let logs = Logs()
        defer { logs.remove() }
        let flag = FileManager.default.temporaryDirectory.appending(path: "codex-init-\(UUID().uuidString)")
        try Data().write(to: flag)
        let adapter = CodexChatAdapter(executable: folder.appending(path: "fake-codex-server.sh").path, workingDirectory: folder,
                                       environment: { ["FAKE_CODEX_LAUNCH_LOG": logs.launches.path, "FAKE_CODEX_STDIN_LOG": logs.stdin.path,
                                                       "FAKE_CODEX_INIT_ERROR_ONCE": flag.path, "PATH": "/usr/bin:/bin"] })
        defer { adapter.connection.shutdown() }
        var session = ChatSession(id: "chat:1", title: "One", provider: .codex)
        await send("Hello", in: &session, with: adapter)
        #expect(session.run.lastFailure != nil)
        await send("Again", in: &session, with: adapter)
        #expect(session.messages.last?.text.hasSuffix("Again") == true)
        #expect(logs.launchLines.count == 2)
    }

    @Test func missingExecutable() async {
        let logs = Logs()
        defer { logs.remove() }
        let adapter = adapter(logs, executable: "missing-codex")
        var failure: AgentFailureKind?
        for await event in adapter.stream(ChatTurnRequest(history: [], message: ChatDraft(text: "Hello"))) {
            if case let .failed(kind, _) = event { failure = kind }
        }
        #expect(failure == .missingExecutable)
    }
}

final class LockedValue<Value: Sendable>: @unchecked Sendable {
    private var value: Value
    private let lock = NSLock()
    init(_ value: Value) { self.value = value }
    func get() -> Value { lock.withLock { value } }
    func set(_ newValue: Value) { lock.withLock { value = newValue } }
}
