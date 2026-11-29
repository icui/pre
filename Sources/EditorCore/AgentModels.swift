import Foundation

/// A model an agent CLI offers, as the CLI itself reports it (Claude Code's `initialize`
/// response lists `models`), so Pre shows the installed tool's choices instead of its own list.
public struct AgentModelOption: Identifiable, Hashable, Codable, Sendable {
    /// What `--model` takes (`opus`, `claude-fable-5-1`, or `default`).
    public var value: String
    public var displayName: String
    public var description: String
    /// Thinking effort levels `--effort` accepts for this model, lowest first; empty when it has none.
    public var effortLevels: [String]

    public var id: String { value }

    public init(value: String, displayName: String, description: String = "", effortLevels: [String] = []) {
        self.value = value
        self.displayName = displayName
        self.description = description
        self.effortLevels = effortLevels
    }

    /// The CLI's own default, sent as no `--model` at all.
    public static let defaultValue = "default"

    public var isDefault: Bool { value == Self.defaultValue }

    /// Effort labels for the slider and menus.
    public static func effortLabel(_ level: String?) -> String {
        switch level {
        case nil, "": "Default"
        case "low": "Low"
        case "medium": "Medium"
        case "high": "High"
        case "xhigh": "Extra High"
        case "max": "Max"
        case let other?: other.capitalized
        }
    }

    /// Effort levels Claude Code 2.1.329 accepts, offered until a run reports the real ones.
    public static let claudeEffortLevels = ["low", "medium", "high", "xhigh", "max"]

    /// Effort levels Codex and Antigravity accept by default.
    public static let standardEffortLevels = ["low", "medium", "high", "xhigh"]

    /// Effort levels offered for a provider in profile/settings pickers (`nil` means any provider).
    public static func effortLevels(for provider: ChatProvider?) -> [String] {
        switch provider {
        case .claude, nil: claudeEffortLevels
        case .codex, .antigravity: standardEffortLevels
        case .onDevice, .fixture: []
        }
    }

    /// Shown before the first Claude run reports its list: the CLI's aliases, labeled by alias.
    public static let claudeAliases: [AgentModelOption] = [
        AgentModelOption(value: defaultValue, displayName: "Default", description: "Claude Code's default model",
                         effortLevels: claudeEffortLevels),
        AgentModelOption(value: "opus", displayName: "Opus", effortLevels: claudeEffortLevels),
        AgentModelOption(value: "sonnet", displayName: "Sonnet", effortLevels: claudeEffortLevels),
        AgentModelOption(value: "fable", displayName: "Fable", effortLevels: claudeEffortLevels),
        AgentModelOption(value: "haiku", displayName: "Haiku", effortLevels: claudeEffortLevels),
    ]

    /// What the model button lists for a provider before (or without) a CLI report.
    public static func builtInModels(for provider: ChatProvider) -> [AgentModelOption] {
        switch provider {
        case .codex: [AgentModelOption(value: defaultValue, displayName: "Codex Default", effortLevels: standardEffortLevels)]
        case .claude: claudeAliases
        // Until a session reports the account's models (`configOptions`), only the CLI's own choice.
        case .antigravity: [AgentModelOption(value: defaultValue, displayName: "Antigravity Default",
                                             description: "The model chosen in Antigravity's own settings",
                                             effortLevels: standardEffortLevels)]
        case .onDevice: [AgentModelOption(value: defaultValue, displayName: "On-Device",
                                          description: "Apple's on-device model; answers only")]
        case .fixture: [AgentModelOption(value: defaultValue, displayName: "Fixture",
                                         description: "Replays a recorded transcript")]
        }
    }

    /// Visible choices in the installed Codex CLI's models_cache.json, in catalog order.
    public static func codexModels(from data: Data) -> [AgentModelOption] {
        decodedCodexCatalog(from: data) ?? []
    }

    /// A missing or unreadable catalog cannot confirm which models were retired.
    public static func decodedCodexCatalog(from data: Data) -> [AgentModelOption]? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = object["models"] as? [Any] else { return nil }
        var seen: Set<String> = [defaultValue]
        return rows.compactMap { row in
            guard let model = row as? [String: Any], model["visibility"] as? String == "list",
                  let slug = model["slug"] as? String, !slug.isEmpty, seen.insert(slug).inserted else { return nil }
            let levels = model["supported_reasoning_levels"] as? [[String: Any]] ?? []
            return AgentModelOption(value: slug, displayName: model["display_name"] as? String ?? slug,
                                    description: model["description"] as? String ?? "",
                                    effortLevels: levels.compactMap { $0["effort"] as? String })
        }
    }

    /// Parses `models` from Claude Code's `initialize` `control_response` body.
    static func claudeModels(from response: [String: Any]) -> [AgentModelOption] {
        guard let models = AgentJSON.array(response, "models") else { return [] }
        return models.compactMap { item in
            guard let model = item as? [String: Any], let value = AgentJSON.string(model, "value"), !value.isEmpty else {
                return nil
            }
            let efforts = (AgentJSON.bool(model, "supportsEffort") ?? false)
                ? (model["supportedEffortLevels"] as? [String] ?? []) : []
            return AgentModelOption(value: value, displayName: AgentJSON.string(model, "displayName") ?? value,
                                    description: AgentJSON.string(model, "description") ?? "", effortLevels: efforts)
        }
    }
}

/// A chat's model and effort: the composer's choice, else its profile's default, else the
/// workspace setting (`agent.<provider>.model` / `agent.<provider>.effort`), else the CLI's default.
public enum AgentModelChoice {
    /// The `--model` / `--effort` values to send; nil means "leave it to the next layer".
    public static func resolve(chat: String?, profile: String?, setting: String?) -> String? {
        for value in [chat, profile, setting] {
            if let value = value?.trimmingCharacters(in: .whitespaces), !value.isEmpty {
                return value == AgentModelOption.defaultValue ? nil : value
            }
        }
        return nil
    }

    /// The option for a model value, matching aliases and resolved IDs; a value the catalog
    /// doesn't list (typed in Settings) still gets a row.
    public static func option(for value: String?, in catalog: [AgentModelOption]) -> AgentModelOption {
        let value = value?.isEmpty == false ? value! : AgentModelOption.defaultValue
        return catalog.first { $0.value == value }
            ?? AgentModelOption(value: value, displayName: value, effortLevels: catalog.first(where: \.isDefault)?.effortLevels ?? [])
    }
}
