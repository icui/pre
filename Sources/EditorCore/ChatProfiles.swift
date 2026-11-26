import Foundation

/// A named way to chat: a provider plus standing instructions (DESIGN.md §Agents, "different
/// tools for different tasks"). Built-in profiles are always offered; profiles from the
/// `agent.chatProfiles` setting follow them, and one with a built-in's name replaces it.
///
/// Settings format (global or `.pre/settings.json`):
///
///     "agent.chatProfiles": [
///       {"name": "Reviewer", "provider": "onDevice", "instructions": "Point out bugs first."},
///       {"name": "Deep Work", "provider": "claude", "model": "fable", "effort": "high"}
///     ]
public struct ChatProfile: Identifiable, Hashable, Codable, Sendable {
    public var name: String
    public var provider: ChatProvider
    /// Added to the provider's own instructions for every message sent with this profile.
    public var instructions: String
    /// What the profile is for, shown under its name in menus and Settings.
    public var summary: String
    /// The model new chats with this profile start with (`--model` value); nil uses the workspace setting.
    public var model: String?
    /// The thinking effort new chats with this profile start with; nil uses the workspace setting.
    public var effort: String?

    public var id: String { name }

    public init(name: String, provider: ChatProvider, instructions: String = "", summary: String = "",
                model: String? = nil, effort: String? = nil) {
        self.name = name
        self.provider = provider
        self.instructions = instructions
        self.summary = summary
        self.model = model?.isEmpty == true ? nil : model
        self.effort = effort?.isEmpty == true ? nil : effort
    }

    public static let askName = "Ask"
    public static let planName = "Plan"
    public static let fixtureName = "Fixture"
    public static let claudeName = "Claude"

    public static let ask = ChatProfile(
        name: askName, provider: .onDevice,
        summary: "Questions about code or Pre, answered on device.")

    /// Drafts and revises a project plan in the shape `ProjectPlan.parse` reads.
    public static let plan = ChatProfile(
        name: planName, provider: .onDevice,
        instructions: """
            Help the user plan their project. Reply with a plan in exactly this Markdown shape, then at most \
            two short sentences of open questions:
            Goal: <one sentence>
            Steps:
            1. <step title> — Done when: <how to tell it works>
            Blockers:
            - <what is blocked and on what> (or "- None")
            Keep 2 to 7 steps in priority order. When the user asks for changes, reply with the whole revised plan.
            """,
        summary: "Draft goal, ordered steps and blockers; save the plan to the project.")

    public static let fixture = ChatProfile(
        name: fixtureName, provider: .fixture,
        summary: "Replays a recorded transcript to try the chat view without a model.")

    /// Claude Code working in the main folder with its own tools and permission settings.
    public static let claude = ChatProfile(
        name: claudeName, provider: .claude,
        summary: "Claude Code works in this folder: it reads files, runs commands and edits.")

    public static let builtIn: [ChatProfile] = [ask, plan, claude, fixture]
}

/// The profiles a window offers, read from settings, with any problems found.
public struct ChatProfiles: Equatable, Sendable {
    public private(set) var profiles: [ChatProfile]
    public private(set) var problems: [String]

    public init(setting: SettingValue?) {
        var profiles = ChatProfile.builtIn
        var problems: [String] = []
        let items: [SettingValue] = switch setting {
        case .array(let items)?: items
        case .object?: [setting!]
        default: []
        }
        for (index, item) in items.enumerated() {
            switch Self.profile(from: item) {
            case .success(let profile):
                if let existing = profiles.firstIndex(where: { $0.name.caseInsensitiveCompare(profile.name) == .orderedSame }) {
                    profiles[existing] = profile
                } else {
                    profiles.append(profile)
                }
            case .failure(let error):
                problems.append("agent.chatProfiles[\(index)]: \(error.message)")
            }
        }
        self.profiles = profiles
        self.problems = problems
    }

    public init(_ profiles: [ChatProfile]) {
        self.profiles = profiles
        self.problems = []
    }

    public func profile(named name: String) -> ChatProfile? {
        profiles.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// Profiles a chat can switch to: any before the first message, then only those with the
    /// chat's provider (a provider keeps its own session).
    public func choices(for session: ChatSession) -> [ChatProfile] {
        session.messages.isEmpty ? profiles : profiles.filter { $0.provider == session.provider }
    }

    /// The profile a new chat starts with: the `agent.chatProfile` setting when it names an
    /// available profile, else Ask while the on-device model is available, else Fixture.
    public func defaultProfile(preferred: String, onDeviceAvailable: Bool) -> ChatProfile {
        if let named = profile(named: preferred), named.provider != .onDevice || onDeviceAvailable { return named }
        if onDeviceAvailable, let ask = profile(named: ChatProfile.askName) { return ask }
        return profile(named: ChatProfile.fixtureName) ?? .fixture
    }

    struct ProfileError: Error {
        let message: String
        init(_ message: String) { self.message = message }
    }

    static func profile(from value: SettingValue) -> Result<ChatProfile, ProfileError> {
        guard let object = value.objectValue else { return .failure(ProfileError("expected an object")) }
        guard let name = object["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
            return .failure(ProfileError("missing \"name\""))
        }
        let rawProvider = object["provider"]?.stringValue ?? ChatProvider.onDevice.rawValue
        guard let provider = ChatProvider(rawValue: rawProvider) else {
            let known = ChatProvider.allCases.map { "\"\($0.rawValue)\"" }.joined(separator: ", ")
            return .failure(ProfileError("\(name): unknown provider \"\(rawProvider)\" (expected \(known))"))
        }
        return .success(ChatProfile(name: name, provider: provider,
                                    instructions: object["instructions"]?.stringValue ?? "",
                                    summary: object["summary"]?.stringValue ?? "",
                                    model: object["model"]?.stringValue, effort: object["effort"]?.stringValue))
    }

    /// The setting value for a list of custom profiles (what Settings writes).
    public static func settingValue(_ profiles: [ChatProfile]) -> SettingValue {
        .array(profiles.map { profile in
            var object: [String: SettingValue] = ["name": .string(profile.name), "provider": .string(profile.provider.rawValue)]
            if !profile.instructions.isEmpty { object["instructions"] = .string(profile.instructions) }
            if !profile.summary.isEmpty { object["summary"] = .string(profile.summary) }
            if let model = profile.model { object["model"] = .string(model) }
            if let effort = profile.effort { object["effort"] = .string(effort) }
            return .object(object)
        })
    }
}
