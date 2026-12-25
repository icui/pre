import AVFoundation
import EditorCore
import PreWorkspaceUI
import SwiftUI

/// Categories only the Mac has, beside the shared ones.
extension SettingsCategoryID {
    static let sidebar = SettingsCategoryID(title: "Sidebar", symbolName: "sidebar.left")
    static let keyboard = SettingsCategoryID(title: "Keyboard", symbolName: "keyboard")
    static let environment = SettingsCategoryID(title: "Environment", symbolName: "terminal")
    static let agents = SettingsCategoryID(title: "Agents", symbolName: "cpu")
    static let profiles = SettingsCategoryID(title: "Profiles", symbolName: "person.crop.rectangle.stack")
    static let skills = SettingsCategoryID(title: "Skills", symbolName: "wand.and.stars")
    static let voice = SettingsCategoryID(title: "Voice", symbolName: "waveform")

    /// Where the Mac shows a registered setting.
    init(for descriptor: SettingDescriptor) {
        if descriptor.key == AgentProfile.settingKey {
            self = .profiles
        } else if descriptor.key.hasPrefix("agent.voice.") {
            self = .voice
        } else {
            self = switch descriptor.section {
            case .sidebar: .sidebar
            case .editor: .editor
            case .keyboard: .keyboard
            case .environment: .environment
            case .agents: .agents
            default: .general
            }
        }
    }
}

/// A window's Settings: the shared navigation, plus the scope and the agent options it shows.
final class SettingsViewState: SettingsNavigation {
    @Published var selectedAgentProvider: ChatProvider = .claude
    @Published var advancedExpansion: [ChatProvider: Bool] = [:]
    @Published var scope: SettingsLayerKind = .global
    /// Write error for this window's `.pre/settings.json` (e.g. refusing to overwrite malformed JSON).
    @Published var workspaceWriteError: String?

    override func reset() {
        super.reset()
        selectedAgentProvider = .claude
        advancedExpansion = [:]
        scope = .global
        workspaceWriteError = nil
    }

    /// Shows the setting's row and points it out.
    func focus(key: String, in registry: SettingsRegistry) {
        guard let descriptor = registry.descriptor(forKey: key) else { return }
        for provider in [ChatProvider.claude, .codex, .antigravity] where key.hasPrefix("agent.\(provider.rawValue).") {
            selectedAgentProvider = provider
            if Self.advancedKeys(provider).contains(key) { advancedExpansion[provider] = true }
        }
        highlight(key, in: SettingsCategoryID(for: descriptor))
    }

    /// The provider settings under Advanced.
    static func advancedKeys(_ provider: ChatProvider) -> [String] {
        switch provider {
        case .claude: [SettingKey.agentClaudeInteractiveApprovals.rawValue, SettingKey.agentClaudeBinary.rawValue, SettingKey.agentClaudeIdleTimeoutMinutes.rawValue]
        case .codex: [SettingKey.agentCodexProfile.rawValue, SettingKey.agentCodexBinary.rawValue, SettingKey.agentCodexIdleTimeoutMinutes.rawValue]
        case .antigravity: [SettingKey.agentAntigravityBinary.rawValue, SettingKey.agentAntigravityIdleTimeoutMinutes.rawValue]
        case .fixture: []
        }
    }
}

/// In-window Settings smart entry (`⌘,` / `Pre › Settings…`), presented as a popup by default
/// and expandable into a pane or pinnable in the sidebar: the shared `SettingsFrame` with the
/// Mac's categories. The pane header switches between the Global and Workspace files.
struct SettingsView: View {
    @ObservedObject var window: WorkspaceWindowModel
    @ObservedObject var store: AppEnvironmentStore

    var body: some View {
        SettingsContent(
            window: window,
            state: window.settingsViewState,
            store: store,
            settings: .shared,
            syntax: .shared
        )
        .onAppear {
            store.startIfNeeded()
            if store.resolvedTools.isEmpty && !store.isCheckingTools {
                store.refreshTools()
            }
            if window.mainFolder == nil && window.settingsViewState.scope == .workspace {
                window.settingsViewState.scope = .global
            }
        }
        .onChange(of: window.mainFolder) {
            if window.mainFolder == nil && window.settingsViewState.scope == .workspace {
                window.settingsViewState.scope = .global
            }
        }
    }
}

private struct SettingsContent: View {
    @ObservedObject var window: WorkspaceWindowModel
    @ObservedObject var state: SettingsViewState
    @ObservedObject var store: AppEnvironmentStore
    @ObservedObject var settings: SettingsManager
    @ObservedObject var syntax: SyntaxPreferences
    @Environment(\.isOccludedByPopup) private var isOccluded

    private var activeScope: SettingsLayerKind {
        window.mainFolder == nil ? .global : state.scope
    }

    private func editContext(_ query: SettingsQuery = SettingsQuery()) -> SettingsEditContext {
        let scope = activeScope
        return SettingsEditContext(
            scope: scope,
            settings: settings.resolved(workspace: window.workspaceSettingsLayer),
            query: query,
            highlightedKey: state.highlightedKey,
            write: { value, key in
                switch scope {
                case .global: settings.setGlobal(value, forKey: key)
                case .workspace: settings.setWorkspace(value, forKey: key, in: window)
                }
            },
            switchScope: { state.scope = $0 }
        )
    }

