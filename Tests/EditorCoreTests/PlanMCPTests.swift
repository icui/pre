import Foundation
import Testing
@testable import EditorCore
@testable import PreAgents

@Suite struct PlanMCPTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private let t1 = Date(timeIntervalSince1970: 1_800_000_100)
    private let t2 = Date(timeIntervalSince1970: 1_800_000_200)

    /// A workspace with a plan holding step `1` ("Build it").
    private func workspace() throws -> URL {
        let dir = FileNode.canonical(FileManager.default.temporaryDirectory
            .appending(path: "pre-mcp-\(UUID().uuidString)", directoryHint: .isDirectory))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = PlanStore(workspace: dir)
        try store.createPlan(goal: "Ship", at: t0)
        try store.apply(.addStep(title: "Build it"), at: t0)
        return dir
    }

    private func server(_ dir: URL, _ mode: PlanMCPServer.Mode, at now: Date) -> PlanMCPServer {
        PlanMCPServer(configuration: .init(workspace: dir, mode: mode, chatID: "chat-1", agent: "claude"), now: { now })
    }

    private func reply(_ server: PlanMCPServer, _ request: [String: Any]) throws -> [String: Any] {
        let line = String(decoding: try JSONSerialization.data(withJSONObject: request), as: UTF8.self)
        let data = try #require(server.handle(line: line))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func call(_ server: PlanMCPServer, _ name: String, _ arguments: [String: Any]) throws -> (String, Bool) {
        let response = try reply(server, ["jsonrpc": "2.0", "id": 7, "method": "tools/call",
                                          "params": ["name": name, "arguments": arguments]])
        let result = try #require(response["result"] as? [String: Any])
        let content = try #require(result["content"] as? [[String: Any]])
        return (content.first?["text"] as? String ?? "", result["isError"] as? Bool ?? false)
    }

    private let doneAndLog: [String: Any] = ["summary": "Finish 1", "operations": [
        ["op": "setStepStatus", "id": "1", "status": "done"],
        ["op": "addLogEntry", "title": "Built it", "stepIDs": ["1"], "date": "2027-01-15"]
    ]]

    @MainActor @Test func remotePlanIsPinnedAndProposalOnly() throws {
        let dir = try workspace()
        defer { try? FileManager.default.removeItem(at: dir) }
        let session = try RemotePlanSession(workspace: dir, chatID: "origin", agent: "remote")
        let read = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"plan_summary"}}"#
        let summary = try #require(session.handle(read))
        #expect(String(decoding: summary, as: UTF8.self).contains("Build it"))
        func submit(_ id: Int, step: Int = 1) -> String {
            #"{"jsonrpc":"2.0","id":\#(id),"method":"tools/call","params":{"name":"plan_submit","arguments":{"mode":"direct","chatID":"spoof","operations":[{"op":"setStepStatus","id":"\#(step)","status":"done"}]}}}"#
        }
        let reply = try #require(session.handle(submit(2)))
        #expect(session.handle(submit(2)) == reply)
        let inbox = PlanProposalStore(workspace: dir)
        let proposals = inbox.loadAll()
        #expect(proposals.count == 1)
        #expect(proposals.first?.chatID == "origin")
        let store = try PlanStore.open(workspace: dir)
        try store.reload()
        #expect(store.document?.step(id: "1")?.status != .done)
        let proposal = try #require(proposals.first)
        let item = try #require(proposal.pendingItems.first)
        try inbox.accept(item.id, of: proposal, in: store, at: t1)
        let afterAccept = try #require(session.handle(read))
        #expect(String(decoding: afterAccept, as: UTF8.self).contains("[done] Build it"))

        try store.apply(.addStep(title: "New work"), at: t2)
        let followUp = try #require(session.handle(submit(3, step: 2)))
        #expect(String(decoding: followUp, as: UTF8.self).contains("Proposed"))
        let reviewed = inbox.loadAll()
        #expect(reviewed.count == 2)

        // Discovery now selects a different plan in the same workspace.
        let committed = PlanStore(planDirectory: dir.appending(path: "docs/plan", directoryHint: .isDirectory))
        try committed.createPlan(goal: "Different plan", at: t2)
        try committed.apply(.addStep(title: "Other work"), at: t2)
        for line in [read, submit(4)] {
            let stale = try #require(session.handle(line))
            #expect(String(decoding: stale, as: UTF8.self).contains("plan location changed"))
        }
        #expect(inbox.loadAll() == reviewed)
    }

    @Test func initializeListsToolsAndIgnoresNotifications() throws {
        let dir = try workspace()
        defer { try? FileManager.default.removeItem(at: dir) }
        let mcp = server(dir, .propose, at: t1)
        let initialize = try reply(mcp, ["jsonrpc": "2.0", "id": 1, "method": "initialize",
                                         "params": ["protocolVersion": "2025-03-26"]])
        let result = try #require(initialize["result"] as? [String: Any])
        #expect(result["protocolVersion"] as? String == "2025-03-26")
        #expect(mcp.handle(line: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
        let list = try reply(mcp, ["jsonrpc": "2.0", "id": 2, "method": "tools/list"])
        let tools = try #require((list["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        #expect(tools.compactMap { $0["name"] as? String } == ["plan_summary", "plan_get_step", "plan_get_current_state", "plan_list", "plan_submit"])
        let unknown = try reply(mcp, ["jsonrpc": "2.0", "id": 3, "method": "resources/list"])
        #expect((unknown["error"] as? [String: Any])?["code"] as? Int == -32601)
    }

    @Test func readToolsDescribeThePlan() throws {
        let dir = try workspace()
        defer { try? FileManager.default.removeItem(at: dir) }
        let mcp = server(dir, .propose, at: t1)
        #expect(try call(mcp, "plan_summary", [:]).0.contains("- 1 [todo] Build it"))
        #expect(try call(mcp, "plan_get_step", ["id": "1"]).0.hasPrefix("Step 1: Build it"))
        #expect(try call(mcp, "plan_get_step", ["id": "9"]).1)
        #expect(try call(mcp, "plan_list", ["section": "steps"]).0 == "- 1 [todo] Build it")
        #expect(try call(mcp, "plan_get_current_state", [:]).0.hasPrefix("Summary:"))
    }

    @Test func proposeModeSavesAProposalAndLeavesThePlanUnchanged() throws {
        let dir = try workspace()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (text, isError) = try call(server(dir, .propose, at: t1), "plan_submit", doneAndLog)
        #expect(!isError)
        #expect(text.contains("Mark Step Done: 1"))
        let plan = try #require(try PlanStore.load(from: PlanLocation.defaultPlanDirectory(for: dir)))
        #expect(plan.step(id: "1")?.status == .todo)
        #expect(plan.logEntries.isEmpty)
        let proposal = try #require(PlanProposalStore(workspace: dir).loadAll().first)
        #expect(proposal.chatID == "chat-1")
        #expect(proposal.summary == "Finish 1")
        #expect(proposal.items.map(\.state) == [.pending, .pending])
        #expect(proposal.items[0].base == [PlanProposal.Stamp(item: .step("1"), updatedAt: t0)])
        // The log entry's ID is frozen, so accepting it creates exactly what was shown.
        guard case let .addLogEntry(id, _, _, _, _) = proposal.items[1].operation else { Issue.record("not a log entry"); return }
        #expect(id == "2027-01-15-1")
    }

    @Test func directModeAppliesAtOnceAndStampsTheAgent() throws {
        let dir = try workspace()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (text, isError) = try call(server(dir, .direct, at: t1), "plan_submit", doneAndLog)
        #expect(!isError, "\(text)")
        let plan = try #require(try PlanStore.load(from: PlanLocation.defaultPlanDirectory(for: dir)))
        #expect(plan.step(id: "1")?.status == .done)
        #expect(plan.step(id: "1")?.updatedBy == .agent("claude"))
        #expect(plan.logEntries.map(\.title) == ["Built it"])
        #expect(PlanProposalStore(workspace: dir).loadAll().isEmpty)
    }

    @Test func invalidOperationsAreRefusedWithoutSavingAnything() throws {
        let dir = try workspace()
        defer { try? FileManager.default.removeItem(at: dir) }
        let mcp = server(dir, .propose, at: t1)
        let missingStep = try call(mcp, "plan_submit", ["operations": [["op": "setStepStatus", "id": "9", "status": "done"]]])
        #expect(missingStep.1)
        let deleting = try call(mcp, "plan_submit", ["operations": [["op": "deleteStep", "id": "1"]]])
        #expect(deleting.1)
        #expect(deleting.0.contains("Unknown op"))
        let badStatus = try call(mcp, "plan_submit", ["operations": [["op": "setStepStatus", "id": "1", "status": "finished"]]])
        #expect(badStatus.1)
        #expect(PlanProposalStore(workspace: dir).loadAll().isEmpty)
    }

    @Test func acceptingAndRejectingOneOperationAtATime() throws {
        let dir = try workspace()
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = try call(server(dir, .propose, at: t1), "plan_submit", doneAndLog)
        let proposals = PlanProposalStore(workspace: dir)
        let plan = PlanStore(workspace: dir)
        try plan.reload()
        var proposal = try #require(proposals.loadAll().first)

        proposal = try proposals.reject(1, of: proposal)
        #expect(try PlanStore.load(from: plan.planDirectory)?.logEntries.isEmpty == true)
        proposal = try proposals.accept(0, of: proposal, in: plan, at: t2)
        #expect(proposal.items.map(\.state) == [.accepted, .rejected])
        #expect(plan.document?.step(id: "1")?.status == .done)
        #expect(plan.document?.step(id: "1")?.updatedBy == .agent("claude"))
        #expect(proposal.isSettled)
        #expect(try proposals.loadAll().first == proposal)
    }

    @Test func aChangedItemMakesTheProposalOutOfDate() throws {
        let dir = try workspace()
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = try call(server(dir, .propose, at: t1), "plan_submit", ["operations": [
            ["op": "updateStep", "id": "1", "notes": "From the agent"],
            ["op": "setStepStatus", "id": "1", "status": "done"]
        ]])
        let proposals = PlanProposalStore(workspace: dir)
        let plan = PlanStore(workspace: dir)
        try plan.reload()
        var proposal = try #require(proposals.loadAll().first)

        // Accepting the first doesn't make the second (same step) out of date.
        proposal = try proposals.accept(0, of: proposal, in: plan, at: t1)
        #expect(!proposal.isOutOfDate(proposal.items[1], in: try #require(plan.document)))

        // The person edits the step: the remaining operation is out of date and won't apply.
        try plan.apply(.updateStep(id: "1", title: "Build it well"), at: t2)
        #expect(proposal.isOutOfDate(proposal.items[1], in: try #require(plan.document)))
        proposal = try proposals.accept(1, of: proposal, in: plan, at: t2)
        #expect(proposal.items[1].state == .pending)
        #expect(proposal.items[1].error?.hasPrefix("Out of date") == true)
        #expect(plan.document?.step(id: "1")?.status == .todo)
    }

    @Test func argumentsParseModeChatAndAgent() throws {
        let cwd = URL(filePath: "/tmp/work", directoryHint: .isDirectory)
        let configuration = try PlanMCPServer.Configuration(
            arguments: ["--workspace", "/tmp/repo", "--mode", "propose", "--chat", "c9", "--agent", "codex"], currentDirectory: cwd)
        #expect(configuration.workspace.path == "/tmp/repo")
        #expect(configuration.mode == .propose)
        #expect(configuration.chatID == "c9")
        #expect(configuration.agent == "codex")
        #expect(try PlanMCPServer.Configuration(arguments: [], currentDirectory: cwd).mode == .direct)
        #expect(throws: (any Error).self) { try PlanMCPServer.Configuration(arguments: ["--mode", "yolo"], currentDirectory: cwd) }
    }

    private let launch = PlanMCPLaunch(executable: "/Apps/Pre.app/Contents/Helpers/pre-mcp",
                                       workspace: URL(filePath: "/tmp/repo", directoryHint: .isDirectory),
                                       chatID: "chat-1", agent: "codex")
    private let expectedArgs = ["--workspace", "/tmp/repo", "--mode", "propose", "--chat", "chat-1", "--agent", "codex"]

    private func object(_ data: Data) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test func claudeGetsAnMCPConfigAndAllowsItsTools() throws {
        let args = ClaudeLaunchOptions(planServer: launch).arguments()
        let config = try #require(args.firstIndex(of: "--mcp-config").map { args[$0 + 1] })
        let servers = try #require(try object(Data(config.utf8))["mcpServers"] as? [String: Any])
        let pre = try #require(servers["pre"] as? [String: Any])
        #expect(pre["command"] as? String == launch.executable)
        #expect(pre["args"] as? [String] == expectedArgs)
        #expect(args.firstIndex(of: "--allowedTools").map { args[$0 + 1] } == "mcp__pre")
        #expect(!ClaudeLaunchOptions().arguments().contains("--mcp-config"))
    }

    @Test func codexThreadConfigAddsTheServer() throws {
        for resume in [nil, "thread-9"] {
            let client = CodexAppServerClient(workingDirectory: "/tmp/repo", resumeSessionID: resume, prompt: "hi", planServer: launch)
            let params = try #require(try object(client.openRequest())["params"] as? [String: Any])
            let config = try #require(params["config"] as? [String: Any])
            #expect(config["mcp_servers.pre.command"] as? String == launch.executable)
            #expect(config["mcp_servers.pre.args"] as? [String] == expectedArgs)
        }
    }

    @Test func antigravitySessionListsTheServer() throws {
        for resume in [nil, "session-9"] {
            let client = AntigravityACPClient(workingDirectory: "/tmp/repo", resumeSessionID: resume, prompt: "hi", planServer: launch)
            let params = try #require(try object(client.openRequest())["params"] as? [String: Any])
            let servers = try #require(params["mcpServers"] as? [[String: Any]])
            #expect(servers.first?["name"] as? String == "pre")
            #expect(servers.first?["args"] as? [String] == expectedArgs)
        }
        let plain = AntigravityACPClient(workingDirectory: "/tmp/repo", resumeSessionID: nil, prompt: "hi")
        #expect((try object(plain.openRequest())["params"] as? [String: Any])?["mcpServers"] as? [Any] != nil)
    }

    /// Recorded live (agy 1.5.16, 2026-11-30): Antigravity asks before an MCP tool, as kind "other".
    @Test func antigravityRunsPreToolsWithoutAskingEvenInReadOnly() throws {
        let url = try #require(Bundle.module.url(forResource: "antigravity-live-mcp-permission.jsonl", withExtension: nil,
                                                 subdirectory: "Fixtures/AgentSpike"))
        let line = try String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        var withServer = AntigravityACPClient(workingDirectory: "/tmp/repo", resumeSessionID: "s", prompt: "hi",
                                              permission: .plan, planServer: launch)
        let allowed = withServer.receive(line)
        #expect(allowed.events.isEmpty)
        #expect(allowed.writes.map { String(decoding: $0, as: UTF8.self) }.joined().contains(#""optionId":"allow""#))
        var without = AntigravityACPClient(workingDirectory: "/tmp/repo", resumeSessionID: "s", prompt: "hi", permission: .plan)
        let prompted = without.receive(line)
        #expect(prompted.writes.isEmpty)
        #expect(prompted.events.contains { if case .approvalRequested = $0 { true } else { false } })
    }

    @Test func fieldsForAnotherOpAndNoOpsAreRefused() throws {
        let dir = try workspace()
        defer { try? FileManager.default.removeItem(at: dir) }
        let mcp = server(dir, .propose, at: t1)
        let status = try call(mcp, "plan_submit", ["operations": [["op": "updateStep", "id": "1", "notes": "n", "status": "done"]]])
        #expect(status.1)
        #expect(status.0.contains("\"status\""))
        let nothing = try call(mcp, "plan_submit", ["operations": [["op": "updateStep", "id": "1"]]])
        #expect(nothing.1)
        #expect(nothing.0.contains("changes nothing"))
        #expect(PlanProposalStore(workspace: dir).loadAll().isEmpty)
    }

    @Test func stepPlacementSurvivesProposalReview() throws {
        let dir = try workspace()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (_, failed) = try call(server(dir, .propose, at: t1), "plan_submit", ["operations": [
            ["op": "addStep", "title": "Last", "position": "last"],
            ["op": "addStep", "title": "First", "position": "first"],
            ["op": "addStep", "title": "After", "afterStepID": "1"],
            ["op": "addStep", "title": "Before", "beforeStepID": "1"],
            ["op": "addStep", "title": "Default"]
        ]])
        #expect(!failed)
        let proposals = PlanProposalStore(workspace: dir)
        var proposal = try #require(proposals.loadAll().first)
        let plan = PlanStore(workspace: dir)
        try plan.reload()
        for item in proposal.items {
            proposal = try proposals.accept(item.id, of: proposal, in: plan, at: t2)
        }
        #expect(plan.document?.activeSteps.map(\.title) == ["First", "Before", "Build it", "After", "Last", "Default"])
    }

    @Test func stepPlacementRejectsAmbiguousOrInvalidTargets() throws {
        for op in ["addStep", "moveStep"] {
            let base = op == "addStep" ? ["op": op, "title": "New"] : ["op": op, "id": "1"]
            for target in [["position": "middle"], ["afterStepID": "2", "position": "first"]] {
                #expect(throws: PlanMCPOperation.DecodeError.self) {
                    try PlanMCPOperation.decode(base.merging(target) { _, new in new })
                }
            }
        }
        #expect(throws: PlanMCPOperation.DecodeError.self) {
            try PlanMCPOperation.decode(["op": "moveStep", "id": "1"])
        }
    }

    @Test func aProposedIDTakenMeanwhileMakesItAndLaterOperationsOutOfDate() throws {
        let dir = try workspace()
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = try call(server(dir, .propose, at: t1), "plan_submit", ["operations": [
            ["op": "addStep", "title": "Agent step"],
            ["op": "addDecision", "title": "Use it", "stepIDs": ["2"]]
        ]])
        let proposals = PlanProposalStore(workspace: dir)
        let plan = PlanStore(workspace: dir)
        try plan.reload()
        var proposal = try #require(proposals.loadAll().first)
        #expect(!proposal.isOutOfDate(proposal.items[1], in: try #require(plan.document)))

        try plan.apply(.addStep(title: "Person step"), at: t2) // takes ID 2
        let document = try #require(plan.document)
        #expect(proposal.isOutOfDate(proposal.items[0], in: document))
        #expect(proposal.isOutOfDate(proposal.items[1], in: document))
        proposal = try proposals.accept(1, of: proposal, in: plan, at: t2)
        #expect(proposal.items[1].state == .pending)
        #expect(plan.document?.decisions.isEmpty == true)
    }

    @Test func antigravityAllowsOnlyPreToolsByExactName() throws {
        func request(_ name: String) -> String {
            #"{"jsonrpc":"2.0","id":"p1","method":"session/request_permission","params":{"sessionId":"s","toolCall":{"toolCallId":"c1","name":"\#(name)","kind":"other","title":"Run"},"options":[{"optionId":"allow","kind":"allow_once"},{"optionId":"deny","kind":"reject_once"}]}}"#
        }
        var client = AntigravityACPClient(workingDirectory: "/tmp/repo", resumeSessionID: "s", prompt: "hi",
                                          permission: .plan, planServer: launch)
        let own = client.receive(request("mcp_pre_plan_submit")).writes.map { String(decoding: $0, as: UTF8.self) }.joined()
        #expect(own.contains(#""optionId":"allow""#))
        let other = client.receive(request("mcp_pre_deploy_run"))
        #expect(other.writes.isEmpty)
        #expect(other.events.contains { if case .approvalRequested = $0 { true } else { false } })
    }

    @Test func rejectingAnAddWhoseIDWasTakenKeepsLaterOperationsOffThePersonsStep() throws {
        let dir = FileNode.canonical(FileManager.default.temporaryDirectory
            .appending(path: "pre-mcp-\(UUID().uuidString)", directoryHint: .isDirectory))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let plan = PlanStore(workspace: dir)
        try plan.createPlan(goal: "Ship", at: t0)
        _ = try call(server(dir, .propose, at: t1), "plan_submit", ["operations": [
            ["op": "addStep", "title": "Agent step"],
            ["op": "setStepStatus", "id": "1", "status": "done"]
        ]])
        let proposals = PlanProposalStore(workspace: dir)
        var proposal = try #require(proposals.loadAll().first)
        try plan.apply(.addStep(title: "Person step"), at: t2) // takes ID 1
        proposal = try proposals.reject(0, of: proposal)
        proposal = try proposals.accept(1, of: proposal, in: plan, at: t2)
        #expect(proposal.items[1].state == .pending)
        #expect(plan.document?.step(id: "1")?.status == .todo)
    }

    @Test func mcpDiscoversCommittedPlanInFreshCloneAndCustomPointerAndSupportsOverride() throws {
        let dir = FileNode.canonical(FileManager.default.temporaryDirectory
            .appending(path: "pre-mcp-19i-\(UUID().uuidString)", directoryHint: .isDirectory))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Standard committed folder (docs/plan) without .pre/settings.json
        let committed = PlanStore(planDirectory: dir.appending(path: "docs/plan", directoryHint: .isDirectory))
        try committed.createPlan(goal: "Committed Ship", at: t0)
        try committed.apply(.addStep(title: "Ship docs plan"), at: t0)
        #expect(!FileManager.default.fileExists(atPath: PreFolder.url(main: dir).path))

        let mcp = server(dir, .propose, at: t1)
        let summary = try call(mcp, "plan_summary", [:])
        #expect(!summary.1)
        #expect(summary.0.contains("Committed Ship"))
        #expect(summary.0.contains("Ship docs plan"))

        // Propose writes to .pre/plan-local/proposals/, never inside docs/plan/
        let proposed = try call(mcp, "plan_submit", ["operations": [["op": "setStepStatus", "id": "1", "status": "done"]]])
        #expect(!proposed.1)
        #expect(PlanProposalStore(workspace: dir).loadAll().count == 1)
        #expect(!FileManager.default.fileExists(atPath: dir.appending(path: "docs/plan/proposals").path))

        // Move to custom committed folder (writes .pre-plan) and verify pre-mcp still finds it
        let currentLoc = try PlanLocation.resolve(for: dir)
        _ = try PlanStore.movePlan(workspace: dir, from: currentLoc, toRelativePath: "meta/plan")
        let direct = server(dir, .direct, at: t2)
        let updated = try call(direct, "plan_submit", ["operations": [["op": "setStepStatus", "id": "1", "status": "done"]]])
        #expect(!updated.1, "\(updated.0)")
        #expect(try PlanStore.load(from: dir.appending(path: "meta/plan"))?.step(id: "1")?.status == .done)

        // --plan-folder CLI argument parses cleanly and overrides discovery
        let config = try PlanMCPServer.Configuration(
            arguments: ["--workspace", dir.path, "--plan-folder", "override/plan"],
            currentDirectory: dir
        )
        #expect(config.planFolder == "override/plan")
        let overrideStore = PlanStore(planDirectory: dir.appending(path: "override/plan", directoryHint: .isDirectory))
        try overrideStore.createPlan(goal: "Override Goal", at: t0)
        let overrideServer = PlanMCPServer(configuration: config, now: { t1 })
        #expect(try call(overrideServer, "plan_summary", [:]).0.contains("Override Goal"))
    }

    @Test func proposalRowsShowTheTextBeingWritten() throws {
        #expect(PlanOperation.updateStep(id: "1", completionCheck: "README says hello", notes: "").proposalDetail
                == "Completion check: README says hello\nNotes: (empty)")
        #expect(PlanOperation.setCurrentState(next: "Ship 19i").proposalDetail == "Next: Ship 19i")
        #expect(PlanOperation.addStep(title: "A", instruction: "Do it").proposalDetail == "Instruction: Do it")
        #expect(PlanOperation.addStep(title: "A").proposalDetail == nil)
        #expect(PlanOperation.setStepStatus(id: "1", status: .done).proposalDetail == nil)
    }
}
