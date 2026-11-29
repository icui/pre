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

/// A named way to chat, independent of who answers (DESIGN.md §Agents, "modes"): autonomy,
/// pinned skills (`SKILL.md`), optional extra instructions, and an optional suggested provider,
/// model and effort. The model button picks the provider; a mode works with any provider that can
/// honor its autonomy. Built-in modes (`Ask`, `Plan`, `Code`) are always offered; entries from the
/// `agent.chatProfiles` setting customize them, and instruction-only user profiles become skills.
///
/// Settings format (global or `.pre/settings.json`):
///
///     "agent.chatProfiles": [
///       {"name": "Plan", "skills": ["plan", "architecture"], "provider": "claude"},
///       {"name": "Deep Work", "provider": "claude", "model": "fable", "effort": "high"}
///     ]
public struct ChatProfile: Identifiable, Hashable, Codable, Sendable {
    public var name: String
    /// The provider a new chat with this profile starts with; nil keeps the chat's (or the default) provider.
    public var provider: ChatProvider?
    public var autonomy: ChatAutonomy
    /// Bundled or user skill names (`SKILL.md`) pinned whenever a message is sent in this mode.
    public var skills: [String]
    /// Extra inline instructions added alongside pinned skills for every message sent with this profile.
    public var instructions: String
    /// What the profile is for, shown under its name in menus and Settings.
    public var summary: String
    /// The model new chats with this profile start with (`--model` value); nil uses the workspace setting.
    public var model: String?
    /// The thinking effort new chats with this profile start with; nil uses the workspace setting.
    public var effort: String?

    public var id: String { name }

    public init(name: String, provider: ChatProvider? = nil, autonomy: ChatAutonomy = .edits,
                skills: [String] = [], instructions: String = "",
                summary: String = "", model: String? = nil, effort: String? = nil) {
        self.name = name
        self.provider = provider
        self.autonomy = autonomy
        self.skills = skills.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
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

    public static let builtInNames: Set<String> = [askName.lowercased(), planName.lowercased(), codeName.lowercased()]

    public var isBuiltInMode: Bool {
        Self.builtInNames.contains(name.lowercased())
    }

    /// True for a non-built-in `agent.chatProfiles` entry that only adds instructions (no provider,
    /// model, effort, edits autonomy, or pinned skills). Per PLAN step 19c, these become skills
    /// rather than extra modes in the mode menu.
    public var isInstructionOnlySkill: Bool {
        !isBuiltInMode
            && autonomy == .readOnly
            && provider == nil
            && model == nil
            && effort == nil
            && skills.isEmpty
            && !instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Converts this profile's inline instructions into an `AgentSkill`.
    public func asSkill() -> AgentSkill? {
        let body = instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, !body.isEmpty else { return nil }
        return AgentSkill(name: trimmedName, description: summary, body: body, fileURL: nil, source: .profile)
    }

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

    /// Drafts and revises a project plan in the shape `ProjectPlan.parse` reads (backed by bundled `plan/SKILL.md`).
    public static let plan = ChatProfile(
        name: planName, autonomy: .readOnly,
        skills: ["plan"],
        summary: "Draft goal, ordered steps and blockers; save the plan to the project.")

    /// Works in the main folder with the provider's tools and permission settings.
    public static let code = ChatProfile(
        name: codeName, provider: .claude, autonomy: .edits,
        summary: "Reads files, runs commands and edits, as the agent's permission settings allow.")

    public static let builtIn: [ChatProfile] = [ask, plan, code]
}

/// The modes a window offers, read from settings, with any instruction-only user profiles
/// converted to skills and any problems found.
public struct ChatProfiles: Equatable, Sendable {
    public private(set) var profiles: [ChatProfile]
    /// Instruction-only custom `agent.chatProfiles` entries converted into skills (PLAN step 19c).
    public private(set) var extractedSkills: [AgentSkill]
    public private(set) var problems: [String]

    public init(setting: SettingValue?) {
        var profiles = ChatProfile.builtIn
        var extractedSkills: [AgentSkill] = []
        var problems: [String] = []
        let items: [SettingValue] = switch setting {
        case .array(let items)?: items
        case .object?: [setting!]
        default: []
        }
        for (index, item) in items.enumerated() {
            switch Self.parsed(from: item) {
            case .success(let parsed):
                var profile = parsed.profile
                if let existing = profiles.firstIndex(where: { $0.name.caseInsensitiveCompare(profile.name) == .orderedSame }) {
                    let base = profiles[existing]
                    if !parsed.hasExplicitSkills { profile.skills = base.skills }
                    if !parsed.hasExplicitSummary { profile.summary = base.summary }
                    profiles[existing] = profile
                } else if profile.isInstructionOnlySkill, let skill = profile.asSkill() {
                    extractedSkills.append(skill)
                } else {
                    profiles.append(profile)
                }
            case .failure(let error):
                problems.append("agent.chatProfiles[\(index)]: \(error.message)")
            }
        }
        self.profiles = profiles
        self.extractedSkills = extractedSkills
        self.problems = problems
    }

    public init(_ profiles: [ChatProfile], extractedSkills: [AgentSkill] = []) {
        self.profiles = profiles
        self.extractedSkills = extractedSkills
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

    private struct ParsedEntry {
        var profile: ChatProfile
        var hasExplicitSkills: Bool
        var hasExplicitSummary: Bool
    }

    private static func parsed(from value: SettingValue) -> Result<ParsedEntry, ProfileError> {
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
        var skills: [String] = []
        let hasExplicitSkills = object["skills"] != nil
        if let rawSkills = object["skills"] {
            guard case .array(let items) = rawSkills else {
                return .failure(ProfileError("\(name): \"skills\" must be an array of skill names"))
            }
            for entry in items {
                guard let skillName = entry.stringValue else {
                    return .failure(ProfileError("\(name): \"skills\" entries must be strings"))
                }
                let trimmed = skillName.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { skills.append(trimmed) }
            }
        }
        let profile = ChatProfile(name: name, provider: provider, autonomy: autonomy,
                                  skills: skills,
                                  instructions: object["instructions"]?.stringValue ?? "",
                                  summary: object["summary"]?.stringValue ?? "",
                                  model: object["model"]?.stringValue, effort: object["effort"]?.stringValue)
        return .success(ParsedEntry(profile: profile,
                                    hasExplicitSkills: hasExplicitSkills,
                                    hasExplicitSummary: object["summary"] != nil))
    }

    /// The setting value for a list of custom profiles (what Settings writes).
    public static func settingValue(_ profiles: [ChatProfile]) -> SettingValue {
        .array(profiles.map { profile in
            var object: [String: SettingValue] = ["name": .string(profile.name), "autonomy": .string(profile.autonomy.rawValue)]
            if let provider = profile.provider { object["provider"] = .string(provider.rawValue) }
            let builtInDefaultSkills = ChatProfile.builtIn.first { $0.name.caseInsensitiveCompare(profile.name) == .orderedSame }?.skills ?? []
            if !profile.skills.isEmpty || !builtInDefaultSkills.isEmpty {
                object["skills"] = .array(profile.skills.map(SettingValue.string))
            }
            if !profile.instructions.isEmpty { object["instructions"] = .string(profile.instructions) }
            if !profile.summary.isEmpty { object["summary"] = .string(profile.summary) }
            if let model = profile.model { object["model"] = .string(model) }
            if let effort = profile.effort { object["effort"] = .string(effort) }
            return .object(object)
        })
    }
}
