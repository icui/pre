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
    /// The CLI's own explanation of each level, by level; only Codex reports them.
    public var effortDescriptions: [String: String]?

    public var id: String { value }

    public init(value: String, displayName: String, description: String = "", effortLevels: [String] = [],
                effortDescriptions: [String: String]? = nil) {
        self.value = value
        self.displayName = displayName
        self.description = description
        self.effortLevels = effortLevels
        self.effortDescriptions = effortDescriptions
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

    /// What a level does: the CLI's own text when it reports one, else the vendor's wording for it.
    public func effortDescription(_ level: String?, provider: ChatProvider) -> String? {
        guard let level else { return "Leaves the choice to \(provider.displayName)" }
        if let reported = effortDescriptions?[level] { return reported }
        // Claude Code 2.1.358's `/effort` text; its model list carries level names only.
        if provider == .claude {
            return switch level {
            case "low": "Quick, straightforward implementation with minimal overhead"
            case "medium": "Balanced approach with standard implementation and testing"
            case "high": "Comprehensive implementation with extensive testing and documentation"
            case "xhigh": "Deeper reasoning than high, just below maximum"
            case "max": "Maximum capability with deepest reasoning"
            default: nil
            }
        }
        return switch level {
        case "low": "Fast responses with lighter reasoning"
        case "medium": "Balances speed and reasoning depth for everyday tasks"
        case "high": "Greater reasoning depth for complex problems"
        case "xhigh": "Extra high reasoning depth for complex problems"
        default: nil
        }
    }

    /// Effort levels Claude Code 2.1.329 accepts, offered until a run reports the real ones.
    public static let claudeEffortLevels = ["low", "medium", "high", "xhigh", "max"]

    /// Effort levels Codex and Antigravity accept by default.
    public static let standardEffortLevels = ["low", "medium", "high", "xhigh"]

    /// Effort levels offered for a provider in settings pickers (`nil` means any provider).
    public static func effortLevels(for provider: ChatProvider?) -> [String] {
        provider?.descriptor.defaultEffortLevels ?? claudeEffortLevels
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
        provider.descriptor.builtInModels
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
            let described = levels.compactMap { level -> (String, String)? in
                guard let effort = level["effort"] as? String,
                      let text = level["description"] as? String, !text.isEmpty else { return nil }
                return (effort, text)
            }
            return AgentModelOption(value: slug, displayName: model["display_name"] as? String ?? slug,
                                    description: model["description"] as? String ?? "",
                                    effortLevels: levels.compactMap { $0["effort"] as? String },
                                    effortDescriptions: described.isEmpty
                                        ? nil : Dictionary(described, uniquingKeysWith: { first, _ in first }))
        }
    }

    /// Parses `agy models`: one `<id>\t<name>` line per model and thinking level
    /// (`gemini-4-neon-high`, `Gemini Neon (High)`), grouped into families after the CLI's default,
    /// as `AntigravityACPClient.models(in:)` reports them. Empty when no line fits.
    public static func antigravityModels(fromList text: String) -> [AgentModelOption] {
        var families: [AgentModelOption] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "\t", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { continue }
            var (value, name) = (parts[0], parts[1])
            // "Orchestrator (Neon)" isn't a level: the ID and the name must both end with the same one.
            let level = claudeEffortLevels.first {
                value.hasSuffix("-" + $0) && name.lowercased().hasSuffix(" (\($0))")
            }
            if let level {
                value.removeLast(level.count + 1)
                name.removeLast(level.count + 3)
            }
            if !families.contains(where: { $0.value == value }) {
                families.append(AgentModelOption(value: value, displayName: name))
            }
            if let level, let index = families.firstIndex(where: { $0.value == value }) {
                families[index].effortLevels = claudeEffortLevels.filter {
                    $0 == level || families[index].effortLevels.contains($0)
                }
            }
        }
        return families.isEmpty ? [] : builtInModels(for: .antigravity) + families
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

/// A chat's model and effort: the composer's choice, else the workspace setting
/// (`agent.<provider>.model` / `agent.<provider>.effort`), else the CLI's default.
public enum AgentModelChoice {
    /// The `--model` / `--effort` values to send; nil means "leave it to the next layer".
    public static func resolve(chat: String?, setting: String?) -> String? {
        for value in [chat, setting] {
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

/// "New Chat with …" commands in the unified input box: one per provider (its last-used model)
/// and one per visible model.
public enum NewChatCommand {
    /// `New Chat with Claude`, `New Chat with On-Device Model`.
    public static func title(provider: ChatProvider) -> String {
        "New Chat with " + (provider.agentProvider == nil ? provider.displayName : provider.shortName)
    }

    /// `New Chat with Claude Opus 5.5`; a model already named after the provider (`Codex Default`) isn't repeated.
    /// The CLI default is always `New Chat with Claude Default`, whatever the CLI calls it ("Default (recommended)").
    public static func title(provider: ChatProvider, model: AgentModelOption) -> String {
        if model.isDefault { return "New Chat with \(provider.shortName) Default" }
        let name = model.displayName.hasPrefix(provider.shortName)
            ? model.displayName : provider.shortName + " " + model.displayName
        return "New Chat with " + name
    }
}
