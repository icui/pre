import Foundation
import Testing
@testable import EditorCore
@testable import PreAgents

/// The shared agent process (PLAN step 19d) against `fake-agy-server.sh`, which holds several
/// ACP sessions in one process.
@Suite struct AgentConnectionTests {
    let folder = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/AgentSpike")

    struct Logs {
        let launches = FileManager.default.temporaryDirectory.appending(path: "agy-launch-\(UUID().uuidString).log")
        let stdin = FileManager.default.temporaryDirectory.appending(path: "agy-stdin-\(UUID().uuidString).log")
        var launchCount: Int { ((try? String(contentsOf: launches, encoding: .utf8)) ?? "").split(separator: "\n").count }
        var written: [String] { ((try? String(contentsOf: stdin, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
        func remove() { for url in [launches, stdin] { try? FileManager.default.removeItem(at: url) } }
    }

    func adapter(_ logs: Logs, cancelGrace: TimeInterval = 5, idleTimeout: TimeInterval? = nil) -> AntigravityChatAdapter {
        let connection = ACPAgentConnection(
            spec: .antigravity(executable: folder.appending(path: "fake-agy-server.sh").path),
            workingDirectory: folder,
            environment: { ["FAKE_AGY_LAUNCH_LOG": logs.launches.path, "FAKE_AGY_STDIN_LOG": logs.stdin.path,
                            "PATH": "/usr/bin:/bin"] },
            cancelGrace: cancelGrace,
            idleTimeout: idleTimeout
        )
        return AntigravityChatAdapter(connection: connection)
    }

    /// Sends `text` in `session` and applies the turn's events, answering approvals with `decision`.
    func send(_ text: String, in session: inout ChatSession, with adapter: AntigravityChatAdapter,
              decision: AgentApprovalDecision = .approveOnce) async {
        let draft = ChatDraft(text: text)
        let request = ChatTurnRequest(history: [], message: draft, resumeSessionID: session.agentSessionID)
        session.send(draft)
        let control = ChatTurnControl()
        for await event in adapter.stream(request, control: control) {
            if case let .approvalRequested(approval) = event { #expect(control.answer(approval.id, decision)) }
            session.apply(event)
        }
    }

    @Test func twoChatsShareOneProcessAndFollowUpsReuseIt() async {
        let logs = Logs()
        defer { logs.remove() }
        let adapter = adapter(logs)
        defer { adapter.connection.shutdown() }
        var first = ChatSession(id: "chat:1", title: "One", provider: .antigravity)
        var second = ChatSession(id: "chat:2", title: "Two", provider: .antigravity)
        await send("Hello", in: &first, with: adapter)
        await send("Hi there", in: &second, with: adapter)
        await send("Again", in: &first, with: adapter)
        #expect(logs.launchCount == 1 && adapter.connection.launchCount == 1)
        #expect(adapter.connection.isRunning)
        #expect(first.agentSessionID != nil && first.agentSessionID != second.agentSessionID)
        let pid = adapter.connection.processIdentifier.map(String.init) ?? "?"
        #expect(first.messages.last?.text == "Reply 3 from \(pid) in \(first.agentSessionID ?? ""): Again")
        #expect(second.messages.last?.text == "Reply 2 from \(pid) in \(second.agentSessionID ?? ""): Hi there")
        let written = logs.written
        #expect(written.filter { $0.contains("\"initialize\"") }.count == 1)
        #expect(written.filter { $0.contains("\"session/new\"") }.count == 2)
        // The follow-up goes straight to the open session, with no resume.
        #expect(!written.contains { $0.contains("\"session/resume\"") })
        // Each turn has its own block of request ids.
        #expect(written.filter { $0.contains("\"session/prompt\"") }.map { $0.prefix(12) } == ["{\"id\":3,\"jso", "{\"id\":103,\"j", "{\"id\":203,\"j"])
    }

    @Test func approvalsReachTheirOwnChat() async {
        let logs = Logs()
        defer { logs.remove() }
        let adapter = adapter(logs)
        defer { adapter.connection.shutdown() }
        var session = ChatSession(id: "chat:1", title: "One", provider: .antigravity)
        await send("Please edit", in: &session, with: adapter, decision: .deny)
        #expect(session.messages.last?.text == "Answered deny.")
        #expect(!session.isRunning)
    }

    /// Stop cancels one chat's turn with `session/cancel`; the other chat keeps the same process.
    @Test func stopCancelsOnlyThatChat() async throws {
        let logs = Logs()
        defer { logs.remove() }
        let adapter = adapter(logs)
        defer { adapter.connection.shutdown() }
        // Stop cancels the consuming task, as the window does.
        let waiting = Task {
            for await event in adapter.stream(ChatTurnRequest(history: [], message: ChatDraft(text: "wait for me"))) {
                _ = event
            }
        }
        for _ in 0..<40 where !logs.written.contains(where: { $0.contains("wait for me") }) { try await Task.sleep(for: .milliseconds(50)) }
        try await Task.sleep(for: .milliseconds(100))
        waiting.cancel()
        for _ in 0..<40 where !logs.written.contains(where: { $0.contains("\"session/cancel\"") }) { try await Task.sleep(for: .milliseconds(50)) }
        #expect(logs.written.contains { $0.contains("\"session/cancel\"") })
        var other = ChatSession(id: "chat:2", title: "Two", provider: .antigravity)
        await send("Still here?", in: &other, with: adapter)
        #expect(other.messages.last?.text.hasSuffix("Still here?") == true)
        #expect(logs.launchCount == 1)
    }

    /// After Stop, the stopped prompt's last updates go to it, not to the chat's next turn, whose
    /// prompt waits until the agent answers the cancelled one.
    @Test func lateUpdateOfAStoppedPromptStaysOutOfTheNextReply() async throws {
        let logs = Logs()
        defer { logs.remove() }
        let adapter = adapter(logs)
        defer { adapter.connection.shutdown() }
        var session = ChatSession(id: "chat:1", title: "One", provider: .antigravity)
        await send("Hello", in: &session, with: adapter)
        let request = ChatTurnRequest(history: [], message: ChatDraft(text: "wait late"), resumeSessionID: session.agentSessionID)
        let waiting = Task { for await event in adapter.stream(request) { _ = event } }
        for _ in 0..<40 where !logs.written.contains(where: { $0.contains("wait late") }) { try await Task.sleep(for: .milliseconds(50)) }
        try await Task.sleep(for: .milliseconds(100))
        waiting.cancel()
        for _ in 0..<40 where !logs.written.contains(where: { $0.contains("\"session/cancel\"") }) { try await Task.sleep(for: .milliseconds(50)) }
        await send("After stop", in: &session, with: adapter)
        #expect(!session.messages.contains { $0.text.contains("Late from") })
        #expect(session.messages.last?.text.hasSuffix("After stop") == true)
        #expect(session.run.lastFailure == nil)
    }

    /// If a stopped turn never gets a reply from the CLI, `cancelGrace` drops it so follow-ups go through.
    @Test func cancelGraceUnblocksFollowUpWhenCancelNeverAnswers() async throws {
        let logs = Logs()
        defer { logs.remove() }
        let adapter = adapter(logs, cancelGrace: 0.25)
        defer { adapter.connection.shutdown() }
        var session = ChatSession(id: "chat:1", title: "One", provider: .antigravity)
        await send("Hello", in: &session, with: adapter)
        let request = ChatTurnRequest(history: [], message: ChatDraft(text: "wait stuck"), resumeSessionID: session.agentSessionID)
        let waiting = Task { for await event in adapter.stream(request) { _ = event } }
        for _ in 0..<40 where !logs.written.contains(where: { $0.contains("wait stuck") }) { try await Task.sleep(for: .milliseconds(50)) }
        try await Task.sleep(for: .milliseconds(100))
        waiting.cancel()
        for _ in 0..<40 where !logs.written.contains(where: { $0.contains("\"session/cancel\"") }) { try await Task.sleep(for: .milliseconds(50)) }
        await send("Unblocked", in: &session, with: adapter)
        #expect(session.messages.last?.text.hasSuffix("Unblocked") == true)
        #expect(session.run.lastFailure == nil)
        #expect(logs.launchCount == 1)
    }

    /// Closing a session drops it from the open-session cache so a later turn resumes it explicitly.
    @Test func closeSessionForcesResumeOnNextTurn() async throws {
        let logs = Logs()
        defer { logs.remove() }
        let adapter = adapter(logs)
        defer { adapter.connection.shutdown() }
        var session = ChatSession(id: "chat:1", title: "One", provider: .antigravity)
        await send("Hello", in: &session, with: adapter)
        let saved = try #require(session.agentSessionID)
        adapter.connection.close(session: saved)
        await send("Back after close", in: &session, with: adapter)
        #expect(logs.launchCount == 1)
        #expect(logs.written.contains { $0.contains("\"session/resume\"") && $0.contains(saved) })
        #expect(session.messages.last?.text.hasSuffix("Back after close") == true)
    }

    /// A message typed mid-reply goes into the running turn as another `session/prompt` (id 10 of
    /// the turn's block), and the turn ends once both prompts are answered.
    @Test func messageDuringReplySteersTheTurn() async throws {
        let logs = Logs()
        defer { logs.remove() }
        let adapter = adapter(logs)
        defer { adapter.connection.shutdown() }
        var session = ChatSession(id: "chat:1", title: "One", provider: .antigravity)
        let first = ChatDraft(text: "wait for more")
        session.send(first)
        let control = ChatTurnControl()
        #expect(!control.steer(ChatDraft(text: "too early")))
        let events = adapter.stream(ChatTurnRequest(history: [], message: first), control: control)
        var steered = false
        for await event in events {
            session.apply(event)
            if !steered, case .assistantTextDelta = event {
                let draft = ChatDraft(text: "Also say hi")
                #expect(control.steer(draft, help: HelpPassage(topicID: "04-tasks", topicTitle: "Tasks", heading: "Define a task", text: "Open tasks.json.")))
                session.steer(draft)
                steered = true
            }
        }
        #expect(steered)
        #expect(!control.steer(ChatDraft(text: "too late")))
        #expect(logs.written.contains { $0.contains("\"id\":10") && $0.contains("Also say hi") && $0.contains("Define a task") && $0.contains("Open tasks.json.") })
        #expect(session.messages.map(\.role) == [.user, .assistant, .user, .assistant])
        #expect(session.messages.last?.text.hasPrefix("Steered in ") == true)
        #expect(!session.isRunning && session.run.lastFailure == nil)
    }

    /// A crash fails the running turn; the next message starts a new process and resumes the
    /// chat by its saved ID. Shutdown ends the process.
    @Test func crashRestartsAndResumesThenShutdownStops() async throws {
        let logs = Logs()
        defer { logs.remove() }
        let adapter = adapter(logs)
        var session = ChatSession(id: "chat:1", title: "One", provider: .antigravity)
        await send("Hello", in: &session, with: adapter)
        let saved = try #require(session.agentSessionID)
        await send("crash now", in: &session, with: adapter)
        #expect(session.messages.last?.text.contains("stopped before finishing") == true)
        await send("Back?", in: &session, with: adapter)
        #expect(logs.launchCount == 2)
        #expect(session.agentSessionID == saved)
        #expect(logs.written.contains { $0.contains("\"session/resume\"") && $0.contains(saved) })
        #expect(session.messages.last?.text == "Reply 1 from \(adapter.connection.processIdentifier ?? 0) in \(saved): Back?")
        adapter.connection.shutdown()
        for _ in 0..<50 where adapter.connection.isRunning { try await Task.sleep(for: .milliseconds(50)) }
        #expect(!adapter.connection.isRunning)
    }

    @Test func idleTimeoutStopsIdleProcessAndNextTurnResumes() async throws {
        let logs = Logs()
        defer { logs.remove() }
        let adapter = adapter(logs, idleTimeout: 0.25)
        defer { adapter.connection.shutdown() }
        var session = ChatSession(id: "chat:1", title: "One", provider: .antigravity)
        await send("Hello", in: &session, with: adapter)
        let saved = try #require(session.agentSessionID)
        #expect(adapter.connection.isRunning)
        for _ in 0..<40 where adapter.connection.isRunning { try await Task.sleep(for: .milliseconds(50)) }
        #expect(!adapter.connection.isRunning)
        await send("Back after idle", in: &session, with: adapter)
        #expect(logs.launchCount == 2)
        #expect(logs.written.contains { $0.contains("\"session/resume\"") && $0.contains(saved) })
        #expect(session.messages.last?.text.hasSuffix("Back after idle") == true)
    }

    @Test func disablingIdleTimeoutKeepsSharedProcessAlive() async throws {
        let logs = Logs()
        defer { logs.remove() }
        let adapter = adapter(logs, idleTimeout: 0.25)
        defer { adapter.connection.shutdown() }
        var session = ChatSession(id: "chat:1", title: "One", provider: .antigravity)
        await send("Hello", in: &session, with: adapter)
        adapter.connection.updateIdleTimeout(nil)
        try await Task.sleep(for: .milliseconds(400))
        #expect(adapter.connection.isRunning)
        await send("Still alive", in: &session, with: adapter)
        #expect(logs.launchCount == 1)
    }
}
