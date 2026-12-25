@testable import EditorCore
@testable import PreAgents
import Foundation
import PreExecution
import PreHostClient
import Testing

/// Opt-in live check of chats on a host (`PRE_LIVE_HOSTS=1`, `PRE_LIVE_ALIAS`: an SSH alias) with
/// `fake-claude-server.sh`, found on the host through a temporary host profile: approval across a
/// lost connection, Stop, a follow-up, an edit held and kept, and a plan proposal through
/// `pre-server mcp`. Removes everything it made.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["PRE_LIVE_HOSTS"] == "1"), .timeLimit(.minutes(2)))
struct LiveRemoteChat {
    @Test func liveChatOnAHost() async throws {
        let alias = ProcessInfo.processInfo.environment["PRE_LIVE_ALIAS"] ?? "nuc"
        let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let artifacts = try ServerArtifacts(folder: tests.deletingLastPathComponent().deletingLastPathComponent().appending(path: "build/server"))
        let scratch = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: "pre-live-chat-" + UUID().uuidString.prefix(8).lowercased())
        let name = scratch.lastPathComponent
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let destination = SSHDestination(address: .alias(alias), knownHosts: .system(trusted: scratch.path + "/known"))
        func remote(_ command: String, stdin: Data? = nil) async throws -> String {
            let out = await ProcessRunner.shared.run(ProcessRequest(executable: "/usr/bin/ssh", arguments: destination.arguments(running: command), stdin: stdin), timeout: 30)
            guard out.outcome.isSuccess else { throw GitSnapshot.Failure.git(out.stderrText + out.stdoutText) }
            return out.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let repo = scratch.appending(path: "src")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try await GitTransfer.initialize(repo)
        func write(_ text: String, _ file: String) throws { try Data(text.utf8).write(to: repo.appending(path: file)) }
        try write("one\ntwo\nthree\n", "notes.txt")

        let workspace = Identity<Workspace>(), hostID = UUID()
        let host = ExecutionHostProfile(id: hostID, name: alias, address: .alias(alias))
        let open = { try await HostConnection.open(destination, artifacts: artifacts, workspace: workspace) }
        var connection = try await open()
        let home = try await remote("mkdir -p \"$HOME/\(name)-bin\" && echo \"$HOME\"")
        let bin = home + "/" + name + "-bin"
        _ = try await remote("cat > '\(bin)/fake-claude-server.sh' && chmod 755 '\(bin)/fake-claude-server.sh'",
                             stdin: Data(contentsOf: tests.appending(path: "Fixtures/AgentSpike/fake-claude-server.sh")))
        let before = try await connection.agentProfiles()
        var after = before
        after.append(HostAgentProfile(name: name, environment: ["PATH": bin + ":/usr/bin:/bin", "FAKE_CLAUDE_LAUNCH_LOG": bin + "/launches",
                                                                "FAKE_CLAUDE_STDIN_LOG": bin + "/stdin"]))
        after = try await connection.saveAgentProfiles(after, replacing: before)
        let account = AgentAccountBinding.host(hostID, profile: name)
        var projectCleanup = "true", sessions: Set<String> = []

        func sync() async throws -> SyncedFolder {
            let preview = try await GitTransfer.preview(workspace: repo)
            let baseline = try await GitTransfer.capture(preview, untracked: preview.untracked)
            projectCleanup = try await connection.send(baseline, folder: "~/" + name, root: repo).project.cleanup
            return try await connection.syncFolder(host: hostID, to: baseline)
        }
        func until(_ what: String, _ done: () -> Bool) async throws {
            for _ in 0..<750 { if done() { return }; try await Task.sleep(for: .milliseconds(20)) }
            Issue.record("timed out: \(what)")
            throw CancellationError()
        }
        final class Turn { var text = "", session: String?, approvals: [AgentApprovalRequest] = [], isOver = false, cursor = 0, events: [AgentEvent] = [] }
        func follow(_ record: HostTaskRecord, _ permission: AgentPermissionLevel = .ask, continuing saved: Turn? = nil) -> (Turn, RemoteChat, ChatTurnControl) {
            let turn = Turn()
            let chat = RemoteChat(RemoteTask(record, initial: nil, after: saved?.cursor ?? 0, open: open), account: account, session: saved?.session,
                                  approvals: saved?.approvals ?? [])
            let control = ChatTurnControl(permission: permission, skills: [], account: account)
            chat.attach(to: control)
            Task {
                for await event in chat.events {
                    turn.cursor = chat.takeCursor()
                    turn.events.append(event)
                    switch event {
                    case .assistantTextDelta(_, let more): turn.text += more
                    case .sessionStarted(let id, _, _): turn.session = id; sessions.insert(id)
                    case .approvalRequested(let request): turn.approvals.append(request)
                    case .approvalResolved(let id): turn.approvals.removeAll { $0.id == id }
                    case .failed(_, let message): turn.text += "FAILED " + message
                    default: break
                    }
                }
                turn.isOver = true
            }
            chat.run.attach()
            return (turn, chat, control)
        }
        func start(_ text: String, _ permission: AgentPermissionLevel = .ask, in folder: SyncedFolder, resume: String? = nil, plan: UUID? = nil) async throws -> HostTaskRecord {
            let request = ChatTurnRequest(history: [], message: ChatDraft(text: text, permission: permission), resumeSessionID: resume)
            return try await RemoteChat.start(HostChatTurn(provider: .claude, executable: "fake-claude-server.sh", request: request, planSession: plan),
                                              in: folder.worktree, path: folder.path, account: account, host: host, over: connection)
        }

        func cleanup() async throws {
            connection.close()
            let line = try await open()
            for session in sessions { _ = try? await line.call(.closeChat(session: session)) }
            _ = try? await line.saveAgentProfiles(before, replacing: after)
            line.close()
            _ = try await remote(projectCleanup + "; rm -rf '\(bin)'")
        }
        do {
            var folder = try await sync()
            // An approval outlives the connection; it's asked once and answered once.
            let record = try await start("ask me", in: folder)
            let (first, chat, _) = follow(record)
            try await until("asked") { !first.approvals.isEmpty }
            chat.run.detach()
            connection.close()
            connection = try await open()
            let (again, _, control) = follow(record, continuing: first)
            let id = try #require(first.approvals.first?.id)
            try await until("reconnected") { control.answer(id, .approveOnce) }
            try await until("answered") { again.isOver }
            #expect(again.text == "Answered allow." && !again.events.contains { if case .approvalRequested = $0 { true } else { false } })
            #expect(try await remote("grep -c '\"type\":\"user\"' '\(bin)/stdin'") == "1")
            let session = try #require(first.session)

            // Stop, then a follow-up in the same session and process.
            let (waiting, stopping, _) = follow(try await start("wait", in: folder, resume: session))
            try await until("waiting") { waiting.text.contains("Waiting") }
            #expect(await stopping.run.stop() == nil)
            try await until("stopped") { waiting.isOver }
            let (hello, _, _) = follow(try await start("hello", in: folder, resume: session))
            try await until("replied") { hello.isOver }
            #expect(hello.text.hasPrefix("Reply 3 from"), "\(hello.text)")
            #expect(try await remote("grep -c '^launch' '\(bin)/launches'") == "1")

            // An editing turn: its files stay after the next sync.
            let (edits, _, _) = follow(try await start("edit files", .acceptEdits, in: folder), .acceptEdits)
            try await until("edited") { edits.isOver }
            try write("local\n", "local.txt")
            folder = try await sync()
            #expect(Set(folder.hostPaths) == ["notes.txt", "docs/summary.md", "config.txt"] && !folder.isPaused)
            #expect(try await remote("cat '\(folder.path)/local.txt' && sed -n 3p '\(folder.path)/notes.txt'") == "local\nline 3 (edited by the agent)")

            // Its plan tools answer here, as a proposal for review.
            let store = PlanStore(workspace: repo)
            try store.createPlan(goal: "Ship")
            try store.apply(.addStep(title: "Try it"))
            let plan = try RemotePlanSession(workspace: repo, chatID: "chat:live", agent: "claude")
            let token = UUID()
            try await plan.grant(token, on: connection)
            let (proposing, _, _) = follow(try await start("plan_submit step 1 is finished", .plan, in: folder, plan: token), .plan)
            try await until("proposed") { proposing.isOver }
            #expect(try FileManager.default.contentsOfDirectory(atPath: repo.path + "/.pre/plan-local/proposals").count == 1, "\(proposing.text)")
            print("[CHAT] \(alias): \(proposing.text.prefix(200))")
        } catch {
            try await cleanup()
            throw error
        }
        try await cleanup()
        #expect(try await remote("ls -d \"$HOME/\(name)\"* 2>/dev/null | wc -l | tr -d ' '") == "0")
    }
}