    private var activeFileURL: URL {
        if activeScope == .workspace, let mainFolder = window.mainFolder {
            return SettingsFile.workspaceURL(mainFolder: mainFolder)
        }
        return settings.globalURL
    }

    private var file: SettingsFileLabel {
        SettingsFileLabel(title: activeScope == .workspace ? "Workspace file" : "Global file",
                          path: AgentProfilesSections.display(activeFileURL), fullPath: activeFileURL.path)
    }

    private var allProblems: [String] {
        var list = window.settings.problemMessages
        if let err = settings.writeError, !list.contains(err) {
            list.insert(err, at: 0)
        }
        if let err = state.workspaceWriteError, !list.contains(err) {
            list.insert(err, at: 0)
        }
        return list
    }

    private var notice: SettingsNotice? {
        let context = editContext()
        let writeError = activeScope == .workspace ? state.workspaceWriteError : settings.writeError
        guard context.isFileMalformed || writeError != nil else { return nil }
        let name = activeScope == .workspace ? "Workspace .pre/settings.json" : "Global settings.json"
        return SettingsNotice(
            message: writeError ?? "\(name) has a syntax error. Editing controls are paused until it is fixed.",
            detail: context.diagnostics.first?.message,
            action: ("Open JSON", {
                if activeScope == .workspace {
                    settings.openWorkspaceSettings(in: window)
                } else {
                    settings.openGlobalSettings(in: window)
                }
            }))
    }

    var body: some View {
        SettingsFrame(navigation: state, categories: categories, notice: notice, file: file) { text, focusRequest in
            FindSearchField(
                text: text,
                placeholder: "Filter settings…",
                focusRequest: focusRequest,
                canAutoFocus: !isOccluded,
                accessibilityID: "PreSettingsSearchField",
                onTextChanged: {},
                onSubmit: {},
                onEscape: { window.escape() }
            )
        } content: { category, query in
            sections(for: category, editContext(query))
        }
    }

    // MARK: - Categories

    private static let shellKeywords = ["shell", "path", "environment"]
    private static let shellCommandKeywords = ["shell command", "pre", "path", "terminal", "cli", "install"]
    private static let toolsKeywords = ["tools", "command-line", "cli", "git", "gh", "claude", "codex", "agy", "antigravity"]
    private static let skillsKeywords = ["skill", "skills", "instruction", "plan", ".agents", ".pre"]
    private static let profileKeywords = ["profile", "account", "work", "sign in", "config", "claude_config_dir", "codex_home", "environment"]
    private static let usageKeywords = ["usage", "rate", "limit", "quota", "5-hour", "weekly"]
    private static let hostsKeywords = ["host", "hosts", "ssh", "execution", "server", "remote", "run on"]

    private var categories: [SettingsCategory] {
        let registered = Dictionary(grouping: settings.registry.descriptors.filter { !$0.isMenuOnly }) { SettingsCategoryID(for: $0) }
        func category(_ id: SettingsCategoryID, group: String? = nil, keywords: [String] = [], hasProblem: Bool = false,
                      otherMatches: @escaping (SettingsQuery) -> Int = { _ in 0 }) -> SettingsCategory {
            SettingsCategory(id, group: group, settings: registered[id] ?? [], keywords: keywords, hasProblem: hasProblem, otherMatches: otherMatches)
        }
        return [
            category(.general, hasProblem: !allProblems.isEmpty),
            category(.sidebar),
            category(.editor),
            category(.keyboard) { query in
                let registry = CommandRegistry(overrides: settings.globalLayer.values["commands.keybindings"])
                return EditorCommand.allCases.filter { KeyboardShortcutsSections.matches($0, query: query.text, registry: registry) }.count
            },
            category(.environment) { query in
                // The PATH setting counts itself.
                let showsShell = query.matches(keywords: Self.shellKeywords) && !editContext(query).matches(.environmentPathOverride)
                return [showsShell, query.matches(keywords: Self.shellCommandKeywords), query.matches(keywords: Self.toolsKeywords)].filter { $0 }.count
            },
            category(.hosts, keywords: Self.hostsKeywords),
            category(.agents, group: "Agents", keywords: Self.usageKeywords),
            SettingsCategory(.profiles, group: "Agents") { query in
                showsProfiles(query) ? 1 : 0
            },
            SettingsCategory(.skills, group: "Agents") { query in
                let skills = window.skillCatalog.skills
                return query.matches(keywords: Self.skillsKeywords)
                    ? max(1, skills.count) : skills.filter { AgentSkillsSection.matches($0, query: query.text) }.count
            },
            category(.voice, group: "Agents")
        ]
    }

    private func showsProfiles(_ query: SettingsQuery) -> Bool {
        query.matches(keywords: Self.profileKeywords)
            || settings.registry.descriptor(forKey: AgentProfile.settingKey).map(query.matches) == true
    }

