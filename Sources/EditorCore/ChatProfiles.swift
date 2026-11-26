import Foundation

/// What a chat profile lets the agent do. Pre enforces it through the provider's own
/// permission flags, not by asking the model.
public enum ChatAutonomy: String, Codable, Hashable, Sendable, CaseIterable {
    /// Reads and answers; never edits files or runs commands (Claude: plan mode, edit tools off).
    case readOnly
    /// May edit files and run commands as the provider's permission settings allow.
    case edits

    public var displayName: String {
        switch self {
        case .readOnly: "Read only"
        case .edits: "Edits"
        }
    }
}

/// A named way to chat, independent of who answers (DESIGN.md §Agents, "modes"): standing
/// instructions, autonomy, and an optional suggested provider, model and effort. The model
/// button picks the provider; a profile works with any provider that can honor its autonomy.
/// Built-in profiles are always offered; profiles from the `agent.chatProfiles` setting follow
/// them, and one with a built-in's name replaces it.
///
/// Settings format (global or `.pre/settings.json`):
///
///     "agent.chatProfiles": [
///       {"name": "Reviewer", "autonomy": "readOnly", "instructions": "Point out bugs first."},
///       {"name": "Deep Work", "provider": "claude", "model": "fable", "effort": "high"}
///     ]
public struct ChatProfile: Identifiable, Hashable, Codable, Sendable {
    public var name: String
    /// The provider a new chat with this profile starts with; nil keeps the chat's (or the default) provider.
    public var provider: ChatProvider?
    public var autonomy: ChatAutonomy
    /// Added to the provider's own instructions for every message sent with this profile.
    public var instructions: String
    /// What the profile is for, shown under its name in menus and Settings.
    public var summary: String
    /// The model new chats with this profile start with (`--model` value); nil uses the workspace setting.
    public var model: String?
    /// The thinking effort new chats with this profile start with; nil uses the workspace setting.
    public var effort: String?

    public var id: String { name }

    public init(name: String, provider: ChatProvider? = nil, autonomy: ChatAutonomy = .edits, instructions: String = "",
                summary: String = "", model: String? = nil, effort: String? = nil) {
        self.name = name
        self.provider = provider
        self.autonomy = autonomy
        self.instructions = instructions
        self.summary = summary
        self.model = model?.isEmpty == true ? nil : model
        self.effort = effort?.isEmpty == true ? nil : effort
    }

    /// Why this profile can't run on a provider, or nil when it can.
    public func unavailableReason(on provider: ChatProvider) -> String? {
        guard autonomy == .edits, !provider.canEdit else { return nil }
        return "\(provider.displayName) can't edit files or run commands."
    }

    public static let askName = "Ask"
    public static let planName = "Plan"
    public static let codeName = "Code"

    /// Built-in profiles from before profiles were independent of provider (archives, settings).
    /// Temporary migration, listed in docs/TEMPORARY.md.
    public static func migratedName(_ name: String) -> String {
        switch name.lowercased() {
        case "claude": codeName
        case "fixture": askName
        default: name
        }
    }

    public static let ask = ChatProfile(
        name: askName, autonomy: .readOnly,
        summary: "Questions about code or Pre; reads, never edits.")

    /// Drafts and revises a project plan in the shape `ProjectPlan.parse` reads.
    public static let plan = ChatProfile(
        name: planName, autonomy: .readOnly,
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

    /// Works in the main folder with the provider's tools and permission settings.
    public static let code = ChatProfile(
        name: codeName, provider: .claude, autonomy: .edits,
        summary: "Reads files, runs commands and edits, as the agent's permission settings allow.")

    public static let builtIn: [ChatProfile] = [ask, plan, code]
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

    /// The profile a new chat starts with: the `agent.chatProfile` setting when it names a profile, else Ask.
    public func defaultProfile(preferred: String) -> ChatProfile {
        profile(named: ChatProfile.migratedName(preferred)) ?? profile(named: ChatProfile.askName) ?? .ask
    }

    /// The provider a new chat with `profile` starts with: the profile's suggestion, else the
    /// `agent.defaultProvider` setting, with the on-device model only while it's available
    /// (the fixture transcript otherwise, so the chat view always works), and Claude Code when
    /// the choice can't honor the profile.
    public static func provider(for profile: ChatProfile, preferred: String, onDeviceAvailable: Bool) -> ChatProvider {
        if let suggested = profile.provider { return suggested }
        var provider = ChatProvider(rawValue: preferred) ?? .onDevice
        if provider == .onDevice, !onDeviceAvailable { provider = .fixture }
        return profile.unavailableReason(on: provider) == nil ? provider : .claude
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
        var provider: ChatProvider?
        if let rawProvider = object["provider"]?.stringValue, !rawProvider.isEmpty {
            guard let known = ChatProvider(rawValue: rawProvider) else {
                let names = ChatProvider.allCases.map { "\"\($0.rawValue)\"" }.joined(separator: ", ")
                return .failure(ProfileError("\(name): unknown provider \"\(rawProvider)\" (expected \(names))"))
            }
            provider = known
        }
        let autonomy: ChatAutonomy
        if let rawAutonomy = object["autonomy"]?.stringValue, !rawAutonomy.isEmpty {
            guard let known = ChatAutonomy(rawValue: rawAutonomy) else {
                return .failure(ProfileError("\(name): unknown autonomy \"\(rawAutonomy)\" (expected \"readOnly\" or \"edits\")"))
            }
            autonomy = known
        } else {
            // Profiles written before autonomy existed: edits only when they named a CLI agent.
            autonomy = provider?.agentProvider != nil ? .edits : .readOnly
        }
        return .success(ChatProfile(name: name, provider: provider, autonomy: autonomy,
                                    instructions: object["instructions"]?.stringValue ?? "",
                                    summary: object["summary"]?.stringValue ?? "",
                                    model: object["model"]?.stringValue, effort: object["effort"]?.stringValue))
    }

    /// The setting value for a list of custom profiles (what Settings writes).
    public static func settingValue(_ profiles: [ChatProfile]) -> SettingValue {
        .array(profiles.map { profile in
            var object: [String: SettingValue] = ["name": .string(profile.name), "autonomy": .string(profile.autonomy.rawValue)]
            if let provider = profile.provider { object["provider"] = .string(provider.rawValue) }
            if !profile.instructions.isEmpty { object["instructions"] = .string(profile.instructions) }
            if !profile.summary.isEmpty { object["summary"] = .string(profile.summary) }
            if let model = profile.model { object["model"] = .string(model) }
            if let effort = profile.effort { object["effort"] = .string(effort) }
            return .object(object)
        })
    }
}
