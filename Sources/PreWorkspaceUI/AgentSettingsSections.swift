import EditorCore
import SwiftUI

/// Settings navigation that remembers which agent Settings › Agents shows.
@MainActor
open class AgentSettingsNavigation: SettingsNavigation {
    @Published public var agentProvider: ChatProvider = .claude
    @Published public var advancedExpansion: [ChatProvider: Bool] = [:]

    override open func reset() {
        super.reset()
        agentProvider = .claude
        advancedExpansion = [:]
    }

    /// Shows the provider a setting belongs to, with Advanced open if it's in there.
    public func revealAgentSetting(_ key: String) {
        for provider in AgentSettingsSections<EmptyView>.providers where key.hasPrefix("agent.\(provider.rawValue).") {
            agentProvider = provider
            if AgentSettingsSections<EmptyView>.advancedKeys(provider).contains(key) { advancedExpansion[provider] = true }
        }
    }
}

/// Settings › Agents: what new chats start with, then each provider's model, options and usage.
public struct AgentSettingsSections<Usage: View>: View {
    public static var usageKeywords: [String] { ["usage", "rate", "limit", "quota", "5-hour", "weekly"] }
    static var providers: [ChatProvider] { [.claude, .codex, .antigravity] }
    private static var defaultKeys: [String] {
        [SettingKey.agentDefaultProvider.rawValue, SettingKey.agentPermissionLevel.rawValue, SettingKey.agentAutoArchiveMinimizedChats.rawValue]
    }

    let context: SettingsEditContext
    @ObservedObject var navigation: AgentSettingsNavigation
    let runsLocally: Bool
    let modelScope: AgentModelCatalogScope
    let accountName: String?
    let refreshModels: @MainActor (ChatProvider) async -> Void
    let usage: (ChatProvider, _ showsTitle: Bool) -> Usage

    /// `runsLocally` is false where chats only run on hosts (iPad): settings a host doesn't take are
    /// left out. `usage` draws a provider's limits.
    public init(context: SettingsEditContext, navigation: AgentSettingsNavigation, runsLocally: Bool,
                modelScope: AgentModelCatalogScope = .local, accountName: String? = nil,
                refreshModels: @escaping @MainActor (ChatProvider) async -> Void,
                @ViewBuilder usage: @escaping (ChatProvider, _ showsTitle: Bool) -> Usage) {
        self.context = context
        self.navigation = navigation
        self.runsLocally = runsLocally
        self.modelScope = modelScope
        self.accountName = accountName
        self.refreshModels = refreshModels
        self.usage = usage
    }

    /// The settings these sections show where chats only run on hosts, for the category's search matches.
    public static func hostKeys() -> [String] {
        defaultKeys + providers.flatMap { primaryKeys($0) + advancedKeys($0, runsLocally: false) }
    }

    private static func primaryKeys(_ provider: ChatProvider) -> [String] {
        [provider.descriptor.modelSettingKey?.rawValue, provider.descriptor.effortSettingKey?.rawValue,
         provider == .codex ? SettingKey.agentCodexSandbox.rawValue : nil].compactMap { $0 }
    }

    /// The provider settings under Advanced. A host keeps its own idle timeouts and Codex config.
    static func advancedKeys(_ provider: ChatProvider, runsLocally: Bool = true) -> [String] {
        [provider == .claude ? SettingKey.agentClaudeInteractiveApprovals.rawValue : nil,
         provider == .codex && runsLocally ? SettingKey.agentCodexProfile.rawValue : nil,
         provider.descriptor.binarySettingKey?.rawValue,
         runsLocally ? provider.descriptor.idleTimeoutSettingKey?.rawValue : nil].compactMap { $0 }
    }