    @ViewBuilder
    private func sections(for category: SettingsCategoryID, _ context: SettingsEditContext) -> some View {
        switch category {
        case .general: generalSections(context)
        case .sidebar: sidebarSections(context)
        case .editor: editorSections(context)
        case .keyboard: keyboardSections(context)
        case .environment: environmentSections(context)
        case .hosts: ExecutionHostsSections()
        case .agents: agentsSections(context)
        case .profiles: AgentProfilesSections(settings: settings, window: window)
        case .skills:
            AgentSkillsSection(window: window, query: context.query.matches(keywords: Self.skillsKeywords) ? "" : context.query.text)
        case .voice: voiceSections(context)
        default: EmptyView()
        }
    }

    // MARK: - Keyboard

    @ViewBuilder
    private func keyboardSections(_ context: SettingsEditContext) -> some View {
        if context.matches(.terminalOptionAsMeta) {
            Section("Terminal") {
                SettingSwitchRow(.terminalOptionAsMeta, context: context)
            }
        }
        Section {
            Text("Shortcuts apply in every window. A shortcut for a specific place (Text Editor, Terminal…) wins over one for Everywhere, and yours win over the built-in ones.")
                .font(.callout)
                .foregroundStyle(.paneSecondary)
        }
        KeyboardShortcutsSections(settings: settings, query: context.query.text)
            .disabled(context.isReadOnly("commands.keybindings"))
    }

    // MARK: - Sidebar

    @ViewBuilder
    private func groupOrderControls(_ context: SettingsEditContext) -> some View {
        let key = SettingKey.sidebarGroupOrder.rawValue
        let groups = DynamicSidebarGroup.normalized(context.shown.stringArray(for: .sidebarGroupOrder))
        ForEach(groups.indices, id: \.self) { index in
            HStack {
                Text(groups[index].rawValue)
                Spacer()
                ForEach([-1, 1], id: \.self) { offset in
                    Button {
                        var reordered = groups
                        reordered.swapAt(index, index + offset)
                        context.set(.array(reordered.map { .string($0.rawValue) }), forKey: key)
                    } label: {
                        Image(systemName: offset < 0 ? "chevron.up" : "chevron.down")
                    }
                    .accessibilityLabel("Move \(groups[index].rawValue) \(offset < 0 ? "up" : "down")")
                    .disabled(!groups.indices.contains(index + offset))
                }
            }
            .disabled(context.isReadOnly(key))
        }
        if context.hasExplicitValue(forKey: key) {
            Button("Reset Group Order") { context.reset(key) }
                .disabled(context.isReadOnly(key))
        }
    }

    @ViewBuilder
    private func sidebarSections(_ context: SettingsEditContext) -> some View {
        let showOrder = context.matches(.sidebarOrder) || context.matches(.sidebarGroupOrder)
        if showOrder || context.matches(.sidebarSuggestExtras) {
            Section("Layout") {
                if showOrder {
                    SettingPickerRow(.sidebarOrder, context: context.unfiltered)
                    if context.shown.string(for: .sidebarOrder) == DynamicSidebarMode.custom.rawValue {
                        groupOrderControls(context)
                    }
                }
                SettingSwitchRow(.sidebarSuggestExtras, context: context)
                    .disabled(!window.settings.bool(for: .intelligenceEnabled))
            }
        }

        let limits: [(key: SettingKey<Int>, title: String, unit: (String, String))] = [
            (.sidebarFileLimit, "Recent Files", ("file", "files")),
            (.sidebarFolderLimit, "Recent Folders", ("folder", "folders")),
            (.sidebarHistoryLimit, "Past Terminals", ("terminal", "terminals")),
            (.sidebarCommitLimit, "Recent Commits", ("commit", "commits")),
            (.sidebarChatLimit, "Past Chats", ("chat", "chats"))
        ]
        if context.matchesAny(limits.map(\.key.rawValue)) {
            Section {
                ForEach(limits, id: \.key.rawValue) { limit in
                    SettingNumberRow(limit.key, title: limit.title, caption: "", unit: limit.unit, names: [-1: "Unlimited"], context: context)
                }
            } header: {
                Text("Visible History")
            } footer: {
                Text("How many closed, unpinned entries appear in the sidebar. Open panes and unsaved files always appear, and hidden items remain searchable in ⌘L.")
                    .font(.caption)
                    .foregroundStyle(.paneSecondary)
            }
        }
    }

    // MARK: - General

