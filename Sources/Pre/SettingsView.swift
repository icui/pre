import AVFoundation
import EditorCore
import SwiftUI

/// Sidebar categories in the in-window Settings view, grouped into Workspace/App and Agents.
enum SettingsCategory: String, CaseIterable, Identifiable {
    case general
    case sidebar
    case editor
    case keyboard
    case environment
    case hosts
    case agents
    case profiles
    case skills
    case voice

    static let appCategories: [SettingsCategory] = [.general, .sidebar, .editor, .keyboard, .environment, .hosts]
    static let agentCategories: [SettingsCategory] = [.agents, .profiles, .skills, .voice]

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "General"
        case .sidebar: "Sidebar"
        case .editor: "Editor"
        case .keyboard: "Keyboard"
        case .environment: "Environment"
        case .hosts: "Hosts"
        case .agents: "Agents"
        case .profiles: "Profiles"
        case .skills: "Skills"
        case .voice: "Voice"
        }
    }

    var symbolName: String {
        switch self {
        case .general: "gearshape"
        case .sidebar: "sidebar.left"
        case .editor: "text.alignleft"
        case .keyboard: "keyboard"
        case .environment: "terminal"
        case .hosts: "server.rack"
        case .agents: "cpu"
        case .profiles: "person.crop.rectangle.stack"
        case .skills: "wand.and.stars"
        case .voice: "waveform"
        }
    }

    static func category(for descriptor: SettingDescriptor) -> SettingsCategory {
        if descriptor.key == AgentProfile.settingKey {
            return .profiles
        }
        if descriptor.key.hasPrefix("agent.voice.") {
            return .voice
        }
        return category(for: descriptor.section)
    }

    static func category(for section: SettingSection) -> SettingsCategory {
        switch section {
        case .sidebar: return .sidebar
        case .workspace, .intelligence: return .general
        case .editor: return .editor
        case .keyboard: return .keyboard
        case .environment: return .environment
        case .agents: return .agents
        default: return .general
        }
    }
}

/// Per-window UI state for the Settings smart entry (selected category, scope, search query,
/// and optional highlighted setting key for Step 16 AFM3 natural-language setting proposals).
@MainActor
final class SettingsViewState: ObservableObject {
    @Published var selectedCategory: SettingsCategory = .general
    @Published var selectedAgentProvider: ChatProvider = .claude
    @Published var advancedExpansion: [ChatProvider: Bool] = [:]
    @Published var scope: SettingsLayerKind = .global
    @Published var searchQuery: String = ""
    /// Optional setting key to scroll to and highlight in the form (hook for Step 16 AFM3).
    @Published var highlightedKey: String?
    /// Optional model-proposed setting edit waiting for explicit user confirmation inside Settings.
    @Published var pendingProposal: ProposedSettingChange?
    /// Write error for this window's `.pre/settings.json` (e.g. refusing to overwrite malformed JSON).
    @Published var workspaceWriteError: String?

    private var clearHighlightTask: Task<Void, Never>?

    /// Back to a fresh Settings (closing its pane).
    func reset() {
        clearHighlightTask?.cancel()
        clearHighlightTask = nil
        selectedCategory = .general
        selectedAgentProvider = .claude
        advancedExpansion = [:]
        scope = .global
        searchQuery = ""
        highlightedKey = nil
        pendingProposal = nil
        workspaceWriteError = nil
    }

    func focus(key: String, in registry: SettingsRegistry) {
        if let descriptor = registry.descriptor(forKey: key) {
            selectedCategory = SettingsCategory.category(for: descriptor)
            searchQuery = ""
        }
        if key.hasPrefix("agent.claude.") {
            selectedAgentProvider = .claude
            if Self.advancedAgentKeys.contains(key) { advancedExpansion[.claude] = true }
        } else if key.hasPrefix("agent.codex.") {
            selectedAgentProvider = .codex
            if Self.advancedAgentKeys.contains(key) { advancedExpansion[.codex] = true }
        } else if key.hasPrefix("agent.antigravity.") {
            selectedAgentProvider = .antigravity
            if Self.advancedAgentKeys.contains(key) { advancedExpansion[.antigravity] = true }
        }
        highlightedKey = key
        clearHighlightTask?.cancel()
        clearHighlightTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            if self?.highlightedKey == key {
                self?.highlightedKey = nil
            }
        }
    }

    private static let advancedAgentKeys: Set<String> = [
        SettingKey.agentClaudeBinary.rawValue,
        SettingKey.agentClaudeInteractiveApprovals.rawValue,
        SettingKey.agentClaudeIdleTimeoutMinutes.rawValue,
        SettingKey.agentCodexBinary.rawValue,
        SettingKey.agentCodexProfile.rawValue,
        SettingKey.agentCodexIdleTimeoutMinutes.rawValue,
        SettingKey.agentAntigravityBinary.rawValue,
        SettingKey.agentAntigravityIdleTimeoutMinutes.rawValue
    ]

    func presentProposal(_ proposal: ProposedSettingChange, in registry: SettingsRegistry) {
        scope = proposal.scope
        pendingProposal = proposal
        focus(key: proposal.key, in: registry)
    }

    func dismissProposal() {
        pendingProposal = nil
    }
}

/// In-window Settings smart entry (`⌘,` / `Pre › Settings…`), presented as a popup by default
/// and expandable into a pane or pinnable in the sidebar.
///
/// Uses a two-column searchable layout (category list + filter on the left, grouped settings
/// on the right) that collapses to a compact top picker in narrow splits (`< 500 pt`), with a
/// `Global | Workspace` scope switcher so both `settings.json` layers can be edited in place.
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

/// Scope-aware editing facade passed to each setting control so every control works identically
/// in Global and Workspace scopes while enforcing `SettingScope` rules.
@MainActor
private struct SettingsEditContext {
    let scope: SettingsLayerKind
    let settings: SettingsManager
    let window: WorkspaceWindowModel
    let effective: ResolvedSettings
    let highlightedKey: String?
    let switchToGlobal: () -> Void

    var isActiveFileMalformed: Bool {
        switch scope {
        case .global: settings.globalLayer.isMalformed
        case .workspace: window.workspaceSettingsLayer?.isMalformed == true
        }
    }

    func isGlobalOnlyInWorkspace(_ descriptor: SettingDescriptor) -> Bool {
        scope == .workspace && descriptor.scope == .global
    }

    func isReadOnly(_ descriptor: SettingDescriptor) -> Bool {
        isActiveFileMalformed || isGlobalOnlyInWorkspace(descriptor)
    }

    func hasExplicitValue(forKey key: String) -> Bool {
        switch scope {
        case .global: settings.globalLayer.values[key] != nil
        case .workspace: window.workspaceSettingsLayer?.values[key] != nil
        }
    }

    func boolValue(for key: SettingKey<Bool>) -> Bool {
        switch scope {
        case .global: settings.globalResolved().bool(for: key)
        case .workspace: effective.bool(for: key)
        }
    }

    func intValue(for key: SettingKey<Int>) -> Int {
        switch scope {
        case .global: settings.globalResolved().int(for: key)
        case .workspace: effective.int(for: key)
        }
    }

    func doubleValue(for key: SettingKey<Double>) -> Double {
        switch scope {
        case .global: settings.globalResolved().double(for: key)
        case .workspace: effective.double(for: key)
        }
    }

    func stringValue(for key: SettingKey<String>) -> String {
        switch scope {
        case .global: settings.globalResolved().string(for: key)
        case .workspace: effective.string(for: key)
        }
    }

    func set(_ value: SettingValue?, forKey key: String) {
        switch scope {
        case .global: settings.setGlobal(value, forKey: key)
        case .workspace: settings.setWorkspace(value, forKey: key, in: window)
        }
    }

    func reset(key: String) {
        switch scope {
        case .global: settings.resetGlobal(key: key)
        case .workspace: settings.resetWorkspace(key: key, in: window)
        }
    }
}

private struct SettingsContent: View {
    @ObservedObject var window: WorkspaceWindowModel
    @ObservedObject var state: SettingsViewState
    @ObservedObject var store: AppEnvironmentStore
    @ObservedObject var settings: SettingsManager
    @ObservedObject var syntax: SyntaxPreferences

    private var activeScope: SettingsLayerKind {
        window.mainFolder == nil ? .global : state.scope
    }

    private var editContext: SettingsEditContext {
        SettingsEditContext(
            scope: activeScope,
            settings: settings,
            window: window,
            effective: window.settings,
            highlightedKey: state.highlightedKey,
            switchToGlobal: { state.scope = .global }
        )
    }

