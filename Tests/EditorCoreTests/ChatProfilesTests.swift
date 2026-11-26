import Foundation
import Testing
@testable import EditorCore

struct ChatProfilesTests {
    @Test func builtInProfilesWithoutSettings() {
        let profiles = ChatProfiles(setting: nil)
        #expect(profiles.profiles.map(\.name) == ["Ask", "Plan", "Claude", "Fixture"])
        #expect(profiles.problems.isEmpty)
    }

    @Test func customProfilesAppendOrReplaceBuiltIns() {
        let setting = SettingValue.array([
            .object(["name": .string("Reviewer"), "instructions": .string("Point out bugs first.")]),
            .object(["name": .string("plan"), "provider": .string("fixture")]),
            .object(["provider": .string("onDevice")]),
            .object(["name": .string("Codex"), "provider": .string("codex")]),
        ])
        let profiles = ChatProfiles(setting: setting)
        #expect(profiles.profiles.map(\.name) == ["Ask", "plan", "Claude", "Fixture", "Reviewer"])
        #expect(profiles.profile(named: "reviewer")?.provider == .onDevice)
        #expect(profiles.profile(named: "Plan")?.provider == .fixture)
        #expect(profiles.problems.count == 2)
        #expect(profiles.problems[0].contains("missing \"name\""))
        #expect(profiles.problems[1].contains("unknown provider \"codex\""))
    }

    @Test func settingValueRoundTrips() {
        let custom = [ChatProfile(name: "Reviewer", provider: .fixture, instructions: "Be brief.", summary: "Reviews"),
                      ChatProfile(name: "Deep", provider: .claude, model: "fable", effort: "high")]
        let profiles = ChatProfiles(setting: ChatProfiles.settingValue(custom))
        #expect(profiles.profile(named: "Reviewer") == custom[0])
        #expect(profiles.profile(named: "Deep") == custom[1])
    }

    @Test func defaultProfileFollowsSettingAndAvailability() {
        let profiles = ChatProfiles(setting: nil)
        #expect(profiles.defaultProfile(preferred: "", onDeviceAvailable: true).name == "Ask")
        #expect(profiles.defaultProfile(preferred: "", onDeviceAvailable: false).name == "Fixture")
        #expect(profiles.defaultProfile(preferred: "plan", onDeviceAvailable: true).name == "Plan")
        // An on-device profile can't start while the model is unavailable.
        #expect(profiles.defaultProfile(preferred: "Plan", onDeviceAvailable: false).name == "Fixture")
    }

    @Test func profileSwitchKeepsProviderAfterFirstMessage() {
        let profiles = ChatProfiles(setting: nil)
        var session = ChatSession(id: "chat:1", title: "New Chat", provider: .onDevice)
        #expect(session.profile == "Ask")
        #expect(profiles.choices(for: session).count == 4)
        var switched = session.select(.fixture)
        #expect(switched)
        #expect(session.provider == .fixture && session.detail == "Fixture")
        switched = session.select(.plan)
        #expect(switched)
        #expect(session.detail == "Plan")
        session.send(ChatDraft(text: "Plan the release"))
        #expect(session.messages.last?.profile == "Plan")
        #expect(profiles.choices(for: session).map(\.name) == ["Ask", "Plan"])
        switched = session.select(.fixture)
        #expect(!switched)
        #expect(session.provider == .onDevice)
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
