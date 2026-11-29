import Foundation
import Testing
@testable import EditorCore

struct AgentSkillsTests {
    @Test func parsesFrontmatterAndBody() {
        let md = """
        ---
        name: "code-review"
        description: 'Focus on correctness and edge cases'
        ---

        Check invariants first.
        Point out bugs before style.
        """
        let skill = AgentSkill.parse(markdown: md, fallbackName: "fallback", source: .pre)
        #expect(skill?.name == "code-review")
        #expect(skill?.description == "Focus on correctness and edge cases")
        #expect(skill?.body == "Check invariants first.\nPoint out bugs before style.")
        #expect(skill?.source == .pre)
        #expect(AgentSkill.Source.bundled.displayName == "Bundled")
        #expect(AgentSkill.Source.global.displayName == "Global")
        #expect(AgentSkill.Source.agents.displayName == ".agents")
        #expect(AgentSkill.Source.pre.displayName == ".pre")
        #expect(AgentSkill.parse(markdown: "---\nname: empty\n---\n\n   ", fallbackName: "x", source: .pre) == nil)
    }

    @Test func bundledCatalogLoadsPlanSkillAndPluginFolder() {
        let catalog = SkillCatalog.bundled
        let plan = catalog.skill(named: "plan")
        #expect(plan != nil)
        #expect(plan?.source == .bundled)
        #expect(plan?.fileURL?.lastPathComponent == "SKILL.md")
        #expect(plan?.body.contains("Goal: <one sentence>") == true)
        #expect(plan?.body.contains("Blockers:") == true)
        #expect(!catalog.hostRootFolders.isEmpty)
        #expect(!catalog.claudePluginFolders.isEmpty)
        #expect(catalog.claudePluginFolders.allSatisfy {
            FileManager.default.fileExists(atPath: $0.appendingPathComponent(".claude-plugin/plugin.json").path)
        })
        #expect(catalog.pinned(named: ["plan", "PLAN"]).map(\.name) == ["plan"])
        #expect(catalog.pinned(named: []).isEmpty)
    }

    @Test func catalogPrecedencePreOverridesAgentsOverridesGlobalAndBundled() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("pre-skills-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        let globalDir = root.appendingPathComponent("global")
        let workspaceDir = root.appendingPathComponent("workspace")
        let globalPlan = globalDir.appendingPathComponent("plan")
        let agentsPlan = workspaceDir.appendingPathComponent(".agents/skills/plan")
        let prePlan = workspaceDir.appendingPathComponent(".pre/skills/plan")
        let agentsLint = workspaceDir.appendingPathComponent(".agents/skills/lint")
        let globalReview = globalDir.appendingPathComponent("review")
        let agentsReview = workspaceDir.appendingPathComponent(".agents/skills/review")
        for dir in [globalPlan, agentsPlan, prePlan, agentsLint, globalReview, agentsReview] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        try "---\nname: plan\ndescription: Global plan\n---\nGlobal body".write(
            to: globalPlan.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8
        )
        try "---\nname: plan\ndescription: Agents plan\n---\nAgents plan body".write(
            to: agentsPlan.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8
        )
        try "---\nname: plan\ndescription: Pre plan\n---\nPre plan body".write(
            to: prePlan.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8
        )
        try "---\nname: lint\ndescription: Run swiftlint rules\n---\nCheck formatting.".write(
            to: agentsLint.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8
        )
        try "---\nname: review\ndescription: Global review\n---\nGlobal review body".write(
            to: globalReview.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8
        )
        try "---\nname: review\ndescription: Agents review\n---\nAgents review body".write(
            to: agentsReview.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8
        )

        let catalog = SkillCatalog.load(
            bundledFolder: SkillCatalog.bundledFolder(),
            globalFolder: globalDir,
            workspaceFolder: workspaceDir
        )
        #expect(catalog.skill(named: "plan")?.body == "Pre plan body")
        #expect(catalog.skill(named: "plan")?.source == .pre)
        #expect(catalog.skill(named: "review")?.body == "Agents review body")
        #expect(catalog.skill(named: "review")?.source == .agents)
        #expect(catalog.skill(named: "lint")?.source == .agents)
        let preSkillsRoot = workspaceDir.appendingPathComponent(".pre/skills", isDirectory: true).standardizedFileURL
        let agentsSkillsRoot = workspaceDir.appendingPathComponent(".agents/skills", isDirectory: true).standardizedFileURL
        #expect(catalog.hostRootFolders.contains { $0.standardizedFileURL == globalDir.standardizedFileURL })
        #expect(catalog.hostRootFolders.contains { $0.standardizedFileURL == preSkillsRoot })
        #expect(!catalog.hostRootFolders.contains { $0.standardizedFileURL == agentsSkillsRoot })
    }

    @Test func onDeviceSkillSelectionScoresAndRespectsBudget() {
        let pinned = AgentSkill(name: "plan", description: "Write a project plan",
                                body: "Pinned plan instructions.", source: .bundled)
        let relevant = AgentSkill(name: "migrations", description: "SQLite schema migrations and rollback safety",
                                  body: "Always wrap SQLite migrations in a transaction.", source: .agents)
        let unrelated = AgentSkill(name: "css-grid", description: "Responsive CSS grid layout helpers",
                                   body: "Use fractional units.", source: .agents)
        let huge = AgentSkill(name: "sqlite-encyclopedia", description: "SQLite migrations deep reference",
                              body: String(repeating: "migration details ", count: 400), source: .pre)
        let catalog = SkillCatalog(skills: [pinned, relevant, unrelated, huge])

        // Tight budget (~100 tokens): pinned + relevant fit, unrelated doesn't match, huge doesn't fit.
        let picked = catalog.selectForOnDevice(
            message: "Help me write a SQLite schema migration safely",
            pinned: [pinned],
            tokenBudget: 100
        )
        #expect(picked.pinned.map(\.name) == ["plan"])
        #expect(picked.relevant.map(\.name) == ["migrations"])

        // Even with a tiny budget, pinned skill is truncated to fit rather than blowing the context window.
        let tiny = catalog.selectForOnDevice(
            message: "SQLite migration",
            pinned: [huge],
            tokenBudget: 40
        )
        #expect(tiny.pinned.count == 1)
        #expect(tiny.relevant.isEmpty)
        #expect(tiny.pinned[0].body.count < huge.body.count)
        #expect(tiny.pinned[0].body.hasSuffix("\n…"))

        // ChatPromptBuilder injects both pinned and relevant skills for on-device requests.
        let request = ChatTurnRequest(
            history: [],
            message: ChatDraft(text: "Write a SQLite schema migration", permission: .readOnly, skills: ["plan"]),
            pinnedSkills: [pinned]
        )
        let instructions = ChatPromptBuilder.instructions(for: request, contextTokens: 4096, skillCatalog: catalog)
        #expect(instructions.contains("Pinned plan instructions."))
        #expect(instructions.contains("Always wrap SQLite migrations in a transaction."))
        #expect(!instructions.contains("Use fractional units."))
    }

    @Test func onDeviceSkillSelectionSkipsUnpinnedSkillsForHelpQuestions() {
        let catalog = SkillCatalog.bundled
        // A plain planning request still selects the skill when no Help passage is attached.
        let planRelease = catalog.selectForOnDevice(message: "Plan the release", pinned: [], tokenBudget: 800)
        #expect(planRelease.relevant.map(\.name) == ["plan"])

        // When a Pre User Guide passage is matched, unpinned skills are skipped even with multiple word hits,
        // while explicitly pinned skills are still preserved.
        let help = HelpPassage(topicID: "08-chats", topicTitle: "Chats", heading: "Plans", text: "Click Save as Project Plan.")
        let helpAsk = ChatTurnRequest(
            history: [],
            message: ChatDraft(text: "How do I draft and save a project plan in Pre?", permission: .readOnly),
            help: help
        )
        let askInstructions = ChatPromptBuilder.instructions(for: helpAsk, contextTokens: 4096, skillCatalog: catalog)
        #expect(!askInstructions.contains("Goal: <one sentence>"))

        let helpWithPinned = ChatTurnRequest(
            history: [],
            message: ChatDraft(text: "How do I draft a project plan in Pre?", permission: .readOnly, skills: ["plan"]),
            help: help
        )
        let pinnedInstructions = ChatPromptBuilder.instructions(for: helpWithPinned, contextTokens: 4096, skillCatalog: catalog)
        #expect(pinnedInstructions.contains("Goal: <one sentence>"))
    }

    @Test func providerDescriptorsCoverAllProviders() {
        #expect(AgentProviderDescriptor.all.count == ChatProvider.allCases.count)
        for provider in ChatProvider.allCases {
            let desc = provider.descriptor
            #expect(desc.provider == provider)
            #expect(desc.displayName == provider.displayName)
            #expect(desc.shortName == provider.shortName)
            #expect(desc.canEdit == provider.canEdit)
            #expect(desc.agentProvider == provider.agentProvider)
            #expect(!desc.permissionsSummary().isEmpty)
            #expect(!desc.builtInModels.isEmpty)
        }
        for agent in AgentProvider.allCases {
            let desc = agent.descriptor
            #expect(desc.agentProvider == agent)
            #expect(desc.binarySettingKey != nil)
            #expect(desc.modelSettingKey != nil)
            #expect(desc.effortSettingKey != nil)
            #expect(desc.openFolderPrompt?.isEmpty == false)
            #expect(desc.launchSpec(executable: "/bin/test") != nil)
            #expect(desc.missingExecutableMessage("nope").contains("nope"))
        }
        #expect(ChatProvider.claude.descriptor.skillDelivery == .claudePluginDir)
        #expect(ChatProvider.codex.descriptor.skillDelivery == .codexExtraRoots)
        #expect(ChatProvider.antigravity.descriptor.skillDelivery == .promptInjection)
        #expect(ChatProvider.onDevice.descriptor.skillDelivery == .onDevicePrompt)
        #expect(ChatProvider.fixture.descriptor.skillDelivery == .none)
        let resolved = ResolvedSettings(registry: .builtIn, global: SettingsLayer(kind: .global), workspace: nil)
        #expect(AgentProviderDescriptor.claude.idleTimeoutSettingKey == .agentClaudeIdleTimeoutMinutes)
        #expect(AgentProviderDescriptor.codex.idleTimeoutSettingKey == .agentCodexIdleTimeoutMinutes)
        #expect(AgentProviderDescriptor.antigravity.idleTimeoutSettingKey == .agentAntigravityIdleTimeoutMinutes)
        #expect(resolved.int(for: .agentClaudeIdleTimeoutMinutes) == 15)
        #expect(resolved.int(for: .agentCodexIdleTimeoutMinutes) == 0)
        #expect(resolved.int(for: .agentAntigravityIdleTimeoutMinutes) == 0)
    }

    @Test func claudePassesPluginDirAndPlanSkillPrompt() {
        let catalog = SkillCatalog.bundled
        let adapter = ClaudeChatAdapter(
            executable: "claude",
            workingDirectory: URL(fileURLWithPath: "/tmp"),
            pluginDirectories: catalog.claudePluginFolders,
            skillCatalog: catalog,
            interactiveApprovals: false
        )
        let request = ChatTurnRequest(history: [], message: ChatDraft(text: "Plan the refactor", permission: .readOnly, skills: ["plan"]))
        let args = adapter.options(for: request).arguments()
        let pluginFlagIndex = args.firstIndex(of: "--plugin-dir")
        #expect(pluginFlagIndex != nil)
        if let idx = pluginFlagIndex {
            #expect(args[idx + 1] == catalog.claudePluginFolders.first?.path)
        }
        let process = adapter.processRequest(for: request)
        #expect(process.arguments.last?.contains("Goal: <one sentence>") == true)
    }

    @Test func codexSendsExtraRootsAndSkillUserInput() async throws {
        let catalog = SkillCatalog.bundled
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pre-codex-skills-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let stdinLog = dir.appendingPathComponent("stdin.log")
        let script = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/AgentSpike/fake-codex-server.sh")

        let adapter = CodexChatAdapter(
            executable: script.path,
            workingDirectory: dir,
            skillFolders: catalog.hostRootFolders,
            skillCatalog: catalog,
            environment: { ["FAKE_CODEX_STDIN_LOG": stdinLog.path] }
        )
        defer { adapter.connection.shutdown() }

        // File-backed `plan` skill is delivered via SkillUserInput, not duplicated in prompt text.
        let request = ChatTurnRequest(history: [], message: ChatDraft(text: "Plan the release", permission: .readOnly, skills: ["plan"]))
        let client = adapter.client(for: request)
        #expect(client.pinnedSkills.map(\.name) == ["plan"])
        #expect(!client.prompt.contains("Goal: <one sentence>"))

        // Inline-only skills (no fileURL) still go in the prompt text.
        let inlineSkill = AgentSkill(name: "brief", body: "Keep steps under 5 words.", fileURL: nil, source: .pre)
        let customClient = adapter.client(for: ChatTurnRequest(
            history: [],
            message: ChatDraft(text: "Plan it", permission: .readOnly, skills: ["plan", "brief"]),
            pinnedSkills: catalog.pinned(named: ["plan"]) + [inlineSkill]
        ))
        #expect(customClient.prompt.contains("Keep steps under 5 words."))
        #expect(customClient.pinnedSkills.map(\.name) == ["plan"])

        // End-to-end against fake-codex-server.sh: verify skills/extraRoots/set and SkillUserInput hit stdin.
        var completed = false
        for await event in adapter.stream(request) {
            if case .turnCompleted = event { completed = true }
        }
        #expect(completed)

        let lines = try String(contentsOf: stdinLog, encoding: .utf8).split(separator: "\n").map(String.init)
        let parsed = lines.compactMap { AgentJSON.parseObject($0) }
        let extraRootsReq = parsed.first { AgentJSON.string($0, "method") == "skills/extraRoots/set" }
        #expect(extraRootsReq != nil)
        let roots = extraRootsReq.flatMap { AgentJSON.dict($0, "params") }?["extraRoots"] as? [String] ?? []
        #expect(roots == catalog.hostRootFolders.map { $0.standardizedFileURL.path })

        let turnStartReq = parsed.first { AgentJSON.string($0, "method") == "turn/start" }
        let inputs = (turnStartReq.flatMap { AgentJSON.dict($0, "params") }?["input"] as? [[String: Any]]) ?? []
        let skillInput = inputs.first { ($0["type"] as? String) == "skill" }
        #expect(skillInput?["name"] as? String == "plan")
        #expect((skillInput?["path"] as? String)?.hasSuffix("/plan/SKILL.md") == true)
    }

    @Test func antigravityInjectsPinnedPlanSkillIntoPrompt() {
        let adapter = AntigravityChatAdapter(workingDirectory: URL(fileURLWithPath: "/tmp"), skillCatalog: .bundled)
        let client = adapter.client(for: ChatTurnRequest(history: [], message: ChatDraft(text: "Plan this", permission: .readOnly, skills: ["plan"])))
        #expect(client.prompt.contains("Goal: <one sentence>"))
        #expect(client.readOnly)
    }

    @Test func planSkillFormatMatchesProjectPlanParser() {
        let sampleReply = """
        Goal: Ship step 19c cleanly with verified skill delivery.

        Steps:
        1. Move Plan instructions into bundled SKILL.md — Done when: Plan chats pin the plan skill
        2. Wire skill delivery per provider — Done when: tests pass

        Blockers:
        - None
        """
        let plan = ProjectPlan.parse(sampleReply)
        #expect(plan != nil)
        #expect(plan?.goal == "Ship step 19c cleanly with verified skill delivery.")
        #expect(plan?.steps.count == 2)
    }
}