    private var trimmedQuery: String {
        state.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isSearching: Bool { !trimmedQuery.isEmpty }

    private var activeFileURL: URL {
        if activeScope == .workspace, let mainFolder = window.mainFolder {
            return SettingsFile.workspaceURL(mainFolder: mainFolder)
        }
        return settings.globalURL
    }

    private var activeWriteError: String? {
        activeScope == .workspace ? state.workspaceWriteError : settings.writeError
    }

    private var activeDiagnostics: [SettingsDiagnostic] {
        switch activeScope {
        case .global: settings.globalLayer.diagnostics
        case .workspace: window.workspaceSettingsLayer?.diagnostics ?? []
        }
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

    var body: some View {
        GeometryReader { proxy in
            if proxy.size.width >= 500 {
                HStack(spacing: 0) {
                    sidebarColumn
                        .frame(width: 178)
                    Divider()
                    detailPane
                }
            } else {
                VStack(spacing: 0) {
                    compactNavigationBar
                    Divider()
                    detailPane
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("PreSettingsView")
    }

    private func settingProposalBanner(_ proposal: ProposedSettingChange) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "sparkles")
                .font(.system(size: 13))
                .foregroundStyle(.paneSecondary)
            VStack(alignment: .leading, spacing: 2) {
                Text("Proposed Change · \(proposal.scope == .workspace ? "Workspace" : "Global")")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                Text("\(proposal.title): \(proposal.currentDisplayValue) → \(proposal.proposedDisplayValue)")
                    .font(.caption)
                    .foregroundStyle(.primary)
                if !proposal.reason.isEmpty {
                    Text(proposal.reason)
                        .font(.caption2)
                        .foregroundStyle(.paneSecondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            Button("Cancel") {
                state.dismissProposal()
            }
            .controlSize(.small)
            .buttonStyle(.bordered)
            .accessibilityIdentifier("PreSettingProposalCancelButton")

            Button("Apply") {
                switch proposal.scope {
                case .global:
                    settings.setGlobal(proposal.proposedValue, forKey: proposal.key)
                case .workspace:
                    settings.setWorkspace(proposal.proposedValue, forKey: proposal.key, in: window)
                }
                state.dismissProposal()
                state.focus(key: proposal.key, in: settings.registry)
            }
            .controlSize(.small)
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("PreSettingProposalApplyButton")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .paneCardSurface(cornerRadius: 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("PreSettingProposalBanner")
    }

    // MARK: - Left Category Column (Wide)

    private var sidebarColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            searchField
                .padding(.horizontal, 10)
                .padding(.top, 10)
                .padding(.bottom, 8)

            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(SettingsCategory.appCategories) { category in
                        categoryRow(category)
                    }

                    Divider()
                        .padding(.vertical, 6)
                        .padding(.horizontal, 6)

                    Text("Agents")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.paneTertiary)
                        .textCase(.uppercase)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 2)

                    ForEach(SettingsCategory.agentCategories) { category in
                        categoryRow(category)
                    }
                }
                .padding(.horizontal, 8)
            }

            Spacer(minLength: 8)

            Divider()

            VStack(alignment: .leading, spacing: 2) {
                Text(activeScope == .workspace ? "Workspace file" : "Global file")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.paneSecondary)
                Text(shortFilePath)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.paneTertiary)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            .help(activeFileURL.path)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
    }

    private func categoryRow(_ category: SettingsCategory) -> some View {
        let isSelected = !isSearching && state.selectedCategory == category
        let count = isSearching ? matchCount(in: category) : 0
        let hasProblem = category == .general && !allProblems.isEmpty

        return Button {
            state.selectedCategory = category
            if isSearching {
                state.searchQuery = ""
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: category.symbolName)
                    .font(.system(size: 13))
                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                    .frame(width: 18)
                Text(category.title)
                    .font(.callout)
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if isSearching && count > 0 {
                    Text("\(count)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.paneSecondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(.quaternary, in: Capsule())
                } else if hasProblem {
                    Circle()
                        .fill(.orange)
                        .frame(width: 6, height: 6)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.14) : Color.clear)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("PreSettingsCategory_\(category.rawValue)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: - Narrow Header Fallback (< 500 pt)

    private var compactNavigationBar: some View {
        VStack(spacing: 8) {
            searchField
            if !isSearching {
                ScrollView(.horizontal, showsIndicators: false) {
                    CardHeaderCapsule(accessibilityLabel: "Settings category") {
                        ForEach(SettingsCategory.allCases) { category in
                            ToolbarTextSegment(
                                title: category.title,
                                isSelected: state.selectedCategory == category,
                                helpText: "Show \(category.title) settings"
                            ) {
                                state.selectedCategory = category
                            }
                            .accessibilityIdentifier("PreSettingsCategory_\(category.rawValue)")
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var searchField: some View {
        SettingsSearchField(query: $state.searchQuery, onEscape: { window.escape() })
        .padding(.horizontal, 8)
        .padding(.vertical, 2)
        .paneInputSurface(cornerRadius: 6)
    }

    // MARK: - Right Detail Form

    private var detailPane: some View {
        ScrollViewReader { scrollProxy in
            VStack(spacing: 0) {
                if let proposal = state.pendingProposal {
                    settingProposalBanner(proposal)
                        .padding(.horizontal, 16)
                        .padding(.top, 12)
                        .padding(.bottom, 4)
                }
                Group {
                    if isSearching {
                        searchResultsContent
                    } else {
                        Form {
                            malformedBannerIfNeeded
                            categorySections(for: state.selectedCategory)
                        }
                        .formStyle(.grouped)
                        .scrollContentBackground(.hidden)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onAppear {
                if let key = state.highlightedKey {
                    DispatchQueue.main.async {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            scrollProxy.scrollTo(key, anchor: .center)
                        }
                    }
                }
            }
            .onChange(of: state.highlightedKey) {
                if let key = state.highlightedKey {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        scrollProxy.scrollTo(key, anchor: .center)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var searchResultsContent: some View {
        let matchedCategories = SettingsCategory.allCases.filter { matchCount(in: $0) > 0 }
        if matchedCategories.isEmpty {
            ContentUnavailableView.search(text: trimmedQuery)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Form {
                malformedBannerIfNeeded
                ForEach(matchedCategories) { category in
                    categorySections(for: category, filtering: true)
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
        }
    }

    @ViewBuilder
    private func categorySections(for category: SettingsCategory, filtering: Bool = false) -> some View {
        switch category {
        case .sidebar:
            sidebarSections(filtering: filtering)
        case .general:
            generalSections(filtering: filtering)
        case .editor:
            editorSections(filtering: filtering)
        case .keyboard:
            keyboardSections(filtering: filtering)
        case .environment:
            environmentSections(filtering: filtering)
        case .hosts:
            if !filtering || matchesKeywords(Self.hostsSearchKeywords) {
                ExecutionHostsSections()
            }
        case .agents:
            agentsSections(filtering: filtering)
        case .profiles:
            profilesSections(filtering: filtering)
        case .skills:
            skillsSections(filtering: filtering)
        case .voice:
            voiceSections(filtering: filtering)
        }
    }

    // MARK: - Keyboard Category

    @ViewBuilder
    private func keyboardSections(filtering: Bool) -> some View {
        if !filtering || matches(key: .terminalOptionAsMeta) {
            Section("Terminal") {
                SettingToggleRow(key: .terminalOptionAsMeta, context: editContext)
            }
        }
        Section {
            Text("Shortcuts apply in every window. A shortcut for a specific place (Text Editor, Terminal…) wins over one for Everywhere, and yours win over the built-in ones.")
                .font(.callout)
                .foregroundStyle(.paneSecondary)
        }
        if let descriptor = settings.registry.descriptor(forKey: "commands.keybindings") {
            KeyboardShortcutsSections(settings: settings, query: filtering ? trimmedQuery : "")
                .disabled(editContext.isReadOnly(descriptor))
        }
    }

    @ViewBuilder
    private var groupOrderControls: some View {
        let context = editContext
        let key = SettingKey.sidebarGroupOrder.rawValue
        let resolved = context.scope == .global ? settings.globalResolved() : context.effective
        let groups = DynamicSidebarGroup.normalized(resolved.stringArray(for: .sidebarGroupOrder))
        if let descriptor = settings.registry.descriptor(forKey: key) {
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
                .disabled(context.isReadOnly(descriptor))
            }
            if context.hasExplicitValue(forKey: key) {
                Button("Reset Group Order") { context.reset(key: key) }
                    .disabled(context.isReadOnly(descriptor))
            }
        }
    }

    // MARK: - Sidebar Category

    @ViewBuilder
    private func sidebarSections(filtering: Bool) -> some View {
        let showOrder = !filtering || matches(key: .sidebarOrder) || matches(key: .sidebarGroupOrder)
        let showSuggest = !filtering || matches(key: .sidebarSuggestExtras)
        if showOrder || showSuggest {
            Section("Layout") {
                if showOrder {
                    SettingEnumPickerRow(key: .sidebarOrder, context: editContext)
                    if editContext.stringValue(for: .sidebarOrder) == DynamicSidebarMode.custom.rawValue {
                        groupOrderControls
                    }
                }
                if showSuggest {
                    SettingToggleRow(key: .sidebarSuggestExtras, context: editContext)
                        .disabled(!window.settings.bool(for: .intelligenceEnabled))
                }
            }
        }

        let showFiles = !filtering || matches(key: .sidebarFileLimit)
        let showFolders = !filtering || matches(key: .sidebarFolderLimit)
        let showTerminals = !filtering || matches(key: .sidebarHistoryLimit)
        let showCommits = !filtering || matches(key: .sidebarCommitLimit)
        let showChats = !filtering || matches(key: .sidebarChatLimit)
        if showFiles || showFolders || showTerminals || showCommits || showChats {
            Section {
                if showFiles {
                    SettingIntStepperRow(key: .sidebarFileLimit, titleOverride: "Recent Files",
                                         unitSingular: "file", unitPlural: "files",
                                         range: -1...20, context: editContext, showDescription: false, unlimitedValue: -1)
                }
                if showFolders {
                    SettingIntStepperRow(key: .sidebarFolderLimit, titleOverride: "Recent Folders",
                                         unitSingular: "folder", unitPlural: "folders",
                                         range: -1...20, context: editContext, showDescription: false, unlimitedValue: -1)
                }
                if showTerminals {
                    SettingIntStepperRow(key: .sidebarHistoryLimit, titleOverride: "Past Terminals",
                                         unitSingular: "terminal", unitPlural: "terminals",
                                         range: -1...100, context: editContext, showDescription: false, unlimitedValue: -1)
                }
                if showCommits {
                    SettingIntStepperRow(key: .sidebarCommitLimit, titleOverride: "Recent Commits",
                                         unitSingular: "commit", unitPlural: "commits",
                                         range: 0...SettingKey.loadedCommitCount, context: editContext, showDescription: false)
                }
                if showChats {
                    SettingIntStepperRow(key: .sidebarChatLimit, titleOverride: "Past Chats",
                                         unitSingular: "chat", unitPlural: "chats",
                                         range: -1...100, context: editContext, showDescription: false, unlimitedValue: -1)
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

    // MARK: - General Category

    @ViewBuilder
    private func generalSections(filtering: Bool) -> some View {
        let showKeepPreOutOfGit = !filtering || matches(key: .workspaceKeepPreOutOfGit)
        let showDefaultBranch = !filtering || matches(key: .workspaceDefaultBranch)
        let showPlanFolder = !filtering || matches(key: .planFolder)
        if showKeepPreOutOfGit || showDefaultBranch || showPlanFolder {
            Section("Workspace") {
                if showKeepPreOutOfGit {
                    SettingToggleRow(
                        key: .workspaceKeepPreOutOfGit,
                        context: editContext
                    )
                }
                if showDefaultBranch {
                    SettingTextRow(
                        key: .workspaceDefaultBranch,
                        context: editContext,
                        monospaced: true,
                        accessibilityID: "PreDefaultBranchField"
                    )
                }
                if showPlanFolder {
                    SettingTextRow(
                        key: .planFolder,
                        context: editContext,
                        monospaced: true,
                        accessibilityID: "PrePlanFolderField"
                    )
                    if window.mainFolder != nil {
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
        }

        let showUtilityPopups = !filtering || matches(key: .utilitiesOpenAsPopups)
        let showCommandBarPopups = !filtering || matches(key: .commandBarOpensPopups)
        if showUtilityPopups || showCommandBarPopups {
            Section("Panes") {
                if showUtilityPopups {
                    SettingToggleRow(key: .utilitiesOpenAsPopups, context: editContext)
                }
                if showCommandBarPopups {
                    SettingToggleRow(key: .commandBarOpensPopups, context: editContext)
                }
            }
        }

        let showIntelligenceEnabled = !filtering || matches(key: .intelligenceEnabled)
        let showIntentAutoTrigger = !filtering || matches(key: .intelligenceIntentAutoTrigger)
        let showAutoGenerateCommitMessage = !filtering || matches(key: .intelligenceAutoGenerateCommitMessage)
        let showPullRequestDrafter = !filtering || matches(key: .intelligencePullRequestDrafter)
        if showIntelligenceEnabled || showIntentAutoTrigger || showAutoGenerateCommitMessage || showPullRequestDrafter {
            Section("Intelligence") {
                if showIntelligenceEnabled {
                    SettingToggleRow(
                        key: .intelligenceEnabled,
                        context: editContext
                    )
                }
                if showIntentAutoTrigger {
                    SettingToggleRow(
                        key: .intelligenceIntentAutoTrigger,
                        context: editContext
                    )
                }
                if showAutoGenerateCommitMessage {
                    SettingToggleRow(
                        key: .intelligenceAutoGenerateCommitMessage,
                        context: editContext
                    )
                }
                if showPullRequestDrafter {
                    SettingEnumPickerRow(
                        key: .intelligencePullRequestDrafter,
                        context: editContext
                    )
                }
                if showIntelligenceEnabled {
                    let availability = window.intelligenceAvailability
                    LabeledContent("Model Status") {
                        Text(availability.statusSummary)
                            .font(.caption)
                            .foregroundStyle(.paneSecondary)
                            .accessibilityIdentifier("PreIntelligenceStatusLabel")
                    }
                }
            }
        }

        if !filtering {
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

    // MARK: - Editor Category

    @ViewBuilder
    private func editorSections(filtering: Bool) -> some View {
        let showTheme = !filtering || matches(key: .editorTheme)
        let showFontFamily = !filtering || matches(key: .editorFontFamily)
        let showFontSize = !filtering || matches(key: .editorFontSize)
        if showTheme || showFontFamily || showFontSize {
            Section("Appearance") {
                if showTheme {
                    themePickerRow
                }
                if showFontFamily {
                    SettingTextRow(
                        key: .editorFontFamily,
                        context: editContext,
                        accessibilityID: "PreEditorFontFamilyField"
                    )
                }
                if showFontSize {
                    SettingDoubleStepperRow(
                        key: .editorFontSize,
                        unit: "pt",
                        range: 8...72,
                        step: 1,
                        context: editContext,
                        accessibilityID: "PreEditorFontSizeStepper"
                    )
                }
            }
        }

        let showTabSize = !filtering || matches(key: .editorTabSize)
        let showInsertSpaces = !filtering || matches(key: .editorInsertSpaces)
        let showDetectIndentation = !filtering || matches(key: .editorDetectIndentation)
        let showWordWrap = !filtering || matches(key: .editorWordWrap)
        let showLineNumbers = !filtering || matches(key: .editorLineNumbers)
        if showTabSize || showInsertSpaces || showDetectIndentation || showWordWrap || showLineNumbers {
            Section("Indentation & Display") {
                if showTabSize {
                    SettingIntStepperRow(
                        key: .editorTabSize,
                        unitSingular: "space",
                        unitPlural: "spaces",
                        range: 1...16,
                        context: editContext,
                        accessibilityID: "PreEditorTabSizeStepper"
                    )
                }
                if showInsertSpaces {
                    SettingToggleRow(
                        key: .editorInsertSpaces,
                        context: editContext,
                        accessibilityID: "PreEditorInsertSpacesToggle"
                    )
                }
                if showDetectIndentation {
                    SettingToggleRow(
                        key: .editorDetectIndentation,
                        context: editContext
                    )
                }
                if showWordWrap {
                    SettingToggleRow(
                        key: .editorWordWrap,
                        context: editContext,
                        accessibilityID: "PreEditorWordWrapToggle"
                    )
                }
                if showLineNumbers {
                    SettingToggleRow(
                        key: .editorLineNumbers,
                        context: editContext,
                        accessibilityID: "PreEditorLineNumbersToggle"
                    )
                }
            }
        }

        if !filtering || matches(key: .editorDiffLayout) {
            Section("Diffs") {
                SettingEnumPickerRow(
                    key: .editorDiffLayout,
                    context: editContext
                )
            }
        }
    }

    @ViewBuilder
    private var themePickerRow: some View {
        let key = SettingKey.editorTheme
        if let descriptor = settings.registry.descriptor(forKey: key.rawValue) {
            let current = editContext.stringValue(for: key)
            let resolved = window.settings.resolve(descriptor: descriptor)
            let binding = Binding<String>(
                get: { current },
                set: { editContext.set(.string($0), forKey: key.rawValue) }
            )

            VStack(alignment: .leading, spacing: 4) {
                LabeledContent {
                    HStack(spacing: 8) {
                        Picker("Theme", selection: binding) {
                            Text("Built-in").tag("")
                            ForEach(syntax.choices.keys.sorted(), id: \.self) { Text($0).tag($0) }
                            if !current.isEmpty && syntax.choices[current] == nil {
                                Text("\(current) (unavailable)").tag(current)
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                        .disabled(editContext.isReadOnly(descriptor))

                        SettingScopePill(
                            descriptor: descriptor,
                            resolved: resolved,
                            context: editContext,
                            onOpenWorkspace: { state.scope = .workspace }
                        )

                        if editContext.hasExplicitValue(forKey: key.rawValue) && !editContext.isReadOnly(descriptor) {
                            Button("Reset") {
                                editContext.reset(key: key.rawValue)
                            }
                            .controlSize(.small)
                        }
                    }
                } label: {
                    SettingRowLabel(title: descriptor.title, descriptor: descriptor, context: editContext)
                }
                SettingCaptionRow(descriptor: descriptor)

                if !syntax.problems.isEmpty {
                    ScrollView {
                        Text(syntax.problems.joined(separator: "\n"))
                            .font(.system(.caption, design: .monospaced))
                            .popupSafeTextSelection()
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 64)
                }
            }
            .settingRowHighlight(key: key.rawValue, highlightedKey: state.highlightedKey)
        }
    }

    // MARK: - Environment Category

    @ViewBuilder
    private func environmentSections(filtering: Bool) -> some View {
        let showEnv = !filtering || matches(key: .environmentPathOverride) || matchesKeywords(["shell", "path", "environment"])
        let showTools = !filtering || matchesKeywords(["tools", "command-line", "cli", "git", "gh", "claude", "codex", "agy", "antigravity"])

        if !filtering || matches(key: .terminalHistoryLimit) {
            Section("Terminal") {
                SettingIntStepperRow(key: .terminalHistoryLimit, unitSingular: "terminal", unitPlural: "terminals",
                                     range: 0...100, context: editContext, accessibilityID: "PreTerminalHistoryLimit")
            }
        }
        if !filtering || matchesKeywords(["shell command", "pre", "path", "terminal", "cli", "install"]) {
            ShellCommandSection(installer: .shared)
        }
        if showEnv {
            environmentSection
        }
        if showTools {
            toolsSection
        }
    }

    private var environmentSection: some View {
        let descriptor = settings.registry.descriptor(forKey: SettingKey.environmentPathOverride.rawValue)
        let isGlobalOnlyDisabled = descriptor.map { editContext.isGlobalOnlyInWorkspace($0) } ?? false
        let isDisabled = editContext.isActiveFileMalformed || isGlobalOnlyDisabled

        return Section("Shell Environment") {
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

            VStack(alignment: .leading, spacing: 4) {
                LabeledContent {
                    HStack(spacing: 8) {
                        TextField(
                            "PATH Override",
                            text: $store.pathOverride,
                            prompt: Text("/opt/homebrew/bin:~/.local/bin")
                        )
                        .labelsHidden()
                        .font(.system(.body, design: .monospaced))
                        .multilineTextAlignment(.leading)
                        .paneTextField()
                        .frame(maxWidth: 260)
                        .disabled(isDisabled)
                        .onSubmit {
                            store.refreshTools()
                        }
                        .accessibilityIdentifier("PrePathOverrideField")

                        if !store.pathOverride.isEmpty && !isDisabled {
                            Button("Reset") {
                                store.clearPathOverride()
                            }
                            .controlSize(.small)
                        }
                    }
                } label: {
                    if let descriptor {
                        SettingRowLabel(title: descriptor.title, descriptor: descriptor, context: editContext)
                    } else {
                        Text("PATH Override")
                    }
                }

                if let descriptor {
                    SettingCaptionRow(descriptor: descriptor)
                }
            }
            .settingRowHighlight(key: SettingKey.environmentPathOverride.rawValue, highlightedKey: state.highlightedKey)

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

    // MARK: - Agents Category

    private static let agentProviders: [ChatProvider] = [.claude, .codex, .antigravity]

    private func advancedExpandedBinding(for provider: ChatProvider) -> Binding<Bool> {
        Binding(
            get: {
                state.advancedExpansion[provider] ?? hasExplicitAdvancedValue(for: provider)
            },
            set: { expanded in
                state.advancedExpansion[provider] = expanded
            }
        )
    }

    private func hasExplicitAdvancedValue(for provider: ChatProvider) -> Bool {
        switch provider {
        case .claude:
            return editContext.hasExplicitValue(forKey: SettingKey.agentClaudeBinary.rawValue)
                || editContext.hasExplicitValue(forKey: SettingKey.agentClaudeInteractiveApprovals.rawValue)
                || editContext.hasExplicitValue(forKey: SettingKey.agentClaudeIdleTimeoutMinutes.rawValue)
        case .codex:
            return editContext.hasExplicitValue(forKey: SettingKey.agentCodexBinary.rawValue)
                || editContext.hasExplicitValue(forKey: SettingKey.agentCodexProfile.rawValue)
                || editContext.hasExplicitValue(forKey: SettingKey.agentCodexIdleTimeoutMinutes.rawValue)
        case .antigravity:
            return editContext.hasExplicitValue(forKey: SettingKey.agentAntigravityBinary.rawValue)
                || editContext.hasExplicitValue(forKey: SettingKey.agentAntigravityIdleTimeoutMinutes.rawValue)
        case .fixture:
            return false
        }
    }

    @ViewBuilder
    private func agentsSections(filtering: Bool) -> some View {
        let showDefaultProvider = !filtering || matches(key: .agentDefaultProvider)
        let showPermission = !filtering || matches(key: .agentPermissionLevel)
        let showAutoArchive = !filtering || matches(key: .agentAutoArchiveMinimizedChats)
        if showDefaultProvider || showPermission || showAutoArchive {
            Section("Defaults") {
                if showDefaultProvider {
                    SettingEnumPickerRow(key: .agentDefaultProvider, context: editContext)
                }
                if showPermission {
                    SettingEnumPickerRow(key: .agentPermissionLevel, context: editContext)
                }
                if showAutoArchive {
                    SettingEnumPickerRow(key: .agentAutoArchiveMinimizedChats, context: editContext)
                }
            }
        }

        if filtering {
            filteredProviderSections
            if matchesKeywords(Self.usageSearchKeywords) {
                Section(window.agentProfile.map { "Usage · \($0.name)" } ?? "Usage") {
                    ForEach(Self.agentProviders, id: \.self) { provider in
                        AgentProviderUsageView(window: window, provider: provider, showProviderTitle: true)
                    }
                }
            }
        } else {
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

                providerPrimaryRows(for: provider)

                ClickableDisclosureGroup("Advanced", isExpanded: advancedExpandedBinding(for: provider)) {
                    providerAdvancedRows(for: provider)
                }
            }

            Section {
                AgentProviderUsageView(window: window, provider: provider)
            }
        }
    }

    @ViewBuilder
    private func providerPrimaryRows(for provider: ChatProvider) -> some View {
        switch provider {
        case .claude:
            SettingModelPickerRow(provider: .claude, titleOverride: "Model", context: editContext)
            SettingEnumPickerRow(key: .agentClaudeEffort, titleOverride: "Reasoning Effort", context: editContext)
        case .codex:
            SettingModelPickerRow(provider: .codex, titleOverride: "Model", context: editContext)
            SettingEnumPickerRow(key: .agentCodexEffort, titleOverride: "Reasoning Effort", context: editContext)
            SettingEnumPickerRow(key: .agentCodexSandbox, titleOverride: "Sandbox", context: editContext)
        case .antigravity:
            SettingModelPickerRow(provider: .antigravity, titleOverride: "Model", context: editContext)
            SettingEnumPickerRow(key: .agentAntigravityEffort, titleOverride: "Reasoning Effort", context: editContext)
        case .fixture:
            EmptyView()
        }
    }

    @ViewBuilder
    private func providerAdvancedRows(for provider: ChatProvider) -> some View {
        switch provider {
        case .claude:
            SettingToggleRow(key: .agentClaudeInteractiveApprovals, titleOverride: "Interactive Approvals", context: editContext)
            SettingTextRow(key: .agentClaudeBinary, titleOverride: "Binary", context: editContext, monospaced: true)
            SettingIntStepperRow(key: .agentClaudeIdleTimeoutMinutes, titleOverride: "Idle Timeout",
                                 unitSingular: "minute", unitPlural: "minutes",
                                 range: 0...1440, step: 5, context: editContext, offValue: 0)
        case .codex:
            SettingTextRow(key: .agentCodexProfile, titleOverride: "Config Profile", context: editContext, monospaced: true)
            SettingTextRow(key: .agentCodexBinary, titleOverride: "Binary", context: editContext, monospaced: true)
            SettingIntStepperRow(key: .agentCodexIdleTimeoutMinutes, titleOverride: "Idle Timeout",
                                 unitSingular: "minute", unitPlural: "minutes",
                                 range: 0...1440, step: 5, context: editContext, offValue: 0)
        case .antigravity:
            SettingTextRow(key: .agentAntigravityBinary, titleOverride: "Binary", context: editContext, monospaced: true)
            SettingIntStepperRow(key: .agentAntigravityIdleTimeoutMinutes, titleOverride: "Idle Timeout",
                                 unitSingular: "minute", unitPlural: "minutes",
                                 range: 0...1440, step: 5, context: editContext, offValue: 0)
        case .fixture:
            EmptyView()
        }
    }

    @ViewBuilder
    private var filteredProviderSections: some View {
        let showClaudeBinary = matches(key: .agentClaudeBinary)
        let showClaudeModel = matches(key: .agentClaudeModel)
        let showClaudeInteractive = matches(key: .agentClaudeInteractiveApprovals)
        let showClaudeEffort = matches(key: .agentClaudeEffort)
        let showClaudeIdle = matches(key: .agentClaudeIdleTimeoutMinutes)
        if showClaudeBinary || showClaudeModel || showClaudeInteractive || showClaudeEffort || showClaudeIdle {
            Section("Claude Code") {
                if showClaudeModel {
                    SettingModelPickerRow(provider: .claude, titleOverride: "Model", context: editContext)
                }
                if showClaudeEffort {
                    SettingEnumPickerRow(key: .agentClaudeEffort, titleOverride: "Reasoning Effort", context: editContext)
                }
                if showClaudeInteractive {
                    SettingToggleRow(key: .agentClaudeInteractiveApprovals, titleOverride: "Interactive Approvals", context: editContext)
                }
                if showClaudeBinary {
                    SettingTextRow(key: .agentClaudeBinary, titleOverride: "Binary", context: editContext, monospaced: true)
                }
                if showClaudeIdle {
                    SettingIntStepperRow(key: .agentClaudeIdleTimeoutMinutes, titleOverride: "Idle Timeout",
                                         unitSingular: "minute", unitPlural: "minutes",
                                         range: 0...1440, step: 5, context: editContext, offValue: 0)
                }
            }
        }

        let showCodexBinary = matches(key: .agentCodexBinary)
        let showCodexModel = matches(key: .agentCodexModel)
        let showCodexEffort = matches(key: .agentCodexEffort)
        let showCodexSandbox = matches(key: .agentCodexSandbox)
        let showCodexProfile = matches(key: .agentCodexProfile)
        let showCodexIdle = matches(key: .agentCodexIdleTimeoutMinutes)
        if showCodexBinary || showCodexModel || showCodexEffort || showCodexSandbox || showCodexProfile || showCodexIdle {
            Section("Codex") {
                if showCodexModel {
                    SettingModelPickerRow(provider: .codex, titleOverride: "Model", context: editContext)
                }
                if showCodexEffort {
                    SettingEnumPickerRow(key: .agentCodexEffort, titleOverride: "Reasoning Effort", context: editContext)
                }
                if showCodexSandbox {
                    SettingEnumPickerRow(key: .agentCodexSandbox, titleOverride: "Sandbox", context: editContext)
                }
                if showCodexProfile {
                    SettingTextRow(key: .agentCodexProfile, titleOverride: "Config Profile", context: editContext, monospaced: true)
                }
                if showCodexBinary {
                    SettingTextRow(key: .agentCodexBinary, titleOverride: "Binary", context: editContext, monospaced: true)
                }
                if showCodexIdle {
                    SettingIntStepperRow(key: .agentCodexIdleTimeoutMinutes, titleOverride: "Idle Timeout",
                                         unitSingular: "minute", unitPlural: "minutes",
                                         range: 0...1440, step: 5, context: editContext, offValue: 0)
                }
            }
        }

        let showAntigravityBinary = matches(key: .agentAntigravityBinary)
        let showAntigravityModel = matches(key: .agentAntigravityModel)
        let showAntigravityEffort = matches(key: .agentAntigravityEffort)
        let showAntigravityIdle = matches(key: .agentAntigravityIdleTimeoutMinutes)
        if showAntigravityBinary || showAntigravityModel || showAntigravityEffort || showAntigravityIdle {
            Section("Antigravity") {
                if showAntigravityModel {
                    SettingModelPickerRow(provider: .antigravity, titleOverride: "Model", context: editContext)
                }
                if showAntigravityEffort {
                    SettingEnumPickerRow(key: .agentAntigravityEffort, titleOverride: "Reasoning Effort", context: editContext)
                }
                if showAntigravityBinary {
                    SettingTextRow(key: .agentAntigravityBinary, titleOverride: "Binary", context: editContext, monospaced: true)
                }
                if showAntigravityIdle {
                    SettingIntStepperRow(key: .agentAntigravityIdleTimeoutMinutes, titleOverride: "Idle Timeout",
                                         unitSingular: "minute", unitPlural: "minutes",
                                         range: 0...1440, step: 5, context: editContext, offValue: 0)
                }
            }
        }
    }

    // MARK: - Profiles Category

    @ViewBuilder
    private func profilesSections(filtering: Bool) -> some View {
        if !filtering || matchesKeywords(Self.profileSearchKeywords)
            || (settings.registry.descriptor(forKey: AgentProfile.settingKey).map(matchesDescriptor) ?? false) {
            AgentProfilesSections(settings: settings, window: window)
        }
    }

    // MARK: - Skills Category

    @ViewBuilder
    private func skillsSections(filtering: Bool) -> some View {
        let query = filtering ? trimmedQuery : ""
        if !filtering || matchesKeywords(Self.skillsSearchKeywords) || AgentSkillsSection.hasMatchingSkill(in: window.skillCatalog.skills, query: query) {
            AgentSkillsSection(window: window, query: matchesKeywords(Self.skillsSearchKeywords) ? "" : query)
        }
    }

    // MARK: - Voice Category

    @ViewBuilder
    private func voiceSections(filtering: Bool) -> some View {
        let showVoiceEnabled = !filtering || matches(key: .agentVoiceEnabled)
        let showVoiceIdentifier = !filtering || matches(key: .agentVoiceIdentifier)
        let showVoiceRate = !filtering || matches(key: .agentVoiceRate)
        let showVoiceSilence = !filtering || matches(key: .agentVoiceSilenceSeconds)
        if showVoiceEnabled || showVoiceIdentifier || showVoiceRate || showVoiceSilence {
            let voiceEnabled = editContext.boolValue(for: .agentVoiceEnabled)
            Section("Voice Mode") {
                if showVoiceEnabled {
                    SettingToggleRow(key: .agentVoiceEnabled, context: editContext)
                        .onChange(of: voiceEnabled) { _, enabled in
                            if !enabled {
                                window.chatVoice.stop()
                            }
                        }
                }
                if showVoiceIdentifier {
                    SettingVoicePickerRow(context: editContext)
                        .disabled(!voiceEnabled)
                }
                if showVoiceRate {
                    SettingVoiceRateRow(context: editContext)
                        .disabled(!voiceEnabled)
                }
                if showVoiceSilence {
                    SettingDoubleStepperRow(
                        key: .agentVoiceSilenceSeconds,
                        unit: "s",
                        range: 0.6...4.0,
                        step: 0.2,
                        context: editContext
                    )
                    .disabled(!voiceEnabled)
                }
            }
        }
    }

    // MARK: - Shared Helpers

    @ViewBuilder
    private var malformedBannerIfNeeded: some View {
        if editContext.isActiveFileMalformed || activeWriteError != nil {
            let scopeTitle = activeScope == .workspace ? "Workspace .pre/settings.json" : "Global settings.json"
            Section {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(activeWriteError ?? "\(scopeTitle) has a syntax error. Editing controls are paused until it is fixed.")
                            .font(.callout)
                        if let firstDiag = activeDiagnostics.first {
                            Text(firstDiag.message)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.paneSecondary)
                                .popupSafeTextSelection()
                        }
                    }
                    Spacer(minLength: 8)
                    Button("Open JSON") {
                        openActiveSettingsJSON()
                    }
                    .controlSize(.small)
                }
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

    private var shortFilePath: String {
        let path = activeFileURL.path
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home + "/") {
            return "~" + String(path.dropFirst(home.count))
        }
        return path
    }

    private func openActiveSettingsJSON() {
        if activeScope == .workspace {
            settings.openWorkspaceSettings(in: window)
        } else {
            settings.openGlobalSettings(in: window)
        }
    }


    // MARK: - Search Matching

    private func matches<T>(key: SettingKey<T>) -> Bool {
        guard let descriptor = settings.registry.descriptor(forKey: key.rawValue) else { return false }
        return matchesDescriptor(descriptor)
    }

    private func matchesDescriptor(_ descriptor: SettingDescriptor) -> Bool {
        let q = trimmedQuery.lowercased()
        guard !q.isEmpty else { return true }
        return descriptor.title.lowercased().contains(q)
            || descriptor.key.lowercased().contains(q)
            || descriptor.description.lowercased().contains(q)
            || descriptor.section.title.lowercased().contains(q)
    }

    private static let skillsSearchKeywords = ["skill", "skills", "instruction", "plan", ".agents", ".pre"]
    private static let profileSearchKeywords = ["profile", "account", "work", "sign in", "config", "claude_config_dir", "codex_home", "environment"]
    private static let usageSearchKeywords = ["usage", "rate", "limit", "quota", "5-hour", "weekly"]

    private func matchesKeywords(_ keywords: [String]) -> Bool {
        let q = trimmedQuery.lowercased()
        guard !q.isEmpty else { return true }
        return keywords.contains { $0.contains(q) || q.contains($0) }
    }

    private static let hostsSearchKeywords = ["host", "hosts", "ssh", "execution", "server", "remote", "run on"]

    /// Settings changed from right-click menus, with no row here, so a search doesn't count them.
    private static let menuOnlyKeys: Set<String> = [
        SettingKey<[String]>.emptyPaneShortcuts.rawValue,
        SettingKey<Int>.emptyPaneShortcutColumns.rawValue,
        SettingKey<[String]>.emptyPanePinnedFolders.rawValue,
        SettingKey<[String]>.titlebarHiddenItems.rawValue,
        SettingKey<[String]>.paneHeaderHiddenItems.rawValue
    ]

    private func matchCount(in category: SettingsCategory) -> Int {
        var count = settings.registry.descriptors.filter {
            SettingsCategory.category(for: $0) == category && !Self.menuOnlyKeys.contains($0.key) && matchesDescriptor($0)
        }.count
        if category == .keyboard {
            let registry = CommandRegistry(overrides: settings.globalLayer.values["commands.keybindings"])
            count += EditorCommand.allCases.filter { KeyboardShortcutsSections.matches($0, query: trimmedQuery, registry: registry) }.count
        }
        if category == .environment {
            if matchesKeywords(["shell", "environment"]) && !matches(key: .environmentPathOverride) {
                count += 1
            }
            if matchesKeywords(["tools", "command-line", "cli", "git", "gh", "claude", "codex", "agy", "antigravity"]) {
                count += 1
            }
        }
        if category == .hosts, matchesKeywords(Self.hostsSearchKeywords) {
            count += 1
        }
        if category == .agents, matchesKeywords(Self.usageSearchKeywords) {
            count += 1
        }
        if category == .profiles, count == 0, matchesKeywords(Self.profileSearchKeywords) {
            count += 1
        }
        if category == .skills {
            if matchesKeywords(Self.skillsSearchKeywords) {
                count += max(1, window.skillCatalog.skills.count)
            } else {
                count += window.skillCatalog.skills.filter { AgentSkillsSection.matches($0, query: trimmedQuery) }.count
            }
        }
        return count
    }
}

/// The Settings filter field. Typing only updates the field; the query, which re-lays out the
/// whole (non-lazy) grouped form, follows once typing pauses, so each keystroke stays instant.
private struct SettingsSearchField: View {
    @MainActor
    final class Field: ObservableObject {
        @Published var text = ""
        /// Bumped when Settings opens, so the field takes the keys.
        @Published var focusRequest = 0
    }

    @Binding var query: String
    let onEscape: () -> Void
    @StateObject private var field = Field()
    @Environment(\.isOccludedByPopup) private var isOccluded

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13))
                .foregroundStyle(.paneSecondary)
            FindSearchField(
                text: $field.text,
                placeholder: "Filter settings…",
                focusRequest: field.focusRequest,
                canAutoFocus: !isOccluded,
                accessibilityID: "PreSettingsSearchField",
                onTextChanged: {},
                onSubmit: {},
                onEscape: onEscape
            )
            .frame(maxWidth: .infinity, minHeight: 22, maxHeight: 22)
            if !field.text.isEmpty {
                Button {
                    field.text = ""
                    field.focusRequest += 1
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.paneTertiary)
                }
                .buttonStyle(.plain)
                .help("Clear Filter")
                .accessibilityLabel("Clear filter")
            }
        }
        .onAppear {
            field.text = query
            field.focusRequest += 1
        }
        .onChange(of: query) {
            if query != field.text { field.text = query }
        }
        .task(id: field.text) {
            let text = field.text
            if !text.isEmpty {
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled else { return }
            }
            if query != text { query = text }
        }
    }
}

// MARK: - Row Highlighting (Hook for Step 16 AFM3 Proposals)

private extension View {
    func settingRowHighlight(key: String, highlightedKey: String?) -> some View {
        let isHighlighted = highlightedKey == key
        return self
            .id(key)
            .padding(.vertical, isHighlighted ? 4 : 0)
            .padding(.horizontal, isHighlighted ? 6 : 0)
            .background {
                if isHighlighted {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.accentColor.opacity(0.12))
                }
            }
            .overlay {
                if isHighlighted {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.55), lineWidth: 1)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: isHighlighted)
    }
}

// MARK: - Schema-Driven Controls

private struct SettingScopePill: View {
    let descriptor: SettingDescriptor
    let resolved: ResolvedSetting?
    let context: SettingsEditContext
    var onOpenWorkspace: (() -> Void)? = nil

    var body: some View {
        if context.scope == .global,
           let resolved,
           resolved.isOverriddenInWorkspace,
           let wsValue = resolved.workspaceValue {
            if let onOpenWorkspace {
                Button {
                    onOpenWorkspace()
                } label: {
                    Text("Workspace: \(resolved.descriptor.format(wsValue))")
                        .font(.caption)
                        .foregroundStyle(.paneSecondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.quaternary, in: Capsule())
                }
                .buttonStyle(.plain)
                .help("Overridden in this workspace's .pre/settings.json. Click to edit in Workspace scope.")
            } else {
                Text("Workspace: \(resolved.descriptor.format(wsValue))")
                    .font(.caption)
                    .foregroundStyle(.paneSecondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.quaternary, in: Capsule())
                    .help("Overridden by this workspace's .pre/settings.json")
            }
        } else if context.scope == .workspace,
                  context.hasExplicitValue(forKey: descriptor.key),
                  descriptor.scope != .global {
            Text("Overridden")
                .font(.caption2)
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.accentColor.opacity(0.12), in: Capsule())
                .help("Set in this workspace's .pre/settings.json")
        }
    }
}

private struct SettingRowLabel: View {
    let title: String
    let descriptor: SettingDescriptor
    let context: SettingsEditContext

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
            if descriptor.scope == .global {
                Text("Global only")
                    .font(.caption2)
                    .foregroundStyle(.paneTertiary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(.quaternary, in: Capsule())
                if context.scope == .workspace {
                    Button("Edit in Global") {
                        context.switchToGlobal()
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
            }
        }
    }
}

private struct SettingCaptionRow: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    init(descriptor: SettingDescriptor) {
        self.text = descriptor.description
    }

    var body: some View {
        if !text.isEmpty {
            Text(text)
                .font(.caption)
                .foregroundStyle(.paneSecondary)
        }
    }
}

private struct SettingToggleRow: View {
    let key: SettingKey<Bool>
    var titleOverride: String? = nil
    let context: SettingsEditContext
    var showDescription: Bool = true
    var accessibilityID: String? = nil

    var body: some View {
        if let descriptor = context.settings.registry.descriptor(forKey: key.rawValue) {
            let resolved = context.effective.resolve(descriptor: descriptor)
            let current = context.boolValue(for: key)
            let isReadOnly = context.isReadOnly(descriptor)
            let title = titleOverride ?? descriptor.title
            let binding = Binding<Bool>(
                get: { current },
                set: { context.set(.bool($0), forKey: key.rawValue) }
            )

            VStack(alignment: .leading, spacing: 4) {
                LabeledContent {
                    HStack(spacing: 8) {
                        SettingScopePill(
                            descriptor: descriptor,
                            resolved: resolved,
                            context: context,
                            onOpenWorkspace: { context.window.settingsViewState.scope = .workspace }
                        )
                        if context.hasExplicitValue(forKey: key.rawValue) && !isReadOnly {
                            Button("Reset") {
                                context.reset(key: key.rawValue)
                            }
                            .controlSize(.small)
                        }
                        toggleView(title: title, binding: binding)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .disabled(isReadOnly)
                    }
                } label: {
                    SettingRowLabel(title: title, descriptor: descriptor, context: context)
                }
                if showDescription {
                    SettingCaptionRow(descriptor: descriptor)
                }
            }
            .settingRowHighlight(key: key.rawValue, highlightedKey: context.highlightedKey)
        }
    }

    @ViewBuilder
    private func toggleView(title: String, binding: Binding<Bool>) -> some View {
        if let accessibilityID {
            Toggle(title, isOn: binding).accessibilityIdentifier(accessibilityID)
        } else {
            Toggle(title, isOn: binding)
        }
    }
}

private struct SettingIntStepperRow: View {
    let key: SettingKey<Int>
    var titleOverride: String? = nil
    let unitSingular: String
    let unitPlural: String
    let range: ClosedRange<Int>
    var step: Int = 1
    let context: SettingsEditContext
    var showDescription: Bool = true
    var accessibilityID: String? = nil
    var unlimitedValue: Int? = nil
    var offValue: Int? = nil

    var body: some View {
        if let descriptor = context.settings.registry.descriptor(forKey: key.rawValue) {
            let resolved = context.effective.resolve(descriptor: descriptor)
            let current = context.intValue(for: key)
            let isReadOnly = context.isReadOnly(descriptor)
            let title = titleOverride ?? descriptor.title
            let binding = Binding<Int>(
                get: { current },
                set: { context.set(.int($0), forKey: key.rawValue) }
            )

            VStack(alignment: .leading, spacing: 4) {
                LabeledContent {
                    HStack(spacing: 8) {
                        stepperView(value: current, binding: binding)
                            .disabled(isReadOnly)
                        SettingScopePill(
                            descriptor: descriptor,
                            resolved: resolved,
                            context: context,
                            onOpenWorkspace: { context.window.settingsViewState.scope = .workspace }
                        )
                        if context.hasExplicitValue(forKey: key.rawValue) && !isReadOnly {
                            Button("Reset") {
                                context.reset(key: key.rawValue)
                            }
                            .controlSize(.small)
                        }
                    }
                } label: {
                    SettingRowLabel(title: title, descriptor: descriptor, context: context)
                }
                if showDescription {
                    SettingCaptionRow(descriptor: descriptor)
                }
            }
            .settingRowHighlight(key: key.rawValue, highlightedKey: context.highlightedKey)
        }
    }

    @ViewBuilder
    private func stepperView(value: Int, binding: Binding<Int>) -> some View {
        let label: String = if value == unlimitedValue {
            "Unlimited"
        } else if value == offValue {
            "Off"
        } else {
            "\(value) \(value == 1 ? unitSingular : unitPlural)"
        }
        if let accessibilityID {
            Stepper(label, value: binding, in: range, step: step).accessibilityIdentifier(accessibilityID)
        } else {
            Stepper(label, value: binding, in: range, step: step)
        }
    }
}

private struct SettingDoubleStepperRow: View {
    let key: SettingKey<Double>
    var titleOverride: String? = nil
    let unit: String
    let range: ClosedRange<Double>
    let step: Double
    let context: SettingsEditContext
    var showDescription: Bool = true
    var accessibilityID: String? = nil

    var body: some View {
        if let descriptor = context.settings.registry.descriptor(forKey: key.rawValue) {
            let resolved = context.effective.resolve(descriptor: descriptor)
            let current = context.doubleValue(for: key)
            let isReadOnly = context.isReadOnly(descriptor)
            let title = titleOverride ?? descriptor.title
            let binding = Binding<Double>(
                get: { current },
                set: { context.set(.double($0), forKey: key.rawValue) }
            )

            VStack(alignment: .leading, spacing: 4) {
                LabeledContent {
                    HStack(spacing: 8) {
                        stepperView(value: current, binding: binding)
                            .disabled(isReadOnly)
                        SettingScopePill(
                            descriptor: descriptor,
                            resolved: resolved,
                            context: context,
                            onOpenWorkspace: { context.window.settingsViewState.scope = .workspace }
                        )
                        if context.hasExplicitValue(forKey: key.rawValue) && !isReadOnly {
                            Button("Reset") {
                                context.reset(key: key.rawValue)
                            }
                            .controlSize(.small)
                        }
                    }
                } label: {
                    SettingRowLabel(title: title, descriptor: descriptor, context: context)
                }
                if showDescription {
                    SettingCaptionRow(descriptor: descriptor)
                }
            }
            .settingRowHighlight(key: key.rawValue, highlightedKey: context.highlightedKey)
        }
    }

    @ViewBuilder
    private func stepperView(value: Double, binding: Binding<Double>) -> some View {
        let formatted = value.rounded(.towardZero) == value
            ? "\(Int(value)) \(unit)"
            : String(format: "%.1f %@", value, unit)
        if let accessibilityID {
            Stepper(formatted, value: binding, in: range, step: step).accessibilityIdentifier(accessibilityID)
        } else {
            Stepper(formatted, value: binding, in: range, step: step)
        }
    }
}

private struct SettingEnumPickerRow: View {
    let key: SettingKey<String>
    var titleOverride: String? = nil
    let context: SettingsEditContext
    var showDescription: Bool = true

    var body: some View {
        if let descriptor = context.settings.registry.descriptor(forKey: key.rawValue),
           case .enumeration(let options) = descriptor.valueType {
            let resolved = context.effective.resolve(descriptor: descriptor)
            let current = context.stringValue(for: key)
            let isReadOnly = context.isReadOnly(descriptor)
            let title = titleOverride ?? descriptor.title
            let binding = Binding<String>(
                get: { current },
                set: { context.set(.string($0), forKey: key.rawValue) }
            )

            VStack(alignment: .leading, spacing: 4) {
                LabeledContent {
                    HStack(spacing: 8) {
                        Picker(title, selection: binding) {
                            ForEach(options, id: \.value) { option in
                                Text(option.label).tag(option.value)
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                        .disabled(isReadOnly)
                        SettingScopePill(
                            descriptor: descriptor,
                            resolved: resolved,
                            context: context,
                            onOpenWorkspace: { context.window.settingsViewState.scope = .workspace }
                        )
                        if context.hasExplicitValue(forKey: key.rawValue) && !isReadOnly {
                            Button("Reset") {
                                context.reset(key: key.rawValue)
                            }
                            .controlSize(.small)
                        }
                    }
                } label: {
                    SettingRowLabel(title: title, descriptor: descriptor, context: context)
                }
                if showDescription {
                    SettingCaptionRow(descriptor: descriptor)
                }
            }
            .settingRowHighlight(key: key.rawValue, highlightedKey: context.highlightedKey)
        }
    }
}

/// A provider's model setting (`agent.claude.model`, …) as a picker over every model its CLI last
/// reported, so nobody has to know model IDs. A value the catalog doesn't list (set in
/// settings.json) still shows as its own row.
private struct SettingModelPickerRow: View {
    let provider: ChatProvider
    var titleOverride: String? = nil
    let context: SettingsEditContext
    @ObservedObject private var store = AgentModelStore.shared

    var body: some View {
        if let key = provider.descriptor.modelSettingKey,
           let descriptor = context.settings.registry.descriptor(forKey: key.rawValue) {
            let resolved = context.effective.resolve(descriptor: descriptor)
            let stored = context.stringValue(for: key).trimmingCharacters(in: .whitespaces)
            let current = stored.isEmpty ? AgentModelOption.defaultValue : stored
            let options = store.models(for: provider)
            let isReadOnly = context.isReadOnly(descriptor)
            let title = titleOverride ?? descriptor.title
            let binding = Binding<String>(
                get: { current },
                set: { context.set(.string($0 == AgentModelOption.defaultValue ? "" : $0), forKey: key.rawValue) }
            )

            VStack(alignment: .leading, spacing: 4) {
                LabeledContent {
                    HStack(spacing: 8) {
                        Picker(title, selection: binding) {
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
                        .disabled(isReadOnly)
                        SettingScopePill(
                            descriptor: descriptor,
                            resolved: resolved,
                            context: context,
                            onOpenWorkspace: { context.window.settingsViewState.scope = .workspace }
                        )
                        if context.hasExplicitValue(forKey: key.rawValue) && !isReadOnly {
                            Button("Reset") {
                                context.reset(key: key.rawValue)
                            }
                            .controlSize(.small)
                        }
                    }
                } label: {
                    SettingRowLabel(title: title, descriptor: descriptor, context: context)
                }
                SettingCaptionRow("Models your \(provider.shortName) CLI last reported. Change it per chat in the composer.")
            }
            .settingRowHighlight(key: key.rawValue, highlightedKey: context.highlightedKey)
            .task(id: provider) {
                if provider == .codex {
                    await store.refreshCodexCatalog(codexHome: context.window.agentProfile?.configFolder(for: .codex))
                } else if provider == .claude {
                    await store.refreshClaudeCatalog(using: context.window)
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

@MainActor
private final class SettingTextDraft: ObservableObject {
    @Published var text: String
    private var commitTask: Task<Void, Never>?

    init(initial: String) {
        self.text = initial
    }

    func cancelPending() {
        commitTask?.cancel()
        commitTask = nil
    }

    func syncExternal(_ external: String) {
        cancelPending()
        if text != external {
            text = external
        }
    }

    func scheduleCommit(_ action: @escaping @MainActor (String) -> Void) {
        let current = text
        commitTask?.cancel()
        commitTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            action(current)
        }
    }

    func commitNow(_ action: @escaping @MainActor (String) -> Void) {
        cancelPending()
        action(text)
    }
}

private struct SettingTextRow: View {
    let key: SettingKey<String>
    var titleOverride: String? = nil
    let context: SettingsEditContext
    var monospaced: Bool = false
    var showDescription: Bool = true
    var accessibilityID: String? = nil

    var body: some View {
        SettingTextRowInner(
            key: key,
            titleOverride: titleOverride,
            context: context,
            monospaced: monospaced,
            showDescription: showDescription,
            accessibilityID: accessibilityID
        )
        .id("\(key.rawValue).\(context.scope.rawValue)")
    }
}

private struct SettingTextRowInner: View {
    let key: SettingKey<String>
    let titleOverride: String?
    let context: SettingsEditContext
    let monospaced: Bool
    let showDescription: Bool
    let accessibilityID: String?

    @StateObject private var draft: SettingTextDraft

    init(
        key: SettingKey<String>,
        titleOverride: String?,
        context: SettingsEditContext,
        monospaced: Bool,
        showDescription: Bool,
        accessibilityID: String?
    ) {
        self.key = key
        self.titleOverride = titleOverride
        self.context = context
        self.monospaced = monospaced
        self.showDescription = showDescription
        self.accessibilityID = accessibilityID
        self._draft = StateObject(wrappedValue: SettingTextDraft(
            initial: context.stringValue(for: key)
        ))
    }

    var body: some View {
        if let descriptor = context.settings.registry.descriptor(forKey: key.rawValue) {
            let resolved = context.effective.resolve(descriptor: descriptor)
            let current = context.stringValue(for: key)
            let isReadOnly = context.isReadOnly(descriptor)
            let title = titleOverride ?? descriptor.title

            VStack(alignment: .leading, spacing: 4) {
                LabeledContent {
                    HStack(spacing: 8) {
                        fieldView(descriptor: descriptor, title: title)
                            .labelsHidden()
                            .multilineTextAlignment(.leading)
                            .paneTextField()
                            .frame(maxWidth: 240)
                            .disabled(isReadOnly)
                            .onChange(of: draft.text) {
                                guard !isReadOnly, draft.text != current else { return }
                                draft.scheduleCommit { value in
                                    context.set(.string(value), forKey: key.rawValue)
                                }
                            }
                            .onSubmit {
                                guard !isReadOnly else { return }
                                draft.commitNow { value in
                                    context.set(.string(value), forKey: key.rawValue)
                                }
                            }
                            .onChange(of: current) {
                                draft.syncExternal(current)
                            }
                            .onDisappear {
                                draft.cancelPending()
                            }

                        SettingScopePill(
                            descriptor: descriptor,
                            resolved: resolved,
                            context: context,
                            onOpenWorkspace: { context.window.settingsViewState.scope = .workspace }
                        )

                        if context.hasExplicitValue(forKey: key.rawValue) && !isReadOnly {
                            Button("Reset") {
                                draft.cancelPending()
                                context.reset(key: key.rawValue)
                            }
                            .controlSize(.small)
                        }
                    }
                } label: {
                    SettingRowLabel(title: title, descriptor: descriptor, context: context)
                }
                if showDescription {
                    SettingCaptionRow(descriptor: descriptor)
                }
            }
            .settingRowHighlight(key: key.rawValue, highlightedKey: context.highlightedKey)
        }
    }

    @ViewBuilder
    private func fieldView(descriptor: SettingDescriptor, title: String) -> some View {
        let base = TextField(
            title,
            text: $draft.text,
            prompt: Text(descriptor.placeholder ?? "")
        )
        .font(monospaced ? .system(.body, design: .monospaced) : .body)

        if let accessibilityID {
            base.accessibilityIdentifier(accessibilityID)
        } else {
            base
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
        if let descriptor = context.settings.registry.descriptor(forKey: key.rawValue) {
            let resolved = context.effective.resolve(descriptor: descriptor)
            let current = context.stringValue(for: key)
            let isReadOnly = context.isReadOnly(descriptor)
            let binding = Binding<String>(
                get: { current },
                set: { context.set(.string($0), forKey: key.rawValue) }
            )
            let voices = sortedVoices

            VStack(alignment: .leading, spacing: 4) {
                LabeledContent {
                    HStack(spacing: 8) {
                        Picker("", selection: binding) {
                            Text("System Default").tag("")
                            Divider()
                            ForEach(voices, id: \.identifier) { voice in
                                Text(Self.label(for: voice)).tag(voice.identifier)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 260)
                        .disabled(isReadOnly)

                        Button {
                            previewVoice(identifier: current)
                        } label: {
                            Image(systemName: "play.fill")
                        }
                        .buttonStyle(.borderless)
                        .help("Preview selected voice")
                        .accessibilityLabel("Preview voice")

                        SettingScopePill(
                            descriptor: descriptor,
                            resolved: resolved,
                            context: context,
                            onOpenWorkspace: { context.window.settingsViewState.scope = .workspace }
                        )
                        if context.hasExplicitValue(forKey: key.rawValue) && !isReadOnly {
                            Button("Reset") {
                                context.reset(key: key.rawValue)
                            }
                            .controlSize(.small)
                        }
                    }
                } label: {
                    SettingRowLabel(title: descriptor.title, descriptor: descriptor, context: context)
                }
                SettingCaptionRow(descriptor: descriptor)
            }
            .settingRowHighlight(key: key.rawValue, highlightedKey: context.highlightedKey)
            .onDisappear {
                if Self.previewSynthesizer.isSpeaking {
                    Self.previewSynthesizer.stopSpeaking(at: .immediate)
                }
            }
        }
    }

    private func previewVoice(identifier: String) {
        if Self.previewSynthesizer.isSpeaking {
            Self.previewSynthesizer.stopSpeaking(at: .immediate)
        }
        let utterance = AVSpeechUtterance(string: "Voice mode is ready in Pre.")
        utterance.voice = ChatVoiceController.preferredSpeechVoice(identifier: identifier)
        utterance.rate = ChatVoiceController.speechRate(forMultiplier: context.doubleValue(for: .agentVoiceRate))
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
        if let descriptor = context.settings.registry.descriptor(forKey: key.rawValue) {
            let resolved = context.effective.resolve(descriptor: descriptor)
            let current = context.doubleValue(for: key)
            let isReadOnly = context.isReadOnly(descriptor)
            let binding = Binding<Double>(
                get: { min(max(current, 0.5), 2.0) },
                set: {
                    let rounded = ($0 * 10).rounded() / 10
                    context.set(.double(rounded), forKey: key.rawValue)
                }
            )

            VStack(alignment: .leading, spacing: 4) {
                LabeledContent {
                    HStack(spacing: 8) {
                        Slider(value: binding, in: 0.5...2.0, step: 0.1)
                            .frame(width: 140)
                            .disabled(isReadOnly)
                        Text(String(format: "%.1f×", binding.wrappedValue))
                            .monospacedDigit()
                            .foregroundStyle(.paneSecondary)
                            .frame(width: 38, alignment: .trailing)
                        SettingScopePill(
                            descriptor: descriptor,
                            resolved: resolved,
                            context: context,
                            onOpenWorkspace: { context.window.settingsViewState.scope = .workspace }
                        )
                        if context.hasExplicitValue(forKey: key.rawValue) && !isReadOnly {
                            Button("Reset") {
                                context.reset(key: key.rawValue)
                            }
                            .controlSize(.small)
                        }
                    }
                } label: {
                    SettingRowLabel(title: descriptor.title, descriptor: descriptor, context: context)
                }
                SettingCaptionRow(descriptor: descriptor)
            }
            .settingRowHighlight(key: key.rawValue, highlightedKey: context.highlightedKey)
        }
    }
}