    public var body: some View {
        if context.matchesAny(Self.defaultKeys) {
            Section("Defaults") {
                SettingPickerRow(.agentDefaultProvider, context: context)
                SettingPickerRow(.agentPermissionLevel, context: context)
                SettingPickerRow(.agentAutoArchiveMinimizedChats, context: context)
            }
        }
        if context.query.isEmpty {
            let provider = navigation.agentProvider
            let advanced = Self.advancedKeys(provider, runsLocally: runsLocally)
            Section("Provider") {
                Picker("Provider", selection: $navigation.agentProvider) {
                    ForEach(Self.providers, id: \.self) { Text($0.displayName).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityIdentifier("PreSettingsAgentProviderPicker")
                primaryRows(provider)
                ClickableDisclosureGroup("Advanced", isExpanded: Binding(
                    get: { navigation.advancedExpansion[provider] ?? advanced.contains(where: context.hasExplicitValue) },
                    set: { navigation.advancedExpansion[provider] = $0 }
                )) {
                    advancedRows(provider)
                }
            }
            Section { usage(provider, false) }
        } else {
            ForEach(Self.providers, id: \.self) { provider in
                if context.matchesAny(Self.primaryKeys(provider) + Self.advancedKeys(provider, runsLocally: runsLocally)) {
                    Section(provider.displayName) {
                        primaryRows(provider)
                        advancedRows(provider)
                    }
                }
            }
            if context.query.matches(keywords: Self.usageKeywords) {
                Section(accountName.map { "Usage · \($0)" } ?? "Usage") {
                    ForEach(Self.providers, id: \.self) { usage($0, true) }
                }
            }
        }
    }

    @ViewBuilder
    private func primaryRows(_ provider: ChatProvider) -> some View {
        SettingModelPickerRow(provider: provider, scope: modelScope, runsLocally: runsLocally, refresh: refreshModels, context: context)
        if let effort = provider.descriptor.effortSettingKey {
            SettingPickerRow(effort, title: "Reasoning Effort", context: context)
        }
        if provider == .codex {
            SettingPickerRow(.agentCodexSandbox, title: "Sandbox", context: context)
        }
    }

    @ViewBuilder
    private func advancedRows(_ provider: ChatProvider) -> some View {
        if provider == .claude {
            SettingSwitchRow(.agentClaudeInteractiveApprovals, title: "Interactive Approvals", context: context)
        }
        if provider == .codex, runsLocally {
            SettingTextRow(.agentCodexProfile, title: "Config Profile", monospaced: true, context: context)
        }
        if let binary = provider.descriptor.binarySettingKey {
            SettingTextRow(binary, title: "Binary",
                           caption: runsLocally ? nil : "The command to run on the host, if it isn’t “\(provider.descriptor.defaultExecutableName ?? provider.rawValue)”. Give a name on the host’s PATH; a path is ignored.",
                           monospaced: true, context: context)
        }
        if runsLocally, let timeout = provider.descriptor.idleTimeoutSettingKey {
            SettingNumberRow(timeout, title: "Idle Timeout", unit: ("minute", "minutes"), step: 5, names: [0: "Off"], context: context)
        }
    }
}

/// A provider's model setting (`agent.claude.model`, …) as a picker over every model its CLI last
/// reported, so nobody has to know model IDs. A value the catalog doesn't list (set in
/// settings.json) still shows as its own row.
private struct SettingModelPickerRow: View {
    let provider: ChatProvider
    let scope: AgentModelCatalogScope
    let runsLocally: Bool
    let refresh: @MainActor (ChatProvider) async -> Void
    let context: SettingsEditContext
    @ObservedObject private var store = AgentModelStore.shared

    var body: some View {
        if let key = provider.descriptor.modelSettingKey {
            SettingRow(key.rawValue, title: "Model",
                       caption: "Models \(runsLocally ? "your" : "the host’s") \(provider.shortName) CLI last reported. Change it per chat in the composer.",
                       context: context) { _, title in
                let stored = context.shown.string(for: key).trimmingCharacters(in: .whitespaces)
                let current = stored.isEmpty ? AgentModelOption.defaultValue : stored
                let options = store.models(for: provider, scope: scope)
                Picker(title, selection: Binding(
                    get: { current },
                    set: { context.set(.string($0 == AgentModelOption.defaultValue ? "" : $0), forKey: key.rawValue) }
                )) {
                    if !options.contains(where: { $0.value == AgentModelOption.defaultValue }) {
                        Text("CLI Default").tag(AgentModelOption.defaultValue)
                    }
                    ForEach(options) { option in
                        Text(option.displayName).tag(option.value)
                    }
                    if !options.contains(where: { $0.value == current }), current != AgentModelOption.defaultValue {
                        Text(current).tag(current)
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
            .task(id: provider) { await refresh(provider) }
        }
    }
}
