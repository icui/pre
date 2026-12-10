import Foundation
import Testing
@testable import EditorCore

struct AgentProfilesTests {
    let home = FileManager.default.homeDirectoryForCurrentUser.path

    @Test func longestFolderWinsAndSiblingsDontMatch() {
        let profiles = [
            AgentProfile(name: "Acme", folders: ["~/work"], claudeConfigDir: "~/.claude-acme"),
            AgentProfile(name: "Personal", folders: ["~/work/oss/"]),
        ]
        func pick(_ path: String) -> String? {
            AgentProfile.profile(for: URL(filePath: home + path), in: profiles)?.name
        }
        #expect(pick("/work") == "Acme")
        #expect(pick("/work/api") == "Acme")
        #expect(pick("/work/oss/swift-format") == "Personal")
        #expect(pick("/workshop") == nil)
        #expect(pick("/Documents/pre") == nil)
        #expect(AgentProfile.profile(for: nil, in: profiles) == nil)
    }

    @Test func launchSpecCarriesEachAgentsFolder() {
        let profile = AgentProfile(name: "Acme", claudeConfigDir: "~/.claude-acme", codexHome: "/tmp/codex-acme",
                                   antigravityDir: "~/.gemini-acme", environment: ["HTTPS_PROXY": "http://proxy"])
        let claude = AgentLaunchSpec.claude(executable: "claude", profile: profile)
        #expect(claude.environment == ["CLAUDE_CONFIG_DIR": home + "/.claude-acme", "HTTPS_PROXY": "http://proxy"])
        let codex = AgentLaunchSpec.codex(executable: "codex", profile: profile)
        #expect(codex.environment["CODEX_HOME"] == "/tmp/codex-acme")
        let agy = AgentLaunchSpec.antigravity(executable: "agy", profile: profile)
        #expect(agy.arguments == ["acp", "--gemini-dir", home + "/.gemini-acme"])
        #expect(agy.environment == ["HTTPS_PROXY": "http://proxy"])
        // An empty folder keeps that agent's default account.
        #expect(AgentLaunchSpec.claude(executable: "claude", profile: AgentProfile(name: "X")).environment.isEmpty)
        #expect(AgentLaunchSpec.claude(executable: "claude", profile: profile) != AgentLaunchSpec.claude(executable: "claude"))
    }

    @Test func roundTripsThroughSettings() {
        let profile = AgentProfile(name: "Acme", folders: ["~/work"], codexHome: "~/.codex-acme", environment: ["A": "1"])
        #expect(AgentProfile.list(AgentProfile.settingValue([profile])) == [profile])
        #expect(AgentProfile.list(.array([.object(["name": .string("  ")])])).isEmpty)
    }

    @Test func suggestionsNeverShareAnotherProfilesFolder() {
        let name = "Zz Pre Test \(UUID().uuidString.prefix(8))"
        let first = AgentProfile.suggested(name: name)
        // A renamed profile still holding these folders, or a name with the same slug.
        let second = AgentProfile.suggested(name: name.uppercased(), avoiding: AgentProfile.configFolders(of: [first]))
        #expect(second.codexHome != first.codexHome)
        #expect(second.codexHome == first.codexHome + "-2")
    }

    @Test func renamingKeepsFoldersThatArentFreshSuggestions() {
        let name = "Zz Pre Test \(UUID().uuidString.prefix(8))"
        var profile = AgentProfile.suggested(name: name)
        profile.codexHome = "~/custom-codex"
        let renamed = profile.renamed(to: name + " B", avoiding: [])
        // Not on disk yet, so the suggestion follows the name; a typed folder never moves.
        #expect(renamed.claudeConfigDir == AgentProfile.suggested(name: name + " B").claudeConfigDir)
        #expect(renamed.codexHome == "~/custom-codex")
        #expect(renamed.name == name + " B")
    }
}