    @ViewBuilder
    private func generalSections(_ context: SettingsEditContext) -> some View {
        if context.matchesAny([SettingKey.workspaceKeepPreOutOfGit.rawValue, SettingKey.workspaceDefaultBranch.rawValue, SettingKey.planFolder.rawValue]) {
            Section("Workspace") {
                SettingSwitchRow(.workspaceKeepPreOutOfGit, context: context)
                SettingTextRow(.workspaceDefaultBranch, monospaced: true, context: context)
                SettingTextRow(.planFolder, monospaced: true, context: context)
                if context.matches(.planFolder), window.mainFolder != nil {
                    LabeledContent("Active Plan Location") {
                        HStack(spacing: 8) {
                            if let location = window.planLocation {
                                Text("\(location.relativePath)/ (\(location.kindLabel))")
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(.paneSecondary)
                                    .accessibilityIdentifier("PreActivePlanLocationLabel")
                            } else if let error = window.planLoadError {
                                Text(error)
                                    .font(.caption)
                                    .foregroundStyle(.red)
                                    .accessibilityIdentifier("PreActivePlanLocationLabel")
                            }
                            Button("Move Plan…") {
                                window.promptMovePlanFolder()
                            }
                            .controlSize(.small)
                            .disabled(window.projectPlan == nil)
                            .accessibilityIdentifier("PreMovePlanButton")
                        }
                    }
                }
            }
        }

        PanesSettingsSection(context: context)

        if context.matchesAny([SettingKey.intelligenceEnabled.rawValue, SettingKey.intelligenceIntentAutoTrigger.rawValue,
                               SettingKey.intelligenceAutoGenerateCommitMessage.rawValue, SettingKey.intelligencePullRequestDrafter.rawValue]) {
            Section("Intelligence") {
                SettingSwitchRow(.intelligenceEnabled, context: context)
                SettingSwitchRow(.intelligenceIntentAutoTrigger, context: context)
                SettingSwitchRow(.intelligenceAutoGenerateCommitMessage, context: context)
                SettingPickerRow(.intelligencePullRequestDrafter, context: context)
                if context.matches(.intelligenceEnabled) {
                    LabeledContent("Model Status") {
                        Text(window.intelligenceAvailability.statusSummary)
                            .font(.caption)
                            .foregroundStyle(.paneSecondary)
                            .accessibilityIdentifier("PreIntelligenceStatusLabel")
                    }
                }
            }
        }

        if context.query.isEmpty {
            workspaceOverridesSection

            if !allProblems.isEmpty {
                Section("Settings Diagnostics") {
                    ScrollView {
                        Text(allProblems.joined(separator: "\n"))
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.paneSecondary)
                            .popupSafeTextSelection()
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 96)
                    .accessibilityIdentifier("PreSettingsDiagnosticsText")
                }
            }
        }
    }

    @ViewBuilder
    private var workspaceOverridesSection: some View {
        let overrides = window.settings.workspaceOverrides
        let langOverrides = window.settings.workspaceLanguageOverrides
        if let mainFolder = window.mainFolder, (!overrides.isEmpty || !langOverrides.isEmpty) {
            Section {
                ForEach(overrides) { item in
                    LabeledContent {
                        HStack(spacing: 8) {
                            Text(item.descriptor.format(item.value))
                                .font(.system(.body, design: .monospaced))
                                .foregroundStyle(.paneSecondary)
                            Button("Reset") {
                                settings.resetWorkspace(key: item.descriptor.key, in: window)
                            }
                            .controlSize(.small)
                            .disabled(window.workspaceSettingsLayer?.isMalformed == true)
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.descriptor.title)
                            Text(item.descriptor.key)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.paneSecondary)
                        }
                    }
                }
                ForEach(langOverrides) { item in
                    LabeledContent {
                        Text(item.descriptor.format(item.value))
                            .font(.system(.body, design: .monospaced))
                            .foregroundStyle(.paneSecondary)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("[\(item.language)] · \(item.descriptor.title)")
                            Text(item.descriptor.key)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.paneSecondary)
                        }
                    }
                }
            } header: {
                HStack {
                    Text("Workspace Overrides — \(mainFolder.lastPathComponent)")
                    Spacer()
                    if activeScope == .global {
                        Button("Edit in Workspace") {
                            state.scope = .workspace
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
    }

    // MARK: - Editor

    @ViewBuilder
    private func editorSections(_ context: SettingsEditContext) -> some View {
        if context.matchesAny([SettingKey.editorTheme.rawValue, SettingKey.editorFontFamily.rawValue, SettingKey.editorFontSize.rawValue]) {
            Section("Appearance") {
                themeRow(context)
                SettingTextRow(.editorFontFamily, context: context)
                SettingNumberRow(.editorFontSize, unit: "pt", step: 1, context: context)
            }
        }
        if context.matchesAny([SettingKey.editorTabSize.rawValue, SettingKey.editorInsertSpaces.rawValue, SettingKey.editorDetectIndentation.rawValue,
                               SettingKey.editorWordWrap.rawValue, SettingKey.editorLineNumbers.rawValue]) {
            Section("Indentation & Display") {
                SettingNumberRow(.editorTabSize, unit: ("space", "spaces"), context: context)
                SettingSwitchRow(.editorInsertSpaces, context: context)
                SettingSwitchRow(.editorDetectIndentation, context: context)
                SettingSwitchRow(.editorWordWrap, context: context)
                SettingSwitchRow(.editorLineNumbers, context: context)
            }
        }
        DiffSettingsSection(context: context)
    }

    @ViewBuilder
    private func themeRow(_ context: SettingsEditContext) -> some View {
        let key = SettingKey.editorTheme
        SettingRow(key.rawValue, context: context) { _, title in
            let current = context.shown.string(for: key)
            Picker(title, selection: Binding(get: { current }, set: { context.set(.string($0), forKey: key.rawValue) })) {
                Text("Built-in").tag("")
                ForEach(syntax.choices.keys.sorted(), id: \.self) { Text($0).tag($0) }
                if !current.isEmpty && syntax.choices[current] == nil {
                    Text("\(current) (unavailable)").tag(current)
                }
            }
            .labelsHidden()
            .fixedSize()
        }
        if context.matches(key), !syntax.problems.isEmpty {
            ScrollView {
                Text(syntax.problems.joined(separator: "\n"))
                    .font(.system(.caption, design: .monospaced))
                    .popupSafeTextSelection()
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 64)
        }
    }

    // MARK: - Environment

    @ViewBuilder
    private func environmentSections(_ context: SettingsEditContext) -> some View {
        let query = context.query
        if context.matches(.terminalHistoryLimit) {
            Section("Terminal") {
                SettingNumberRow(.terminalHistoryLimit, unit: ("terminal", "terminals"), context: context)
            }
        }
        if query.matches(keywords: Self.shellCommandKeywords) {
            ShellCommandSection(installer: .shared)
        }
        if context.matches(.environmentPathOverride) || query.matches(keywords: Self.shellKeywords) {
            environmentSection(context.unfiltered)
        }
        if query.matches(keywords: Self.toolsKeywords) {
            toolsSection
        }
    }

    private func environmentSection(_ context: SettingsEditContext) -> some View {
        Section("Shell Environment") {
            LabeledContent("Login Shell") {
                HStack(spacing: 10) {
                    if store.isCapturingShell {
                        ProgressView()
                            .controlSize(.small)
                        Text("Capturing login shell…")
                            .foregroundStyle(.paneSecondary)
                    } else {
                        sourceLabel
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    Button("Reload") {
                        store.reloadShellEnvironment()
                    }
                    .controlSize(.small)
                    .disabled(store.isCapturingShell)
                }
            }

            SettingTextRow(.environmentPathOverride, monospaced: true, context: context)

            LabeledContent("Effective PATH") {
                Text(store.effectivePath.isEmpty ? "—" : store.effectivePath)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.paneSecondary)
                    .popupSafeTextSelection()
                    .lineLimit(3)
                    .truncationMode(.middle)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 320, alignment: .trailing)
                    .accessibilityIdentifier("PreEffectivePathValue")
            }
        }
    }

    private var toolsSection: some View {
        Section {
            if store.resolvedTools.isEmpty && (store.isCapturingShell || store.isCheckingTools) {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Checking installed tools…")
                        .foregroundStyle(.paneSecondary)
                }
            } else {
                ForEach(store.resolvedTools) { tool in
                    ToolRow(tool: tool)
                }
            }
        } header: {
            HStack {
                Text("Command-Line Tools")
                Spacer()
                if store.isCheckingTools {
                    ProgressView()
                        .controlSize(.small)
                }
                Button("Check Now") {
                    store.refreshTools()
                }
                .controlSize(.small)
                .disabled(store.isCheckingTools || store.isCapturingShell)
            }
        }
    }

    @ViewBuilder
    private var sourceLabel: some View {
        switch store.shellEnvironment?.source {
        case .loginShell(let shell):
            Label("Captured from \(shell)", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.paneSecondary)
                .symbolRenderingMode(.hierarchical)
                .accessibilityIdentifier("PreShellSourceLabel")
        case .fallback(let shell, let reason):
            VStack(alignment: .trailing, spacing: 2) {
                Label("Fallback (\(shell))", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(reason)
                    .font(.caption)
                    .foregroundStyle(.paneSecondary)
            }
            .accessibilityIdentifier("PreShellSourceLabel")
        case nil:
            Text("Pending")
                .foregroundStyle(.paneSecondary)
                .accessibilityIdentifier("PreShellSourceLabel")
        }
    }

    // MARK: - Agents

    private static let agentProviders: [ChatProvider] = [.claude, .codex, .antigravity]

    @ViewBuilder
    private func agentsSections(_ context: SettingsEditContext) -> some View {
        if context.matchesAny([SettingKey.agentDefaultProvider.rawValue, SettingKey.agentPermissionLevel.rawValue,
                               SettingKey.agentAutoArchiveMinimizedChats.rawValue]) {
            Section("Defaults") {
                SettingPickerRow(.agentDefaultProvider, context: context)
                SettingPickerRow(.agentPermissionLevel, context: context)
                SettingPickerRow(.agentAutoArchiveMinimizedChats, context: context)
            }
        }

        if context.query.isEmpty {
            let provider = state.selectedAgentProvider
            Section("Provider") {
                Picker("Provider", selection: $state.selectedAgentProvider) {
                    ForEach(Self.agentProviders, id: \.self) { item in
                        Text(item.displayName).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityIdentifier("PreSettingsAgentProviderPicker")

                providerPrimaryRows(for: provider, context)

                ClickableDisclosureGroup("Advanced", isExpanded: Binding(
                    get: { state.advancedExpansion[provider] ?? SettingsViewState.advancedKeys(provider).contains(where: context.hasExplicitValue) },
                    set: { state.advancedExpansion[provider] = $0 }
                )) {
                    providerAdvancedRows(for: provider, context)
                }
            }

            Section {
                AgentProviderUsageView(window: window, provider: provider)
            }
        } else {
            ForEach(Self.agentProviders, id: \.self) { provider in
                if context.matchesAny(settings.registry.descriptors.map(\.key).filter { $0.hasPrefix("agent.\(provider.rawValue).") }) {
                    Section(provider.displayName) {
                        providerPrimaryRows(for: provider, context)
                        providerAdvancedRows(for: provider, context)
                    }
                }
            }
            if context.query.matches(keywords: Self.usageKeywords) {
                Section(window.agentProfile.map { "Usage · \($0.name)" } ?? "Usage") {
                    ForEach(Self.agentProviders, id: \.self) { provider in
                        AgentProviderUsageView(window: window, provider: provider, showProviderTitle: true)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func providerPrimaryRows(for provider: ChatProvider, _ context: SettingsEditContext) -> some View {
        SettingModelPickerRow(provider: provider, window: window, context: context)
        switch provider {
        case .claude:
            SettingPickerRow(.agentClaudeEffort, title: "Reasoning Effort", context: context)
        case .codex:
            SettingPickerRow(.agentCodexEffort, title: "Reasoning Effort", context: context)
            SettingPickerRow(.agentCodexSandbox, title: "Sandbox", context: context)
        case .antigravity:
            SettingPickerRow(.agentAntigravityEffort, title: "Reasoning Effort", context: context)
        case .fixture:
            EmptyView()
        }
    }

    @ViewBuilder
    private func providerAdvancedRows(for provider: ChatProvider, _ context: SettingsEditContext) -> some View {
        switch provider {
        case .claude:
            SettingSwitchRow(.agentClaudeInteractiveApprovals, title: "Interactive Approvals", context: context)
            SettingTextRow(.agentClaudeBinary, title: "Binary", monospaced: true, context: context)
            idleTimeoutRow(.agentClaudeIdleTimeoutMinutes, context)
        case .codex:
            SettingTextRow(.agentCodexProfile, title: "Config Profile", monospaced: true, context: context)
            SettingTextRow(.agentCodexBinary, title: "Binary", monospaced: true, context: context)
            idleTimeoutRow(.agentCodexIdleTimeoutMinutes, context)
        case .antigravity:
            SettingTextRow(.agentAntigravityBinary, title: "Binary", monospaced: true, context: context)
            idleTimeoutRow(.agentAntigravityIdleTimeoutMinutes, context)
        case .fixture:
            EmptyView()
        }
    }

    private func idleTimeoutRow(_ key: SettingKey<Int>, _ context: SettingsEditContext) -> some View {
        SettingNumberRow(key, title: "Idle Timeout", unit: ("minute", "minutes"), step: 5, names: [0: "Off"], context: context)
    }

    // MARK: - Voice

    @ViewBuilder
    private func voiceSections(_ context: SettingsEditContext) -> some View {
        let voiceEnabled = context.shown.bool(for: .agentVoiceEnabled)
        Section("Voice Mode") {
            SettingSwitchRow(.agentVoiceEnabled, context: context)
                .onChange(of: voiceEnabled) { _, enabled in
                    if !enabled { window.chatVoice.stop() }
                }
            Group {
                SettingVoicePickerRow(context: context)
                SettingVoiceRateRow(context: context)
                SettingNumberRow(.agentVoiceSilenceSeconds, unit: "s", step: 0.2, context: context)
            }
            .disabled(!voiceEnabled)
        }
    }
}

/// A provider's model setting (`agent.claude.model`, …) as a picker over every model its CLI last
/// reported, so nobody has to know model IDs. A value the catalog doesn't list (set in
/// settings.json) still shows as its own row.
private struct SettingModelPickerRow: View {
    let provider: ChatProvider
    let window: WorkspaceWindowModel
    let context: SettingsEditContext
    @ObservedObject private var store = AgentModelStore.shared

    var body: some View {
        if let key = provider.descriptor.modelSettingKey {
            SettingRow(key.rawValue, title: "Model",
                       caption: "Models your \(provider.shortName) CLI last reported. Change it per chat in the composer.",
                       context: context) { _, title in
                let stored = context.shown.string(for: key).trimmingCharacters(in: .whitespaces)
                let current = stored.isEmpty ? AgentModelOption.defaultValue : stored
                let options = store.models(for: provider)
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
            .task(id: provider) {
                if provider == .codex {
                    await store.refreshCodexCatalog(codexHome: window.agentProfile?.configFolder(for: .codex))
                } else {
                    await store.refreshCatalogAfterUpdate(of: provider, using: window)
                }
            }
        }
    }
}

// MARK: - Skills

/// Settings › Skills: lists loaded `SKILL.md` skills grouped by source and opens skill folders in Pre.
private struct AgentSkillsSection: View {
    @ObservedObject var window: WorkspaceWindowModel
    var query: String = ""

    private enum SkillGroup: String, CaseIterable, Identifiable {
        case workspace = "Workspace"
        case global = "Global"
        case provider = "Provider"
        case bundled = "Bundled"

        var id: String { rawValue }

        static func group(for source: AgentSkill.Source) -> SkillGroup {
            switch source {
            case .pre, .agents: return .workspace
            case .global: return .global
            case .claude, .codex: return .provider
            case .bundled: return .bundled
            }
        }
    }

    static func matches(_ skill: AgentSkill, query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return true }
        return skill.name.lowercased().contains(q)
            || skill.description.lowercased().contains(q)
            || skill.source.displayName.lowercased().contains(q)
            || (skill.plugin?.lowercased().contains(q) ?? false)
    }

    static func hasMatchingSkill(in skills: [AgentSkill], query: String) -> Bool {
        skills.contains { matches($0, query: query) }
    }

    private func openSkillFolder(_ url: URL, preparePreFolder: Bool = false) {
        if preparePreFolder, let mainFolder = window.mainFolder {
            _ = try? PreFolder.prepare(main: mainFolder, keepOutOfGit: window.keepsDotPreOutOfGit)
        }
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        window.openFolder(url)
        window.window?.makeKeyAndOrderFront(nil)
    }

    private func sourceHelp(_ source: AgentSkill.Source) -> String {
        switch source {
        case .bundled: "Bundled with Pre"
        case .global: "Global skill in ~/Library/Application Support/\(AppSupport.folderName)/skills/"
        case .agents: "Shared project skill in .agents/skills/"
        case .pre: "Personal workspace skill in .pre/skills/ (overrides .agents/skills/)"
        case .claude: "Installed for Claude Code; offered only in Claude Code chats"
        case .codex: "Loaded by Codex; offered only in Codex chats"
        }
    }

    private func sourceLabel(_ skill: AgentSkill) -> String {
        skill.plugin.map { "\(skill.source.displayName) · \($0)" } ?? skill.source.displayName
    }

    private var filteredSkills: [AgentSkill] {
        window.skillCatalog.skills.filter { Self.matches($0, query: query) }
    }

    var body: some View {
        let skills = filteredSkills
        let grouped: [(SkillGroup, [AgentSkill])] = SkillGroup.allCases.compactMap { group in
            let items = skills.filter { SkillGroup.group(for: $0.source) == group }
            return items.isEmpty ? nil : (group, items)
        }

        Section {
            if skills.isEmpty {
                Text(query.isEmpty ? "No skills found." : "No matching skills.")
                    .foregroundStyle(.paneSecondary)
            } else {
                LabeledContent("Loaded Skills") {
                    Text("\(skills.count)")
                        .foregroundStyle(.paneSecondary)
                        .monospacedDigit()
                }
            }
        } header: {
            HStack(spacing: 8) {
                Text("Skills")
                Spacer()
                if SkillCatalog.defaultGlobalFolder() != nil || window.mainFolder != nil {
                    Menu("Open Folder") {
                        if let globalFolder = SkillCatalog.defaultGlobalFolder() {
                            Button("Global Skills") {
                                openSkillFolder(globalFolder)
                            }
                        }
                        if let mainFolder = window.mainFolder {
                            Button(".agents/skills (Shared)") {
                                openSkillFolder(mainFolder.appendingPathComponent(".agents/skills", isDirectory: true))
                            }
                            Button(".pre/skills (Personal)") {
                                openSkillFolder(mainFolder.appendingPathComponent(".pre/skills", isDirectory: true),
                                                preparePreFolder: true)
                            }
                        }
                    }
                    .controlSize(.small)
                    .fixedSize()
                }
                Button("Reload") {
                    window.reloadSkills()
                    if window.codexNativeSkills != nil { window.loadCodexSkillsIfNeeded(force: true) }
                }
                .controlSize(.small)
            }
        } footer: {
            Text("Attach skills from the + button in any chat. Personal (.pre/skills/) overrides shared (.agents/skills/) and global skills. Provider skills appear only in that provider's chats.")
                .font(.caption)
                .foregroundStyle(.paneSecondary)
        }

        ForEach(grouped, id: \.0) { group, items in
            Section(group.rawValue) {
                ForEach(items) { skill in
                    LabeledContent {
                        HStack(spacing: 6) {
                            if group == .workspace || group == .provider {
                                Text(sourceLabel(skill))
                                    .font(.caption2)
                                    .foregroundStyle(.paneSecondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(.quaternary, in: Capsule())
                                    .help(sourceHelp(skill.source))
                            }
                            if skill.source != .bundled, let url = skill.fileURL {
                                Button("Open") {
                                    window.openFile(url, relativeTo: window.mainFolder ?? url.deletingLastPathComponent())
                                    window.window?.makeKeyAndOrderFront(nil)
                                }
                                .controlSize(.small)
                            }
                        }
                    } label: {
                        Text(skill.name)
                        if !skill.description.isEmpty {
                            Text(skill.description)
                        }
                    }
                }
            }
        }
    }
}

/// Install or remove the `pre` command that opens files and folders from a terminal.
private struct ShellCommandSection: View {
    @ObservedObject var installer: ShellCommandInstaller

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                LabeledContent {
                    HStack(spacing: 8) {
                        Text(statusText)
                            .foregroundStyle(.paneSecondary)
                        switch installer.status {
                        case .installed:
                            Button("Remove") { installer.remove() }
                        case .notInstalled, .otherPre:
                            Button("Add to PATH") { installer.install() }
                        case .taken:
                            EmptyView()
                        }
                    }
                    .accessibilityIdentifier("PreShellCommandControls")
                } label: {
                    Text("`\(installer.commandName)` Command")
                }
                Text("Open folders and files from a terminal, such as `\(installer.commandName) .` or `\(installer.commandName) README.md`. Pre links it in \(installer.directory); macOS asks for an administrator password.")
                    .font(.caption)
                    .foregroundStyle(.paneSecondary)
                if let error = installer.errorMessage {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
        } header: {
            Text("Shell Command")
        }
        .onAppear { installer.refresh() }
    }

    private var statusText: String {
        switch installer.status {
        case .installed: "Installed at \(installer.linkPath)"
        case .notInstalled: "Not installed"
        case .otherPre: "Points to another copy of Pre"
        case .taken: "\(installer.linkPath) belongs to another program"
        }
    }
}

private struct ToolRow: View {
    let tool: ResolvedTool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            statusIcon
                .frame(width: 16)
                .accessibilityHidden(true)

            Text(tool.name)
                .font(.system(.body, design: .monospaced).weight(.medium))
                .frame(width: 64, alignment: .leading)

            VStack(alignment: .leading, spacing: 2) {
                Text(primaryText)
                    .foregroundStyle(tool.isAvailable ? .primary : .secondary)
                    .popupSafeTextSelection()
                if let path = tool.executablePath {
                    Text(path)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.paneSecondary)
                        .popupSafeTextSelection()
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(tool.name): \(accessibilitySummary)")
        .accessibilityIdentifier("PreToolRow_\(tool.name)")
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch tool.status {
        case .found:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .versionUnavailable:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        case .notFound:
            Image(systemName: "minus.circle")
                .foregroundStyle(.paneSecondary)
        }
    }

    private var primaryText: String {
        switch tool.status {
        case .found(_, let version):
            return version
        case .versionUnavailable(_, let detail):
            return detail
        case .notFound:
            return "Not found"
        }
    }

    private var accessibilitySummary: String {
        switch tool.status {
        case .found(let path, let version):
            return "\(version) at \(path)"
        case .versionUnavailable(let path, let detail):
            return "\(detail) at \(path)"
        case .notFound:
            return "Not found"
        }
    }
}

// MARK: - Voice Mode Settings

/// Voice picker for chat Voice Mode: Automatic (System Voice, Enhanced/Premium preferred) plus
/// installed `AVSpeechSynthesisVoice` entries sorted by current language and quality, with Preview.
private struct SettingVoicePickerRow: View {
    let context: SettingsEditContext
    @MainActor private static let previewSynthesizer = AVSpeechSynthesizer()

    private var sortedVoices: [AVSpeechSynthesisVoice] {
        let currentLang = Locale.current.language.languageCode?.identifier ?? "en"
        return AVSpeechSynthesisVoice.speechVoices().sorted { lhs, rhs in
            let lhsLocal = lhs.language.hasPrefix(currentLang)
            let rhsLocal = rhs.language.hasPrefix(currentLang)
            if lhsLocal != rhsLocal { return lhsLocal }
            if lhs.quality.rawValue != rhs.quality.rawValue {
                return lhs.quality.rawValue > rhs.quality.rawValue
            }
            if lhs.name != rhs.name { return lhs.name < rhs.name }
            return lhs.language < rhs.language
        }
    }

    var body: some View {
        let key = SettingKey.agentVoiceIdentifier
        SettingRow(key.rawValue, context: context) { _, _ in
            let current = context.shown.string(for: key)
            Picker("", selection: Binding(get: { current }, set: { context.set(.string($0), forKey: key.rawValue) })) {
                Text("System Default").tag("")
                Divider()
                ForEach(sortedVoices, id: \.identifier) { voice in
                    Text(Self.label(for: voice)).tag(voice.identifier)
                }
            }
            .labelsHidden()
            .frame(maxWidth: 260)

            Button {
                previewVoice(identifier: current)
            } label: {
                Image(systemName: "play.fill")
            }
            .buttonStyle(.borderless)
            .help("Preview selected voice")
            .accessibilityLabel("Preview voice")
        }
        .onDisappear {
            if Self.previewSynthesizer.isSpeaking {
                Self.previewSynthesizer.stopSpeaking(at: .immediate)
            }
        }
    }

    private func previewVoice(identifier: String) {
        if Self.previewSynthesizer.isSpeaking {
            Self.previewSynthesizer.stopSpeaking(at: .immediate)
        }
        let utterance = AVSpeechUtterance(string: "Voice mode is ready in Pre.")
        utterance.voice = ChatVoiceController.preferredSpeechVoice(identifier: identifier)
        utterance.rate = ChatVoiceController.speechRate(forMultiplier: context.shown.double(for: .agentVoiceRate))
        Self.previewSynthesizer.speak(utterance)
    }

    private static func label(for voice: AVSpeechSynthesisVoice) -> String {
        let qualitySuffix: String
        switch voice.quality {
        case .premium: qualitySuffix = " (Premium)"
        case .enhanced: qualitySuffix = " (Enhanced)"
        default: qualitySuffix = ""
        }
        return "\(voice.name)\(qualitySuffix) — \(voice.language)"
    }
}

/// Speaking rate slider row (`0.5×`...`2.0×`) for chat Voice Mode.
private struct SettingVoiceRateRow: View {
    let context: SettingsEditContext

    var body: some View {
        let key = SettingKey.agentVoiceRate
        SettingRow(key.rawValue, context: context) { _, _ in
            let rate = min(max(context.shown.double(for: key), 0.5), 2.0)
            Slider(value: Binding(get: { rate }, set: { context.set(.double(($0 * 10).rounded() / 10), forKey: key.rawValue) }),
                   in: 0.5...2.0, step: 0.1)
                .frame(width: 140)
            Text(String(format: "%.1f×", rate))
                .monospacedDigit()
                .foregroundStyle(.paneSecondary)
                .frame(width: 38, alignment: .trailing)
        }
    }
}
