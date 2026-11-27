import Foundation
import Testing
@testable import EditorCore

/// Claude's long-lived process per chat (PLAN step 19d) against `fake-claude-server.sh`, which
/// keeps one session and answers each message until stdin closes.
@Suite struct ClaudeSessionPoolTests {
    let folder = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/AgentSpike")

    struct Logs {
        let launches = FileManager.default.temporaryDirectory.appending(path: "claude-launch-\(UUID().uuidString).log")
        let stdin = FileManager.default.temporaryDirectory.appending(path: "claude-stdin-\(UUID().uuidString).log")
        /// Launches and exits in order (`launch <pid> <args>`, `exit <pid>`).
        var processLines: [String] { ((try? String(contentsOf: launches, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
        var launchLines: [String] { processLines.filter { $0.hasPrefix("launch ") } }
        var written: [String] { ((try? String(contentsOf: stdin, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
        func remove() { for url in [launches, stdin] { try? FileManager.default.removeItem(at: url) } }
    }

    func adapter(_ logs: Logs, model: String? = nil, sessions: ClaudeSessionPool? = nil) -> ClaudeChatAdapter {
        ClaudeChatAdapter(executable: folder.appending(path: "fake-claude-server.sh").path, workingDirectory: folder, model: model,
                          environment: { ["FAKE_CLAUDE_LAUNCH_LOG": logs.launches.path, "FAKE_CLAUDE_STDIN_LOG": logs.stdin.path,
                                          "PATH": "/usr/bin:/bin"] },
                          sessions: sessions)
    }

    func send(_ text: String, in session: inout ChatSession, with adapter: ClaudeChatAdapter,
              decision: AgentApprovalDecision = .approveOnce) async {
        let draft = ChatDraft(text: text)
        let request = ChatTurnRequest(history: session.messages, message: draft, resumeSessionID: session.agentSessionID)
        session.send(draft)
        let control = ChatTurnControl()
        for await event in adapter.stream(request, control: control) {
            if case let .approvalRequested(approval) = event { #expect(control.answer(approval.id, decision)) }
            session.apply(event)
        }
    }

    @Test func followUpGoesToTheSameProcess() async {
        let logs = Logs()
        defer { logs.remove() }
        let adapter = adapter(logs)
        defer { adapter.sessions.shutdown() }
        var chat = ChatSession(id: "chat:1", title: "One", provider: .claude)
        await send("Hello", in: &chat, with: adapter)
        let session = chat.agentSessionID
        await send("Again", in: &chat, with: adapter)
        #expect(adapter.sessions.launchCount == 1 && logs.launchLines.count == 1)
        #expect(logs.launchLines.first?.contains("--resume") == false)
        #expect(logs.written.filter { $0.contains("\"subtype\":\"initialize\"") }.count == 1)
        #expect(logs.written.filter { $0.contains("\"type\":\"user\"") }.count == 2)
        #expect(chat.messages.last?.text.hasPrefix("Reply 2 from") == true && chat.agentSessionID == session)
        #expect(!chat.isRunning && chat.run.badge != .failed)
    }

    @Test func crashRestartsWithResume() async {
        let logs = Logs()
        defer { logs.remove() }
        let adapter = adapter(logs)
        defer { adapter.sessions.shutdown() }
        var chat = ChatSession(id: "chat:1", title: "One", provider: .claude)
        await send("Hello", in: &chat, with: adapter)
        let session = chat.agentSessionID ?? ""
        await send("crash now", in: &chat, with: adapter)
        #expect(chat.messages.last?.text.contains("exited with status 1") == true)
        await send("Back again", in: &chat, with: adapter)
        #expect(logs.launchLines.count == 2)
        #expect(logs.launchLines.last?.contains("--resume \(session)") == true)
        #expect(chat.messages.last?.text.contains("Reply 1 from") == true && chat.messages.last?.text.contains("in \(session):") == true)
    }

    @Test func stopEndsOnlyThatChatsProcess() async throws {
        let logs = Logs()
        defer { logs.remove() }
        let adapter = adapter(logs)
        defer { adapter.sessions.shutdown() }
        var first = ChatSession(id: "chat:1", title: "One", provider: .claude)
        var second = ChatSession(id: "chat:2", title: "Two", provider: .claude)
        await send("Hello", in: &first, with: adapter)
        await send("Hello", in: &second, with: adapter)
        let firstSession = try #require(first.agentSessionID)
        let secondSession = try #require(second.agentSessionID)
        #expect(firstSession != secondSession && adapter.sessions.launchCount == 2)
        let secondPID = adapter.sessions.processIdentifier(session: secondSession)

        let stream = adapter.stream(ChatTurnRequest(history: [], message: ChatDraft(text: "wait here"), resumeSessionID: firstSession))
        let consumer = Task { () -> [AgentEvent] in
            var events: [AgentEvent] = []
            for await event in stream { events.append(event) }
            return events
        }
        try await Task.sleep(for: .milliseconds(500))
        consumer.cancel()
        let events = await consumer.value
        #expect(events.contains { if case .assistantTextDelta = $0 { true } else { false } })
        try await Task.sleep(for: .milliseconds(200))
        #expect(adapter.sessions.processIdentifier(session: firstSession) == nil)

        await send("Still here", in: &second, with: adapter)
        #expect(second.messages.last?.text.hasPrefix("Reply 2 from") == true)
        #expect(adapter.sessions.processIdentifier(session: secondSession) == secondPID && adapter.sessions.launchCount == 2)
        await send("Back", in: &first, with: adapter)
        #expect(adapter.sessions.launchCount == 3 && logs.launchLines.last?.contains("--resume \(firstSession)") == true)
    }

    @Test func approvalsGoToTheChatsProcess() async {
        let logs = Logs()
        defer { logs.remove() }
        let adapter = adapter(logs)
        defer { adapter.sessions.shutdown() }
        var chat = ChatSession(id: "chat:1", title: "One", provider: .claude)
        await send("Hello", in: &chat, with: adapter)
        await send("ask first", in: &chat, with: adapter, decision: .deny)
        #expect(logs.written.last?.contains("\"behavior\":\"deny\"") == true)
        #expect(chat.messages.last?.text == "Answered deny.")
        #expect(adapter.sessions.launchCount == 1 && !chat.isRunning)
    }

    /// Collects a turn's events in a task, for turns that run while the test does something else.
    func background(_ adapter: ClaudeChatAdapter, _ text: String, session: String?) -> Task<[AgentEvent], Never> {
        let stream = adapter.stream(ChatTurnRequest(history: [], message: ChatDraft(text: text), resumeSessionID: session))
        return Task {
            var events: [AgentEvent] = []
            for await event in stream { events.append(event) }
            return events
        }
    }

    func stopped(_ events: [AgentEvent]) -> Bool {
        events.contains { if case .cancelled = $0 { true } else { false } }
    }

    /// A busy session moved to a new process: the old turn ends as stopped, and the new
    /// process starts only after the old one has exited.
    @Test func replacedBusyTurnEndsAndTheNextWaitsForTheExit() async throws {
        let logs = Logs()
        defer { logs.remove() }
        let pool = ClaudeSessionPool(spec: .claude(executable: folder.appending(path: "fake-claude-server.sh").path), workingDirectory: folder,
                                     environment: { ["FAKE_CLAUDE_LAUNCH_LOG": logs.launches.path, "PATH": "/usr/bin:/bin"] })
        defer { pool.shutdown() }
        var chat = ChatSession(id: "chat:1", title: "One", provider: .claude)
        await send("Hello", in: &chat, with: adapter(logs, sessions: pool))
        let session = try #require(chat.agentSessionID)
        let oldPID = try #require(pool.processIdentifier(session: session))
        let busy = background(adapter(logs, sessions: pool), "wait here", session: session)
        try await Task.sleep(for: .milliseconds(300))
        await send("Again", in: &chat, with: adapter(logs, model: "opus", sessions: pool))
        #expect(stopped(await busy.value))
        #expect(chat.messages.last?.text.contains("in \(session):") == true && chat.messages.last?.text.hasSuffix("Again") == true)
        let lines = logs.processLines
        let exit = try #require(lines.firstIndex(of: "exit \(oldPID)"))
        let relaunch = try #require(lines.lastIndex { $0.hasPrefix("launch ") })
        #expect(exit < relaunch && lines[relaunch].contains("--resume \(session)"))
    }

    /// Stop, then a message at once: the new process waits for the stopped one to exit.
    @Test func sendRightAfterStopWaitsForTheExit() async throws {
        let logs = Logs()
        defer { logs.remove() }
        let adapter = adapter(logs)
        defer { adapter.sessions.shutdown() }
        var chat = ChatSession(id: "chat:1", title: "One", provider: .claude)
        await send("Hello", in: &chat, with: adapter)
        let session = try #require(chat.agentSessionID)
        let oldPID = try #require(adapter.sessions.processIdentifier(session: session))
        let running = background(adapter, "wait here", session: session)
        try await Task.sleep(for: .milliseconds(300))
        running.cancel()
        _ = await running.value
        await send("Back", in: &chat, with: adapter)
        #expect(chat.messages.last?.text.contains("in \(session):") == true && chat.messages.last?.text.hasSuffix("Back") == true)
        let lines = logs.processLines
        let exit = try #require(lines.firstIndex(of: "exit \(oldPID)"))
        #expect(exit < (lines.lastIndex { $0.hasPrefix("launch ") } ?? 0))
    }

    /// Removing a chat ends its process even while a reply runs, and that reply ends as stopped.
    @Test func closeEndsARunningTurn() async throws {
        let logs = Logs()
        defer { logs.remove() }
        let adapter = adapter(logs)
        defer { adapter.sessions.shutdown() }
        var chat = ChatSession(id: "chat:1", title: "One", provider: .claude)
        await send("Hello", in: &chat, with: adapter)
        let session = try #require(chat.agentSessionID)
        let pid = try #require(adapter.sessions.processIdentifier(session: session))
        let running = background(adapter, "wait here", session: session)
        try await Task.sleep(for: .milliseconds(300))
        adapter.sessions.close(session: session)
        #expect(stopped(await running.value))
        try await Task.sleep(for: .milliseconds(300))
        #expect(adapter.sessions.processIdentifier(session: session) == nil && logs.processLines.contains("exit \(pid)"))
    }

    /// An idle process that died before the message reached it is resumed with that message.
    @Test func messageToAProcessThatDiedIsResent() async throws {
        let logs = Logs()
        defer { logs.remove() }
        let adapter = adapter(logs)
        defer { adapter.sessions.shutdown() }
        var chat = ChatSession(id: "chat:1", title: "One", provider: .claude)
        await send("Hello then exit next", in: &chat, with: adapter)
        let session = try #require(chat.agentSessionID)
        await send("Again", in: &chat, with: adapter)
        #expect(chat.messages.last?.text.hasPrefix("Reply 1 from") == true && chat.messages.last?.text.contains("in \(session):") == true && chat.messages.last?.text.hasSuffix("Again") == true)
        #expect(adapter.sessions.launchCount == 2 && logs.launchLines.last?.contains("--resume \(session)") == true)
        #expect(chat.run.badge != .failed)
    }

    @Test func otherLaunchOptionsMoveTheSessionToANewProcess() async {
        let logs = Logs()
        defer { logs.remove() }
        let pool = ClaudeSessionPool(spec: .claude(executable: folder.appending(path: "fake-claude-server.sh").path), workingDirectory: folder,
                                     environment: { ["FAKE_CLAUDE_LAUNCH_LOG": logs.launches.path, "PATH": "/usr/bin:/bin"] })
        defer { pool.shutdown() }
        var chat = ChatSession(id: "chat:1", title: "One", provider: .claude)
        await send("Hello", in: &chat, with: adapter(logs, sessions: pool))
        let session = chat.agentSessionID ?? ""
        await send("Again", in: &chat, with: adapter(logs, model: "opus", sessions: pool))
        #expect(pool.launchCount == 2)
        #expect(logs.launchLines.last?.contains("--model opus") == true && logs.launchLines.last?.contains("--resume \(session)") == true)
        #expect(chat.messages.last?.text.contains("in \(session):") == true)
    }
}
