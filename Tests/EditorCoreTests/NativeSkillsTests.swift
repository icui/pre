import Foundation
import Testing
@testable import EditorCore
@testable import PreAgents

struct NativeSkillsTests {
    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func skillFile(_ name: String, _ description: String) -> String {
        "---\nname: \(name)\ndescription: \(description)\n---\n\nBody of \(name).\n"
    }

    @Test func claudeScanFindsPersonalProjectAndEnabledPluginSkills() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("pre-claude-native-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent(".claude")
        let workspace = root.appendingPathComponent("ws")
        try write(skillFile("mine", "Personal"), to: home.appendingPathComponent("skills/mine/SKILL.md"))
        try write(skillFile("proj", "Project"), to: workspace.appendingPathComponent(".claude/skills/proj/SKILL.md"))

        // An enabled plugin whose manifest lists nested skill folders, and a disabled one.
        let good = root.appendingPathComponent("cache/good/1.0")
        try write(#"{"name": "good-skills", "skills": ["./skills/eng/tdd", "./skills/prod"]}"#,
                  to: good.appendingPathComponent(".claude-plugin/plugin.json"))
        try write(skillFile("tdd", "Test first"), to: good.appendingPathComponent("skills/eng/tdd/SKILL.md"))
        try write(skillFile("grill", "Ask hard questions"), to: good.appendingPathComponent("skills/prod/grill/SKILL.md"))
        try write(skillFile("old", "Not listed"), to: good.appendingPathComponent("skills/misc/old/SKILL.md"))
        let off = root.appendingPathComponent("cache/off/1.0")
        try write(skillFile("hidden", "Disabled"), to: off.appendingPathComponent("skills/hidden/SKILL.md"))
        try write("""
            {"version": 2, "plugins": {
              "good-skills@market": [{"scope": "user", "installPath": "\(good.path)"}],
              "off@market": [{"scope": "user", "installPath": "\(off.path)"}]
            }}
            """, to: home.appendingPathComponent("plugins/installed_plugins.json"))
        try write(#"{"enabledPlugins": {"good-skills@market": true, "off@market": true}}"#,
                  to: home.appendingPathComponent("settings.json"))
        // The project turns `off` back off.
        try write(#"{"enabledPlugins": {"off@market": false}}"#,
                  to: workspace.appendingPathComponent(".claude/settings.json"))

        let skills = ClaudeNativeSkills.scan(claudeHome: home, workspace: workspace)
        #expect(skills.map(\.name) == ["mine", "proj", "good-skills:tdd", "good-skills:grill"])
        #expect(skills.allSatisfy { $0.provider == .claude && $0.source == .claude })
        #expect(skills.first { $0.name == "good-skills:tdd" }?.plugin == "good-skills")
        #expect(skills.first { $0.name == "mine" }?.plugin == nil)
    }

    @Test func catalogScopesNativeSkillsToTheirProvider() {
        var catalog = SkillCatalog(skills: [AgentSkill(name: "plan", body: "Plan.", source: .bundled)])
        catalog.setNativeSkills([
            AgentSkill(name: "plugin:tdd", body: "TDD.", source: .claude),
            AgentSkill(name: "Plan", body: "Shadowed by Pre's plan.", source: .claude),
        ], for: .claude)
        catalog.setNativeSkills([
            AgentSkill(name: "visualize", body: "", fileURL: URL(fileURLWithPath: "/tmp/v/SKILL.md"), source: .codex),
        ], for: .codex)

        #expect(catalog.skills(for: .claude).map(\.name) == ["plan", "plugin:tdd"])
        #expect(catalog.skills(for: .codex).map(\.name) == ["plan", "visualize"])
        #expect(catalog.skills(for: .antigravity).map(\.name) == ["plan"])
        #expect(catalog.pinned(named: ["plan", "plugin:tdd"], for: .codex).map(\.name) == ["plan"])
        #expect(catalog.pinned(named: ["plan", "plugin:tdd"], for: .claude).map(\.name) == ["plan", "plugin:tdd"])
        #expect(catalog.skill(named: "plugin:tdd", for: .codex)?.isAvailable(for: .codex) == false)
    }

    @Test func codexSkillsListKeepsEnabledSkillsIncludingParentRepoOnes() {
        let result: [String: Any] = ["data": [[
            "cwd": "/ws", "errors": [],
            "skills": [
                ["name": "visualize", "description": "Charts", "path": "/c/visualize/SKILL.md",
                 "enabled": true, "scope": "user", "pluginId": "visualize@openai-bundled"],
                ["name": "browser", "description": "Web", "path": "/c/browser/SKILL.md",
                 "enabled": false, "scope": "user"],
                ["name": "repo-skill", "description": "Repo", "path": "/ws/.agents/skills/r/SKILL.md",
                 "enabled": true, "scope": "repo"],
            ],
        ]]]
        let skills = CodexAppServerCodec.parseSkillsList(result)
        #expect(skills.map(\.name) == ["visualize", "repo-skill"])
        #expect(skills.first?.provider == .codex)
        #expect(skills.first?.plugin == "visualize")
        #expect(skills.first?.fileURL?.path == "/c/visualize/SKILL.md")
    }

    @Test func codexRepoSkillPreAlreadyLoadsIsDroppedButParentRepoSkillStays() {
        let pre = AgentSkill(name: "local", body: "x", fileURL: URL(fileURLWithPath: "/ws/pkg/.agents/skills/local/SKILL.md"),
                             source: .agents)
        var catalog = SkillCatalog(skills: [pre])
        catalog.setNativeSkills([
            AgentSkill(name: "local", body: "", fileURL: URL(fileURLWithPath: "/ws/pkg/.agents/skills/local/SKILL.md"), source: .codex),
            AgentSkill(name: "root", body: "", fileURL: URL(fileURLWithPath: "/ws/.agents/skills/root/SKILL.md"), source: .codex),
        ], for: .codex)
        #expect(catalog.skills(for: .codex).map(\.id) == ["local", "codex/root"])
    }

    @Test func codexConnectionListsSkillsOverFakeServer() async throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/AgentSpike")
        let spec = AgentLaunchSpec.codex(executable: dir.appendingPathComponent("fake-codex-server.sh").path)
        let connection = CodexAgentConnection(spec: spec, workingDirectory: dir)
        defer { connection.shutdown() }
        let skills = try #require(await connection.fetchSkills(timeout: 5))
        #expect(skills.map(\.name) == ["fake-codex-skill"])
        #expect(skills.first?.plugin == "fake-plugin")
    }

    @Test func claudePromptNamesNativeSkillInsteadOfInliningIt() {
        let native = AgentSkill(name: "plugin:tdd", body: "SECRET BODY", fileURL: URL(fileURLWithPath: "/p/SKILL.md"),
                                source: .claude, provider: .claude)
        let request = ChatTurnRequest(history: [], message: ChatDraft(text: "Go", skills: ["plugin:tdd"]),
                                      pinnedSkills: [native])
        let prompt = AgentPromptBuilder.prompt(for: request, delivery: .claudePluginDir)
        #expect(prompt.contains("Use the `plugin:tdd` skill for this chat."))
        #expect(!prompt.contains("SECRET BODY"))
    }
}
