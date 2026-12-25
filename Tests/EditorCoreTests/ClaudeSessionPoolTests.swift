import Foundation
import Testing
@testable import EditorCore
@testable import PreAgents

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

    func adapter(_ logs: Logs, model: String? = nil, effort: String? = nil, sessions: ClaudeSessionPool? = nil) -> ClaudeChatAdapter {
        ClaudeChatAdapter(executable: folder.appending(path: "fake-claude-server.sh").path, workingDirectory: folder, model: model, effort: effort,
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

    /// Stop sends `interrupt` and keeps the process; the other chat is untouched, and the
    /// stopped chat's next message goes to the same process without the stopped turn's late output.
    @Test func stopInterruptsAndKeepsTheProcess() async throws {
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
        let firstPID = adapter.sessions.processIdentifier(session: firstSession)
        let secondPID = adapter.sessions.processIdentifier(session: secondSession)

        let running = background(adapter, "wait here", session: firstSession)
        try await Task.sleep(for: .milliseconds(300))
        running.cancel()
        #expect(await running.value.contains { if case .assistantTextDelta = $0 { true } else { false } })
        // Sent at once: it must wait for the stopped turn's result, or "Late from" would land in it.
        await send("Back", in: &first, with: adapter)
        #expect(logs.written.contains { $0.contains("\"subtype\":\"interrupt\"") })
        #expect(first.messages.last?.text.hasPrefix("Reply 3 from") == true && first.messages.last?.text.hasSuffix("Back") == true)
        #expect(!first.messages.contains { $0.text.contains("Late from") })
        #expect(adapter.sessions.processIdentifier(session: firstSession) == firstPID && adapter.sessions.launchCount == 2)

        await send("Still here", in: &second, with: adapter)
        #expect(second.messages.last?.text.hasPrefix("Reply 2 from") == true)
        #expect(adapter.sessions.processIdentifier(session: secondSession) == secondPID && adapter.sessions.launchCount == 2)
    }

    /// Claude reporting back after a background command is a new turn the chat can claim, and the
    /// idle timeout waits for the background work.
    @Test func selfStartedTurnIsClaimed() async throws {
        let logs = Logs()
        defer { logs.remove() }
        let adapter = adapter(logs)
        defer { adapter.sessions.shutdown() }
        adapter.sessions.updateIdleTimeout(1)
        let (started, continuation) = AsyncStream<String>.makeStream()
        adapter.sessions.onSelfStartedTurn = { continuation.yield($0) }
        var chat = ChatSession(id: "chat:1", title: "One", provider: .claude)
        await send("background then ask", in: &chat, with: adapter)
        #expect(chat.messages.last?.text == "Started." && !chat.isRunning)
        let session = try #require(await started.first { _ in true })
        #expect(session == chat.agentSessionID)
        let control = ChatTurnControl()
        chat.run.apply(.turnStarted(turnID: nil))
        for await event in adapter.selfStartedStream(session: session, control: control) {
            if case let .approvalRequested(approval) = event { #expect(control.answer(approval.id, .approveOnce)) }
            chat.apply(event)
        }
        #expect(chat.messages.last?.text == "Answered allow." && !chat.isRunning)
        #expect(adapter.sessions.launchCount == 1 && !adapter.sessions.hasUnclaimedTurn(session: session))
    }

    /// A message sent before the chat claims Claude's own turn gets that turn's output, then its reply.
    @Test func messageDuringSelfStartedTurnRunsAfterIt() async throws {
        let logs = Logs()
        defer { logs.remove() }
        let adapter = adapter(logs)
        defer { adapter.sessions.shutdown() }
        let (started, continuation) = AsyncStream<String>.makeStream()
        adapter.sessions.onSelfStartedTurn = { continuation.yield($0) }
        var chat = ChatSession(id: "chat:1", title: "One", provider: .claude)
        await send("background", in: &chat, with: adapter)
        _ = await started.first { _ in true }
        await send("Hello", in: &chat, with: adapter)
        #expect(chat.messages.suffix(2).first?.text.hasPrefix("Background done") == true)
        #expect(chat.messages.last?.text.hasPrefix("Reply 2 from") == true && !chat.isRunning)
        #expect(adapter.sessions.launchCount == 1)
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

    /// An interrupt that never ends the turn: after the grace period the process is ended, and
    /// the message sent meanwhile resumes in a new one once the old has exited.
    @Test func unansweredInterruptEndsTheProcess() async throws {
        let logs = Logs()
        defer { logs.remove() }
        let pool = ClaudeSessionPool(spec: .claude(executable: folder.appending(path: "fake-claude-server.sh").path), workingDirectory: folder,
                                     environment: { ["FAKE_CLAUDE_LAUNCH_LOG": logs.launches.path, "FAKE_CLAUDE_IGNORE_INTERRUPT": "1",
                                                     "PATH": "/usr/bin:/bin"] },
                                     interruptGrace: 0.3)
        defer { pool.shutdown() }
        let adapter = adapter(logs, sessions: pool)
        var chat = ChatSession(id: "chat:1", title: "One", provider: .claude)
        await send("Hello", in: &chat, with: adapter)
        let session = try #require(chat.agentSessionID)
        let oldPID = try #require(pool.processIdentifier(session: session))
        let running = background(adapter, "wait here", session: session)
        try await Task.sleep(for: .milliseconds(300))
        running.cancel()
        _ = await running.value
        await send("Back", in: &chat, with: adapter)
        #expect(chat.messages.last?.text.contains("in \(session):") == true && chat.messages.last?.text.hasSuffix("Back") == true)
        let lines = logs.processLines
        let exit = try #require(lines.firstIndex(of: "exit \(oldPID)"))
        let relaunch = try #require(lines.lastIndex { $0.hasPrefix("launch ") })
        #expect(exit < relaunch && lines[relaunch].contains("--resume \(session)") && pool.launchCount == 2)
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

    func pool(_ logs: Logs, _ extra: [String: String] = [:], grace: TimeInterval = 5) -> ClaudeSessionPool {
        let environment = ["FAKE_CLAUDE_LAUNCH_LOG": logs.launches.path, "FAKE_CLAUDE_STDIN_LOG": logs.stdin.path, "PATH": "/usr/bin:/bin"]
            .merging(extra) { $1 }
        return ClaudeSessionPool(spec: .claude(executable: folder.appending(path: "fake-claude-server.sh").path), workingDirectory: folder,
                                 environment: { environment }, interruptGrace: grace)
    }

    /// Stop before `system init`: the process has no session to be found by, so it ends.
    @Test func stopBeforeTheSessionIsKnownEndsTheProcess() async throws {
        let logs = Logs()
        defer { logs.remove() }
        let pool = pool(logs)
        defer { pool.shutdown() }
        let running = background(adapter(logs, sessions: pool), "slow start", session: nil)
        try await Task.sleep(for: .milliseconds(300))
        running.cancel()
        _ = await running.value
        // The fake runs its exit trap once its one-second `sleep` ends.
        try await Task.sleep(for: .milliseconds(1500))
        let pid = try #require(logs.launchLines.first?.split(separator: " ").dropFirst().first.map(String.init))
        #expect(logs.processLines.contains("exit \(pid)"))
        #expect(!logs.written.contains { $0.contains("\"subtype\":\"interrupt\"") })
    }

    /// Stop while an approval card waits: it's denied before the interrupt, and the next
    /// message goes to the same process once the stopped turn's result is in.
    @Test func stopDeniesTheOpenApprovalFirst() async throws {
        let logs = Logs()
        defer { logs.remove() }
        let adapter = adapter(logs)
        defer { adapter.sessions.shutdown() }
        var chat = ChatSession(id: "chat:1", title: "One", provider: .claude)
        await send("Hello", in: &chat, with: adapter)
        let session = try #require(chat.agentSessionID)
        let running = background(adapter, "ask first", session: session)
        try await Task.sleep(for: .milliseconds(300))
        running.cancel()
        let events = await running.value
        #expect(events.contains { if case .approvalRequested = $0 { true } else { false } })
        await send("Back", in: &chat, with: adapter)
        let written = logs.written
        let deny = try #require(written.firstIndex { $0.contains("\"behavior\":\"deny\"") && $0.contains("perm-2") })
        let interrupt = try #require(written.firstIndex { $0.contains("\"subtype\":\"interrupt\"") })
        #expect(deny < interrupt)
        #expect(chat.messages.last?.text.hasPrefix("Reply 3 from") == true && chat.messages.last?.text.hasSuffix("Back") == true)
        #expect(!chat.messages.contains { $0.text.contains("Answered") } && adapter.sessions.launchCount == 1)
    }

    /// Claude's response to the interrupt restarts the deadline, so a turn that takes a while
    /// to wind down after acknowledging keeps its process.
    @Test func interruptResponseRestartsTheDeadline() async throws {
        let logs = Logs()
        defer { logs.remove() }
        let pool = pool(logs, ["FAKE_CLAUDE_INTERRUPT_DELAY": "0.25"], grace: 0.4)
        defer { pool.shutdown() }
        let adapter = adapter(logs, sessions: pool)
        var chat = ChatSession(id: "chat:1", title: "One", provider: .claude)
        await send("Hello", in: &chat, with: adapter)
        let session = try #require(chat.agentSessionID)
        let running = background(adapter, "wait here", session: session)
        try await Task.sleep(for: .milliseconds(300))
        running.cancel()
        _ = await running.value
        // Response at 0.25 s, result at 0.5 s: past the first 0.4 s deadline, within the restarted one.
        await send("Back", in: &chat, with: adapter)
        #expect(pool.launchCount == 1 && chat.messages.last?.text.hasPrefix("Reply 3 from") == true)
    }

    /// Live 2.1.329 through Pre (2026-11-27): one process, four messages, Stop on the third.
    /// The interrupt's response comes first, then the stopped turn's last output and its
    /// `result` (`error_during_execution`), which is the first `result` after the interrupt.
    @Test func liveInterruptShapeMatchesWhatThePoolWaitsFor() throws {
        let lines = try String(contentsOf: folder.appending(path: "claude-live-persistent-stop.jsonl"), encoding: .utf8)
            .split(separator: "\n").map(String.init)
        let stdin = try String(contentsOf: folder.appending(path: "claude-live-persistent-stop.stdin"), encoding: .utf8)
        #expect(stdin.contains("\"subtype\":\"interrupt\"") && stdin.components(separatedBy: "\"type\":\"user\"").count == 5)
        func type(_ line: String) -> String? { AgentJSON.parseObject(line).flatMap { AgentJSON.string($0, "type") } }
        let ack = try #require(lines.firstIndex { $0.contains("\"request_id\":\"pre-stop-3\"") && $0.contains("control_response") })
        let result = try #require(lines[ack...].firstIndex { type($0) == "result" })
        #expect(lines[result].contains("\"subtype\":\"error_during_execution\""))
        #expect(lines[ack..<result].contains { $0.contains("[Request interrupted by user]") })
        // `system init` repeats for every message on the same process.
        #expect(lines.filter { $0.contains("\"subtype\":\"init\"") }.count == 4)
        #expect(lines.last { type($0) == "result" }?.contains("\"result\":\"Done") == true)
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
        await send("Again", in: &chat, with: adapter(logs, effort: "high", sessions: pool))
        #expect(pool.launchCount == 2)
        #expect(logs.launchLines.last?.contains("--effort high") == true && logs.launchLines.last?.contains("--resume \(session)") == true)
        #expect(chat.messages.last?.text.contains("in \(session):") == true)
    }

    /// A new model goes to the running process, so its background work goes on; when Claude
    /// refuses, the session moves to a new process.
    @Test(arguments: [false, true]) func modelSwitchKeepsTheProcessUnlessRefused(refused: Bool) async {
        let logs = Logs()
        defer { logs.remove() }
        var environment = ["FAKE_CLAUDE_LAUNCH_LOG": logs.launches.path, "FAKE_CLAUDE_STDIN_LOG": logs.stdin.path, "PATH": "/usr/bin:/bin"]
        if refused { environment["FAKE_CLAUDE_REFUSE_SWITCH"] = "1" }
        let pool = ClaudeSessionPool(spec: .claude(executable: folder.appending(path: "fake-claude-server.sh").path), workingDirectory: folder,
                                     environment: { [environment] in environment })
        defer { pool.shutdown() }
        var chat = ChatSession(id: "chat:1", title: "One", provider: .claude)
        await send("background", in: &chat, with: adapter(logs, sessions: pool))
        let session = chat.agentSessionID ?? ""
        #expect(pool.backgroundTasks(session: session) == ["Sleep"])
        await send("Again", in: &chat, with: adapter(logs, model: "opus", sessions: pool))
        #expect(logs.written.contains { $0.contains("\"subtype\":\"set_model\"") && $0.contains("\"opus\"") })
        #expect(chat.messages.last?.text.hasPrefix(refused ? "Reply 1 from" : "Reply 2 from") == true && !chat.isRunning)
        #expect(pool.launchCount == (refused ? 2 : 1))
        #expect(pool.backgroundTasks(session: session) == (refused ? [] : ["Sleep"]))
        // Leaving the model to Claude, or Full Access, still needs a new process.
        var full = ClaudeLaunchOptions(model: "opus", permissionMode: .bypassPermissions, resumeSessionID: session)
        #expect(pool.needsRelaunch(full))
        full.permissionMode = .acceptEdits
        #expect(!pool.needsRelaunch(full))
    }

    @Test func idleTimeoutStopsIdleProcessAndNextTurnResumes() async throws {
        let logs = Logs()
        defer { logs.remove() }
        let pool = ClaudeSessionPool(
            spec: .claude(executable: folder.appending(path: "fake-claude-server.sh").path),
            workingDirectory: folder,
            environment: { ["FAKE_CLAUDE_LAUNCH_LOG": logs.launches.path, "PATH": "/usr/bin:/bin"] },
            idleTimeout: 0.25
        )
        defer { pool.shutdown() }
        let adapter = adapter(logs, sessions: pool)
        var chat = ChatSession(id: "chat:1", title: "One", provider: .claude)
        await send("Hello", in: &chat, with: adapter)
        let session = try #require(chat.agentSessionID)
        #expect(pool.processIdentifier(session: session) != nil)
        for _ in 0..<40 where pool.processIdentifier(session: session) != nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(pool.processIdentifier(session: session) == nil)
        await send("Back after idle", in: &chat, with: adapter)
        #expect(pool.launchCount == 2)
        #expect(logs.launchLines.last?.contains("--resume \(session)") == true)
        #expect(chat.messages.last?.text.hasSuffix("Back after idle") == true)
    }

    @Test func disablingIdleTimeoutKeepsIdleProcessAlive() async throws {
        let logs = Logs()
        defer { logs.remove() }
        let pool = ClaudeSessionPool(
            spec: .claude(executable: folder.appending(path: "fake-claude-server.sh").path),
            workingDirectory: folder,
            environment: { ["FAKE_CLAUDE_LAUNCH_LOG": logs.launches.path, "PATH": "/usr/bin:/bin"] },
            idleTimeout: 0.25
        )
        defer { pool.shutdown() }
        let adapter = adapter(logs, sessions: pool)
        var chat = ChatSession(id: "chat:1", title: "One", provider: .claude)
        await send("Hello", in: &chat, with: adapter)
        let session = try #require(chat.agentSessionID)
        let firstPID = try #require(pool.processIdentifier(session: session))
        pool.updateIdleTimeout(nil)
        try await Task.sleep(for: .milliseconds(400))
        #expect(pool.processIdentifier(session: session) == firstPID)
        await send("Still here", in: &chat, with: adapter)
        #expect(pool.launchCount == 1)
        #expect(chat.messages.last?.text.hasSuffix("Still here") == true)
    }
}
