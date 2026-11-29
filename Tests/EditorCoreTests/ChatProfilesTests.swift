import Foundation
import Testing
@testable import EditorCore

struct ChatProfilesTests {
    @Test func builtInProfilesWithoutSettings() {
        let profiles = ChatProfiles(setting: nil)
        #expect(profiles.profiles.map(\.name) == ["Ask", "Plan", "Code"])
        #expect(profiles.profiles.map(\.autonomy) == [.readOnly, .readOnly, .edits])
        #expect(profiles.profiles.map(\.provider) == [nil, nil, .claude])
        #expect(profiles.profile(named: "Plan")?.skills == ["plan"])
        #expect(profiles.profile(named: "Plan")?.instructions == "")
        #expect(profiles.extractedSkills.isEmpty)
        #expect(profiles.problems.isEmpty)
    }

    @Test func instructionOnlyEntriesBecomeSkillsAndBuiltInsInheritSkills() {
        let setting = SettingValue.array([
            .object(["name": .string("Reviewer"), "instructions": .string("Point out bugs first.")]),
            .object(["name": .string("plan"), "provider": .string("fixture")]),
            .object(["provider": .string("onDevice")]),
            .object(["name": .string("Mystery"), "provider": .string("mystery")]),
            .object(["name": .string("Odd"), "autonomy": .string("everything")]),
        ])
        let profiles = ChatProfiles(setting: setting)
        // Instruction-only Reviewer becomes an extracted skill; built-in modes stay Ask/Plan/Code.
        #expect(profiles.profiles.map(\.name) == ["Ask", "plan", "Code"])
        #expect(profiles.profile(named: "Reviewer") == nil)
        #expect(profiles.extractedSkills.count == 1)
        #expect(profiles.extractedSkills[0].name == "Reviewer")
        #expect(profiles.extractedSkills[0].body == "Point out bugs first.")
        #expect(profiles.extractedSkills[0].source == .profile)
        // Overriding Plan's provider preserves its bundled `plan` skill.
        #expect(profiles.profile(named: "Plan")?.provider == .fixture)
        #expect(profiles.profile(named: "Plan")?.skills == ["plan"])
        #expect(profiles.problems.count == 3)
        #expect(profiles.problems[0].contains("missing \"name\""))
        #expect(profiles.problems[1].contains("unknown provider \"mystery\""))
        #expect(profiles.problems[2].contains("unknown autonomy \"everything\""))
    }

    /// Entries written before autonomy existed: edits only when they named a CLI agent.
    @Test func oldEntriesGetAutonomyFromTheirProvider() {
        let profiles = ChatProfiles(setting: .array([
            .object(["name": .string("Reviewer"), "provider": .string("onDevice")]),
            .object(["name": .string("Deep"), "provider": .string("claude"), "model": .string("fable")]),
            .object(["name": .string("Plain")]),
        ]))
        #expect(profiles.profile(named: "Reviewer")?.autonomy == .readOnly)
        #expect(profiles.profile(named: "Reviewer")?.provider == .onDevice)
        #expect(profiles.profile(named: "Deep")?.autonomy == .edits)
        #expect(profiles.profile(named: "Plain")?.autonomy == .readOnly)
    }

    @Test func settingValueRoundTrips() {
        let custom = [ChatProfile(name: "Reviewer", provider: .fixture, autonomy: .readOnly,
                                  skills: ["plan", "review"], instructions: "Be brief.", summary: "Reviews"),
                      ChatProfile(name: "Deep", provider: .claude, model: "fable", effort: "high"),
                      ChatProfile(name: "Any", autonomy: .edits)]
        let profiles = ChatProfiles(setting: ChatProfiles.settingValue(custom))
        for profile in custom { #expect(profiles.profile(named: profile.name) == profile) }
    }

    @Test func defaultProfileAndProvider() {
        let profiles = ChatProfiles(setting: nil)
        #expect(profiles.defaultProfile(preferred: "").name == "Ask")
        #expect(profiles.defaultProfile(preferred: "plan").name == "Plan")
        #expect(profiles.defaultProfile(preferred: "Claude").name == "Code") // old built-in name
        #expect(profiles.defaultProfile(preferred: "Nope").name == "Ask")
        func provider(_ profile: ChatProfile, _ preferred: String, _ onDevice: Bool) -> ChatProvider {
            ChatProfiles.provider(for: profile, preferred: preferred, onDeviceAvailable: onDevice)
        }
        #expect(provider(.ask, "", true) == .onDevice)
        #expect(provider(.ask, "onDevice", false) == .fixture)
        #expect(provider(.plan, "claude", true) == .claude)
        #expect(provider(.code, "onDevice", true) == .claude) // suggested
        // An edits profile without a suggestion can't run on device.
        #expect(provider(ChatProfile(name: "Fix"), "onDevice", true) == .claude)
    }

    @Test func profileSwitchesAnytimeProviderOnlyBeforeFirstMessage() {
        let profiles = ChatProfiles(setting: nil)
        var session = ChatSession(id: "chat:1", title: "New Chat", provider: .onDevice)
        #expect(session.profile == "Ask" && session.detail == "On-device")
        // Code suggests Claude, so before the first message the provider follows.
        let ok1 = session.select(.code)
        #expect(ok1)
        #expect(session.provider == .claude && session.detail == "Code · Claude")
        // Choosing the on-device model drops a profile it can't honor back to Ask.
        session.model = "opus"
        let ok2 = session.select(provider: .onDevice, profiles: profiles)
        #expect(ok2)
        #expect(session.provider == .onDevice && session.profile == "Ask" && session.model == nil)
        let ok3 = session.select(.plan)
        #expect(ok3)
        session.send(ChatDraft(text: "Plan the release"))
        #expect(session.messages.last?.profile == "Plan")
        // After the first message the provider is fixed; Code can't run on device.
        let ok4 = session.select(provider: .claude, profiles: profiles)
        #expect(!ok4)
        let ok5 = session.select(.code)
        #expect(!ok5)
        #expect(session.provider == .onDevice && session.profile == "Plan")
        let ok6 = session.select(.ask)
        #expect(ok6)
        #expect(ChatProfile.code.unavailableReason(on: .onDevice) != nil)
        #expect(ChatProfile.code.unavailableReason(on: .fixture) == nil)
    }

    @Test func oldBuiltInNamesMigrate() {
        #expect(ChatSession(id: "chat:1", title: "x", provider: .claude, profile: "Claude").profile == "Code")
        #expect(ChatSession(id: "chat:2", title: "x", provider: .fixture, profile: "Fixture").profile == "Ask")
        #expect(ChatSession(id: "chat:3", title: "x", provider: .onDevice, profile: "Plan").profile == "Plan")
    }

    @Test func profileInstructionsJoinThePrompt() {
        let request = ChatTurnRequest(history: [], message: ChatDraft(text: "Plan it"), profile: .plan)
        let instructions = ChatPromptBuilder.instructions(for: request)
        #expect(instructions.hasPrefix(ChatPromptBuilder.instructions))
        #expect(instructions.contains("Goal: <one sentence>"))
        #expect(ChatPromptBuilder.instructions(for: ChatTurnRequest(history: [], message: ChatDraft(text: "x"), profile: .ask))
            == ChatPromptBuilder.instructions)
    }
}
